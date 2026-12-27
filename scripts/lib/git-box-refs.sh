#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# git-box-refs.sh — list, tag and delete snapshot refs in a project. Runs
# INSIDE the git box for libexec/checkpoints.sh, which gives one box all it has
# to do for a project. Never run it on the host.
#
# Usage:
#   git-box-refs.sh list <namespace>...
#       ref <namespace> <ref> <object-id> <size> <base> <filters>
#       (see snapshot_records)
#   git-box-refs.sh tag <ref> <tag-ref>
#       tagged <object-id>, and what list says about <ref>; or fail no-ref |
#       tag-exists
#   git-box-refs.sh whole         reads object IDs, one a line: GB_IN/check
#       whole <object-id>, for each that has everything it reaches
#   git-box-refs.sh delete        reads "<ref> <object-id>" lines: GB_IN/delete
#       deleted <ref>, moved <ref>, or reflog <ref> for a kept reflog
#   git-box-refs.sh unpack        reads the same list; in mode entry, after a
#       delete in mode linked, which cannot rewrite packed-refs. Takes the refs
#       out of that file, under git's own lock and without running git.
#       Nothing, or fail locked | step packed-refs
# ─────────────────────────────────────────────────────────────────────────────
set -uo pipefail
# shellcheck source=scripts/lib/git-box-guest.sh disable=SC1091
source "${GB_IN:?}/git-box-guest.sh"
# shellcheck source=scripts/lib/git-box-refs-lib.sh disable=SC1091
source "${GB_IN}/git-box-refs-lib.sh"

# list_refs <namespace>...
list_refs() {
	local namespace ref oid size base filters
	for namespace in "$@"; do
		# shellcheck disable=SC2312 # it reports every ref it can
		while IFS= read -r -d '' ref && IFS= read -r -d '' oid && IFS= read -r -d '' size &&
			IFS= read -r -d '' base && IFS= read -r -d '' filters; do
			say ref "${namespace}" "${ref}" "${oid}" "${size}" "${base}" "${filters}"
		done < <(snapshot_records "${namespace}")
	done
}

case "$1" in
list) list_refs "${@:2}" ;;
tag)
	oid="$(git rev-parse --verify --quiet "$2")" || fail no-ref
	! git rev-parse --verify --quiet "$3" >/dev/null || fail tag-exists
	# Lightweight on purpose: an annotated tag would need an identity and would
	# be signed on a host that forces tag.gpgsign, which is exactly the class of
	# host configuration a checkpoint does not depend on.
	git update-ref "$3" "${oid}" "" || fail step update-ref
	say tagged "${oid}"
	list_refs "$2"
	;;
whole)
	# All at once first: they share nearly all of what they reach. One by one
	# only when something is missing, and not for ever.
	check() { timeout "${READ_LIMIT}" git rev-list --objects --quiet "$@" -- 2>/dev/null; }
	mapfile -t oids <"${GB_IN}/check"
	if check "${oids[@]}"; then
		for oid in "${oids[@]}"; do say whole "${oid}"; done
	else
		start="${SECONDS}"
		for oid in "${oids[@]}"; do
			[[ $((SECONDS - start)) -le "${READ_LIMIT}" ]] || break
			! check "${oid}" || say whole "${oid}"
		done
	fi
	;;
delete)
	while read -r ref oid; do
		rc=0
		delete_snapshot_ref "${ref}" "${oid}" || rc=$?
		[[ "${rc}" -ne 2 ]] || say reflog "${ref}"
		if [[ "${rc}" -eq 1 ]]; then say moved "${ref}"; else say deleted "${ref}"; fi
	done <"${GB_IN}/delete"
	;;
unpack)
	packed="${GB_COMMON:?}/packed-refs"
	# None with reftable, or before the first gc.
	if [[ -e "${packed}" ]]; then
		(set -o noclobber && : >"${packed}.lock") 2>/dev/null || fail locked
		trap 'rm -f -- "${packed}.lock"' EXIT
		# A ref's line is "<object-id> <name>", and after an annotated tag's
		# follows "^<object-id>". The header line starts with "#".
		if ! awk '
			FILENAME == ARGV[1] { gone[$1] = 1; next }
			/^\^/ { if (!skip) print; next }
			{ skip = !/^#/ && ($2 in gone) }
			!skip
		' "${GB_IN}/delete" "${packed}" >"${packed}.lock" ||
			! chmod --reference="${packed}" -- "${packed}.lock" || ! mv -fT -- "${packed}.lock" "${packed}"; then
			fail step packed-refs
		fi
		trap - EXIT
	fi
	;;
*) exit 2 ;;
esac
say 'done'
