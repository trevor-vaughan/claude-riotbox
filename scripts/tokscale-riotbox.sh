#!/usr/bin/env bash
#
# tokscale-riotbox.sh — view unified tokscale usage across riotbox sessions,
# with zero telemetry.
#
# riotbox isolates each run's agent home under
#   $XDG_DATA_HOME/riotbox/<session-key>/        (<session>)
#   $XDG_DATA_HOME/riotbox-state/<session-key>/  (<state>)
# with Claude Code transcripts at  <session>/projects/<slug>/*.jsonl
# and opencode data at             <state>/opencode-data/{storage,project}/...
# and pi sessions at               <state>/pi-agent/sessions/<cwd>/*.jsonl
# or, for an agent whose host config the run did not get, the same under
# <state>/local/{claude,opencode-data,pi-agent}/
# tokscale, left alone, scans only the ONE native home (~/.claude,
# ~/.local/share/opencode, ~/.pi/agent/sessions), so it never sees riotbox
# work.
#
# This wrapper leaves the native home scan intact and adds every riotbox session
# as an extra scan root via tokscale's TOKSCALE_EXTRA_DIRS — comma-separated
# `client:path` pairs, merged and path-deduped into the default scan (available
# since tokscale 2.0.14). The result is one report covering native + all
# containerized agent work.
#
# Nothing is copied: sessions are scanned live from their real location, so a
# `riotbox reset-session` drops that session's usage from the report. Export
# from tokscale first if you need to keep history.
#
# Zero telemetry: tokscale runs inside `unshare -rn` (loopback-only netns), so
# submission is physically impossible, not merely unused. Cost columns read 0.0
# offline; token counts are exact.
#
# tokscale binary resolution (in order): $TOKSCALE_BIN, then a `tokscale` on
# PATH, then an already-primed npx cache, then a one-time `npx tokscale@latest`
# fetch. The npx fetch needs the network, so it runs BEFORE we enter the
# isolated namespace; after that first prime every run is fully offline (the
# native binary is exec'd directly, never via `npx @latest`, which would try to
# re-check the registry). Clear the npx cache to pick up a newer tokscale.
#
# Usage (normally invoked as `riotbox tokscale [args...]`):
#   tokscale-riotbox.sh [tokscale args...]   # run tokscale over native + riotbox
#   tokscale-riotbox.sh -c opencode --month  # args pass through to tokscale
#   tokscale-riotbox.sh                      # no args → tokscale TUI
#
# Env overrides:
#   RIOTBOX_DATA_DIR    riotbox session root (default: ${XDG_DATA_HOME:-~/.local/share}/riotbox)
#   RIOTBOX_STATE_ROOT  riotbox state root   (default: ${XDG_DATA_HOME:-~/.local/share}/riotbox-state)
#   TOKSCALE_BIN        tokscale path        (default: PATH, else npx-cached, else fetched)

# -E (errtrace): without it the ERR trap is NOT inherited by functions or
# subshells, so a failure inside a helper would exit silently with no line
# number. See the trap below.
set -Eeuo pipefail
trap 'echo "tokscale-riotbox: failed at line ${LINENO}" >&2' ERR

RIOTBOX_DATA_DIR="${RIOTBOX_DATA_DIR:-${XDG_DATA_HOME:-${HOME}/.local/share}/riotbox}"
RIOTBOX_STATE_ROOT="${RIOTBOX_STATE_ROOT:-${XDG_DATA_HOME:-${HOME}/.local/share}/riotbox-state}"
TOKSCALE_BIN="${TOKSCALE_BIN:-}"
# A relative cache would be looked up in the current directory, which can be a
# project, and what is found there is run.
[[ "${NPM_CONFIG_CACHE:-/}" == /* ]] || export NPM_CONFIG_CACHE="${HOME}/.npm"
NPX_CACHE="${NPM_CONFIG_CACHE:-${HOME}/.npm}/_npx"

# Resolve a runnable tokscale binary, priming the npx cache if needed. Any
# network work happens HERE, before the isolated exec. Prints the path on
# success or nothing on failure, and always returns 0 — the caller treats empty
# output as failure (a non-zero return would trip `set -e` on the command
# substitution before the caller could print its own diagnostic).
resolve_tokscale_bin() {
	if [[ -n "${TOKSCALE_BIN}" ]]; then
		printf '%s\n' "${TOKSCALE_BIN}"
		return 0
	fi
	# `|| true` on each probe: these commands are EXPECTED to fail (binary/dir
	# absent) and are handled below, but under `set -E` a bare non-zero inside a
	# command substitution would trip the ERR trap. `-print -quit` returns the
	# first match without a `head` pipe (no SIGPIPE, stops early).
	local p
	p="$(command -v tokscale 2>/dev/null || true)"
	if [[ -n "${p}" ]]; then
		printf '%s\n' "${p}"
		return 0
	fi
	local cached
	cached="$(find "${NPX_CACHE}" -type f -path '*@tokscale/cli-*/bin/tokscale' -print -quit 2>/dev/null || true)"
	if [[ -z "${cached}" ]] && command -v npx >/dev/null 2>&1; then
		echo "tokscale-riotbox: priming tokscale via npx (one-time, needs network)…" >&2
		# Not in the current directory: npx obeys the .npmrc and the node_modules
		# of a project, which name the program it runs, and the agent writes both.
		(cd / && npx --yes tokscale@latest --version) >/dev/null 2>&1 || true
		cached="$(find "${NPX_CACHE}" -type f -path '*@tokscale/cli-*/bin/tokscale' -print -quit 2>/dev/null || true)"
	fi
	[[ -n "${cached}" ]] && printf '%s\n' "${cached}"
	return 0
}

# Print the canonical path of scan root <dir>/<rel> when it is a directory
# reached without following any link below <dir>; print nothing otherwise.
# <dir> is a host-created session or state dir, but the container writes what is
# inside it and could plant a link at ANY component of <rel> (e.g.
# opencode-data/storage -> /etc), not just the last. `[[ -L ]]` sees only the
# last, so instead the fully resolved root must equal the resolved <dir> plus
# <rel> verbatim. That also rejects a link into another session's store. The
# canonical path is what gets passed on, which narrows (but cannot close) the
# window for a swap between this check and tokscale's scan. `|| true`: an absent
# or looping path is expected, and see resolve_tokscale_bin for why a bare
# failure inside $(...) is avoided.
scan_root() {
	local dir real
	dir="$(realpath -e -- "$1" 2>/dev/null || true)"
	real="$(realpath -e -- "$1/$2" 2>/dev/null || true)"
	[[ -n "${dir}" && "${real}" == "${dir}/$2" && -d "${real}" ]] && printf '%s\n' "${real}"
	return 0
}

# Build tokscale's TOKSCALE_EXTRA_DIRS value: one `client:path` entry per live
# riotbox session store, comma-joined. Claude sessions expose a projects/ dir
# in the session dir (tokscale recurses it for *.jsonl). opencode and Pi keep
# theirs in the session's state dir: opencode exposes its data dir — we add both
# the data root and its storage/message subdir so tokscale finds usage whether it
# roots the opencode scan at the home dir or at the sessions dir (redundant hits
# are path-deduped by tokscale) — and Pi its sessions dir (tokscale client id
# `pi`). An agent that RIOTBOX_HOST_CONFIG leaves out, Claude included, keeps its
# store under the state dir's local/ instead. A store an older RiotBox left
# inside a session dir is not scanned: that project's next launch moves it into
# the state dir. Runs in the caller's command-substitution subshell, so
# `nullglob` here does not leak. Prints the joined value, or nothing when there
# are no sessions. Every root goes through scan_root, so a link the container
# plants anywhere below its dir keeps that root out.
build_extra_dirs() {
	# dotglob: a multi-project session key starts with the first project's
	# basename, so ".dotfiles" gives a key that starts with a dot.
	shopt -s dotglob nullglob
	local session state home root entries=()
	for session in "${RIOTBOX_DATA_DIR}"/*/; do
		root="$(scan_root "${session%/}" projects)"
		[[ -n "${root}" ]] && entries+=("claude:${root}")
	done
	for state in "${RIOTBOX_STATE_ROOT}"/*/; do
		state="${state%/}"
		# local/ holds the homes of agents that RIOTBOX_HOST_CONFIG left out.
		root="$(scan_root "${state}" local/claude/projects)"
		[[ -n "${root}" ]] && entries+=("claude:${root}")
		for home in "" local/; do
			root="$(scan_root "${state}" "${home}opencode-data")"
			if [[ -n "${root}" ]]; then
				entries+=("opencode:${root}")
				root="$(scan_root "${state}" "${home}opencode-data/storage/message")"
				[[ -n "${root}" ]] && entries+=("opencode:${root}")
			fi
			# Pi (tokscale client id `pi`, native root .pi/agent/sessions).
			root="$(scan_root "${state}" "${home}pi-agent/sessions")"
			[[ -n "${root}" ]] && entries+=("pi:${root}")
		done
	done
	[[ ${#entries[@]} -gt 0 ]] || return 0
	local IFS=,
	printf '%s' "${entries[*]}"
}

# Run tokscale with the network physically absent. unshare -rn works rootless
# (it only needs unprivileged user namespaces, which rootless podman already
# requires), so isolation is mandatory here — we never fall back to an
# un-isolated run.
if ! command -v unshare >/dev/null 2>&1; then
	echo "tokscale-riotbox: 'unshare' not found; refusing to run tokscale without network isolation" >&2
	exit 1
fi

# Resolve (and if necessary fetch) tokscale now, while the network is still
# reachable — the exec below has none.
tokscale_bin="$(resolve_tokscale_bin)"
if [[ -z "${tokscale_bin}" ]]; then
	echo "tokscale-riotbox: could not find or fetch tokscale." >&2
	echo "  Install tokscale, put it on PATH, set TOKSCALE_BIN, or install npx so it can be fetched." >&2
	exit 1
fi

# Native HOME is left intact so tokscale scans your real ~/.claude and
# ~/.local/share/opencode and ~/.pi/agent/sessions live; TOKSCALE_EXTRA_DIRS
# layers every riotbox session on top. Both are read-only to tokscale.
# unshare -rn removes the network so no usage can be submitted.
extra_dirs="$(build_extra_dirs)"
exec unshare -rn env \
	TOKSCALE_EXTRA_DIRS="${extra_dirs}" \
	"${tokscale_bin}" "$@"
