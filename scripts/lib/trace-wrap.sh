#!/usr/bin/env bash
# trace-wrap.sh — RIOTBOX_EXEC_TRACE inside the container.
# Sourced by container/entrypoint.sh; run_main_command (run-main.sh) runs the
# agent under TRACE_PREFIX.
#
# Provides:
#   trace_prefix <dir>   set TRACE_PREFIX to the strace command that logs to
#                        <dir>/trace.log for RIOTBOX_EXEC_TRACE (empty when
#                        it is unset or 0), and create that log with mode
#                        0600 (strace would use the umask's 0644); return 1
#                        for any other value or when the log cannot be made
#
# strace flags, each load-bearing (spike, 2026-12-14):
#   -D     run the tracer as a detached grandchild: the agent stays a direct
#          child of run_main_command, so SIGTERM, wait and the exit status
#          work as untraced, and a background process the agent leaves behind
#          cannot hold the session open (the tracer exits with the last
#          traced descendant)
#   -I 4   survive SIGINT; at the default, Ctrl-C kills strace, which detaches
#          and stops logging without a word
#   -f     follow forks: the agent's children are the point
#   -ttt   epoch timestamps, comparable with the egress access log
# No --seccomp-bpf: it makes strace set no_new_privs on the agent, and sudo
# refuses to run under that flag.

TRACE_PREFIX=()

trace_prefix() {
	local dir="$1"
	TRACE_PREFIX=()
	# shellcheck disable=SC2054  # the commas are part of the strace -e argument
	case "${RIOTBOX_EXEC_TRACE:-}" in
	"" | 0) ;;
	fast) TRACE_PREFIX=(strace -D -I 4 -f -ttt -s 4096 -e trace=execve,execveat -o "${dir}/trace.log") ;;
	full) TRACE_PREFIX=(strace -D -I 4 -f -ttt -s 256 -o "${dir}/trace.log") ;;
	*)
		printf 'ERROR: RIOTBOX_EXEC_TRACE must be fast, full or 0 (got %q)\n' "${RIOTBOX_EXEC_TRACE}" >&2
		return 1
		;;
	esac
	[[ ${#TRACE_PREFIX[@]} -gt 0 ]] || return 0
	# strace -o truncates an existing file and keeps its mode.
	if ! (umask 077 && : >"${dir}/trace.log"); then
		echo "ERROR: could not create ${dir}/trace.log for the exec trace." >&2
		TRACE_PREFIX=()
		return 1
	fi
}
