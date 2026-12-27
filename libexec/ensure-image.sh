#!/usr/bin/env bash
# shellcheck disable=SC2154  # required env — set by the caller (bin/riotbox)
set -euo pipefail
# Verify the container image exists before launching. On a terminal, build a
# missing image (build.sh asks first) and continue; otherwise fail with the
# command to run.
# Required env: CONTAINER_CMD, IMAGE_NAME, RIOTBOX_DIR

if ! command -v "${CONTAINER_CMD}" >/dev/null 2>&1; then
	echo "ERROR: no container runtime found (podman or docker). Run 'riotbox setup'." >&2
	exit 1
fi

if ! err_file="$(mktemp 2>/dev/null)"; then
	echo "ERROR: cannot create temporary files (is ${TMPDIR:-/tmp} writable?)." >&2
	exit 1
fi
trap 'rm -f "${err_file}"' EXIT

# image_present: status 0 when IMAGE_NAME exists bare or as localhost/IMAGE_NAME,
# 1 when it does not. Judged by the engine's exit status, not by empty output:
# an unreachable engine is not a missing image, so it exits the script with
# the engine's own error instead.
image_present() {
	local ref ids
	for ref in "${IMAGE_NAME}" "localhost/${IMAGE_NAME}"; do
		if ! ids="$("${CONTAINER_CMD}" images -q "${ref}" 2>"${err_file}")"; then
			echo "ERROR: '${CONTAINER_CMD} images' failed:" >&2
			cat "${err_file}" >&2
			echo "Run 'riotbox doctor' for the fix." >&2
			exit 1
		fi
		[[ -z "${ids}" ]] || return 0
	done
	return 1
}

missing="ERROR: Image '${IMAGE_NAME}' not found. Run 'riotbox setup' (or 'riotbox build')."

# shellcheck disable=SC2310 # image_present exits on engine failure itself
if image_present; then
	exit 0
fi

# Never build unattended: scripts and CI keep the plain error. build.sh prompts
# on stdout and reads stdin, so all three streams must be the terminal or the
# prompt would be hidden while the read waits.
if [[ ! -t 0 || ! -t 1 || ! -t 2 ]]; then
	echo "${missing}" >&2
	exit 1
fi

echo "Image '${IMAGE_NAME}' is not built yet. Building it now; you can decline at the prompt below." >&2
# Forced to 0 so a launch-triggered build always asks first, even when the user
# set RIOTBOX_NONINTERACTIVE_BUILD=1 for explicit 'riotbox build' runs.
RIOTBOX_NONINTERACTIVE_BUILD=0 "${RIOTBOX_DIR}/scripts/build.sh" || {
	rc=$?
	# 75 = build.sh found another build of this image running and said so; the
	# image is on its way, so "not found" would contradict it.
	if [[ "${rc}" -ne 75 ]]; then
		echo "${missing}" >&2
	fi
	exit "${rc}"
}

# Re-check: a build that tagged something other than IMAGE_NAME must not let
# the launch continue into an obscure engine error.
# shellcheck disable=SC2310 # image_present exits on engine failure itself
if image_present; then
	exit 0
fi
echo "${missing}" >&2
exit 1
