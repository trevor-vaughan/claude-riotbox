#!/usr/bin/env bash
# Functions here return their verdict, so testing one in a condition is its
# use, and every one handles its own failures (SC2310). Output that cannot be
# read counts as empty, which is never read as success (SC2312).
# shellcheck disable=SC2310,SC2312
set -euo pipefail
# ─────────────────────────────────────────────────────────────────────────────
# checkpoint.sh — Create pre-session backup of all project git repos.
#
# Snapshots each project into refs/riotbox/checkpoints/<timestamp> and copies it
# to a local bare backup repo under $XDG_DATA_HOME/riotbox/backups/. The backup
# is outside the container mount tree so Claude cannot access or modify it.
#
# The project's .git was writable for every earlier session, so nothing here
# runs git on it, or writes to it, on the host. git runs in a container, the
# git box (scripts/lib/git-box.sh): scripts/lib/git-box-snapshot.sh makes the
# snapshot there and leaves refs and a pack in a directory. This script checks
# those as hostile input and puts them into the backup store, where git does
# run on the host. If no box can start there is no checkpoint, and that is said.
#
# A snapshot leaves the worktree, the index, HEAD and every branch exactly as
# the user left them: nothing is committed and nothing is tagged. A repository
# outside the project (a linked worktree's, a submodule's) is not written at all:
# its snapshot exists only in the store. A clone that borrows objects from
# another repository (--shared, --reference) gets no checkpoint, and a warning
# with the command that makes it independent.
#
# A directory that is not yet a git repo can be initialized on the spot (see
# RIOTBOX_GIT_INIT below), and one that merely sits inside another repo is
# never checkpointed through that repo without an interactive "yes" (see
# enclosing_repo_choice); an empty repo with no commits, and a bare repo with
# no worktree to snapshot, are both skipped gracefully. Every per-project
# failure warns and moves to the next project — a checkpoint problem must never
# take the launch down with it, so this script exits 0 even after warning.
#
# Required env: ROOT_DIR
# Optional env: CONTAINER_CMD, IMAGE_NAME (as bin/riotbox exports them)
# Optional env: RIOTBOX_PROJECTS (space-separated project paths; defaults to CWD)
#               RIOTBOX_CHECKPOINT (0=skip every project, with a warning that
#                                 QUIET does not suppress; anything else
#                                 checkpoints)
#               RIOTBOX_GIT_INIT (1=init non-git dirs, 0=never, unset=prompt on
#                                 an interactive terminal, default Yes)
#               RIOTBOX_CHECKPOINT_QUIET (1=suppress the large-untracked-set
#                                 warning, 0 or unset=warn, anything else is
#                                 an error; for CI and scripted runs. It does
#                                 NOT suppress the skipped-large-file report —
#                                 that one names data left unprotected.)
#               RIOTBOX_SNAPSHOT_MAX_MB (per-file size cap for UNTRACKED files;
#                                 default 10. Tracked files are never capped.)
# ─────────────────────────────────────────────────────────────────────────────

source "${ROOT_DIR}/scripts/mount-projects.sh"
# shellcheck source=scripts/lib/env-bool.sh
source "${ROOT_DIR}/scripts/lib/env-bool.sh"
# shellcheck source=scripts/lib/git-box.sh
source "${ROOT_DIR}/scripts/lib/git-box.sh"
# An invalid switch is refused before any project is touched. This is the one
# exit that is not 0: the caller's launch stops here, before the container.
# shellcheck disable=SC2310 # it has already said why it failed
env_bool_check RIOTBOX_CHECKPOINT_QUIET || exit 1
resolve_projects "${RIOTBOX_PROJECTS:-}"

# Only an exact 0 opts out, so a typo fails safe. Like the skipped-large-file
# report, this is not gated on RIOTBOX_CHECKPOINT_QUIET: it names projects the
# agent gets read-write with no undo.
if [[ "${RIOTBOX_CHECKPOINT:-}" = "0" ]]; then
	for dir in "${PROJECT_DIRS[@]}"; do
		echo "  WARNING: ${dir}: skipped (RIOTBOX_CHECKPOINT=0) — no checkpoint protection!" >&2
	done
	exit 0
fi

# git below runs only in the backup stores. The current directory is usually a
# project: it must not be found.
ROOT_DIR="$(realpath -- "${ROOT_DIR}")"
cd /

# How long one project's snapshot may take. It has to be enough to pack a huge
# repository for the first time; the user can also interrupt the launch.
_SNAPSHOT_LIMIT=1800

# With this many threads GIT_BOX_MEMORY is enough to unpack files as large as git
# still stores as differences (512 MB).
_INDEX_THREADS=4

# How long the refs besides this launch's snapshot may take in all, when they
# have to be looked at one by one. In seconds.
_REFS_LIMIT=300

# Decide whether to create a git repo in a directory that has none, so the
# project still gets checkpoint protection. Behaviour is driven by
# RIOTBOX_GIT_INIT to keep automation predictable:
#   1     → always create
#   0     → never create
#   unset → ask on an interactive terminal (default Yes). Non-interactive
#           callers (riotbox run, CI, tests) fall through to "no" so a repo is
#           never created in the user's directory without consent and the
#           launcher never blocks on a prompt that nobody can answer.
# Returns 0 if a repo was created, 1 otherwise.
maybe_init_git_repo() {
	local dir="$1"
	local create=false
	case "${RIOTBOX_GIT_INIT:-}" in
	1) create=true ;;
	0) create=false ;;
	*)
		if [[ -t 0 ]]; then
			local answer
			printf "  %s is not a git repository.\n" "${dir}" >&2
			printf "  Create one so your work can be checkpointed? [Y/n] " >&2
			read -r answer || answer=""
			[[ "${answer}" =~ ^[Nn] ]] || create=true
		fi
		;;
	esac

	if [[ "${create}" = true ]] && BOX_TOP="${dir}" && _new_box && git_box_init_repo "${dir}"; then
		echo "  [git-init] Created git repository in ${dir}"
		return 0
	fi
	return 1
}

# Decide what to checkpoint for a directory that has no repo of its own but
# sits inside one. git discovers the enclosing repo, so without asking the
# snapshot silently covered the whole parent worktree — and reported every
# sibling repo in it as an "embedded git repository". Follows the
# RIOTBOX_GIT_INIT contract of maybe_init_git_repo:
#   1     → create a repo in <dir>
#   0     → no repo
#   unset → ask on an interactive terminal (default: no repo); non-interactive
#           callers get no repo. Using the parent is only ever an explicit,
#           interactive choice.
# Prints "parent", "create" or "none". The prompt goes to stderr so the answer
# can be captured.
enclosing_repo_choice() {
	local dir="$1" top="$2" answer=""
	case "${RIOTBOX_GIT_INIT:-}" in
	1) answer=2 ;;
	0) ;;
	*)
		if [[ -t 0 ]]; then
			{
				printf "  %s is inside the git repository %s.\n" "${dir}" "${top}"
				printf "    1) Use %s for checkpoints\n" "${top}"
				printf "    2) Create a new git repository in %s\n" "${dir}"
				printf "    3) Do not use a git repository for this run\n"
				printf "  Choice [1/2/3] (default 3): "
			} >&2
			read -r answer || answer=""
		fi
		;;
	esac
	case "${answer}" in
	1) echo parent ;;
	2) echo create ;;
	*) echo none ;;
	esac
}

# _new_box — fresh box directories for the next project. Beside the stores,
# because a first pack is as large as the repository's history and /tmp can be
# small; elsewhere only when that directory cannot be made (which
# _prepare_store reports), and never inside the project at BOX_TOP.
_new_box() {
	local parent="${RIOTBOX_DATA_DIR}/backups"
	mkdir -p "${parent}" 2>/dev/null || :
	git_box_sweep "${parent}"
	if [[ ! -d "${parent}" || ! -w "${parent}" ]]; then
		if ! git_box_temp_parent; then
			echo "  WARNING: ${BOX_WHY}" >&2
			return 1
		fi
		parent="${GIT_BOX_TEMP}"
	fi
	if ! git_box_init "${parent}" || ! git_box_user_config; then
		echo "  WARNING: cannot prepare a git box (is ${parent} writable?)" >&2
		return 1
	fi
}

# Report a failed backup as loudly as the exposure deserves, then print the
# degraded success line. The local snapshot ref still exists — but it lives in
# the project directory that is about to be bind-mounted read-write, so a
# failed backup means there is no copy the agent cannot reach. The underlying
# error is reproduced verbatim and unindented: a full disk, an unwritable path
# and an incomplete history need different actions from the user, and only the
# tool's own wording distinguishes them.
_backup_failed() {
	local project_name="$1" ref="$2" backup_dir="$3" err="$4"
	{
		echo "  WARNING: ${project_name}: backup to ${backup_dir} FAILED:"
		printf '%s\n' "${err}"
		echo "           This session has NO protection outside the container mount tree."
		if [[ "${BOX_MODE}" == project ]]; then
			echo "           The snapshot ref lives in the project you are mounting read-write;"
			echo "           the agent can delete it."
		else
			echo "           The project holds no snapshot either: RiotBox does not write to a"
			echo "           repository that is outside the project, or not yours to write."
		fi
	} >&2
	if [[ "${BOX_MODE}" == project ]]; then
		echo "  checkpoint: ${project_name} → ${ref} (local only — backup failed)"
	else
		echo "  WARNING: ${project_name}: no checkpoint protection!" >&2
	fi
}

# Return 0 if the path is itself a bare git repository. In a bare repo (and
# only when the probed dir IS the git dir) `rev-parse --git-dir` answers ".",
# which makes the check local without any path canonicalisation.
_is_backup_repo() {
	local candidate="$1"
	[[ -d "${candidate}" ]] || return 1
	local git_dir
	git_dir="$(git_box_store_git "${candidate}" rev-parse --git-dir 2>/dev/null)" || return 1
	[[ "${git_dir}" == "." ]]
}

# _prepare_store <dir> <project-name>
#   Find the project's backup store. Sets STORE to its path, STORE_NEW to 1
#   when it has to be created, STORE_SNAPSHOTS to the names of the snapshots in
#   it, and STORE_ERR to why it cannot be used, for _backup_failed. Returns 0 always: a backup problem must not cost the
#   project its local snapshot.
_prepare_store() {
	local dir="$1" project_name="$2"
	local backup_root backup_key legacy_dir err
	STORE_ERR="" STORE_NEW="" STORE_SNAPSHOTS=""

	backup_root="${RIOTBOX_DATA_DIR}/backups"
	# Key on the canonical project path, not the basename: ~/work/a/web and
	# ~/work/b/web would otherwise share one backup, where the second project
	# force-overwrites the first's branches and collides with its snapshot ref
	# on every launch — so one of the two is never actually backed up. Same
	# path mangling as a single-project session key's readable prefix
	# (session_key in scripts/mount-projects.sh), without its hash.
	# shellcheck disable=SC2312  # printf into sed cannot fail for a non-empty path
	backup_key="$(printf '%s\n' "${dir}" | sed 's|/|-|g; s|^-||')"
	STORE="${backup_root}/${backup_key}.git"

	# 0700 on the backup root: a backup holds the full history plus every
	# untracked file the snapshot swept in. The managed excludes keep the
	# obvious secrets out, but only the ones they can name — a project's own
	# credential file under any other name is still in there. Sibling stores in
	# scripts/mount-projects.sh are 0700 for the same reason. Applied on every
	# run so stores created at the old 0755 are fixed.
	if ! STORE_ERR="$(mkdir -p "${backup_root}" 2>&1)"; then
		STORE="${backup_root}"
		return 0
	fi
	# A filesystem that refuses chmod outright (CIFS, exFAT, NFS with squash)
	# must not lose its backups over a permission bit, so this warns rather
	# than aborting — same handling as the chmod on the store itself below.
	if ! err="$(chmod 700 "${backup_root}" 2>&1)"; then
		echo "  WARNING: ${project_name}: could not restrict ${backup_root} to 0700:" >&2
		printf '%s\n' "${err}" >&2
	fi

	# Backups predating the path-keyed layout live under the bare basename.
	# Adopt one only when it provably belongs to THIS project — on a basename
	# collision the legacy backup is some other project's history, and moving
	# it would hand this project a stranger's data and orphan the real owner.
	legacy_dir="${backup_root}/${project_name}.git"
	if [[ "${legacy_dir}" != "${STORE}" ]] && ! _is_backup_repo "${STORE}" &&
		_is_backup_repo "${legacy_dir}" &&
		[[ "$(git_box_store_git "${legacy_dir}" config --get remote.origin.url 2>/dev/null || true)" == "${dir}" ]]; then
		if err="$(mv "${legacy_dir}" "${STORE}" 2>&1)"; then
			echo "  checkpoint: ${project_name}: migrated backup ${legacy_dir} → ${STORE}"
			# A rename preserves what the old store IS. Only versions that
			# predate the path-keyed layout ever wrote to the legacy path, and
			# those cloned it with a plain `git clone --bare`: on one
			# filesystem that hardlinks the loose objects, so the "isolated"
			# store shares inodes with a .git the agent is handed read-write
			# and a write inside <project>/.git/objects corrupts the backup in
			# place. Nothing below rebuilds a store that already exists. Said
			# here because this line is the one moment the user is looking at
			# that store; docs/usage/safety.md and THREAT_MODEL carry the
			# standing note.
			echo "  WARNING: ${project_name}: that store predates --no-hardlinks, so its objects may" >&2
			echo "           still be hardlinked to ${dir}/.git and it is NOT isolated from it." >&2
			echo "           Force a fresh store — see \"Upgrading from checkpoint tags\" in the" >&2
			echo "           https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/safety.md" >&2
			echo "           for the four steps that keep the old snapshots." >&2
		else
			echo "  WARNING: ${project_name}: could not migrate legacy backup ${legacy_dir}:" >&2
			printf '%s\n' "${err}" >&2
		fi
	fi

	if ! _is_backup_repo "${STORE}"; then
		if [[ ! -e "${STORE}" ]]; then
			STORE_NEW=1
			return 0
		fi
		# Why the probe said no decides what to tell the user, and getting
		# it wrong is destructive: an unreadable store is still a store,
		# holding every historical snapshot. LC_ALL=C keeps the match
		# stable on a host with translated git catalogs.
		local probe_err
		probe_err="$(LC_ALL=C git_box_store_git "${STORE}" rev-parse --git-dir 2>&1 >/dev/null || true)"
		if [[ -n "${probe_err}" ]] && [[ "${probe_err}" != *"not a git repository"* ]]; then
			# git found something it could not read — wrong owner, wrong
			# mode, safe.directory, failing disk. Deleting it to "fix" a
			# permission problem would throw away the only off-mount copy.
			STORE_ERR="${probe_err}
${STORE} exists but could not be read as a git repository.
Check its ownership and permissions. Do NOT delete it — if it is a real
backup store it holds every snapshot from every earlier session."
			return 0
		fi
		# git looked and found no repository: a leftover non-repo path.
		STORE_ERR="${STORE} exists but is not a git repository, so it cannot receive the backup.
Remove or rename that path, then relaunch to rebuild the backup from scratch."
		return 0
	fi

	# The store is readable — now make sure it is OURS before writing to it.
	# The key mangling is the one session_key's readable prefix uses, and with no
	# hash after it, it is not injective: any '-' in a path component aliases with '/', so
	# ~/a-b/c and ~/a/b-c key alike, and hyphenated directories are common.
	# Writing into the wrong store would overwrite another project's branches
	# silently. The origin URL is the store's own record of who it belongs to,
	# so it also catches any future drift in the key scheme.
	local store_origin
	store_origin="$(git_box_store_git "${STORE}" config --get remote.origin.url 2>/dev/null || true)"
	if [[ "${store_origin}" != "${dir}" ]]; then
		STORE_ERR="${STORE} already holds the backup for a different project.
  the store belongs to: ${store_origin:-<unknown: no origin recorded>}
  this project is:      ${dir}
Both project paths map to the same backup key, so backing up here would
overwrite the other project's history. Rename one of the two directories
so their paths no longer differ only by a '-' where the other has a '/',
then relaunch. Do NOT delete the store — it is the other project's backup."
		return 0
	fi

	if ! err="$(chmod 700 "${STORE}" 2>&1)"; then
		echo "  WARNING: ${project_name}: could not restrict ${STORE} to 0700:" >&2
		printf '%s\n' "${err}" >&2
	fi

	# git opens a store whose refs it cannot read, too.
	if ! STORE_SNAPSHOTS="$(git_box_store_git "${STORE}" for-each-ref --format='%(refname)' refs/riotbox/checkpoints 2>"${GIT_BOX_BASE}/err")"; then
		STORE_ERR="$(head -c 65536 -- "${GIT_BOX_BASE}/err")
The snapshots in ${STORE} could not be listed. Check the disk and the
permissions, and see what 'git fsck' says there. Do NOT delete it: it holds
the snapshots from earlier sessions."
	fi
}

# _create_store <dir> <object-format>
#   Create STORE; GIT_BOX_OUT/head names its branch. Built beside its place and
#   renamed, so an interrupted launch leaves no half-made store. Prints the
#   error on failure. The store receives packs of its own and never a hardlink
#   or an alternates file, either of which would leave the backup depending on
#   files the agent can write.
_create_store() {
	local dir="$1" format="$2" head staging lock
	staging="$(mktemp -d "${RIOTBOX_DATA_DIR}/backups/.new.XXXXXX" 2>&1)" || {
		printf '%s\n' "${staging}"
		return 1
	}
	# Until the caller's subshell ends.
	git_box_lock_dir lock "${staging}"
	# Making and pointing HEAD runs the reference-transaction hook too, and the
	# store has no setting of its own against a global one yet.
	if ! git -C "${staging}" -c core.hooksPath=/dev/null init -q --bare --template= --object-format="${format}" 2>&1 ||
		! git_box_store_git "${staging}" config remote.origin.url "${dir}" 2>&1; then
		rm -rf -- "${staging}"
		return 1
	fi
	# Only a convenience for `git log` in the store: main stays when the
	# project's branch has no usable name.
	head="$(git_box_output head 1024 && head -n 1 -- "${GIT_BOX_OUT}/head")" || head=""
	if [[ "${head}" == refs/heads/* ]] && git check-ref-format "${head}"; then
		git_box_store_git "${staging}" -c core.hooksPath=/dev/null symbolic-ref HEAD "${head}" 2>&1 || :
	fi
	if ! mv -T -- "${staging}" "${STORE}" 2>&1; then
		rm -rf -- "${staging}"
		# A concurrent launch may have created it already; that store is just
		# as good.
		_is_backup_repo "${STORE}"
	fi
}

# _limited <seconds> <command...>
#   git_box_limited for the store's git, which can take minutes. --foreground
#   leaves it in the terminal's process group, so that a Ctrl-C ends it. It
#   limits the command alone, and none of these starts another. With no seconds
#   left the time is out: to timeout, 0 means no limit.
_limited() {
	[[ "$1" -gt 0 ]] || return 124
	git_box_limited --foreground "$@"
}

# _closed <seconds> <object-id>... — does the store hold everything these reach?
# The check `git fetch` makes before it moves a ref. Uses the shallow list
# _store_shallow worked out.
_closed() {
	local limit="$1"
	local -a shallow=()
	shift
	[[ ! -s "${GIT_BOX_BASE}/shallow" ]] || shallow=(--shallow-file "${GIT_BOX_BASE}/shallow")
	printf '%s\n' "$@" | _limited "${limit}" git "${shallow[@]}" --git-dir="${STORE}" rev-list --objects --quiet --stdin --not --all
}

# _store_shallow <hex-length>
#   Work out the store's new shallow list, in ${GIT_BOX_BASE}/shallow: of the
#   commits it lists now and those the project lists, the ones the store has
#   without all their parents. A line for any other commit would cut off
#   history the store does hold, and git would delete it in time.
#   A line the store has goes only when all that the commit reaches is there.
#   That its parents are proves little: the project can hand over those and keep
#   the rest back. Then no snapshot of the store would be whole any more.
#   An agent can write a commit with any number of parents, so each step here is
#   one process for all of them. Fails when one does.
_store_shallow() {
	local length="$1" new="${GIT_BOX_BASE}/shallow"
	local -a lists=()
	: >"${new}"
	: >"${new}.old"
	if [[ -f "${STORE}/shallow" ]]; then
		cp -- "${STORE}/shallow" "${new}.old" || return 1
		lists+=("${new}.old")
	fi
	if git_box_output shallow 1048576; then lists+=("${GIT_BOX_OUT}/shallow"); fi
	[[ ${#lists[@]} -gt 0 ]] || return 0
	(
		set -o pipefail
		LC_ALL=C awk -v n="${length}" 'length($0) == n && !/[^0-9a-f]/' "${lists[@]}" | sort -u |
			_limited 300 git --git-dir="${STORE}" cat-file --batch-check='%(objectname) %(objecttype)' |
			sed -n 's/ commit$//p' >"${new}.commits" || exit 1
		# "<commit> <parent>...", with the parents that the commit itself names.
		_limited 300 git --shallow-file "" --git-dir="${STORE}" \
			rev-list --no-walk=unsorted --parents --stdin <"${new}.commits" >"${new}.parents" || exit 1
		awk '{ for (i = 2; i <= NF; i++) if (!seen[$i]++) print $i }' "${new}.parents" |
			_limited 300 git --git-dir="${STORE}" cat-file --batch-check='%(objectname)' |
			awk '$2 == "missing" { print $1 }' >"${new}.missing" || exit 1
		awk '
			FILENAME == ARGV[1] { missing[$1] = 1; next }
			{ for (i = 2; i <= NF; i++) if ($i in missing) { print $1; next } }
		' "${new}.missing" "${new}.parents" >"${new}"
		# Of the store's own lines, those that would go.
		awk 'FILENAME == ARGV[1] { stays[$1] = 1; next } FILENAME == ARGV[2] { old[$1] = 1; next } ($1 in old) && !($1 in stays)' \
			"${new}" "${new}.old" "${new}.commits" >"${new}.gone" || exit 1
		if [[ -s "${new}.gone" ]] &&
			! _limited 300 git --shallow-file "${new}" --git-dir="${STORE}" rev-list --objects --quiet --stdin <"${new}.gone" 2>/dev/null; then
			cat -- "${new}.gone" >>"${new}"
		fi
	)
}

# _import <ref>
#   Put what the box handed over into STORE. Nothing in GIT_BOX_OUT is trusted:
#   an agent's program may have run in the box. Sets
#     IMPORT          full, partial (this launch's snapshot landed, others did
#                     not) or failed
#     IMPORT_ERR      what went wrong, for the user
#     IMPORT_REWRITTEN  a line for each ref that was replaced, not extended
#     IMPORT_DIVERGED 1 when a stored snapshot differs from the project's
#   Of the snapshots, only this launch's and those RiotBox knows it made
#   (_known_snapshots) are taken: a name the agent planted would count as one
#   when backup-prune keeps the newest N.
_import() {
	local ref="$1" format length snapshot count err
	local plan="${GIT_BOX_BASE}/plan"
	IMPORT=failed IMPORT_ERR="" IMPORT_REWRITTEN="" IMPORT_DIVERGED="" IMPORT_REJECTED=0

	format="$(git_box_store_git "${STORE}" rev-parse --show-object-format 2>/dev/null)" || format=sha1
	length=40
	[[ "${format}" != sha256 ]] || length=64
	if [[ "${format}" != "${BOX_FORMAT}" ]]; then
		IMPORT_ERR="the store uses ${format} object names, but the project now uses ${BOX_FORMAT}.
Move ${STORE} away to start a new one; it holds the earlier snapshots."
		return 0
	fi

	# The rules of git check-ref-format, for every name at once; update-ref
	# checks each name it writes again. One bad line and the list is not git's.
	if ! git_box_output refs 67108864 ||
		! git_box_store_git "${STORE}" for-each-ref --format='%(objectname) %(refname)' >"${GIT_BOX_BASE}/have" ||
		! LC_ALL=C awk -v n="${length}" -v this="${ref}" '
			# Not FNR == NR: a new store has no refs, so its file is empty.
			FILENAME == ARGV[1] { have[$2] = $1; next }
			FILENAME == ARGV[2] { made[$2] = $1; next }
			{
				oid = $1; name = substr($0, length(oid) + 2)
				if (length(oid) != n || oid ~ /[^0-9a-f]/ || substr($0, n + 1, 1) != " ") bad = 1
				if (name !~ /^refs\/(heads|tags|notes|riotbox\/checkpoints)\/./) bad = 1
				if (name ~ /[\001-\040\177~^:?*[\\]/ || name ~ /\.\./ || name ~ /@\{/ || name ~ /\/\./) bad = 1
				if (name ~ /\/\// || name ~ /[\/.]$/ || name ~ /\.lock(\/|$)/ || name in seen) bad = 1
				if (bad) exit 1
				seen[name] = 1
				if (name == this) { print "this", "-", oid, name; next }
				if (name ~ /^refs\/riotbox\//) {
					if (name in have) { if (have[name] != oid) print "diverged", have[name], oid, name }
					else if (made[name] == oid) print "create", "-", oid, name
					else print "unknown", "-", oid, name
				}
				else if (!(name in have)) print "create", "-", oid, name
				else if (have[name] != oid) print "move", have[name], oid, name
			}
			END { exit bad || !(this in seen) }
		' "${GIT_BOX_BASE}/have" "${GIT_BOX_BASE}/made" "${GIT_BOX_OUT}/refs" >"${plan}"; then
		IMPORT_ERR="the git box returned no usable list of refs."
		return 0
	fi
	snapshot="$(awk '$1 == "this" { print $3 }' "${plan}")"

	if ! git_box_output pack 9223372036854775807; then
		IMPORT_ERR="the git box returned no pack."
		return 0
	fi
	# Bytes 8 to 11 of a pack are its object count.
	# shellcheck disable=SC2312  # a short file gives an empty count, which index-pack then refuses
	count="$(od -An -tx1 -j8 -N4 -- "${GIT_BOX_OUT}/pack" | tr -d ' \n')"
	if [[ "${count}" != 00000000 ]]; then
		_index_pack || return 0
	fi

	if ! err="$(_store_shallow "${length}" 2>&1)"; then
		IMPORT_ERR="git could not tell where the project's history is cut off.
${err}"
	elif ! err="$(_closed "${_SNAPSHOT_LIMIT}" "${snapshot}" 2>&1)" ||
		[[ "$(git --git-dir="${STORE}" cat-file -t "${snapshot}" 2>/dev/null)" != commit ]]; then
		IMPORT_ERR="the snapshot came without some of its objects.
${err}"
	elif ! err="$(trap '' HUP INT TERM && _install_shallow 2>&1)"; then
		IMPORT_ERR="${err}"
	elif ! err="$(printf 'create %s\0%s\0' "${ref}" "${snapshot}" | git --git-dir="${STORE}" update-ref --stdin -z 2>&1)"; then
		IMPORT_ERR="${err}"
		if git --git-dir="${STORE}" show-ref --verify --quiet "${ref}"; then IMPORT=exists; fi
	else
		IMPORT=full
		_import_others "${plan}"
	fi
	if [[ -n "${_KEEP}" ]]; then
		rm -f -- "${_KEEP}"
		exec {_KEEP_LOCK}<&-
	fi
	_KEEP=""
	git_box_store_sweep "${STORE}"
	# What receive-pack does after a push. Every launch adds a pack.
	# It can go on in the background, so its limits are ones it inherits.
	(
		ulimit -d "${GIT_BOX_MEMORY}" -t 21600 2>/dev/null || :
		git_box_store_git "${STORE}" -c pack.windowMemory=256m gc --auto --quiet >/dev/null 2>&1
	) || :
}

# _index_pack — for _import, whose variables it uses: have git check the pack
# object by object and put it into STORE. Sets _KEEP to the file that keeps it
# there until the refs are written, or fails with IMPORT_ERR. It is built in
# GIT_BOX_BASE, so a failure leaves nothing behind.
_index_pack() {
	local new="${GIT_BOX_BASE}/objects" limit keep rc=0 suffix
	# Five minutes, and a second for each 100 KB: an honest pack takes a
	# fraction of that.
	limit=$((300 + $(stat -c %s -- "${GIT_BOX_OUT}/pack") / 100000))
	[[ "${limit}" -le "${_SNAPSHOT_LIMIT}" ]] || limit="${_SNAPSHOT_LIMIT}"
	mkdir -p "${new}/pack" "${new}/info"
	printf '%s\n' "${STORE}/objects" >"${new}/info/alternates"
	keep="$(
		GIT_OBJECT_DIRECTORY="${new}" _limited "${limit}" git --git-dir="${STORE}" index-pack \
			--threads="${_INDEX_THREADS}" --stdin --fix-thin --keep=riotbox <"${GIT_BOX_OUT}/pack" 2>"${GIT_BOX_BASE}/err"
	)" || rc=$?
	if [[ "${rc}" -ne 0 ]]; then
		IMPORT_ERR="$(head -c 65536 -- "${GIT_BOX_BASE}/err")"
		if [[ "${rc}" -eq 124 || "${rc}" -eq 137 ]]; then
			IMPORT_ERR="checking the project's objects took over ${limit} seconds and was stopped.
An object that unpacks to a huge size can cause this. See what the session committed:
a small .git with enormous files in it is suspicious."
		elif [[ "${IMPORT_ERR}" == *"ut of memory"* ]]; then
			IMPORT_ERR+="
Checking the project's objects may use $((GIT_BOX_MEMORY / 1024)) MB of memory, half of what this
machine has. An object that unpacks to a huge size can cause this."
		fi
		return 1
	fi
	keep="${keep#*$'\t'}"
	# .keep first: until the refs are written the objects are unreachable, and
	# a concurrent backup-prune runs gc --prune=now. .idx last: with it git
	# starts to use the pack. A Ctrl-C takes effect after the last of them: git
	# never removes a pack without its .idx.
	_KEEP="${STORE}/objects/pack/pack-${keep}.keep"
	# The lock tells git_box_store_sweep that this import is not a dead one. It
	# is on the file, so it moves along. Where locks do not work, a sweep gets
	# none either and removes nothing.
	exec {_KEEP_LOCK}<"${new}/pack/pack-${keep}.keep"
	flock --shared "${_KEEP_LOCK}" 2>/dev/null || :
	if ! IMPORT_ERR="$(
		trap '' HUP INT TERM
		for suffix in keep pack rev idx; do
			[[ -e "${new}/pack/pack-${keep}.${suffix}" ]] || continue
			mv -f -- "${new}/pack/pack-${keep}.${suffix}" "${STORE}/objects/pack/" 2>&1 || exit 1
		done
	)"; then
		git_box_drop_pack "${_KEEP}"
		exec {_KEEP_LOCK}<&-
		_KEEP=""
		return 1
	fi
}

# _install_shallow — make ${GIT_BOX_BASE}/shallow the store's, as git does. Not
# when another launch has changed the store's since _store_shallow read it: its
# snapshot may need the line that would be lost. Run it with signals ignored: a
# lock left behind blocks every later backup.
_install_shallow() {
	local new="${GIT_BOX_BASE}/shallow" lock="${STORE}/shallow.lock"
	if [[ ! -s "${new}" && ! -e "${STORE}/shallow" ]] || cmp -s -- "${new}" "${STORE}/shallow"; then
		return 0
	fi
	# Only a lock of our own is removed when the write fails.
	if ! (
		set -o noclobber
		exec >"${lock}" || exit 1
		cat -- "${new}" || { rm -f -- "${lock}" && exit 1; }
	); then
		[[ ! -e "${lock}" ]] || echo "Another launch is writing that file, or was killed while it did. If no launch is
running, remove it, then relaunch:
  rm $(git_box_word "${lock}")"
		return 1
	fi
	if ! cmp -s -- "${new}.old" <(cat -- "${STORE}/shallow" 2>/dev/null); then
		rm -f -- "${lock}"
		echo "another launch changed where the store's history is cut off; relaunch"
		return 1
	fi
	if [[ -s "${new}" ]]; then
		mv -f -- "${lock}" "${STORE}/shallow"
	else
		rm -f -- "${STORE}/shallow" "${lock}"
	fi
}

# _import_others <plan> — write every ref but this launch's snapshot. A ref the
# store refuses is reported and does not stop the others.
_import_others() {
	local plan="$1" kind old new name err together="" checks=0 left rc
	local -a kinds=() olds=() news=() names=()
	while read -r kind old new name; do
		case "${kind}" in
		diverged)
			IMPORT_DIVERGED=1
			_import_reject "${name}" "the store holds a different snapshot"
			;;
		unknown) _import_reject "${name}" "not the snapshot RiotBox made under this name" ;;
		create | move)
			kinds+=("${kind}") olds+=("${old}") news+=("${new}") names+=("${name}")
			;;
		*) ;;
		esac
	done <"${plan}"
	[[ ${#names[@]} -gt 0 ]] || return 0

	# All together first: one process for a repository's thousands of tags.
	local i zero="${news[0]//?/0}"
	if _closed "${_SNAPSHOT_LIMIT}" "${news[@]}" 2>/dev/null &&
		for i in "${!names[@]}"; do
			printf 'update %s\0%s\0%s\0' "${names[i]}" "${news[i]}" "${olds[i]/#-/${zero}}"
		done | git --git-dir="${STORE}" update-ref --stdin -z 2>/dev/null; then
		together=1
	fi
	left=$((SECONDS + _REFS_LIMIT))
	for i in "${!names[@]}"; do
		# One by one takes a process or more each, which may walk a long history,
		# and an agent can make any number of refs.
		checks=$((checks + 1))
		if [[ -z "${together}" && ("${checks}" -gt 1000 || "${SECONDS}" -ge "${left}") ]]; then
			_import_reject "${names[i]}" "not tried: too many refs, and some are damaged"
			continue
		fi
		if [[ -z "${together}" ]]; then
			rc=0
			_closed "$((left - SECONDS))" "${news[i]}" 2>/dev/null || rc=$?
			if [[ "${rc}" -eq 124 || "${rc}" -eq 137 ]]; then
				_import_reject "${names[i]}" "not tried: checking the refs took too long"
				continue
			elif [[ "${rc}" -ne 0 ]]; then
				_import_reject "${names[i]}" "the project lacks some of its objects"
				continue
			fi
			if ! err="$(printf 'update %s\0%s\0%s\0' "${names[i]}" "${news[i]}" "${olds[i]/#-/${zero}}" |
				LC_ALL=C git --git-dir="${STORE}" update-ref --stdin -z 2>&1)"; then
				_import_reject "${names[i]}" "${err}"
				continue
			fi
		fi
		[[ "${kinds[i]}" == move && "${checks}" -le 1000 && "${SECONDS}" -lt "${left}" ]] || continue
		# The only notice the user gets that a backed-up ref was replaced
		# rather than extended. A tag never extends.
		if [[ "${names[i]}" == refs/tags/* ]] ||
			! _limited "$((left - SECONDS))" git --git-dir="${STORE}" merge-base --is-ancestor "${olds[i]}" "${news[i]}" 2>/dev/null; then
			name="${names[i]#refs/*/}"
			IMPORT_REWRITTEN+="+ ${olds[i]:0:7}...${news[i]:0:7} ${name} -> ${name} (forced update)"$'\n'
		fi
	done
}

# _import_reject <name> <why>
_import_reject() {
	IMPORT=partial
	IMPORT_REJECTED=$((IMPORT_REJECTED + 1))
	if [[ "${IMPORT_REJECTED}" -le 50 ]]; then
		IMPORT_ERR+="${IMPORT_ERR:+$'\n'} ! [rejected] $1 ($2)"
	elif [[ "${IMPORT_REJECTED}" -eq 51 ]]; then
		IMPORT_ERR+=$'\n'" ! and more"
	fi
}

# _backup_project <dir> <project-name> <ref>
#   Import the box's output into the store and say how it went.
_backup_project() {
	local dir="$1" project_name="$2" ref="$3" err line

	if [[ -z "${STORE_ERR}" && -n "${STORE_NEW}" ]]; then
		echo "  checkpoint: ${project_name}: creating backup at ${STORE}"
		# A Ctrl-C takes effect after it, or what it builds would be left.
		STORE_ERR="$(trap '' HUP INT TERM && _create_store "${dir}" "${BOX_FORMAT}")" && STORE_ERR=""
		if [[ -z "${STORE_ERR}" ]]; then _prepare_store "${dir}" "${project_name}"; fi
	fi
	if [[ -n "${STORE_ERR}" ]]; then
		_backup_failed "${project_name}" "${ref}" "${STORE}" "${STORE_ERR}"
		return 0
	fi

	# A global core.hooksPath is inherited by the store, so an org-wide
	# reference-transaction hook could refuse every backup. Point the store at
	# a directory that holds no hooks (git treats a missing hooks directory as
	# "no hooks"). Re-applied every run so stores created before this existed
	# are covered too.
	if ! err="$(git_box_store_git "${STORE}" config core.hooksPath "${STORE}/no-hooks" 2>&1)"; then
		echo "  WARNING: ${project_name}: could not neutralise hooks on ${STORE}:" >&2
		printf '%s\n' "${err}" >&2
	fi

	_import "${ref}"
	# Ref names in these come from the project.
	IMPORT_ERR="$(printf '%s\n' "${IMPORT_ERR}" | terminal_clean text | git_box_real_paths)"
	while IFS= read -r line; do
		[[ -z "${line}" ]] || echo "  checkpoint: ${project_name}: backup branch rewritten — $(git_box_clean "${line}")"
	done <<<"${IMPORT_REWRITTEN}"

	case "${IMPORT}" in
	full)
		# Name the tool. No git command lists this ref by name, so a user who
		# reads this line and later wants the snapshot back has nowhere else
		# to learn where to look. Outside the parenthesis, which stays the
		# status token the other outcomes vary.
		echo "  checkpoint: ${project_name} → ${ref} (backed up) — list with: riotbox checkpoints"
		;;
	partial)
		# This launch's snapshot is safe. Reporting "no protection" over an
		# older ref, on every launch, would train the user to ignore the
		# warning that matters.
		{
			echo "  WARNING: ${project_name}: this launch's snapshot IS backed up, but some refs were rejected:"
			printf '%s\n' "${IMPORT_ERR}"
			echo "           This repeats every launch until you resolve it."
			if [[ -n "${IMPORT_DIVERGED}" ]]; then
				echo "           The store holds a different snapshot of the same name: an EARLIER"
				echo "           launch's snapshot ref was rewritten in the project. The stored one"
				echo "           is pristine. Either restore the project's from it:"
				echo "             git ${_NO_REF_HOOKS} -C $(git_box_word "${dir}") update-ref <ref> \"\$(git -C $(git_box_word "${STORE}") rev-parse <ref>)\""
				echo "           or drop the project's, which the backup still holds:"
				echo "             git ${_NO_REF_HOOKS} -C $(git_box_word "${dir}") update-ref -d <ref>"
			fi
		} >&2
		echo "  checkpoint: ${project_name} → ${ref} (backed up; other refs rejected)"
		;;
	exists)
		_already_exists "${project_name}"
		return 0
		;;
	*)
		_backup_failed "${project_name}" "${ref}" "${STORE}" "${IMPORT_ERR}"
		return 0
		;;
	esac
	if [[ "${BOX_MODE}" != project ]]; then
		echo "    The project itself holds no copy: its repository is outside it, or not"
		echo "    yours to write. The snapshot is in ${STORE}"
	fi
}

# _already_exists <project-name> — two launches in one second share a name.
_already_exists() {
	echo "  WARNING: $1: a checkpoint for ${timestamp} already exists — no checkpoint protection!" >&2
	echo "           Another riotbox launch started in the same second." >&2
	echo "           This launch is continuing WITHOUT a checkpoint for this project — Ctrl-C now and relaunch if you want one." >&2
}

# _box_failed <dir> <project-name> <kind> [<detail>]
#   Say why the box made no snapshot. The sentences are ours; the box only
#   picks one.
_box_failed() {
	local dir="$1" name="$2" kind="$3"
	case "${kind}" in
	empty) echo "  ${name}: empty git repo (no commits yet) — nothing to checkpoint." ;;
	bare) echo "  WARNING: ${dir} is a bare git repo (no worktree) — no checkpoint protection!" >&2 ;;
	exists) _already_exists "${name}" ;;
	list) echo "  WARNING: ${name}: cannot list untracked files (corrupt index?) — no checkpoint protection!" >&2 ;;
	mismatch) echo "  WARNING: ${name}: snapshot ref does not match the tree just written — no checkpoint protection!" >&2 ;;
	step) echo "  WARNING: ${name}: snapshot failed at $(git_box_clean "${4:-}") — no checkpoint protection!" >&2 ;;
	*) echo "  WARNING: ${name}: $(git_box_failure "${kind}" "${4:-}") — no checkpoint protection!" >&2 ;;
	esac
}

# _box_message <kind> [field...] — one message, for _box_messages, whose
# variables it uses.
_box_message() {
	local human
	# A box that lies must not keep the launch busy: each of these costs a
	# process or more.
	case "$1" in
	skipped | submodule | outside | unfiltered | exclude | unstorable)
		told=$((told + 1))
		if [[ "${told}" -gt 1000 ]]; then
			untold=$((untold + 1))
			return 0
		fi
		;;
	*) ;;
	esac
	case "$1" in
	done) BOX_DONE=1 ;;
	snapshot)
		BOX_SNAPSHOT=1
		[[ ! "${2:-}" =~ ^[0-9a-f]{40,64}$ ]] || BOX_SNAPSHOT="$2"
		BOX_SNAPSHOT_IS=("${@:3:4}")
		;;
	unknown) [[ ! "${2:-}" =~ ^[0-9]{1,9}$ ]] || unknown=$((10#$2)) ;;
	fail) BOX_FAILED=("${@:2:2}") ;;
	format) [[ "${2:-}" != sha256 ]] || BOX_FORMAT=sha256 ;;
	untracked) untracked=("${@:2:2}") ;;
	skipped)
		[[ "${2:-}" =~ ^[0-9]{1,18}$ ]] || return 0
		# MB below a gigabyte, one decimal above it: a 1.4 GB core dump
		# reading as "1434 MB" makes the number harder to act on.
		human="$(awk -v b="$2" 'BEGIN {
			if (b >= 1073741824) printf "%.1f GB", b / 1073741824
			else printf "%.0f MB", b / 1048576
		}')"
		skipped+=("$(printf '             %-24s (%s)' "$(git_box_clean "${3:-}")" "${human}")")
		;;
	submodule)
		echo "  WARNING: ${project_name}: cannot read submodule $(git_box_clean "${2:-}"); the snapshot records the commit the index names." >&2
		;;
	outside)
		# A file that is not there is not in use by the user's git either.
		git_box_exists "${3:-}" || return 0
		case "${2:-}" in
		include) human="includes" ;;
		ignore) human="names the ignore file" ;;
		attributes) human="names the attributes file" ;;
		*) return 0 ;;
		esac
		echo "  WARNING: ${project_name}: the project's git config ${human} $(git_box_clean "$3"), which is outside the project. The snapshot does not apply it." >&2
		;;
	unstorable)
		echo "  WARNING: ${project_name}: $(git_box_clean "${2:-}") is tracked, but is a FIFO, a socket or a device now. The snapshot records it as deleted." >&2
		;;
	unfiltered) unfiltered+=("$(printf '             %-24s (%s)' "$(git_box_clean "${3:-}")" "$(git_box_clean "${2:-}")")") ;;
	exclude)
		human="$(git_box_clean "${3:-}")"
		case "${2:-}" in
		mkdir) echo "  WARNING: cannot create ${human} — skipping managed excludes" >&2 ;;
		malformed) echo "  WARNING: ${human} has a malformed managed block (duplicate or unclosed markers) — skipping managed excludes" >&2 ;;
		*) echo "  WARNING: cannot write ${human} — skipping managed excludes" >&2 ;;
		esac
		;;
	*) ;;
	esac
}

# What the update-ref commands printed for the user get, since an agent may have
# left a hook that they run. The second turns off hooks that the config defines,
# from git 2.55 on. git 2.54 has those hooks, but no way to turn off all.
_NO_REF_HOOKS="-c core.hooksPath=/dev/null -c hook.reference-transaction.enabled=false"

# _box_messages <dir> <project-name> <max-mb>
#   Turn the box's messages into sentences. Sets BOX_FORMAT, BOX_SNAPSHOT (its
#   object ID when it made one), BOX_SNAPSHOT_IS (what _record_snapshot takes),
#   BOX_FAILED (kind and detail when not) and BOX_DONE.
_box_messages() {
	local dir="$1" project_name="$2" max_mb="$3" files bytes megabytes told=0 untold=0 unknown=0
	local -a skipped=() untracked=() unfiltered=()
	BOX_FORMAT=sha1 BOX_SNAPSHOT="" BOX_SNAPSHOT_IS=() BOX_FAILED=() BOX_DONE=""
	git_box_records _box_message || BOX_DONE=""
	if [[ "${unknown}" -gt 0 && -z "${_RECORD_UNREADABLE}" ]]; then
		{
			echo "  NOTE: ${project_name}: ${unknown} snapshot(s) in the project are not in the backup, and RiotBox has no"
			echo "        record that it made them. They were not copied there. List them with"
			echo "        'riotbox checkpoints'. To drop one that you do not want:"
			echo "          git ${_NO_REF_HOOKS} -C $(git_box_word "${dir}") update-ref -d refs/riotbox/checkpoints/<name>"
		} >&2
	fi
	# Not gated on RIOTBOX_CHECKPOINT_QUIET: a filter can be there to keep a
	# secret out of git.
	if [[ "${#unfiltered[@]}" -gt 0 ]]; then
		{
			echo "  WARNING: ${project_name}: ${#unfiltered[@]} new or possibly changed file(s) go through a git filter that RiotBox"
			echo "           does not run:"
			printf '%s\n' "${unfiltered[@]:0:10}"
			[[ "${#unfiltered[@]}" -le 10 ]] || echo "             and $((${#unfiltered[@]} - 10)) more"
			echo "           The snapshot and the backup hold them as they are on disk: UNENCRYPTED, if the"
			echo "           filter encrypts. 'riotbox checkpoints' prints how to restore them. If they did not"
			echo "           change, 'git status' takes note of that, and the next snapshot stores them filtered."
		} >&2
	fi
	[[ "${untold}" -eq 0 ]] || echo "  WARNING: ${project_name}: ${untold} more files or submodules had a problem like those named here." >&2

	# Warn if the snapshot sweeps in a large untracked set (e.g. a
	# .test-output/ tree that should have been gitignored). Without this,
	# multi-hundred-MB snapshots reach the backup on every run and it balloons
	# silently. Threshold tuned to "noticeable but not nagging": anything over
	# 100 files OR 50 MB triggers the warning.
	# RIOTBOX_CHECKPOINT_QUIET=1 silences (CI, scripted runs).
	if [[ "${RIOTBOX_CHECKPOINT_QUIET:-}" != 1 ]] &&
		[[ "${untracked[0]:-}" =~ ^[0-9]{1,18}$ && "${untracked[1]:-}" =~ ^[0-9]{1,18}$ ]]; then
		# Without the base a leading zero would mean octal.
		files=$((10#${untracked[0]})) bytes=$((10#${untracked[1]}))
		megabytes=$(((bytes + 1048575) / 1048576))
		if [[ "${files}" -gt 100 ]] || [[ "${megabytes}" -gt 50 ]]; then
			echo "  WARNING: checkpoint will bundle ${files} untracked file(s), ~${megabytes} MB, into ${project_name}." >&2
			echo "           Add patterns to .gitignore if these shouldn't be in the snapshot." >&2
			echo "           Suppress with RIOTBOX_CHECKPOINT_QUIET=1." >&2
		fi
	fi

	# Deliberately NOT gated on RIOTBOX_CHECKPOINT_QUIET. That switch silences
	# an advisory ("your snapshot is bigger than you may realise"); this one
	# names user data the safety net decided not to protect, and a safety net
	# that omits data silently is the failure mode this whole script exists to
	# prevent.
	if [[ "${#skipped[@]}" -gt 0 ]]; then
		{
			echo "  WARNING: ${project_name}: snapshot skipped ${#skipped[@]} untracked file(s) over ${max_mb} MB:"
			printf '%s\n' "${skipped[@]}"
			echo "           These are NOT in the snapshot and NOT in the backup."
			echo "           Add them to .gitignore, or \`git add\` them to include them."
			echo "           Raise the limit with RIOTBOX_SNAPSHOT_MAX_MB."
		} >&2
	fi
}

# _packing <line> — the box's output as it comes. Says once that a first backup
# takes long, when the box gets to it.
_packing() {
	[[ "$1" == "riotbox: packing" ]] || return 1
	[[ -n "${_PACKING_TOLD}" ]] || echo "  ${project_name}: first backup of this project; a large repository takes a while" >&2
	_PACKING_TOLD=1
}

# _snapshot_project <dir> <project-name>
#   Snapshot the repository git_box_locate found and back it up. Warns and
#   returns 0 on any failure: a checkpoint problem never aborts the launch.
_snapshot_project() {
	local dir="$1" project_name="$2" rc=0 name
	local ref="refs/riotbox/checkpoints/${timestamp}"
	local -a identity=()

	local max_mb="${RIOTBOX_SNAPSHOT_MAX_MB:-10}"
	if [[ ! "${max_mb}" =~ ^[0-9]{1,9}$ ]] || [[ "${max_mb}" -lt 1 ]]; then
		echo "  WARNING: ${project_name}: RIOTBOX_SNAPSHOT_MAX_MB='${max_mb}' is not a positive whole number of MB — using 10." >&2
		max_mb=10
	fi
	max_mb=$((10#${max_mb}))

	if ! _new_box; then
		echo "  WARNING: ${project_name}: no checkpoint protection!" >&2
		return 0
	fi
	_prepare_store "${dir}" "${project_name}"
	if [[ -n "${STORE_ERR}" && "${BOX_MODE}" != project ]]; then
		_backup_failed "${project_name}" "${ref}" "${STORE}" "${STORE_ERR}"
		return 0
	fi
	# Input for git-box-snapshot.sh. Quoted, as git reads an alternates file.
	# The disk can be full.
	# shellcheck disable=SC2310 # it returns its failure
	if ! cp -- "${ROOT_DIR}"/scripts/lib/git-box-*.sh "${GIT_BOX_IN}/" ||
		! printf '%s\n' "${BOX_OBJECTS[@]}" >"${GIT_BOX_IN}/objects" ||
		! : >"${GIT_BOX_IN}/tips" || ! _known_snapshots; then
		echo "  WARNING: ${project_name}: cannot write to ${GIT_BOX_BASE} (see above) — no checkpoint protection!" >&2
		return 0
	fi
	if [[ -n "${_RECORD_UNREADABLE}" ]]; then
		{
			echo "  WARNING: ${project_name}: cannot read ${_RECORD_UNREADABLE}, where RiotBox"
			echo "           keeps which snapshots it made. Earlier ones that are not in the backup yet were"
			echo "           not copied there."
		} >&2
	fi
	# What the store already has. With different shallow boundaries the project
	# may lack, or have gained, history behind a tip both know: send it all.
	if [[ -z "${STORE_ERR}${STORE_NEW}" ]] && _same_shallow; then
		git_box_store_git "${STORE}" for-each-ref --format='%(objectname)' | sort -u >"${GIT_BOX_IN}/tips" || :
	fi
	for name in GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL EMAIL; do
		[[ -z "${!name:-}" ]] || identity+=("${name}=${!name}")
	done

	_PACKING_TOLD=""
	[[ -n "${STORE_NEW}" ]] || _PACKING_TOLD=1
	[[ "${BOX_MODE}" != project ]] || _UNRECORDED="${ref}"
	# shellcheck disable=SC2312  # checking function return — set -e suppression is intentional
	GIT_BOX_PROGRESS=_packing git_box_run "${_SNAPSHOT_LIMIT}" "${identity[@]}" \
		GB_REF="${ref}" GB_SUBJECT="checkpoint: pre-riotbox-${timestamp}" GB_DATE="$(date '+@%s %z')" \
		GB_MAX_BYTES="$((max_mb * 1048576))" GB_PACK="$([[ -n "${STORE_ERR}" ]] || echo 1)" \
		-- bash --noprofile --norc "${GIT_BOX_IN}/git-box-snapshot.sh" || rc=$?

	git_box_show_log
	_box_messages "${dir}" "${project_name}" "${max_mb}"
	[[ "${#BOX_SNAPSHOT}" -lt 40 ]] || _record_snapshot "${ref}" "${BOX_SNAPSHOT}" "${BOX_SNAPSHOT_IS[@]}"
	_UNRECORDED=""
	if [[ "${rc}" -eq 124 ]]; then
		echo "  WARNING: ${project_name}: the snapshot took over $((_SNAPSHOT_LIMIT / 60)) minutes and was stopped — no checkpoint protection!" >&2
	elif [[ "${rc}" -ne 0 && ! -e "${GIT_BOX_OUT}/messages" ]]; then
		echo "  WARNING: ${project_name}: no container could start to run git in (${CONTAINER_CMD}, image ${IMAGE_NAME}) — no checkpoint protection!" >&2
	elif [[ "${rc}" -ne 0 ]]; then
		echo "  WARNING: ${project_name}: the snapshot stopped with status ${rc} — no checkpoint protection!" >&2
	elif [[ -n "${BOX_SNAPSHOT}" && "${BOX_FAILED[0]:-}" == handover ]]; then
		local why="git could not pack the repository for the backup (see above)."
		[[ "${BOX_FAILED[1]:-}" != partial ]] ||
			why="this is a partial clone: some of its objects are only at the remote, so there is
no complete copy to back up. Fetch them, then relaunch:
  git -C $(git_box_word "${BOX_TOP}") fetch --refetch --no-filter"
		_backup_failed "${project_name}" "${ref}" "${STORE}" "${why}"
	elif [[ -n "${BOX_SNAPSHOT}" && -n "${BOX_DONE}" ]]; then
		_backup_project "${dir}" "${project_name}" "${ref}"
	else
		_box_failed "${dir}" "${project_name}" "${BOX_FAILED[@]:-}"
	fi
}

# The snapshots RiotBox made of each project, one file a project, in lines
# "<object-id> <ref> <kind> <size> <base> <filters>". The kind is made for a commit
# of RiotBox's own, and head when there was nothing to add to the commit HEAD was
# on, which can be the agent's. The rest is what snapshot_records in
# git-box-refs-lib.sh finds out, with the whole object ID as base. They let a
# later launch copy one whose backup failed, or fill a new store, without taking
# what the agent planted. libexec/checkpoints.sh lists a snapshot by them, not by
# what the project says when it is asked. Beside the stores,
# where no session can write, and not in one, so that it outlives the store.
# With its directory unwritable there is no record: a snapshot whose backup
# failed then stays in the project alone.
_record_file() {
	printf '%s/backups/.made/%s\n' "${RIOTBOX_DATA_DIR}" "$(basename -- "${STORE}" .git)"
}

# _record_snapshot <ref> <object-id> <kind> <size> <base> <filters>
#   All but the first come from the box.
_record_snapshot() {
	local file kind=head
	file="$(_record_file)"
	[[ "${3:-}" != made ]] || kind=made
	if [[ "${4:-}" =~ ^([0-9]{1,12}\+?|clean|initial|\?)$ && "${5:-}" =~ ^([0-9a-f]{40,64}|none)$ && "${6:-}" =~ ${GIT_BOX_FILTERS_RE} ]] && [[ $# -lt 6 || ${#6} -le 4096 ]]; then
		kind+=" $4 $5${6:+ $6}"
	fi
	{ mkdir -p "$(dirname -- "${file}")" && printf '%s %s %s\n' "$2" "$1" "${kind}" >>"${file}"; } 2>/dev/null || :
}

# _known_snapshots — write GIT_BOX_BASE/made, "<object-id> <ref> <kind>..." lines from
# the record, and GIT_BOX_IN/snapshots, the names the box is to hand over: those
# and the store's, whose copies in the project are compared. Sets
# _RECORD_UNREADABLE to a record it cannot read. Fails when it cannot write.
_known_snapshots() {
	local file rc=0
	file="$(_record_file)"
	_RECORD_UNREADABLE=""
	: >"${GIT_BOX_BASE}/made" || return 1
	[[ ! -e "${file}" ]] || [[ -f "${file}" && -r "${file}" ]] || _RECORD_UNREADABLE="${file}"
	[[ ! -e "${file}" || -n "${_RECORD_UNREADABLE}" ]] || LC_ALL=C grep -E '^[0-9a-f]{40,64} refs/riotbox/checkpoints/[0-9]{8}-[0-9]{6}( (made|head)( .*)?)?$' "${file}" >"${GIT_BOX_BASE}/made" || rc=$?
	# 1: the record has no such line.
	[[ "${rc}" -le 1 ]] || return 1
	{
		cut -d' ' -f2 "${GIT_BOX_BASE}/made"
		[[ -z "${STORE_SNAPSHOTS}" ]] || printf '%s\n' "${STORE_SNAPSHOTS}"
	} | sort -u >"${GIT_BOX_IN}/snapshots"
}

# _same_shallow — do the store and the project cut history at the same commits?
_same_shallow() {
	local ours="" theirs=""
	[[ ! -f "${STORE}/shallow" ]] || ours="$(sort -u -- "${STORE}/shallow")"
	if [[ -e "${BOX_COMMON}/shallow" ]]; then
		theirs="$(git_box_read "${BOX_COMMON}/shallow" 1048576 | sort -u)" || return 1
	fi
	[[ "${ours}" == "${theirs}" ]]
}

# _on_exit — a launch that is stopped while the box works can leave a snapshot in
# the project. Put it on record as _snapshot_project does, or no later launch
# would back it up. One that is stopped during the import must not leave the
# .keep: git would hold on to that pack for ever, whatever is pruned.
_on_exit() {
	[[ -z "${_KEEP}" ]] || git_box_drop_pack "${_KEEP}"
	if [[ -n "${_UNRECORDED}" ]]; then
		# It has to end first, so that what it said is all it says.
		_git_box_remove
		BOX_SEALED=() BOX_FAILED=()
		git_box_records _sealed_message || :
		if [[ "${BOX_SEALED[0]:-}" =~ ^[0-9a-f]{40,64}$ && ${#BOX_FAILED[@]} -eq 0 ]]; then
			_record_snapshot "${_UNRECORDED}" "${BOX_SEALED[@]}"
		fi
	fi
	git_box_cleanup
}
_sealed_message() {
	case "$1" in
	sealed) BOX_SEALED=("${@:2:5}") ;;
	fail) BOX_FAILED=("${@:2:2}") ;;
	*) ;;
	esac
}

_UNRECORDED="" _KEEP="" _KEEP_LOCK="" _RECORD_UNREADABLE=""
trap _on_exit EXIT
# A Ctrl-C stops the launch, not only this snapshot.
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
timestamp="$(date +%Y%m%d-%H%M%S)"
for dir in "${PROJECT_DIRS[@]}"; do
	project_name="$(basename "${dir}")"

	git_box_locate "${dir}" "${PROJECT_NAMED["${dir}"]:-}"
	if [[ "${BOX_KIND}" == none ]]; then
		if ! maybe_init_git_repo "${dir}"; then
			echo "  WARNING: ${dir} is not a git repo — no checkpoint protection!" >&2
			continue
		fi
		git_box_locate "${dir}" "${PROJECT_NAMED["${dir}"]:-}"
	fi

	# A repo's own top level, or a directory inside one. PROJECT_DIRS are
	# physical paths, as is BOX_TOP.
	if [[ "${BOX_KIND}" == repo && "${BOX_TOP}" != "${dir}" ]]; then
		case "$(enclosing_repo_choice "${dir}" "${BOX_TOP}")" in
		parent)
			dir="${BOX_TOP}"
			project_name="$(basename "${dir}")"
			;;
		create)
			if ! RIOTBOX_GIT_INIT=1 maybe_init_git_repo "${dir}"; then
				echo "  WARNING: ${dir}: git init failed — no checkpoint protection!" >&2
				continue
			fi
			git_box_locate "${dir}" "${PROJECT_NAMED["${dir}"]:-}"
			;;
		*)
			echo "  WARNING: ${dir} is not a git repo (it is inside ${BOX_TOP}) — no checkpoint protection!" >&2
			continue
			;;
		esac
	fi

	case "${BOX_KIND}" in
	repo) _snapshot_project "${dir}" "${project_name}" ;;
	# A bare repo has no worktree, so there is no working state to snapshot.
	bare) echo "  WARNING: ${dir} is a bare git repo (no worktree) — no checkpoint protection!" >&2 ;;
	inside) echo "  WARNING: ${dir} has no git worktree — no checkpoint protection!" >&2 ;;
	*)
		echo "  WARNING: ${dir}: $(git_box_clean "${BOX_WHY:-git cannot read the repository}") — no checkpoint protection!" >&2
		git_box_show_fix >&2
		;;
	esac
done
