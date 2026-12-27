#!/usr/bin/env bash
# Helpers for suites about a project another session replaces by a link while
# a launch runs, at the moment SWAP_AT names.
set -euo pipefail

# mount_pins_setup
#   Make TMP (removed on exit) with the project P and the host directory
#   VICTIM, and an environment in which launch() runs libexec/launch.sh.
#   PATH and CONTAINER_CMD lead to stubs that call bin/swap with their name
#   first, so SWAP_AT=<name> swaps when that program is first used:
#     podman   `run` (SWAP_AT=run) plays the container; logs to STUB_LOG
#              (STUB_ENV and STUB_PATH: BASH_ENV and a PATH entry in it)
#     podman   `unshare` runs the command as its user namespace would, with
#              IN_UNSHARE set (`info` prints STUB_INFO); UNSHARE_FAIL is its own failure (status 125)
#     chcon    logs "<cwd>|<args>" to CHCON_LOG, "unshare:" before it inside
#              `podman unshare`; prints CHCON_ERR, or outside of it also
#              CHCON_USER_ERR, and fails
#     find     real; with UNLABELLED set, -context is true for every entry whose
#              name does not match that pattern (no SELinux is needed)
#     od       real (SESSION_ID, just before the engine flags are built)
mount_pins_setup() {
	local real
	TMP="$(mktemp -d)"
	TMP="$(realpath "${TMP}")"
	trap 'rm -rf "${TMP}"' EXIT
	# shellcheck source=tests/lib/launch-test-env.sh
	source "$(dirname "${BASH_SOURCE[0]}")/launch-test-env.sh"
	riotbox_test_isolate_env "${TMP}"
	unset SESSION_BRANCH
	P="${TMP}/parent/proj" VICTIM="${TMP}/private"
	mkdir -p "${P}" "${VICTIM}" "${TMP}/home" "${TMP}/bin" "${TMP}/tree"
	echo x >"${P}/project-file"
	echo x >"${VICTIM}/secret"
	export TMP P VICTIM SWAP="${P}" SWAP_AT="" STUB_LOG="${TMP}/run.log" CHCON_LOG="${TMP}/chcon.log"
	# SELinux is off, whatever the host has.
	export RIOTBOX_SELINUXFS="${TMP}/no-selinux"
	export HOME="${TMP}/home" XDG_DATA_HOME="${TMP}/data" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
	ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
	export ROOT_DIR CONTAINER_CMD="${TMP}/bin/podman" IMAGE_NAME=riotbox RIOTBOX_PROJECTS="${P}"
	real="$(command -v od)"
	cat >"${TMP}/bin/swap" <<'STUB'
#!/bin/bash
[[ "$1" == now || "$1" == "${SWAP_AT}" ]] && [[ ! -L "${SWAP}" ]] || exit 0
mv -T "${SWAP}" "${SWAP}.away" && ln -s "${VICTIM}" "${SWAP}"
STUB
	cat >"${TMP}/bin/chcon" <<'STUB'
#!/bin/bash
"${TMP}/bin/swap" chcon
printf '%s|%s\n' "${IN_UNSHARE:+unshare:}$(env pwd -P)" "$*" >>"${CHCON_LOG}"
[[ -n "${IN_UNSHARE:-}" ]] || CHCON_ERR="${CHCON_ERR:-${CHCON_USER_ERR:-}}"
[[ -z "${CHCON_ERR:-}" ]] || { echo "${CHCON_ERR}" >&2; exit 1; }
STUB
	printf '#!/bin/bash\n"%s/bin/swap" od\nexec "%s" "$@"\n' "${TMP}" "${real}" >"${TMP}/bin/od"
	real="$(command -v find)"
	cat >"${TMP}/bin/find" <<STUB
#!/bin/bash
args=()
while [[ \$# -gt 0 ]]; do
	if [[ "\$1" == -context && -n "\${UNLABELLED:-}" ]]; then
		printf '%s\n' "\$2" >>"\${TMP}/contexts"
		args+=(! -name "\${UNLABELLED}")
		shift
	else
		args+=("\$1")
	fi
	shift
done
exec "${real}" "\${args[@]}"
STUB
	# shellcheck disable=SC2016 # expands in the stub
	printf '#!/bin/bash\necho "image entrypoint: $1"; shift; exec "$@"\n' >"${TMP}/bin/image-entry"
	cat >"${TMP}/bin/podman" <<'STUB'
#!/bin/bash
if [[ "$1 ${2:-}" == "image inspect" ]]; then
	[[ -z "${STUB_INSPECT_FAIL:-}" ]] || exit 125
	[[ -z "${STUB_ENTRYPOINT:-}" ]] || printf '%s\0' ${STUB_ENTRYPOINT}
	echo
	exit 0
fi
if [[ "$1" == unshare ]]; then
	"${TMP}/bin/swap" unshare
	[[ -z "${UNSHARE_FAIL:-}" ]] || { echo "Error: cannot set up the user namespace" >&2; exit 125; }
	shift
	IN_UNSHARE=1 exec "$@"
fi
[[ "$1" != info ]] || { echo "${STUB_INFO:-}"; exit 0; }
[[ "$1" == run ]] || exit 0
"${TMP}/bin/swap" run
printf '%s ' "$@" >"${STUB_LOG}"
swapped=/workspace/proj
[[ "${SWAP}" == "${P}" ]] || swapped=/home/llm/.claude
declare -A source_of=()
cmd=() entry=()
while [[ $# -gt 0 ]]; do
	case "$1" in
	-v)
		rest="${2#*:}"
		source_of["${rest%%:*}"]="${2%%:*}"
		shift
		;;
	--entrypoint) entry=("$2"); shift ;;
	riotbox) shift; cmd=("$@"); break ;;
	esac
	shift
done
# A container path is the directory its source leads to now.
for i in "${!cmd[@]}"; do
	[[ -z "${source_of["${cmd[i]}"]:-}" ]] || cmd[i]="$(realpath "${source_of["${cmd[i]}"]}")"
done
cd "$(realpath "${source_of[/workspace]:-${source_of[/mnt/lower]:-/}}")"
env BASH_ENV="${STUB_ENV:-}" PATH="${STUB_PATH:+${STUB_PATH}:}${PATH}" "${entry[@]}" "${cmd[@]}" 2>&1 | sed "s#${VICTIM} is not#${swapped} is not#"
exit "${PIPESTATUS[0]}"
STUB
	chmod +x "${TMP}"/bin/*
}

# swap_now, swap_back — do the swap at once; undo it.
swap_now() { "${TMP}/bin/swap" now; }
swap_back() {
	[[ -L "${SWAP}" ]] || return 0
	rm "${SWAP}"
	mv -T "${SWAP}.away" "${SWAP}"
}

# launch [NAME=value]
#   Launch a session whose command prints what it finds and exits 7. Sets rc
#   and out. The logs are those of this launch.
# shellcheck disable=SC2016,SC2034 # expands in the session; rc and out are for the caller
launch() {
	rc=0
	rm -f "${STUB_LOG}" "${CHCON_LOG}"
	: >"${CHCON_LOG}"
	out="$(env "$@" PATH="${TMP}/bin:${PATH}" bash "${ROOT_DIR}/libexec/launch.sh" \
		bash -c 'echo "agent sees: $(echo *)"; exit 7' 2>&1 </dev/null)" || rc=$?
}
