#!/usr/bin/env bash
set -euo pipefail
# riotbox egress — show and change the egress allowlist of running
# RIOTBOX_EGRESS=1 sessions. riotbox-core's egress-* verbs do the work; this
# script parses the command line and supplies the paths.
# Required env: ROOT_DIR, CONTAINER_CMD

usage() {
	cat <<'EOF'
usage: riotbox egress list [--all]
       riotbox egress groups
       riotbox egress allow [--session NAME] [--save] <entry | @group>
       riotbox egress deny  [--session NAME] [--save] <entry | @group>
       riotbox egress strict --enable|--disable|--clear [--session NAME] [--save]
       riotbox egress permissive --enable|--deny|--disable|--clear [--session NAME] [--save]
       riotbox egress log [--session NAME] [--would-deny] [--follow]
       riotbox egress reload [--session NAME]

Change what a running RIOTBOX_EGRESS=1 session may reach, without
restarting it. <entry> is host[:PORT] or *.domain[:PORT] (port 443 when
omitted), or http://host[:PORT] or http://*.domain[:PORT] for plain HTTP
(port 80 when omitted). PORT is a number, low-high (at most 1024 ports) or
* (every port). @group is every host of a group (see
`riotbox egress groups`).

  list     each running session: when it started, its launch's PID,
           its project dirs, its access log, whether strict mode is on
           and where that comes from, the keys its proxy injects, and
           what it allows; --all adds the stopped sessions whose state
           is not yet swept (7 days after last use), with when each
           was last active; their names work with `log --session`
  groups   every group: where it is defined, and its hosts
  allow    allow <entry> or @group in the session, now
  deny     stop allowing <entry> or @group in the session, now;
           connections already open stay open
  strict   --enable   allow only what egress.conf and this session list:
                      not even the package registries (@registries) or
                      the agent's own API hosts (@agent)
                      (a warning prints when the session is left strict
                      without @agent, also after --clear)
           --disable  turn strict mode off for the session
           --clear    drop the session's choice; egress.conf decides
  permissive --enable   forward everything, logging what the allowlist
                        would deny as would-deny (see `log`); it does
                        not stop exfiltration. Host loopback stays
                        enforced
             --deny     forward everything except what egress.conf
                        or `riotbox egress deny` denies; those
                        still get 403
             --disable  enforce the allowlist again for new
                        connections (open tunnels stay open)
             --clear    drop the session's choice; egress.conf decides
  log      what the session's proxy allowed, denied, or would deny, by
           host; --follow prints each request as it happens, until the
           session ends; --would-deny shows only what was or would be
           refused; --session also reads a stopped session's log (kept 7
           days)
  reload   re-read egress.conf into the session (into every running
           session when --session is omitted)

  --session NAME  the session's container name, printed at launch (see
                  also `riotbox egress list`); may be left out when only
                  one is running
  --save          also record the change in the egress.conf the session
                  was launched with, or in its own (RIOTBOX_EGRESS_CONF)
                  if it has one, so later sessions get it: the entry or
                  @group as a line, or strict/permissive as
                  `strict = on|off` / `permissive = on|off|deny` (--clear
                  removes it)

reload, allow, deny, strict, permissive and --save use the egress.conf of
the RIOTBOX_CONFIG_DIR each session was launched with, whichever one is set
here (a session an older release started uses the one set here); groups
lists the groups of the one set here.

See "Egress proxy" in
https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/egress.md
EOF
}

case "${1:-}" in
-h | --help | help)
	usage
	exit 0
	;;
list | groups | allow | deny | strict | permissive | log | reload)
	sub="$1"
	shift
	;;
*)
	usage >&2
	exit 2
	;;
esac

session="" session_given=0 save=0 mode="" would_deny=0 follow=0 all=0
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
	-h | --help)
		usage
		exit 0
		;;
	--save)
		save=1
		shift
		;;
	--would-deny)
		would_deny=1
		shift
		;;
	--all)
		all=1
		shift
		;;
	--follow)
		follow=1
		shift
		;;
	--enable | --deny | --disable | --clear)
		if [[ -n "${mode}" ]]; then
			if [[ "${sub}" = permissive ]]; then
				echo "ERROR: give only one of --enable, --deny, --disable and --clear" >&2
			else
				echo "ERROR: give only one of --enable, --disable and --clear" >&2
			fi
			usage >&2
			exit 2
		fi
		case "$1" in
		--enable) mode=on ;;
		--deny) mode=deny ;;
		--disable) mode=off ;;
		*) mode=clear ;;
		esac
		shift
		;;
	--)
		shift
		break
		;;
	-*)
		echo "ERROR: unknown option: $1" >&2
		usage >&2
		exit 2
		;;
	*) break ;;
	esac
done

# riotbox-core treats an empty --session as a usage error; so does this.
if [[ "${session_given}" = 1 && -z "${session}" ]]; then
	echo "ERROR: --session needs a session name" >&2
	exit 2
fi
if [[ ("${sub}" = strict || "${sub}" = permissive) && -z "${mode}" ]]; then
	if [[ "${sub}" = permissive ]]; then
		echo "ERROR: permissive needs one of --enable, --deny, --disable and --clear" >&2
	else
		echo "ERROR: strict needs one of --enable, --disable and --clear" >&2
	fi
	usage >&2
	exit 2
fi

log_flags=$((would_deny + follow))
case "${sub}" in
groups) [[ $# -eq 0 && "${all}" = 0 && "${session_given}" = 0 && "${save}" = 0 && -z "${mode}" && "${log_flags}" = 0 ]] ;;
list) [[ $# -eq 0 && "${session_given}" = 0 && "${save}" = 0 && -z "${mode}" && "${log_flags}" = 0 ]] ;;
reload) [[ $# -eq 0 && "${all}" = 0 && "${save}" = 0 && -z "${mode}" && "${log_flags}" = 0 ]] ;;
strict) [[ $# -eq 0 && "${all}" = 0 && "${log_flags}" = 0 && "${mode}" != deny ]] ;;
permissive) [[ $# -eq 0 && "${all}" = 0 && "${log_flags}" = 0 ]] ;;
log) [[ $# -eq 0 && "${all}" = 0 && "${save}" = 0 && -z "${mode}" ]] ;;
*) [[ $# -eq 1 && "${all}" = 0 && -z "${mode}" && "${log_flags}" = 0 ]] ;;
esac || {
	echo "ERROR: wrong arguments or options for ${sub}" >&2
	usage >&2
	exit 2
}

# shellcheck source=../scripts/mount-projects.sh disable=SC1091,SC2154 # ROOT_DIR is exported by bin/riotbox
source "${ROOT_DIR}/scripts/mount-projects.sh"
# shellcheck source=./egress-lib.sh disable=SC1091
source "${ROOT_DIR}/libexec/egress-lib.sh" || exit 1
resolve_data_roots
# shellcheck disable=SC2310 # it has already said why it failed
riotbox_core_require || exit 1

# shellcheck disable=SC2154 # CONTAINER_CMD comes from bin/riotbox, RIOTBOX_EGRESS_ROOT from mount-projects.sh
common=(--engine "${CONTAINER_CMD}" --state-root "${RIOTBOX_EGRESS_ROOT}")
# shellcheck disable=SC2154 # set by egress-lib.sh
conf=(--system-conf "${EGRESS_SYSTEM_CONF}" --user-conf "${EGRESS_USER_CONF}")
target=()
[[ "${session_given}" = 0 ]] || target=(--session "${session}")
[[ "${save}" = 0 ]] || target+=(--save-to "${EGRESS_USER_CONF}")
# shellcheck disable=SC2154 # RIOTBOX_CORE comes from scripts/lib/riotbox-core.sh, sourced by mount-projects.sh
case "${sub}" in
list)
	flags=()
	[[ "${all}" = 0 ]] || flags+=(--all)
	exec "${RIOTBOX_CORE}" egress-list "${common[@]}" "${flags[@]}"
	;;
groups) exec "${RIOTBOX_CORE}" egress-groups "${common[@]}" "${conf[@]}" --os-dir "${ROOT_DIR}/os" ;;
reload) exec "${RIOTBOX_CORE}" egress-reload "${common[@]}" "${conf[@]}" "${target[@]}" ;;
strict | permissive) exec "${RIOTBOX_CORE}" "egress-${sub}" "${common[@]}" "${conf[@]}" "${target[@]}" -- "${mode}" ;;
log)
	flags=()
	[[ "${would_deny}" = 0 ]] || flags+=(--would-deny)
	[[ "${follow}" = 0 ]] || flags+=(--follow)
	exec "${RIOTBOX_CORE}" egress-log "${common[@]}" "${target[@]}" "${flags[@]}"
	;;
*) exec "${RIOTBOX_CORE}" "egress-${sub}" "${common[@]}" "${conf[@]}" "${target[@]}" -- "$1" ;;
esac
