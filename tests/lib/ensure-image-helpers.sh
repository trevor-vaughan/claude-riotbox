#!/usr/bin/env bash
# Fixtures for tests/ensure-image.venom.yml: a fake container engine and a fake
# RIOTBOX_DIR whose scripts/build.sh is a stub, so libexec/ensure-image.sh can
# be driven through every branch without a real engine or a real build.
set -euo pipefail

# ei_setup <dir>
#   Exports CONTAINER_CMD (the fake engine), RIOTBOX_DIR (the fake tree),
#   IMAGE_NAME=riotbox and EI_STATE (where the fakes keep their state).
#   Fake engine, `images -q <ref>`:
#     EI_ENGINE_FAIL set     -> error on stderr, exit 125
#     EI_ENGINE_WARN set     -> a warning on stderr, then normal behaviour
#     ${EI_STATE}/built      -> prints an image ID for <ref>
#     EI_LOCALHOST_ONLY set  -> the ID is printed only for localhost/<name>
#   Stub build.sh: touches ${EI_STATE}/build-ran and records the IMAGE_NAME and
#   RIOTBOX_NONINTERACTIVE_BUILD it saw in ${EI_STATE}/build-image and
#   ${EI_STATE}/build-noninteractive; with EI_BUILD_DECLINE set prints
#   "Aborted by user." to stderr and exits 1 without building; exits 3 with
#   EI_BUILD_FAIL set; creates ${EI_STATE}/built unless EI_BUILD_NO_IMAGE is set.
ei_setup() {
	local dir="$1"
	export EI_STATE="${dir}/state"
	export RIOTBOX_DIR="${dir}/tree"
	export IMAGE_NAME="riotbox"
	mkdir -p "${EI_STATE}" "${RIOTBOX_DIR}/scripts" "${dir}/bin"
	cat >"${dir}/bin/podman" <<'FAKE'
#!/usr/bin/env bash
[[ "$1" == images ]] || exit 2
if [[ -n "${EI_ENGINE_FAIL:-}" ]]; then
	echo "Error: cannot connect to Podman socket" >&2
	exit 125
fi
if [[ -n "${EI_ENGINE_WARN:-}" ]]; then
	echo "WARN[0000] some cgroup warning" >&2
fi
ref="${3:-}"
if [[ -f "${EI_STATE}/built" ]]; then
	if [[ -z "${EI_LOCALHOST_ONLY:-}" || "${ref}" == localhost/* ]]; then
		echo 0123456789ab
	fi
fi
FAKE
	cat >"${RIOTBOX_DIR}/scripts/build.sh" <<'FAKE'
#!/usr/bin/env bash
touch "${EI_STATE}/build-ran"
printf '%s' "${IMAGE_NAME:-}" >"${EI_STATE}/build-image"
printf '%s' "${RIOTBOX_NONINTERACTIVE_BUILD:-unset}" >"${EI_STATE}/build-noninteractive"
if [[ -n "${EI_BUILD_DECLINE:-}" ]]; then
	echo "Aborted by user." >&2
	exit 1
fi
[[ -z "${EI_BUILD_FAIL:-}" ]] || exit 3
[[ -n "${EI_BUILD_NO_IMAGE:-}" ]] || touch "${EI_STATE}/built"
FAKE
	chmod +x "${dir}/bin/podman" "${RIOTBOX_DIR}/scripts/build.sh"
	export CONTAINER_CMD="${dir}/bin/podman"
}
