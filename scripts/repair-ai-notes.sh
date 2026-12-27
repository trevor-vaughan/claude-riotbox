#!/usr/bin/env bash
# Functions here return their verdict, so testing one in a condition is its
# use, and every one handles its own failures. git_box_run and git_box_task
# call the ones that take a line or a message (SC2317,
# SC2329).
# shellcheck disable=SC2310,SC2312,SC2317,SC2329
# ─────────────────────────────────────────────────────────────────────────────
# repair-ai-notes.sh — Reattach orphaned git-ai attribution notes.
#
# refs/notes/ai is keyed by the SHA of the commit it annotates, so any history
# rewrite orphans it. git carries notes across `rebase` and `commit --amend`
# when notes.rewriteRef names the ref, and reown-commits.sh remaps the rewrite
# it performs itself — but nothing covers a cherry-pick, a squash, a reset, a
# rebase whose --exec amends each commit, or any rewrite done where no git-ai
# daemon was running to re-derive the notes.
#
# This reattaches what is left, using content as the only evidence:
#   Pass 1: identical tree     — reword, reorder, re-sign, author rewrite
#   Pass 2: identical patch-id — replay onto a new base, cherry-pick
#   Pass 3: per-file salvage   — squash, where only some files survive intact
#
# Nothing is guessed: a match that is not unique is refused and reported, and
# no line range is ever recomputed or invented.
#
# The matching and the writing run in the git box (scripts/lib/git-box.sh),
# because the repository's config and hooks are the agent's to write:
# scripts/lib/git-box-notes.sh. This script shows the plan the box returned,
# asks, and hands the same plan back to be carried out.
#
# Usage:
#   ./repair-ai-notes.sh              # repair the current branch
#   ./repair-ai-notes.sh --all        # widen to every local branch and tag
#   ./repair-ai-notes.sh --force      # skip the confirmation prompt
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"

# ── Parse arguments ──────────────────────────────────────────────────────────

FORCE=false
ALL=""
for arg in "$@"; do
	case "${arg}" in
	--force | -f)
		FORCE=true
		;;
	--all | -a)
		ALL=1
		;;
	--help | -h)
		echo "Usage: riotbox repair-notes [--all] [--force]"
		echo ""
		echo "Reattach orphaned git-ai attribution notes to the commits that"
		echo "replaced them, matching on content alone."
		echo "  --all     consider every local branch and tag, not just HEAD"
		echo "  --force   skip the confirmation prompt"
		exit 0
		;;
	*)
		echo "ERROR: Unknown option '${arg}'." >&2
		echo "Usage: riotbox repair-notes [--all] [--force]" >&2
		exit 1
		;;
	esac
done

# shellcheck source=scripts/mount-projects.sh
source "${ROOT_DIR}/scripts/mount-projects.sh"
# shellcheck source=scripts/lib/git-box.sh
source "${ROOT_DIR}/scripts/lib/git-box.sh"
resolve_data_roots
trap git_box_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

here="$(pwd -P)" named="$(pwd)"
# Host git must not find the project here.
cd /
git_box_locate "${here}" "${named}"
identity="${BOX_IDENTITY}"
if [[ "${BOX_KIND}" == none ]]; then
	echo "ERROR: not inside a git repository." >&2
	exit 1
fi
if [[ -z "${BOX_TOP}" ]]; then
	echo "ERROR: $(git_box_clean "${BOX_WHY}")." >&2
	git_box_show_fix >&2
	exit 1
fi
git_box_require

# ── The plan ─────────────────────────────────────────────────────────────────

# PLAN is what the box said, NUL-separated in fours, to be handed back as is.
# ROWS are the lines to show for it, with the unrecoverable ones last.
ORPHANS=0 MOVES=0
PLAN=() ROWS=() GONE=()

# plan_record <kind> <field>... — one message of the planning box. An object ID
# is used only if it looks like one.
plan_record() {
	local oid='^[0-9a-f]{40,64}$'
	[[ "${2:-}" =~ ${oid} ]] || return 0
	case "$1" in
	gone) GONE+=("$(printf '  %s -- unrecoverable: the annotated commit object is gone' "${2:0:9}")") ;;
	orphan)
		[[ "${3:-}" =~ ${oid} && "${4:-}" =~ ^(tree|patch|salvage)$ ]] || return 0
		ORPHANS=$((ORPHANS + 1)) MOVES=$((MOVES + 1))
		PLAN+=("$1" "$2" "$3" "$4")
		ROWS+=("$(printf '  %s -> %s  (%s)' "${2:0:9}" "${3:0:9}" "$4")")
		;;
	left)
		ORPHANS=$((ORPHANS + 1))
		ROWS+=("$(printf '  %s -- %s' "${2:0:9}" "$(git_box_clean "${3:-}")")")
		;;
	salvage)
		[[ "${3:-}" =~ ${oid} && -n "${4:-}" ]] || return 0
		PLAN+=("$1" "$2" "$3" "$4")
		;;
	*) ;;
	esac
}

# show_progress <line> — pass the box's progress on, overwriting the counter on
# a terminal. Pass 3 is quadratic and can run for a long time on a real
# repository; without this it looks like a hang.
show_progress() {
	if [[ "$1" =~ ^\ \ \[[0-9]+/[0-9]+\]\ [0-9a-f]+$ ]]; then
		if [[ -t 2 ]]; then printf '\r%s' "$1" >&2; else printf '%s\n' "$1" >&2; fi
		return 0
	fi
	[[ "$1" =~ ^Pass\ [1-3]/3:\ [a-z\ -]+\ [0-9]+\ orphan\(s\)\ (against|across)\ [0-9]+\ commit\(s\)[a-z\ -]*\.\.\.$ ]] || return 1
	printf '%s\n' "$1" >&2
}

git_box_read_only
plan_ok=1
if git_box_prepare; then
	# shellcheck disable=SC2034 # read by git_box_run
	GIT_BOX_PROGRESS=show_progress
	git_box_task 14400 plan_record git-box-notes.sh GB_ALL="${ALL}" -- plan || plan_ok=""
	GIT_BOX_PROGRESS=""
else
	plan_ok=""
fi
if [[ -z "${plan_ok}" ]]; then
	case "${GIT_BOX_FAIL}" in
	no-notes)
		echo "Nothing to repair: refs/notes/ai does not exist."
		exit 0
		;;
	walk) echo "ERROR: could not walk the repository's refs; refusing to guess which notes are orphaned." >&2 ;;
	list-notes) echo "ERROR: could not list refs/notes/ai; refusing to guess which notes are orphaned." >&2 ;;
	scope) echo "ERROR: could not list the commits in scope." >&2 ;;
	*) echo "ERROR: $(git_box_clean "${BOX_WHY}")." >&2 ;;
	esac
	exit 1
fi

if [[ "${ORPHANS}" -eq 0 && ${#GONE[@]} -eq 0 ]]; then
	echo "Nothing to repair: every attribution note is still attached."
	exit 0
fi
if [[ "${ORPHANS}" -eq 0 ]]; then
	printf '%s\n' "${GONE[@]}"
	echo "No orphan has a surviving commit to compare against; nothing written."
	exit 1
fi

echo "Found ${ORPHANS} orphaned attribution note(s)."
[[ ! -t 2 ]] || echo "" >&2
echo ""
printf '%s\n' "${ROWS[@]}" "${GONE[@]}"
echo ""

if [[ "${MOVES}" -eq 0 ]]; then
	echo "No orphan could be matched; nothing written."
	exit 1
fi

# Before the question: there is no point in a yes that cannot be carried out.
if ! git_box_relocate "${here}" "${named}" "${identity}" || ! git_box_allow_write ""; then
	echo "ERROR: nothing written: $(git_box_clean "${BOX_WHY}")." >&2
	exit 1
fi

if [[ "${FORCE}" != true ]]; then
	# EOF is not a decline — it means there is nobody to ask. Saying so beats
	# dying at the read with no output.
	if ! read -rp "Proceed with repair? [y/N] " confirm; then
		echo "ERROR: no terminal to confirm on; re-run with --force." >&2
		exit 1
	fi
	if [[ ! "${confirm}" =~ ^[Yy]$ ]]; then
		echo "Aborted; nothing written."
		exit 0
	fi
fi

# ── Carrying it out ──────────────────────────────────────────────────────────

REPAIRED=0

# apply_record <kind> <field>... — one message of the writing box.
apply_record() {
	local one two
	one="$(git_box_clean "${2:-}")" two="$(git_box_clean "${3:-}")"
	case "$1" in
	repaired) REPAIRED=$((REPAIRED + 1)) ;;
	skipped) echo "SKIPPED: ${one:0:9} gained a note since the plan was made; ${two:0:9} left in place." >&2 ;;
	stuck) echo "ERROR: copied the note to ${one:0:9} but could not remove the orphan ${two:0:9}; both now carry it." >&2 ;;
	*) ;;
	esac
}

if ! git_box_prepare || ! printf '%s\0' "${PLAN[@]}" >"${GIT_BOX_IN}/plan" ||
	! git_box_task 1800 apply_record git-box-notes.sh -- apply; then
	case "${GIT_BOX_FAIL}" in
	write-notes) BOX_WHY="git could not write refs/notes/ai" ;;
	read-notes) BOX_WHY="git could not read a note to combine, so the combined note was not written" ;;
	*) ;;
	esac
	echo "ERROR: $(git_box_clean "${BOX_WHY}"). Repaired ${REPAIRED} of ${ORPHANS} note(s)." >&2
	exit 1
fi

echo "Repaired ${REPAIRED} of ${ORPHANS} note(s)."
# An unrecoverable orphan is an unrepaired one: the caller asked for every note
# to be reattached and some were not.
[[ "${REPAIRED}" -eq "${ORPHANS}" && ${#GONE[@]} -eq 0 ]] || exit 1
exit 0
