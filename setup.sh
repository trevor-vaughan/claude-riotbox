#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# setup.sh — Guided setup for RiotBox.
# Checks prerequisites, configures podman, installs the CLI, and builds the
# image. Idempotent — safe to re-run; skips what's already done.
#
# Options:
#   --yes       Accept all defaults non-interactively (needs --build or --binary)
#   --no-image  Skip the image build step
#   --build     Get riotbox-core by compiling it here (needs Go)
#   --binary    Get riotbox-core by downloading the signed release binary
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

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
	read -r answer || answer=""
	answer="${answer:-${default}}"
	[[ "${answer}" =~ ^[Yy] ]]
}

ERRORS=0
WARNINGS=0

# ─────────────────────────────────────────────────────────────────────────────
echo -e "${BOLD}RiotBox Setup${RESET}"
echo "This will check prerequisites and configure your system."
echo ""

# ── 1. Container runtime ────────────────────────────────────────────────────
step "1. Container runtime"

CONTAINER_CMD=""
if command -v podman &>/dev/null; then
	CONTAINER_CMD="podman"
	# shellcheck disable=SC2312 # version display; failure just shows empty string
	ok "podman $(podman --version | awk '{print $NF}')"
elif command -v docker &>/dev/null; then
	CONTAINER_CMD="docker"
	# shellcheck disable=SC2312 # version display; failure just shows empty string
	ok "docker $(docker --version | awk '{print $3}' | tr -d ',')"
	warn "Docker detected. Podman is recommended for rootless operation."
	WARNINGS=$((WARNINGS + 1))
else
	fail "Neither podman nor docker found."
	if command -v dnf &>/dev/null; then
		# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
		if ask_yn "Install podman via dnf?"; then
			sudo dnf install -y podman
			CONTAINER_CMD="podman"
			ok "podman installed"
		else
			fail "A container runtime is required. Install podman or docker and re-run."
			ERRORS=$((ERRORS + 1))
		fi
	elif command -v apt-get &>/dev/null; then
		# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
		if ask_yn "Install podman via apt?"; then
			sudo apt-get update && sudo apt-get install -y podman
			CONTAINER_CMD="podman"
			ok "podman installed"
		else
			fail "A container runtime is required. Install podman or docker and re-run."
			ERRORS=$((ERRORS + 1))
		fi
	else
		fail "A container runtime is required. Install podman or docker and re-run."
		ERRORS=$((ERRORS + 1))
	fi
fi

# ── 2. task ──────────────────────────────────────────────────────────────────
step "2. Command runner (task)"

if command -v task &>/dev/null; then
	# shellcheck disable=SC2312 # version display; failure just shows empty string
	ok "task $(task --version | awk '{print $NF}')"
else
	fail "task not found."
	echo "  Install from: https://taskfile.dev/installation/"
	# NOTE(security): curl-to-shell with sudo. The install script verifies
	#   SHA256 checksums internally, but a MITM could replace the script itself.
	#   Consider pinning to a known-good hash or requiring manual install.
	# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
	if ask_yn "Install task via install script?"; then
		sudo sh -c 'curl -sL https://taskfile.dev/install.sh | sh -s -- -b /usr/local/bin'
		ok "task installed"
	else
		ERRORS=$((ERRORS + 1))
	fi
fi

# ── 3. Podman-specific setup ────────────────────────────────────────────────
if [[ "${CONTAINER_CMD}" = "podman" ]]; then
	step "3. Podman configuration"

	# ── 3a. fuse-overlayfs ───────────────────────────────────────────────────
	if command -v fuse-overlayfs &>/dev/null; then
		ok "fuse-overlayfs found"
	else
		fail "fuse-overlayfs not found (required for --userns=keep-id without hangs)."
		if command -v dnf &>/dev/null; then
			# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
			if ask_yn "Install fuse-overlayfs via dnf?"; then
				sudo dnf install -y fuse-overlayfs
				ok "fuse-overlayfs installed"
			else
				ERRORS=$((ERRORS + 1))
			fi
		elif command -v apt-get &>/dev/null; then
			# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
			if ask_yn "Install fuse-overlayfs via apt?"; then
				sudo apt-get update && sudo apt-get install -y fuse-overlayfs
				ok "fuse-overlayfs installed"
			else
				ERRORS=$((ERRORS + 1))
			fi
		else
			echo "  Install fuse-overlayfs for your distribution and re-run."
			ERRORS=$((ERRORS + 1))
		fi
	fi

	# ── 3b. storage.conf ─────────────────────────────────────────────────────
	STORAGE_CONF="${HOME}/.config/containers/storage.conf"
	STORAGE_OK=false

	if [[ -f "${STORAGE_CONF}" ]]; then
		if grep -q 'fuse-overlayfs' "${STORAGE_CONF}" 2>/dev/null; then
			ok "storage.conf already configured for fuse-overlayfs"
			STORAGE_OK=true
		else
			warn "storage.conf exists but doesn't reference fuse-overlayfs."
			echo "  Current contents of ${STORAGE_CONF}:"
			sed 's/^/    /' "${STORAGE_CONF}"
			echo ""
			echo "  Recommended contents:"
			echo '    [storage]'
			echo '    driver = "overlay"'
			echo '    [storage.options.overlay]'
			echo '    mount_program = "/usr/bin/fuse-overlayfs"'
			echo '    mountopt = "metacopy=on"'
			echo ""
			# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
			if ask_yn "Overwrite with recommended config?"; then
				cat >"${STORAGE_CONF}" <<'TOML'
[storage]
driver = "overlay"

[storage.options.overlay]
mount_program = "/usr/bin/fuse-overlayfs"
mountopt = "metacopy=on"
TOML
				ok "storage.conf updated"
				STORAGE_OK=true
			else
				warn "Skipped. You may need to configure this manually."
				WARNINGS=$((WARNINGS + 1))
			fi
		fi
	else
		echo "  No storage.conf found. This file tells podman to use fuse-overlayfs."
		# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
		if ask_yn "Create ${STORAGE_CONF}?" "y"; then
			mkdir -p "$(dirname "${STORAGE_CONF}")"
			cat >"${STORAGE_CONF}" <<'TOML'
[storage]
driver = "overlay"

[storage.options.overlay]
mount_program = "/usr/bin/fuse-overlayfs"
mountopt = "metacopy=on"
TOML
			ok "storage.conf created"
			STORAGE_OK=true
		else
			warn "Skipped. Without this, container startup will hang."
			WARNINGS=$((WARNINGS + 1))
		fi
	fi

	# ── 3c. containers.conf ──────────────────────────────────────────────────
	CONTAINERS_CONF="${HOME}/.config/containers/containers.conf"

	if [[ -f "${CONTAINERS_CONF}" ]]; then
		if grep -q 'init = false' "${CONTAINERS_CONF}" 2>/dev/null; then
			ok "containers.conf already disables catatonit"
		else
			warn "containers.conf exists but doesn't disable catatonit."
			echo "  On EL10, catatonit segfaults. Recommended: add 'init = false'."
			echo ""
			# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
			if ask_yn "Append [containers] init = false?"; then
				if ! grep -q '^\[containers\]' "${CONTAINERS_CONF}" 2>/dev/null; then
					printf '\n[containers]\ninit = false\n' >>"${CONTAINERS_CONF}"
				else
					sed -i '/^\[containers\]/a init = false' "${CONTAINERS_CONF}"
				fi
				ok "containers.conf updated"
			else
				warn "Skipped. If you see catatonit crashes, add this manually."
				WARNINGS=$((WARNINGS + 1))
			fi
		fi
	else
		echo "  No containers.conf found. On EL10, catatonit (podman's init) segfaults."
		# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
		if ask_yn "Create ${CONTAINERS_CONF}?" "y"; then
			mkdir -p "$(dirname "${CONTAINERS_CONF}")"
			cat >"${CONTAINERS_CONF}" <<'TOML'
[containers]
init = false
TOML
			ok "containers.conf created"
		else
			warn "Skipped. If you see catatonit crashes, create this manually."
			WARNINGS=$((WARNINGS + 1))
		fi
	fi

	# ── 3d. podman system reset (if storage config changed) ──────────────────
	if [[ "${STORAGE_OK}" = true ]]; then
		# Check if the current storage driver matches the config
		CURRENT_DRIVER="$(podman info --format '{{.Store.GraphDriverName}}' 2>/dev/null || echo "")"
		if [[ -z "${CURRENT_DRIVER}" ]]; then
			warn "Could not query podman storage driver (podman not fully functional)."
			echo "  After setup completes, verify with: podman info --format '{{.Store.GraphDriverName}}'"
			WARNINGS=$((WARNINGS + 1))
		elif [[ "${CURRENT_DRIVER}" != "overlay" ]]; then
			warn "Podman storage driver is '${CURRENT_DRIVER}', but config says 'overlay'."
			echo "  A storage reset is needed for the new config to take effect."
			echo "  This will remove all local podman images, containers, and volumes."
			echo ""
			# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
			if [[ -n "${AUTO_YES}" ]]; then
				warn "Skipped (--yes does not auto-approve destructive operations)."
				echo "  Run manually: podman system reset --force"
				WARNINGS=$((WARNINGS + 1))
			elif ask_yn "Run 'podman system reset --force'?"; then
				podman system reset --force
				ok "Podman storage reset complete"
			else
				warn "Skipped. You may need to run 'podman system reset --force' manually."
				WARNINGS=$((WARNINGS + 1))
			fi
		else
			ok "Podman storage driver is already 'overlay'"
		fi
	fi

	# ── 3e. Kernel metacopy (optional) ───────────────────────────────────────
	METACOPY_PATH="/sys/module/overlay/parameters/metacopy"
	if [[ -f "${METACOPY_PATH}" ]]; then
		METACOPY_CURRENT="$(cat "${METACOPY_PATH}" 2>/dev/null || echo "N")"
		if [[ "${METACOPY_CURRENT}" = "Y" ]]; then
			ok "Kernel overlay metacopy is enabled"
		else
			echo "  Kernel overlay metacopy is disabled. Enabling it improves overlay performance."
			# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
			if [[ -n "${AUTO_YES}" ]]; then
				ok "Skipped (--yes does not auto-approve sudo operations)"
			elif ask_yn "Enable kernel metacopy (requires sudo)?"; then
				echo "Y" | sudo tee "${METACOPY_PATH}" >/dev/null
				ok "Kernel metacopy enabled for this session"
				# Persist
				MODPROBE_CONF="/etc/modprobe.d/overlay.conf"
				if [[ ! -f "${MODPROBE_CONF}" ]] || ! grep -q 'metacopy=on' "${MODPROBE_CONF}" 2>/dev/null; then
					# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
					if ask_yn "Persist across reboots (writes to ${MODPROBE_CONF})?"; then
						echo "options overlay metacopy=on" | sudo tee "${MODPROBE_CONF}" >/dev/null
						ok "Kernel metacopy persisted"
					fi
				fi
			else
				ok "Skipped (optional optimization)"
			fi
		fi
	fi
else
	step "3. Podman configuration"
	ok "Skipped (using ${CONTAINER_CMD:-docker})"
fi

# ── 4. Authentication ───────────────────────────────────────────────────────
step "4. Claude authentication"

if [[ -n "${ANTHROPIC_API_KEY:-}" ]]; then
	ok "ANTHROPIC_API_KEY is set"
elif [[ -f "${HOME}/.claude.json" ]]; then
	ok "OAuth tokens found (~/.claude.json)"
else
	warn "No authentication found."
	echo "  Either set ANTHROPIC_API_KEY in your environment, or run 'claude' on the"
	echo "  host to complete the OAuth flow (creates ~/.claude.json)."
	WARNINGS=$((WARNINGS + 1))
fi

# ── 5. Install CLI ──────────────────────────────────────────────────────────
step "5. Install CLI"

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
	else
		# shellcheck source=scripts/lib/riotbox-core.sh
		# shellcheck disable=SC2310 # riotbox_core_problem prints a reason; its status is not the signal
		INSTALL_STALE="$(source "${DATA_DIR}/scripts/lib/riotbox-core.sh" && riotbox_core_problem)" ||
			INSTALL_STALE="could not check the installed riotbox-core"
	fi
fi

if [[ -n "${INSTALL_LINKED}" ]] && [[ -z "${INSTALL_STALE}" ]]; then
	ok "riotbox already installed (${ENTRYPOINT} -> ${DATA_DIR}/bin/riotbox)"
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
				ERRORS=$((ERRORS + 1))
				;;
			esac
		fi
		if [[ -n "${CORE_FLAG}" ]]; then
			"${SCRIPT_DIR}/install.sh" "${CORE_FLAG}"
			ok "riotbox installed (${ENTRYPOINT} -> ${DATA_DIR}/bin/riotbox)"
		fi
	else
		warn "Skipped. Run ./install.sh --build or --binary when ready."
		WARNINGS=$((WARNINGS + 1))
	fi
fi

# ── 6. Build image ──────────────────────────────────────────────────────────
step "6. Build container image"

IMAGE_NAME="${IMAGE_NAME:-riotbox}"

if [[ -n "${SKIP_IMAGE}" ]]; then
	ok "Skipped (--no-image)"
elif [[ -n "${CONTAINER_CMD}" ]] && ${CONTAINER_CMD} inspect "${IMAGE_NAME}" &>/dev/null; then
	ok "Image '${IMAGE_NAME}' already exists"
	# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
	if ask_yn "Rebuild anyway?"; then
		RIOTBOX_NONINTERACTIVE_BUILD="${AUTO_YES:+1}" "${SCRIPT_DIR}/scripts/build.sh"
	fi
else
	if [[ "${ERRORS}" -gt 0 ]]; then
		fail "Skipping build due to ${ERRORS} error(s) above. Fix them and re-run."
	elif [[ -n "${CONTAINER_CMD}" ]]; then
		echo "  The image build takes a while (installs toolchains, security tools, etc.)."
		# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
		if ask_yn "Build now?" "y"; then
			RIOTBOX_NONINTERACTIVE_BUILD="${AUTO_YES:+1}" "${SCRIPT_DIR}/scripts/build.sh"
		else
			ok "Skipped. Run 'riotbox build' when ready."
		fi
	else
		fail "No container runtime available. Cannot build."
	fi
fi

# ── 7. Final verification ───────────────────────────────────────────────────
step "7. Final verification"

# Run the same preflight the user gets via `riotbox doctor`, from the INSTALLED
# tree: the riotbox-core check resolves libexec/ relative to the preflight
# script, and install.sh puts the binary only in ${DATA_DIR}. Reaching this
# branch means step 5 left DATA_DIR installed and current (a skipped or failed
# install raises WARNINGS or ERRORS above). The check catches mismatches
# between the per-step prompts above and the runtime environment (e.g. podman
# installed but storage.conf still wrong, image build skipped, creds removed
# mid-setup).
#
# Preflight is skipped when earlier steps already raised ERRORS (the user
# has unfinished prerequisite work) or WARNINGS (e.g. podman queryable
# only after a `system reset` — the warning already covered it). In both
# cases the summary block below surfaces what to do next, so re-checking
# via preflight would be noise. After fixing the warnings, the user can
# re-run setup.sh or call `riotbox doctor` directly.
if [[ "${ERRORS}" -gt 0 ]]; then
	warn "Skipping preflight: ${ERRORS} error(s) above must be resolved first."
elif [[ "${WARNINGS}" -gt 0 ]]; then
	warn "Skipping preflight: ${WARNINGS} warning(s) above. Re-run setup.sh or \`riotbox doctor\` after addressing them."
elif "${DATA_DIR}/scripts/preflight.sh"; then
	ok "All checks pass — riotbox is ready"
else
	rc=$?
	fail "Some checks failed (exit code ${rc}). Run \`riotbox doctor\` for detail or to re-check after fixing."
	exit "${rc}"
fi

# ── Summary ──────────────────────────────────────────────────────────────────
step "Setup complete"

if [[ "${ERRORS}" -gt 0 ]]; then
	fail "${ERRORS} error(s) need to be resolved. Fix them and re-run ./setup.sh."
	exit 1
elif [[ "${WARNINGS}" -gt 0 ]]; then
	warn "${WARNINGS} warning(s). Things may work, but review the notes above."
else
	ok "Everything looks good!"
fi

echo ""
echo "Quick start:"
echo "  riotbox run \"add tests for the auth module\""
echo "  riotbox shell"
echo ""
