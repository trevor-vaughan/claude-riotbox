#!/usr/bin/env bash
# scripts/lib/cache-volumes.sh — the package-cache named volumes, in one place.
#
# Sourced by scripts/detect-mounts.sh (which mounts them) and by the session
# removal scripts (which delete a session's project-scope volumes). Keeping
# one list means removal can never name a volume the launch did not create.
#
# Each entry is "<tool> <path under /home/llm>". The volume is named
# riotbox-cache-<scope part><tool> (see RIOTBOX_CACHE_SCOPE in detect-mounts.sh).
#
# Named volumes get container_file_t labelling automatically, which avoids the
# SELinux relabeling penalty of bind mounts with :z. The tradeoff is that the
# caches are not shared with the host.
# shellcheck disable=SC2034 # read by the scripts that source this file
CACHE_VOLUMES=(
	"npm          .npm"
	"cargo        .cargo/registry"
	"go           go/pkg"
	"pip          .cache/pip"
	"uv           .cache/uv"
	"bundler      .bundle/cache"
	"m2           .m2/repository"
	"gradle       .gradle/caches"
	"bun          .bun/install"
	# opencode installs its configured plugins (npm + git) here via `bun
	# install` at startup. Persisting it across sessions means the ~15s
	# cold install happens once; later sessions resolve plugins from the
	# warm cache in ~2s, offline. Built inside the container, so the native
	# deps match the container platform regardless of the host OS.
	"opencode     .cache/opencode"
)

# cache_project_hash <session-key>
#   Print the <h> of RIOTBOX_CACHE_SCOPE=project's riotbox-cache-project-<h>-<tool>
#   volume names: the first 16 hex of the key's SHA-256. The launch and the
#   removal must agree on it, so both call this.
cache_project_hash() {
	# shellcheck disable=SC2312 # sha256sum and cut cannot fail on in-memory input
	printf '%s' "$1" | sha256sum | cut -c1-16
}

# remove_cache_volumes <session-key>
#   Delete the project-scope cache volumes of a removed session; call it only
#   after the session's directories are gone. Only the exact names
#   riotbox-cache-project-<h>-<tool> for the tools in CACHE_VOLUMES are
#   removed, so shared and named-scope volumes, another session's volumes and
#   look-alikes are never touched. Volumes are optional cleanup: a failed
#   listing (engine missing or down) or a refused removal (a container still
#   mounts the volume) is a warning on stderr and returns 0, because the
#   session itself is already removed.
remove_cache_volumes() {
	local engine="${CONTAINER_CMD:-podman}" prefix listed name entry tool
	prefix="riotbox-cache-project-$(cache_project_hash "$1")-"
	if ! listed="$("${engine}" volume ls --filter "name=^${prefix}" --format '{{.Name}}' 2>&1)"; then
		echo "WARNING: could not list cache volumes with ${engine}; any ${prefix}* volumes were left in place: ${listed}" >&2
		return 0
	fi
	for entry in "${CACHE_VOLUMES[@]}"; do
		read -r tool _ <<<"${entry}"
		name="${prefix}${tool}"
		if grep -qxF -- "${name}" <<<"${listed}" && ! "${engine}" volume rm "${name}" >/dev/null 2>&1; then
			echo "WARNING: could not remove cache volume ${name} (in use?); remove it with: ${engine} volume rm ${name}" >&2
		fi
	done
}
