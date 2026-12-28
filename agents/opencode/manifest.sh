#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# agents/opencode/manifest.sh — Manifest for the opencode CLI agent.
#
# Sourced by agents/registry.sh from both host and container contexts.
# Co-located with opencode-specific helpers under agents/opencode/:
#   manifest.sh       — this file (the contract functions)
#   setup.sh          — container-side runtime setup
#   sync-settings.sh  — host-side config sync
#
# See docs/dev/agent-contract.md for the full contract.
# ─────────────────────────────────────────────────────────────────────────────

# Resolve this manifest's own directory so sibling files load by absolute path.
_AGENT_OPENCODE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Context Mode verbs (optional contract — see docs/dev/agent-contract.md).
# shellcheck source=./context-mode.sh
source "${_AGENT_OPENCODE_DIR}/context-mode.sh"

# Removal of the GitHub/GitLab MCP entries earlier images wired (issue #19).
# shellcheck source=./forge-mcp.sh
source "${_AGENT_OPENCODE_DIR}/forge-mcp.sh"

# git-ai verbs (optional contract — see docs/dev/agent-contract.md).
# shellcheck source=./git-ai.sh
source "${_AGENT_OPENCODE_DIR}/git-ai.sh"

# Name of the binary on PATH inside the container.
agent_opencode_real_binary() {
	printf 'opencode\n'
}

# Argv for non-interactive "run with prompt" mode. opencode uses a cobra-style
# subcommand layout: `opencode run <prompt>`. The wrapper injects --auto
# immediately after `run` (see agent_opencode_wrapper_inject).
#
# Argv tokens are emitted NUL-terminated (`printf '%s\0'`) so multi-line
# prompts survive the round-trip through `mapfile -d ''`. NUL is safe —
# argv tokens cannot contain NUL bytes (execve invariant). See
# docs/dev/agent-contract.md for the full contract.
agent_opencode_run_argv() {
	local prompt="${1:?run_argv requires a prompt argument}"
	printf '%s\0' opencode run "${prompt}"
}

# Argv for "continue last session". opencode's continuation is also a
# `run` subcommand flag.
agent_opencode_resume_argv() {
	printf '%s\0' opencode run --continue
}

# Argv for read-only audit mode. Same shape as run — the read-only project
# mount is a launch-time concern, not an agent flag.
agent_opencode_audit_argv() {
	local prompt="${1:?audit_argv requires a prompt argument}"
	printf '%s\0' opencode run "${prompt}"
}

# Wrapper injection rules. opencode auto-approves permissions with --auto,
# which is registered on the `run` command and on the default `[project]`
# (TUI) command — NOT globally. It shows up under root `--help` only because
# root help documents the default command.
#
# Position therefore matters, and getting it wrong breaks opencode outright.
# Verified against v2.2.5 (`opencode --version`):
#
#   opencode --auto run "hi"      -> exit 1, run's help plus
#                                    "Unrecognized flag: --auto in command opencode run"
#   opencode --auto models        -> exit 1, same error naming `opencode models`
#   opencode run --auto "hi"      -> parses (runs the prompt)
#   opencode run --auto --help    -> run's help, exit 0
#   opencode --auto --help        -> root help, exit 0
#   opencode --auto               -> parses (TUI starts in auto mode)
#
# V2 dispatches the subcommand and then rejects --auto as a flag that
# subcommand does not own. (1.18.13 broke differently: its root parser took
# `run` as the default command's [project] positional and printed root help.)
# Every sibling subcommand (`models`, `auth`, ...) breaks the same way,
# including ones upstream adds after this comment was written. V2 also has no
# `--pure` flag, at the root or on `run`.
#
# That last point sets the rule. We cannot ask "is there a subcommand?" without
# tracking upstream's command list, and a list that falls behind would inject
# at the root in front of a subcommand we do not know — the exact breakage this
# guards against. So the test is "does argv carry a POSITIONAL token?":
#
#   no positional (bare, `--print-logs`)            -> root, TUI takes it
#   `run` present                                   -> immediately after `run`
#   any other positional (`models`, `/workspace`)   -> inject nothing
#
# The bias is deliberate. Injecting where we should not breaks the session;
# declining to inject only forfeits auto-approval. So a bare positional gets
# nothing even when it is really the TUI's [project] path — `opencode
# /workspace` runs ask-first rather than risk a subcommand we cannot recognise.
#
# opencode's parser is strict: an unknown flag exits 1 with usage
# (`opencode run --bogus hi` -> exit 1). A stale flag name here fails LOUDLY
# at session start, not silently. The Containerfile still asserts --auto
# exists at build time so the failure names what moved, rather than surfacing
# as a broken session.
agent_opencode_wrapper_inject() {
	local saw_run=0
	local saw_positional=0
	local arg
	for arg in "$@"; do
		if [[ "${arg}" != -* ]]; then
			saw_positional=1
			break
		fi
	done
	if [[ "${saw_positional}" -eq 0 ]]; then
		printf '%s\0' --auto
	fi
	for arg in "$@"; do
		printf '%s\0' "${arg}"
		if [[ "${saw_run}" -eq 0 ]] && [[ "${arg}" = "run" ]]; then
			saw_run=1
			printf '%s\0' --auto
		fi
	done
	# Env hints go to the wrapper-allocated sidecar file (one KEY=VAL per
	# line). The wrapper reads + exports it after we return. Stderr is
	# reserved for user-facing diagnostics.
	if [[ "${saw_run}" -eq 1 ]] && [[ -n "${RIOTBOX_INJECT_ENV_FILE:-}" ]]; then
		printf 'CI=true\n' >>"${RIOTBOX_INJECT_ENV_FILE}"
	fi
}

# Optional verb: argv for headroom interposition (RIOTBOX_HEADROOM=1).
# Helper-shaped rather than wrap-shaped: headroom-exec.sh owns the proxy so
# that memory can be enabled without `wrap opencode --memory` writing to the
# caller's checkout, then delegates routing and launch to `headroom wrap
# opencode --no-proxy`. That helper's header carries the full rationale and
# is the single place to update it. No `--` separator here: the helper
# defines no flags of its own, so every token after argv[0] is a user arg.
agent_opencode_headroom_argv() {
	printf '%s\0' "${_AGENT_OPENCODE_DIR}/headroom-exec.sh"
	local arg
	for arg in "$@"; do
		printf '%s\0' "${arg}"
	done
}

# Container-side runtime setup. setup.sh places AGENTS.md and a merged
# opencode.jsonc (combining host opencode.json + opencode.jsonc with
# riotbox-mandatory overrides) on every container start; both are idempotent.
# Then strip any GitHub/GitLab MCP entry an earlier
# image left in the persisted opencode.jsonc, which opencode_setup merges back
# in. AGENTS.md gets the egress prompt section at every start, egress or
# not, in its session-agnostic form: every session of the project shares the
# file (scripts/lib/egress-prompt.sh).
# entrypoint.sh runs this before context_mode_setup, after sourcing
# scripts/lib/json-write.sh and scripts/lib/egress-prompt.sh.
agent_opencode_container_setup() {
	# shellcheck source=./setup.sh
	source "${_AGENT_OPENCODE_DIR}/setup.sh"
	opencode_setup
	# From scripts/lib/egress-prompt.sh, which container/entrypoint.sh sources.
	egress_prompt_apply_shared "${HOME}/.config/opencode/AGENTS.md"
	opencode_strip_forge_mcp_entries
}

# Host-side config sync. sync-settings.sh copies the host opencode config
# tree into the state dir ($2) and emits volume flags (including the
# one for a copy of auth.json when present). The session dir ($1) is unused.
agent_opencode_host_sync() {
	local state_dir="${2:?host_sync requires a state_dir argument}"
	"${_AGENT_OPENCODE_DIR}/sync-settings.sh" \
		"${HOME}/.config/opencode" \
		"${HOME}/.local/share/opencode" \
		"${state_dir}"
}

# The directories opencode keeps its own files in. Unmapped, it gets them from
# <state>/local/ (docs/dev/agent-contract.md).
agent_opencode_home_dirs() {
	echo "opencode-config /home/llm/.config/opencode"
	echo "opencode-data /home/llm/.local/share/opencode"
}

# The host paths sync-settings.sh reads, for the launch notice.
agent_opencode_host_paths() {
	printf '%s\n' "${HOME}/.local/share/opencode/auth.json" "${HOME}/.config/opencode"
}

# Print the env var names this agent reads (one per line). The launcher
# unions these across the mapped agents to build the passthrough set.
# Names only — no values; the container runtime copies values from the
# caller's environment via `-e <name>` (see passthrough-vars.sh).
#
# opencode is provider-agnostic: it reads each provider's own API key when
# configured to use that provider. We list every key opencode supports
# upstream so users can switch providers without re-editing this manifest.
agent_opencode_env_vars() {
	cat <<'EOF'
ANTHROPIC_API_KEY
OPENAI_API_KEY
OPENROUTER_API_KEY
GEMINI_API_KEY
GROQ_API_KEY
MISTRAL_API_KEY
DEEPSEEK_API_KEY
XAI_API_KEY
EOF
}

# agent_opencode_egress_hosts — the hosts opencode must reach through the
# RIOTBOX_EGRESS=1 proxy (docs/dev/agent-contract.md): the API host of each
# provider whose key env_vars passes through, in the same order, then
# models.opencode.ai, the model catalogue opencode 2 fetches at start
# (defaultSource, packages/core/src/models-dev.ts:494 in anomalyco/opencode;
# overridable only via OPENCODE_MODELS_URL). V1's models.dev is no longer
# contacted, so it is not listed.
agent_opencode_egress_hosts() {
	cat <<'EOF'
api.anthropic.com
api.openai.com
openrouter.ai
generativelanguage.googleapis.com
api.groq.com
api.mistral.ai
api.deepseek.com
api.x.ai
models.opencode.ai
EOF
}
