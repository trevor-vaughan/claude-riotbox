#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# build.sh — Introspects your local environment and builds the RiotBox image.
# Can be run from anywhere; resolves paths relative to the project root.
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

# Build flavor. RIOTBOX_GH_GLAB=1 adds the gh and glab CLIs and names the result
# riotbox-gh-glab so it sits alongside the base image rather than replacing it.
# An IMAGE_NAME the caller set explicitly still wins — it is the documented knob
# every launcher and preflight check already reads, and a flavor default that
# overrode it would break `IMAGE_NAME= my-tag riotbox build` for no gain.
RIOTBOX_GH_GLAB="${RIOTBOX_GH_GLAB:-0}"
if [[ "${RIOTBOX_GH_GLAB}" = "1" ]]; then
	IMAGE_NAME="${IMAGE_NAME:-riotbox-gh-glab}"
else
	IMAGE_NAME="${IMAGE_NAME:-riotbox}"
fi
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/env-bool.sh
source "${SCRIPT_DIR}/lib/env-bool.sh"
# shellcheck disable=SC2310 # it has already said why it failed
env_bool_check RIOTBOX_NONINTERACTIVE_BUILD || exit 1
PROJECT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
# Go, and other tools that are asked for their version here, obey files of the
# current directory, which can be a project.
cd "${PROJECT_DIR}"
if ! VERSION="$(cat "${PROJECT_DIR}/VERSION")" || [[ -z "${VERSION}" ]]; then
	echo "ERROR: ${PROJECT_DIR}/VERSION is missing or empty; not a riotbox checkout or install." >&2
	exit 1
fi

# One build per image name at a time: a second 15-60 minute build of the same
# tag would only fight the first for the cache and the tag. The lock is on fd 9,
# so the kernel drops it on any exit, including a kill. The build's children
# inherit the fd, so the lock also outlives a killed build.sh until its engine
# process exits. XDG_RUNTIME_DIR is per-user and private; the cache fallback is
# created 0700 for the same reason.
BUILD_LOCK_DIR="${XDG_RUNTIME_DIR:-${XDG_CACHE_HOME:-${HOME}/.cache}}/riotbox"
mkdir -p "${BUILD_LOCK_DIR}"
chmod 700 "${BUILD_LOCK_DIR}"
BUILD_LOCK="${BUILD_LOCK_DIR}/build-${IMAGE_NAME//[^A-Za-z0-9_.-]/_}.lock"
exec 9>>"${BUILD_LOCK}"
if ! flock -n 9; then
	_holder="$(cat "${BUILD_LOCK}" 2>/dev/null)" || _holder=""
	echo "ERROR: A build of '${IMAGE_NAME}' is already running${_holder:+ (started by PID ${_holder})}; wait for it to finish, then try again." >&2
	exit 75 # EX_TEMPFAIL; libexec/ensure-image.sh keys off it
fi
echo "$$" >"${BUILD_LOCK}"

# Container runtime: prefer podman, fall back to docker
if command -v podman &>/dev/null; then
	CONTAINER_CMD="podman"
elif command -v docker &>/dev/null; then
	CONTAINER_CMD="docker"
else
	echo "ERROR: neither podman nor docker found in PATH" >&2
	exit 1
fi
echo "→ Container runtime: ${CONTAINER_CMD}"

echo "══════════════════════════════════════════════════════"
echo "  RiotBox v${VERSION} — environment introspection + build"
echo "══════════════════════════════════════════════════════"

# ── 1. Host UID/GID (so volume-mounted files have correct ownership) ──────────
# HOST_GID is captured separately from HOST_UID: on hosts where the user's
# primary GID differs from their UID (e.g., a manually-configured account
# whose primary group was created at a different gid), the image must be
# built with both, or podman keep-id's /etc/passwd rewrite races against
# nested-mode's userns setup and inner podman fails with EPERM on newgidmap.
HOST_UID="$(id -u)"
HOST_GID="$(id -g)"
echo "→ HOST_UID: ${HOST_UID}"
echo "→ HOST_GID: ${HOST_GID}"

# Podman maps the host user to container root; that does not make the same
# numeric UID/GID available to the llm account created during the build.
if [[ "${CONTAINER_CMD}" = "podman" && "${HOST_UID}" != "0" ]]; then
	_mapping_missing=0
	for _kind in uid gid; do
		_target="${HOST_UID}"
		[[ "${_kind}" = "gid" ]] && _target="${HOST_GID}"
		if ! _map="$(podman unshare cat "/proc/self/${_kind}_map")"; then
			echo "ERROR: cannot inspect Podman's ${_kind} map; fix the namespace error above before building." >&2
			exit 1
		fi
		# The first column is the container ID, the second is its host backing ID.
		if ! awk -v id="${_target}" '
			NF == 3 && id >= $1 && id - $1 < $3 { mapped = 1 }
			END { exit !mapped }
		' <<<"${_map}"; then
			echo "ERROR: container ${_kind^^} ${_target} is not mapped in Podman's build namespace." >&2
			printf '  Current %s map (container ID, host ID, count):\n%s\n' "${_kind}" "${_map}" >&2
			_mapping_missing=1
		fi
	done
	if [[ "${_mapping_missing}" = "1" ]]; then
		_range=""
		if _passwd="$(getent passwd)" && _groups="$(getent group)" &&
			_subids="$(cat /etc/subuid /etc/subgid)" && _login="$(id -un)"; then
			# Stay above visible allocations to preserve existing map offsets.
			# A full UID/GID-sized addition also works with small existing ranges.
			_range="$(awk -F: -v uid="${HOST_UID}" -v gid="${HOST_GID}" '
				BEGIN {
					count = int((uid > gid ? uid : gid) / 1000000 + 1) * 1000000
					start = 10000000
					if (uid >= start) start = uid + 1
					if (gid >= start) start = gid + 1
				}
				NF == 0 { next }
				NF == 3 && $2 ~ /^[0-9]+$/ && $3 ~ /^[0-9]+$/ && $3 > 0 {
					end = $2 + $3
				}
				NF == 7 && $3 ~ /^[0-9]+$/ && $4 ~ /^[0-9]+$/ {
					end = ($3 > $4 ? $3 : $4) + 1
				}
				NF == 4 && $3 ~ /^[0-9]+$/ { end = $3 + 1 }
				{
					if (end == 0) invalid = 1
					if (end > start) start = end
					end = 0
				}
				END {
					start = int((start + 999999) / 1000000) * 1000000
					if (!invalid && start + count <= 4294967295)
						printf "%.0f-%.0f", start, start + count - 1
				}
			' <<<"${_passwd}
${_groups}
${_subids}")"
		fi
		cat >&2 <<'EOF'
The image creates llm with your host UID/GID; an unmapped ID makes chown fail
with "Invalid argument" late in the build.

Ask your administrator to append enough unused, non-overlapping subordinate
IDs in /etc/subuid and /etc/subgid to cover the container IDs above. Keep
existing allocations and place new ranges above all of your existing host
ranges in each file, so stored images and containers keep their ownership.
Stop auto-restarting container services, then run as your normal user
(this stops your running containers):
  podman system migrate
Avoid further Podman commands until the administrator updates the allocations.
EOF
		if [[ -n "${_range}" ]]; then
			cat >&2 <<'EOF'

Suggested range, sized for your IDs and above all visible account/group IDs
and /etc/subuid + /etc/subgid allocations. The administrator should confirm
it is also unused in any centrally managed allocations, then copy/paste:
EOF
			printf '  sudo usermod --add-subuids %s --add-subgids %s -- %q\n' \
				"${_range}" "${_range}" "${_login}" >&2
		else
			echo 'Cannot suggest a range: account/allocation lookup failed or no space remains above visible IDs; ask your administrator to choose one.' >&2
		fi
		cat >&2 <<'EOF'

After the change, verify both maps:
  podman unshare cat /proc/self/uid_map /proc/self/gid_map
Then retry the build. Steps:
https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/troubleshooting.md#required-build-uidgid-mappings
EOF
		exit 1
	fi
fi

# ── 2. nvm ────────────────────────────────────────────────────────────────────
NVM_DIR="${NVM_DIR:-$HOME/.nvm}"

if [[ -s "${NVM_DIR}/nvm.sh" ]]; then
	# shellcheck disable=SC1090,SC1091
	source "${NVM_DIR}/nvm.sh" --no-use

	# nvm version
	NVM_INSTALLER_VERSION="$(nvm --version 2>/dev/null || echo "0.42.0")"

	# All installed Node versions (strip the 'v' prefix)
	ALL_NODE_VERSIONS="$(
		nvm ls --no-colors 2>/dev/null |
			grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+' |
			sed 's/^v//' |
			sort -V |
			uniq |
			tr '\n' ' ' |
			xargs
	)"

	# Default/current version
	NODE_DEFAULT="$(
		nvm version default 2>/dev/null | sed 's/^v//' ||
			nvm version current 2>/dev/null | sed 's/^v//' ||
			echo "20"
	)"

	# Cap the set baked into the image. Each installed Node version is a
	# fresh ~80 MB layer plus npm cache; a user with a decade of legacy
	# projects can easily have 16 versions on their host, and including
	# them all blows the image past 11 GB and the build past an hour.
	# Default: keep the N latest distinct majors plus the default. The
	# user opts in to the full list with NODE_VERSIONS_MAX=all.
	NODE_VERSIONS_MAX="${NODE_VERSIONS_MAX:-3}"
	if [[ "${NODE_VERSIONS_MAX}" = "all" ]]; then
		NODE_VERSIONS="${ALL_NODE_VERSIONS}"
	else
		# Group by major version, keep the latest patch in each, take the
		# newest N majors plus the default. Awk handles the grouping in a
		# single pass over the sorted list to avoid spawning more shells.
		NODE_VERSIONS="$(
			printf '%s\n' "${ALL_NODE_VERSIONS}" | tr ' ' '\n' |
				awk -F. '
					NF >= 1 && $1 != "" {
						# Track the latest version per major (input is
						# already sort -V ascending, so the last seen
						# entry for each major is the winner).
						by_major[$1] = $0
					}
					END {
						# Emit majors descending, take top N.
						n = 0
						for (m in by_major) majors[++n] = m+0
						# Simple descending sort on majors[].
						for (i = 1; i <= n; i++) {
							for (j = i+1; j <= n; j++) {
								if (majors[j] > majors[i]) {
									t = majors[i]; majors[i] = majors[j]; majors[j] = t
								}
							}
						}
						limit = (n < '"${NODE_VERSIONS_MAX}"') ? n : '"${NODE_VERSIONS_MAX}"'
						for (i = 1; i <= limit; i++) print by_major[majors[i]]
					}
				' | tr '\n' ' ' | xargs
		)"
		# Always include the default version (it may be in an older major
		# the cap dropped — keep it so `node` without nvm switching works).
		if [[ -n "${NODE_DEFAULT}" ]] && [[ " ${NODE_VERSIONS} " != *" ${NODE_DEFAULT} "* ]]; then
			NODE_VERSIONS="${NODE_VERSIONS} ${NODE_DEFAULT}"
		fi
	fi

	echo "→ nvm installer:        ${NVM_INSTALLER_VERSION}"
	echo "→ Node versions (host): ${ALL_NODE_VERSIONS}"
	if [[ "${NODE_VERSIONS}" != "${ALL_NODE_VERSIONS}" ]]; then
		echo "→ Node versions (image, capped at ${NODE_VERSIONS_MAX}): ${NODE_VERSIONS}"
		echo "  (set NODE_VERSIONS_MAX=all to include every host version)"
	else
		echo "→ Node versions (image): ${NODE_VERSIONS}"
	fi
	echo "→ Node default:         ${NODE_DEFAULT}"
else
	echo "⚠️  nvm not found at ${NVM_DIR} — using Node 20 LTS as default"
	NVM_INSTALLER_VERSION="0.42.0"
	NODE_VERSIONS="20"
	NODE_DEFAULT="20"
fi

# ── 3. uv ─────────────────────────────────────────────────────────────────────
if command -v uv &>/dev/null; then
	UV_VERSION="$(uv --version 2>/dev/null | awk '{print $2}')"
	echo "→ uv version: ${UV_VERSION}"
else
	UV_VERSION="latest"
	echo "⚠️  uv not found locally — will install latest in container"
fi

# ── 4. Go ──────────────────────────────────────────────────────────────────
if command -v go &>/dev/null; then
	# local: the go.mod of a RiotBox checkout can ask for a newer Go, which an
	# older one would download and report instead of itself.
	GO_VERSION="$(GOTOOLCHAIN=local go version | awk '{print $3}' | sed 's/^go//')"
	echo "→ Go version: ${GO_VERSION}"
else
	GO_VERSION=""
	echo "⚠️  Go not found locally — skipping in container"
fi

# ── 5. Rust ────────────────────────────────────────────────────────────────
if command -v rustup &>/dev/null; then
	RUST_TOOLCHAINS="$(
		rustup toolchain list |
			sed 's/-.*//' |
			sort -V |
			uniq |
			tr '\n' ' ' |
			xargs
	)"
	echo "→ Rust toolchains: ${RUST_TOOLCHAINS}"
else
	RUST_TOOLCHAINS=""
	echo "⚠️  rustup not found locally — skipping Rust in container (set RUST_TOOLCHAINS to override)"
fi

# ── 6. Ruby / RVM ─────────────────────────────────────────────────────────
if [[ -s "${HOME}/.rvm/scripts/rvm" ]]; then
	# RVM scripts reference unbound variables and return non-zero exit codes
	# during normal operation; disable -e and -u for all rvm interactions
	set +eu
	# shellcheck disable=SC1091
	source "${HOME}/.rvm/scripts/rvm" 2>/dev/null

	RUBY_VERSIONS="$(
		rvm list strings 2>/dev/null |
			sed 's/^ruby-//' |
			sort -V |
			uniq |
			tr '\n' ' ' |
			xargs
	)"
	RUBY_DEFAULT="$(
		rvm alias show default 2>/dev/null | sed 's/^ruby-//' || echo "${RUBY_VERSIONS%% *}"
	)"
	set -eu
	echo "→ Ruby versions: ${RUBY_VERSIONS}"
	echo "→ Ruby default:  ${RUBY_DEFAULT}"
else
	RUBY_VERSIONS=""
	RUBY_DEFAULT=""
	echo "⚠️  RVM not found — skipping Ruby in container"
fi

# ── Writable build context ───────────────────────────────────────────────────
# build.sh must write configs/ into the Docker build context and pass that
# context to `${CONTAINER_CMD} build`. When RiotBox is installed system-wide
# (rpm/deb → /opt/riotbox, root-owned) the install tree is read-only for the
# user, so we stage a throwaway copy of the app tree in a writable temp dir and
# build from there. When PROJECT_DIR is writable (rootless install or the dev
# repo) we build in place exactly as before.
if [[ -w "${PROJECT_DIR}" ]]; then
	BUILD_CONTEXT="${PROJECT_DIR}"
else
	BUILD_CONTEXT="$(mktemp -d "${TMPDIR:-/tmp}/riotbox-build.XXXXXX")"
	trap 'chmod -R u+w "${BUILD_CONTEXT}" 2>/dev/null; rm -rf "${BUILD_CONTEXT}"' EXIT
	cp -a "${PROJECT_DIR}/." "${BUILD_CONTEXT}/"
	# cp -a propagates the (read-only) source mode onto the staging copy; force
	# it writable so configs/ regeneration and cleanup work regardless of the
	# install tree's permissions.
	chmod -R u+w "${BUILD_CONTEXT}"
	echo "→ Install tree is read-only; staging build context at ${BUILD_CONTEXT}"
fi

# ── 7. Collect tool configs into configs/ (never secrets) ─────────────────────
CONFIGS_DIR="${BUILD_CONTEXT}/configs"
rm -rf "${CONFIGS_DIR}"
mkdir -p "${CONFIGS_DIR}"

copy_if_exists() {
	local src="$1" dst_name="$2"
	if [[ -f "${src}" ]]; then
		mkdir -p "${CONFIGS_DIR}/$(dirname "${dst_name}")"
		cp "${src}" "${CONFIGS_DIR}/${dst_name}"
		echo "  ✓ ${src} → configs/${dst_name}"
	fi
}

# Copy a config file, stripping lines matching a credential pattern (if one
# is given) and the userinfo from every URL. Index URLs carry credentials as
# scheme://user:token@host, on a line that also holds the index the config
# needs, so the URL is rewritten rather than the line dropped. A dropped
# username (ssh://git@host) costs nothing: no SSH keys reach the container.
# Usage: strip_and_copy <src> <dst_name> [grep-extended-pattern]
strip_and_copy() {
	local src="$1" dst_name="$2" pattern="${3:-}"
	if [[ -f "${src}" ]]; then
		mkdir -p "${CONFIGS_DIR}/$(dirname "${dst_name}")"
		# grep exits 1 when every line matched; only >1 is an error.
		{ if [[ -n "${pattern}" ]]; then grep -vE "${pattern}" "${src}" || (($? == 1)); else cat "${src}"; fi; } |
			sed -E 's#://[^/@[:space:]"'\'']+@#://#g' >"${CONFIGS_DIR}/${dst_name}"
		echo "  ✓ ${src} → configs/${dst_name} (credentials stripped)"
	fi
}

echo "→ Collecting tool configs..."
# .npmrc: strip auth tokens — never bake registry credentials into the image
strip_and_copy "${HOME}/.npmrc" ".npmrc" '(_authToken|_auth|_password)='
# pip.conf: strip passwords and client certs
strip_and_copy "${HOME}/.pip/pip.conf" ".pip/pip.conf" '^\s*(password|client.cert)\s*='
strip_and_copy "${HOME}/.config/pip/pip.conf" ".config/pip/pip.conf" '^\s*(password|client.cert)\s*='
# .gitconfig is intentionally NOT copied — it often contains GPG signing,
# credential helpers, and user identity that don't belong in the riotbox.
# Git settings are baked by the Containerfile instead.
# The image's core.excludesFile names ~/.gitignore_global; a host without one
# gets the shipped stub so agents still skip OS, editor, and secret files.
if [[ -f "${HOME}/.gitignore_global" ]]; then
	copy_if_exists "${HOME}/.gitignore_global" ".gitignore_global"
else
	cp "${PROJECT_DIR}/container/gitignore_global" "${CONFIGS_DIR}/.gitignore_global"
	echo "  ✓ container/gitignore_global → configs/.gitignore_global (no host file)"
fi
copy_if_exists "${HOME}/.editorconfig" ".editorconfig"
copy_if_exists "${HOME}/.ripgreprc" ".ripgreprc"
# cargo config: strip registry tokens
strip_and_copy "${HOME}/.cargo/config.toml" ".cargo/config.toml" '^\s*token\s*='

# uv config: index credentials live only in URLs
strip_and_copy "${HOME}/.config/uv/uv.toml" ".config/uv/uv.toml"

# Ensure COPY in Containerfile never fails on an empty dir
touch "${CONFIGS_DIR}/.keep"

# ── 8. Pre-build summary ──────────────────────────────────────────────────────
# The build can run for an hour and produce an 11 GB image when the host has
# a long nvm history + Rust + Ruby. Print a one-screen summary so a fresh
# user can see what's going to be installed and bail out (^C) before the
# long step kicks off. Skipped under RIOTBOX_NONINTERACTIVE_BUILD=1, used by
# CI and the rpm/deb post-install path.
echo ""
echo "══════════════════════════════════════════════════════"
echo "  Build plan — review before continuing"
echo "══════════════════════════════════════════════════════"
echo "  Image:           ${IMAGE_NAME}"
echo "  Runtime:         ${CONTAINER_CMD}"
echo "  Node versions:   ${NODE_VERSIONS:-(none)}"
echo "  Node default:    ${NODE_DEFAULT:-(none)}"
echo "  uv:              ${UV_VERSION}"
echo "  Go:              ${GO_VERSION:-(skipped — not on host)}"
echo "  Rust toolchains: ${RUST_TOOLCHAINS:-(skipped — not on host)}"
echo "  Ruby versions:   ${RUBY_VERSIONS:-(skipped — set RUBY_VERSIONS or install RVM to enable)}"
if [[ "${RIOTBOX_DIAGRAMS:-0}" = "1" ]]; then
	_diagrams="chromium + mmdc (opt-in)"
else
	_diagrams="(skipped — set RIOTBOX_DIAGRAMS=1 to include)"
fi
echo "  Diagram tools:   ${_diagrams}"
if [[ "${RIOTBOX_GH_GLAB}" = "1" ]]; then
	_gh_glab="gh + glab"
else
	_gh_glab="(skipped — set RIOTBOX_GH_GLAB=1 to include)"
fi
echo "  Forge CLIs:      ${_gh_glab}"
echo ""
echo "  Expected runtime: 15–60 min on a clean host. Heavier with many"
echo "  Node versions, full Rust toolchains, or RVM Ruby builds (compiled"
echo "  from source). Expected image size: 4–11 GB depending on toolchain"
echo "  selection. Subsequent builds reuse layer cache and are much faster."
echo ""

if [[ "${RIOTBOX_NONINTERACTIVE_BUILD:-}" != 1 ]] && [[ -t 0 ]]; then
	printf "  Proceed with build? [Y/n] "
	if ! read -r _proceed; then
		echo
		_proceed=n
	fi
	if [[ "${_proceed}" =~ ^[Nn] ]]; then
		echo "  Aborted by user." >&2
		exit 1
	fi
fi

# ── 9. Container build ────────────────────────────────────────────────────────
echo ""
echo "══════════════════════════════════════════════════════"
echo "  Building image: ${IMAGE_NAME}"
echo "══════════════════════════════════════════════════════"

# Image format defaults to whatever the runtime picks (podman: OCI,
# docker: docker v2s2). The Containerfile achieves pipefail via explicit
# `bash -o pipefail -c` in each RUN that uses pipes, not via the
# Dockerfile-only SHELL directive — that way nothing has to override the
# format to silence "SHELL is not supported for OCI image format".

# CONTAINER_EXTRA_ARGS is split on whitespace on purpose so it can carry
# several flags. It is not a trust boundary: it comes from the environment of
# the user running the build, who can run the engine directly anyway. The cost
# is that a single argument containing spaces cannot be passed through it.
# shellcheck disable=SC2086
${CONTAINER_CMD} build \
	${CONTAINER_EXTRA_ARGS:-} \
	--label "org.opencontainers.image.version=${VERSION}" \
	--label "org.opencontainers.image.title=riotbox" \
	--build-arg "HOST_UID=${HOST_UID}" \
	--build-arg "HOST_GID=${HOST_GID}" \
	--build-arg "NVM_INSTALLER_VERSION=${NVM_INSTALLER_VERSION}" \
	--build-arg "NODE_VERSIONS=${NODE_VERSIONS}" \
	--build-arg "NODE_DEFAULT=${NODE_DEFAULT}" \
	--build-arg "UV_VERSION=${UV_VERSION}" \
	--build-arg "GO_VERSION=${GO_VERSION}" \
	--build-arg "RUST_TOOLCHAINS=${RUST_TOOLCHAINS}" \
	--build-arg "RUBY_VERSIONS=${RUBY_VERSIONS}" \
	--build-arg "RUBY_DEFAULT=${RUBY_DEFAULT}" \
	--build-arg "RIOTBOX_DIAGRAMS=${RIOTBOX_DIAGRAMS:-0}" \
	--build-arg "RIOTBOX_GH_GLAB=${RIOTBOX_GH_GLAB}" \
	--build-arg "LLM_TOOL_UPDATE=${LLM_TOOL_UPDATE:-0}" \
	--progress=plain \
	-t "${IMAGE_NAME}" \
	-f "${BUILD_CONTEXT}/Containerfile" \
	"${BUILD_CONTEXT}"

echo ""
echo "✅  Done. Image '${IMAGE_NAME}' is ready."
echo ""
echo "Quick start:"
echo "  riotbox run \"implement the feature in SPEC.md\""
echo "  riotbox shell"
