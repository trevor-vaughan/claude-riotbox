#!/usr/bin/env bash
# git's failures that matter are handled; elsewhere an empty answer is one the
# next check refuses (SC2312). The host sets every GB_ variable (SC2154).
# shellcheck disable=SC2154,SC2312
# ─────────────────────────────────────────────────────────────────────────────
# git-box-reown.sh — the repository side of `riotbox reown`. Runs INSIDE the
# git box for scripts/reown-commits.sh, once for each step. Never run it on the
# host.
#
#   inspect [<since-ref>]   GB_EMAILS: a regex for the agent's addresses.
#       identity <name> <email>
#       signing <commit.gpgsign of the repository>    only to be mentioned:
#           the host decides from the user's own config whether to sign
#       branch <name> <tip>
#       base <object-id> <short> <subject>    absent when the range has no start
#       commit <object-id> <short> <agent: 1 or empty> <author> <subject>
#                                             newest first, the whole range
#       state <kind>    dirty, dirty-unknown, pushed, stash, notes-uncovered
#       filtered <filter> <path> <1: the project's config sets it, or empty>
#                                   a file that only a filter could tell to be
#                                   unchanged, and none runs here
#       outside ...     see report_outside_config in git-box-guest.sh
#   rewrite                 The repository is read-only. git-filter-repo works
#       on a scratch repository that borrows the project's objects.
#       GB_BRANCH GB_TIP GB_BASE GB_SIGN; GB_IN/mailmap, GB_IN/git-filter-repo
#       rewritten <new tip>; output files map ("<old> <new>" lines), pack (the
#       new objects) and, with GB_SIGN=1:
#         order                 the new range, parents first
#         raw/<object-id>       its commits, and those they were made from
#         changes/<object-id>   for one of the latter, NUL-terminated: how many
#                               files it changes against its first parent, as
#                               count_changes, then <status> <path> of the first
#                               ten
#   apply                   GB_BRANCH GB_TIP GB_NEW GB_TAG; GB_IN/map, and
#       GB_IN/pack or GB_IN/order with GB_IN/signed/<object-id>
#       One transaction writes the backup tag, the branch and the notes. Until
#       then nothing refers to the new objects, so a failure leaves the
#       repository as it was. The trees are equal, so the index and the
#       worktree need no change.
#       notes <moved>, dropped <object-id>
# ─────────────────────────────────────────────────────────────────────────────
set -uo pipefail
# shellcheck source=scripts/lib/git-box-guest.sh disable=SC1091
source "${GB_IN:?}/git-box-guest.sh"
# shellcheck source=scripts/lib/git-box-refs-lib.sh disable=SC1091
source "${GB_IN}/git-box-refs-lib.sh"

AI_NOTES_REF="refs/notes/ai"
scratch="${GB_OUT:?}/scratch"

# scratch_git <args> — git in the scratch repository.
scratch_git() {
	env -u GIT_WORK_TREE -u GIT_COMMON_DIR GIT_DIR="${scratch}" git "$@"
}

# make_scratch — an empty bare repository that sees every project object.
make_scratch() {
	(
		unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
		git init -q --bare --template= --object-format="$1" "${scratch}"
	) || return 1
	cp -- "${GB_IN}/objects" "${scratch}/objects/info/alternates" || return 1
	[[ ! -f "${GB_COMMON}/shallow" ]] || cp -- "${GB_COMMON}/shallow" "${scratch}/shallow"
}

# range_commits <git-log-args...> — six NUL-terminated fields a commit.
range_commits() {
	git log -z --format='%H%x00%h%x00%ae%x00%ce%x00%an%x00%s' "$@" --
}

# report_worktree_state — say whether tracked files have uncommitted changes.
# Dirty submodule work trees are ignored; a moved submodule pointer still counts.
report_worktree_state() {
	local staged=0 path value entry
	git diff-index --cached --quiet --ignore-submodules=dirty HEAD -- || staged=$?
	[[ "${staged}" -ne 1 ]] || {
		say state dirty
		return 0
	}
	# With the filters off, each filtered file whose timestamp changed looks
	# modified. The index is read-only, so work on a copy.
	export GIT_INDEX_FILE="${GB_OUT}/index"
	if [[ "${staged}" -gt 1 ]] || ! cp -p -- "${GB_GIT_DIR}/index" "${GIT_INDEX_FILE}"; then
		say state dirty-unknown
		return 0
	fi
	git update-index -q --ignore-submodules --refresh >/dev/null
	if ! git diff-files -z --name-only --ignore-submodules=dirty >"${GB_OUT}/changed" ||
		! git check-attr -z --stdin filter <"${GB_OUT}/changed" >"${GB_OUT}/attributes"; then
		say state dirty-unknown
		return 0
	fi
	while IFS= read -r -d '' path && IFS= read -r -d '' _ && IFS= read -r -d '' value; do
		if [[ "${value}" != lfs ]] && ! has_filter "${value}"; then
			say state dirty
			return 0
		fi
		entry="$(git --literal-pathspecs ls-files --stage -- "${path}")"
		if [[ ! -f "${path}" || -L "${path}" || "${entry}" == *$'\n'* ]] || mode_changed "${entry%% *}" "${path}"; then
			say state dirty
			return 0
		elif [[ "${value}" == lfs ]]; then
			! lfs_unchanged "${path}" "" || continue
			say state dirty
			return 0
		fi
		say filtered "${value}" "${path}" "${filters["x${value}"]:-}"
	done <"${GB_OUT}/attributes"
}

# mode_changed <mode in the index> <path> — is it executable, or no longer?
mode_changed() {
	[[ "$(git config --type=bool --get core.fileMode)" != false ]] || return 1
	if [[ -x "$2" ]]; then [[ "$1" != 100755 ]]; else [[ "$1" != 100644 ]]; fi
}

inspect() {
	local branch tip base="" oldest="" oid short author_email committer_email author subject agent unpushed total=0
	local -a range=()
	say identity "$(git config user.name)" "$(git config user.email)"
	say signing "$(git config --type=bool commit.gpgsign)"
	report_outside_config
	branch="$(git symbolic-ref -q HEAD)" || fail detached
	branch="${branch#refs/heads/}"
	tip="$(git rev-parse --verify --quiet HEAD)" || fail unborn
	say branch "${branch}" "${tip}"

	if [[ -n "${1:-}" ]]; then
		base="$(git rev-parse --verify --quiet --end-of-options "$1^{commit}")" || fail bad-ref
	else
		# Start at the parent of the oldest agent commit. This minimises the
		# hash blast radius — commits before it keep their original hashes.
		while IFS= read -r -d '' oid && IFS= read -r -d '' _ && IFS= read -r -d '' author_email &&
			IFS= read -r -d '' committer_email && IFS= read -r -d '' _ && IFS= read -r -d '' _; do
			[[ ! "${author_email}" =~ ${GB_EMAILS} && ! "${committer_email}" =~ ${GB_EMAILS} ]] || oldest="${oid}"
		done < <(range_commits "${tip}")
		[[ -n "${oldest}" ]] || fail none
		base="$(git rev-parse --verify --quiet "${oldest}^")" || base=""
	fi
	range=("${tip}")
	if [[ -n "${base}" ]]; then
		range=("${base}..${tip}")
		say base "${base}" "$(git log -1 --format=%h "${base}" --)" "$(git log -1 --format=%s "${base}" --)"
	fi

	while IFS= read -r -d '' oid && IFS= read -r -d '' short && IFS= read -r -d '' author_email &&
		IFS= read -r -d '' committer_email && IFS= read -r -d '' author && IFS= read -r -d '' subject; do
		agent=""
		[[ ! "${author_email}" =~ ${GB_EMAILS} && ! "${committer_email}" =~ ${GB_EMAILS} ]] || agent=1
		say commit "${oid}" "${short}" "${agent}" "${author}" "${subject}"
		total=$((total + 1))
	done < <(range_commits "${range[@]}")

	report_worktree_state

	# A commit in range that is also reachable from a remote-tracking ref (the
	# upstream is one) has been published; its new hash will conflict with the
	# remote.
	unpushed="$(git rev-list --count "${range[@]}" --not --remotes --)" || unpushed=0
	[[ "${unpushed}" -ge "${total}" ]] || say state pushed
	! git rev-parse --verify --quiet refs/stash >/dev/null || say state stash
	if git rev-parse --verify --quiet "${AI_NOTES_REF}" >/dev/null &&
		! git config --get-all notes.rewriteRef | grep -xF -e "${AI_NOTES_REF}" -e 'refs/notes/*' >/dev/null; then
		say state notes-uncovered
	fi
}

rewrite() {
	local new range oid parent
	make_scratch "$(git rev-parse --show-object-format 2>/dev/null || echo sha1)" || fail step scratch
	scratch_git update-ref "refs/heads/${GB_BRANCH}" "${GB_TIP}" || fail step scratch
	scratch_git symbolic-ref HEAD "refs/heads/${GB_BRANCH}" || fail step scratch
	range="${GB_BASE:+${GB_BASE}..}refs/heads/${GB_BRANCH}"
	(
		unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
		# -I: a home inside the project would give Python modules to load.
		cd -- "${scratch}" && python3 -I -B "${GB_IN}/git-filter-repo" \
			--mailmap "${GB_IN}/mailmap" --force --refs "${range}"
	) || fail filter-repo
	new="$(scratch_git rev-parse --verify --quiet "refs/heads/${GB_BRANCH}")" || fail filter-repo
	# Only names and addresses may have changed.
	[[ "$(scratch_git rev-parse "${new}^{tree}")" == "$(git rev-parse "${GB_TIP}^{tree}")" ]] || fail content
	awk 'NF == 2 && $1 != "old"' "${scratch}/filter-repo/commit-map" >"${GB_OUT}/map" || fail filter-repo
	printf '%s\n' "${new}" "^${GB_TIP}" | scratch_git pack-objects -q --revs --stdout >"${GB_OUT}/pack" || fail step pack-objects
	if [[ -n "${GB_SIGN:-}" ]]; then
		mkdir "${GB_OUT}/raw" "${GB_OUT}/changes" || exit 1
		scratch_git rev-list --reverse --topo-order "${GB_BASE:+${GB_BASE}..}${new}" >"${GB_OUT}/order" || fail step rev-list
		while read -r oid; do
			scratch_git cat-file commit "${oid}" >"${GB_OUT}/raw/${oid}" || fail step cat-file
		done <"${GB_OUT}/order"
		while read -r oid parent _; do
			[[ -e "${GB_OUT}/raw/${oid}" ]] || git cat-file commit "${oid}" >"${GB_OUT}/raw/${oid}" || fail step cat-file
			[[ -n "${parent}" ]] || parent="$(git hash-object -t tree /dev/null)"
			{
				printf '%s\0' "$(count_changes "${parent}" "${oid}")"
				changed_files "${parent}" "${oid}" 2>/dev/null | head -z -n 20
			} >"${GB_OUT}/changes/${oid}"
		done < <(git rev-list --parents "${GB_BASE:+${GB_BASE}..}${GB_TIP}" --)
	fi
	say rewritten "${new}"
}

# move_notes — print the notes ref's new value after moving each note of a
# rewritten commit, or nothing when there is none to move. Works on a copy of
# the ref in the scratch repository.
#
# git-ai records AI authorship in refs/notes/ai, keyed by the SHA of the commit
# each note annotates. A note is MOVED, so it is never left behind to be counted
# twice; a commit absent from the map keeps its note exactly where it is.
# Iterates the notes rather than the map: the map holds every commit in the
# rewritten range, the notes on them are a handful.
move_notes() {
	local old="$1" list
	list="${GB_OUT}/notes"
	make_scratch "$(git rev-parse --show-object-format 2>/dev/null || echo sha1)" || return 1
	scratch_git update-ref "${AI_NOTES_REF}" "${old}" || return 1
	scratch_git notes --ref="${AI_NOTES_REF}" list >"${list}" || return 1
	awk 'FNR == NR { map[$1] = $2; next } ($2 in map) && map[$2] != $2 { print $2, map[$2] }' \
		"${GB_IN}/map" "${list}" >"${list}.all" || return 1
	# filter-repo writes an all-zero target for a commit it dropped. The note is
	# the only surviving record that the work was AI-authored.
	awk '$2 ~ /^0+$/ { print $1 }' "${list}.all" >"${list}.dropped"
	awk '$2 !~ /^0+$/' "${list}.all" >"${list}.moved"
	[[ -s "${list}.moved" ]] || return 0
	if ! git var GIT_COMMITTER_IDENT >/dev/null 2>&1; then
		export GIT_COMMITTER_NAME=riotbox GIT_COMMITTER_EMAIL=riotbox-notes@localhost
		export GIT_AUTHOR_NAME=riotbox GIT_AUTHOR_EMAIL=riotbox-notes@localhost
	fi
	scratch_git notes --ref="${AI_NOTES_REF}" copy -f --stdin <"${list}.moved" || return 1
	cut -d' ' -f1 "${list}.moved" | scratch_git notes --ref="${AI_NOTES_REF}" remove --stdin 2>/dev/null || return 1
	scratch_git rev-parse --verify "${AI_NOTES_REF}"
}

apply() {
	local oid notes_old="" notes_new=""
	if [[ -f "${GB_IN}/order" ]]; then
		while read -r oid; do
			[[ "$(git hash-object -w -t commit --no-filters -- "${GB_IN}/signed/${oid}")" == "${oid}" ]] || fail step hash-object
		done <"${GB_IN}/order"
	else
		git index-pack --stdin <"${GB_IN}/pack" >/dev/null || fail step index-pack
	fi
	[[ "$(git symbolic-ref -q HEAD)" == "refs/heads/${GB_BRANCH}" ]] || fail changed
	[[ "$(git rev-parse --verify --quiet "refs/heads/${GB_BRANCH}")" == "${GB_TIP}" ]] || fail changed
	[[ "$(git rev-parse --verify --quiet "${GB_NEW}^{tree}")" == "$(git rev-parse "${GB_TIP}^{tree}")" ]] || fail content
	git rev-list --objects --quiet "${GB_NEW}" --not "${GB_TIP}" -- || fail content

	if notes_old="$(git rev-parse --verify --quiet "${AI_NOTES_REF}")"; then
		notes_new="$(move_notes "${notes_old}")" || fail notes
		if [[ -n "${notes_new}" ]]; then
			printf '%s\n' "${notes_new}" "^${notes_old}" | scratch_git pack-objects -q --revs --stdout |
				git index-pack --stdin >/dev/null || fail notes
		fi
	fi

	{
		printf 'create refs/tags/%s\0%s\0' "${GB_TAG}" "${GB_TIP}"
		printf 'update refs/heads/%s\0%s\0%s\0' "${GB_BRANCH}" "${GB_NEW}" "${GB_TIP}"
		[[ -z "${notes_new}" ]] || printf 'update %s\0%s\0%s\0' "${AI_NOTES_REF}" "${notes_new}" "${notes_old}"
	} | git update-ref -m "riotbox reown" --stdin -z || fail changed
	[[ -z "${notes_new}" ]] || say notes "$(wc -l <"${GB_OUT}/notes.moved")"
	[[ ! -f "${GB_OUT}/notes.dropped" ]] || while read -r oid; do say dropped "${oid}"; done <"${GB_OUT}/notes.dropped"
}

case "$1" in
inspect | rewrite | apply) "$@" ;;
*) exit 2 ;;
esac
say 'done'
