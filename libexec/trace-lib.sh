#!/usr/bin/env bash
# trace-lib.sh — RIOTBOX_EXEC_TRACE: the launch side of the exec trace.
# Sourced by launch.sh. The agent runs under strace inside the container
# (scripts/lib/trace-wrap.sh, container/run-main.sh); this file decides
# whether a launch is traced and gives it somewhere to write.
#
# Provides:
#   trace_gate    refuse a RIOTBOX_EXEC_TRACE that is not fast, full, 0 or
#                 unset, before any side effect; set TRACE_MODE to fast, full
#                 or "" (off)
#   trace_start   for a traced launch: sweep old logs, make the session's
#                 dir, set TRACE_FLAGS (mount, SYS_PTRACE, the mode) and
#                 print the notice. Requires: TRACE_MODE, RIOTBOX_TRACE_ROOT,
#                 RIOTBOX_CORE, CONTAINER_NAME
#
# Why SYS_PTRACE: without it the kernel ignores the setuid bit of anything a
# tracer stops, so the agent's passwordless sudo stops working.

TRACE_MODE=""
TRACE_FLAGS=()
# The session dir's path inside the container; scripts/lib/trace-wrap.sh
# writes trace.log there.
TRACE_MOUNT_POINT=/riotbox-trace

trace_gate() {
	case "${RIOTBOX_EXEC_TRACE:-}" in
	"" | 0) TRACE_MODE="" ;;
	fast | full) TRACE_MODE="${RIOTBOX_EXEC_TRACE}" ;;
	*)
		printf 'ERROR: RIOTBOX_EXEC_TRACE must be fast, full or 0 (got %q)\n' "${RIOTBOX_EXEC_TRACE}" >&2
		return 1
		;;
	esac
}

# shellcheck disable=SC2154 # RIOTBOX_TRACE_ROOT, RIOTBOX_CORE and CONTAINER_NAME are set by launch.sh, which sources this file
trace_start() {
	local dir="${RIOTBOX_TRACE_ROOT}/${CONTAINER_NAME}"
	TRACE_FLAGS=()
	[[ -n "${TRACE_MODE}" ]] || return 0
	if [[ "${RIOTBOX_DRY_RUN:-0}" != "1" ]]; then
		# The root is writable by an agent that mounted the data dir, so a
		# symlink planted there would redirect the chmod below and become the
		# next agent's read-write mount. Accept only a real dir of ours.
		if [[ -e "${RIOTBOX_TRACE_ROOT}" || -L "${RIOTBOX_TRACE_ROOT}" ]]; then
			if [[ ! -d "${RIOTBOX_TRACE_ROOT}" || -L "${RIOTBOX_TRACE_ROOT}" || ! -O "${RIOTBOX_TRACE_ROOT}" ]]; then
				echo "ERROR: ${RIOTBOX_TRACE_ROOT} is not a directory owned by you (a symlink?); nothing was started." >&2
				return 1
			fi
		else
			if ! (mkdir -p -- "$(dirname -- "${RIOTBOX_TRACE_ROOT}")" && umask 077 && mkdir -- "${RIOTBOX_TRACE_ROOT}"); then
				echo "ERROR: could not create ${RIOTBOX_TRACE_ROOT} for the exec trace; nothing was started." >&2
				return 1
			fi
		fi
		chmod 700 -- "${RIOTBOX_TRACE_ROOT}" || return 1
		# Housekeeping, not a gate: a sweep that fails must not stop a launch.
		"${RIOTBOX_CORE}" trace-sweep --state-root "${RIOTBOX_TRACE_ROOT}" ||
			echo "WARNING: could not sweep old exec traces under ${RIOTBOX_TRACE_ROOT}" >&2
		# Container names are unique per launch: plain mkdir fails on any
		# existing path, a planted symlink included.
		if ! (umask 077 && mkdir -- "${dir}"); then
			echo "ERROR: ${dir} already exists or could not be created for the exec trace; nothing was started." >&2
			return 1
		fi
		chmod 700 -- "${dir}" || return 1
	fi
	# shellcheck disable=SC2034 # read by launch.sh's run command
	TRACE_FLAGS=(
		--cap-add=SYS_PTRACE
		-e "RIOTBOX_EXEC_TRACE=${TRACE_MODE}"
		-v "${dir}:${TRACE_MOUNT_POINT}:z"
	)
	# Not silenced by any *_QUIET switch: the log holds sensitive data.
	echo "exec trace (${TRACE_MODE}): ${dir}/trace.log — arguments of every program the agent runs; keep it private." >&2
	if [[ "${TRACE_MODE}" = full ]]; then
		echo "WARNING: RIOTBOX_EXEC_TRACE=full traces every syscall: expect a slow agent and a large log, and secrets in what it read and wrote." >&2
	fi
}
