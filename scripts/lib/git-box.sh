#!/usr/bin/env bash
# The BOX_ and GIT_BOX_ variables are this file's results (SC2034); its inputs
# are listed under "Requires" (SC2154). A path that cannot be resolved or read
# gives an empty string, which no check here accepts (SC2312).
# shellcheck disable=SC2034,SC2154,SC2312
# ─────────────────────────────────────────────────────────────────────────────
# scripts/lib/git-box.sh — run git on a project in a container, the "git box".
#
# A session writes the whole project, .git included, and may do so while a host
# command runs. git runs commands named in a repository's config and hooks,
# writes through links planted under .git, and follows a .git file anywhere. No
# check on the host can win that race. So the rule for host code is: no git
# command and no write touches a project. git runs in the box, which has the
# project and nothing else: no network, no credentials, no config, no sockets.
#
# What comes out of the box is as untrusted as the project: the caller checks
# it, and says itself what it means.
#
# On the host, this file only looks at paths and reads six small files (.git,
# gitdir, commondir, config, config.worktree, alternates), without following
# links and with a bound on size and time.
#
# Mounts: every path is the same inside as outside, so git's absolute paths
# stay right. What the box can read, a program in it could pass on to an agent
# that is still running, through a FIFO in the project. So besides the project
# it gets at most one directory: the common git dir of a linked worktree or a
# submodule, and only when that repository itself names the project as its
# checkout (_git_box_named_back), which an agent confined to the project cannot
# arrange. A clone that borrows objects from anywhere else is refused.
#
# The path of a directory can be led elsewhere at any moment by whoever writes
# its parent. git_box_locate therefore records the device and inode of what it
# vetted (BOX_PINS), and git-box-guest.sh compares them, and asks the
# repository again whom it names, on the mounts, which no longer change. No box
# does anything before that. Nothing is relabelled for SELinux: the engine would
# do it before the box can look, and to everything below the directory.
#
# BOX_MODE says what can be written:
#   project  the project, its repository included
#   store    nothing
#   linked   of the outside repository objects, refs, logs and reftable, by a
#            mount for each; the rest and the project are read-only. So no
#            config, hook, attribute or commondir can appear there. git locks
#            and rewrites files at the top of a git dir, so it works in a
#            private one that links to the real parts (git-box-guest.sh).
#   entry    the whole outside repository, for the few changes that need it:
#            packed-refs, a hook, one config value. The project is not mounted
#            and git does not run in the repository, only coreutils, awk and
#            `git config -f`, so nothing an agent wrote is executed or obeyed.
#
# Requires the roots of resolve_data_roots and terminal_clean
# (scripts/mount-projects.sh). CONTAINER_CMD and IMAGE_NAME are bin/riotbox's,
# with the same defaults. Unsets git's variables that select a repository, and
# keeps the settings in GIT_CONFIG_COUNT and GIT_CONFIG_PARAMETERS. Trap
# INT and TERM to exit: the engine's client ends with an ordinary status, so bash
# would carry on after a Ctrl-C.
#
# Public:
#   git_box_init <parent>    Make the box's directories in <parent>. Sets
#                            GIT_BOX_IN (given to the box read-only) and
#                            GIT_BOX_OUT (the only host directory besides the
#                            project that the box can write), both empty.
#   git_box_cleanup          Remove them, and a box still running. Call from
#                            the script's EXIT trap.
#   git_box_locate <dir> [<name>]   Find the repository <dir> is in; see
#                            below. <name> is the path the user reached it by.
#   git_box_relocate <dir> <name> <identity>
#                            The same for a second look, before a change. Fail
#                            with BOX_WHY unless it finds the repository whose
#                            BOX_IDENTITY the first one gave.
#   git_box_user_config      Write what git needs from the user's own git
#                            config, files and environment, into GIT_BOX_IN:
#                            plain values only, as they apply to the repository
#                            git_box_locate found.
#   git_box_own_setting <git config options>
#                            Ask for one of these values, on the host. It comes
#                            from memory: a session that can write the copy
#                            decides nothing here. BOX_UNDECIDED lists what only
#                            the project's state would settle.
#   git_box_require          Exit 1 with the reason when there is no engine or
#                            no image; on a terminal, offer to build one.
#   git_box_ready            The same without a word or an offer: fail with
#                            BOX_WHY.
#   git_box_allow_write ""|entry
#                            Let the box change the located repository, or fail
#                            with BOX_WHY. For a repository outside the project
#                            that is mode linked, or with `entry` mode entry.
#   git_box_read_only        Mount it read-only, for a command that only looks.
#   git_box_temp_parent      Set GIT_BOX_TEMP to the temporary directory, or the
#                            one of the backup stores when that one is in the
#                            project. Fail with BOX_WHY when both are.
#   git_box_prepare          git_box_init there, then git_box_user_config:
#                            before a git_box_task.
#   git_box_task <seconds> <callback> <script> [NAME=value...] -- [args...]
#                            Run scripts/lib/<script> in the box and call
#                            <callback> with the fields of each message. Fails
#                            unless the script said it was done; GIT_BOX_FAIL is
#                            then the kind of failure and BOX_WHY a sentence.
#                            The time includes loading the image, which after
#                            a build takes minutes from a slow disk: give no
#                            less than 300, to git_box_run neither.
#   git_box_output <name> <max-bytes>
#                            Is this output a regular file of sane size?
#   git_box_read <file> <max-bytes>
#                            Print a small file of a project, on the host,
#                            without the NULs in it.
#   git_box_exists <path>    Is there anything at a path the box named? Only
#                            looks, and gives up on a dead network drive.
#   git_box_records <callback>   Read GIT_BOX_OUT/messages, up to the first
#                            `fail` or 250,000 of them; more is an error.
#   git_box_show_fix         Print BOX_FIX, if locating set it, on a line of its
#                            own to paste.
#   git_box_failure <kind> [detail]   Print the sentence for a `fail` message.
#   git_box_clean <text>     Print untrusted text as one harmless line.
#   git_box_word <text>      Print it quoted for a command to copy and paste.
#   git_box_show_log         Show what git printed in the box, marked as such.
#   git_box_real_paths       Filter: name no temporary directory in a message.
#   git_box_store_git <store> <args>   git in a backup store, on the host.
#   git_box_store_sweep <store>
#                            Remove what a killed import left there: a pack
#                            that git would keep for ever.
#   git_box_drop_pack <file>.keep
#                            Remove this .keep, and the pack with it when the
#                            pack has no .idx.
#   git_box_lock_dir <variable> <dir>
#                            Lock a directory made for this run, so that no
#                            git_box_sweep removes it. Sets the variable to the
#                            file descriptor that holds the lock.
#   git_box_sweep <stores' directory>
#                            Remove what killed launches staged beside the
#                            stores: .box.* and .new.* directories. Sets
#                            GIT_BOX_SWEPT to how many.
#   git_box_in_project <real path>
#                            Could a session on the located project write there?
#                            Of a linked worktree or a submodule, also one on
#                            the main checkout or the superproject.
#   git_box_limited <seconds> <command...>
#                            Run it with that much time and GIT_BOX_MEMORY KiB:
#                            for work whose size the project decides. 124 when
#                            time ran out.
#   git_box_init_repo <dir>  Run `git init` in <dir>, in the box, with the
#                            user's template directory. After git_box_user_config.
#   git_box_run <seconds> [NAME=value...] -- <command...>
#                            Run a command in the box on the repository
#                            git_box_locate found. Returns its status, 124
#                            when time ran out. What it printed (at most
#                            64 KiB) is in GIT_BOX_LOG. If GIT_BOX_PROGRESS
#                            names a function, it gets each line as it comes and
#                            returns 0 for one that need not be logged.
# ─────────────────────────────────────────────────────────────────────────────

_GIT_BOX_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# The filters a snapshot's subject names; see snapshot_records. The caller limits
# the length: a {0,4096} in here takes 50 ms each time.
# shellcheck disable=SC2034 # for the scripts that source this
GIT_BOX_FILTERS_RE='^[A-Za-z0-9._+/@ ,-]*$'
CONTAINER_CMD="${CONTAINER_CMD:-$(command -v podman 2>/dev/null || echo docker)}"
IMAGE_NAME="${IMAGE_NAME:-riotbox}"
# _git_box_environment — set _GIT_BOX_ENVIRONMENT to the settings the user made
# in the environment, "<key>\n<value>" each, in git's order. git lists them
# itself, so it also decides what is one.
_git_box_environment() {
	local i
	local -a fields=()
	_GIT_BOX_ENVIRONMENT=()
	[[ -n "${GIT_CONFIG_COUNT:-}${GIT_CONFIG_PARAMETERS:-}" ]] || return 0
	mapfile -d '' -t fields < <(
		cd /
		for i in $(git rev-parse --local-env-vars); do
			[[ "${i}" == GIT_CONFIG_COUNT || "${i}" == GIT_CONFIG_PARAMETERS ]] || unset "${i}"
		done
		git config --show-scope --no-includes -z --list 2>/dev/null && printf 'ok\0'
	)
	if [[ ${#fields[@]} -eq 0 || "${fields[-1]}" != ok ]]; then
		echo "WARNING: git cannot read the settings in GIT_CONFIG_COUNT or GIT_CONFIG_PARAMETERS, so they are ignored." >&2
		return 0
	fi
	for ((i = 0; i < ${#fields[@]} - 1; i += 2)); do
		[[ "${fields[i]}" != command ]] || _GIT_BOX_ENVIRONMENT+=("${fields[i + 1]}")
	done
}
_git_box_environment
# shellcheck disable=SC2046 # one variable name per word, always
unset $(cd / && git rev-parse --local-env-vars)
# git-box-guest.sh says why. In the stores there are neither, unless someone put
# them there.
export GIT_GRAFT_FILE=/nonexistent/grafts GIT_NO_REPLACE_OBJECTS=1

# git on the host unpacks what a project handed over, and a pack of a few
# kilobytes can hold objects of terabytes. So it may use half of the memory, and
# at least 2 GiB. In KiB, as ulimit takes it.
GIT_BOX_MEMORY="$(awk '/^MemTotal:/ { print int($2 / 2) }' /proc/meminfo 2>/dev/null)" || GIT_BOX_MEMORY=""
[[ "${GIT_BOX_MEMORY}" =~ ^[0-9]{1,15}$ && "${GIT_BOX_MEMORY}" -gt 2097152 ]] || GIT_BOX_MEMORY=2097152

GIT_BOX_BASE="" GIT_BOX_IN="" GIT_BOX_OUT="" GIT_BOX_LOG="" GIT_BOX_NAME="" _GIT_BOX_LOCK=""

git_box_init() {
	git_box_cleanup
	GIT_BOX_BASE="$(mktemp -d "$1/.box.XXXXXX" 2>/dev/null)" || return 1
	GIT_BOX_IN="${GIT_BOX_BASE}/in"
	GIT_BOX_OUT="${GIT_BOX_BASE}/out"
	GIT_BOX_LOG="${GIT_BOX_BASE}/log"
	git_box_lock_dir _GIT_BOX_LOCK "${GIT_BOX_BASE}"
	mkdir "${GIT_BOX_IN}" "${GIT_BOX_OUT}"
}

git_box_cleanup() {
	_git_box_remove
	[[ -n "${GIT_BOX_BASE}" ]] || return 0
	# The box may have left directories without write permission.
	chmod -R u+rwX -- "${GIT_BOX_BASE}" 2>/dev/null || :
	rm -rf -- "${GIT_BOX_BASE}"
	GIT_BOX_BASE=""
	[[ -z "${_GIT_BOX_LOCK}" ]] || exec {_GIT_BOX_LOCK}<&-
	_GIT_BOX_LOCK=""
}

# The kernel drops the lock however the run ends. Where locks do not work, a
# sweep gets none either and removes nothing.
git_box_lock_dir() {
	local fd=""
	{ exec {fd}<"$2"; } 2>/dev/null && { flock --shared "${fd}" 2>/dev/null || :; }
	printf -v "$1" '%s' "${fd}"
}

git_box_sweep() {
	local dir fd
	GIT_BOX_SWEPT=0
	# Not one that is only just made, whose lock may be about to come.
	while IFS= read -r -d '' dir; do
		{ exec {fd}<"${dir}"; } 2>/dev/null || continue
		if flock --exclusive --nonblock "${fd}" 2>/dev/null; then
			chmod -R u+rwX -- "${dir}" 2>/dev/null || :
			! rm -rf -- "${dir}" 2>/dev/null || GIT_BOX_SWEPT=$((GIT_BOX_SWEPT + 1))
		fi
		exec {fd}<&-
	done < <(find "$1/" -maxdepth 1 -type d \( -name '.box.??????' -o -name '.new.??????' \) -user "${EUID}" -mmin +5 -print0 2>/dev/null)
}

git_box_require() {
	CONTAINER_CMD="${CONTAINER_CMD}" IMAGE_NAME="${IMAGE_NAME}" RIOTBOX_DIR="${_GIT_BOX_ROOT}" \
		"${_GIT_BOX_ROOT}/libexec/ensure-image.sh" || exit 1
}

git_box_ready() {
	# Without a terminal ensure-image.sh only looks.
	BOX_WHY="$(CONTAINER_CMD="${CONTAINER_CMD}" IMAGE_NAME="${IMAGE_NAME}" RIOTBOX_DIR="${_GIT_BOX_ROOT}" \
		"${_GIT_BOX_ROOT}/libexec/ensure-image.sh" 2>&1 </dev/null)" && BOX_WHY="" && return 0
	BOX_WHY="${BOX_WHY#ERROR: }"
	return 1
}

git_box_temp_parent() {
	local parent="${TMPDIR:-/tmp}"
	# A session on the project could change what is put there. The real path is
	# used, so no link in the project can lead it back there.
	GIT_BOX_TEMP="$(realpath -m -- "${parent}")"
	if git_box_in_project "${GIT_BOX_TEMP}"; then
		parent="${RIOTBOX_DATA_DIR}/backups"
		GIT_BOX_TEMP="$(realpath -m -- "${parent}")"
		if git_box_in_project "${GIT_BOX_TEMP}"; then
			BOX_WHY="the project contains both ${TMPDIR:-/tmp} and ${parent}, so a session could change RiotBox's temporary files; set TMPDIR to a directory outside the project"
			return 1
		fi
		mkdir -p -- "${GIT_BOX_TEMP}" 2>/dev/null || :
	fi
}

git_box_prepare() {
	GIT_BOX_FAIL=""
	git_box_temp_parent || return 1
	if ! git_box_init "${GIT_BOX_TEMP}" || ! git_box_user_config; then
		BOX_WHY="cannot create temporary files (is ${GIT_BOX_TEMP} writable?)"
		return 1
	fi
}

git_box_in_project() {
	local root common="${BOX_COMMON:-}/"
	# The last is the main checkout, or for a submodule's .git/modules/<name> the
	# superproject.
	for root in "${BOX_TOP:-}" "${BOX_COMMON:-}" "${common%%/.git/*}"; do
		root="${root%/}"
		[[ -n "${root}" ]] || continue
		! _git_box_within "$1" "${root}" || return 0
	done
	return 1
}

git_box_store_git() {
	local store="$1"
	shift
	# The ceiling keeps git from walking up from a path that is not a store
	# into a repository above it, which could be a project.
	GIT_CEILING_DIRECTORIES="${RIOTBOX_DATA_DIR}/backups" git -C "${store}" "$@"
}

git_box_drop_pack() {
	local suffix
	# Without its .idx git neither uses a pack nor removes it.
	if [[ ! -e "${1%.keep}.idx" ]]; then
		for suffix in pack rev; do
			rm -f -- "${1%.keep}.${suffix}" || :
		done
	fi
	rm -f -- "$1" || :
}

git_box_store_sweep() {
	local keep fd
	for keep in "$1"/objects/pack/pack-*.keep; do
		# Only what checkpoint.sh wrote. It holds a lock on the file until the
		# refs are there, and the kernel drops the lock however it ends.
		[[ -f "${keep}" && "$(head -c 64 -- "${keep}" 2>/dev/null | tr -d '\0')" == riotbox ]] || continue
		{ exec {fd}<"${keep}"; } 2>/dev/null || continue
		if flock --exclusive --nonblock "${fd}" 2>/dev/null; then
			git_box_drop_pack "${keep}"
		fi
		exec {fd}<&-
	done
}

git_box_limited() (
	ulimit -d "${GIT_BOX_MEMORY}" 2>/dev/null || :
	exec timeout -k 5 "$@"
)

git_box_clean() {
	printf '%s' "${1//$'\n'/?}" | terminal_clean line
}

# printf %q leaves an ordinary path as it is, and one with characters that can
# deceive the reader too: those are printed as escapes.
git_box_word() {
	if [[ "$(git_box_clean "$1")" == "$1" ]]; then
		printf '%q' "$1"
	else
		LC_ALL=C printf '%q' "$1"
	fi
}

git_box_show_fix() {
	[[ -n "${BOX_FIX}" ]] || return 0
	echo "  ${BOX_FIX_WHEN}"
	echo "    ${BOX_FIX}"
}

git_box_show_log() {
	[[ -s "${GIT_BOX_LOG}" ]] || return 0
	tr -d '\0' <"${GIT_BOX_LOG}" | terminal_clean text | git_box_real_paths | sed 's/^/    | /' >&2
}

# git_box_real_paths — filter: replace the box's own directories, which are gone
# when the user reads of them, by what they stand for.
git_box_real_paths() {
	local line
	while IFS= read -r line || [[ -n "${line}" ]]; do
		line="${line//"${GIT_BOX_OUT}/common"/"${BOX_COMMON}"}"
		line="${line//"${GIT_BOX_OUT}/worktree"/"${BOX_GIT_DIR}"}"
		printf '%s\n' "${line//"${GIT_BOX_BASE}"/(temporary files)}"
	done
}

# The box has ended when this is asked, so the answer stays true.
git_box_output() {
	local file="${GIT_BOX_OUT}/$1" size
	[[ -f "${file}" && ! -L "${file}" && -r "${file}" ]] || return 1
	size="$(stat -c %s -- "${file}")" || return 1
	[[ "${size}" -le "$2" ]]
}

git_box_records() {
	local n field count=0
	local -a fields
	git_box_output messages 67108864 || return 0
	# LC_ALL=C: in UTF-8 a letter that breaks off takes the NUL after it along,
	# and one field hides the next.
	while LC_ALL=C IFS= read -r -d '' n; do
		[[ "${n}" =~ ^[1-9]$ ]] || return 0
		# Far more than a repository with 100,000 refs gives.
		count=$((count + 1))
		if [[ "${count}" -gt 250000 ]]; then
			BOX_WHY="git reported more than 250000 results"
			return 1
		fi
		fields=()
		while [[ "${n}" -gt 0 ]] && LC_ALL=C IFS= read -r -d '' field; do
			fields+=("${field}")
			n=$((n - 1))
		done
		[[ ${#fields[@]} -gt 0 ]] || return 0
		"$1" "${fields[@]}"
		# The script ends there, so whatever follows is not from it.
		[[ "${fields[0]}" != fail ]] || return 0
	done <"${GIT_BOX_OUT}/messages"
}

git_box_failure() {
	local detail
	detail="$(git_box_clean "${2:-}")"
	case "$1" in
	repo) echo "git cannot read the repository" ;;
	link) echo "${detail} is a link that leads outside the project" ;;
	special) echo "${detail} is not a regular file" ;;
	moved) echo "${detail} changed while git started" ;;
	step) echo "git failed at ${detail}" ;;
	note) echo "the note of commit ${detail} is not valid, so nothing can be combined with it" ;;
	*) echo "git failed" ;;
	esac
}

git_box_task() {
	local limit="$1" callback="$2" script="$3" rc=0
	local -a env=()
	shift 3
	while [[ "$1" != -- ]]; do
		env+=("$1")
		shift
	done
	shift
	GIT_BOX_FAIL="" BOX_WHY="" _GIT_BOX_DONE=""
	cp -- "${_GIT_BOX_ROOT}"/scripts/lib/git-box-*.sh "${GIT_BOX_IN}/" || return 1
	printf '%s\n' "${BOX_OBJECTS[@]}" >"${GIT_BOX_IN}/objects"
	git_box_run "${limit}" "${env[@]}" -- bash --noprofile --norc "${GIT_BOX_IN}/${script}" "$@" || rc=$?
	if [[ "${rc}" -eq 0 ]]; then
		_GIT_BOX_CALLBACK="${callback}"
		git_box_records _git_box_task_record || _GIT_BOX_DONE=""
		[[ -z "${_GIT_BOX_DONE}" ]] || return 0
	fi
	git_box_show_log
	if [[ -n "${BOX_WHY}" ]]; then
		:
	elif [[ "${rc}" -eq 124 ]]; then
		GIT_BOX_FAIL=timeout BOX_WHY="git took over $((limit / 60)) minutes and was stopped"
	elif [[ "${rc}" -ne 0 && ! -e "${GIT_BOX_OUT}/messages" ]]; then
		GIT_BOX_FAIL=start BOX_WHY="no container could start to run git in (${CONTAINER_CMD}, image ${IMAGE_NAME})"
	else
		GIT_BOX_FAIL=broken BOX_WHY="git stopped before it was finished (status ${rc})"
	fi
	return 1
}

# _git_box_task_record <kind> [field...] — one message of a git_box_task.
_git_box_task_record() {
	case "$1" in
	done) _GIT_BOX_DONE=1 ;;
	fail)
		GIT_BOX_FAIL="${2:-unknown}"
		BOX_WHY="$(git_box_failure "${GIT_BOX_FAIL}" "${3:-}")"
		;;
	*) "${_GIT_BOX_CALLBACK}" "$@" ;;
	esac
}

# _git_box_remove — stop a box that outlived its client.
_git_box_remove() {
	local -a now=()
	[[ -n "${GIT_BOX_NAME}" ]] || return 0
	# podman first asks politely and waits ten seconds.
	[[ "$(basename -- "${CONTAINER_CMD}")" != podman ]] || now=(-t 0)
	"${CONTAINER_CMD}" rm -f "${now[@]}" "${GIT_BOX_NAME}" >/dev/null 2>&1 </dev/null || :
	GIT_BOX_NAME=""
}

# _git_box_bytes <file> <max-bytes> — print a regular file. Neither follows a
# link nor waits for a FIFO, also when the file is swapped after the test.
_git_box_bytes() {
	[[ -f "$1" && ! -L "$1" ]] || return 1
	timeout 5 dd if="$1" iflag=nofollow,nonblock,fullblock bs="$2" count=1 status=none 2>/dev/null
}

git_box_read() (
	set -o pipefail
	_git_box_bytes "$1" "$2" | tr -d '\0'
)

# _git_box_read_path <file> <max-bytes>
#   git_box_read for a file that holds paths. Fails when there is a NUL: git
#   takes the path to end there, and we would read another one.
_git_box_read_path() (
	set -o pipefail
	_git_box_bytes "$1" "$2" | {
		# With a NUL to stop at, read succeeds.
		if LC_ALL=C IFS= read -r -d '' text; then exit 1; fi
		printf '%s' "${text}"
	}
)

git_box_exists() {
	[[ "$1" == /* ]] && timeout 5 test -e "$1"
}

# _git_box_is_git_dir <dir>
#   Could git take it for a repository? git wants a HEAD, and an objects and a
#   refs that it may execute, be they directories or not. They are elsewhere
#   when there is a commondir. It is better to stop at one that git passes over
#   than to pass over one that git obeys.
_git_box_is_git_dir() {
	[[ -e "$1/HEAD" || -L "$1/HEAD" ]] || return 1
	[[ -e "$1/commondir" || -L "$1/commondir" ]] || [[ -x "$1/objects" && -x "$1/refs" ]]
}

# _git_box_within <path> <dir> — is <path> <dir> itself or below it?
_git_box_within() {
	[[ "$1/" == "${2%/}/"* ]]
}

# _git_box_vet <path> — may the box see this directory outside the project?
# Sets BOX_WHY and fails when not. A socket works through a read-only mount,
# which rules out the runtime directories; RiotBox's data is what the box must
# never reach.
_git_box_vet() {
	local path="$1" root
	if [[ "${path}" == *:* || "${path}" == *$'\n'* ]]; then
		BOX_WHY="its git directory's path contains a ':' or a newline: ${path}"
		return 1
	fi
	for root in /proc /sys /dev /run /var/run "${XDG_RUNTIME_DIR:-/run}" "${RIOTBOX_DATA_ROOTS[@]:?}"; do
		root="$(realpath -m -- "${root}")" || return 1
		if _git_box_within "${path}" "${root}" || _git_box_within "${root}" "${path}"; then
			BOX_WHY="its git directory points at ${path}, which RiotBox does not open"
			return 1
		fi
	done
}

# git_box_locate <dir>
#   Find the repository a physical directory is in, as git would. Sets
#     BOX_KIND  none      no repository here or above
#               repo      BOX_TOP is the top of a worktree
#               bare      <dir> itself is a bare repository
#               inside    <dir> lies in a git directory: there is no worktree
#               refused   there is one that the box will not open; BOX_WHY says
#                         why
#   and for `repo`
#     BOX_TOP BOX_GIT_DIR BOX_COMMON   physical paths
#     BOX_OBJECTS   array: every object directory, alternates included
#     BOX_OUTSIDE   1 when the common git dir is outside BOX_TOP
#     BOX_BACK      then, how that repository names BOX_TOP, as it says it
#     BOX_PINS      array: "<kind> <device:inode> <path>", tab-separated, of
#                   the directories to mount
#     BOX_MODE      project, or store when the repository is outside or not
#                   writable; git_box_allow_write can make it linked or entry
#     BOX_IDENTITY  the three paths with the device and inode of each, for
#                   git_box_relocate
#   For `refused`, BOX_FIX can hold a command that removes the reason, and
#   BOX_FIX_WHEN the sentence before it.
#   For `bare` and `inside` the same are set, with BOX_TOP the git directory
#   itself, unless it is one the box will not open: then BOX_TOP is empty.
git_box_locate() {
	local path device
	_git_box_find "$@"
	BOX_IDENTITY="${BOX_KIND}"
	for path in "${BOX_TOP}" "${BOX_GIT_DIR}" "${BOX_COMMON}"; do
		device="$(stat -c '%d:%i' -- "${path}" 2>/dev/null)" || device=""
		BOX_IDENTITY+=$'\n'"${path} ${device}"
	done
}

git_box_relocate() {
	git_box_locate "$1" "$2"
	[[ "${BOX_IDENTITY}" != "$3" ]] || return 0
	if [[ "${BOX_KIND}" != refused ]]; then
		BOX_WHY="$1 is not the repository it was a moment ago, or it moved"
	else
		BOX_WHY="$1 is not the repository it was a moment ago: ${BOX_WHY}"
	fi
	# Nothing that follows may use what was found instead.
	BOX_KIND=refused BOX_TOP="" BOX_FIX=""
	return 1
}

# _git_box_find <dir> [<name>] — git_box_locate without the identity.
_git_box_find() {
	local dir="$1" at="$1" dot device
	_GIT_BOX_DIR="$1" _GIT_BOX_NAMED="${2:-}"
	BOX_KIND=none BOX_TOP="" BOX_GIT_DIR="" BOX_COMMON="" BOX_MODE=project BOX_WHY=""
	BOX_OBJECTS=() BOX_OUTSIDE="" BOX_BACK="" BOX_PINS=() BOX_FIX="" BOX_FIX_WHEN=""
	device="$(stat -c %d -- "${dir}")" || return 0
	while :; do
		dot="${at%/}/.git"
		if [[ -d "${dot}" ]] && _git_box_is_git_dir "${dot}"; then
			_git_box_layout "${at}" "${dot}" || BOX_KIND=refused
			return 0
		elif [[ -f "${dot}" && ! -L "${dot}" ]]; then
			_git_box_dotfile "${at}" "${dot}" || BOX_KIND=refused
			return 0
		elif [[ ! -d "${dot}" ]] && [[ -e "${dot}" || -L "${dot}" ]]; then
			BOX_KIND=refused
			BOX_WHY="${dot} is neither a directory nor a regular file"
			return 0
		elif _git_box_is_git_dir "${at}"; then
			_git_box_layout "${at}" "${at}" || BOX_TOP=""
			BOX_KIND=inside
			[[ "${at}" != "${dir}" || "${at##*/}" == .git ]] || BOX_KIND=bare
			return 0
		fi
		[[ "${at}" != / ]] || return 0
		at="$(dirname -- "${at}")"
		# Where git stops too: another filesystem, or the user's ceiling.
		[[ "$(stat -c %d -- "${at}")" == "${device}" ]] || return 0
		[[ ":${GIT_CEILING_DIRECTORIES:-}:" != *":${at}:"* ]] || return 0
	done
}

git_box_read_only() {
	BOX_MODE=store
}

git_box_allow_write() {
	local path
	[[ "${BOX_MODE}" != project ]] || return 0
	for path in "${BOX_COMMON}" "${BOX_COMMON}/objects" "${BOX_COMMON}/refs"; do
		[[ ! -w "${path}" ]] || continue
		BOX_WHY="you cannot write to ${path}"
		return 1
	done
	# Mounted read-only over the writable objects, or the box could lend the
	# repository objects from the project.
	if [[ ! -d "${BOX_COMMON}/objects/info" ]]; then
		BOX_WHY="${BOX_COMMON}/objects has no info directory; create it first"
		return 1
	fi
	BOX_MODE="${1:-linked}"
}

# _git_box_pin <kind> <dir>
#   Record in BOX_PINS which directory is at a path, or fail with BOX_WHY when
#   a link leads there. The kernel says where the opened directory really is, so
#   a path that is swapped back and forth cannot pass one for another.
_git_box_pin() {
	local identity
	identity="$(cd -P -- "$2" 2>/dev/null && [[ "$(env pwd -P)" == "$2" ]] && stat -c '%d:%i' .)" || identity=""
	if [[ -z "${identity}" ]]; then
		BOX_WHY="$2 is not a directory, or a link leads there"
		return 1
	fi
	BOX_PINS+=("$1"$'\t'"${identity}"$'\t'"$2")
}

# _git_box_named_back <top>
#   Does the repository at BOX_COMMON name <top> as a checkout of its own? Sets
#   BOX_BACK to its words, for git-box-guest.sh to compare.
_git_box_named_back() {
	local top="$1" file
	# <common>/worktrees/<name>, by position. The commondir file says the same
	# in a real worktree.
	if [[ "${BOX_GIT_DIR}" == "${BOX_COMMON}/worktrees/${BOX_GIT_DIR##*/}" ]]; then
		BOX_BACK="$(_git_box_read_path "${BOX_GIT_DIR}/gitdir" 8192)" || BOX_BACK=""
		! _git_box_leads_to "${BOX_GIT_DIR}" "${top}/.git" "${top}" || return 0
	elif [[ "${BOX_GIT_DIR}" == "${BOX_COMMON}" ]]; then
		# A submodule's. git moves the setting to config.worktree when the
		# submodule has a sparse checkout.
		for file in config.worktree config; do
			BOX_BACK="$(git_box_read "${BOX_COMMON}/${file}" 1048576 |
				git -C / config -f - --no-includes --get core.worktree 2>/dev/null)" || BOX_BACK=""
			! _git_box_leads_to "${BOX_COMMON}" "${top}" "${top}" || return 0
		done
	fi
	BOX_WHY="its repository ${BOX_COMMON} does not name ${top} as its checkout, so RiotBox does not open it"
	# An agent can lead .git to any repository. So offer nothing that would
	# harm another one that is where git usually has it.
	if [[ "${BOX_GIT_DIR}" != "${BOX_COMMON}" ]]; then
		BOX_FIX_WHEN="If you moved this worktree yourself, this tells its repository:"
		BOX_FIX="git -C $(git_box_word "${BOX_COMMON}") worktree repair $(git_box_word "${top}")"
	elif [[ "${BOX_COMMON}/" == */.git/* ]] || _git_box_is_bare; then
		BOX_FIX_WHEN="RiotBox needs a checkout of its own. If that repository is yours, make one:"
		BOX_FIX="git clone $(git_box_word "${BOX_COMMON}") <new-dir>"
	else
		BOX_FIX_WHEN="If you separated the two yourself (git init --separate-git-dir), this lets RiotBox open it:"
		BOX_FIX="git -C $(git_box_word "${top}") config core.worktree $(git_box_word "${top}")"
	fi
	return 1
}

# _git_box_is_bare — does BOX_COMMON's config say so?
_git_box_is_bare() {
	[[ "$(git_box_read "${BOX_COMMON}/config" 1048576 | git -C / config -f - --no-includes --type=bool --get core.bare 2>/dev/null)" == true ]]
}

# _git_box_leads_to <from> <path> <top>
#   Is BOX_BACK, seen from <from>, <path>? The other repository means the place
#   that it names, and an agent can put a link to anywhere in the project at
#   that place. So the way there may lead through the user's own links, but
#   through none in <top>.
_git_box_leads_to() {
	local rest="${BOX_BACK}" at="" name links=0
	[[ -n "${rest}" ]] || return 1
	[[ "${rest}" == /* ]] || rest="$1/${rest}"
	while [[ -n "${rest}" ]]; do
		name="${rest%%/*}"
		if [[ "${rest}" == */* ]]; then rest="${rest#*/}"; else rest=""; fi
		case "${name}" in
		"" | .) ;;
		..) at="${at%/*}" ;;
		*)
			if [[ ! -L "${at}/${name}" ]]; then
				at="${at}/${name}"
				continue
			fi
			links=$((links + 1))
			! _git_box_within "${at}/${name}" "$3" && [[ "${links}" -le 40 ]] || return 1
			name="$(readlink -- "${at}/${name}")" || return 1
			[[ "${name}" != /* ]] || at=""
			rest="${name}/${rest}"
			;;
		esac
	done
	[[ "${at}" == "$2" ]]
}

# _git_box_dotfile <top> <file> — read a .git file, then as _git_box_layout.
_git_box_dotfile() {
	local top="$1" line target
	line="$(_git_box_read_path "$2" 8192)" || line=""
	target="${line#gitdir: }"
	if [[ "${target}" == "${line}" || -z "${target}" || "${target}" == *$'\n'* ]]; then
		BOX_WHY="$2 does not name a git directory"
		return 1
	fi
	[[ "${target}" == /* ]] || target="${top}/${target}"
	_git_box_layout "${top}" "${target}"
}

# _git_box_layout <top> <git-dir> — fill in the BOX_ variables of a `repo`.
_git_box_layout() {
	local top="$1" named="$2" path line
	BOX_WHY="its git directory ${named} is not a repository"
	BOX_GIT_DIR="$(realpath -e -- "${named}" 2>/dev/null)" || return 1
	[[ -e "${BOX_GIT_DIR}/HEAD" || -L "${BOX_GIT_DIR}/HEAD" ]] || return 1
	BOX_COMMON="${BOX_GIT_DIR}"
	path="${BOX_GIT_DIR}/commondir"
	if [[ -e "${path}" || -L "${path}" ]]; then
		BOX_WHY="${path} does not name a git directory"
		line="$(_git_box_read_path "${path}" 8192)" || return 1
		[[ -n "${line}" && "${line}" != *$'\n'* ]] || return 1
		[[ "${line}" == /* ]] || line="${BOX_GIT_DIR}/${line}"
		BOX_COMMON="$(realpath -e -- "${line}" 2>/dev/null)" || return 1
	fi
	[[ -d "${BOX_COMMON}" ]] && _git_box_is_git_dir "${BOX_COMMON}" || return 1
	for path in "${BOX_COMMON}/objects" "${BOX_COMMON}/refs"; do
		[[ ! -d "${path}" ]] || continue
		BOX_WHY="${path} is not a directory"
		return 1
	done

	if [[ "${top}" == *:* || "${top}" == *$'\n'* ]]; then
		BOX_WHY="its path contains a ':' or a newline, and a container cannot mount such a directory; rename it"
		return 1
	fi
	_git_box_pin top "${top}" || return 1
	if ! _git_box_within "${BOX_COMMON}" "${top}" || ! _git_box_within "${BOX_GIT_DIR}" "${top}"; then
		_git_box_vet "${BOX_COMMON}" || return 1
		_git_box_pin common "${BOX_COMMON}" || return 1
		_git_box_named_back "${top}" || return 1
		BOX_OUTSIDE=1
	fi
	_git_box_objects "${top}" || return 1
	if [[ -n "${BOX_OUTSIDE}" || ! -w "${BOX_COMMON}" || ! -w "${BOX_COMMON}/objects" ]]; then
		BOX_MODE=store
	fi
	BOX_KIND=repo BOX_TOP="${top}" BOX_WHY=""
}

# _git_box_objects <top> — set BOX_OBJECTS: the repository's object directory
# and its alternates, five levels deep as in git. They have to be in <top> or
# in BOX_COMMON. One that is gone is left out; git then reports what it misses.
_git_box_objects() {
	local -a level next
	local top="$1" depth dir line file real lines=0
	local -A visited=()
	BOX_WHY="its object directory leads outside the repository"
	real="$(realpath -e -- "${BOX_COMMON}/objects")" || return 1
	_git_box_within "${real}" "${top}" || _git_box_within "${real}" "${BOX_COMMON}" || return 1
	level=("${real}")
	for depth in 0 1 2 3 4 5; do
		next=()
		for dir in "${level[@]}"; do
			[[ -z "${visited["${dir}"]:-}" ]] || continue
			visited["${dir}"]=1
			BOX_OBJECTS+=("${dir}")
			file="${dir}/info/alternates"
			[[ -e "${file}" || -L "${file}" ]] || continue
			if ! line="$(_git_box_read_path "${file}" 65536)"; then
				BOX_WHY="${file} is not a regular file of paths"
				return 1
			fi
			while IFS= read -r line; do
				[[ -n "${line}" && "${line}" != '#'* ]] || continue
				lines=$((lines + 1))
				if [[ "${depth}" -eq 5 || "${lines}" -gt 64 ]]; then
					BOX_WHY="it borrows objects through too many alternates"
					return 1
				fi
				[[ "${line}" == /* ]] || line="${dir}/${line}"
				real="$(realpath -e -- "${line}" 2>/dev/null)" || continue
				if ! _git_box_within "${real}" "${top}" && ! _git_box_within "${real}" "${BOX_COMMON}"; then
					BOX_WHY="some of its objects are in another repository, ${real}, which RiotBox does not open"
					BOX_FIX_WHEN="If you made this clone with --shared or --reference, this makes it independent:"
					BOX_FIX="git -C $(git_box_word "${top}") repack -a -d && rm $(git_box_word "${BOX_COMMON}/objects/info/alternates")"
					return 1
				fi
				next+=("${real}")
			done <<<"${line}"
		done
		level=("${next[@]}")
		[[ ${#level[@]} -gt 0 ]] || return 0
	done
}

# git_box_user_config
#   git in the box should ignore, convert and sign off as the user's git does,
#   but their config can hold credentials and names programs. So copy a closed
#   list of plain values, in order. The ignore and attributes files they name
#   are copied too. gpg.program is for the host, which must not take a program's
#   name from the box; nothing in the box signs. Of the user's filters only the
#   names go along (GIT_BOX_IN/filters, NUL-terminated).
#   Conditions on the git directory's place are settled here, where the user's
#   paths exist; the others, on its branch and remotes, by the box's git. The
#   project decides those, so what they do to a signing setting, unless a later
#   line settles it, is listed in BOX_UNDECIDED: "<key> <condition> <value>",
#   tab-separated.
#   Reads the user's own config, never the project's. Settings from the
#   environment outrank the project's, so they are also in a file of their own,
#   GIT_BOX_IN/gitconfig-env, that git-box-guest.sh puts above it.
git_box_user_config() {
	local config_home="${XDG_CONFIG_HOME:-${HOME}/.config}" file below
	local -a files=() entries
	local -A filters=()
	_GIT_BOX_COPIES=0 _GIT_BOX_CONDITION="" _GIT_BOX_OWN="" BOX_UNDECIDED=()
	: >"${GIT_BOX_IN}/gitconfig"
	# git compares a condition with the real path of the git directory and with
	# the one through the links the user came by.
	_GIT_BOX_GIT_DIRS=()
	[[ -z "${BOX_GIT_DIR:-}" ]] || _GIT_BOX_GIT_DIRS+=("${BOX_GIT_DIR}")
	if [[ -n "${_GIT_BOX_NAMED:-}" && -n "${BOX_TOP:-}" && "${BOX_GIT_DIR:-}" == "${BOX_TOP}/.git" ]]; then
		below="${_GIT_BOX_DIR#"${BOX_TOP}"}"
		file="${_GIT_BOX_NAMED%"${below}"}"
		[[ "${file}" == "${BOX_TOP}" || ! "${file}" -ef "${BOX_TOP}" ]] || _GIT_BOX_GIT_DIRS+=("${file}/.git")
	fi
	# git knows where its system file is. Older ones cannot say.
	if ! file="$(git -C / var GIT_CONFIG_SYSTEM 2>/dev/null)"; then
		file=""
		[[ "${GIT_CONFIG_NOSYSTEM:-0}" != 0 ]] || file="${GIT_CONFIG_SYSTEM:-/etc/gitconfig}"
	fi
	files+=("${file}")
	if [[ -n "${GIT_CONFIG_GLOBAL+set}" ]]; then
		files+=("${GIT_CONFIG_GLOBAL}")
	else
		files+=("${config_home}/git/config" "${HOME}/.gitconfig")
	fi
	for file in "${files[@]}"; do
		_git_box_config_file "${file}" "${GIT_BOX_IN}/gitconfig" 0
	done
	: >"${GIT_BOX_IN}/gitconfig-env"
	if [[ ${#_GIT_BOX_ENVIRONMENT[@]} -gt 0 ]]; then
		entries=("${_GIT_BOX_ENVIRONMENT[@]}")
		_git_box_settings "" "${GIT_BOX_IN}/gitconfig-env" 0
		printf '[include]\n\tpath = gitconfig-env\n' >>"${GIT_BOX_IN}/gitconfig"
	fi
	: >"${GIT_BOX_IN}/filters"
	[[ ${#filters[@]} -eq 0 ]] || printf '%s\0' "${!filters[@]}" >"${GIT_BOX_IN}/filters"
	mkdir -p "${GIT_BOX_IN}/xdg/git"
	for file in ignore attributes; do
		_git_box_copy "${config_home}/git/${file}" "${GIT_BOX_IN}/xdg/git/${file}" || :
	done
}

git_box_own_setting() {
	printf '%s' "${_GIT_BOX_OWN}" | git -C / config -f - "$@"
}

# _git_box_signing <key> <value> — keep BOX_UNDECIDED for one signing setting.
_git_box_signing() {
	local line
	local -a others=()
	if [[ -n "${_GIT_BOX_CONDITION}" ]]; then
		BOX_UNDECIDED+=("$1"$'\t'"${_GIT_BOX_CONDITION}"$'\t'"$2")
		return 0
	fi
	for line in "${BOX_UNDECIDED[@]}"; do
		[[ "${line}" == "$1"$'\t'* ]] || others+=("${line}")
	done
	BOX_UNDECIDED=("${others[@]}")
}

# _git_box_copy <file> <copy> — copy one of the user's files, which may be a
# link into their dotfiles.
_git_box_copy() {
	local real
	real="$(realpath -e -- "$1" 2>/dev/null)" || return 1
	git_box_read "${real}" 1048576 >"$2" || {
		rm -f -- "$2"
		return 1
	}
}

# _git_box_config_file <file> <copy> <depth> — append a config file's allowed
# settings to <copy>.
_git_box_config_file() {
	local plain="${GIT_BOX_BASE}/config"
	local -a entries=()
	[[ -n "$1" && "$3" -le 10 ]] || return 0
	_git_box_copy "$1" "${plain}" || return 0
	mapfile -d '' -t entries < <(git -C / config -f "${plain}" --no-includes --list -z 2>/dev/null || :)
	_git_box_settings "$@"
}

# _git_box_settings <file> <copy> <depth> — the same for the caller's entries,
# which come from <file>, or from the environment when that is empty. There git
# takes no relative include. What holds whatever the project says also goes to
# _GIT_BOX_OWN, for git_box_own_setting: the same lines in the same order, with
# those of an include in its place.
_git_box_settings() {
	local file="$1" copy="$2" depth="$3" entry key name value text line outer="${_GIT_BOX_CONDITION}"
	for entry in "${entries[@]}"; do
		key="${entry%%$'\n'*}"
		name="${key##*.}"
		value="${entry#*$'\n'}"
		case "${key}" in
		user.name | user.email | author.* | committer.*) ;;
		core.autocrlf | core.eol | core.safecrlf | core.filemode | core.ignorecase | core.symlinks) ;;
		core.precomposeunicode | core.checkstat | core.trustctime | core.bigfilethreshold | core.quotepath) ;;
		core.hookspath | notes.rewriteref) ;;
		commit.gpgsign | user.signingkey | gpg.format | gpg.program | gpg.openpgp.program)
			if [[ "${entry}" == "${key}" ]]; then value=true; fi
			_git_box_signing "${key}" "${value}"
			;;
		init.templatedir) ;; # the host reads it
		init.defaultbranch | init.defaultobjectformat | init.defaultrefformat) ;;
		filter.?*.clean | filter.?*.smudge | filter.?*.process)
			name="${key#filter.}"
			filters["${name%.*}"]=1
			continue
			;;
		core.excludesfile | core.attributesfile | include.path | includeif.*.path)
			if [[ "${key}" == includeif.gitdir* ]]; then
				_git_box_condition "${file}" "${key}" || continue
				key=include.path
			fi
			# git expands "~/" and "~user/".
			if [[ "${value}" == "~"* ]]; then
				value="$(git -C / config --type=path --default "${value}" --get riotbox.path 2>/dev/null)" || continue
			fi
			# A relative ignore file is one in the project; the box has it.
			if [[ "${value}" == /* || "${key}" == include* ]]; then
				[[ "${value}" == /* || -n "${file}" ]] || continue
				[[ "${value}" == /* ]] || value="$(dirname -- "${file}")/${value}"
				_GIT_BOX_COPIES=$((_GIT_BOX_COPIES + 1))
				entry="${GIT_BOX_IN}/user-${_GIT_BOX_COPIES}"
				: >"${entry}"
				if [[ "${key}" == include* ]]; then
					[[ -n "${outer}" || "${key}" == include.path ]] || _GIT_BOX_CONDITION="$(git_box_clean "${key:10:-5}")"
					_git_box_config_file "${value}" "${entry}" "$((depth + 1))"
					_GIT_BOX_CONDITION="${outer}"
				else
					_git_box_copy "${value}" "${entry}" || : >"${entry}"
				fi
				value="${entry}"
			fi
			entry=""
			;;
		*) continue ;;
		esac
		# Written by hand to keep the order: `git config --add` would file a
		# later value under an earlier section, before an include it overrides.
		key="${key%.*}"
		if [[ "${key}" == *.* ]]; then
			_git_box_quote "${key#*.}"
			printf -v text '[%s "%s"]\n' "${key%%.*}" "${_GIT_BOX_QUOTED}"
		else
			printf -v text '[%s]\n' "${key}"
		fi
		if [[ "${entry}" == "${key}.${name}" ]]; then
			# A key without "=": true.
			printf -v line '\t%s\n' "${name}"
		else
			_git_box_quote "${value}"
			printf -v line '\t%s = "%s"\n' "${name}" "${_GIT_BOX_QUOTED}"
		fi
		printf '%s' "${text}${line}" >>"${copy}"
		[[ -n "${outer}" || "${key}" == include* ]] || _GIT_BOX_OWN+="${text}${line}"
	done
}

# _git_box_condition <config-file> <key>
#   Does an includeIf condition on the git directory hold, as git decides it?
#   git itself is asked, with an empty stand-in repository at the same path
#   below a directory of ours. The pattern is put below it as well.
_git_box_condition() {
	local condition="${2#includeif.}" keyword pattern root dir
	[[ "${condition}" == *:*.path ]] || return 1
	[[ -n "$1" || "${condition}" != *:./* ]] || return 1
	keyword="${condition%%:*}" pattern="${condition#*:}"
	pattern="${pattern%.path}"
	# shellcheck disable=SC2088 # the pattern's own tilde, expanded here
	case "${pattern}" in
	"~/"*) pattern="$(realpath -m -- "${HOME}")/${pattern#\~/}" ;;
	"~"*) pattern="$(git -C / config --type=path --default "${pattern}" --get riotbox.path 2>/dev/null)" || return 1 ;;
	./*) pattern="$(dirname -- "$(realpath -m -- "$1")" | sed 's/[][*?\\]/\\&/g')/${pattern#./}" ;;
	/*) ;;
	*) pattern="/**/${pattern}" ;;
	esac
	root="$(realpath -- "${GIT_BOX_BASE}")/place"
	pattern="$(sed 's/[][*?\\]/\\&/g' <<<"${root}")${pattern}"
	printf '[riotbox]\n\tholds = true\n' >"${GIT_BOX_BASE}/holds"
	_git_box_quote "${keyword}:${pattern}"
	printf '[includeIf "%s"]\n\tpath = holds\n' "${_GIT_BOX_QUOTED}" >"${GIT_BOX_BASE}/condition"
	for dir in "${_GIT_BOX_GIT_DIRS[@]}"; do
		mkdir -p "${root}${dir}/objects" "${root}${dir}/refs"
		echo "ref: refs/heads/none" >"${root}${dir}/HEAD"
		[[ "$(git -C / --git-dir="${root}${dir}" config -f "${GIT_BOX_BASE}/condition" --includes --get riotbox.holds 2>/dev/null)" != true ]] || return 0
	done
	return 1
}

# _git_box_quote <value> — set _GIT_BOX_QUOTED for use inside "..." in a config.
_git_box_quote() {
	_GIT_BOX_QUOTED="${1//\\/\\\\}"
	_GIT_BOX_QUOTED="${_GIT_BOX_QUOTED//\"/\\\"}"
	_GIT_BOX_QUOTED="${_GIT_BOX_QUOTED//$'\n'/\\n}"
}

# _git_box_template — copy the user's template directory for git init, if they
# have one, to GIT_BOX_IN/template. Its limits are far above what templates need.
_git_box_template() {
	local dir="" copy="${GIT_BOX_IN}/template" real sizes
	if [[ -n "${GIT_TEMPLATE_DIR+set}" ]]; then
		dir="${GIT_TEMPLATE_DIR}"
	else
		dir="$(git_box_own_setting --type=path --get init.templatedir)" || return 0
	fi
	mkdir "${copy}" || return 1
	[[ -n "${dir}" ]] || return 0
	# An x for anything but files, directories and links.
	if ! real="$(realpath -e -- "${dir}" 2>/dev/null)" ||
		! sizes="$(timeout 20 find "${real}" \( -type f -printf '%s\n' -o -type d -printf '0\n' -o -type l -printf '0\n' -o -printf 'x\n' \) 2>/dev/null | head -n 1001)" ||
		! awk '{ size += $1 } /x/ || NR > 1000 || size > 10485760 { exit bad = 1 } END { exit bad }' <<<"${sizes}" ||
		! timeout 60 cp -RP --preserve=mode -- "${real}/." "${copy}/" 2>/dev/null; then
		echo "  WARNING: cannot use your git template directory $(git_box_clean "${dir}"): it has to be readable, below" >&2
		echo "           10 MB and 1000 files, and hold only files, directories and links. git init goes on without it." >&2
		chmod -R u+rwX -- "${copy}" && rm -rf -- "${copy}" && mkdir "${copy}"
	fi
}

git_box_init_repo() {
	local identity
	local -a template=()
	_git_box_template || return 1
	[[ ! -d "${GIT_BOX_IN}/template" ]] || template=("--template=${GIT_BOX_IN}/template")
	BOX_KIND=repo BOX_TOP="$1" BOX_GIT_DIR="$1/.git" BOX_COMMON="$1/.git" BOX_MODE=project BOX_OUTSIDE="" BOX_BACK="" BOX_PINS=()
	_git_box_pin top "$1" || return 1
	IFS=$'\t' read -r _ identity _ <<<"${BOX_PINS[0]}"
	# The identity check is the one git-box-guest.sh makes.
	# shellcheck disable=SC2016 # expanded in the box
	git_box_run 300 -- bash -c 'umask "${GB_UMASK}" && cd -- "$1" && [[ "$(stat -c %d:%i .)" == "$2" ]] && exec git -c core.hooksPath=/dev/null -c core.fsmonitor=false init -q "${@:3}"' _ "$1" "${identity}" "${template[@]}"
}

git_box_run() {
	local limit="$1" path kind cover="" line home rc=0
	local -a env=() mounts=() flags=(--security-opt=label=disable)
	# More are added below for this run alone.
	local -a BOX_PINS=("${BOX_PINS[@]}")
	shift
	while [[ "$1" != -- ]]; do
		env+=("$1")
		shift
	done
	shift

	# keep-id and --user as libexec/launch.sh, which explains them.
	if [[ "$(basename -- "${CONTAINER_CMD}")" = podman ]]; then
		path="$(id -u)" kind="$(id -g)"
		flags+=("--userns=keep-id:uid=${path},gid=${kind}" --user "${path}:${kind}" --init=false --http-proxy=false)
		# podman would fill the tmpfs with what it covers.
		cover=":notmpcopyup"
	fi

	# Two mounts cannot share a place.
	[[ "${BOX_TOP}" == /tmp ]] || flags+=(--tmpfs /tmp)
	if [[ "${BOX_MODE}" == entry ]]; then
		mounts+=(-v "${BOX_COMMON}:${BOX_COMMON}:rw")
	else
		path=ro
		[[ "${BOX_MODE}" != project ]] || path=rw
		mounts+=(-v "${BOX_TOP}:${BOX_TOP}:${path}")
		[[ -z "${BOX_OUTSIDE}" ]] || mounts+=(-v "${BOX_COMMON}:${BOX_COMMON}:ro")
	fi
	if [[ "${BOX_MODE}" == linked ]]; then
		_git_box_writable || return 1
	fi
	for line in "${BOX_PINS[@]}"; do
		[[ "${BOX_MODE}" != entry || "${line}" != top$'\t'* ]] || continue
		printf '%s\n' "${line}"
	done >"${GIT_BOX_IN}/mounts"
	# A project such as $HOME can hold RiotBox's data: cover it.
	for path in "${RIOTBOX_DATA_ROOTS[@]:?}"; do
		path="$(realpath -e -- "${path}" 2>/dev/null)" || continue
		! _git_box_within "${path}" "${BOX_TOP}" || flags+=(--tmpfs "${path}${cover}")
	done
	mounts+=(-v "${GIT_BOX_IN}:${GIT_BOX_IN}:ro" -v "${GIT_BOX_OUT}:${GIT_BOX_OUT}:rw")
	# git fails on "~/" in a condition of the repository when there is no home. As
	# a parent of a mount it exists; inside of one it must not be made.
	home="$(realpath -m -- "${HOME}")"
	path="${home}"
	for kind in /tmp "${BOX_TOP}" "${BOX_COMMON}" "${GIT_BOX_BASE}"; do
		! _git_box_within "${kind}" "${home}" || path=""
		[[ "${kind}" == /tmp ]] || ! _git_box_within "${home}" "${kind}" || path=""
	done
	[[ -z "${path}" || "${path}" == *:* ]] || flags+=(--tmpfs "${path}${cover}")

	# --sig-proxy=false: the client dies of a signal itself and git_box_cleanup
	# removes the box, instead of a bash in there ignoring a Ctrl-C.
	# --pull=never: a missing image must not be looked up in a registry.
	# env -i: nothing of the image's environment, such as a PATH with wrappers
	# around git, or of the engine's reaches git.
	GIT_BOX_NAME="riotbox-gitbox-$$-${RANDOM}${RANDOM}"
	{
		timeout --foreground "${limit}" "${CONTAINER_CMD}" run --rm --name "${GIT_BOX_NAME}" --pull=never \
			--network=none --cap-drop=ALL --security-opt=no-new-privileges --read-only \
			--log-driver=none --sig-proxy=false "${flags[@]}" "${mounts[@]}" \
			--entrypoint=/usr/bin/env "${IMAGE_NAME}" -i \
			PATH=/usr/bin:/bin LC_ALL=C HOME="${home}" XDG_CONFIG_HOME="${GIT_BOX_IN}/xdg" \
			GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="${GIT_BOX_IN}/gitconfig" \
			GB_TOP="${BOX_TOP}" GB_GIT_DIR="${BOX_GIT_DIR}" GB_COMMON="${BOX_COMMON}" \
			GB_IN="${GIT_BOX_IN}" GB_OUT="${GIT_BOX_OUT}" GB_MODE="${BOX_MODE}" GB_BACK="${BOX_BACK}" \
			GB_BARE="$([[ "${BOX_KIND}" == repo ]] || echo 1)" GB_UMASK="$(umask)" \
			"${env[@]}" "$@" 2>&1 </dev/null || rc=$?
		printf '%s\n' "${rc}" >"${GIT_BOX_BASE}/rc"
	} | {
		if [[ -n "${GIT_BOX_PROGRESS:-}" ]]; then
			head -c 67108864 | while IFS= read -r line; do
				"${GIT_BOX_PROGRESS}" "${line}" || printf '%s\n' "${line}"
			done | head -c 65536 >"${GIT_BOX_LOG}"
		else
			head -c 65536 >"${GIT_BOX_LOG}"
		fi
		cat >/dev/null
	}
	rc="$(<"${GIT_BOX_BASE}/rc")"
	# With status 0 the box has ended and nothing can write to its output any
	# more. In any other case it may still be running.
	if [[ "${rc}" -ne 0 ]]; then _git_box_remove; fi
	GIT_BOX_NAME=""
	return "${rc}"
}

# _git_box_writable — mount what git writes in an outside repository, over the
# read-only mount of the whole. Adds to the caller's mounts and BOX_PINS. A
# repository without logs keeps none.
_git_box_writable() {
	local path
	local -a paths=("${BOX_COMMON}"/{objects,refs,logs,reftable})
	[[ "${BOX_GIT_DIR}" == "${BOX_COMMON}" ]] || paths+=("${BOX_GIT_DIR}"/{logs,reftable})
	for path in "${paths[@]}"; do
		[[ -e "${path}" || -L "${path}" ]] || continue
		_git_box_pin child "${path}" || return 1
		mounts+=(-v "${path}:${path}:rw")
	done
	path="${BOX_COMMON}/objects/info"
	_git_box_pin child "${path}" || return 1
	mounts+=(-v "${path}:${path}:ro")
}
