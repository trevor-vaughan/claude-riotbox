#!/usr/bin/env bash
set -euo pipefail
# Remove one or more RiotBox sessions by session key or project path.
# Required env: ROOT_DIR
# Arguments: <session-key-or-path> [...]
#            | --all [--older-than Nd] [--larger-than SIZE]
#              [--project-missing] [--pending-overlays]
#
# A session is a directory under the data dir that passes is_session
# (scripts/lib/session-state.sh), plus its state dir under RIOTBOX_STATE_ROOT;
# removing a session removes both, then its RIOTBOX_CACHE_SCOPE=project cache
# volumes (remove_cache_volumes). Nothing else is ever removed: on a rootless
# install the app tree (bin/, libexec/, scripts/, ...) and backups/ share the
# data dir with the sessions.
#
# --all is `session-reset all`: reset-session.sh owns the filters and the
# safeguards (a running container, pending overlays), so they are not
# repeated here.

source "${ROOT_DIR}/scripts/mount-projects.sh"
source "${ROOT_DIR}/libexec/session-summary.sh"
source "${ROOT_DIR}/scripts/lib/cache-volumes.sh"
resolve_data_roots
session_root="${RIOTBOX_DATA_DIR}"
state_root="${RIOTBOX_STATE_ROOT}"

if [[ $# -eq 0 ]]; then
	cat >&2 <<EOF
Error: specify one or more sessions to remove, or --all.

Usage:
  riotbox session-remove <session-key-or-path> [...]
  riotbox session-remove --all [--older-than Nd] [--larger-than SIZE]
                         [--project-missing] [--pending-overlays]

Arguments can be:
  session key   The encoded key shown by 'riotbox session-list'
  project path  A path to a project directory (e.g. . or /home/user/myapp)
  --all         Remove all sessions, narrowed by the options as for
                'riotbox session-reset all'

Run 'riotbox session-list' to see available sessions.
EOF
	exit 1
fi

# is_session asks riotbox-core; without a usable binary every dir would read
# as "not a session". Fail once, saying why, before anything is decided.
# shellcheck disable=SC2310 # failure is propagated explicitly; it has already said why
riotbox_core_require || exit 1

# Collect session dirs to remove
to_remove=()

if [[ "$1" = "--all" ]]; then
	shift
	exec "${ROOT_DIR}/libexec/reset-session.sh" all "$@"
else
	for arg in "$@"; do
		if [[ -z "${arg}" ]]; then
			echo "ERROR: empty session key or path." >&2
			exit 1
		fi
		# An exact session key is one path component naming a session.
		# shellcheck disable=SC2310 # predicates designed for conditions
		if valid_session_key "${arg}" &&
			is_session "${session_root}/${arg}" "${state_root}/${arg}"; then
			to_remove+=("${session_root}/${arg}")
			continue
		fi
		# Try as a project path — resolve to session key
		if [[ -e "${arg}" ]]; then
			resolve_projects "${arg}"
			migrate_session_key
			# shellcheck disable=SC2310 # a predicate designed for conditions
			if is_session "${RIOTBOX_SESSION_DIR}" "${RIOTBOX_STATE_DIR}"; then
				to_remove+=("${RIOTBOX_SESSION_DIR}")
				continue
			fi
			echo "ERROR: no session found for project '${arg}'" >&2
			echo "Run 'riotbox session-list' to see available sessions." >&2
			exit 1
		fi
		if [[ -e "${session_root}/${arg}" ]]; then
			echo "ERROR: '${arg}' is not a session (no .projects marker or launch record); refusing to remove it." >&2
		else
			echo "ERROR: '${arg}' is not a session key or an existing path." >&2
		fi
		echo "Run 'riotbox session-list' to see available sessions." >&2
		exit 1
	done
fi

# Defence in depth: resolve_projects already refuses /, but this guards rm -rf.
for d in "${to_remove[@]}"; do
	if [[ "${d%/}" = "${session_root%/}" ]]; then
		echo "ERROR: refusing to remove the RiotBox data dir '${d}'." >&2
		exit 1
	fi
	# The state path is <state root>/<key>; a bad key would aim rm at the root.
	key="$(basename "${d}")"
	# shellcheck disable=SC2310 # a predicate designed for conditions
	if ! valid_session_key "${key}"; then
		echo "ERROR: refusing to remove state for invalid session key '${key}'." >&2
		exit 1
	fi
done

echo "Sessions to remove:"
for d in "${to_remove[@]}"; do session_summary "${d}" "${state_root}/$(basename "${d}")"; done
echo ""

read -rp "Remove ${#to_remove[@]} session(s)? [y/N] " answer
[[ "${answer}" =~ ^[Yy]$ ]] || {
	echo "Aborted."
	exit 0
}

for d in "${to_remove[@]}"; do
	rm -rf -- "${d:?}" "${state_root:?}/$(basename "${d}")"
	remove_cache_volumes "$(basename "${d}")"
done
echo "Removed ${#to_remove[@]} session(s)."
