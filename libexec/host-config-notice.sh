#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# host-config-notice.sh — say what RIOTBOX_HOST_CONFIG, unset, leaves out.
#
# Sourced (not executed) by launch.sh, after agents/registry.sh and
# setup_projects (RIOTBOX_SESSION_DIR, RIOTBOX_STATE_DIR), and after
# riotbox_config_vet (RIOTBOX_ACTIVE_CONFIG_DIR). Provides:
#   host_config_notice <agent> — when RIOTBOX_HOST_CONFIG is unset or empty and
#                       the host has config or a key for <agent>, or earlier
#                       sessions that shared it left data, print on stderr
#                       which (names only, never a value) and the line that
#                       maps it. Any value is a decision and silences it.
# ─────────────────────────────────────────────────────────────────────────────

host_config_notice() {
	local agent="$1" paths names homes item path dir kept
	local -a found=()
	[[ -z "${RIOTBOX_HOST_CONFIG:-}" ]] || return 0
	paths="$(agent_call "${agent}" host_paths)"
	while read -r item; do
		[[ ! -e "${item}" ]] || found+=("${item}")
	done <<<"${paths}"
	names="$(agent_call "${agent}" env_vars)"
	while read -r item; do
		# A variable the user forwards by name (passthrough-vars.sh) does get in.
		[[ -z "${!item:-}" || " ${PASSTHROUGH_FLAGS:-} " == *" -e ${item} "* ]] || found+=("\$${item}")
	done <<<"${names}"
	homes="$(agent_call "${agent}" home_dirs)"
	# shellcheck disable=SC2154 # RIOTBOX_*_DIR are set by setup_projects
	while read -r item path; do
		[[ -n "${item}" ]] || continue
		# What a mapped agent has at this path; see _add_agent_homes.
		dir="${RIOTBOX_STATE_DIR}/${item}"
		[[ "${path}" != /home/llm/.claude ]] || dir="${RIOTBOX_SESSION_DIR}"
		[[ -d "${dir}" ]] || continue
		# RiotBox itself writes these two in every session.
		# shellcheck disable=SC2310 # find has already said why it failed
		kept="$(find "${dir}/" -mindepth 1 -maxdepth 1 ! -name .projects ! -name AGENTS.md -print -quit)" || continue
		[[ -z "${kept}" ]] || found+=("${dir} (kept from earlier sessions)")
	done <<<"${homes}"
	((${#found[@]})) || return 0
	{
		echo "Notice: this session does not get ${agent}'s config, sign-in or keys from this host:"
		printf '          %s\n' "${found[@]}"
		echo "        To share them, and to see the history of sessions that had them, put this in"
		# shellcheck disable=SC2154 # set by riotbox_config_vet
		echo "        ${RIOTBOX_ACTIVE_CONFIG_DIR%/}/config (or \"none\" instead of ${agent}, to stop this notice):"
		echo "          : \"\${RIOTBOX_HOST_CONFIG:=${agent}}\""
	} >&2
}
