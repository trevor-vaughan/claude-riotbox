#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# git-box-refs-lib.sh — describe and delete the snapshot refs of the repository
# that the environment or the current directory selects. Sourced in two places: in the
# git box for a project (git-box-refs.sh), and on the host for a backup store,
# where git may run (libexec/checkpoints.sh).
# ─────────────────────────────────────────────────────────────────────────────

# A tree of a few kilobytes can stand for billions of paths, and git collects
# them all before it prints one. So comparing two trees gets this much time and
# memory (KiB), and nobody needs the exact number beyond CHANGES_SHOWN.
CHANGES_SECONDS=20
CHANGES_MEMORY=1048576
CHANGES_SHOWN=10000

# changed_files <commit> <commit> — print <status> <path> of each file that
# differs, NUL-terminated. Fails for anything but object IDs: git would take
# "--output=<file>" for an option and write to that file.
changed_files() (
	[[ "$1 $2" =~ ^[0-9a-f]{40,64}\ [0-9a-f]{40,64}$ ]] || exit 1
	ulimit -d "${CHANGES_MEMORY}" 2>/dev/null || :
	LC_ALL=C exec timeout "${CHANGES_SECONDS}" \
		git diff-tree -r -z --no-renames --no-ext-diff --no-textconv --name-status "$1" "$2" --
)

# count_changes <commit> <commit> — print how many files differ: a number,
# "10000+" for more than that, or "?" when git cannot tell.
count_changes() {
	local out fields=$((CHANGES_SHOWN * 2)) rc=0
	# git's complaint and the count, which is the last line.
	out="$(
		set -o pipefail
		{ changed_files "$1" "$2" | head -z -n "$((fields + 1))" | LC_ALL=C tr -dc '\0' | wc -c; } 2>&1
	)" || rc=$?
	if [[ "${out}" == *"ut of memory"* || "${out##*$'\n'}" -gt "${fields}" ]]; then
		echo "${CHANGES_SHOWN}+"
	elif [[ "${rc}" -eq 0 ]]; then
		echo "$((${out##*$'\n'} / 2))"
	else
		echo '?'
	fi
}

# snapshot_records <namespace>
#   Print five NUL-terminated fields for each ref, newest name first: the ref,
#   its object ID, and
#
#   how much the snapshot holds:
#     clean    the ref points at an ordinary commit — nothing was dirty
#     initial  the snapshot has no parent — it was taken on an unborn HEAD
#     <N>      paths that differ between the snapshot and its parent, as
#              count_changes
#     ?        the ref could not be read as a commit
#
#   the short ID of the commit HEAD was on when the snapshot was taken, the
#   state "return exactly to the pre-session state" resets to:
#     <id>     a clean snapshot IS that commit; a dirty one has it as its parent
#     none     the snapshot has no parent
#     ?        the ref could not be read as a commit
#
#   and the git filters some of its files were stored without, comma-separated,
#   as git-box-snapshot.sh put them into the subject; empty when there are none.
#
#   All of this is what the commit says. An agent can make one that says the
#   same, so libexec/checkpoints.sh compares it with RiotBox's own record.
#
#   The discriminator is the commit SUBJECT, not a comparison against HEAD.
#   git-box-snapshot.sh writes `checkpoint: pre-riotbox-<ts>` only on the dirty
#   path; on a clean tree it points the ref straight at the commit HEAD was on,
#   which keeps that commit's own subject. So the subject is a permanent
#   property of the snapshot, and a HEAD comparison is not: it answered "clean"
#   only until the user's next commit, after which the same ref at the same sha
#   relabelled itself as N files of captured work — or, if the snapshot was on
#   a root commit, as `initial`, which means something else entirely. (The
#   legacy riotbox-checkpoint/* tags read the same way: those versions
#   committed with the same subject on the dirty path and tagged an ordinary
#   user commit on the clean one.)
#
#   A ref that cannot be read gets its `?` and never costs the user the others:
#   a listing is the only way to find a snapshot at all. An agent can make any
#   number of them: after SNAPSHOTS_SECONDS the rest get a `?` unread.
#
#   The commit is read as it is stored. `git log` converts the subject from the
#   encoding that the commit names, which can be one that hides it. A parent is
#   one only where git looks for it: right after the tree. Further down git
#   skips the line, so an agent can write anything there.
SNAPSHOTS_SECONDS=30
# shellcheck disable=SC2312 # git that fails leaves the fields empty, or lists nothing
snapshot_records() {
	local ref oid commit parent line subject size base filters parents start="${SECONDS}"
	while read -r ref oid; do
		size='?' base='?' filters="" commit="" parent="" subject="" parents=1
		if [[ $((SECONDS - start)) -le "${SNAPSHOTS_SECONDS}" ]]; then
			while IFS= read -r line; do
				case "${line}" in
				"tree "*) commit="${oid}" ;;
				"parent "*)
					if [[ -n "${parents}" && -z "${parent}" && "${line}" =~ ^parent\ ([0-9a-f]{40,64})$ ]]; then parent="${BASH_REMATCH[1]}"; fi
					;;
				"")
					IFS= read -r subject || :
					break
					;;
				*) parents="" ;;
				esac
			done < <(ulimit -d "${CHANGES_MEMORY}" 2>/dev/null; timeout "${CHANGES_SECONDS}" git cat-file commit "${oid}" 2>/dev/null | head -c 65536 | tr -d '\0')
		fi
		[[ ! "${subject}" =~ ^checkpoint:\ pre-riotbox-[0-9-]+\ \(unfiltered:\ ([A-Za-z0-9._+/@\ ,-]+)\)$ ]] || filters="${BASH_REMATCH[1]}"
		if [[ -z "${commit}" ]]; then
			:
		elif [[ "${subject}" != "checkpoint: pre-riotbox-"* ]]; then
			size=clean
			base="$(git rev-parse --short "${commit}^{commit}" 2>/dev/null)" || base='?'
		elif [[ -z "${parent}" ]]; then
			size=initial base=none
		else
			size="$(count_changes "${parent}" "${commit}")"
			base="$(git rev-parse --short "${parent}" 2>/dev/null)" || base='?'
		fi
		printf '%s\0' "${ref}" "${oid}" "${size}" "${base}" "${filters}"
	done < <(git for-each-ref --sort=-refname --format='%(refname) %(objectname)' "$1" 2>/dev/null)
}

# delete_snapshot_ref <ref> <object-id>
#   Delete one snapshot ref, guarded by the object ID the user was shown.
#   Returns 1 when the ref no longer points there, 2 when it was deleted but its
#   reflog could not be expired.
delete_snapshot_ref() {
	local ref="$1" expected="$2" rc=0
	# Empty the reflog BEFORE deleting the ref, and in that order only.
	#
	# checkpoint snapshots are created with --create-reflog, and a reflog keeps
	# its objects reachable for gc.reflogExpireUnreachable (30 days by default)
	# — a prune that leaves one behind frees no disk space at all, which is the
	# whole point of pruning. git 2.52 drops the reflog along with the ref on
	# both ref backends, but a reflog that outlives its ref cannot be cleaned up
	# afterwards: `git reflog expire` on a deleted ref fails with "reflog could
	# not be found" and the objects stay pinned. Expiring first works on every
	# backend, and costs nothing if the ref then survives: a snapshot ref is
	# written exactly once, so its reflog only ever records its own creation.
	#
	# The `reflog exists` guard is not decoration — refs outside refs/heads,
	# refs/remotes and refs/notes get no reflog unless one is asked for, so a
	# hand-made snapshot ref legitimately has none, and expiring a missing
	# reflog is an error rather than a no-op.
	if git reflog exists "${ref}" 2>/dev/null &&
		! git reflog expire --expire=now --expire-unreachable=now --rewrite "${ref}"; then
		rc=2
	fi
	# The expected old value refuses a ref that moved between the listing and
	# the confirmation. `update-ref -d` succeeds on a ref that is already gone,
	# so ask first, or a second deletion would be counted.
	git rev-parse --verify --quiet "${ref}" >/dev/null || return 1
	git update-ref -d "${ref}" "${expected}" || return 1
	return "${rc}"
}
