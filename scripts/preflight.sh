#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# scripts/preflight.sh — host-environment preflight checks for riotbox.
#
# Verifies every prerequisite that has historically caused opaque mid-run
# failures: container runtime, FUSE driver, image build, and credential
# readability. Each check has a short label, an exit code, and a
# fix hint. The same helpers are reused by `riotbox doctor` (the
# user-facing entry point), `setup.sh` (post-install verification), and
# anywhere else the engine wants to fail-fast with a clear diagnosis.
#
# Modes:
#   - Executed directly: prints human-readable status to stdout and exits
#     with an exit code per the table below. Strict mode (set -uo pipefail)
#     is applied to the script process only.
#   - Sourced (any `BASH_SOURCE[0]` ≠ `$0`): functions are defined but no
#     checks run, and the caller's shell options are NOT modified. Callers
#     compose checks via preflight_run or call individual preflight_check_*
#     helpers.
#
# Environment knobs (the three doctor switches take 1 = on, 0 or unset =
# off; any other value is refused by preflight_run):
#   RIOTBOX_DOCTOR_QUIET=1        Print only failures (still prints the
#                                 failure's fix hint).
#   RIOTBOX_DOCTOR_JSON=1         Emit one JSON line per check via log_emit.
#                                 Mutually exclusive with QUIET (JSON wins).
#   RIOTBOX_DOCTOR_FIRST_FAIL=1   Stop at the first failure instead of
#                                 walking every check. The default since
#                                 v0.5.1 is to run all checks so users
#                                 fixing one prerequisite see the rest in
#                                 the same report. The exit code is always
#                                 the FIRST failure encountered (0 on pass).
#   IMAGE_NAME                    RiotBox image tag to look for (default
#                                 `riotbox`, matches scripts/build.sh).
#                                 Read at call time inside
#                                 preflight_check_image, so sourced callers
#                                 can override per-call.
#
# Exit codes:
#   0   all checks pass
#   12  podman missing or `podman info` failed
#   13  fuse-overlayfs missing
#   14  (retired — was: task missing; task is maintainer-only, not a runtime dep)
#   15  git missing
#   16  jq missing
#   17  RiotBox image not built
#   18  no readable credentials (ANTHROPIC_API_KEY unset and no creds file)
#   19  ~/.claude/plugins exists but is not readable
#   20  ~/.claude/skills exists but is not readable
#       (18, 19 and 20 only when RIOTBOX_HOST_CONFIG names claude)
#   21  RIOTBOX_HEADROOM set but invalid, or image lacks headroom/model cache
#   22  RIOTBOX_CONTEXT_MODE set but invalid, set alongside RIOTBOX_HEADROOM,
#       or the image lacks a working Context Mode
#   23  RIOTBOX_GIT_AI set but invalid, or the image's git-ai does not match
#       the Containerfile's pinned version
#   24  flock missing
#   25  riotbox-core missing, not executable, or not this VERSION
# ─────────────────────────────────────────────────────────────────────────────

# Strict mode applies only when this file is run as a script. When sourced as
# a library, the caller's shell options (set -u, pipefail) are preserved —
# enabling them globally would silently change the calling shell's behavior
# and break callers that haven't opted in.
if [[ "${BASH_SOURCE[0]}" = "${0}" ]]; then
	set -uo pipefail
fi

PREFLIGHT_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=scripts/lib/log.sh
source "${PREFLIGHT_SCRIPT_DIR}/lib/log.sh"
# shellcheck source=scripts/lib/riotbox-core.sh
source "${PREFLIGHT_SCRIPT_DIR}/lib/riotbox-core.sh"
# shellcheck source=scripts/lib/env-bool.sh
source "${PREFLIGHT_SCRIPT_DIR}/lib/env-bool.sh"
# The registry declares the per-agent verbs; preflight_check_context_mode probes
# for one of them. Manifests are pure function declarations, so sourcing this is
# inert for every other check.
# shellcheck source=agents/registry.sh
source "${PREFLIGHT_SCRIPT_DIR}/../agents/registry.sh"

# Source config for config-persisted toggles (e.g. RIOTBOX_HEADROOM). The
# files use `: "${VAR:=default}"` so sourcing user (XDG) before system (/etc)
# yields: env > $XDG_CONFIG_HOME/riotbox > /etc/riotbox > built-in default.
# (env wins because := only assigns when the variable is unset; XDG wins over
# /etc because the value it sets first is then already set when /etc is sourced.)
# Must apply at file level — not inside the strict-mode guard — so the same
# config is visible both when this file is executed directly and when it is
# sourced as a library (the venom doctor suites; setup.sh runs it as a
# subprocess and picks the config up through the direct-execution path).
# riotbox_config_vet refuses a config that anyone else could have written.
# shellcheck source=scripts/lib/host-config.sh disable=SC1091
source "${PREFLIGHT_SCRIPT_DIR}/lib/host-config.sh"
# shellcheck disable=SC2310 # it has already said why it failed
riotbox_config_vet || exit 1
for _preflight_config in "${RIOTBOX_CONFIG_FILES[@]}"; do
	# shellcheck disable=SC1090
	source "${_preflight_config}"
done
unset _preflight_config

# ── Output helpers ──────────────────────────────────────────────────────────

if [[ -t 1 ]] && [[ -z "${NO_COLOR:-}" ]]; then
	PREFLIGHT_GREEN=$'\033[0;32m'
	PREFLIGHT_RED=$'\033[0;31m'
	PREFLIGHT_RESET=$'\033[0m'
else
	PREFLIGHT_GREEN='' PREFLIGHT_RED='' PREFLIGHT_RESET=''
fi

# _preflight_report <check-id> <result: ok|fail> <label> [<exit-code>] [<hint>]
#
# Emits one report line in whichever mode the env vars selected. JSON wins
# over QUIET; default mode prints `[ok] <label>` or `[XX] <label>` plus the
# fix hint on the next line for failures.
_preflight_report() {
	local check="$1" result="$2" label="$3" code="${4:-0}" hint="${5:-}"

	if [[ "${RIOTBOX_DOCTOR_JSON:-}" = 1 ]]; then
		local extras='{}'
		if [[ "${result}" = "fail" ]]; then
			extras="$(jq -cn --arg hint "${hint}" --argjson code "${code}" \
				'{hint:$hint, code:$code}')"
		fi
		# shellcheck disable=SC2312 # command substitutions in log_emit args; failures handled by caller
		log_emit \
			"$([[ "${result}" = "ok" ]] && echo "info" || echo "error")" \
			"doctor.${check}" \
			"${label}" \
			"$(jq -cn --arg check "${check}" --arg result "${result}" \
				--argjson extras "${extras}" \
				'{check:$check, result:$result} + $extras')"
		return
	fi

	if [[ "${result}" = "ok" ]]; then
		if [[ "${RIOTBOX_DOCTOR_QUIET:-}" != 1 ]]; then
			printf '%s[ok]%s %s\n' "${PREFLIGHT_GREEN}" "${PREFLIGHT_RESET}" "${label}"
		fi
	else
		# Print [fail] (not the exit code) so the user doesn't read the
		# numeric code as "17 failed". The exit code is surfaced in the
		# trailing "exit code: N" line preflight_run prints, so users can
		# still wire scripts against it.
		printf '%s[fail]%s %s\n' "${PREFLIGHT_RED}" "${PREFLIGHT_RESET}" "${label}"
		printf '       → %s\n' "${hint}"
	fi
}

# ── Individual checks ───────────────────────────────────────────────────────
# Each preflight_check_* function returns its specific exit code on failure
# (0 on success) and emits exactly one report line via _preflight_report.

preflight_check_podman() {
	local label="podman available and responsive"
	if ! command -v podman >/dev/null 2>&1; then
		_preflight_report podman fail "${label}" 12 \
			"Install podman, then re-run setup.sh"
		return 12
	fi
	if ! podman info >/dev/null 2>&1; then
		_preflight_report podman fail "${label}" 12 \
			"Install podman, then re-run setup.sh"
		return 12
	fi
	_preflight_report podman ok "${label}"
	return 0
}

preflight_check_fuse_overlayfs() {
	local label="fuse-overlayfs available"
	if ! command -v fuse-overlayfs >/dev/null 2>&1; then
		_preflight_report fuse_overlayfs fail "${label}" 13 \
			"Install fuse-overlayfs (apt: fuse-overlayfs; dnf: fuse-overlayfs)"
		return 13
	fi
	_preflight_report fuse_overlayfs ok "${label}"
	return 0
}

preflight_check_git() {
	local label="git available"
	if ! command -v git >/dev/null 2>&1; then
		_preflight_report git fail "${label}" 15 "Install git"
		return 15
	fi
	_preflight_report git ok "${label}"
	return 0
}

preflight_check_jq() {
	local label="jq available"
	if ! command -v jq >/dev/null 2>&1; then
		_preflight_report jq fail "${label}" 16 "Install jq"
		return 16
	fi
	_preflight_report jq ok "${label}"
	return 0
}

preflight_check_flock() {
	local label="flock available"
	if ! command -v flock >/dev/null 2>&1; then
		_preflight_report flock fail "${label}" 24 "Install flock (from util-linux)"
		return 24
	fi
	_preflight_report flock ok "${label}"
	return 0
}

preflight_check_riotbox_core() {
	local label="riotbox-core matches this install" problem
	problem="$(riotbox_core_problem)"
	if [[ -n "${problem}" ]]; then
		_preflight_report riotbox_core fail "${label}" 25 "${problem}"
		return 25
	fi
	_preflight_report riotbox_core ok "${label}"
	return 0
}

preflight_check_image() {
	# Read IMAGE_NAME at call time, not at source time — that way a sourced
	# caller can do `IMAGE_NAME=my-tag preflight_check_image` and the
	# override actually takes effect. Default matches scripts/build.sh.
	local image="${IMAGE_NAME:-riotbox}"
	local label="riotbox image present (${image})"
	# podman image exists is the cheap check; if podman itself is broken
	# the earlier preflight_check_podman has already failed. We still guard
	# here in case this function is called standalone.
	if ! command -v podman >/dev/null 2>&1; then
		_preflight_report image fail "${label}" 17 \
			"Run riotbox build (image '${image}' not found)"
		return 17
	fi
	if ! podman image exists "${image}" 2>/dev/null; then
		_preflight_report image fail "${label}" 17 \
			"Run riotbox build (image '${image}' not found)"
		return 17
	fi
	_preflight_report image ok "${label}"
	return 0
}

preflight_check_creds() {
	local label="claude credentials readable"
	# shellcheck disable=SC2310 # a predicate
	if ! agent_host_mapped claude; then
		_preflight_report creds ok "claude credentials not shared with sessions (RIOTBOX_HOST_CONFIG does not name claude)"
		return 0
	fi
	if [[ -n "${ANTHROPIC_API_KEY:-}" ]]; then
		_preflight_report creds ok "${label}"
		return 0
	fi
	if [[ -r "${HOME}/.claude/.credentials.json" ]]; then
		_preflight_report creds ok "${label}"
		return 0
	fi
	if [[ -r "${HOME}/.claude.json" ]]; then
		_preflight_report creds ok "${label}"
		return 0
	fi
	_preflight_report creds fail "${label}" 18 \
		"Set ANTHROPIC_API_KEY or run \`claude\` once on the host to complete OAuth"
	return 18
}

preflight_check_plugins_dir() {
	local label="host plugin dir readable (if present)"
	local dir="${HOME}/.claude/plugins"
	# shellcheck disable=SC2310 # a predicate
	if ! agent_host_mapped claude || [[ ! -d "${dir}" ]]; then
		_preflight_report plugins_dir ok "${label}"
		return 0
	fi
	if [[ ! -r "${dir}" ]]; then
		_preflight_report plugins_dir fail "${label}" 19 \
			"Make ~/.claude/plugins readable, or remove it if you don't use host plugins"
		return 19
	fi
	_preflight_report plugins_dir ok "${label}"
	return 0
}

preflight_check_skills_dir() {
	local label="host skill dir readable (if present)"
	local dir="${HOME}/.claude/skills"
	# shellcheck disable=SC2310 # a predicate
	if ! agent_host_mapped claude || [[ ! -d "${dir}" ]]; then
		_preflight_report skills_dir ok "${label}"
		return 0
	fi
	if [[ ! -r "${dir}" ]]; then
		_preflight_report skills_dir fail "${label}" 20 \
			"Make ~/.claude/skills readable, or remove it"
		return 20
	fi
	_preflight_report skills_dir ok "${label}"
	return 0
}

preflight_check_headroom() {
	local image="${IMAGE_NAME:-riotbox}"
	local label="headroom available in image (RIOTBOX_HEADROOM=1)"
	# Not opted in → nothing to verify. Report it so users see why the
	# check is a no-op rather than wondering if it ran.
	if [[ -z "${RIOTBOX_HEADROOM:-}" ]] || [[ "${RIOTBOX_HEADROOM}" = "0" ]]; then
		_preflight_report headroom ok "headroom not requested (RIOTBOX_HEADROOM=${RIOTBOX_HEADROOM:-unset})"
		return 0
	fi
	# Every consumer (wrapper, mounts, entrypoint) gates on the literal
	# "1" — any other value silently disables the feature. Fail loudly
	# here so `RIOTBOX_HEADROOM=true` doesn't read as "enabled".
	if [[ "${RIOTBOX_HEADROOM}" != "1" ]]; then
		_preflight_report headroom fail "${label}" 21 \
			"RIOTBOX_HEADROOM='${RIOTBOX_HEADROOM}' is not recognized — set RIOTBOX_HEADROOM=1 to enable or unset it"
		return 21
	fi
	if ! command -v podman >/dev/null 2>&1 ||
		! podman image exists "${image}" 2>/dev/null; then
		_preflight_report headroom fail "${label}" 21 \
			"Build the image first (riotbox build), then re-run doctor"
		return 21
	fi
	# One short-lived container proves the full image contract: the binary
	# is on PATH, the Kompress preload cache is intact, and the MiniLM
	# memory-embedder cache (Qdrant/all-MiniLM-L6-v2-onnx) used by
	# --memory is present. --network=none proves no network is needed.
	# The MiniLM lookup goes through headroom's own resolver, not
	# huggingface_hub's hf_hub_download, so it asks for the same pinned
	# commit SHA a session asks for (_PINNED_REVISIONS in
	# headroom/onnx_runtime.py) — see the Containerfile's headroom block.
	# A bare hf_hub_download would check the floating `main` ref and report
	# a healthy cache for a revision nothing actually reads.
	# HEADROOM_KOMPRESS_CANARY_SECONDS=0: preload() starts a daemon thread
	# running an ONNX canary inference and does not join it, so a one-shot
	# interpreter exits underneath it and glibc aborts the process (exit 134,
	# "FATAL: exception not rethrown"). The probe would fail the check for a
	# perfectly healthy image. Scoped here, not image-wide — the session proxy
	# is exactly where the canary earns its keep. Same reasoning as the
	# Containerfile's build-time preloads.
	if ! podman run --rm --network=none --entrypoint /usr/bin/bash "${image}" -c \
		'command -v headroom >/dev/null && HF_HUB_OFFLINE=1 HEADROOM_KOMPRESS_CANARY_SECONDS=0 python3 -c "
from headroom.transforms.kompress_compressor import KompressCompressor
from headroom.onnx_runtime import hf_hub_download_local_first as d
KompressCompressor().preload(allow_download=False)
[d(\"Qdrant/all-MiniLM-L6-v2-onnx\", f, allow_network=False)
 for f in (\"model.onnx\", \"tokenizer.json\")]"' >/dev/null 2>&1; then
		_preflight_report headroom fail "${label}" 21 \
			"Image lacks headroom or its model cache — rebuild with riotbox rebuild"
		return 21
	fi
	_preflight_report headroom ok "${label}"
	return 0
}

preflight_check_context_mode() {
	local image="${IMAGE_NAME:-riotbox}"
	local label="Context Mode available in image (RIOTBOX_CONTEXT_MODE=1)"
	# Not opted in → nothing to verify. Report it so users see why the
	# check is a no-op rather than wondering if it ran.
	if [[ -z "${RIOTBOX_CONTEXT_MODE:-}" ]] || [[ "${RIOTBOX_CONTEXT_MODE}" = "0" ]]; then
		_preflight_report context_mode ok \
			"Context Mode not requested (RIOTBOX_CONTEXT_MODE=${RIOTBOX_CONTEXT_MODE:-unset})"
		return 0
	fi
	# Every consumer gates on the literal "1" — any other value silently
	# disables the feature. Fail loudly here so `RIOTBOX_CONTEXT_MODE=true`
	# doesn't read as "enabled".
	if [[ "${RIOTBOX_CONTEXT_MODE}" != "1" ]]; then
		_preflight_report context_mode fail "${label}" 22 \
			"RIOTBOX_CONTEXT_MODE='${RIOTBOX_CONTEXT_MODE}' is not recognized — set RIOTBOX_CONTEXT_MODE=1 to enable or unset it"
		return 22
	fi
	# Caught here as well as in the launcher. Both toggles can be persisted in
	# ~/.config/riotbox/config, and doctor is where a user diagnoses a config
	# file they no longer remember editing — a pair that only ever surfaced at
	# launch would send them to the wrong place.
	if [[ "${RIOTBOX_HEADROOM:-}" = "1" ]]; then
		_preflight_report context_mode fail "${label}" 22 \
			"RIOTBOX_CONTEXT_MODE=1 and RIOTBOX_HEADROOM=1 are mutually exclusive — unset one"
		return 22
	fi
	# Context Mode is supported per agent through the optional registry verbs. An
	# agent that implements none of them runs with the feature off, so say so
	# here rather than letting doctor imply the feature will engage.
	#
	# Probed on the contract verb, which is the one every supported agent has.
	# Claude Code has no wire verb — its hooks and MCP server come from the
	# plugin container/plugin-setup.sh registers — so a probe for that verb
	# would report the default agent as unsupported on an image where the
	# feature works. container/context-mode-setup.sh gates on the same verb, so
	# doctor and session start answer this question the same way.
	#
	# Reported as ok, not fail: _preflight_report has two states and fail
	# carries an exit code, which would make `riotbox doctor` non-zero for a
	# legitimate configuration. This mirrors the "not requested" branch above —
	# an explanatory ok line, so a user sees why rather than wondering.
	local cm_agent="${RIOTBOX_AGENT:-claude}"
	if ! declare -F "agent_${cm_agent}_context_mode_build_assert" >/dev/null; then
		_preflight_report context_mode ok \
			"Context Mode requested, but agent '${cm_agent}' has no Context Mode support in riotbox — the session will run with the feature off"
		return 0
	fi
	if ! command -v podman >/dev/null 2>&1 ||
		! podman image exists "${image}" 2>/dev/null; then
		_preflight_report context_mode fail "${label}" 22 \
			"Build the image first (riotbox build), then re-run doctor"
		return 22
	fi
	# One short-lived container checks what riotbox wires from the image: the
	# CLI and its pinned Node, the OpenCode adapter, the Pi extension, the
	# staged Claude plugin and its hook table, the routing probe, and a
	# writable store. The checks and why each one is there are in
	# scripts/lib/context-mode-probe.sh, which repeats the build-time gate in
	# the Containerfile's Context Mode layer. It does not run
	# `context-mode doctor`: 2.x exits 1 for every agent upstream's own
	# installer did not set up, and riotbox never runs that installer.
	#
	# What the probe compares against comes from this install tree, not from
	# the image: the two pins in the Containerfile and the hook table the build
	# compares with. An image built by an older riotbox therefore fails here
	# instead of passing on its own terms. Unreadable values stop the check
	# before a container starts, because a probe handed nothing to compare
	# would report a mismatch that is not there.
	#
	# --network=none: nothing the probe runs needs the network. --entrypoint
	# bypasses container/entrypoint.sh, so this proves nothing about session
	# start, where the per-session wiring happens.
	#
	# The store is mounted as scripts/mount-projects.sh mounts a session's: a
	# host directory at ~/.context-mode, relabelled, under the same keep-id
	# mapping and --user libexec/launch.sh passes. Without that mapping the
	# image user cannot write a host directory, so the probe would test a
	# container no session runs. The directory is a scratch one, removed after.
	local root="${PREFLIGHT_SCRIPT_DIR}/.."
	local pin node_pin
	pin="$(sed -n 's/^ARG CONTEXT_MODE_VERSION=//p' "${root}/Containerfile" 2>/dev/null | head -1)"
	node_pin="$(sed -n 's/^ARG CONTEXT_MODE_NODE=//p' "${root}/Containerfile" 2>/dev/null | head -1)"
	if [[ -z "${pin}" || -z "${node_pin}" ]]; then
		_preflight_report context_mode fail "${label}" 22 \
			"Could not read CONTEXT_MODE_VERSION and CONTEXT_MODE_NODE from ${root}/Containerfile — reinstall riotbox"
		return 22
	fi
	local hooks_file="${root}/container/context-mode-hooks-expected.json" hooks_expected
	if ! hooks_expected="$(jq -Sc . "${hooks_file}" 2>/dev/null)" || [[ -z "${hooks_expected}" ]]; then
		_preflight_report context_mode fail "${label}" 22 \
			"Could not read ${hooks_file} — reinstall riotbox"
		return 22
	fi
	local probe
	if ! probe="$(cat "${PREFLIGHT_SCRIPT_DIR}/lib/context-mode-probe.sh" 2>/dev/null)" || [[ -z "${probe}" ]]; then
		_preflight_report context_mode fail "${label}" 22 \
			"Could not read ${PREFLIGHT_SCRIPT_DIR}/lib/context-mode-probe.sh — reinstall riotbox"
		return 22
	fi
	local store
	if ! store="$(mktemp -d)"; then
		_preflight_report context_mode fail "${label}" 22 \
			"Could not create a scratch directory for the Context Mode store probe"
		return 22
	fi
	local uid gid finding rc=0
	uid="$(id -u)"
	gid="$(id -g)"
	# stderr is kept and stdout dropped: the probe names its finding on stderr.
	finding="$(podman run --rm --network=none \
		--userns="keep-id:uid=${uid},gid=${gid}" --user "${uid}:${gid}" \
		-v "${store}:/home/llm/.context-mode:z" \
		-e "CM_PIN=${pin}" -e "CM_NODE_PIN=${node_pin}" -e "CM_HOOKS_EXPECTED=${hooks_expected}" \
		--entrypoint /usr/bin/bash "${image}" -c "${probe}" 2>&1 >/dev/null)" || rc=$?
	rm -rf "${store}"
	if [[ "${rc}" -ne 0 ]]; then
		# The probe prints one line; podman failing before it ran prints its
		# own. The last line is the one that says what went wrong.
		finding="$(printf '%s\n' "${finding}" | sed '/^[[:space:]]*$/d' | tail -n 1)"
		_preflight_report context_mode fail "${label}" 22 \
			"${finding:-The in-image Context Mode probe failed without saying why} — rebuild with riotbox rebuild"
		return 22
	fi
	_preflight_report context_mode ok "${label} (${pin})"
	return 0
}

preflight_check_git_ai() {
	local image="${IMAGE_NAME:-riotbox}"
	local label="git-ai available in image"

	# Inverted default. Every other RiotBox feature is opt-in, so its check
	# reports a no-op when the flag is unset; git-ai is on by default, so
	# unset means enabled and only an explicit 0 is the no-op.
	if [[ "${RIOTBOX_GIT_AI:-1}" = "0" ]]; then
		_preflight_report git_ai ok "git-ai disabled (RIOTBOX_GIT_AI=0)"
		return 0
	fi

	# Consumers gate on the literal "1" — any other value silently disables
	# the feature. Fail loudly so RIOTBOX_GIT_AI=true does not read as
	# "enabled", the same trap preflight_check_headroom guards against.
	if [[ "${RIOTBOX_GIT_AI:-1}" != "1" ]]; then
		_preflight_report git_ai fail "${label}" 23 \
			"RIOTBOX_GIT_AI='${RIOTBOX_GIT_AI}' is not recognized — set RIOTBOX_GIT_AI=1 to enable, 0 to disable, or unset it"
		return 23
	fi

	if ! command -v podman >/dev/null 2>&1 ||
		! podman image exists "${image}" 2>/dev/null; then
		_preflight_report git_ai fail "${label}" 23 \
			"Build the image first (riotbox build), then re-run doctor"
		return 23
	fi

	# The image's binary must match the Containerfile pin. A stale image is
	# the common failure here — the pin moved and nobody rebuilt — and it is
	# invisible without comparing the two.
	local pinned actual
	pinned="$(sed -n 's/^ARG GIT_AI_VERSION=v\(.*\)$/\1/p' \
		"${PREFLIGHT_SCRIPT_DIR}/../Containerfile" 2>/dev/null | head -1)"
	if [[ -z "${pinned}" ]]; then
		_preflight_report git_ai fail "${label}" 23 \
			"Could not read GIT_AI_VERSION from the Containerfile"
		return 23
	fi

	# Absolute path, not a bare `git-ai`: the image's runtime ENTRYPOINT is
	# an exec-form script (container/entrypoint.sh), and --entrypoint here
	# replaces it outright. A bare name relies on podman resolving it against
	# the image's PATH before exec, which is unverified in this environment;
	# the absolute install location (Containerfile COPY --from=tools) is not.
	actual="$(podman run --rm --entrypoint /home/llm/.local/bin/git-ai "${image}" --version 2>/dev/null | tr -d '[:space:]')"
	if [[ "${actual}" != "${pinned}" ]]; then
		_preflight_report git_ai fail "${label}" 23 \
			"Image has git-ai '${actual:-none}' but the Containerfile pins '${pinned}' — run riotbox build"
		return 23
	fi

	_preflight_report git_ai ok "${label} (${actual})"
	return 0
}

# ── Composition ─────────────────────────────────────────────────────────────

# preflight_run: invokes every check in order. By default runs every
# check so a user fixing one prerequisite still sees the rest in the same
# report. The return code is the FIRST failure encountered (or 0 if all
# pass). With RIOTBOX_DOCTOR_FIRST_FAIL=1 the function returns at the
# first failure — useful for scripts that want to short-circuit. A
# doctor switch that is not 0 or 1, or a RIOTBOX_HOST_CONFIG that means
# nothing, is refused before any check runs (return 1).
preflight_run() {
	local first_rc=0 rc
	env_bool_check RIOTBOX_DOCTOR_QUIET RIOTBOX_DOCTOR_JSON RIOTBOX_DOCTOR_FIRST_FAIL || return 1
	agent_host_config_check || return 1
	local checks=(
		preflight_check_podman
		preflight_check_fuse_overlayfs
		preflight_check_git
		preflight_check_jq
		preflight_check_flock
		preflight_check_riotbox_core
		preflight_check_image
		preflight_check_creds
		preflight_check_plugins_dir
		preflight_check_skills_dir
		preflight_check_headroom
		preflight_check_context_mode
		preflight_check_git_ai
	)
	for fn in "${checks[@]}"; do
		rc=0
		"${fn}" || rc=$?
		if [[ "${rc}" -ne 0 ]]; then
			if [[ "${first_rc}" -eq 0 ]]; then
				first_rc="${rc}"
			fi
			if [[ "${RIOTBOX_DOCTOR_FIRST_FAIL:-}" = 1 ]]; then
				break
			fi
		fi
	done
	if [[ "${first_rc}" -ne 0 && "${RIOTBOX_DOCTOR_JSON:-}" != 1 ]]; then
		printf 'exit code: %d\n' "${first_rc}"
	fi
	return "${first_rc}"
}

# ── Entry point ─────────────────────────────────────────────────────────────
# Run only when executed directly. Sourcing leaves the functions defined
# without side effects, which is what library callers want.
if [[ "${BASH_SOURCE[0]}" = "$0" ]]; then
	preflight_run
	exit $?
fi
