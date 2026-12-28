#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# libexec/setup.sh — `riotbox setup`: get this host ready to run RiotBox.
# Checks the container runtime, configures rootless podman (fuse-overlayfs,
# storage.conf, containers.conf), checks Claude credentials, builds the image,
# then runs the same checks as `riotbox doctor`. Idempotent — safe to re-run;
# skips what is already done.
#
# Every change to the host (sudo package installs, writes under
# ~/.config/containers/) is behind its own prompt. --yes accepts those
# prompts, except `podman system reset` and the optional kernel metacopy
# change, which it never runs.
#
# Options:
#   --yes       Accept every prompt except the two above
#   --no-image  Skip the image build step
# Required env: RIOTBOX_DIR (exported by bin/riotbox)
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

# --help works before anything else (RIOTBOX_DIR need not be set).
for arg in "$@"; do
	case "${arg}" in
	--help | -h)
		echo "Usage: riotbox setup [--yes] [--no-image]"
		echo "  --yes       Accept every prompt except podman system reset and the metacopy change"
		echo "  --no-image  Skip the image build step"
		exit 0
		;;
	*) ;;
	esac
done

# shellcheck source=scripts/lib/env-bool.sh
# shellcheck disable=SC2154 # RIOTBOX_DIR is exported by the caller (bin/riotbox)
source "${RIOTBOX_DIR}/scripts/lib/env-bool.sh"
# shellcheck disable=SC2310 # it has already said why it failed
env_bool_check RIOTBOX_SETUP_YES RIOTBOX_SETUP_NO_IMAGE RIOTBOX_DOCTOR_QUIET RIOTBOX_DOCTOR_JSON RIOTBOX_DOCTOR_FIRST_FAIL || exit 1
AUTO_YES=""
[[ "${RIOTBOX_SETUP_YES:-}" != 1 ]] || AUTO_YES=1
SKIP_IMAGE=""
[[ "${RIOTBOX_SETUP_NO_IMAGE:-}" != 1 ]] || SKIP_IMAGE=1

for arg in "$@"; do
	case "${arg}" in
	--yes) AUTO_YES=1 ;;
	--no-image) SKIP_IMAGE=1 ;;
	*)
		echo "ERROR: unknown option: ${arg}" >&2
		echo "Usage: riotbox setup [--yes] [--no-image]" >&2
		exit 1
		;;
	esac
done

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

ERRORS=0
WARNINGS=0
# Required steps the user skipped, one "what / next command" line each. A
# non-empty list makes the summary say "Setup incomplete".
INCOMPLETE=()

# ─────────────────────────────────────────────────────────────────────────────
echo -e "${BOLD}RiotBox host setup${RESET}"
echo "Checks this host and configures it to run RiotBox. Every change asks first."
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

# ── 2. Podman-specific setup ────────────────────────────────────────────────
if [[ "${CONTAINER_CMD}" = "podman" ]]; then
	step "2. Podman configuration"

	# ── 2a. fuse-overlayfs ───────────────────────────────────────────────────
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

	# ── 2b. storage.conf ─────────────────────────────────────────────────────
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
				storage_bak="${STORAGE_CONF}.bak.$(date +%Y%m%d-%H%M%S)"
				storage_bak_base="${storage_bak}"
				storage_bak_n=0
				while [[ -e "${storage_bak}" ]]; do
					storage_bak_n=$((storage_bak_n + 1))
					storage_bak="${storage_bak_base}.${storage_bak_n}"
				done
				cp -np "${STORAGE_CONF}" "${storage_bak}"
				cat >"${STORAGE_CONF}" <<'TOML'
[storage]
driver = "overlay"

[storage.options.overlay]
mount_program = "/usr/bin/fuse-overlayfs"
mountopt = "metacopy=on"
TOML
				ok "storage.conf updated (previous saved as ${storage_bak})"
				STORAGE_OK=true
			else
				warn "Skipped. You may need to configure this manually."
				WARNINGS=$((WARNINGS + 1))
				INCOMPLETE+=("storage.conf not set up for fuse-overlayfs: run \`riotbox setup\` again and accept")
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
			INCOMPLETE+=("storage.conf missing, container startup will hang: run \`riotbox setup\` again and accept")
		fi
	fi

	# ── 2c. containers.conf ──────────────────────────────────────────────────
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
				INCOMPLETE+=("containers.conf does not disable catatonit: run \`riotbox setup\` again and accept")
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
			INCOMPLETE+=("containers.conf missing: run \`riotbox setup\` again and accept")
		fi
	fi

	# ── 2d. podman system reset (if storage config changed) ──────────────────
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
				INCOMPLETE+=("podman storage reset pending: run \`podman system reset --force\` (removes all local images and containers)")
			elif ask_yn "Run 'podman system reset --force'?"; then
				podman system reset --force
				ok "Podman storage reset complete"
			else
				warn "Skipped. You may need to run 'podman system reset --force' manually."
				WARNINGS=$((WARNINGS + 1))
				INCOMPLETE+=("podman storage reset pending: run \`podman system reset --force\` (removes all local images and containers)")
			fi
		else
			ok "Podman storage driver is already 'overlay'"
		fi
	fi

	# ── 2e. Kernel metacopy (optional) ───────────────────────────────────────
	METACOPY_PATH="/sys/module/overlay/parameters/metacopy"
	if [[ -f "${METACOPY_PATH}" ]]; then
		METACOPY_CURRENT="$(cat "${METACOPY_PATH}" 2>/dev/null || echo "N")"
		if [[ "${METACOPY_CURRENT}" = "Y" ]]; then
			ok "Kernel overlay metacopy is enabled"
		else
			echo "  Kernel overlay metacopy is disabled. Enabling it improves overlay performance."
			# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
			if [[ -n "${AUTO_YES}" ]]; then
				ok "Skipped (--yes never changes kernel parameters)"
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
	step "2. Podman configuration"
	ok "Skipped (using ${CONTAINER_CMD:-docker})"
fi

# ── 3. Authentication ───────────────────────────────────────────────────────
step "3. Claude authentication"

# shellcheck source=scripts/lib/host-config.sh
source "${RIOTBOX_DIR}/scripts/lib/host-config.sh"
# shellcheck source=agents/registry.sh
source "${RIOTBOX_DIR}/agents/registry.sh"
# The one setting is read as a launch would read it, from the config files too.
# shellcheck disable=SC2312 # wait gets its status
mapfile -d '' -t host_config_value < <(riotbox_config_values RIOTBOX_HOST_CONFIG)
# shellcheck disable=SC2310 # each has already said why it failed
if wait "$!"; then
	[[ "${#host_config_value[@]}" -eq 0 ]] || export "${host_config_value[0]?}"
	agent_host_config_check || WARNINGS=$((WARNINGS + 1))
else
	WARNINGS=$((WARNINGS + 1))
fi

# shellcheck disable=SC2310 # a predicate
if [[ -n "${RIOTBOX_HOST_CONFIG:-}" ]] && agent_host_config_check 2>/dev/null && ! agent_host_mapped claude; then
	ok "Not needed on this host (RIOTBOX_HOST_CONFIG does not share claude)"
elif [[ -n "${ANTHROPIC_API_KEY:-}" ]]; then
	ok "ANTHROPIC_API_KEY is set"
elif [[ -f "${HOME}/.claude.json" ]]; then
	ok "OAuth tokens found (~/.claude.json)"
else
	warn "No authentication found."
	echo "  Either set ANTHROPIC_API_KEY in your environment, or run 'claude' on the"
	echo "  host to complete the OAuth flow (creates ~/.claude.json)."
	WARNINGS=$((WARNINGS + 1))
fi
# shellcheck disable=SC2310 # riotbox_config_values, above, has already said why it failed
if [[ -z "${RIOTBOX_HOST_CONFIG:-}" ]] && riotbox_config_dir 2>/dev/null; then
	echo "  Sessions get no agent's sign-in, keys or config from this host until you say so."
	echo "  To share Claude's, put this in ${RIOTBOX_ACTIVE_CONFIG_DIR%/}/config:"
	echo "    : \"\${RIOTBOX_HOST_CONFIG:=claude}\""
	echo "  It also takes opencode, pi, a list such as claude,pi, all, or none."
fi

# ── 4. Build image ──────────────────────────────────────────────────────────
step "4. Build container image"

setup_image="${IMAGE_NAME:-riotbox}"

if [[ -n "${SKIP_IMAGE}" ]]; then
	ok "Skipped (--no-image)"
elif [[ -n "${CONTAINER_CMD}" ]] && ${CONTAINER_CMD} inspect "${setup_image}" &>/dev/null; then
	ok "Image '${setup_image}' already exists"
	# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
	if [[ -z "${AUTO_YES}" ]] && ask_yn "Rebuild anyway?"; then
		RIOTBOX_NONINTERACTIVE_BUILD=1 "${RIOTBOX_DIR}/scripts/build.sh"
	fi
else
	if [[ "${ERRORS}" -gt 0 ]]; then
		fail "Skipping build due to ${ERRORS} error(s) above. Fix them and re-run."
	elif [[ -n "${CONTAINER_CMD}" ]]; then
		echo "  The image build takes a while (installs toolchains, security tools, etc.)."
		# shellcheck disable=SC2310 # ask_yn is designed to be tested in if-conditions
		if ask_yn "Build now?" "y"; then
			RIOTBOX_NONINTERACTIVE_BUILD=1 "${RIOTBOX_DIR}/scripts/build.sh"
		else
			ok "Skipped. Run 'riotbox build' when ready."
		fi
	else
		fail "No container runtime available. Cannot build."
	fi
fi

# The image is required for `riotbox run`. Skipping it on purpose (--no-image)
# is a choice, not unfinished setup, but the user still has to build it.
IMAGE_MISSING=""
if [[ -n "${CONTAINER_CMD}" ]] && ! ${CONTAINER_CMD} inspect "${setup_image}" &>/dev/null; then
	IMAGE_MISSING=1
	if [[ -z "${SKIP_IMAGE}" ]]; then
		INCOMPLETE+=("image '${setup_image}' not built: run \`riotbox build\`")
	fi
fi

# ── 5. Final verification ───────────────────────────────────────────────────
step "5. Final verification"

# Run the same preflight as `riotbox doctor`, from this install tree. It catches
# mismatches between the per-step prompts above and the runtime environment
# (e.g. podman installed but storage.conf still wrong, image build skipped,
# credentials removed mid-setup).
#
# Skipped when earlier steps raised ERRORS (unfinished prerequisite work) or
# WARNINGS (e.g. podman queryable only after a `system reset`): the summary
# below already says what to do, so re-checking would be noise.
if [[ "${ERRORS}" -gt 0 ]]; then
	warn "Skipping preflight: ${ERRORS} error(s) above must be resolved first."
elif [[ "${WARNINGS}" -gt 0 ]]; then
	warn "Skipping preflight: ${WARNINGS} warning(s) above. Re-run \`riotbox setup\` or \`riotbox doctor\` after addressing them."
else
	rc=0
	"${RIOTBOX_DIR}/scripts/preflight.sh" || rc=$?
	# With --no-image a missing image is expected. preflight exits with its
	# FIRST failure's code, so 17 alone does not prove the image check was the
	# only failure: re-run in JSON mode and count failures that are neither the
	# image check nor a check that fails only because the image is absent
	# (headroom, Context Mode, git-ai hint "Build the image first"). A count that
	# cannot be read stays non-zero and so is not forgiven.
	other_failures=-1
	if [[ -n "${SKIP_IMAGE}" ]] && [[ "${rc}" -eq 17 ]]; then
		preflight_json="$(RIOTBOX_DOCTOR_JSON=1 "${RIOTBOX_DIR}/scripts/preflight.sh" 2>/dev/null)" || true
		other_failures="$(jq -s 'map(select(.result == "fail" and .check != "image" and (.hint | startswith("Build the image first") | not))) | length' <<<"${preflight_json}" 2>/dev/null)" || other_failures=-1
	fi
	if [[ "${rc}" -eq 0 ]]; then
		ok "All checks pass — riotbox is ready"
	elif [[ "${other_failures}" -eq 0 ]]; then
		ok "All other checks pass — the image was skipped (--no-image)"
	else
		fail "Some checks failed (exit code ${rc}). Run \`riotbox doctor\` for detail or to re-check after fixing."
		exit "${rc}"
	fi
fi

# ── Summary ──────────────────────────────────────────────────────────────────
if [[ "${ERRORS}" -gt 0 ]] || [[ "${#INCOMPLETE[@]}" -gt 0 ]]; then
	step "Setup incomplete"
else
	step "Setup complete"
fi

if [[ "${ERRORS}" -gt 0 ]]; then
	fail "${ERRORS} error(s) need to be resolved. Fix them and re-run \`riotbox setup\`."
	exit 1
elif [[ "${#INCOMPLETE[@]}" -gt 0 ]]; then
	warn "Required steps are still open:"
	for item in "${INCOMPLETE[@]}"; do
		echo "    - ${item}"
	done
	echo ""
	exit 1
elif [[ "${WARNINGS}" -gt 0 ]]; then
	warn "${WARNINGS} warning(s). Things may work, but review the notes above."
else
	ok "Everything looks good!"
fi

if [[ -n "${IMAGE_MISSING}" ]]; then
	echo ""
	echo "The image was not built (--no-image). Run \`riotbox build\` before first use."
fi

echo ""
echo "Quick start:"
echo "  riotbox run \"add tests for the auth module\""
echo "  riotbox shell"
echo ""
echo "Read this before your first run (what the agent can touch, how to undo it):"
echo "  https://github.com/trevor-vaughan/claude-riotbox/tree/main/docs/usage/getting-started.md"
echo ""
