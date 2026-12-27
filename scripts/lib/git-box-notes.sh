#!/usr/bin/env bash
# git's own failures are handled where they matter; elsewhere an empty answer
# matches nothing (SC2312), and helpers are tested for their status (SC2310).
# shellcheck disable=SC2310,SC2312
# ─────────────────────────────────────────────────────────────────────────────
# git-box-notes.sh — find where orphaned git-ai notes belong, and move them.
# Runs INSIDE the git box for scripts/repair-ai-notes.sh, which describes the
# three passes, shows the plan and asks. Never run it on the host.
#
# Usage:
#   git-box-notes.sh plan         GB_ALL=1 widens the scope to every branch and tag
#       gone <orphan>                        its commit no longer exists
#       orphan <orphan> <target> <pass>      its note can move
#       left <orphan> <reason>               it cannot
#       salvage <target> <orphan> <path>     a file entry the target gets
#   git-box-notes.sh apply        carries out GB_IN/plan: the same records
#       skipped <target> <orphan>            the target has a note by now
#       stuck <target> <orphan>              copied, but the orphan kept its note
#       repaired <orphan>
# Progress goes to stderr, which the host passes on.
# ─────────────────────────────────────────────────────────────────────────────
set -euo pipefail
# shellcheck source=scripts/lib/git-box-guest.sh disable=SC1091
source "${GB_IN:?}/git-box-guest.sh"

AI_NOTES_REF="refs/notes/ai"

# note_text <commit> — the note's text section, without the JSON half.
note_text() {
	git notes --ref="${AI_NOTES_REF}" show "${1}" | sed '/^---$/,$d'
}

# note_json <commit> — the note's JSON half.
note_json() {
	git notes --ref="${AI_NOTES_REF}" show "${1}" | sed -n '/^---$/,$p' | tail -n +2
}

# note_paths_of <commit> — the paths the note names.
note_paths_of() {
	note_text "${1}" | sed -n '/^[^ \t]/p'
}

# entries_for_path <commit> <path> — the indented turn lines under <path>.
entries_for_path() {
	note_text "${1}" | awk -v want="${2}" '
		/^[^ \t]/ { inpath = ($0 == want); next }
		inpath { print }
	'
}

if [[ "$1" == apply ]]; then
	declare -A PLAN_DEST=() PLAN_PASS=() SALVAGE=()
	ORPHANS=()
	while IFS= read -r -d '' kind && IFS= read -r -d '' one && IFS= read -r -d '' two && IFS= read -r -d '' three; do
		case "${kind}" in
		orphan)
			ORPHANS+=("${one}")
			PLAN_DEST["${one}"]="${two}"
			PLAN_PASS["${one}"]="${three}"
			;;
		*) SALVAGE["${one}"]="${SALVAGE[${one}]:-}${two} ${three}"$'\n' ;;
		esac
	done <"${GB_IN}/plan"
	# Notes are commits, so git wants a name.
	if ! git var GIT_COMMITTER_IDENT >/dev/null 2>&1; then
		export GIT_COMMITTER_NAME=riotbox GIT_COMMITTER_EMAIL=riotbox-notes@localhost
		export GIT_AUTHOR_NAME=riotbox GIT_AUTHOR_EMAIL=riotbox-notes@localhost
	fi

	for sha in "${ORPHANS[@]}"; do
		if [[ -z "${PLAN_DEST[${sha}]:-}" ]]; then
			continue
		fi
		# Salvage targets are composed once, below, from every contributing orphan.
		if [[ "${PLAN_PASS[${sha}]}" = "salvage" ]]; then
			continue
		fi
		# Re-checked here rather than trusted from the plan: between the `plan` and
		# the `apply` run the host asks the user, for an unbounded time, and a live
		# git-ai daemon writing a note on the destination in that window is the
		# normal case this tool has to coexist with, not a race worth ignoring.
		if git notes --ref="${AI_NOTES_REF}" list "${PLAN_DEST[${sha}]}" >/dev/null 2>&1; then
			say skipped "${PLAN_DEST[${sha}]}" "${sha}"
			continue
		fi
		git notes --ref="${AI_NOTES_REF}" copy -f "${sha}" "${PLAN_DEST[${sha}]}" || fail write-notes
		if ! git notes --ref="${AI_NOTES_REF}" remove "${sha}" 2>/dev/null; then
			say stuck "${PLAN_DEST[${sha}]}" "${sha}"
			fail write-notes
		fi
		say repaired "${sha}"
	done

	# Compose one note per salvage target: the qualifying file entries verbatim,
	# then a JSON document whose sessions and prompts are the union of the
	# contributing notes and whose base_commit_sha names the target.
	for target in "${!SALVAGE[@]}"; do
		if git notes --ref="${AI_NOTES_REF}" list "${target}" >/dev/null 2>&1; then
			for sha in "${ORPHANS[@]}"; do
				[[ "${PLAN_DEST[${sha}]:-}" != "${target}" ]] || say skipped "${target}" "${sha}"
			done
			continue
		fi

		# Built in files and checked step by step: a note that lacks a source would
		# look complete, and no later run repairs a commit that has a note. Not in
		# a pipeline, where `fail` would end only a subshell.
		note="${GB_OUT}/note" halves="${GB_OUT}/note-json"
		{ : >"${note}" && : >"${halves}"; } || fail write-notes
		json_inputs=()
		while IFS=' ' read -r orphan path; do
			[[ -n "${orphan}" ]] || continue
			printf '%s\n' "${path}" >>"${note}" || fail write-notes
			entries_for_path "${orphan}" "${path}" >>"${note}" || fail read-notes
			json_inputs+=("${orphan}")
		done <<<"${SALVAGE[${target}]}"
		printf -- '---\n' >>"${note}" || fail write-notes
		for orphan in "${json_inputs[@]}"; do
			note_json "${orphan}" >"${GB_OUT}/half" || fail read-notes
			# An agent can write any note, so say which one to look at. No JSON at
			# all is fine: there is nothing to add then.
			jq 'if type == "object" and all(.sessions, .prompts; . == null or type == "object")
				then empty else error("not the JSON of a git-ai note") end' "${GB_OUT}/half" || fail note "${orphan}"
			cat "${GB_OUT}/half" >>"${halves}" || fail write-notes
		done
		jq -s --arg sha "${target}" '
			reduce .[] as $n ({};
				. * $n
				| .sessions = ((.sessions // {}) + ($n.sessions // {}))
				| .prompts = ((.prompts // {}) + ($n.prompts // {}))
			)
			| .base_commit_sha = $sha
		' "${halves}" >>"${note}" || fail write-notes
		git notes --ref="${AI_NOTES_REF}" add -f -F "${note}" "${target}" || fail write-notes
		for sha in "${ORPHANS[@]}"; do
			[[ "${PLAN_DEST[${sha}]:-}" != "${target}" ]] || say repaired "${sha}"
		done
	done
	say 'done'
	exit 0
fi

# ── Discover orphaned notes ──────────────────────────────────────────────────
#
# An orphan is a note whose annotated commit is unreachable from EVERY ref, not
# merely from the branch being repaired. A note on a commit that lives on
# another branch is attached, and moving it would strip attribution off that
# branch — which is exactly what would happen to `main` the first time a commit
# was cherry-picked out of it. Note refs are excluded from the walk because
# `git rev-list --all` includes them and their own commits are not history.

if ! git rev-parse --quiet --verify "${AI_NOTES_REF}" >/dev/null; then
	fail no-notes
fi

# Captured rather than piped so a failure is the script's to handle: masking it
# would leave REACHABLE empty, which reclassifies every ATTACHED note as an
# orphan and hands the matching passes licence to move notes off healthy
# commits. Refusing is the only safe answer to not knowing what is reachable.
if ! reachable_list="$(git rev-list --exclude=refs/notes/'*' --all)"; then
	fail walk
fi

declare -A REACHABLE=()
while read -r sha; do
	[[ -n "${sha}" ]] || continue
	REACHABLE["${sha}"]=1
done <<<"${reachable_list}"

if ! notes_list="$(git notes --ref="${AI_NOTES_REF}" list)"; then
	fail list-notes
fi

ORPHANS=()
UNRECOVERABLE=()
while read -r _blob annotated; do
	[[ -n "${annotated}" ]] || continue
	[[ -n "${REACHABLE[${annotated}]:-}" ]] && continue
	# A note outlives its commit only while the object survives. Past a gc the
	# annotated object is gone and there is nothing left to compare it by, so
	# it is named and set aside rather than left to crash the passes that would
	# try to read its tree.
	if ! git cat-file -e "${annotated}^{commit}" 2>/dev/null; then
		UNRECOVERABLE+=("${annotated}")
		continue
	fi
	ORPHANS+=("${annotated}")
done <<<"${notes_list}"

for sha in "${UNRECOVERABLE[@]}"; do
	say gone "${sha}"
done
if [[ ${#ORPHANS[@]} -eq 0 ]]; then
	say 'done'
	exit 0
fi

# ── Collect the repair scope ─────────────────────────────────────────────────
#
# IN_SCOPE is every commit in the repair scope, filtered by nothing: ambiguity
# has to be counted over the true population or a tie can be undercounted into
# a false unique match. HAS_NOTE marks which of those already carry a note —
# checked only once a unique match is chosen, not before. A target with a note
# is left alone: in-session, git-ai re-derives notes from its own checkpoint
# store and does it better than any reconstruction here, so overwriting one
# would be a downgrade.

declare -A HAS_NOTE=()
while read -r _blob annotated; do
	[[ -n "${annotated}" ]] || continue
	HAS_NOTE["${annotated}"]=1
done <<<"${notes_list}"

if [[ -n "${GB_ALL:-}" ]]; then
	SCOPE_ARGS=(--branches --tags)
else
	SCOPE_ARGS=(HEAD)
fi

if ! scope_list="$(git rev-list "${SCOPE_ARGS[@]}")"; then
	fail scope
fi

IN_SCOPE=()
while read -r sha; do
	[[ -n "${sha}" ]] || continue
	IN_SCOPE+=("${sha}")
done <<<"${scope_list}"

# ── Matching ─────────────────────────────────────────────────────────────────
#
# PLAN_DEST maps an orphan to the commit its note will move to; PLAN_PASS names
# the evidence. CLAIMED_BY maps a destination back to its orphan, so a target
# two orphans both match is caught and refused rather than won by whichever was
# seen last. PLAN_REASON records why an orphan was left alone.

declare -A PLAN_DEST=() PLAN_PASS=() PLAN_REASON=() CLAIMED_BY=() AMBIGUOUS=()

# match_pass <name> <key-function>
# Group orphans and in-scope commits by the key the function prints for a
# commit, then pair them where exactly one unmatched orphan and one unclaimed
# commit share a key. Ambiguity in EITHER direction is refused: two commits
# with one key, or two orphans with one key — counted over EVERY in-scope
# commit, not just the ones eligible to receive a note, or a genuine tie could
# be undercounted into a false unique match. Eligibility (HAS_NOTE) is checked
# only once a match is unique, and disqualifies it rather than un-counting it.
# AMBIGUOUS is reset on entry: a tie under one pass's evidence says nothing
# about the next pass's evidence, so it must not carry over.
match_pass() {
	local pass="${1}" keycmd="${2}"
	local -A orphan_key=() cand_by_key=() cand_count=() orphan_count=()
	local sha key dest

	AMBIGUOUS=()

	for sha in "${ORPHANS[@]}"; do
		[[ -n "${PLAN_DEST[${sha}]:-}" ]] && continue
		[[ -n "${AMBIGUOUS[${sha}]:-}" ]] && continue
		key="$("${keycmd}" "${sha}")"
		[[ -n "${key}" ]] || continue
		orphan_key["${sha}"]="${key}"
		orphan_count["${key}"]=$((${orphan_count["${key}"]:-0} + 1))
	done
	# The keys of the commits cost a diff each in the patch pass.
	[[ ${#orphan_key[@]} -gt 0 ]] || return 0

	for sha in "${IN_SCOPE[@]}"; do
		[[ -n "${CLAIMED_BY[${sha}]:-}" ]] && continue
		key="$("${keycmd}" "${sha}")"
		[[ -n "${key}" ]] || continue
		cand_by_key["${key}"]="${sha}"
		cand_count["${key}"]=$((${cand_count["${key}"]:-0} + 1))
	done

	for sha in "${!orphan_key[@]}"; do
		key="${orphan_key[${sha}]}"
		[[ -n "${cand_by_key[${key}]:-}" ]] || continue
		if [[ ${cand_count["${key}"]} -gt 1 || ${orphan_count["${key}"]} -gt 1 ]]; then
			AMBIGUOUS["${sha}"]=1
			PLAN_REASON["${sha}"]="ambiguous: ${cand_count[${key}]} candidate(s) and ${orphan_count[${key}]} orphan(s) share the same ${pass}"
			continue
		fi
		dest="${cand_by_key[${key}]}"
		if [[ -n "${HAS_NOTE[${dest}]:-}" ]]; then
			PLAN_REASON["${sha}"]="destination already has a note"
			continue
		fi
		PLAN_DEST["${sha}"]="${dest}"
		PLAN_PASS["${sha}"]="${pass}"
		CLAIMED_BY["${dest}"]="${sha}"
	done
}

key_tree() { git rev-parse "${1}^{tree}"; }

# Progress goes to stderr, which the host passes on; the plan is reported
# through `say`. PLAN_DEST holds only orphans, so the difference is exactly the
# orphans a pass still has to try.
echo "Pass 1/3: matching $((${#ORPHANS[@]} - ${#PLAN_DEST[@]})) orphan(s) against ${#IN_SCOPE[@]} commit(s) by tree..." >&2
match_pass "tree" key_tree

# `--root` is required, or a root commit produces no patch-id at all and would
# silently never match. patch-id prints "<id> <commit>"; only the id is the key.
key_patch() {
	git diff-tree -p --root "${1}" | git patch-id --stable | cut -d' ' -f1
}

echo "Pass 2/3: matching $((${#ORPHANS[@]} - ${#PLAN_DEST[@]})) orphan(s) against ${#IN_SCOPE[@]} commit(s) by patch-id..." >&2
match_pass "patch" key_patch

# ── Pass 3: per-file salvage ─────────────────────────────────────────────────
#
# For the squash case, where several orphans collapse into one commit and no
# whole-commit identity survives. A file entry transposes only when the blob at
# that path is byte-identical in the orphan and the target. That identity is the
# entire justification: if the content is the same, the note's recorded line
# ranges are valid for the target BY CONSTRUCTION, so nothing here recomputes or
# invents a range. A path with no byte-identical counterpart contributes nothing
# and its lines read `unknown`, which is the honest answer.
#
# Not routed through match_pass: that helper assumes one key per commit, and a
# salvage match is per-file. Several orphans may legitimately contribute to one
# target, which is also why a salvage target is not marked CLAIMED_BY.
#
# A squash's result has the same tree as its last source, so Pass 1 has already
# claimed it for that one orphan. That claim must not lock the other sources
# out: an identical tree makes every path in the claiming note byte-identical,
# so the claimer joins as one more salvage source. A patch match vouches for no
# file's bytes, so a target it claimed stays exclusive.

# object_ids <commit> <path>...
# The object id at each path in <commit>, one line per path in argument order,
# `-` where the path is absent. One git process answers every path: a process
# per path is what made this pass run for hours on a real repository.
# cat-file reads the whole input line as the name, so spaces in a path are
# safe; a note is line-based, so a path never holds a newline.
object_ids() {
	local commit="${1}" path line i=0
	shift
	local -a queries=()
	for path in "$@"; do
		queries+=("${commit}:${path}")
	done
	[[ ${#queries[@]} -gt 0 ]] || return 0
	local out
	if ! out="$(printf '%s\n' "${queries[@]}" | git cat-file --batch-check='%(objectname)')"; then
		echo "ERROR: could not read the files of ${commit:0:9}." >&2
		return 1
	fi
	while IFS= read -r line; do
		if [[ "${line}" = "${queries[i]} missing" ]]; then
			echo "-"
		else
			echo "${line%% *}"
		fi
		i=$((i + 1))
	done <<<"${out}"
}

# qualifying_paths <orphan> <target>
# The paths whose blob is byte-identical in both commits.
qualifying_paths() {
	local orphan="${1}" target="${2}" i text ids
	local -a paths=() orphan_ids=() target_ids=()
	# Called inside $(...), where bash clears set -e, so each failure is
	# returned explicitly; the helpers report their own failure.
	text="$(note_paths_of "${orphan}")" || return 1
	[[ -n "${text}" ]] || return 0
	mapfile -t paths <<<"${text}"
	ids="$(object_ids "${orphan}" "${paths[@]}")" || return 1
	mapfile -t orphan_ids <<<"${ids}"
	ids="$(object_ids "${target}" "${paths[@]}")" || return 1
	mapfile -t target_ids <<<"${ids}"
	for i in "${!paths[@]}"; do
		[[ "${orphan_ids[i]:--}" != "-" && "${orphan_ids[i]}" = "${target_ids[i]:--}" ]] || continue
		printf '%s\n' "${paths[i]}"
	done
}

# SALVAGE maps a target to newline-separated "<orphan> <path>" pairs.
declare -A SALVAGE=()

# Every pending orphan's note flattened into parallel arrays of (orphan, path,
# object id), so scoring a target is one git call plus string compares rather
# than a git call per orphan, per target, per path.
PENDING=()
PAIR_ORPHAN=() PAIR_PATH=() PAIR_OBJECT=()
declare -A NEEDED_PATHS=() BEST_TARGET=() BEST_COUNT=() TIED=()
for orphan in "${ORPHANS[@]}"; do
	[[ -n "${PLAN_DEST[${orphan}]:-}" ]] && continue
	PENDING+=("${orphan}")
	BEST_COUNT["${orphan}"]=0
	text="$(note_paths_of "${orphan}")"
	[[ -n "${text}" ]] || continue
	mapfile -t paths <<<"${text}"
	out="$(object_ids "${orphan}" "${paths[@]}")"
	mapfile -t ids <<<"${out}"
	for i in "${!paths[@]}"; do
		[[ -n "${paths[i]}" ]] || continue
		PAIR_ORPHAN+=("${orphan}")
		PAIR_PATH+=("${paths[i]}")
		PAIR_OBJECT+=("${ids[i]:--}")
		NEEDED_PATHS["${paths[i]}"]=1
	done
done

echo "Pass 3/3: salvaging per-file entries for ${#PENDING[@]} orphan(s) across ${#IN_SCOPE[@]} commit(s)..." >&2

# Targets are scanned in IN_SCOPE order, so each orphan's best/tie bookkeeping
# sees them in the same order a per-orphan scan would.
needed=("${!NEEDED_PATHS[@]}")
scanned=0
for target in "${IN_SCOPE[@]}"; do
	[[ ${#PAIR_PATH[@]} -gt 0 ]] || break
	scanned=$((scanned + 1))
	printf '  [%d/%d] %s\n' "${scanned}" "${#IN_SCOPE[@]}" "${target:0:9}" >&2

	claimer="${CLAIMED_BY[${target}]:-}"
	[[ -n "${claimer}" && "${PLAN_PASS[${claimer}]}" = "patch" ]] && continue

	out="$(object_ids "${target}" "${needed[@]}")"
	mapfile -t ids <<<"${out}"
	declare -A target_object=() count=()
	for i in "${!needed[@]}"; do
		target_object["${needed[i]}"]="${ids[i]:--}"
	done
	for i in "${!PAIR_PATH[@]}"; do
		[[ "${PAIR_OBJECT[i]}" != "-" && "${PAIR_OBJECT[i]}" = "${target_object[${PAIR_PATH[i]}]}" ]] || continue
		count["${PAIR_ORPHAN[i]}"]=$((${count["${PAIR_ORPHAN[i]}"]:-0} + 1))
	done
	for orphan in "${!count[@]}"; do
		if [[ ${count[${orphan}]} -gt ${BEST_COUNT[${orphan}]} ]]; then
			BEST_TARGET["${orphan}"]="${target}"
			BEST_COUNT["${orphan}"]=${count[${orphan}]}
			TIED["${orphan}"]=false
		elif [[ ${count[${orphan}]} -eq ${BEST_COUNT[${orphan}]} ]]; then
			TIED["${orphan}"]=true
		fi
	done
	unset target_object count
done

for orphan in "${PENDING[@]}"; do
	best_target="${BEST_TARGET[${orphan}]:-}"
	best_count=${BEST_COUNT[${orphan}]}
	tied="${TIED[${orphan}]:-false}"

	if [[ ${best_count} -eq 0 ]]; then
		continue
	fi
	if [[ "${tied}" = true ]]; then
		PLAN_REASON["${orphan}"]="ambiguous: two commits salvage the same number of files"
		continue
	fi
	# Eligibility last, exactly as the earlier passes do it.
	if [[ -n "${HAS_NOTE[${best_target}]:-}" ]]; then
		PLAN_REASON["${orphan}"]="destination already has a note"
		continue
	fi

	sources=("${orphan}")
	claimer="${CLAIMED_BY[${best_target}]:-}"
	if [[ -n "${claimer}" && "${PLAN_PASS[${claimer}]}" = "tree" ]]; then
		sources+=("${claimer}")
		PLAN_PASS["${claimer}"]="salvage"
	fi
	for source in "${sources[@]}"; do
		salvage_paths="$(qualifying_paths "${source}" "${best_target}")"
		while IFS= read -r path; do
			[[ -n "${path}" ]] || continue
			SALVAGE["${best_target}"]="${SALVAGE[${best_target}]:-}${source} ${path}"$'\n'
		done <<<"${salvage_paths}"
	done

	PLAN_DEST["${orphan}"]="${best_target}"
	PLAN_PASS["${orphan}"]="salvage"
done

for sha in "${ORPHANS[@]}"; do
	if [[ -n "${PLAN_DEST[${sha}]:-}" ]]; then
		say orphan "${sha}" "${PLAN_DEST[${sha}]}" "${PLAN_PASS[${sha}]}"
	else
		say left "${sha}" "${PLAN_REASON[${sha}]:-no candidate}"
	fi
done
for target in "${!SALVAGE[@]}"; do
	while IFS=' ' read -r orphan path; do
		[[ -z "${orphan}" ]] || say salvage "${target}" "${orphan}" "${path}"
	done <<<"${SALVAGE[${target}]}"
done
say 'done'
