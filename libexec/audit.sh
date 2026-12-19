#!/usr/bin/env bash
set -euo pipefail
# Audit untrusted repo in read-only mode.
# Required env: CONTAINER_CMD, IMAGE_NAME, ROOT_DIR
# Arguments: prompt [projects...]

# --help / -h prints usage to stdout and exits 0 so users can discover
# the verb without triggering an error. No-args prints the same to
# stderr and exits 1 — the difference is intent (browse vs. forgot the
# prompt), but the content is identical.
if [[ "${1:-}" = "-h" ]] || [[ "${1:-}" = "--help" ]]; then
	cat <<'EOF'
Usage: riotbox audit "prompt" [project ...]

Audit an untrusted repo in read-only mode. The workspace is mounted
read-only (the agent cannot modify host files) and the agent runs with
its non-interactive flags so the prompt drives the entire session.

A prompt describes what the agent should investigate. Projects default
to the current directory if not specified.

Examples:
  riotbox audit "review this code for security issues"
  riotbox audit "find SQL injection vulnerabilities" . ../shared-lib
  riotbox audit "check authentication logic" .

A prompt that starts with '-' goes after '--': riotbox audit -- "-x is a flag"
EOF
	exit 0
fi

if [[ $# -eq 0 ]]; then
	cat >&2 <<'EOF'
Usage: riotbox audit "prompt" [project ...]

A prompt is required. Run `riotbox audit --help` for examples.
EOF
	exit 1
fi

# `riotbox audit -- "-x is a flag"` ends option parsing, so a prompt may start
# with '-'. A bare `--` has no prompt after it and is refused below.
if [[ "$1" == -- && $# -ge 2 ]]; then
	shift
	task_prompt="$1"
else
	task_prompt="$1"
	# Same refusal as run.sh: an option here would reach the agent as its task.
	if [[ "${task_prompt}" == --agent* ]]; then
		echo "Error: --agent goes before the command: riotbox --agent=pi audit \"...\"" >&2
		exit 2
	fi
	if [[ "${task_prompt}" == -* ]]; then
		echo "Error: a prompt can't start with '-'; options go before the command (or use: riotbox audit -- \"-...\")." >&2
		exit 2
	fi
fi
shift
projects="${*:-}"

export RIOTBOX_READONLY=1
export RIOTBOX_PROJECTS="${projects}"

# shellcheck source=../agents/registry.sh disable=SC1091  # source path resolves only from libexec/; safe to skip follow
# shellcheck disable=SC2154  # ROOT_DIR is exported by the caller (bin/riotbox)
source "${ROOT_DIR}/agents/registry.sh"
agent="${RIOTBOX_AGENT:-claude}"
# shellcheck disable=SC2310  # if-condition handles non-zero; set -e suppression is intentional
if ! agent_is_registered "${agent}"; then
	echo "ERROR: unknown RIOTBOX_AGENT: '${agent}'" >&2
	# shellcheck disable=SC2154  # AGENT_REGISTRY is set by agents/registry.sh (sourced above)
	echo "       Registered agents: ${AGENT_REGISTRY[*]}" >&2
	exit 1
fi
# shellcheck disable=SC2312  # agent_call prints; mapfile captures its stdout deliberately
mapfile -d '' -t agent_argv < <(agent_call "${agent}" audit_argv "${task_prompt}")
exec "${ROOT_DIR}/libexec/launch.sh" "${agent_argv[@]}"
