#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# detect-mounts.sh — Auto-detect home directory paths to mount into the riotbox.
#
# Arguments: --format=<podman|triple> and --session-key=<key> (the key
# RIOTBOX_CACHE_SCOPE=project hashes into the cache volume names).
#
# Output formats (--format=<podman|triple>, default podman):
#   podman  one `-v host:container[:flag]` line per mount (current behavior)
#   triple  one `host:container:mode` line per mount, where mode is `rw` or
#           `ro`. Intended for downstream config generators / tests that need
#           a structured mount table without regex-parsing podman flags.
#
# Separates mounts into:
#   1. Functional dirs (settings, scripts) — bind mounts with :z (rw or ro)
#   2. Package caches — named volumes (rw, no SELinux relabeling needed)
#   3. User-defined mounts from mounts.conf — bind mounts, ro unless the
#      entry opts in with a trailing `:rw`
#
# Sensitive directories (.ssh, .gnupg, .kube, .aws, etc.) are NEVER mounted
# by the auto-detection. Users can explicitly mount files via mounts.conf.
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

CONTAINER_HOME="/home/llm"
# System config dir (default /etc/riotbox); overridable for relocatable
# installs and tests. mounts.conf entries from here are unioned with the
# user's XDG file below.
RIOTBOX_SYSCONF_DIR="${RIOTBOX_SYSCONF_DIR:-/etc/riotbox}"

# Source the config layer for the toggles this script honours (today:
# RIOTBOX_READONLY, which downgrades `:rw` entries in mounts.conf). The files
# use `: "${VAR:=default}"`, so sourcing user (XDG) before system (/etc) yields
# env > $XDG_CONFIG_HOME/riotbox > /etc/riotbox > built-in default. This mirrors
# launch.sh and the script-mode block of mount-projects.sh: `riotbox mounts`
# invokes this script directly, with no launch.sh above it, and the preview it
# prints has to match what a real launch would mount.
#
# Unlike launch.sh, this script's stdout IS the mount list — launch.sh
# word-splits it straight into the podman argv. The config layer is arbitrary
# user shell (the shipped stub demonstrates `$(cmd)` usage), so each source
# runs with stdout redirected to stderr: a stray echo in someone's config
# stays a diagnostic instead of becoming a container argument. A config that
# ends on a non-zero status is reported and tolerated rather than killing the
# launch at launch.sh's `MOUNTS=` assignment with no explanation. Each file
# is vetted first (scripts/lib/host-config.sh): riotbox_config_vet reads the
# same two paths as RIOTBOX_ACTIVE_CONFIG_DIR and RIOTBOX_SYSCONF_DIR above.
# shellcheck source=scripts/lib/host-config.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/lib/host-config.sh"
# shellcheck disable=SC2310 # it has already said why it failed
riotbox_config_vet || exit 1
for _dm_config in "${RIOTBOX_CONFIG_FILES[@]}"; do
	# shellcheck disable=SC1090
	if ! { source "${_dm_config}"; } >&2; then
		echo "WARN: ${_dm_config}: config exited non-zero; continuing without it" >&2
	fi
done
unset _dm_config

# shellcheck source=scripts/lib/mount-flag.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/lib/mount-flag.sh"
# shellcheck source=scripts/lib/cache-volumes.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/lib/cache-volumes.sh"

# ── Output format ───────────────────────────────────────────────────────────
OUTPUT_FORMAT="podman"
SESSION_KEY=""
for arg in "$@"; do
	case "${arg}" in
	--session-key=*) SESSION_KEY="${arg#--session-key=}" ;;
	--format=podman) OUTPUT_FORMAT="podman" ;;
	--format=triple) OUTPUT_FORMAT="triple" ;;
	--format=*)
		echo "ERROR: unknown --format value: ${arg#--format=}" >&2
		echo "       allowed: podman, triple" >&2
		exit 2
		;;
	*)
		echo "ERROR: unknown argument: ${arg}" >&2
		exit 2
		;;
	esac
done

# ── Cache scope ─────────────────────────────────────────────────────────────
# RIOTBOX_CACHE_SCOPE picks which package-cache volumes this session mounts, so
# one workflow cannot poison (or read) the caches another installs from:
#   unset, empty, shared  riotbox-cache-<tool>               (one set for all)
#   project               riotbox-cache-project-<h>-<tool>   (<h>: first 16 hex
#                         of SHA-256 of the session key, one set per project set)
#   <name>                riotbox-cache-<name>-<tool>
# The value ends up inside a `-v <volume>:<path>` flag, so anything that is not
# a plain name is refused here: `:`, `/`, whitespace or a leading `.`/`-` must
# never reach the flag. It runs after the config source loop (a config sets it
# as a shell variable) and after the arg loop (project needs --session-key).
# Sets CACHE_VOLUME_PREFIX; exits 1 on a refusal.
resolve_cache_scope() {
	# C locale: bash [a-z] ranges follow the locale and would admit é or fullwidth letters.
	local LC_ALL=C scope="${RIOTBOX_CACHE_SCOPE:-}"
	case "${scope}" in
	"" | shared)
		CACHE_VOLUME_PREFIX="riotbox-cache-"
		return 0
		;;
	project)
		if [[ -z "${SESSION_KEY}" ]]; then
			echo "ERROR: RIOTBOX_CACHE_SCOPE=project needs the session key (--session-key=<key>)" >&2
			exit 1
		fi
		CACHE_VOLUME_PREFIX="riotbox-cache-project-$(cache_project_hash "${SESSION_KEY}")-"
		return 0
		;;
	project-* | *$'\n'*) ;;
	*)
		if [[ "${scope}" =~ ^[a-z0-9][a-z0-9_.-]{0,31}$ ]]; then
			CACHE_VOLUME_PREFIX="riotbox-cache-${scope}-"
			return 0
		fi
		;;
	esac
	printf 'ERROR: RIOTBOX_CACHE_SCOPE=%q is not allowed.\n' "${scope}" >&2
	echo "       allowed: shared (or empty), project, or a name matching [a-z0-9][a-z0-9_.-]{0,31}" >&2
	echo "       that is not 'shared' and does not start with 'project-'" >&2
	exit 1
}
resolve_cache_scope

# Emit one mount in the active format.
#   $1 host path
#   $2 container path
#   $3 mode: rw (default) or ro
# In podman mode we preserve the existing flag shape: rw mounts get bare ":z"
# (or no suffix for named volumes), ro mounts get ":ro,z". Whether to add :z
# is controlled by the optional 4th arg (selinux=z|none, default z).
emit_mount() {
	local host="$1" container="$2" mode="${3:-rw}" selinux="${4:-z}"
	case "${OUTPUT_FORMAT}" in
	triple)
		# shellcheck disable=SC2310 # it has already said why it refused
		mount_path_check "${host}" && mount_path_check "${container}" || return 1
		printf '%s:%s:%s\n' "${host}" "${container}" "${mode}"
		;;
	podman)
		local options=""
		case "${mode}:${selinux}" in
		rw:z) options="z" ;;
		rw:none) options="" ;;
		ro:z) options="ro,z" ;;
		ro:none) options="ro" ;;
		*)
			echo "ERROR: emit_mount: unknown mode:selinux '${mode}:${selinux}'" >&2
			return 1
			;;
		esac
		mount_flag "${host}" "${container}" "${options}"
		;;
	*)
		echo "ERROR: emit_mount: unknown OUTPUT_FORMAT '${OUTPUT_FORMAT}'" >&2
		return 1
		;;
	esac
}

# ── Functional mounts ────────────────────────────────────────────────────────
# These are directories the container needs for correct operation.
# Bind-mounted with :z because they're small and need SELinux relabeling.
FUNCTIONAL_MOUNTS=(
	# User scripts and tools
	"bin"
)
# ~/.config/riotbox is not bound here: launch.sh mounts a per-launch copy of
# it (see "The riotbox config dir" there), because a read-only bind of the
# real directory is undone by an agent with CAP_SYS_ADMIN.

# ── Auth tokens ───────────────────────────────────────────────────────────────
# Credentials (~/.claude/.credentials.json) are bind-mounted RW by
# mount-projects.sh as a nested mount inside the session dir. This lets
# Claude Code refresh OAuth tokens in-session with writes going directly
# to the host file (no copy/writeback needed).
# Config (~/.claude.json) is copied into the session dir for account metadata.
# CLAUDE_CONFIG_DIR is set in the entrypoint so Claude Code finds both files
# inside the bind-mounted session dir.

# ── RiotBox session data ─────────────────────────────────────────────────────
# Session isolation is handled by mount-projects.sh, which mounts a
# project-specific subdirectory of $XDG_DATA_HOME/riotbox/ as ~/.claude.
# The real ~/.claude is NEVER mounted — this prevents an autonomous
# container from reading your host conversation history.

# ── Cache mounts ─────────────────────────────────────────────────────────────
# Named volumes for package caches (the tool list lives in
# scripts/lib/cache-volumes.sh; the volume names follow RIOTBOX_CACHE_SCOPE,
# resolved above).

# ── Sensitive directories — NEVER mount these ────────────────────────────────
# Listed here for documentation; the script uses an allowlist (above),
# not a blocklist, so these are excluded by default:
#   .ssh  .gnupg  .kube  .aws  .config/gcloud  .docker/config.json
#   .azure  .oci  .vault-token  .netrc

# ── Generate mount flags ────────────────────────────────────────────────────
for rel in "${FUNCTIONAL_MOUNTS[@]}"; do
	src="${HOME}/${rel}"
	if [[ -e "${src}" ]]; then
		emit_mount "${src}" "${CONTAINER_HOME}/${rel}" ro z
	fi
done

for entry in "${CACHE_VOLUMES[@]}"; do
	read -r tool rel_path <<<"${entry}"
	# Named volumes get container_file_t labelling automatically; no :z.
	emit_mount "${CACHE_VOLUME_PREFIX}${tool}" "${CONTAINER_HOME}/${rel_path}" rw none
done

# ── User-defined mounts from mounts.conf ─────────────────────────────────────
# Additional files/directories to mount into the container, listed one per
# line. Entries are read from BOTH the system file (/etc/riotbox/mounts.conf)
# and the user file ($XDG_CONFIG_HOME/riotbox/mounts.conf) and unioned —
# mounts are additive, so a system admin's defaults and the user's own
# entries are all applied.
#
# Format:
#   - Lines starting with # are comments; blank lines are ignored
#   - Paths starting with / or ~ are absolute
#   - Other paths are relative to $HOME
#   - Mounts are read-only (:ro,z) unless the entry ends in `:rw`
#   - Mounted to the same path under /home/llm
#
# Example mounts.conf:
#   # Private npm registry auth (needed for npm install of private packages)
#   .npmrc
#   # Yarn config
#   .yarnrc.yml
#   # Maven settings
#   .m2/settings.xml
#   # A scratch directory the session is meant to write back to
#   .cache/mytool:rw
#
# Counters for the two stderr summaries emitted after both files are read.
RW_MOUNT_COUNT=0
RO_DOWNGRADED=()

for MOUNTS_CONF in "${RIOTBOX_SYSCONF_DIR}/mounts.conf" "${RIOTBOX_ACTIVE_CONFIG_DIR}/mounts.conf"; do
	[[ -f "${MOUNTS_CONF}" ]] || continue
	while IFS= read -r line || [[ -n "${line}" ]]; do
		# Skip comments and blank lines
		line="${line%%#*}"
		line="$(echo "${line}" | xargs)" # trim whitespace
		[[ -z "${line}" ]] && continue

		# Split the optional mode suffix off before the path form is
		# resolved, so `~/dir:rw` still takes the tilde branch below.
		# Only the exact lowercase tokens are recognised: a typo like
		# `:RW` stays part of the path, which then does not exist and is
		# skipped. That failure direction is deliberate — a malformed
		# mode can drop a mount or leave it read-only, never widen it.
		mode="ro"
		case "${line}" in
		*:rw)
			mode="rw"
			line="${line%:rw}"
			;;
		*:ro) line="${line%:ro}" ;;
		*)
			# No mode suffix — the "ro" default above stands and the whole
			# line is the path. This is the common form of an entry.
			;;
		esac

		# A line of nothing but a mode suffix must not fall through: the
		# relative branch below resolves an empty entry to ${HOME}, which
		# would bind-mount the user's whole home directory into the
		# container. The blank-line check above runs before the suffix is
		# stripped, so it cannot catch this.
		if [[ -z "${line}" ]]; then
			echo "WARN: ${MOUNTS_CONF}: mode suffix with no path — skipping entry" >&2
			continue
		fi

		# Resolve host and container paths. Use [[ == "~/"* ]] (quoted
		# tilde) rather than a `case ~/*` glob: bash tilde-expands an
		# unquoted ~ in case patterns, so `~/*` matches paths starting
		# with $HOME instead of paths starting with the literal "~/".
		# That bug silently dropped every tilde-prefixed mounts.conf
		# entry by routing it to the relative branch with a non-existent
		# ${HOME}/~/... source.
		# shellcheck disable=SC2088  # matching the literal "~/" prefix in user config, not expanding it
		if [[ "${line}" == "~/"* ]]; then
			src="${HOME}/${line:2}"
			dst="${CONTAINER_HOME}/${line:2}"
		elif [[ "${line}" == "/"* ]]; then
			src="${line}"
			dst="${line}"
		else
			src="${HOME}/${line}"
			dst="${CONTAINER_HOME}/${line}"
		fi

		if [[ -e "${src}" ]]; then
			# A read-write mount of $HOME, of an ancestor of it, or of /
			# hands the agent the run of the host. Entries reaching those
			# survive the empty-path check above — `~/`, `.`, `./`, `..`
			# and `/` are all non-empty — so this has to test the resolved
			# source rather than the text of the entry.
			#
			# Read-only entries are deliberately left alone: their reach is
			# what it was before per-entry modes existed, and narrowing it
			# here would break configs that work today.
			if [[ "${mode}" == "rw" ]] && [[ -d "${src}" ]]; then
				canon_src="$(cd "${src}" 2>/dev/null && pwd -P)" || canon_src="${src}"
				canon_home="$(cd "${HOME}" 2>/dev/null && pwd -P)" || canon_home="${HOME}"
				if [[ "${canon_src}" == "/" ]] ||
					[[ "${canon_src}" == "${canon_home}" ]] ||
					[[ "${canon_home}" == "${canon_src}/"* ]]; then
					echo "WARN: ${MOUNTS_CONF}: refusing read-write mount of ${canon_src} — it is the home directory, an ancestor of it, or the filesystem root. Name a narrower path." >&2
					continue
				fi
			fi

			# RIOTBOX_READONLY=1 is the session-wide "the host does not
			# get written to" switch — mount-projects.sh honours it for
			# the workspace and withholds the Context Mode ledger under
			# it. An rw entry that survived it would make the flag mean
			# less than its name. Downgraded paths are named once, after
			# both config files have been read.
			if [[ "${mode}" == "rw" ]] && [[ "${RIOTBOX_READONLY:-}" == "1" ]]; then
				mode="ro"
				RO_DOWNGRADED+=("${src}")
			fi
			if [[ "${mode}" == "rw" ]]; then
				RW_MOUNT_COUNT=$((RW_MOUNT_COUNT + 1))
			fi
			# shellcheck disable=SC2310 # it has already said why it refused
			if ! emit_mount "${src}" "${dst}" "${mode}" z; then
				printf '       It is the entry %q in %q.\n' "${line}" "${MOUNTS_CONF}" >&2
				exit 1
			fi
		fi
	done <"${MOUNTS_CONF}"
done

# Both summaries go to stderr: stdout is consumed verbatim by launch.sh and
# `riotbox mounts`, and neither should have to filter prose out of the mount
# list.
if [[ ${#RO_DOWNGRADED[@]} -gt 0 ]]; then
	{
		echo "WARN: RIOTBOX_READONLY=1 downgrades these read-write mounts.conf entries to read-only:"
		printf '        %s\n' "${RO_DOWNGRADED[@]}"
	} >&2
fi
if [[ ${RW_MOUNT_COUNT} -gt 0 ]]; then
	echo "NOTE: ${RW_MOUNT_COUNT} host path(s) mounted read-write from mounts.conf" >&2
fi
