#!/usr/bin/env bash
# repo_commands is a subshell, and the functions for it run in there: they share
# its variables on purpose (SC2030, SC2031). What cannot be read is an answer, not
# a failure (SC2312).
# shellcheck disable=SC2030,SC2031,SC2312
# ─────────────────────────────────────────────────────────────────────────────
# scripts/lib/repo-commands.sh — list what a project's repository makes git run.
#
# RiotBox runs git on a project in a container (git-box.sh). The user's own git,
# their editor's and their prompt's included, runs on the host and obeys the
# repository's config and hooks, which a session can write. launch.sh lists them
# before and after a session and warns about what is new.
#
# A session can be cut short, and several can run on one project, so the list of
# the last look is kept in a file for each project, under RIOTBOX_STATE_ROOT,
# where no session can write. Every look reports what is new since the one
# before, whoever made it, and only then replaces the list. So whatever one
# launch finds in the project, another has not taken for normal in silence.
#
# A warning and not a barrier: a hostile session may find a way to silence it.
# It covers the repository, its worktrees, its
# submodules and any other repository in the project, with all that their
# settings lead git to: included files, whether their condition holds today or
# not, and the directory core.hooksPath names. It does not cover the script that
# a hook or a setting calls. So with husky, whose hooks in .husky/_ are always the
# same and call .husky/pre-commit, a change of that file stays silent, and so
# does a switch to a branch with another one. A project that keeps the hooks
# themselves under version control (.githooks) gets a line whenever a switch
# brings another version of one than the last look saw.
#
# A project can be made so that a look takes for ever, or all memory, or the whole
# disk. So a look is a process of its own, with a limit on each, and what it does
# in there does not have to be right for the launch to go on: only a look that
# comes to its end counts as complete. Any other gets a line that says so, which
# is never kept and so is a new one each time. Every loop in it asks _repo_late,
# to end in time with what it found, and not to be killed.
#
# When the whole project cannot be searched for repositories in
# _REPO_SEARCH_LIMIT, only its first levels are, and one line says that.
#
#   repo_commands <dir>   Print one line for each setting and hook, sorted.
#                         Safe to print on a terminal. Runs no git on the
#                         project: it copies each config file and has git parse
#                         the copy. What lies outside the project and its
#                         repository is named and never opened. A file it does
#                         not check, because it is a link, is too large, cannot
#                         be read or parsed, or is one too many, gets a line that
#                         says so, with a hash of what can be read: unchanged,
#                         it stays silent, and a session that makes one, or
#                         changes it, is reported. Fails when it could not
#                         look at all, or not write down what it saw. Says on
#                         stderr why a look broke off, unless a limit of its
#                         own ended it.
#   repo_commands_new <dir> <list> [<before>]
#                         Print the lines of <list>, from repo_commands, that
#                         the last look did not have, or that <before> lacks.
#                         Without either there is nothing to compare with.
#   repo_commands_keep <dir> <list>
#                         Make <list> the last look. To an incomplete one is
#                         added what the last look knew and it did not reach.
#   repo_commands_partial <list>
#                         Is <list> from an incomplete look?
#   repo_commands_shallow <list>
#                         Is it complete but for the search of deeper levels?
#   repo_commands_known <dir>
#                         Print the last look.
#
# Requires scripts/mount-projects.sh and CONTAINER_CMD, for git-box.sh. Runs in
# a subshell, because git-box.sh sets and unsets variables.
# ─────────────────────────────────────────────────────────────────────────────

_REPO_CONFIG_LIMIT=1048576
_REPO_FILES_LIMIT=2000
_REPO_BYTES_LIMIT=4194304
_REPO_SECONDS_LIMIT=20
_REPO_SEARCH_LIMIT=3
_REPO_OUTPUT_LIMIT=1048576
_REPO_PARTIAL="not all git configs and hooks could be looked at (too many, too large or too slow), so the rest is not checked"
_REPO_SHALLOW="the project is too large to search all of it for repositories, so only its first three levels are checked"

# _repo_file_hash <file> — a hash of a file's size and first part. Not cut
# short: a session could find two hooks with the same few digits, and swap one
# for the other in silence. Does not wait for a FIFO or follow a link.
_repo_file_hash() {
	{
		stat -c %s -- "$1" 2>/dev/null
		_git_box_bytes "$1" 67108864
	} | sha256sum | cut -d' ' -f1
}

repo_commands() (
	dir="$(cd -- "$1" 2>/dev/null && pwd -P)" || return 1
	declare -p PROJECT_PINS >/dev/null 2>&1 || declare -A PROJECT_PINS=()
	work="$(mktemp -d)" || return 1
	rc=0
	trap 'rm -rf -- "${work}"' EXIT
	set -o pipefail
	# In kilobytes. TERM can be ignored here, after a signal to launch.sh.
	# shellcheck disable=SC2016 # expands in the inner shell
	{ CONTAINER_CMD="${CONTAINER_CMD:-}" timeout -k 1 "$((_REPO_SECONDS_LIMIT + 5))" bash -c '
		ulimit -c 0; ulimit -f 65536; ulimit -d 1048576
		source "$1/../mount-projects.sh" && source "$1/repo-commands.sh" || exit 2
		_REPO_SECONDS_LIMIT="$2"
		_repo_look_project "$3" "$4" "$5" && printf "\n%s\n" "$5"
	' riotbox-look "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)" "${_REPO_SECONDS_LIMIT}" \
		"${dir}" "${PROJECT_PINS["${dir}"]:-}" "${work}" >"${work}/out" 2>"${work}/err" </dev/null || rc=$?; } 2>/dev/null
	# The last line says that it came to its end, and that there was room to write
	# so: on a full disk an empty output would look like nothing found.
	if [[ "$(stat -c %s -- "${work}/out")" -le "${_REPO_OUTPUT_LIMIT}" && "$(tail -n 1 -- "${work}/out")" == "${work}" ]]; then
		sed '$d' -- "${work}/out" >"${work}/shown" || return 1
	else
		head -c "${_REPO_OUTPUT_LIMIT}" -- "${work}/out" | sed '$d' >"${work}/shown" || return 1
		printf '\n%s\n' "${_REPO_PARTIAL}" >>"${work}/shown" || return 1
		_repo_broke_off
	fi
	terminal_clean text <"${work}/shown" | sed '/^$/d' | LC_ALL=C sort -u
)

# _repo_broke_off — for repo_commands, whose variables it uses: say why the look
# ended early. Status 1 and no message is a limit, which the list tells.
_repo_broke_off() {
	local how="" said
	case "${rc}" in
	0 | 1) ;;
	124) how=" (timed out)" ;;
	*) if [[ "${rc}" -gt 128 ]]; then how=" (killed by signal $((rc - 128)))"; else how=" (status ${rc})"; fi ;;
	esac
	said="$(tail -c 4096 -- "${work}/err" | tail -n 1 | terminal_clean line)"
	[[ -n "${how}${said}" ]] || return 0
	printf 'NOTE: the check of the git configs and hooks in %q ended early%s%s\n' "${dir}" "${how}" "${said:+: ${said}}" >&2
}

# _repo_look_project <dir> <identity> <work>
#   The process that looks: print the lines, in any order. Fails when it did not
#   get to see everything. <identity> is "<device>:<inode>" of the project when
#   the command started, if known, and <work> a directory of its own.
_repo_look_project() {
	local dir="$1" copy="$3/copy" refused="" odd="" project
	# shellcheck source=scripts/lib/git-box.sh disable=SC1091
	source "$(dirname "${BASH_SOURCE[0]}")/git-box.sh"
	resolve_data_roots
	# An agent that can write the parent directory could show a harmless one.
	if [[ -n "$2" && "$(stat -c '%d:%i' -- "${dir}" 2>/dev/null)" != "$2" ]]; then
		echo "the project is not the directory it was when this command started, so it is not checked"
		return 0
	fi
	git_box_locate "${dir}"
	[[ "${BOX_KIND}" != refused ]] || refused="the repository, which RiotBox does not open: $(git_box_clean "${BOX_WHY}")"
	if [[ "${BOX_KIND}" != refused && "${BOX_GIT_DIR}" != "${dir}"/* && "${BOX_TOP}" != "${dir}" ]] &&
		[[ -e "${dir}/.git" || -L "${dir}/.git" ]]; then
		odd=".git is there but is no repository that RiotBox recognises, so it is not checked"
	fi
	# A project without a repository of its own can hold others.
	if [[ -z "${BOX_COMMON}" || ! -d "${BOX_COMMON}" ]]; then BOX_GIT_DIR="${dir}/.git" BOX_COMMON="${dir}/.git"; fi
	project="${BOX_TOP:-${dir}}"
	: >"${copy}.all"
	[[ -z "${refused}${odd}" ]] || printf '%s\n' "${refused:-${odd}}"
	_repo_look
}

# _repo_look — for _repo_look_project, whose variables it and those below use.
# Fails when it was not complete.
_repo_look() {
	local hit file dot count=0 bytes=0 start="${SECONDS}" over="" late="" setting
	local -A looked=() repositories=()
	local -a tops=() hook_settings=() found=() what=()
	_repo_look_repository "${BOX_GIT_DIR}" "${project}"
	# The user's own setting can name a directory of each project.
	while IFS= read -r -d '' setting; do hook_settings+=("${setting}"); done < <(git -C / config --includes -z --get-all core.hooksPath 2>/dev/null)

	# Any other repository below: a submodule's, a worktree's or one of its own.
	# git status looks into the first by itself, wherever its .git leads. In a
	# directory that itself looks like a git directory, git needs no .git. Some
	# file systems take .GIT for .git.
	_repo_search
	for hit in "${found[@]}"; do
		! _repo_late || break
		dot="${hit%/*}"
		if [[ "${hit##*/}" == [hH]* ]]; then
			# As git tells a git directory from another one, or looser.
			[[ (-e "${dot}/HEAD" || -L "${dot}/HEAD") && (-e "${dot}/commondir" || (-x "${dot}/objects" && -x "${dot}/refs")) ]] || continue
			_repo_look_repository "${dot}" "${dot}"
			continue
		fi
		dot+="/.git" file="${dot}"
		if [[ -f "${dot}" ]]; then
			if ! file="$(_git_box_read_path "${dot}" 8192)" || [[ "${file}" != "gitdir: "* || "${file}" == *$'\n'* ]]; then
				printf '%q is not a .git file that RiotBox can read, so it is not checked (%s)\n' "$(_repo_name "${dot}")" "$(_repo_file_hash "${dot}")"
				continue
			fi
			file="${file#gitdir: }"
			[[ "${file}" == /* ]] || file="${dot%/*}/${file}"
		elif [[ ! -e "${dot}/HEAD" && ! -L "${dot}/HEAD" ]]; then
			continue # git does not take it for a repository
		fi
		_repo_look_repository "${file}" "${dot%/*}"
	done
	# Those that are not checked out now. The depth covers submodules of
	# submodules.
	what=(! -type d \( -name config -o -name config.worktree -o -name commondir -o -path '*/hooks/*' \))
	_repo_find 10 "${BOX_COMMON}/worktrees" "${BOX_COMMON}/modules" -maxdepth 8 || late=1
	for file in "${found[@]}"; do
		! _repo_late || break
		case "${file}" in
		*/hooks/*) _repo_look_hook "${file}" ;;
		*/commondir) _repo_look_repository "${file%/*}" "" ;;
		*) _repo_look_config "${file}" ;;
		esac
	done

	_repo_look_hook_settings
	if [[ -z "${late}" && -n "${over}" ]]; then
		# So that a change in what is left out is a change of this line.
		if file="$(set -o pipefail; LC_ALL=C sort -zu "${copy}.all" | timeout 5 xargs -0 stat --printf='%N %s %f %Z\n' -- 2>/dev/null | sha256sum | cut -d' ' -f1)" || [[ $? -eq 123 ]]; then
			printf '%s; the others are not checked (%s)\n' "${over}" "${file}"
		else
			late=1
		fi
	fi
	[[ -z "${late}" ]]
}

# _repo_late — is the time for this look up?
_repo_late() {
	[[ -n "${late}" || $((SECONDS - start)) -ge "${_REPO_SECONDS_LIMIT}" ]] || return 1
	late=1
}

# _repo_search — set found to what may belong to a repository in the project.
_repo_search() {
	local -a what=(\( -iname .git -prune -o -iname HEAD ! -type d \))
	! _repo_find "${_REPO_SEARCH_LIMIT}" "${project}" -xdev || return 0
	echo "${_REPO_SHALLOW}"
	_repo_find 10 "${project}" -xdev -maxdepth 3 || late=1
}

# _repo_find <seconds> <where, with find's options> — set found to what passes
# the tests in what, sorted, so that each look takes the same files first. Names
# each directory that cannot be listed but that git can use, as it knows the names
# in there. Fails when that is not all: for lack of time, because find was killed,
# or because it is more than bash can take in.
_repo_find() {
	local -a rc
	local -a hidden=(-type d ! -readable -executable -printf '!%p\0' -false)
	timeout "$1" find "${@:2}" \( "${hidden[@]}" \) -o "${what[@]}" -printf '.%p\0' 2>/dev/null | head -c 4194304 >"${copy}.found"
	rc=("${PIPESTATUS[@]}")
	# From a file, because bash reads a pipe byte by byte.
	LC_ALL=C sort -z -o "${copy}.found" -- "${copy}.found" && mapfile -d '' -t found <"${copy}.found" || return 1
	while [[ "${found[0]:-}" == "!"* ]] && ! _repo_late; do
		printf 'the directory %q cannot be listed, and git can still use what is in it\n' "$(_repo_name "$(realpath -ms -- "${found[0]#!}")")"
		found=("${found[@]:1}")
	done
	found=("${found[@]#.}")
	# find fails with 1 for a directory that it cannot read, which was named.
	[[ "${rc[0]}" -lt 124 && "${rc[1]}" -eq 0 && "$(stat -c %s -- "${copy}.found")" -lt 4194304 ]]
}

# _repo_count <file> — take note of a file to check. Fails for one that was
# checked before, and when there are too many.
_repo_count() {
	[[ -z "${looked["$1"]:-}" ]] && ! _repo_late || return 1
	looked["$1"]=1
	count=$((count + 1))
	printf '%s\0' "$1" >>"${copy}.all"
	[[ -n "${over}" || "${count}" -le "${_REPO_FILES_LIMIT}" ]] || over="more than ${_REPO_FILES_LIMIT} git configs and hooks"
	[[ -z "${over}" ]]
}

# _repo_inside <physical path> — is it in the project or its repository?
_repo_inside() {
	_git_box_within "$1" "${project}" || _git_box_within "$1" "${BOX_COMMON}" || _git_box_within "$1" "${BOX_GIT_DIR}"
}

# _repo_name <path> — print it as the repository or, with "./", the project
# knows it.
_repo_name() {
	case "$1" in
	"${BOX_COMMON}"/*) printf '%s\n' "${1#"${BOX_COMMON}/"}" ;;
	"${project}") echo ./ ;;
	"${project}"/*) printf './%s\n' "${1#"${project}/"}" ;;
	*) printf '%s\n' "$1" ;;
	esac
}

# _repo_look_repository <git dir> <top> — the configs and hooks of a repository
# whose worktree is <top>. Each of the two directories may be the common one.
_repo_look_repository() {
	local git_dir common line name
	git_dir="$(realpath -m -- "$1")"
	name="$(_repo_name "$(realpath -ms -- "$1")")"
	if ! _repo_inside "${git_dir}"; then
		printf 'the repository %q is outside the project and is not checked\n' "${name}"
		return 0
	fi
	[[ -z "$2" ]] || tops+=("$2")
	[[ -z "${repositories["${git_dir}"]:-}" ]] || return 0
	repositories["${git_dir}"]=1
	common="${git_dir}"
	if [[ -e "${git_dir}/commondir" || -L "${git_dir}/commondir" ]]; then
		if ! line="$(_git_box_read_path "${git_dir}/commondir" 8192)"; then
			printf '%q cannot be read, so it is not checked\n' "${name}/commondir"
			return 0
		fi
		[[ "${line}" == /* ]] || line="${git_dir}/${line}"
		common="$(realpath -m -- "${line}")"
		if ! _repo_inside "${common}"; then
			printf 'the repository %q is outside the project and is not checked\n' "${common}"
			common="${git_dir}"
		fi
	fi
	_repo_look_config "${common}/config"
	_repo_look_config "${common}/config.worktree"
	_repo_look_config "${git_dir}/config.worktree"
	_repo_look_hooks "${common}/hooks"
}

# _repo_look_hooks <dir> — every executable in it. Which of them git runs under
# what name differs between versions.
_repo_look_hooks() {
	local hook target
	local -a found=() what=(! -type d)
	[[ -d "$1" ]] || return 0
	target="$(realpath -m -- "$1")"
	if ! _repo_inside "${target}"; then
		printf 'the hooks directory %q leads to %q, outside the project, and is not checked\n' "$(_repo_name "$1")" "${target}"
		return 0
	fi
	# A link to a directory of hooks is one, so the "/.".
	_repo_find 10 "$1/." -maxdepth 1 || late=1
	for hook in "${found[@]}"; do
		! _repo_late || return 0
		_repo_look_hook "$1/${hook##*/}"
	done
}

# _repo_look_hook <file>
_repo_look_hook() {
	local name target note
	[[ -f "$1" && -x "$1" && "$1" != *.sample ]] || return 0
	_repo_count "$1" || return 0
	name="$(_repo_name "$1")"
	if [[ -L "$1" ]]; then
		# What it leads to is the hook, and can be a file of the project.
		target="$(realpath -m -- "$1")"
		if _repo_inside "${target}"; then note="$(_repo_file_hash "${target}")"; else note="outside the project, not checked"; fi
		printf 'hook %q -> %q (%s)\n' "${name}" "$(readlink -- "$1")" "${note}"
	else
		printf 'hook %q (%s)\n' "${name}" "$(_repo_file_hash "$1")"
	fi
}

# _repo_look_hook_settings — the directories that core.hooksPath names. A
# relative one is in each worktree that has the setting; so look in all.
_repo_look_hook_settings() {
	local value top path
	for value in "${hook_settings[@]}"; do
		for top in "${tops[@]}"; do
			! _repo_late || return 0
			if ! path="$(_repo_path "${value}" "${top}")" || ! _repo_inside "${path}"; then continue; fi
			[[ -d "${path}" && -z "${repositories["hooks ${path}"]:-}" ]] || continue
			repositories["hooks ${path}"]=1
			_repo_look_hooks "${path}"
		done
	done
}

# _repo_path <value> <base> — print the physical path that a path in a config
# stands for. Fails for one that only git can tell.
_repo_path() {
	local home
	# shellcheck disable=SC2088 # git's own "~/", expanded here
	case "$1" in
	"~/"*) realpath -m -- "${HOME}/${1#\~/}" ;;
	"~"*)
		home="${1%%/*}"
		home="$(getent passwd -- "${home#\~}" 2>/dev/null | cut -d: -f6)"
		[[ -n "${home}" ]] && realpath -m -- "${home}/${1#"${1%%/*}"}"
		;;
	"%("* | "") return 1 ;;
	/*) realpath -m -- "$1" ;;
	*) realpath -m -- "$2/$1" ;;
	esac
}

# _repo_look_config <file> — one line for each setting that makes git run
# something, in the file and those it includes. git goes ten levels deep, but
# from more than one file, so here each is read once, at any depth.
_repo_look_config() {
	local file="$1" name shown size copied entry key value note path target back long=""
	local -a entries=()
	[[ -e "${file}" || -L "${file}" ]] || return 0
	_repo_count "${file}" || return 0
	shown="$(_repo_name "${file}")"
	printf -v name '%q' "${shown}"
	if [[ -L "${file}" ]]; then
		target="$(realpath -m -- "${file}")"
		if _repo_inside "${target}"; then note="$(_repo_file_hash "${target}")"; else note="outside the project"; fi
		printf '%s is a link to %q and is not checked (%s)\n' "${name}" "$(readlink -- "${file}")" "${note}"
		return 0
	fi
	[[ ! -f "${file}" || ! -r "${file}" || -s "${file}" ]] || return 0
	# One byte more than is accepted, to tell the two apart.
	if ! git_box_read "${file}" "$((_REPO_CONFIG_LIMIT + 1))" >"${copy}"; then
		printf '%s cannot be read, so it is not checked\n' "${name}"
		return 0
	fi
	size="$(stat -c %s -- "${file}" 2>/dev/null)" || size=0
	if [[ "${size}" -gt "${_REPO_CONFIG_LIMIT}" ]]; then
		printf '%s is larger than %s bytes, so it is not checked (%s)\n' "${name}" "${_REPO_CONFIG_LIMIT}" "$(_repo_file_hash "${file}")"
		return 0
	fi
	# git and we may read a line with a NUL in it differently.
	copied="$(stat -c %s -- "${copy}")"
	[[ "${copied}" -ge "${size}" ]] ||
		printf '%s holds a NUL, so it is not fully checked (%s)\n' "${name}" "$(_repo_file_hash "${file}")"
	bytes=$((bytes + size))
	if [[ "${bytes}" -gt "${_REPO_BYTES_LIMIT}" ]]; then
		over="more than ${_REPO_BYTES_LIMIT} bytes of git configs"
		return 0
	fi
	# git repeats the name of a section for each setting in it, so a small file
	# can make a list of gigabytes.
	git -C / config -f "${copy}" --no-includes --list -z 2>/dev/null | head -c 4194304 >"${copy}.list"
	copied="${PIPESTATUS[0]}"
	if [[ "$(stat -c %s -- "${copy}.list")" -ge 4194304 ]]; then
		printf '%s has settings of over 4 MB in all, so it is not fully checked (%s)\n' "${name}" "$(_repo_file_hash "${file}")"
	elif [[ "${copied}" -ne 0 ]]; then
		printf '%s cannot be parsed, so it is not fully checked (%s)\n' "${name}" "$(_repo_file_hash "${file}")"
	fi
	# Read before an include is followed, which uses the same copy.
	mapfile -d '' -t entries <"${copy}.list"
	for entry in "${entries[@]}"; do
		! _repo_late || return 0
		# bash takes a minute to split one of 300 KB.
		if [[ "${#entry}" -gt 8192 ]]; then
			[[ -n "${long}" ]] || printf '%s has a setting of over 8 KB, so it is not fully checked (%s)\n' "${name}" "$(_repo_file_hash "${file}")"
			long=1
			continue
		fi
		key="${entry%%$'\n'*}" value="" note="" path=""
		case "${key}" in
		core.fsmonitor | core.hookspath | core.sshcommand | core.editor | core.pager | core.askpass) ;;
		core.gitproxy | core.alternaterefscommand | core.worktree | gc.recentobjectshook | hook.*.command) ;;
		include.path | includeif.*.path | alias.* | pager.* | filter.*.clean | filter.*.smudge | filter.*.process) ;;
		diff.external | diff.*.command | diff.*.textconv | merge.*.driver | interactive.difffilter) ;;
		difftool.*.cmd | difftool.*.path | mergetool.*.cmd | mergetool.*.path | guitool.*.cmd) ;;
		man.*.cmd | man.*.path | browser.*.cmd | browser.*.path | tar.*.command | sendemail.*) ;;
		gpg.program | gpg.*.program | gpg.ssh.defaultkeycommand | credential.helper | credential.*.helper) ;;
		sequence.editor | trailer.*.command | trailer.*.cmd | uploadpack.packobjectshook) ;;
		imap.tunnel | instaweb.httpd) ;;
		remote.*.uploadpack | remote.*.receivepack | remote.*.vcs | submodule.*.update | protocol.allow | protocol.*.allow) ;;
		lfs.customtransfer.*.path | lfs.extension.*.clean | lfs.extension.*.smudge) ;;
		*) continue ;;
		esac
		[[ "${entry}" == "${key}" ]] || value="${entry#*$'\n'}"
		case "${key}" in
		include.path | includeif.*.path)
			if ! path="$(_repo_path "${value}" "${file%/*}")"; then
				note=" (not checked)" path=""
			elif ! _repo_inside "${path}"; then
				note=" (outside the project, not checked)" path=""
			fi
			;;
		core.hookspath)
			hook_settings+=("${value}")
			# In a worktree other than the project's a relative one can lead
			# elsewhere, but not out of the project without a link.
			if ! target="$(_repo_path "${value}" "${project}")"; then
				note=" (not checked)"
			elif ! _repo_inside "${target}"; then
				note=" (outside the project, not checked)"
			fi
			;;
		core.worktree)
			# The repository's hooks can be in there. git sets this in each
			# submodule, whose .git names the repository in turn.
			if [[ "${file##*/}" == config || "${file##*/}" == config.worktree ]] &&
				target="$(_repo_path "${value}" "${file%/*}")" && _git_box_within "${target}" "${project}"; then
				tops+=("${target}")
				if back="$(_git_box_read_path "${target}/.git" 8192)" && [[ "${back}" == "gitdir: "* ]] &&
					back="$(_repo_path "${back#gitdir: }" "${target}")" && [[ "${back}" == "$(realpath -m -- "${file%/*}")" ]]; then
					continue
				fi
			fi
			;;
		*) ;;
		esac
		[[ "${shown}" == config ]] || printf '%s: ' "${name}"
		# A key without "=" means true.
		if [[ "${entry}" == "${key}" ]]; then printf '%q\n' "${key}"; else printf '%q=%q%s\n' "${key}" "${value}" "${note}"; fi
		[[ -z "${path}" ]] || _repo_look_config "${path}"
	done
}

# _repo_commands_file <dir> — where the last look at a project is kept. Its name
# starts with a dot, so it is no session.
_repo_commands_file() {
	local key
	key="$(printf '%s' "$1" | sha256sum)"
	# shellcheck disable=SC2154 # resolve_data_roots sets it
	printf '%s/.git-commands/%s\n' "${RIOTBOX_STATE_ROOT}" "${key%% *}"
}

# comm wants the order that repo_commands sorts in.
repo_commands_new() {
	local file known="${3:-}"
	file="$(_repo_commands_file "$1")"
	if [[ -f "${file}" ]]; then
		if [[ $# -lt 3 ]]; then
			known="$(<"${file}")"
		else
			known="$(LC_ALL=C comm -12 "${file}" <(printf '%s\n' "${known}"))"
		fi
	elif [[ $# -lt 3 ]]; then
		return 0
	fi
	LC_ALL=C comm -13 <(printf '%s\n' "${known}") <(printf '%s\n' "$2")
}

repo_commands_partial() {
	grep -qxF -e "${_REPO_PARTIAL}" -e "${_REPO_SHALLOW}" <<<"$1"
}

repo_commands_shallow() {
	grep -qxF -e "${_REPO_SHALLOW}" <<<"$1" && ! grep -qxF -e "${_REPO_PARTIAL}" <<<"$1"
}

repo_commands_known() {
	cat -- "$(_repo_commands_file "$1")" 2>/dev/null
}

# Renamed into place: another launch reads the old list or the new one.
repo_commands_keep() {
	local file new list="$2" known at="^(hook |the repository |the hooks directory |the directory )?([\$]')?[.]/"
	file="$(_repo_commands_file "$1")"
	mkdir -p -- "${file%/*}" 2>/dev/null && chmod 700 -- "${file%/*}" &&
		new="$(mktemp "${file}.XXXXXX" 2>/dev/null)" || return 1
	# shellcheck disable=SC2310 # an answer
	if repo_commands_partial "${list}" && known="$(repo_commands_known "$1")" && [[ "${#known}" -le 4194304 ]]; then
		# What a shallow look reaches and did not see is gone. If it were kept, it
		# could come back in silence.
		# shellcheck disable=SC2310 # an answer
		if repo_commands_shallow "${list}"; then
			known="$(LC_ALL=C grep -E "${at}([^/]+/){3}" <<<"${known}" | LC_ALL=C grep -viE "${at}([^/]+/){0,2}[.]git/")" || known=""
		fi
		list="$(printf '%s\n' "${known}" "${list}" | LC_ALL=C sort -u)"
	fi
	list="$(grep -vxF -e "${_REPO_PARTIAL}" <<<"${list}")" || list=""
	if ! printf '%s\n' "${list}" >"${new}" || ! mv -f -- "${new}" "${file}"; then
		rm -f -- "${new}"
		return 1
	fi
}
