#!/usr/bin/env bash
# Functions here return their verdict, so testing one in a condition is its
# use, and every one handles its own failures (SC2310). Output that cannot be
# read counts as empty: nothing is then listed or selected (SC2312).
# shellcheck disable=SC2310,SC2312
set -euo pipefail
# ─────────────────────────────────────────────────────────────────────────────
# checkpoints.sh — find, keep and delete RiotBox checkpoint snapshots and backups.
#
# checkpoint.sh stores each pre-session snapshot at
# refs/riotbox/checkpoints/<timestamp>. That namespace sits outside refs/heads
# and refs/tags on purpose: `git tag`, `git describe` and `git push` (including
# --all and --tags) never see it, so the safety net cannot pollute the user's
# repository.
#
# `git log` is the exception, and it is worth being precise about: `--all` means
# every ref under refs/, refs/riotbox included, so `git log --all`, `gitk --all`
# and any GUI that defaults to all refs DO show the snapshot commits. They show
# up undecorated, with no ref name attached, because no branch or tag points at
# them. So git can put a snapshot in front of the user but never names it —
# this script is the entire discovery and management surface for them.
#
# Subcommands, dispatched by bin/riotbox as the verbs in parentheses:
#   list [project...]              (riotbox checkpoints) Read-only listing.
#   tag <timestamp> [project]      (riotbox checkpoint-tag) Promote one
#                                  snapshot to a real, visible tag.
#   prune [project...] <selector>  (riotbox checkpoint-prune) Delete snapshot
#                                  refs; one selector required.
#   backups                        (riotbox backups) Read-only listing of the
#                                  backup stores, largest first.
#   backup-prune [project...] <selector>
#                                  (riotbox backup-prune) Delete snapshot refs
#                                  in backup stores, or orphaned stores; gc.
#
# A snapshot can also exist only in the project's backup store: checkpoint.sh
# does not write to a repository that lies outside the project (a linked
# worktree, a submodule) or is not the user's to write, and checkpoint-prune
# deletes from the project alone. `list` shows those with
# commands of their own; `tag` and `prune` say where they are.
#
# git runs on a project only in the git box (scripts/lib/git-box.sh), once for
# each project and step, and what comes back is untrusted. In the backup
# stores it runs on the host.
#
# Exit codes: 0 success, 1 operational failure, 2 usage error — matching
# bin/riotbox's own unknown-command exit 2.
#
# `prune --older-than` needs GNU date (`date -d`), which is the one
# non-portable dependency here; list, tag and the other selectors are
# POSIX-portable. RiotBox already assumes GNU coreutils elsewhere
# (git-box-refs-lib.sh uses `head -z`), and the failure is closed: on a
# host without it the age cannot be computed and nothing is deleted.
#
# Required env: ROOT_DIR
# Optional env: CONTAINER_CMD, IMAGE_NAME (as bin/riotbox exports them)
# ─────────────────────────────────────────────────────────────────────────────

ROOT_DIR="$(realpath -- "${ROOT_DIR}")"
source "${ROOT_DIR}/scripts/mount-projects.sh"
# shellcheck source=scripts/lib/git-box.sh
source "${ROOT_DIR}/scripts/lib/git-box.sh"
# shellcheck source=scripts/lib/git-box-refs-lib.sh
source "${ROOT_DIR}/scripts/lib/git-box-refs-lib.sh"

# The three ref namespaces this script knows about. Only the first is created
# by RiotBox today; the second is created on request by `tag`; the third is
# what RiotBox used to create before snapshots moved out of refs/tags, and is
# only ever read or deleted here.
SNAPSHOT_NS="refs/riotbox/checkpoints"
TAG_NS="riotbox-snapshot"
LEGACY_NS="riotbox-checkpoint"
# Where `riotbox help` points users; rpm/deb installs carry no docs/ tree.
DOCS_URL="https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage"

# A session timestamp as `date +%Y%m%d-%H%M%S` writes it. Nothing outside this
# shape is ever deleted: a ref in the snapshot namespace that does not match
# was put there by a human or another tool, and is not ours to remove.
TS_RE='^[0-9]{8}-[0-9]{6}$'
# The whole name of a ref RiotBox made. The last component alone proves nothing.
SNAPSHOT_RE="^(${SNAPSHOT_NS}|refs/tags/${LEGACY_NS})/[0-9]{8}-[0-9]{6}$"

# In their place: the commit names some, but RiotBox did not record it.
UNPROVEN='?'
# So many snapshots that are not on record does a listing show, of each kind.
DOUBTFUL_SHOWN=50

# _resolve <projects> — resolve_projects, then leave the current directory: it
# is usually a project, and host git must not find it.
_resolve() {
	resolve_projects "$1" && cd /
}

# Named for the verbs the user types, not for this file's own subcommands: a
# usage message that says `checkpoints.sh prune` sends them looking for a
# libexec path they have no reason to know about. Same three verbs, same order
# and same wording as bin/riotbox's own help.
_usage() {
	cat <<'EOF'
Usage: riotbox checkpoints [project...]
       riotbox checkpoint-tag <timestamp> [project]
       riotbox checkpoint-prune [project...] <selector> [--force]
       riotbox backups
       riotbox backup-prune [project...] <selector> [--all] [--force]

  checkpoints [project...]           List checkpoint snapshots (read-only).
  checkpoint-tag <ts> [project]      Tag a snapshot as riotbox-snapshot/<ts>.
  checkpoint-prune [project...]      Delete snapshot refs. Exactly one selector:
                                       --keep <N>          keep the N newest per project
                                       --older-than <N>d   keep those newer than N days
                                       --legacy            delete legacy riotbox-checkpoint/* tags
                                     Add --force (-f) to skip the confirmation.
  backups                            List backup stores: size, snapshots, project, status.
  backup-prune [project...]          Delete snapshot refs from backup stores, then git gc.
                                     Exactly one selector:
                                       --keep <N>          keep the N newest per store
                                       --older-than <N>d   keep those newer than N days
                                       --orphans           delete whole stores whose project
                                                           is gone (an unmounted drive or a
                                                           moved directory counts as gone)
                                     --all prunes every store instead of the named projects.
                                     Add --force (-f) to skip the confirmation.

Projects default to the current directory.
EOF
}

# The size column of a listing, from a snapshot_records size.
_size_label() {
	case "$1" in
	1) echo "1 file" ;;
	*[!0-9+]* | "") git_box_clean "$1" ;;
	*) echo "$1 files" ;;
	esac
}

# _read_records — read RiotBox's record of the snapshots it made, once. MADE has
# "<kind> <size> <base> <filters>" for each "<ref> <object-id>"; see
# _record_snapshot in checkpoint.sh. Releases before that wrote less.
_read_records() {
	local oid ref made
	[[ -z "${MADE_READ:-}" ]] || return 0
	declare -gA MADE=()
	while read -r oid ref made; do MADE["${ref} ${oid}"]="${made}"; done < <(cat -- "${RIOTBOX_DATA_DIR}"/backups/.made/* 2>/dev/null)
	MADE_READ=1
}

# _believe <ref> <object-id>
#   Correct what a snapshot's commit says of itself, in the caller's size, base
#   and filters, by RiotBox's record: on a clean tree the snapshot is the
#   project's own commit, and an agent can give that any subject and body. The
#   body would become a list of files to restore. It can also change what git
#   reads in the project under the ID of the real one.
_believe() {
	local kind="" was_size="" was_base="" was_filters=""
	_read_records
	read -r kind was_size was_base was_filters <<<"${MADE["$1 $2"]:-}" || :
	if [[ -n "${was_base}" ]]; then
		size="${was_size}" filters="${was_filters}"
		[[ "${#base}" -ge 7 && "${was_base}" == "${base}"* ]] || base="${was_base:0:12}"
		return 0
	fi
	case "${kind}" in
	made) ;;
	head)
		size=clean filters=""
		[[ "${#base}" -ge 7 && "$2" == "${base}"* ]] || base="${2:0:12}"
		;;
	*) [[ -z "${filters}" ]] || filters="${UNPROVEN}" ;;
	esac
}

# _known_refs <store> <project-top> — fill STORED, the object ID of each snapshot
# in the project's store, and OWN_MADE, the names on record for the project.
_known_refs() {
	local ref oid
	declare -gA STORED=() OWN_MADE=()
	while read -r _ ref _; do [[ -z "${ref}" ]] || OWN_MADE["${ref}"]=1; done < <(cat -- "${RIOTBOX_DATA_DIR}/backups/.made/$(_store_name "$2")" 2>/dev/null)
	[[ -n "$1" ]] || return 0
	while read -r ref oid; do STORED["${ref}"]="${oid}"; done < <(git_box_store_git "$1" for-each-ref --format='%(refname) %(objectname)' "${SNAPSHOT_NS}" 2>/dev/null)
}

# _standing <ref> <object-id>
#   After _known_refs: is this the snapshot that RiotBox made? An agent can write
#   any ref in the project. Sets STANDING:
#     known      it is on record, or the store has the same
#     replaced   RiotBox made another one under this name
#     unknown    no trace of it. Releases up to v0.9.0 kept no record, and a
#                backup can have failed.
_standing() {
	_read_records
	STANDING=known
	if [[ -n "${MADE["$1 $2"]+x}" || "${STORED["$1"]:-}" == "$2" ]]; then return 0; fi
	STANDING=unknown
	[[ -z "${STORED["$1"]:-}${OWN_MADE["$1"]:-}" ]] || STANDING=replaced
}

# _project_refs <namespace>...
#   List the refs of the repository git_box_locate found, in one box. Fills
#   PROJECT_REFS, one "<namespace> <ref> <object-id> <size> <base> <filters>"
#   entry a ref, tab-separated. PROJECT_OTHER gets the names that are not a timestamp,
#   cleaned: to be shown and nothing else. Fails with BOX_WHY.
_project_refs() {
	PROJECT_REFS=() PROJECT_OTHER=()
	declare -gA PROJECT_SEEN=()
	_PROJECT_ASKED=" $* "
	if [[ -z "${BOX_TOP}" ]]; then
		BOX_WHY="${BOX_WHY:-git cannot read the repository}"
		return 1
	fi
	git_box_read_only
	git_box_prepare && git_box_task 600 _project_ref git-box-refs.sh -- list "$@"
}

# _whole_refs — fill WHOLE with the object IDs of PROJECT_REFS that the
# repository still has with all they reach. Without an answer, none.
_whole_refs() {
	local entry oid
	declare -gA WHOLE=()
	[[ ${#PROJECT_REFS[@]} -gt 0 ]] && git_box_prepare || return 0
	for entry in "${PROJECT_REFS[@]}"; do
		IFS=$'\t' read -r _ _ oid _ <<<"${entry}"
		printf '%s\n' "${oid}"
	done >"${GIT_BOX_IN}/check"
	git_box_task 900 _whole_ref git-box-refs.sh -- whole || :
}
_whole_ref() {
	[[ "$1" != whole || ! "${2:-}" =~ ^[0-9a-f]{40,64}$ ]] || WHOLE["$2"]=1
}

# One message of _project_refs. A ref name goes into commands, tables and array
# subscripts, and an object ID back into git. So only the exact name that
# RiotBox gives a snapshot passes, in a namespace that was asked for, and once.
_project_ref() {
	[[ "$1" == ref && $# -eq 7 && "$7" =~ ${GIT_BOX_FILTERS_RE} && ${#7} -le 4096 ]] || return 0
	[[ "${_PROJECT_ASKED}" == *" $2 "* && "$3" == "$2/"* ]] || return 0
	if [[ ! "${3#"$2/"}" =~ ${TS_RE} ]]; then
		[[ ${#PROJECT_OTHER[@]} -ge 100 ]] || PROJECT_OTHER+=("$(git_box_clean "${3:0:300}")")
		return 0
	fi
	[[ "$4" =~ ^[0-9a-f]{40,64}$ && -z "${PROJECT_SEEN["$3"]:-}" ]] || return 0
	[[ "$5" =~ ^([0-9]{1,12}\+?|clean|initial|\?)$ && "$6" =~ ^([0-9a-f]{1,64}|none|\?)$ ]] || return 0
	local size="$5" base="$6" filters="$7"
	_believe "$3" "$4"
	PROJECT_SEEN["$3"]=1
	PROJECT_REFS+=("$2"$'\t'"$3"$'\t'"$4"$'\t'"${size}"$'\t'"${base}"$'\t'"${filters}")
}

# _index_stores
#   Read every backup store's recorded project once: STORES, STORE_ORIGINS and
#   STORE_COMMONS (the common git dir of that project's repository, empty when
#   there is none) are parallel arrays. Overwrites the BOX_ variables.
_index_stores() {
	local store origin
	STORES=() STORE_ORIGINS=() STORE_COMMONS=() STORES_INDEXED=1
	for store in "${RIOTBOX_DATA_DIR}"/backups/*.git; do
		[[ -d "${store}" ]] || continue
		origin="$(git_box_store_git "${store}" config --get remote.origin.url 2>/dev/null || true)"
		BOX_COMMON=""
		[[ "${origin}" != /* || ! -d "${origin}" ]] || git_box_locate "${origin}"
		STORES+=("${store}")
		STORE_ORIGINS+=("${origin}")
		STORE_COMMONS+=("${BOX_COMMON}")
	done
}

# _store_name <project-top> — what checkpoint.sh calls its store, without ".git".
_store_name() {
	printf '%s\n' "$1" | sed 's|/|-|g; s|^-||'
}

# _own_store <project-top> — print the store that belongs to this very project
# directory, or nothing.
_own_store() {
	local i
	for i in "${!STORES[@]}"; do
		if [[ "${STORE_ORIGINS[i]}" == "$1" ]]; then
			printf '%s\n' "${STORES[i]}"
			return 0
		fi
	done
}

# _store_only <store>
#   Fill STORE_ONLY with "<ref> <object-id> <size> <base> <filters>" entries,
#   tab-separated, for the store's snapshots that PROJECT_REFS does not hold.
_store_only() {
	local store="$1" ref oid size base filters entry
	local -A here=()
	STORE_ONLY=()
	[[ -n "${store}" ]] || return 0
	for entry in "${PROJECT_REFS[@]}"; do
		IFS=$'\t' read -r _ ref oid _ <<<"${entry}"
		here["${ref} ${oid}"]=1
	done
	while LC_ALL=C IFS= read -r -d '' ref && LC_ALL=C IFS= read -r -d '' oid && LC_ALL=C IFS= read -r -d '' size &&
		LC_ALL=C IFS= read -r -d '' base && LC_ALL=C IFS= read -r -d '' filters; do
		# Releases up to v0.9.0 copied any name from the project.
		[[ "${ref}" =~ ${SNAPSHOT_RE} ]] || continue
		_believe "${ref}" "${oid}"
		[[ -n "${here["${ref} ${oid}"]:-}" ]] || STORE_ONLY+=("${ref}"$'\t'"${oid}"$'\t'"${size}"$'\t'"${base}"$'\t'"${filters}")
	done < <(cd -- "${store}" && GIT_DIR=. snapshot_records "${SNAPSHOT_NS}")
}

_list_project() {
	local dir="$1" kind top common why="" store i unread="" outside
	git_box_locate "${dir}"
	kind="${BOX_KIND}" common="${BOX_COMMON}" why="${BOX_WHY}" outside="${BOX_OUTSIDE}"
	# The hints below are pasted verbatim, and `restore ... -- .` is relative to
	# whatever directory `git -C` puts it in — so a hint naming a SUBDIRECTORY
	# restores only that subtree, silently, while looking like it worked. Name
	# the worktree top level instead.
	top="${dir}"
	[[ "${kind}" != repo ]] || top="${BOX_TOP}"
	local writable=""
	[[ "${kind}" != repo || ! -w "${common}" || ! -w "${common}/objects" ]] || writable=1

	echo "Project: $(git_box_clean "${dir}")"
	PROJECT_REFS=() PROJECT_OTHER=()
	case "${kind}" in
	none) echo "  Not a git repository — RiotBox has no snapshots in it." ;;
	refused)
		unread="${why}"
		;;
	*)
		# What the store holds is listed all the same, so nothing here stops
		# or offers to build an image.
		if ! git_box_ready || ! _project_refs "${SNAPSHOT_NS}" "refs/tags/${LEGACY_NS}"; then unread="${BOX_WHY:-git failed}"; fi
		;;
	esac
	if [[ -n "${unread}" ]]; then
		echo "ERROR: ${dir}: cannot look into the project: $(git_box_clean "${unread}")" >&2
		git_box_show_fix >&2
		LIST_FAILED=1
	fi

	local -a snapshots=() legacy=() other=("${PROJECT_OTHER[@]}")
	local entry namespace ref oid size base filters
	for entry in "${PROJECT_REFS[@]}"; do
		if [[ "${entry}" == "${SNAPSHOT_NS}"$'\t'* ]]; then snapshots+=("${entry}"); else legacy+=("${entry}"); fi
	done
	store="$(_own_store "${top}")"
	_store_only "${store}"
	_known_refs "${store}" "${top}"

	if [[ ${#snapshots[@]} -gt 0 ]]; then
		echo "  Snapshots (in ${SNAPSHOT_NS} — no branch, no tag, so git tag, git describe"
		echo "  and git push never show them; git log --all shows the commits, unnamed):"
		UNFILTERED=""
		local -A doubtful=()
		local hidden=0
		for entry in "${snapshots[@]}"; do
			IFS=$'\t' read -r namespace ref oid size base filters <<<"${entry}"
			_standing "${ref}" "${oid}"
			if [[ "${STANDING}" != known ]]; then
				doubtful["${STANDING}"]=$((${doubtful["${STANDING}"]:-0} + 1))
				# An agent can make any number, and they must not bury the others.
				if [[ "${doubtful["${STANDING}"]}" -gt "${DOUBTFUL_SHOWN}" ]]; then
					hidden=$((hidden + 1))
					continue
				fi
			fi
			_list_row "${ref}" "${size}" "${base}" "${filters}" "${STANDING}"
		done
		[[ "${hidden}" -eq 0 ]] || echo "    and ${hidden} more that RiotBox has no record of"
		_list_doubts "${doubtful[replaced]:-}" "${doubtful[unknown]:-}"
		_list_restore_notes "<ref>"
		echo "    git -C $(git_box_word "${top}") restore --source=<ref> --staged --worktree -- ."
		_list_unfiltered "${top}" "<ref>"
		_list_diff_notes "${top}" "<ref>"
	elif [[ ${#STORE_ONLY[@]} -eq 0 && "${kind}" != none && -z "${unread}" ]]; then
		echo "  No checkpoint snapshots. RiotBox takes one at the start of each session."
	fi

	if [[ ${#other[@]} -gt 0 ]]; then
		echo "  Not named like a snapshot, so not RiotBox's:"
		printf '    %s\n' "${other[@]}"
	fi

	if [[ ${#STORE_ONLY[@]} -gt 0 ]]; then
		if [[ -n "${unread}" ]]; then
			echo "  In the backup store ${store}"
			echo "  (whether the project holds them too is not known):"
		else
			echo "  Only in the backup store ${store}"
			if [[ "${kind}" == none ]]; then
				echo "  (the project has no git repository any more):"
			elif [[ -n "${outside}" ]]; then
				echo "  (RiotBox does not write snapshots to a repository outside the project):"
			elif [[ -z "${writable}" ]]; then
				echo "  (you cannot write to the project's repository):"
			else
				echo "  (pruned from the project, or deleted or replaced there):"
			fi
		fi
		UNFILTERED=""
		for entry in "${STORE_ONLY[@]}"; do
			IFS=$'\t' read -r ref oid size base filters <<<"${entry}"
			_list_row "${ref}" "${size}" "${base}" "${filters}"
		done
		if [[ -n "${writable}" ]]; then
			_list_restore_notes "FETCH_HEAD"
			echo "    $(_fetch_command "${top}" "${store}" "${SNAPSHOT_NS}/<timestamp>")"
			echo "    git -C $(git_box_word "${top}") restore --source=FETCH_HEAD --staged --worktree -- ."
			_list_unfiltered "${top}" "FETCH_HEAD"
			_list_diff_notes "${top}" "FETCH_HEAD"
		else
			echo "  Restore one into a new directory:"
			echo "    git clone --no-hardlinks --no-checkout $(git_box_word "${store}") <new-dir>"
			echo "    git -C <new-dir> fetch --no-tags origin ${SNAPSHOT_NS}/<timestamp>"
			echo "    git -C <new-dir> checkout --detach FETCH_HEAD"
			if [[ -n "${UNFILTERED}" ]]; then
				echo "  One marked * holds files that its git filter must not touch. Use this last step:"
				echo "    git -C <new-dir>$(_filters_off "${UNFILTERED}") checkout --detach FETCH_HEAD"
			fi
		fi
	fi

	# A worktree of the same repository keeps its snapshots in its own store,
	# where nobody would look from here.
	for i in "${!STORES[@]}"; do
		[[ -n "${common}" && "${STORE_COMMONS[i]}" == "${common}" && "${STORES[i]}" != "${store}" ]] || continue
		echo "  Another checkout of this repository has a backup store:"
		echo "    riotbox checkpoints $(git_box_word "${STORE_ORIGINS[i]}")"
	done

	_list_legacy "${top}" "${legacy[@]}"
}

# _list_doubts <replaced> <unknown> — explain the marks of _list_row, if either
# number is not empty.
_list_doubts() {
	if [[ -n "$1" ]]; then
		echo "  REPLACED: RiotBox made another snapshot under this name, and the project's was changed"
		echo "  since. Do not restore this one. If the backup store has the real one, it is listed below."
	fi
	if [[ -n "$2" ]]; then
		echo "  (no record): RiotBox cannot tell whether it made this one. That is normal for a snapshot"
		echo "  of v0.9.0 or older. If you did not use such a release then, look at it before you restore"
		echo "  it: a session can make one that looks real."
	fi
}

# _list_row <ref> <size> <base> <filters> [<standing>] — one snapshot. Adds its
# filters to UNFILTERED.
_list_row() {
	local mark=""
	case "${5:-known}" in
	replaced) mark="  REPLACED" ;;
	unknown) mark="  (no record)" ;;
	*) ;;
	esac
	if [[ "$4" == "${UNPROVEN}" ]]; then
		printf '    %-15s  %-9s  %s  pre-session HEAD %s%s\n' "${1##*/}" "$(_size_label "$2")" "$1" "$3" "${mark}"
		echo "      (says that it holds files stored without a git filter, but RiotBox has no record"
		echo "      that it made it: look at it before you restore it)"
		return 0
	fi
	printf '    %-15s  %-9s  %s  pre-session HEAD %s%s%s\n' "${1##*/}" "$(_size_label "$2")" "$1" "$3" "${mark}" "${4:+  * without its filter: $4}"
	[[ -z "$4" ]] || UNFILTERED+="${UNFILTERED:+, }$4"
}

# _filters_off <filters> — print the options that keep git from running them.
_filters_off() {
	local name
	local -A off=()
	while IFS= read -r name; do
		[[ -n "${name}" && -z "${off["${name}"]:-}" ]] || continue
		off["${name}"]=1
		printf ' -c %q -c %q -c %q' "filter.${name}.smudge=" "filter.${name}.process=" "filter.${name}.required=false"
	done <<<"${1//, /$'\n'}"
}

# _list_unfiltered <project-top> <source> — how to restore a snapshot that holds
# some files as they were on disk, if one listed does. git-box-snapshot.sh put
# the pathspecs of the other files into the commit's body. Those files go back
# without --staged: in the index, git would take the unfiltered content for
# what to commit.
_list_unfiltered() {
	local git
	[[ -n "${UNFILTERED}" ]] || return 0
	git="git -C $(git_box_word "$1")"
	echo "  A snapshot marked * holds some files as they were on disk, and their git filter"
	echo "  must not touch them. Restore it with these two instead: all but those, then those:"
	echo "    ${git} log -1 --format=%b $2 -- | grep . | ${git} restore --source=$2 --staged --worktree --pathspec-from-file=-"
	echo "    ${git} log -1 --format=%b $2 -- | sed -n 's/:(top,exclude,literal)/:(top,literal)/p' | ${git}$(_filters_off "${UNFILTERED}") restore --source=$2 --worktree --pathspec-from-file=-"
	echo "  The second leaves files that were new untracked: 'git clean' would delete them."
}

# The commands printed here run the project's hooks and filters, as all that the
# user runs there does. A launch turns hooks off in those that it prints about
# refs an agent changed: they appear when a project was tampered with.

# _fetch_command <project-top> <store> <refspec> — print the command that brings
# a snapshot from the store into the project. --no-tags: the store also holds
# tags the user may have deleted since.
_fetch_command() {
	local shallow=""
	[[ ! -s "$2/shallow" ]] || shallow="--update-shallow "
	echo "git -C $(git_box_word "$1") fetch --no-tags ${shallow}$(git_box_word "$2") $3"
}

# _list_restore_notes <source> — what restoring from <source> does.
_list_restore_notes() {
	echo "  Restore one into the working tree (HEAD and your branches do not move)."
	echo "  It overwrites files and recreates deleted ones, and DELETES every tracked file"
	echo "  the snapshot lacks (staged or committed by the agent). It leaves untracked"
	echo "  files alone. To drop the agent's commits as well, reset to the pre-session HEAD"
	echo "  shown above first (NOT to $1: a dirty snapshot is a synthetic commit). Read the"
	echo "  throw-away steps in ${DOCS_URL}/getting-started.md#throw-it-away:"
}

# _list_diff_notes <project-top> <source> — how to look before restoring.
_list_diff_notes() {
	echo "  See what it would change first (git diff never looks at untracked files,"
	echo "  so a file the snapshot captured that is untracked today shows as a deletion)."
	echo "  In the name-status list, A = restore deletes it, M = overwritten, D = recreated:"
	echo "    git -C $(git_box_word "$1") diff $2"
	echo "    git -C $(git_box_word "$1") diff --name-status $2"
}

# _list_legacy <project-top> [<entry>...]
# Legacy tags get their own block, because they need a different action from
# the user: they are real tags, and they are the reason snapshots moved out of
# refs/tags in the first place.
_list_legacy() {
	local dir="$1" entry namespace ref oid size base
	shift
	[[ $# -gt 0 ]] || return 0

	echo "  Legacy checkpoint tags (older RiotBox versions made these; nothing does now):"
	for entry in "$@"; do
		IFS=$'\t' read -r namespace ref oid size base <<<"${entry}"
		printf '    %-15s  %-9s  %s\n' "${ref##*/}" "$(_size_label "${size}")" "${ref}"
	done
	echo "    These are real tags: they appear in git tag, they change what"
	echo "    git describe --tags reports, and git push --tags publishes them."
	echo "    Remove one, or all:"
	echo "      git -C $(git_box_word "${dir}") tag -d ${LEGACY_NS}/<timestamp>"
	echo "      riotbox checkpoint-prune --legacy"
}

cmd_list() {
	# resolve_projects takes one space-separated string and defaults to the
	# current directory when it is empty.
	_resolve "$*" || return 1
	_index_stores

	local dir first=true
	LIST_FAILED=""
	for dir in "${PROJECT_DIRS[@]}"; do
		if [[ "${first}" == true ]]; then
			first=false
		else
			echo ""
		fi
		_list_project "${dir}"
	done
	[[ -z "${LIST_FAILED}" ]]
}

cmd_tag() {
	local ts="${1:-}"
	if [[ -z "${ts}" ]]; then
		echo "ERROR: tag needs a timestamp argument (YYYYMMDD-HHMMSS)." >&2
		echo "Run 'riotbox checkpoints' to see the snapshots you can tag." >&2
		_usage >&2
		return 2
	fi
	if [[ ! "${ts}" =~ ${TS_RE} ]]; then
		echo "ERROR: '${ts}' is not a checkpoint timestamp (expected YYYYMMDD-HHMMSS)." >&2
		echo "Run 'riotbox checkpoints' to see the snapshots you can tag." >&2
		return 2
	fi
	shift
	if [[ $# -gt 1 ]]; then
		echo "ERROR: tag takes one timestamp and at most one project (got: $*)." >&2
		_usage >&2
		return 2
	fi

	_resolve "${1:-}" || return 1
	local dir="${PROJECT_DIRS[0]}"

	git_box_locate "${dir}"
	local kind="${BOX_KIND}" top="${dir}" ref="${SNAPSHOT_NS}/${ts}" tag="${TAG_NS}/${ts}" sha=""
	UNFILTERED=""
	[[ "${kind}" != repo ]] || top="${BOX_TOP}"
	local writable="" why="${BOX_WHY}" fix
	fix="$(git_box_show_fix)"
	if [[ "${kind}" != none && "${kind}" != refused && -n "${BOX_TOP}" ]]; then
		if git_box_allow_write ""; then writable=1; else why="${BOX_WHY}"; fi
		git_box_require
		git_box_prepare || {
			echo "ERROR: ${BOX_WHY}" >&2
			return 1
		}
		if [[ -n "${writable}" ]]; then
			git_box_task 300 _tagged git-box-refs.sh -- tag "${ref}" "refs/tags/${tag}" || :
		else
			# Only to say which it is: missing, or not to be tagged from here.
			git_box_task 300 _tagged git-box-refs.sh -- list "${ref}" || :
			[[ -z "${sha}" ]] || {
				echo "ERROR: cannot tag snapshot ${ts} in ${dir}: $(git_box_clean "${why}")" >&2
				return 1
			}
		fi
		case "${GIT_BOX_FAIL}" in
		"" | no-ref) ;;
		tag-exists)
			echo "ERROR: tag ${tag} already exists in ${dir}." >&2
			echo "Inspect it with the first of these; remove it, to replace it, with the second:" >&2
			echo "  git -C $(git_box_word "${dir}") show ${tag}" >&2
			echo "  git -C $(git_box_word "${dir}") tag -d ${tag}" >&2
			return 1
			;;
		*)
			echo "ERROR: could not create tag ${tag} in ${dir}: $(git_box_clean "${BOX_WHY}")" >&2
			return 1
			;;
		esac
	fi

	if [[ -z "${sha}" ]]; then
		local store common="${BOX_COMMON}"
		_index_stores
		store="$(_own_store "${top}")"
		if [[ -n "${store}" ]] && git_box_store_git "${store}" rev-parse --verify --quiet "${ref}" >/dev/null; then
			echo "ERROR: snapshot ${ts} of ${dir} is only in the backup store, so there is nothing in the project to tag." >&2
			if [[ "${kind}" == repo && -w "${common}" && -w "${common}/objects" ]]; then
				echo "Bring it in as a tag yourself:" >&2
				echo "  $(_fetch_command "${top}" "${store}" "${ref}:refs/tags/${tag}")" >&2
			else
				echo "'riotbox checkpoints' prints how to restore it into a new directory." >&2
			fi
			return 1
		fi
		if [[ "${kind}" == none ]]; then
			echo "ERROR: ${dir} is not a git repository." >&2
			return 1
		fi
		if [[ "${kind}" == refused ]]; then
			echo "ERROR: ${dir}: $(git_box_clean "${why}")." >&2
			[[ -z "${fix}" ]] || printf '%s\n' "${fix}" >&2
		fi
		echo "ERROR: no snapshot ${ts} in ${dir}." >&2
		echo "Run 'riotbox checkpoints' to see the snapshots that exist." >&2
		return 1
	fi

	echo "Tagged refs/tags/${tag} → ${sha}"
	_index_stores
	_known_refs "$(_own_store "${top}")" "${top}"
	_standing "${ref}" "${sha}"
	case "${STANDING}" in
	replaced) _list_doubts 1 "" ;;
	unknown) _list_doubts "" 1 ;;
	*) ;;
	esac
	echo "  Restore it (deletes tracked files the snapshot lacks; see ${DOCS_URL}/getting-started.md#throw-it-away):"
	echo "    git -C $(git_box_word "${top}") restore --source=${tag} --staged --worktree -- ."
	_list_unfiltered "${top}" "${tag}"
	echo "  Remove it:"
	echo "    git -C $(git_box_word "${top}") tag -d ${tag}"
	echo "  Note: this is a real tag. Until you remove it, it appears in git tag,"
	echo "        it changes what git describe --tags reports, and git push --tags"
	echo "        publishes it."
}

# One message of cmd_tag's box, whose sha it sets.
_tagged() {
	local oid=""
	case "$1" in
	tagged) oid="${2:-}" ;;
	ref)
		oid="${4:-}"
		if [[ $# -ge 7 && "$7" =~ ${GIT_BOX_FILTERS_RE} && ${#7} -le 4096 ]]; then
			local size="" base="" filters="${7:-}"
			_believe "${3:-}" "${oid}"
			[[ "${filters}" == "${UNPROVEN}" ]] || UNFILTERED="${filters}"
		fi
		;;
	*) ;;
	esac
	[[ ! "${oid}" =~ ^[0-9a-f]{40,64}$ ]] || sha="${oid}"
}

# Print a byte count the way checkpoint.sh reports sizes: one decimal from a
# gigabyte up, whole megabytes below that, whole kilobytes under a megabyte.
_human_size() {
	awk -v b="$1" 'BEGIN {
		if (b >= 1073741824) printf "%.1f GB\n", b / 1073741824
		else if (b >= 1048576) printf "%.0f MB\n", b / 1048576
		else printf "%.0f KB\n", b / 1024
	}'
}

# Print the on-disk size of a store in bytes; fail when du cannot read it.
_store_bytes() {
	local out
	out="$(du -sb -- "$1" 2>/dev/null)" || return 1
	printf '%s\n' "${out%%[[:space:]]*}"
}

# Classify a directory under backups/ by what it is and whether its project
# still exists. Prints one of:
#   not a store  not a bare repository; never touched
#   no origin    a store with no recorded project
#   missing      the recorded project directory is gone
#   not a repo   the directory exists but git finds no repository there. An
#                agent can delete the project's .git, so --orphans keeps it.
#   ok           the project is still a repository
#
# "not a repo" lets git walk up from the project directory, so a project that
# lost its .git but sits inside another repository still answers ok. That errs
# toward keeping the store: --orphans deletes what this calls orphaned, and a
# store that is wrongly kept costs disk, while one wrongly deleted costs the
# only copy.
_store_status() {
	local store="$1" origin
	# A bare repo answers "." only when the probed directory IS the git dir;
	# a plain directory inside some other repository answers with a path.
	if [[ "$(git_box_store_git "${store}" rev-parse --git-dir 2>/dev/null || true)" != "." ]]; then
		echo "not a store"
		return 0
	fi
	origin="$(git_box_store_git "${store}" config --get remote.origin.url 2>/dev/null || true)"
	if [[ -z "${origin}" ]]; then
		echo "no origin"
	elif [[ ! -d "${origin}" ]]; then
		echo "missing"
	else
		git_box_locate "${origin}"
		if [[ "${BOX_KIND}" == none ]]; then echo "not a repo"; else echo "ok"; fi
	fi
}

cmd_backups() {
	if [[ $# -gt 0 ]]; then
		echo "ERROR: backups takes no arguments (got: $*)." >&2
		_usage >&2
		return 2
	fi

	resolve_data_roots
	cd /
	local root="${RIOTBOX_DATA_DIR}/backups"
	local -a stores=()
	local store
	for store in "${root}"/*.git; do
		[[ -d "${store}" ]] || continue
		stores+=("${store}")
	done
	if [[ ${#stores[@]} -eq 0 ]]; then
		echo "No backup stores under ${root}."
		return 0
	fi

	# Each row is prefixed with its byte count so the rows can be sorted
	# largest first; the prefix is cut before printing.
	local -a rows=() snaps=()
	local status bytes size origin project label count oldest newest total=0
	for store in "${stores[@]}"; do
		status="$(_store_status "${store}")"
		if bytes="$(_store_bytes "${store}")"; then
			size="$(_human_size "${bytes}")"
			total=$((total + bytes))
		else
			size="?"
			bytes=0
		fi

		count=0
		oldest="-"
		newest="-"
		project="${store}"
		if [[ "${status}" == "not a store" ]]; then
			label="not a store"
		else
			mapfile -t snaps < <(git_box_store_git "${store}" for-each-ref --sort=-refname --format='%(refname:lstrip=3)' "${SNAPSHOT_NS}" 2>/dev/null | grep -E "${TS_RE}")
			count=${#snaps[@]}
			if [[ ${count} -gt 0 ]]; then
				newest="${snaps[0]}"
				oldest="${snaps[count - 1]}"
			fi
			origin="$(git_box_store_git "${store}" config --get remote.origin.url 2>/dev/null || true)"
			project="$(git_box_clean "${origin:-${store}}")"
			case "${status}" in
			ok) label="ok" ;;
			# Not an orphan: --orphans keeps it.
			"not a repo") label="NO REPO" ;;
			*)
				label="ORPHAN"
				project="${project} (${status})"
				;;
			esac
		fi
		rows+=("${bytes}"$'\t'"$(printf '%-8s  %-9s  %-15s  %-15s  %-11s  %s' \
			"${size}" "${count}" "${oldest}" "${newest}" "${label}" "${project}")")
	done

	printf '%-8s  %-9s  %-15s  %-15s  %-11s  %s\n' SIZE SNAPSHOTS OLDEST NEWEST STATUS PROJECT
	printf '%s\n' "${rows[@]}" | sort -t $'\t' -k1,1nr | cut -f2-
	echo "Total: $(_human_size "${total}") in ${#stores[@]} store(s)"
	echo "ORPHAN also covers a project on an unmounted drive or in a moved directory."
	echo "NO REPO: the directory has no git repository any more. --orphans keeps its store."
}

_prune_usage_err() {
	echo "ERROR: $1" >&2
	_usage >&2
}

# Echo every bare backup store that could hold a copy of this project's
# snapshots, one per line. Never fails, and may echo a path that does not
# exist — the caller only ever reads refs out of these. Reads the
# stores itself unless _index_stores already did.
#
# Snapshot refs are per-REPOSITORY: refs/riotbox/* is a shared, non-per-worktree
# namespace, so every linked worktree of a repo sees the same set. A backup
# store, though, is named after the project path checkpoint.sh was launched
# with. Deriving the store from prune's own invocation path conflates the two,
# and both directions were seen reporting "NO BACKUP COPY … Deleting those is
# irreversible" over refs the store was holding all along: pruning from a
# subdirectory of the project, and pruning from the main checkout of a repo
# whose snapshots were taken while riotbox ran against a linked worktree.
#
# So resolve it two ways and check both:
#   1. The path key derived from the worktree top level. Same mangling as
#      _prepare_store in checkpoint.sh, and the answer for the ordinary case.
#      It keeps working when the project has since been moved or deleted, where
#      (2) cannot resolve the store's recorded origin at all.
#   2. Any store whose recorded origin URL is a path inside THIS repository —
#      which is how a store created from a subdirectory or from a linked
#      worktree is found. _create_store in checkpoint.sh writes that URL with the
#      store and re-checks it before every import, so it is the store's own
#      record of what it belongs to.
_backup_stores_for() {
	local dir="$1" i top
	local -a stores=()
	[[ -n "${STORES_INDEXED:-}" ]] || _index_stores
	git_box_locate "${dir}"
	top="${dir}"
	[[ "${BOX_KIND}" != repo ]] || top="${BOX_TOP}"
	stores+=("${RIOTBOX_DATA_DIR}/backups/$(_store_name "${top}").git")

	# The common git dir is the repository's identity: a subdirectory, the main
	# checkout and every linked worktree all resolve to the same one. A
	# directory without a repository has none, and matches nothing.
	for i in "${!STORES[@]}"; do
		[[ -n "${BOX_COMMON}" && "${STORE_COMMONS[i]}" == "${BOX_COMMON}" ]] || continue
		[[ "${STORES[i]}" == "${stores[0]}" ]] || stores+=("${STORES[i]}")
	done

	printf '%s\n' "${stores[@]}"
}

# Validate the argument of a --keep or --older-than selector BEFORE anything is
# selected, so a typo can never delete the wrong set. Prints the cutoff epoch
# for --older-than and nothing for any other selector. Returns 2 on a usage
# error, 1 when the cutoff cannot be computed (no GNU date).
_selector_cutoff() {
	local selector="$1" keep="$2" older="$3"
	case "${selector}" in
	keep)
		if [[ ! "${keep}" =~ ^[0-9]{1,9}$ ]]; then
			_prune_usage_err "--keep needs a non-negative integer (got: '${keep}')"
			return 2
		fi
		;;
	older)
		if [[ ! "${older}" =~ ^[0-9]{1,9}d$ ]]; then
			_prune_usage_err "--older-than needs a whole number of days like 30d (got: '${older}')"
			return 2
		fi
		if ! date -d "${older%d} days ago" +%s 2>/dev/null; then
			echo "ERROR: could not compute the cutoff date for --older-than ${older}." >&2
			return 1
		fi
		;;
	*)
		# --legacy and --orphans take no argument, so there is nothing to
		# validate before the selection runs.
		;;
	esac
}

# Split newest-first snapshot refs into SELECTED_REFS (to delete) and
# UNRECOGNISED_REFS (never deleted; cleaned, only to be shown) for one selector.
# Globals, because bash cannot return two arrays.
_select_refs() {
	local selector="$1" keep="$2" cutoff="$3"
	shift 3
	SELECTED_REFS=()
	UNRECOGNISED_REFS=()

	local -a candidates=()
	local ref
	for ref in "$@"; do
		if [[ "${ref}" =~ ${SNAPSHOT_RE} ]]; then
			candidates+=("${ref}")
		else
			UNRECOGNISED_REFS+=("$(git_box_clean "${ref:0:300}")")
		fi
	done

	# shellcheck disable=SC2249  # selector is closed by construction: the option parsers assign only these values, and --orphans never reaches a ref selection
	case "${selector}" in
	keep)
		local index=0
		for ref in "${candidates[@]}"; do
			index=$((index + 1))
			if [[ ${index} -gt $((10#${keep})) ]]; then
				SELECTED_REFS+=("${ref}")
			fi
		done
		;;
	older)
		# The age comes from the ref NAME, never the commit date: a
		# clean-tree snapshot points at HEAD, whose date belongs to the
		# user's own commit and may be years old (or, after a rebase,
		# newer than the session that snapshotted it).
		#
		# checkpoint.sh writes the name with a bare `date +%Y%m%d-%H%M%S`,
		# so it carries no zone and is read back in whatever zone the
		# pruning shell is in. A snapshot named in one zone and pruned in
		# another shifts by up to ~26h, which against a day-granularity
		# cutoff can move a borderline snapshot to the other side of it.
		# Erring by a day on a retention window is acceptable; erring by
		# the years a commit date can be off is not.
		local ts epoch
		for ref in "${candidates[@]}"; do
			ts="${ref##*/}"
			if ! epoch="$(date -d "${ts:0:4}-${ts:4:2}-${ts:6:2} ${ts:9:2}:${ts:11:2}:${ts:13:2}" +%s 2>/dev/null)"; then
				# Right shape, impossible date (20261301-000000). Its age
				# is unknowable, so it is not ours to delete either.
				UNRECOGNISED_REFS+=("${ref}")
				continue
			fi
			if [[ "${epoch}" -lt "${cutoff}" ]]; then
				SELECTED_REFS+=("${ref}")
			fi
		done
		;;
	legacy)
		SELECTED_REFS=("${candidates[@]}")
		;;
	esac
}

# Ask before deleting. <what> names the set, e.g. "3 ref(s)". Returns 0 to go
# ahead, 3 when the user declined (already reported), and 1 when there is no
# terminal to ask on and --force was not given.
_confirm_delete() {
	local what="$1" force="$2"
	if [[ "${force}" == true ]]; then
		return 0
	fi
	if [[ ! -t 0 ]]; then
		echo "ERROR: refusing to delete ${what} without confirmation." >&2
		echo "Re-run this from a terminal, or pass --force." >&2
		return 1
	fi
	local answer
	read -rp "Delete ${what}? [y/N] " answer || answer=""
	if [[ ! "${answer}" =~ ^[Yy]$ ]]; then
		echo "Aborted."
		return 3
	fi
}

# Delete one snapshot ref from a backup store. Returns 1, after warning, when it
# no longer points where the user was shown.
_delete_store_ref() {
	local store="$1" target="$2" expected="$3" rc=0
	(cd -- "${store}" && export GIT_DIR=. && delete_snapshot_ref "${target}" "${expected}") || rc=$?
	_report_deletion "${store}" "${target}" "${expected}" "${rc}"
}

# _report_deletion <repo> <ref> <object-id> <status of delete_snapshot_ref>
_report_deletion() {
	case "$4" in
	0) ;;
	2)
		echo "  WARNING: could not expire the reflog of $2 in $1;" >&2
		echo "           deleted it anyway, but its objects stay reachable until" >&2
		echo "           gc.reflogExpireUnreachable elapses (30 days by default)." >&2
		;;
	*)
		echo "  WARNING: could not delete $2 in $1" >&2
		echo "           It no longer points at ${3:0:7}, so it is not the ref that was listed." >&2
		return 1
		;;
	esac
}

# Select and delete snapshot refs. Nothing is deleted without an explicit
# selector, and nothing is deleted without confirmation unless --force is given.
cmd_prune() {
	local selector="" keep="" older="" force=false
	local -a projects=()

	while [[ $# -gt 0 ]]; do
		case "$1" in
		--keep)
			if [[ -n "${selector}" ]]; then
				_prune_usage_err "exactly one of --keep, --older-than or --legacy may be given"
				return 2
			fi
			if [[ $# -lt 2 ]]; then
				_prune_usage_err "--keep needs a count, e.g. --keep 5"
				return 2
			fi
			selector="keep"
			keep="$2"
			shift 2
			;;
		--older-than)
			if [[ -n "${selector}" ]]; then
				_prune_usage_err "exactly one of --keep, --older-than or --legacy may be given"
				return 2
			fi
			if [[ $# -lt 2 ]]; then
				_prune_usage_err "--older-than needs an age in days, e.g. --older-than 30d"
				return 2
			fi
			selector="older"
			older="$2"
			shift 2
			;;
		--legacy)
			if [[ -n "${selector}" ]]; then
				_prune_usage_err "exactly one of --keep, --older-than or --legacy may be given"
				return 2
			fi
			selector="legacy"
			shift
			;;
		--force | -f)
			force=true
			shift
			;;
		-h | --help)
			_usage
			return 0
			;;
		-*)
			_prune_usage_err "unknown option '$1'"
			return 2
			;;
		*)
			projects+=("$1")
			shift
			;;
		esac
	done

	if [[ -z "${selector}" ]]; then
		_prune_usage_err "prune needs a selector: --keep <N>, --older-than <N>d or --legacy"
		return 2
	fi

	# Validate the selector's argument BEFORE anything is selected, so a typo
	# can never delete the wrong set.
	local cutoff
	cutoff="$(_selector_cutoff "${selector}" "${keep}" "${older}")" || return $?

	local joined=""
	if [[ ${#projects[@]} -gt 0 ]]; then
		joined="${projects[*]}"
	fi
	_resolve "${joined}" || return 1

	# Collapse project paths that share ONE ref store, keeping the first named.
	# refs/riotbox/* is a shared (non-per-worktree) namespace, so a repo and its
	# linked worktrees are the same set of snapshots reached by different
	# canonical paths — resolve_projects cannot see that, since it only
	# canonicalises paths. Without this, a repo listed alongside its own
	# worktree gets selected and deleted twice, and `update-ref -d` on an
	# already-deleted ref exits 0, so the second pass is counted as success and
	# the reported total is double the truth. Keying on the common git dir
	# covers the plain `prune ~/proj ~/proj` slip as well. A non-repo has no
	# common dir; it keys on its own path and is reported as skipped below.
	local -a unique_dirs=()
	local dir store seen=""
	local -A identities=()
	for dir in "${PROJECT_DIRS[@]}"; do
		git_box_locate "${dir}"
		store="${BOX_COMMON:-${dir}}"
		if [[ ":${seen}:" == *":${store}:"* ]]; then
			echo "Note: ${dir} shares its snapshot refs with an earlier project — counting it once." >&2
			continue
		fi
		seen="${seen}:${store}"
		unique_dirs+=("${dir}")
	done
	PROJECT_DIRS=("${unique_dirs[@]}")
	_index_stores

	# ── Selection ─────────────────────────────────────────────────────
	# Printed before anything is deleted, and before the confirmation, so the
	# user confirms a list they have actually read.
	local namespace="${SNAPSHOT_NS}"
	[[ "${selector}" == "legacy" ]] && namespace="refs/tags/${LEGACY_NS}"

	local -a to_delete=()
	local unbacked=0 unread=0
	echo "Refs to delete from the project repository. Prune never writes to the"
	echo "backup stores under ${RIOTBOX_DATA_DIR}/backups; every ref below was looked"
	echo "up in the store(s) belonging to its own repository, and any ref no store"
	echo "holds a copy of is marked."
	echo ""

	local ref
	for dir in "${PROJECT_DIRS[@]}"; do
		echo "  ${dir}"
		git_box_locate "${dir}"
		identities["${dir}"]="${BOX_IDENTITY}"
		if [[ "${BOX_KIND}" == none ]]; then
			echo "    not a git repository — skipped"
			continue
		fi
		local top="${dir}"
		[[ "${BOX_KIND}" != repo ]] || top="${BOX_TOP}"
		[[ "${BOX_KIND}" == refused ]] || git_box_require
		if [[ "${BOX_KIND}" == refused ]] || ! _project_refs "${namespace}"; then
			echo "    skipped: $(git_box_clean "${BOX_WHY}")"
			git_box_show_fix
			unread=$((unread + 1))
			continue
		fi

		# Keyed on the project path, not the basename, so same-named projects
		# do not share a store.
		local backup_dir
		local -a backup_dirs=()
		mapfile -t backup_dirs < <(_backup_stores_for "${dir}")

		# To keep the newest N means N that RiotBox made: a planted one with a
		# later name must not take the place of one. Those without a record are
		# counted on their own.
		local -a found=() known=() doubted=()
		local -A oids=() sizes=()
		local entry sha size
		_known_refs "$(_own_store "${top}")" "${top}"
		for entry in "${PROJECT_REFS[@]}"; do
			IFS=$'\t' read -r _ ref sha size _ <<<"${entry}"
			found+=("${ref}")
			oids["${ref}"]="${sha}"
			sizes["${ref}"]="${size}"
			_standing "${ref}" "${sha}"
			if [[ "${selector}" == keep && "${STANDING}" != known ]]; then doubted+=("${ref}"); else known+=("${ref}"); fi
		done
		_select_refs "${selector}" "${keep}" "${cutoff}" "${known[@]}"
		local -a chosen=("${SELECTED_REFS[@]}") unrecognised=("${PROJECT_OTHER[@]}" "${UNRECOGNISED_REFS[@]}")
		if [[ ${#doubted[@]} -gt 0 ]]; then
			_select_refs "${selector}" "${keep}" "${cutoff}" "${doubted[@]}"
			chosen+=("${SELECTED_REFS[@]}")
		fi

		if [[ ${#chosen[@]} -eq 0 ]]; then
			echo "    nothing to delete"
		else
			local backed_up marker
			for ref in "${chosen[@]}"; do
				# A backup can fail, and a first run may never have created the
				# store at all, so "this snapshot has no copy anywhere else" is
				# an ordinary state — and this is the last moment the user can
				# act on it. Compare the object, not just the ref name: a store
				# holding a different commit under that name is not a copy of
				# what is about to be deleted. One matching store is enough,
				# and the answer is only ever assigned on a match, so which
				# store comes first cannot change it.
				sha="${oids["${ref}"]}"
				backed_up=false
				for backup_dir in "${backup_dirs[@]}"; do
					[[ -d "${backup_dir}" ]] || continue
					if [[ "$(git_box_store_git "${backup_dir}" rev-parse --verify --quiet "${ref}" 2>/dev/null || true)" == "${sha}" ]]; then
						backed_up=true
						break
					fi
				done
				marker=""
				if [[ "${backed_up}" != true ]]; then
					marker="  ← NO BACKUP COPY — this is the only one"
					unbacked=$((unbacked + 1))
				fi
				printf '    %-46s  %-9s  %s%s\n' \
					"${ref}" "$(_size_label "${sizes["${ref}"]}")" "${sha:0:7}" "${marker}"
				to_delete+=("${dir}"$'\t'"${ref}"$'\t'"${sha}")
			done
		fi

		local kept=$((${#found[@]} - ${#chosen[@]}))
		if [[ ${kept} -gt 0 ]]; then
			echo "    keeping ${kept} other ref(s) here"
		fi
		if [[ ${#unrecognised[@]} -gt 0 ]]; then
			echo "    unrecognised, never deleted (not a YYYYMMDD-HHMMSS timestamp):"
			for ref in "${unrecognised[@]}"; do
				echo "      ${ref}"
			done
		fi
		if [[ "${selector}" != legacy ]]; then
			_store_only "$(_own_store "${top}")"
			if [[ ${#STORE_ONLY[@]} -gt 0 ]]; then
				echo "    ${#STORE_ONLY[@]} snapshot(s) only in the backup store, which prune never writes to;"
				echo "    to delete those:"
				echo "      riotbox backup-prune $(git_box_word "${dir}") <selector>"
			fi
		fi
	done

	echo ""
	if [[ ${#to_delete[@]} -eq 0 ]]; then
		echo "Nothing to delete."
		[[ ${unread} -eq 0 ]]
		return
	fi
	if [[ ${unbacked} -gt 0 ]]; then
		echo "${unbacked} of the ${#to_delete[@]} ref(s) above have no copy in the backup store."
		echo "Deleting those is irreversible."
		echo ""
	fi

	# ── Confirmation ──────────────────────────────────────────────────
	local confirmed=0
	_confirm_delete "${#to_delete[@]} ref(s)" "${force}" || confirmed=$?
	case "${confirmed}" in
	0) ;;
	3) return 0 ;;
	*) return 1 ;;
	esac

	# ── Deletion ──────────────────────────────────────────────────────
	local entry repo target expected
	local -a gc_dirs=()
	declare -gA DELETE_OIDS=()
	declare -ga DELETED_REFS=()
	DELETED=0 DELETE_FAILURES=0
	for dir in "${PROJECT_DIRS[@]}"; do
		local before="${DELETED}" wanted=0
		DELETE_REPO="${dir}" DELETE_OIDS=() DELETED_REFS=()
		for entry in "${to_delete[@]}"; do
			IFS=$'\t' read -r repo target expected <<<"${entry}"
			[[ "${repo}" != "${dir}" ]] || DELETE_OIDS["${target}"]="${expected}"
		done
		wanted="${#DELETE_OIDS[@]}"
		[[ "${wanted}" -gt 0 ]] || continue
		if ! git_box_relocate "${dir}" "" "${identities["${dir}"]}" || ! git_box_allow_write "" || ! git_box_prepare; then
			echo "  WARNING: ${dir}: nothing deleted: $(git_box_clean "${BOX_WHY}")" >&2
			DELETE_FAILURES=$((DELETE_FAILURES + wanted))
			continue
		fi
		for target in "${!DELETE_OIDS[@]}"; do
			printf '%s %s\n' "${target}" "${DELETE_OIDS["${target}"]}"
		done >"${GIT_BOX_IN}/delete"
		if ! git_box_task 600 _deleted git-box-refs.sh -- delete; then
			echo "  WARNING: ${dir}: $(git_box_clean "${BOX_WHY}")" >&2
		fi
		if [[ "${BOX_MODE}" == linked && ${#DELETED_REFS[@]} -gt 0 ]] && ! _unpack_deleted; then
			[[ "${GIT_BOX_FAIL}" != locked ]] || BOX_WHY="another git is working on ${BOX_COMMON}/packed-refs"
			echo "  WARNING: ${dir}: $(git_box_clean "${BOX_WHY}"), so some are still there; try again" >&2
			DELETED="${before}"
		fi
		# What the box did not report as deleted was not.
		DELETE_FAILURES=$((DELETE_FAILURES + wanted - (DELETED - before)))
		[[ "${DELETED}" -eq "${before}" ]] || gc_dirs+=("${dir}")
	done

	# Only claim what happened, and only point gc at repositories something was
	# actually deleted from — a directory that was skipped, or one where every
	# deletion failed, has nothing to reclaim.
	if [[ ${DELETED} -gt 0 ]]; then
		echo "Deleted ${DELETED} ref(s) — in the project repository only."
		echo "The objects they held are freed by the next git gc. To reclaim the space now:"
		for repo in "${gc_dirs[@]}"; do
			echo "  git -C $(git_box_word "${repo}") gc --prune=now"
		done
	fi

	if [[ ${DELETE_FAILURES} -gt 0 ]]; then
		echo "ERROR: ${DELETE_FAILURES} ref(s) could not be deleted (see the warnings above)." >&2
	fi
	if [[ ${unread} -gt 0 ]]; then
		echo "ERROR: ${unread} project(s) could not be looked into (see 'skipped:' above)." >&2
	fi
	[[ $((DELETE_FAILURES + unread)) -eq 0 ]]
}

# _unpack_deleted — finish deleting DELETED_REFS from a repository outside the
# project; see git-box-refs.sh.
_unpack_deleted() {
	git_box_allow_write entry && git_box_prepare || return 1
	printf '%s\n' "${DELETED_REFS[@]}" >"${GIT_BOX_IN}/delete"
	git_box_task 300 : git-box-refs.sh -- unpack
}

# One message of cmd_prune's deletion in DELETE_REPO. Counts a ref once, and
# only one that was asked for.
_deleted() {
	local ref="${2:-}" expected
	[[ -n "${ref}" ]] || return 0
	expected="${DELETE_OIDS["${ref}"]:-}"
	[[ -n "${expected}" ]] || return 0
	case "$1" in
	deleted)
		DELETE_OIDS["${ref}"]=""
		DELETED_REFS+=("${ref}")
		DELETED=$((DELETED + 1))
		;;
	reflog) _report_deletion "${DELETE_REPO}" "${ref}" "${expected}" 2 ;;
	moved) _report_deletion "${DELETE_REPO}" "${ref}" "${expected}" 1 || : ;;
	*) ;;
	esac
}

# List, confirm and delete every store whose project no longer exists.
_prune_orphan_stores() {
	local force="$1"
	local root="${RIOTBOX_DATA_DIR}/backups"
	local -a orphans=() kept=()
	local store status origin bytes total=0

	echo "Backup stores under ${root} whose project no longer exists:"
	for store in "${root}"/*.git; do
		[[ -d "${store}" ]] || continue
		status="$(_store_status "${store}")"
		case "${status}" in
		ok | "not a store") continue ;;
		*) ;;
		esac
		origin="$(git_box_store_git "${store}" config --get remote.origin.url 2>/dev/null || true)"
		if [[ "${status}" == "not a repo" ]]; then
			kept+=("  ${store}  ${origin}")
			continue
		fi
		bytes="$(_store_bytes "${store}")" || bytes=0
		total=$((total + bytes))
		printf '  %s  %s  %s (%s)\n' "${store}" "$(_human_size "${bytes}")" "${origin:--}" "${status}"
		orphans+=("${store}")
	done

	[[ ${#orphans[@]} -gt 0 ]] || echo "  none"
	if [[ ${#kept[@]} -gt 0 ]]; then
		echo ""
		echo "Kept, because the project directory still exists but has no git repository any"
		echo "more. If you did not remove its .git yourself, an agent may have, and the store"
		echo "is your only copy. If you do not need it, delete the store by hand:"
		printf '%s\n' "${kept[@]}"
	fi
	if [[ ${#orphans[@]} -eq 0 ]]; then
		echo ""
		echo "Nothing to delete."
		return 0
	fi
	echo ""
	echo "A project on an unmounted drive or in a moved directory is listed here too:"
	echo "its store is the only copy of its snapshots outside the container."
	echo "Total: $(_human_size "${total}")"
	echo ""

	local confirmed=0
	_confirm_delete "${#orphans[@]} store(s)" "${force}" || confirmed=$?
	case "${confirmed}" in
	0) ;;
	3) return 0 ;;
	*) return 1 ;;
	esac

	local deleted=0 failures=0 freed=0
	for store in "${orphans[@]}"; do
		# Re-checked at deletion time, because rm -rf is the one step here that
		# cannot be taken back: the store must still sit directly in backups/,
		# still be a bare repo, and its project must still be gone — a drive
		# remounted while the prompt was open turns an orphan back into a backup.
		status="$(_store_status "${store}")"
		if [[ "$(dirname -- "${store}")" != "${root}" || "${store}" != *.git ||
			"${status}" == "ok" || "${status}" == "not a repo" || "${status}" == "not a store" ]]; then
			echo "  WARNING: ${store} is no longer an orphaned backup store — skipping." >&2
			continue
		fi
		bytes="$(_store_bytes "${store}")" || bytes=0
		if ! rm -rf -- "${store}"; then
			echo "  WARNING: could not delete ${store} completely." >&2
			failures=$((failures + 1))
			continue
		fi
		# The record of the project's snapshots goes with it (checkpoint.sh).
		rm -f -- "${root}/.made/$(basename -- "${store}" .git)"
		deleted=$((deleted + 1))
		freed=$((freed + bytes))
	done
	echo "Deleted ${deleted} store(s); freed $(_human_size "${freed}")."

	if [[ ${failures} -gt 0 ]]; then
		echo "ERROR: ${failures} store(s) could not be deleted (see the warnings above)." >&2
		return 1
	fi
}

# Delete snapshot refs from backup stores, or whole orphaned stores, then gc.
# Unlike checkpoint-prune this DOES write to the stores: reclaiming their space
# is its whole purpose. Branches, tags and notes in a store are never touched.
cmd_backup_prune() {
	local selector="" keep="" older="" all=false force=false
	local -a projects=()
	local one="exactly one of --keep, --older-than or --orphans may be given"

	while [[ $# -gt 0 ]]; do
		case "$1" in
		--keep)
			if [[ -n "${selector}" ]]; then
				_prune_usage_err "${one}"
				return 2
			fi
			if [[ $# -lt 2 ]]; then
				_prune_usage_err "--keep needs a count, e.g. --keep 5"
				return 2
			fi
			selector="keep"
			keep="$2"
			shift 2
			;;
		--older-than)
			if [[ -n "${selector}" ]]; then
				_prune_usage_err "${one}"
				return 2
			fi
			if [[ $# -lt 2 ]]; then
				_prune_usage_err "--older-than needs an age in days, e.g. --older-than 30d"
				return 2
			fi
			selector="older"
			older="$2"
			shift 2
			;;
		--orphans)
			if [[ -n "${selector}" ]]; then
				_prune_usage_err "${one}"
				return 2
			fi
			selector="orphans"
			shift
			;;
		--all)
			all=true
			shift
			;;
		--force | -f)
			force=true
			shift
			;;
		-h | --help)
			_usage
			return 0
			;;
		-*)
			_prune_usage_err "unknown option '$1'"
			return 2
			;;
		*)
			projects+=("$1")
			shift
			;;
		esac
	done

	if [[ -z "${selector}" ]]; then
		_prune_usage_err "backup-prune needs a selector: --keep <N>, --older-than <N>d or --orphans"
		return 2
	fi
	if [[ ${#projects[@]} -gt 0 && "${selector}" == "orphans" ]]; then
		_prune_usage_err "--orphans checks every store; it takes no project paths"
		return 2
	fi
	if [[ ${#projects[@]} -gt 0 && "${all}" == true ]]; then
		_prune_usage_err "--all and project paths cannot be combined"
		return 2
	fi

	local cutoff
	cutoff="$(_selector_cutoff "${selector}" "${keep}" "${older}")" || return $?

	resolve_data_roots
	# Relative project arguments still need it; _resolve leaves it then.
	[[ "${selector}" != orphans && "${all}" != true ]] || cd /
	if [[ "${selector}" == "orphans" ]]; then
		_prune_orphan_stores "${force}"
		return
	fi

	local -a stores=()
	local store
	if [[ "${all}" == true ]]; then
		for store in "${RIOTBOX_DATA_DIR}"/backups/*.git; do
			[[ -d "${store}" ]] || continue
			[[ "$(_store_status "${store}")" != "not a store" ]] || continue
			stores+=("${store}")
		done
	else
		local joined=""
		if [[ ${#projects[@]} -gt 0 ]]; then
			joined="${projects[*]}"
		fi
		_resolve "${joined}" || return 1

		# A repo and its linked worktrees, or two paths into one project, can
		# name the same store; it is pruned once.
		_index_stores
		local dir any seen=":"
		local -a found_stores=()
		for dir in "${PROJECT_DIRS[@]}"; do
			mapfile -t found_stores < <(_backup_stores_for "${dir}")
			any=false
			for store in "${found_stores[@]}"; do
				[[ -d "${store}" ]] || continue
				[[ "$(_store_status "${store}")" != "not a store" ]] || continue
				any=true
				if [[ "${seen}" != *":${store}:"* ]]; then
					seen="${seen}${store}:"
					stores+=("${store}")
				fi
			done
			if [[ "${any}" != true ]]; then
				echo "Note: ${dir} has no backup store." >&2
			fi
		done
	fi

	_prune_store_snapshots "${selector}" "${keep}" "${cutoff}" "${force}" "${stores[@]}"
}

# Select, confirm and delete snapshot refs in the given stores, then gc each
# store something was deleted from and report the space freed.
_prune_store_snapshots() {
	local selector="$1" keep="$2" cutoff="$3" force="$4"
	shift 4
	local -a stores=("$@")

	# No one's data, so without a question and whatever refs there are.
	git_box_sweep "${RIOTBOX_DATA_DIR}/backups"
	if [[ "${GIT_BOX_SWEPT}" -gt 0 ]]; then
		echo "Removed ${GIT_BOX_SWEPT} director$([[ "${GIT_BOX_SWEPT}" -eq 1 ]] && echo y || echo ies) of temporary files that stopped launches left there."
		echo ""
	fi

	echo "Snapshot refs to delete from the backup stores under ${RIOTBOX_DATA_DIR}/backups."
	echo "Branches, tags and notes in the stores are never touched. A ref marked"
	echo "ONLY COPY is not in the project repository any more, or not whole; deleting it"
	echo "is irreversible."
	echo ""

	local -a to_delete=() found=()
	local store status origin ref sha marker kept only=0 entry
	local -A here=()
	for store in "${stores[@]}"; do
		echo "  ${store}"
		status="$(_store_status "${store}")"
		origin="$(git_box_store_git "${store}" config --get remote.origin.url 2>/dev/null || true)"
		echo "    project: ${origin:--} (${status})"
		mapfile -t found < <(git_box_store_git "${store}" for-each-ref --sort=-refname --format='%(refname)' "${SNAPSHOT_NS}" 2>/dev/null)
		_select_refs "${selector}" "${keep}" "${cutoff}" "${found[@]}"

		if [[ ${#SELECTED_REFS[@]} -eq 0 ]]; then
			echo "    nothing to delete"
		fi
		here=()
		if [[ ${#SELECTED_REFS[@]} -gt 0 && "${status}" == ok ]]; then
			git_box_locate "${origin}"
			if _project_refs "${SNAPSHOT_NS}"; then
				# A ref alone is no copy: an agent can delete what it needs.
				_whole_refs
				for entry in "${PROJECT_REFS[@]}"; do
					IFS=$'\t' read -r _ ref sha _ <<<"${entry}"
					[[ -z "${WHOLE["${sha}"]:-}" ]] || here["${ref} ${sha}"]=1
				done
			else
				echo "    cannot look into the project ($(git_box_clean "${BOX_WHY}")), so every ref counts as the only copy"
			fi
		fi
		for ref in "${SELECTED_REFS[@]}"; do
			if ! sha="$(git_box_store_git "${store}" rev-parse --verify --quiet "${ref}" 2>/dev/null)"; then
				echo "    ${ref}  ← vanished since it was listed — skipping"
				continue
			fi
			# The project is the other copy. Compare the object, not just the
			# name: a project ref with that name at another commit is not a
			# copy of what is about to be deleted.
			marker=""
			if [[ -z "${here["${ref} ${sha}"]:-}" ]]; then
				marker="  ← ONLY COPY"
				only=$((only + 1))
			fi
			printf '    %-46s  %s%s\n' "${ref}" "${sha:0:7}" "${marker}"
			to_delete+=("${store}"$'\t'"${ref}"$'\t'"${sha}")
		done

		kept=$((${#found[@]} - ${#SELECTED_REFS[@]}))
		if [[ ${kept} -gt 0 ]]; then
			echo "    keeping ${kept} other ref(s) here"
		fi
		if [[ ${#UNRECOGNISED_REFS[@]} -gt 0 ]]; then
			echo "    unrecognised, never deleted (not a YYYYMMDD-HHMMSS timestamp):"
			for ref in "${UNRECOGNISED_REFS[@]}"; do
				echo "      ${ref}"
			done
		fi
	done

	echo ""
	if [[ ${#to_delete[@]} -eq 0 ]]; then
		echo "Nothing to delete."
		return 0
	fi
	if [[ ${only} -gt 0 ]]; then
		echo "${only} of the ${#to_delete[@]} ref(s) above are the only copy left."
		echo "Deleting those is irreversible."
		echo ""
	fi

	local confirmed=0
	_confirm_delete "${#to_delete[@]} ref(s)" "${force}" || confirmed=$?
	case "${confirmed}" in
	0) ;;
	3) return 0 ;;
	*) return 1 ;;
	esac

	local entry repo target expected deleted=0 failures=0 gc_seen=":"
	local -a gc_stores=()
	for entry in "${to_delete[@]}"; do
		IFS=$'\t' read -r repo target expected <<<"${entry}"
		if ! _delete_store_ref "${repo}" "${target}" "${expected}"; then
			failures=$((failures + 1))
			continue
		fi
		deleted=$((deleted + 1))
		if [[ "${gc_seen}" != *":${repo}:"* ]]; then
			gc_seen="${gc_seen}${repo}:"
			gc_stores+=("${repo}")
		fi
	done

	# gc --prune=now is safe against a launch importing into the same store at
	# the same moment: checkpoint.sh marks the incoming pack .keep until its ref
	# update lands, so gc leaves it alone.
	local before after freed=0
	for store in "${gc_stores[@]}"; do
		before="$(_store_bytes "${store}")" || before=""
		git_box_store_sweep "${store}"
		if ! (
			ulimit -d "${GIT_BOX_MEMORY}" 2>/dev/null || :
			git_box_store_git "${store}" -c pack.windowMemory=256m gc --quiet --prune=now
		); then
			echo "  WARNING: git gc failed in ${store}; its space is not reclaimed yet." >&2
			failures=$((failures + 1))
			continue
		fi
		after="$(_store_bytes "${store}")" || after=""
		if [[ -n "${before}" && -n "${after}" ]]; then
			echo "  ${store}: $(_human_size "${before}") → $(_human_size "${after}")"
			if [[ ${after} -lt ${before} ]]; then
				freed=$((freed + before - after))
			fi
		fi
	done
	echo "Deleted ${deleted} ref(s) from the backup stores; freed $(_human_size "${freed}")."

	if [[ ${failures} -gt 0 ]]; then
		echo "ERROR: ${failures} deletion(s) or gc run(s) failed (see the warnings above)." >&2
		return 1
	fi
}

main() {
	local cmd="${1:-}"
	if [[ -z "${cmd}" ]]; then
		_usage >&2
		return 2
	fi
	shift
	case "${cmd}" in
	list) cmd_list "$@" ;;
	tag) cmd_tag "$@" ;;
	prune) cmd_prune "$@" ;;
	backups) cmd_backups "$@" ;;
	backup-prune) cmd_backup_prune "$@" ;;
	-h | --help | help) _usage ;;
	*)
		echo "checkpoints: unknown subcommand '${cmd}'" >&2
		_usage >&2
		return 2
		;;
	esac
}

if [[ "${BASH_SOURCE[0]}" = "${0}" ]]; then
	trap git_box_cleanup EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	main "$@"
fi
