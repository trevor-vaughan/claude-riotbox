#!/usr/bin/env bash

# Source .bashrc for nvm/cargo/rvm, then exec the command directly.
# Unlike "bash -lc", this preserves TTY allocation for interactive programs
# like claude (which needs a TTY for its UI).
#
# Static config (git identity, gpgsign, dnf assumeyes, git guardrails, etc.)
# is baked into the image. Only runtime-dependent setup belongs here.
# shellcheck source=/dev/null
source ~/.bashrc

# Easy environment reference for the underlying host
if [[ -f /etc/hosts ]]; then
	PARENT_HOST=$(sed -n '/host\..*\.internal/{s/[[:space:]]\+/ /g; s/^ //; s/[^ ]* \([^ ]*\).*/\1/p; q}' /etc/hosts 2>/dev/null)
	if [[ -n "$PARENT_HOST" ]]; then
		export PARENT_HOST
	fi
fi

# Disable all non-essential network traffic — the container runs a fixed
# Claude Code version and should not phone home for telemetry, updates,
# error reporting, or feedback surveys.
export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1
export DO_NOT_TRACK=1
export DISABLE_AUTOUPDATER=1

# opencode equivalents: disable auto-update and LSP download. The container
# runs a fixed image; outbound requests for updates or LSP servers should
# never happen in a session.
export OPENCODE_DISABLE_AUTOUPDATE=1
export OPENCODE_DISABLE_LSP_DOWNLOAD=1

# Headroom (opt-in context compression): the HF model caches (Kompress,
# memory embedder) are baked into the image at build time. Force offline
# model loading so an enabled session never reaches out to HuggingFace.
if [[ "${RIOTBOX_HEADROOM:-0}" = "1" ]]; then
	export HF_HUB_OFFLINE=1
fi

# Keep marketplace cache when git pull fails (container may lack network).
export CLAUDE_CODE_PLUGIN_KEEP_MARKETPLACE_ON_FAILURE=1

# Point Claude Code at the pre-staged plugin directory as a seed source.
# This is a belt-and-suspenders addition to the manual copy in plugin-setup.sh
# — newer Claude Code versions may use this natively on first startup.
export CLAUDE_CODE_PLUGIN_SEED_DIR="${HOME}/.riotbox/plugins-staging/.claude/plugins"

# Point Claude Code's config dir at the bind-mounted session directory.
# This ensures ALL reads and writes (config, credentials, lock files) happen
# on the persistent bind mount instead of the ephemeral overlay filesystem.
# Without this, ~/.claude.json lives on the overlay and token refresh can
# fail when Claude Code's saveConfigWithLock detects a mismatch between the
# in-memory cache and the on-disk file (GH #3117 protection).
export CLAUDE_CONFIG_DIR="${HOME}/.claude"

# Pin opencode's config dir to the session-mounted location so reads and
# writes hit persistent storage instead of the overlay filesystem.
export OPENCODE_CONFIG_DIR="${HOME}/.config/opencode"

# Mark multi-project mount subdirectories as safe for git. dotglob: a project
# mounted at /workspace/.dotfiles is a project too.
shopt -s dotglob
for d in /workspace/*/; do
	[[ -d "${d}.git" ]] && git config --global --add safe.directory "${d%/}"
done
shopt -u dotglob

# Ensure Claude Code directories exist
mkdir -p ~/.claude/debug ~/.claude/plugins/cache

# Managed policy (/etc/claude-code/CLAUDE.md) is pre-rendered at build time.
# The agent's setup hook (e.g. agents/claude/setup.sh) is a no-op unless
# RIOTBOX_PROMPT overrides the template or the build-time render is missing
# (backward compat with older images).
RIOTBOX_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Shared overlay derived-cache filter. Sourced here (not from overlay-setup.sh)
# because the entrypoint composes all of these into one shell; overlay-setup.sh
# lives at ~/.riotbox/ in the image but at container/ in the repo, so a
# self-relative source would need two candidate paths.
# shellcheck source=../scripts/lib/overlay-ignore.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/lib/overlay-ignore.sh"
# Shared atomic JSON config writer, sourced ahead of the two setup scripts that
# call json_write_atomic: the entrypoint sources codegraph-setup.sh and
# context-mode-setup.sh independently and neither may depend on the other, so
# neither can own the writer.
# shellcheck source=../scripts/lib/json-write.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/lib/json-write.sh"
# The egress prompt section (RIOTBOX_EGRESS=1), sourced ahead of the agent
# loop below: each agent's container_setup calls egress_prompt_apply or
# egress_prompt_apply_shared on the prompt file that agent reads.
# shellcheck source=../scripts/lib/egress-prompt.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/lib/egress-prompt.sh"
# Credential injection (RIOTBOX_EGRESS=1 with a key the proxy injects): give
# curl and Python a CA bundle that also holds the session CA. Exported here,
# before any agent starts, so every agent and its children inherit it. It
# warns and returns 1 when it cannot; the agents still trust the CA through
# NODE_EXTRA_CA_CERTS, so the session starts either way.
# shellcheck source=../scripts/lib/egress-trust.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/lib/egress-trust.sh"
egress_trust_apply
# In an egress session, point the distro's package manager at its own HTTPS
# mirror (os/<ID>/), which the @<ID> group allows: stock repo configs use
# metalinks or plain HTTP, which the proxy refuses. It warns and returns 1
# when it cannot; the session starts either way.
# shellcheck source=../scripts/lib/egress-os.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/lib/egress-os.sh"
egress_os_apply "${RIOTBOX_SCRIPT_DIR}/os/registry.sh"
# In an egress session with a hostlink relay, give the agent localhost
# listeners for the host-loopback ports the allowlist names. It warns and
# returns 1 when it cannot; the session starts either way.
# shellcheck source=../scripts/lib/egress-hostlink.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/lib/egress-hostlink.sh"
egress_hostlink_apply
# Elapsed-time reporting for slow startup steps. Sourced ahead of
# plugin-setup.sh, which is the only caller today; it lives here rather than in
# that file for the same reason json-write.sh does — the entrypoint composes all
# of these into one shell, and a setup script may not depend on another setup
# script having been sourced first.
# shellcheck source=../scripts/lib/progress.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/lib/progress.sh"
# shellcheck source=./session-branch.sh disable=SC1091  # source path resolves only from container/; safe to skip follow
source "${RIOTBOX_SCRIPT_DIR}/session-branch.sh"
# shellcheck source=./overlay-setup.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/overlay-setup.sh"
# shellcheck source=./plugin-setup.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/plugin-setup.sh"
# shellcheck source=./startup-scripts.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/startup-scripts.sh"
# shellcheck source=./run-main.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/run-main.sh"
# RIOTBOX_EXEC_TRACE (set by libexec/trace-lib.sh with the log dir mounted at
# /riotbox-trace): run the agent under strace. A bad value was refused on the
# host; refuse it here too rather than run the agent untraced.
# shellcheck source=../scripts/lib/trace-wrap.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/lib/trace-wrap.sh"
trace_prefix /riotbox-trace || exit 1
# shellcheck disable=SC2154  # TRACE_PREFIX is set by trace_prefix (sourced above)
if [[ ${#TRACE_PREFIX[@]} -gt 0 ]] && ! command -v strace >/dev/null; then
	echo "ERROR: RIOTBOX_EXEC_TRACE is set but this image has no strace; rebuild it (riotbox rebuild)." >&2
	exit 1
fi
# shellcheck source=./headroom-summary.sh disable=SC1091
[[ -f "${RIOTBOX_SCRIPT_DIR}/headroom-summary.sh" ]] && \
	source "${RIOTBOX_SCRIPT_DIR}/headroom-summary.sh"
# shellcheck source=./codegraph-setup.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/codegraph-setup.sh"
# shellcheck source=./context-mode-setup.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/context-mode-setup.sh"
# shellcheck source=./context-mode-summary.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/context-mode-summary.sh"
# shellcheck source=./git-ai-setup.sh disable=SC1091
source "${RIOTBOX_SCRIPT_DIR}/git-ai-setup.sh"

# Nested podman setup: file caps on newuidmap/newgidmap and /etc/sub{u,g}id
# alignment with the outer keep-id user namespace. Only run when nested mode
# is requested — otherwise SELinux confinement (still in effect) blocks setcap
# and there is no inner podman to satisfy. Older images may not have shipped
# this script; tolerate its absence gracefully.
#
# Executed as a subprocess (not sourced) so its `set -euo pipefail` stays
# inside the script. Sourcing leaked nounset into this shell, which tripped
# RVM's `cd` override (loaded by ~/.bashrc above) on a later `cd` in
# plugin_setup — RVM's environment script references rvm_bash_nounset
# without a default and dies under set -u, breaking the plugin copy pipeline.
if [[ "${RIOTBOX_NESTED:-}" = "1" ]] &&
	[[ -x "${RIOTBOX_SCRIPT_DIR}/nested-podman-setup.sh" ]]; then
	"${RIOTBOX_SCRIPT_DIR}/nested-podman-setup.sh"
fi

# Plugin setup: seed settings, copy staged + host plugins, install marketplace
# plugins from config/env, wire statusline, sync enabledPlugins.
plugin_setup

# Per-agent runtime setup. The agent registry drives this — every manifest
# defines container_setup. claude renders the system prompt (a no-op when
# the build-time render is current); opencode places AGENTS.md and a merged
# opencode.jsonc with riotbox-mandatory overrides. Adding a new agent extends
# this loop with no edit to entrypoint.sh.
# shellcheck source=./agents/registry.sh
source "${RIOTBOX_SCRIPT_DIR}/agents/registry.sh"
for _agent in "${AGENT_REGISTRY[@]}"; do
	agent_call "${_agent}" container_setup
done
unset _agent

# Overlay: mount fuse-overlayfs at /workspace (sets SESSION_BRANCH=0 if active)
overlay_setup

# CodeGraph: remove MCP wiring an earlier image left in this session directory
# and hint at any unindexed project. RiotBox registers no MCP server for
# CodeGraph — the CLI covers the same ground without conflicting with Context
# Mode. Runs after overlay_setup so the hint sees the final /workspace.
codegraph_setup

# Context Mode: wire the agent-appropriate form when RIOTBOX_CONTEXT_MODE=1, or
# strip wiring an earlier session left behind. Neither feature writes an
# mcpServers entry to .claude.json any more — Claude Code gets Context Mode from
# the registered plugin (container/plugin-setup.sh) and CodeGraph is not wired at
# all — but both still read-modify-write that one document to strip what older
# images left there. Sequential calls in one shell, so the order decides which
# removal is applied to which copy: CodeGraph's lands first and Context Mode's
# strip then reads the settled file. Runs after the agent setup loop as well, so
# opencode's regenerated config is in place.
# Agents opt in by implementing the Context Mode verbs; any that does not warns
# and runs with the feature off.
context_mode_setup

# git-ai: install upstream's attribution wiring, or strip what an earlier
# session left when RIOTBOX_GIT_AI is off. Runs after the agent setup loop so
# opencode's regenerated config is already in place for the plugin to sit
# beside, and after context_mode_setup because both read-modify-write
# settings.json — the later writer has to see the settled file. Runs before
# session_branch_setup so the trace2 socket is live for the branch it creates.
git_ai_setup

# Session branch: create a dedicated branch for this session (if repo detected
# and not suppressed). Must run after all setup is complete, before the main
# command, so Claude starts on the right branch.
session_branch_setup

# User startup scripts: run any executable *.sh under
# ~/.config/riotbox/startup_scripts/ in lexicographic order. Failures
# warn and continue; the session is still usable.
startup_scripts_run

# Record headroom session start time before launching the main command so the
# perf window covers the full session.  No-op unless RIOTBOX_HEADROOM=1 and
# headroom-summary.sh was sourced (function may not exist on older images).
declare -F headroom_summary_init >/dev/null 2>&1 && headroom_summary_init
# Same window, same reason: the baseline has to be taken before the agent runs
# or the report counts bytes the agent never wrote. No-op unless Context Mode
# wired successfully; the function may be absent on an older image.
declare -F context_mode_summary_init >/dev/null 2>&1 && context_mode_summary_init

# Run the main command without exec so this shell survives to run teardown.
# run_main_command forwards podman stop's SIGTERM to it; see run-main.sh.
run_main_command "$@"
_exit_code=$?

# Print compact per-model token usage summary.  No-op unless RIOTBOX_HEADROOM=1
# and the binary + jq are available.  Never affects the exit code.
if declare -F headroom_summary_print >/dev/null 2>&1; then
	headroom_summary_print || true
fi

# Print bytes kept out this run.  No-op unless Context Mode wired successfully
# and the stats shim is present.  Never affects the exit code.
if declare -F context_mode_summary_print >/dev/null 2>&1; then
	context_mode_summary_print || true
fi

# Overlay: print exit summary with change stats
overlay_teardown

# Session branch: fast-forward merge back to the original branch on clean exit.
# On hard kill (SIGKILL) this won't run — the session branch persists on disk
# and can be merged manually.
session_branch_teardown

exit "${_exit_code}"
