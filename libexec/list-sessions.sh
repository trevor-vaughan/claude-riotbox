#!/usr/bin/env bash
set -euo pipefail
# List RiotBox session directories with project paths and usage info.
# Required env: ROOT_DIR

source "${ROOT_DIR}/scripts/mount-projects.sh"
source "${ROOT_DIR}/libexec/session-summary.sh"
resolve_data_roots
session_root="${RIOTBOX_DATA_DIR}"

if [[ ! -d "${session_root}" ]]; then
	echo "No sessions found."
	exit 0
fi
_session_list_check="$(ls -A "${session_root}")"
if [[ -z "${_session_list_check}" ]]; then
	echo "No sessions found."
	exit 0
fi

# is_session asks riotbox-core; without a usable binary every dir would read
# as "not a session". Fail once, saying why, before anything is decided.
# shellcheck disable=SC2310 # failure is propagated explicitly; it has already said why
riotbox_core_require || exit 1

found=0
# dotglob: a multi-project session key starts with the first project's
# basename, so ".dotfiles" gives a key that starts with a dot.
shopt -s dotglob
for session_dir in "${session_root}"/*/; do
	[[ -d "${session_dir}" ]] || continue
	name="$(basename "${session_dir}")"

	# Skip dirs that don't belong to a session:
	#   - backups/ is the safety backup tree, not a session.
	#   - The XDG data dir also holds the app tree on rootless installs
	#     (bin/, libexec/, scripts/, agents/, container/). Filter sessions
	#     with is_session (scripts/lib/session-state.sh).
	#     Without this, `riotbox session-list` listed app subdirs as
	#     sessions and `riotbox session-remove libexec` would delete part
	#     of the installation.
	[[ "${name}" = "backups" ]] && continue
	# shellcheck disable=SC2310 # a predicate designed for conditions
	is_session "${session_dir%/}" "${RIOTBOX_STATE_ROOT}/${name}" || continue

	found=$((found + 1))

	# .projects is container-written: read it only when it is not a link,
	# and print only its cleaned copy. Existence is checked on the recorded
	# paths.
	raw_paths=()
	# shellcheck disable=SC2310 # a refused .projects shows as unknown
	if raw="$(session_projects "${session_dir%/}")"; then
		mapfile -t raw_paths <<<"${raw}"
		cleaned="$(printf '%s\n' "${raw_paths[@]}" | terminal_clean line)"
		mapfile -t project_paths <<<"${cleaned}"
	else
		project_paths=("(unknown)")
	fi

	# Last used: the newest file anywhere in the session and state dirs
	last_used="$(session_last_used "${session_dir%/}" "${RIOTBOX_STATE_ROOT}/${name}")"
	last_used="${last_used:-unknown}"

	# Size on disk, the session's state dir included
	size="$(session_size "${session_dir%/}" "${RIOTBOX_STATE_ROOT}/${name}")"

	# Contents inventory
	contents=()
	# Claude's home: the session dir, or local/claude for sessions that did not
	# get its host config.
	for home in "${session_dir%/}" "${RIOTBOX_STATE_ROOT}/${name}/local/claude"; do
		note=""
		[[ "${home}" = "${session_dir%/}" ]] || note=" (local)"
		if [[ -d "${home}/skills" ]]; then
			skill_count="$(find "${home}/skills" -mindepth 1 -maxdepth 1 2>/dev/null | wc -l)"
			contents+=("${skill_count} skills${note}")
		fi
		[[ -f "${home}/.claude.json" ]] && contents+=("config${note}")
		[[ -f "${home}/statusline-command.sh" ]] && contents+=("statusline${note}")
	done
	contents_str="$(
		IFS=', '
		echo "${contents[*]:-empty}"
	)"

	# Whether the projects still exist on disk
	missing=()
	for i in "${!raw_paths[@]}"; do
		[[ -d "${raw_paths[i]}" ]] || missing+=("${project_paths[i]}")
	done

	# Print
	if [[ ${#project_paths[@]} -eq 1 ]]; then
		echo "${project_paths[0]}"
	else
		echo "${#project_paths[@]} projects:"
		for p in "${project_paths[@]}"; do
			echo "  ${p}"
		done
	fi
	echo "  Last used:  ${last_used}"
	echo "  Size:       ${size}    Contents: ${contents_str}"
	echo "  Key:        ${name}"
	if [[ ${#missing[@]} -gt 0 ]]; then
		echo "  WARNING: project no longer exists: ${missing[*]}"
	fi
	echo ""
done

[[ "${found}" -gt 0 ]] || echo "No sessions found."
