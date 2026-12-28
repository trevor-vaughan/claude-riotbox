#!/usr/bin/env bash
# Helpers for tests/host-config-optin.venom.yml: a host home in which every
# agent has config, a sign-in and a key, and a launch whose engine is a stub.
# Everything host-owned holds the word HOSTSECRET.
# OPTIN_TREE is the source tree that is run; a case may point it at a copy.

OPTIN_TREE="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"

# optin_setup — sets TMP (removed on exit), HOME, SESSION and STATE.
optin_setup() {
	TMP="$(mktemp -d)"
	trap 'rm -rf "${TMP}"' EXIT
	# shellcheck source=tests/lib/launch-test-env.sh
	source "${OPTIN_TREE}/tests/lib/launch-test-env.sh"
	riotbox_test_isolate_env "${TMP}"
	export TMP HOME="${TMP}/home" XDG_DATA_HOME="${TMP}/data" RUN="${TMP}/run" ERR="${TMP}/err"
	unset PI_CODING_AGENT_DIR GOOGLE_APPLICATION_CREDENTIALS
	# The only keys are the four below, whatever the caller's environment has.
	local names name
	names="$(
		source "${OPTIN_TREE}/agents/registry.sh"
		for name in "${AGENT_REGISTRY[@]}"; do agent_call "${name}" env_vars; done
	)"
	while read -r name; do
		[[ -z "${name}" ]] || unset "${name}"
	done <<<"${names}"
	mkdir -p "${TMP}/bin" "${TMP}/p" "${HOME}/.claude/plugins" "${HOME}/.claude/skills/s" \
		"${HOME}/.config/opencode" "${HOME}/.local/share/opencode" "${HOME}/.pi/agent"
	echo '{"x":"HOSTSECRET"}' >"${HOME}/.claude.json"
	echo '{"x":"HOSTSECRET"}' >"${HOME}/.claude/.credentials.json"
	echo HOSTSECRET >"${HOME}/.claude/CLAUDE.md"
	echo HOSTSECRET >"${HOME}/.claude/skills/s/SKILL.md"
	echo HOSTSECRET >"${HOME}/.config/opencode/AGENTS.md"
	echo '{"p":{"type":"api","key":"HOSTSECRET"}}' >"${HOME}/.local/share/opencode/auth.json"
	echo HOSTSECRET >"${HOME}/.pi/agent/AGENTS.md"
	echo '{"p":{"type":"api_key","key":"HOSTSECRET"}}' >"${HOME}/.pi/agent/auth.json"
	export ANTHROPIC_API_KEY=sk-1 ANTHROPIC_AUTH_TOKEN=sk-2 OPENAI_API_KEY=sk-3 CLAUDE_CODE_USE_VERTEX=1
	# shellcheck disable=SC2016 # expanded by the stub
	printf '%s\n' '#!/usr/bin/env bash' '[[ "$1" != run || "$*" == *riotbox-gitbox-* ]] || printf "%s\n" "$*" >"${RUN}"' >"${TMP}/bin/podman"
	chmod +x "${TMP}/bin/podman"
	# shellcheck disable=SC2034 # read by the cases
	{
		SESSION="$(
			source "${OPTIN_TREE}/scripts/mount-projects.sh"
			resolve_projects "${TMP}/p" >/dev/null
			echo "${RIOTBOX_SESSION_DIR}"
		)"
		STATE="${XDG_DATA_HOME}/riotbox-state/${SESSION##*/}"
	}
}

# optin_launch — launch on ${TMP}/p. The engine's command line goes to ${RUN},
# stderr to ${ERR}.
optin_launch() {
	: >"${RUN}"
	ROOT_DIR="${OPTIN_TREE}" CONTAINER_CMD="${TMP}/bin/podman" IMAGE_NAME=riotbox RIOTBOX_PROJECTS="${TMP}/p" \
		SESSION_BRANCH=0 bash "${OPTIN_TREE}/libexec/launch.sh" bash 2>"${ERR}" >/dev/null </dev/null || {
		cat "${ERR}" >&2
		return 1
	}
}

# optin_source <container path> — print what is mounted there.
optin_source() {
	local word
	for word in $(<"${RUN}"); do
		[[ "${word}" == *:"$1" || "${word}" == *:"$1":* ]] || continue
		echo "${word%%:*}"
		return 0
	done
}

# optin_host_pattern — an ERE for a mount whose source is agent config in HOME.
optin_host_pattern() {
	printf '%s' "${HOME}/(\\.claude|\\.config/opencode|\\.local/share/opencode|\\.pi)"
}
