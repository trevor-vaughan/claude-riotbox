#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# git-box-hooks.sh — read and change what `riotbox install-hooks` sets in one
# repository. Runs INSIDE the git box for libexec/install-hooks.sh, which
# decides what to do. Never run it on the host.
#
# Usage:
#   git-box-hooks.sh read
#       hookspath <value>     core.hooksPath in effect, unless it is unset
#       rewriteref <value>    one for each notes.rewriteRef of the repository
#       outside ...           see report_outside_config in git-box-guest.sh
#   git-box-hooks.sh install  Also in mode entry, where git must not run in the
#                             repository: it only edits the config as a file.
#                             GB_HOOK=1 installs GB_IN/pre-push,
#                             GB_REWRITEREF=<value> adds a notes.rewriteRef
#       hook                  the hook is in place
#       rewriteref            the setting is in place
# ─────────────────────────────────────────────────────────────────────────────
set -uo pipefail
# shellcheck source=scripts/lib/git-box-guest.sh disable=SC1091
source "${GB_IN:?}/git-box-guest.sh"

case "$1" in
read)
	# The last is the guest's own override; git obeys the one before it.
	# shellcheck disable=SC2312 # not set is an answer
	mapfile -d '' -t paths < <(git config -z --type=path --get-all core.hooksPath)
	[[ "${#paths[@]}" -lt 2 ]] || say hookspath "${paths[-2]}"
	report_outside_config
	# shellcheck disable=SC2312 # not set is an answer
	while IFS= read -r -d '' value; do
		say rewriteref "${value}"
	done < <(git config --local -z --get-all notes.rewriteRef)
	;;
install)
	if [[ -n "${GB_HOOK:-}" ]]; then
		# A link would take the hook to wherever it points.
		hooks="${GB_COMMON:?}/hooks"
		[[ ! -L "${hooks}" && ! -L "${hooks}/pre-push" ]] || fail hook-link
		# Renamed into place, so git never runs half a hook. mktemp gives 0600, so
		# the user's umask is applied by hand.
		mkdir -p "${hooks}" || fail step hooks
		new="$(mktemp "${hooks}/.pre-push.XXXXXX")" || fail step hooks
		if ! cp -- "${GB_IN}/pre-push" "${new}" || ! chmod "$(printf '%o' "$((0777 & ~0${GB_UMASK}))")" "${new}" || ! mv -fT -- "${new}" "${hooks}/pre-push"; then
			rm -f -- "${new}"
			fail step hooks
		fi
		say hook
	fi
	if [[ -n "${GB_REWRITEREF:-}" ]]; then
		config="${GB_COMMON:?}/config"
		[[ ! -L "${config}" ]] || fail link "${config}"
		git config -f "${config}" --add notes.rewriteRef "${GB_REWRITEREF}" || fail step config
		say rewriteref
	fi
	;;
*) exit 2 ;;
esac
say 'done'
