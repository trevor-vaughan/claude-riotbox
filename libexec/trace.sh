#!/usr/bin/env bash
set -euo pipefail
# riotbox trace — list and read the exec traces RIOTBOX_EXEC_TRACE records.
# riotbox-core's trace-* verbs do the work; this script parses the command
# line and supplies the trace root.
# Required env: ROOT_DIR

usage() {
	cat <<'USAGE'
usage: riotbox trace list
       riotbox trace log [--session NAME] [--execs] [--follow]

Read the log of a RIOTBOX_EXEC_TRACE=fast|full launch: what the agent and
everything it started executed. The logs are kept in
${XDG_DATA_HOME:-~/.local/share}/riotbox-trace/<session>/trace.log for 7
days after their last write.

  list     each session with a trace log: when it started, when it was
           last written, and its size in bytes; newest write first
  log      the session's strace output as written, with control and other
           non-printable characters escaped (\xNN, \uNNNN); --execs prints
           one line per program run (UTC time, pid, path, arguments, and the
           errno of a failed exec) and skips every other syscall; --follow
           keeps printing new lines until interrupted
  --session NAME  the session's container name, as `list` shows it;
                  without it, the session written last (named on stderr)

The log holds the arguments of every program the agent ran, and in full
mode what it read and wrote. Treat it as sensitive. See "Exec trace" in
https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/safety.md
USAGE
}

case "${1:-}" in
-h | --help | help)
	usage
	exit 0
	;;
list | log)
	sub="$1"
	shift
	;;
*)
	usage >&2
	exit 2
	;;
esac

session="" session_given=0 execs=0 follow=0
while [[ $# -gt 0 ]]; do
	case "$1" in
	--session)
		[[ $# -ge 2 ]] || {
			echo "ERROR: --session needs a session name" >&2
			usage >&2
			exit 2
		}
		session="$2"
		session_given=1
		shift 2
		;;
	--session=*)
		session="${1#--session=}"
		session_given=1
		shift
		;;
	--execs)
		execs=1
		shift
		;;
	--follow)
		follow=1
		shift
		;;
	-h | --help)
		usage
		exit 0
		;;
	-*)
		echo "ERROR: unknown option: $1" >&2
		usage >&2
		exit 2
		;;
	*) break ;;
	esac
done

if [[ "${session_given}" = 1 && -z "${session}" ]]; then
	echo "ERROR: --session needs a session name" >&2
	exit 2
fi
case "${sub}" in
list) [[ $# -eq 0 && "${session_given}" = 0 && "${execs}" = 0 && "${follow}" = 0 ]] ;;
*) [[ $# -eq 0 ]] ;;
esac || {
	echo "ERROR: wrong arguments or options for ${sub}" >&2
	usage >&2
	exit 2
}

# shellcheck source=../scripts/mount-projects.sh disable=SC1091,SC2154 # ROOT_DIR is exported by bin/riotbox
source "${ROOT_DIR}/scripts/mount-projects.sh"
resolve_data_roots
# shellcheck disable=SC2310 # it has already said why it failed
riotbox_core_require || exit 1

# shellcheck disable=SC2154 # RIOTBOX_TRACE_ROOT is set by resolve_data_roots
common=(--state-root "${RIOTBOX_TRACE_ROOT}")
# shellcheck disable=SC2154 # RIOTBOX_CORE comes from scripts/lib/riotbox-core.sh, sourced by mount-projects.sh
case "${sub}" in
list) exec "${RIOTBOX_CORE}" trace-list "${common[@]}" ;;
*)
	flags=()
	[[ "${session_given}" = 0 ]] || flags+=(--session "${session}")
	[[ "${execs}" = 0 ]] || flags+=(--execs)
	[[ "${follow}" = 0 ]] || flags+=(--follow)
	exec "${RIOTBOX_CORE}" trace-log "${common[@]}" "${flags[@]}"
	;;
esac
