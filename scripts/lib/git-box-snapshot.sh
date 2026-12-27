#!/usr/bin/env bash
# The host sets every GB_ variable (SC2154). Where git's answer is read in a
# condition, no answer means no (SC2312).
# shellcheck disable=SC2154,SC2312
# ─────────────────────────────────────────────────────────────────────────────
# git-box-snapshot.sh — snapshot a project's repository. Runs INSIDE the git
# box (scripts/lib/git-box.sh); libexec/checkpoint.sh starts it and imports
# what it leaves behind. Never run it on the host: it uses plain git in a
# repository whose config, hooks and links an agent wrote.
#
# The snapshot is a commit of the whole worktree, built in a throwaway index
# and sealed with `git commit-tree`: the worktree, the index, HEAD and every
# branch stay as they are, no hook runs and nothing is signed.
#
# Env, besides git-box-guest.sh's, set by git_box_run and checkpoint.sh:
#   GB_MODE   project: objects, ref and excludes block go into the project.
#             store: the project is not written; the snapshot exists only in
#             what this script hands over.
#   GB_REF GB_SUBJECT GB_DATE    the ref to create, the commit's subject, date
#   GB_MAX_BYTES                 size cap for one untracked file
#   GB_PACK   1: also hand over refs and objects for the backup store
# Input files: GB_IN/objects (every object directory, for store mode),
# GB_IN/tips (object IDs the store has), GB_IN/snapshots (names of the earlier
# snapshots to hand over; others are only counted, as `unknown`).
#
# Messages, besides those of git-box-guest.sh:
#   exclude <mkdir | write | malformed> <path>   no managed block in info/exclude
#   untracked <count> <bytes>       what the project does not ignore
#   skipped <size> <path>           untracked, and over GB_MAX_BYTES
#   submodule <path>                its commit cannot be read; the old one stands
#   unstorable <path>               tracked, but a FIFO, socket or device now
#   unfiltered <filter> <path>      stored as it is on disk
#   sealed <object-id> <kind> <size> <base> <filters>
#                                   project mode, just before the ref is created
#   snapshot <the same fields>      the snapshot is made
#       kind     head: HEAD itself, nothing had changed; made: a new commit
#       size     clean, initial (no HEAD to compare with) or count_changes
#       base     the commit HEAD was on, or none
#       filters  ", "-separated names of the filters that did not run, or empty
#   format <sha1 | sha256>          with GB_PACK, of the object IDs
#   unknown <count>                 earlier snapshots not in GB_IN/snapshots
#   fail bare | list | empty | exists | mismatch | handover [partial] | step <name>
#
# Output besides the messages, all of it untrusted for the host:
#   refs      "<oid> <name>" lines: heads, tags, notes, snapshots
#   pack      the objects of those refs that the store lacks
#   shallow   the repository's shallow file, if it has one
#   head      the branch HEAD names, for a new store
# ─────────────────────────────────────────────────────────────────────────────
set -uo pipefail

# shellcheck source=scripts/lib/git-box-guest.sh disable=SC1091
source "${GB_IN}/git-box-guest.sh"
# shellcheck source=scripts/lib/git-box-refs-lib.sh disable=SC1091
source "${GB_IN}/git-box-refs-lib.sh"

# git <args> — with a time limit in seconds, GIT_LIMIT. What git may read was
# checked, but another session can put a FIFO there at any moment, and the whole
# snapshot has half an hour. The default is far more than the calls need that
# read no file content. Those that do say `GIT_LIMIT=0`, no limit of their own:
# the first snapshot of a large repository is slow and honest.
GIT_LIMIT=120
git() { timeout "${GIT_LIMIT}" git "$@"; }

# A linked worktree of a bare repository has a worktree; the repository itself
# does not, even when it is a project's .git.
if [[ "${GB_GIT_DIR}" == "${GB_COMMON}" ]] &&
	[[ "$(git config --type=bool --get core.bare)" == true ]]; then
	fail bare
fi

work="${GB_OUT}/work"
mkdir -p "${work}/objects/info" "${work}/objects/pack" || exit 1
export GIT_INDEX_FILE="${work}/index"
export GIT_AUTHOR_DATE="${GB_DATE:?}" GIT_COMMITTER_DATE="${GB_DATE}"
if [[ "${GB_MODE}" == store ]]; then
	cp "${GB_IN}/objects" "${work}/objects/info/alternates" || exit 1
	export GIT_OBJECT_DIRECTORY="${work}/objects"
fi

# ── The managed excludes ─────────────────────────────────────────────────────
# Exact content; the markers are the stable identity.
#
# These patterns only affect UNTRACKED files: `git add -A` still captures a
# tracked vendor/lib/dep.go, with its modifications, even though `vendor/` is
# listed here. That is what makes an aggressive list safe — nothing the user
# has already committed can be dropped from a snapshot by adding a pattern.
#
# `dist/` and `build/` are deliberately absent: both are real source
# directories often enough, with no strong enough convention to guess.
_MANAGED_BLOCK='# >>> riotbox managed excludes (do not edit between markers) >>>
.headroom/
.codegraph/
.lola/
.claude/settings.local.json
CLAUDE.local.md
venom.log
venom.*.log

# bulk — dependency and build trees
node_modules/
.venv/
venv/
__pycache__/
target/
.next/
.nuxt/
vendor/
.gradle/
.m2/
Pods/
.terraform/
*.egg-info/
.pytest_cache/
.mypy_cache/
.ruff_cache/

# secrets — excluded even when the project forgot to gitignore them
.env
.env.*
*.pem
*.key
id_rsa*
id_ed25519*
.npmrc
.netrc
*.p12
*.pfx
# <<< riotbox managed excludes <<<'

# ensure_managed_excludes — put the current block into info/exclude.
#   - If the markers are already present, replaces everything between them
#     (including the markers themselves) so that list updates propagate.
#   - If no markers exist, appends the block (with a separating newline).
#   - Never modifies content outside the markers.
#   - A failure is reported and does not stop the snapshot. Returns non-zero
#     when the block is not in place.
ensure_managed_excludes() {
	local exclude_path="${GB_COMMON}/info/exclude"
	mkdir -p "${GB_COMMON}/info" 2>/dev/null || {
		say exclude mkdir "${GB_COMMON}/info"
		return 1
	}
	# Touch the file if it doesn't exist so all paths below can treat it uniformly.
	[[ -f "${exclude_path}" ]] || touch "${exclude_path}" 2>/dev/null || {
		say exclude write "${exclude_path}"
		return 1
	}

	# Derive markers from _MANAGED_BLOCK so there is only one source of truth.
	local open_marker="${_MANAGED_BLOCK%%$'\n'*}" close_marker="${_MANAGED_BLOCK##*$'\n'}"

	# Classify the marker structure in one pass. The replace path is only safe
	# when there is exactly one open marker with a close marker somewhere after
	# it — any other shape (duplicate opens, an open that never closes, a close
	# preceding an unclosed open) would make the rewrite below eat user content
	# to EOF. Stray close markers OUTSIDE a block are user content and are
	# preserved. Exact-line matching ($0 ==) is consistent with the rewrite awk.
	local marker_state
	marker_state="$(awk \
		-v open_marker="${open_marker}" \
		-v close_marker="${close_marker}" \
		'
		BEGIN { opens=0; inside=0; closed=0 }
		$0 == open_marker  { opens++; inside=1; next }
		inside && $0 == close_marker { inside=0; closed=1 }
		END {
			if (opens == 0)                print "absent"
			else if (opens == 1 && closed) print "valid"
			else                           print "corrupt"
		}
		' "${exclude_path}" 2>/dev/null)" || marker_state="corrupt"

	case "${marker_state}" in
	valid)
		local new_content
		if ! new_content="$(awk \
			-v block="${_MANAGED_BLOCK}" \
			-v open_marker="${open_marker}" \
			-v close_marker="${close_marker}" \
			'
			BEGIN { inside=0; printed_block=0 }
			$0 == open_marker {
				if (!printed_block) { print block; printed_block=1 }
				inside=1
				next
			}
			inside && $0 == close_marker { inside=0; next }
			inside { next }
			{ print }
			' "${exclude_path}")" || ! printf '%s\n' "${new_content}" 2>/dev/null >"${exclude_path}"; then
			say exclude write "${exclude_path}"
			return 1
		fi
		;;
	absent)
		# Append with a separating newline if the file is non-empty. Read the
		# size before opening the file for writing.
		local separator=""
		[[ ! -s "${exclude_path}" ]] || separator=$'\n'
		{ printf '%s%s\n' "${separator}" "${_MANAGED_BLOCK}" >>"${exclude_path}"; } 2>/dev/null || {
			say exclude write "${exclude_path}"
			return 1
		}
		;;
	*)
		# Corrupt or hand-edited: rewriting would eat user content to EOF.
		say exclude malformed "${exclude_path}"
		return 1
		;;
	esac
}

report_outside_config
# The ignore file from a core.excludesFile setting.
excludes_file="$(git config --type=path --get core.excludesFile)" ||
	excludes_file="${XDG_CONFIG_HOME:-}/git/ignore"
if [[ "${GB_MODE}" == store ]] || ! ensure_managed_excludes; then
	# Nowhere to write the block: add it to the ignore file, in a copy.
	{
		if [[ -f "${excludes_file}" ]]; then
			timeout 5 cat -- "${excludes_file}"
			echo
		fi
		printf '%s\n' "${_MANAGED_BLOCK}"
	} >"${work}/excludes"
	setting core.excludesFile "${work}/excludes"
fi

# ── The throwaway index ──────────────────────────────────────────────────────
# Seeded by copying the real one so git's stat cache survives — a
# read-tree-seeded index re-hashes every file on every launch (96ms vs 11ms on
# 3000 files). A freshly init'd repo has no index yet.
if [[ -f "${GB_GIT_DIR}/index" ]]; then
	# -p: git distrusts an entry as new as the index file, because the file may
	# have changed again within that second.
	timeout "${READ_LIMIT}" cp -p -- "${GB_GIT_DIR}/index" "${GIT_INDEX_FILE}" || fail step index
	# The index can tell git to overlook a file: skip-worktree, meant for a
	# file outside a sparse checkout, and assume-unchanged. A session can set
	# either, and what the user then edits would be in no snapshot. With this
	# setting git drops the first from every file that is there. The second is
	# in no use for one that is not, so it goes from all.
	setting core.sparseCheckout true
	setting sparse.expectFilesOutsideOfPatterns false
	git ls-files -v -z >"${work}/flags" || fail list
	LC_ALL=C grep -z '^[a-z]' "${work}/flags" | cut -z -c3- >"${work}/assumed"
	[[ ! -s "${work}/assumed" ]] || git update-index -z --no-assume-unchanged --stdin <"${work}/assumed" || fail step index
else
	git read-tree --empty || fail step read-tree
fi

# ── Untracked files ──────────────────────────────────────────────────────────
# Per-file size cap for UNTRACKED files. One forgotten core dump or VM image
# costs its full size in the snapshot AND in the backup, on every launch.
# TRACKED files are never capped: they are already in git, cost nothing extra
# to re-snapshot, and dropping one would lose real work.
#
# The cap is applied as `:(exclude)` pathspecs on `git add -A`, NOT by adding
# everything and unstaging the big entries afterwards — by then git has already
# hashed and written the blob, which is the entire cost being avoided. Measured
# on a 200 MB untracked file: 3086 ms to add it, 4 ms to exclude it.
#
# `stat` without -L on purpose: a symlink to a 4 GB image is 20 bytes, and git
# stores the link target rather than the target's contents. A file that
# vanishes between the listing and the stat produces no record — it is then not
# excluded, and `git add` skips a missing path.
printf ':(top)\0' >"${work}/pathspecs"
# In a project that holds RiotBox's data, such as $HOME, the box's own two
# directories show up in the worktree.
own="$(dirname -- "${GB_OUT}")"
[[ "${own}" != "${GB_TOP%/}/"* ]] || printf ':(top,literal,exclude)%s\0' "${own#"${GB_TOP%/}/"}" >>"${work}/pathspecs"
mapfile -d '' -t specs <"${work}/pathspecs"
GIT_LIMIT="${READ_LIMIT}" git ls-files -z --others --exclude-standard -- "${specs[@]}" >"${work}/untracked" || fail list
count=0 bytes=0
while IFS= read -r -d '' record; do
	size="${record%%$'\t'*}"
	path="${record#*$'\t'}"
	count=$((count + 1))
	# A nested repository, listed as "dir/": only its commit is recorded.
	[[ "${path}" != */ ]] || continue
	bytes=$((bytes + size))
	[[ "${size}" -gt "${GB_MAX_BYTES:?}" ]] || continue
	say skipped "${size}" "${path}"
	printf ':(top,literal,exclude)%s\0' "${path}" >>"${work}/pathspecs"
done < <(xargs -0 -r stat --printf='%s\t%n\0' -- <"${work}/untracked" 2>/dev/null)
say untracked "${count}" "${bytes}"

# ── Submodules ───────────────────────────────────────────────────────────────
# `git add` runs `git status` inside a changed submodule, with that submodule's
# own config: a filter missing from the image there would fail the whole
# snapshot. Only the commit is recorded anyway, so record it directly and keep
# the path out of `git add`.
git ls-files -z --stage >"${work}/index-entries" || fail list
# bash takes long over every entry of a large tree; grep finds none quickly.
grep -z '^160000 ' "${work}/index-entries" >"${work}/entries" || :
declare -A seen=()
submodules="${SECONDS}"
while IFS= read -r -d '' entry; do
	path="${entry#*$'\t'}"
	[[ -z "${seen["${path}"]:-}" ]] || continue
	seen["${path}"]=1
	if [[ ! -e "${path}" && ! -L "${path}" ]]; then
		git update-index --force-remove -- "${path}" || fail step submodules
		continue
	fi
	# Replaced by a file or a link: an ordinary change for `git add`. As a file
	# in the index too, or a submodule put back in this moment would have its
	# `git status` run after all.
	if [[ ! -d "${path}" || -L "${path}" ]]; then
		blob="$(git hash-object --stdin </dev/null)" || fail step submodules
		git update-index --add --cacheinfo "100644,${blob},${path}" || fail step submodules
		continue
	fi
	printf ':(top,literal,exclude)%s\0' "${path}" >>"${work}/pathspecs"
	# No .git: not checked out, so the recorded commit stands.
	[[ -e "${path}/.git" ]] || continue
	# The ceiling keeps a broken .git from answering with the project's commit.
	# This takes milliseconds, but nobody looked for a FIFO in there. So little
	# time for one, and not much for all.
	head="$(
		[[ $((SECONDS - submodules)) -le 60 && (-f "${path}/.git" || -d "${path}/.git") ]] || exit 1
		unset "${!GIT_@}"
		GIT_CEILING_DIRECTORIES="$(dirname -- "${GB_TOP}/${path}")" \
			timeout 10 git -c safe.directory='*' -C "${path}" rev-parse --verify --quiet HEAD
	)" || {
		say submodule "${path}"
		continue
	}
	git update-index --add --cacheinfo "160000,${head},${path}" || fail step submodules
done <"${work}/entries"

# ── Files stored without their filter ────────────────────────────────────────
# No filter runs here, so some files are stored as they are on disk. They must be
# restored without the filter too, but their unchanged neighbours with it, and
# never into the index: git would commit them as they are. So the commit's
# subject names the filters, and its body is a pathspec file for `git restore`:
# all but those files.
unfiltered=""
declare -A stored=()
: >"${work}/raw"

# stored_raw <filter> <path> — take note of one.
stored_raw() {
	local path=":(top,exclude,literal)$2"
	if [[ "${path}" == *[\"\\[:cntrl:]]* ]]; then
		path="${path//\\/\\\\}"
		path="${path//\"/\\\"}"
		path="${path//$'\n'/\\n}"
		path="${path//$'\r'/\\r}"
		path="\"${path//$'\t'/\\t}\""
	fi
	printf '%s\n' "${path}" >>"${work}/raw"
	# Only names that fit into the subject and onto a command line.
	[[ -z "${stored["x$1"]:-}" && "$1" =~ ^[A-Za-z0-9._+/@\ -]{1,64}$ ]] || return 0
	stored["x$1"]=1
	unfiltered+="${unfiltered:+, }$1"
}

# ── Git LFS ──────────────────────────────────────────────────────────────────
# With filters off, a smudged LFS file looks modified. If its content is what
# HEAD's pointer names, it is committed: keep the pointer. Otherwise it is work
# that exists nowhere else, so store the content itself, also when only its
# pointer was staged.
GIT_LIMIT=0 git update-index -q --ignore-submodules --refresh >/dev/null
head_sha="$(git rev-parse --verify --quiet HEAD)" || head_sha=""
{
	GIT_LIMIT=0 git diff-files -z --name-only --ignore-submodules
	if [[ -n "${head_sha}" ]]; then
		git diff-index -z --cached --name-only --ignore-submodules "${head_sha}"
	else
		git ls-files -z
	fi
} | sort -zu >"${work}/changed" || fail step attributes
# A tracked file that is now a FIFO, a socket or a device: git can store none, and
# `git add` would fail for all. Its content is gone, so it counts as deleted.
while IFS= read -r -d '' path; do
	if [[ -L "${path}" || ! -e "${path}" || -f "${path}" || -d "${path}" ]]; then continue; fi
	say unstorable "${path}"
	git update-index --force-remove -- "${path}" || fail step index
done <"${work}/changed"
: >"${work}/attributes"
[[ ! -s "${work}/changed" ]] || git check-attr -z --stdin filter <"${work}/changed" >"${work}/attributes" || fail step attributes
file_mode="$(git config --type=bool --get core.fileMode)" || file_mode=true
declare -A lfs_done=()
: >"${work}/lfs"
while IFS= read -r -d '' path && IFS= read -r -d '' _ && IFS= read -r -d '' value; do
	[[ "${value}" == lfs && -f "${path}" && ! -L "${path}" ]] || continue
	entry="$(git --literal-pathspecs ls-files --stage -- "${path}")"
	mode="${entry%% *}"
	if [[ "${file_mode}" == true ]]; then
		mode=100644
		[[ ! -x "${path}" ]] || mode=100755
	fi
	if lfs_unchanged "${path}" HEAD; then
		blob="$(git rev-parse "HEAD:${path}")" || fail step lfs
	else
		blob="$(GIT_LIMIT=0 git hash-object -w --no-filters -- "${path}")" || fail step lfs
		stored_raw lfs "${path}"
	fi
	lfs_done["${path}"]=1
	printf '%s %s 0\t%s\0' "${mode}" "${blob}" "${path}" >>"${work}/lfs"
	printf ':(top,literal,exclude)%s\0' "${path}" >>"${work}/pathspecs"
done <"${work}/attributes"
# At once: each update writes the whole index. git passes over a path that it
# does not allow, and still succeeds, so look whether all are there.
if [[ -s "${work}/lfs" ]]; then
	git update-index -z --index-info <"${work}/lfs" || fail step lfs
	sort -z -o "${work}/lfs" "${work}/lfs" || fail step lfs
	git ls-files -z --stage | sort -z | comm -z -23 "${work}/lfs" - >"${work}/missing" || fail step lfs
	[[ ! -s "${work}/missing" ]] || fail step lfs
fi

# ── Other filters ────────────────────────────────────────────────────────────
# A file that such a filter would change on its way into git, a secret that
# git-crypt encrypts, is stored as it is on disk when it is new, was changed, or
# only looks changed (`touch`, a copied project). The filter is the only one
# that could tell the last two apart. The user is told, since the filter can be
# there to keep a secret out of git. An untracked LFS file is stored whole too.
if [[ -n "${!filters[*]}${!user_filters[*]}" || -s "${work}/untracked" ]]; then
	{
		[[ -z "${!filters[*]}${!user_filters[*]}" ]] || GIT_LIMIT=0 git diff-files -z --name-only --ignore-submodules
		cat -- "${work}/untracked"
	} | git check-attr -z --stdin filter >"${work}/attributes" || fail step attributes
	while IFS= read -r -d '' path && IFS= read -r -d '' _ && IFS= read -r -d '' value; do
		if [[ "${value}" == lfs ]]; then
			[[ -z "${lfs_done["${path}"]:-}" ]] || continue
		else
			has_filter "${value}" || continue
		fi
		[[ -f "${path}" && ! -L "${path}" ]] || continue
		[[ "$(stat -c %s -- "${path}")" -le "${GB_MAX_BYTES}" ]] || git --literal-pathspecs ls-files --error-unmatch -- "${path}" >/dev/null 2>&1 || continue
		[[ "${value}" == lfs ]] || say unfiltered "${value}" "${path}"
		stored_raw "${value}" "${path}"
	done <"${work}/attributes"
fi

# ── The snapshot ─────────────────────────────────────────────────────────────
# --sparse: a file outside the sparse-checkout patterns fails `git add` without
# it. The leading `:(top)` states "the whole worktree" explicitly instead of
# relying on what an exclude-only pathspec list means.
# With nothing changed or untracked, and no submodule, the tree is HEAD's, and a
# large project need not be read a third time.
if [[ -n "${head_sha}" && ! -s "${work}/entries" && ! -s "${work}/changed" && ! -s "${work}/untracked" ]]; then
	tree="$(git rev-parse "${head_sha}^{tree}")" || fail step write-tree
else
	GIT_LIMIT=0 git add -A --sparse --pathspec-from-file="${work}/pathspecs" --pathspec-file-nul || fail step add
	tree="$(git write-tree)" || fail step write-tree
fi

# An unborn HEAD with nothing to capture has no snapshot to make.
if [[ -z "${head_sha}" ]] && [[ "${tree}" == "$(git hash-object -t tree /dev/null)" ]]; then
	fail empty
fi

# A clean tree needs no new object: point the ref at HEAD itself. What a listing
# says of the snapshot goes into RiotBox's record now: its size, the commit HEAD
# was on, and the filters. Later the project could say anything.
size=clean base="${head_sha:-none}"
if [[ -n "${head_sha}" ]] && [[ "${tree}" == "$(git rev-parse "${head_sha}^{tree}")" ]]; then
	snapshot="${head_sha}" kind=head
else
	kind=made
	# git wants a name even for a commit nobody will publish.
	if ! git var GIT_COMMITTER_IDENT >/dev/null 2>&1; then
		export GIT_COMMITTER_NAME=riotbox-checkpoint GIT_COMMITTER_EMAIL=riotbox-checkpoint@localhost
	fi
	if ! git var GIT_AUTHOR_IDENT >/dev/null 2>&1; then
		export GIT_AUTHOR_NAME=riotbox-checkpoint GIT_AUTHOR_EMAIL=riotbox-checkpoint@localhost
	fi
	parent=()
	[[ -z "${head_sha}" ]] || parent=(-p "${head_sha}")
	{
		printf '%s\n' "${GB_SUBJECT:?}${unfiltered:+ (unfiltered: ${unfiltered})}"
		if [[ -s "${work}/raw" ]]; then
			printf '\n:(top)\n'
			cat -- "${work}/raw"
		fi
	} >"${work}/message"
	snapshot="$(git commit-tree "${tree}" "${parent[@]}" -F "${work}/message")" || fail step commit-tree
	size=initial
	[[ -z "${head_sha}" ]] || size="$(count_changes "${head_sha}" "${snapshot}")"
fi

if [[ "${GB_MODE}" == project ]]; then
	# The trailing "" is the expected old value: it requires the ref to NOT
	# already exist, so two launches in the same second cannot silently clobber
	# each other's snapshot (the timestamp has one-second resolution, and
	# refs/riotbox has no reflog history to recover a clobbered snapshot from).
	# --create-reflog gives the ref a reflog so any future update is recoverable.
	# Said first: when the launch is stopped in between, checkpoint.sh can still
	# put it on record.
	say sealed "${snapshot}" "${kind}" "${size}" "${base}" "${unfiltered}"
	if ! git update-ref --create-reflog "${GB_REF:?}" "${snapshot}" ""; then
		# A collision and an unwritable refs store need different actions.
		if git rev-parse --verify --quiet "${GB_REF}" >/dev/null; then fail exists; fi
		fail step update-ref
	fi
	# A safety net that reports success having written nothing is worse than one
	# that fails loudly.
	[[ "$(git rev-parse --verify "${GB_REF}^{tree}")" == "${tree}" ]] || fail mismatch
fi
say snapshot "${snapshot}" "${kind}" "${size}" "${base}" "${unfiltered}"

# ── The hand-over ────────────────────────────────────────────────────────────
if [[ "${GB_PACK:-}" == 1 ]]; then
	# For whoever waits: checkpoint.sh looks for this line.
	echo "riotbox: packing"
	say format "$(git rev-parse --show-object-format 2>/dev/null || echo sha1)"
	# In store mode the snapshots in the repository are another checkout's: a
	# linked worktree sees those of the main one, which can bear the same name
	# when both are launched together.
	git for-each-ref --format='%(objectname) %(refname)' refs/heads refs/tags refs/notes >"${GB_OUT}/refs" || fail handover
	printf '%s %s\n' "${snapshot}" "${GB_REF}" >>"${GB_OUT}/refs"
	if [[ "${GB_MODE}" == project ]]; then
		git for-each-ref --format='%(objectname) %(refname)' refs/riotbox/checkpoints >"${work}/snapshots" || fail handover
		unknown="$(awk -v this="${GB_REF}" -v out="${GB_OUT}/refs" '
			FILENAME == ARGV[1] { known[$1] = 1; next }
			$2 == this { next }
			$2 in known { print >>out; next }
			{ count++ }
			END { print count + 0 }
		' "${GB_IN}/snapshots" "${work}/snapshots")" || fail handover
		[[ "${unknown}" == 0 ]] || say unknown "${unknown}"
	fi
	git symbolic-ref -q HEAD >"${GB_OUT}/head"
	[[ ! -f "${GB_COMMON}/shallow" ]] || cp -- "${GB_COMMON}/shallow" "${GB_OUT}/shallow" || fail handover

	# What the store has need not be packed again. A tip the project lacks (an
	# old snapshot pruned here) cannot be excluded and would stop pack-objects.
	GIT_LIMIT="${READ_LIMIT}" git cat-file --batch-check='%(objectname)' <"${GB_IN}/tips" | awk 'NF == 1 { print "^" $1 }' >"${work}/exclude"
	# --thin --shallow makes git leave out what the trees of all those tips hold,
	# not only their history. Without it every launch would store each untracked
	# file again. The host completes the thin pack from the store.
	pack() { cat - "${work}/exclude" | GIT_LIMIT=0 git pack-objects -q --revs --thin --shallow --stdout --delta-base-offset >"${GB_OUT}/pack"; }
	if ! cut -d' ' -f1 "${GB_OUT}/refs" | sort -u | pack; then
		# One damaged branch must not cost the snapshot its backup. The host
		# finds out by itself which refs came without their objects.
		if ! pack <<<"${snapshot}"; then
			if [[ -n "$(git config --get-regexp '^(extensions\.partialclone|remote\..*\.promisor)$')" ]]; then
				fail handover partial
			fi
			fail handover
		fi
	fi
fi
rm -rf -- "${work}"
say 'done'
