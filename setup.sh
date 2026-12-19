#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# setup.sh — Rootless install from a checkout, then `riotbox setup`.
# Installs the riotbox command (the same as ./install.sh), then hands off to the
# installed `riotbox setup`, which checks and configures the host and builds
# the image. Idempotent — safe to re-run; skips what's already done.
#
# Options:
#   --yes       Accept every prompt here and in `riotbox setup` (which never runs
#               podman system reset or the metacopy change); needs --build or
#               --binary
#   --no-image  Skip the image build step
#   --build     Get riotbox-core by compiling it here (needs Go)
#   --binary    Get riotbox-core by downloading the signed release binary
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

for arg in "$@"; do
	case "${arg}" in
	--help | -h)
		sed -n '3,/^# ──*$/p' "${BASH_SOURCE[0]}" | sed '$d; s/^# \{0,1\}//'
		exit 0
		;;
	*) ;;
	esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/env-bool.sh
source "${SCRIPT_DIR}/scripts/lib/env-bool.sh"
# shellcheck disable=SC2310 # it has already said why it failed
env_bool_check RIOTBOX_SETUP_YES RIOTBOX_SETUP_NO_IMAGE RIOTBOX_DOCTOR_QUIET RIOTBOX_DOCTOR_JSON RIOTBOX_DOCTOR_FIRST_FAIL || exit 1
AUTO_YES=""
[[ "${RIOTBOX_SETUP_YES:-}" != 1 ]] || AUTO_YES=1
SKIP_IMAGE=""
[[ "${RIOTBOX_SETUP_NO_IMAGE:-}" != 1 ]] || SKIP_IMAGE=1
CORE_FLAG=""

for arg in "$@"; do
	case "${arg}" in
	--yes) AUTO_YES=1 ;;
	--no-image) SKIP_IMAGE=1 ;;
	--build | --binary)
		if [[ -n "${CORE_FLAG}" ]]; then
			echo "ERROR: give exactly one of --build or --binary." >&2
			exit 1
		fi
		CORE_FLAG="${arg}"
		;;
	*)
		echo "ERROR: unknown option: ${arg}" >&2
		exit 1
		;;
	esac
done

if [[ -n "${AUTO_YES}" ]] && [[ -z "${CORE_FLAG}" ]]; then
	echo "ERROR: --yes needs --build or --binary: setup will not choose how to get riotbox-core for you." >&2
	exit 1
fi

# ── Colors and symbols ───────────────────────────────────────────────────────
if [[ -t 1 ]] && [[ -z "${AUTO_YES}" ]]; then
	GREEN='\033[0;32m'
	YELLOW='\033[0;33m'
	RED='\033[0;31m'
	BOLD='\033[1m'
	RESET='\033[0m'
else
	GREEN='' YELLOW='' RED='' BOLD='' RESET=''
fi

ok() { echo -e "  ${GREEN}[ok]${RESET}  $*"; }
warn() { echo -e "  ${YELLOW}[!!]${RESET}  $*"; }
fail() { echo -e "  ${RED}[XX]${RESET}  $*"; }
step() { echo -e "\n${BOLD}$*${RESET}"; }

ask_yn() {
	local prompt="$1" default="${2:-n}"
	if [[ -n "${AUTO_YES}" ]]; then
		return 0
	fi
	if [[ "${default}" = "y" ]]; then
		printf "  %s [Y/n] " "${prompt}"
	else
		printf "  %s [y/N] " "${prompt}"
	fi
	# EOF (Ctrl-D, closed stdin) declines; only an empty line takes the default.
	if read -r answer; then
		answer="${answer:-${default}}"
	else
		echo ""
		answer="n"
	fi
	[[ "${answer}" =~ ^[Yy] ]]
}

# ─────────────────────────────────────────────────────────────────────────────
echo -e "${BOLD}RiotBox install${RESET}"
echo "Installs the riotbox command, then runs \`riotbox setup\`."
echo ""

# ── Install CLI ─────────────────────────────────────────────────────────────
step "Install CLI"

# The installer lays the app tree into $XDG_DATA_HOME/riotbox and symlinks the
# entrypoint into ~/.local/bin. It always targets XDG (no custom dir).
BIN_DIR="${HOME}/.local/bin"
ENTRYPOINT="${BIN_DIR}/riotbox"
DATA_DIR="${XDG_DATA_HOME:-${HOME}/.local/share}/riotbox"

# An install is current only when the installed tree is this checkout's version
# and carries a riotbox-core that matches it. The core check runs the installed
# tree's own library (it resolves paths relative to itself). A tree without that
# library predates riotbox-core and cannot have a usable binary.
INSTALL_STALE=""
INSTALL_LINKED=""
# shellcheck disable=SC2312 # readlink failure means the symlink is missing; handled by the else branch
if [[ -L "${ENTRYPOINT}" ]] && [[ "$(readlink -f "${ENTRYPOINT}")" = "${DATA_DIR}/bin/riotbox" ]]; then
	INSTALL_LINKED=1
	INSTALLED_VERSION="$(cat "${DATA_DIR}/VERSION" 2>/dev/null)" || INSTALLED_VERSION="unknown"
	CHECKOUT_VERSION="$(cat "${SCRIPT_DIR}/VERSION" 2>/dev/null)" || CHECKOUT_VERSION="unknown"
	if [[ ! -f "${DATA_DIR}/scripts/lib/riotbox-core.sh" ]]; then
		INSTALL_STALE="the installed tree has no riotbox-core support"
	elif [[ "${INSTALLED_VERSION}" != "${CHECKOUT_VERSION}" ]]; then
		INSTALL_STALE="installed version ${INSTALLED_VERSION} differs from this checkout's ${CHECKOUT_VERSION}"
	# VERSION only changes at release, so a checkout tracking main also needs a
	# content comparison. A tree with no stamp predates it and counts as differing.
	elif ! CHECKOUT_STAMP="$("${SCRIPT_DIR}/install.sh" --print-stamp)"; then
		INSTALL_STALE="could not compute this checkout's content stamp"
	elif [[ "$(cat "${DATA_DIR}/.riotbox-stamp" 2>/dev/null)" != "${CHECKOUT_STAMP}" ]]; then
		INSTALL_STALE="installed copy differs from this checkout"
	else
		# shellcheck source=scripts/lib/riotbox-core.sh
		# shellcheck disable=SC2310 # riotbox_core_problem prints a reason; its status is not the signal
		INSTALL_STALE="$(source "${DATA_DIR}/scripts/lib/riotbox-core.sh" && riotbox_core_problem)" ||
			INSTALL_STALE="could not check the installed riotbox-core"
	fi
fi

INSTALL_DONE=""
if [[ -n "${INSTALL_LINKED}" ]] && [[ -z "${INSTALL_STALE}" ]]; then
	ok "riotbox already installed (${ENTRYPOINT} -> ${DATA_DIR}/bin/riotbox)"
	INSTALL_DONE=1
else
	if [[ -n "${INSTALL_STALE}" ]]; then
		warn "riotbox installed but out of date: ${INSTALL_STALE}"
	fi
	echo "  This installs the app tree to ${DATA_DIR} and the 'riotbox' command to ${BIN_DIR}/."
	# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
	if ask_yn "Install?" "y"; then
		if [[ -z "${CORE_FLAG}" ]]; then
			printf "  Get riotbox-core by [b]uilding it here (needs Go) or downloading the signed [r]elease binary? [b/r] "
			read -r core_answer || core_answer=""
			case "${core_answer}" in
			b | B) CORE_FLAG=--build ;;
			r | R) CORE_FLAG=--binary ;;
			*)
				fail "No choice made; run ./install.sh --build or --binary when ready."
				;;
			esac
		fi
		if [[ -n "${CORE_FLAG}" ]]; then
			"${SCRIPT_DIR}/install.sh" "${CORE_FLAG}"
			ok "riotbox installed (${ENTRYPOINT} -> ${DATA_DIR}/bin/riotbox)"
			INSTALL_DONE=1
		fi
	else
		warn "Skipped. Run ./install.sh --build or --binary when ready."
	fi
fi

# ── Hand off to the installed `riotbox setup` ───────────────────────────────
# Exec the tree just installed, never the first `riotbox` on PATH: a stale
# /usr/bin/riotbox from an old package would silently run old code.
if [[ -z "${INSTALL_DONE}" ]]; then
	if [[ -n "${INSTALL_STALE}" ]]; then
		fail "riotbox is installed but out of date; \`riotbox setup\` was not run. Re-run ./setup.sh when ready."
	else
		fail "riotbox is not installed, so \`riotbox setup\` cannot run. Re-run ./setup.sh when ready."
	fi
	exit 1
fi
setup_args=()
[[ -z "${AUTO_YES}" ]] || setup_args+=(--yes)
[[ -z "${SKIP_IMAGE}" ]] || setup_args+=(--no-image)
exec "${DATA_DIR}/bin/riotbox" setup "${setup_args[@]}"
