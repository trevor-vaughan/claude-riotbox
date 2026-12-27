#!/usr/bin/env bash
# The host sets every GB_ variable (SC2154). Where git's answer is read in a
# condition, no answer means no (SC2312).
# shellcheck disable=SC2154,SC2312
# ─────────────────────────────────────────────────────────────────────────────
# git-box-guest.sh — what every script in the git box starts with. Sourced
# INSIDE the box from GB_IN by the other git-box-*.sh scripts; never on the
# host. Reports through GB_OUT/messages, checks the mounts and sets git up.
#
# Env (set by git_box_run in scripts/lib/git-box.sh):
#   GB_TOP GB_GIT_DIR GB_COMMON  the worktree, its git dir, the common git dir
#   GB_BARE                      1: there is no worktree
#   GB_IN GB_OUT                 read-only input and the output directory
#   GB_MODE GB_BACK              BOX_MODE and BOX_BACK of git-box.sh
#   GB_UMASK                     the user's, for the files git makes
#
# Messages are records of NUL-terminated fields: a count, then that many
# fields, the first of which is the kind. The host owns every sentence, so
# nothing here can pass for one. `done` comes last. A problem with the project
# is reported (`fail`) with exit status 0; any other status means that the
# script itself broke.
#
# No program of the project runs here. A project names programs in its git
# config (filters, diff and merge drivers, fsmonitor, hooks) and can change it
# at any moment, so git does not read that config: it gets a copy of the
# settings in guest_config_wanted, made once, in a git dir of its own.
#
# Defines: say, fail, setting, READ_LIMIT, and the functions at the end.
# ─────────────────────────────────────────────────────────────────────────────
: "${GB_TOP:?}" "${GB_GIT_DIR:?}" "${GB_COMMON:?}" "${GB_IN:?}" "${GB_OUT:?}"

# Long enough for a huge tree, short enough that a FIFO planted where git reads
# a file ends the snapshot and not the user's patience.
# shellcheck disable=SC2034 # for the scripts that source this
READ_LIMIT=300

umask "${GB_UMASK:?}"
exec 3>"${GB_OUT}/messages" || exit 1
say() { printf '%s\0' "$#" "$@" >&3; }
fail() {
	say fail "$@"
	exit 0
}

# ── Before any git runs ──────────────────────────────────────────────────────
# The host chose these directories by path, and an agent could have swapped a
# link in before the engine mounted them. Here the mounts are fixed, so check
# that each is the directory the host saw, and that a repository outside the
# project still names the project as its checkout, in the same words.
while IFS=$'\t' read -r kind identity path; do
	found="$(stat -c '%d:%i' -- "${path}")" || fail moved "${path}"
	[[ "${found}" == "${identity}" ]] || fail moved "${path}"
	[[ "${kind}" == common ]] || continue
	back=""
	if [[ "${GB_GIT_DIR}" != "${GB_COMMON}" ]]; then
		[[ ! -f "${GB_GIT_DIR}/gitdir" || -L "${GB_GIT_DIR}/gitdir" ]] || back="$(<"${GB_GIT_DIR}/gitdir")"
	else
		for file in config.worktree config; do
			[[ -f "${path}/${file}" && ! -L "${path}/${file}" ]] || continue
			back="$(git config -f "${path}/${file}" --no-includes --get core.worktree)" || back=""
			[[ "${back}" != "${GB_BACK:?}" ]] || break
		done
	fi
	[[ "${back}" == "${GB_BACK:?}" ]] || fail moved "${path}"
done <"${GB_IN}/mounts"

# A link that leads out of the mounts dangles here. git takes a missing
# packed-refs or index for an empty one, and the snapshot would be incomplete
# without a word. A FIFO would block git for ever. /dev/null is an empty list.
for path in "${GB_GIT_DIR}"/{HEAD,index,commondir,config.worktree,info/sparse-checkout} \
	"${GB_COMMON}"/{config,packed-refs,shallow,info/exclude,info/attributes,objects/info/alternates}; do
	if [[ -L "${path}" && ! -e "${path}" ]]; then
		fail link "${path}"
	elif [[ -e "${path}" && ! -f "${path}" && ! ("${path}" == */info/* && "${path}" -ef /dev/null) ]]; then
		fail special "${path}"
	fi
done
for path in "${GB_COMMON}"/{info,logs,objects,refs,reftable,refs/heads,refs/tags,refs/notes,refs/riotbox,refs/riotbox/checkpoints} \
	"${GB_GIT_DIR}"/{info,logs}; do
	if [[ -L "${path}" && ! -e "${path}" ]]; then fail link "${path}"; fi
done
# The same for whatever else git may open there, also through a link: a pack or
# its index, an object, the commit graph, a reflog, a table of refs. Sockets do
# no harm, and git's own fsmonitor makes one.
special() {
	# Some of the paths are missing in most repositories.
	timeout 60 find -L "$@" \( -type p -o -type b -o -type c \) ! -samefile /dev/null -print -quit 2>/dev/null || :
}
mapfile -t paths <"${GB_IN}/objects"
found="$(special "${paths[@]}" "${GB_COMMON}"/{info,logs,refs,reftable} "${GB_GIT_DIR}"/{info,logs,refs,reftable,sharedindex.*})"
[[ -z "${found}" ]] || fail special "${found}"

# In mode entry git does not run in the repository, and the project is not here.
if [[ "${GB_MODE:-}" == entry ]]; then
	cd / || exit 1
	return 0
fi
cd -- "${GB_TOP}" || fail moved "${GB_TOP}"
# The files git reads in any directory of the worktree. Another FIFO there is
# none of git's business.
if [[ -z "${GB_BARE:-}" ]]; then
	found="$(timeout 60 find . -name .git -prune -o \( -name .gitignore -o -name .gitattributes \) \( -type p -o -type b -o -type c \) -print -quit 2>/dev/null)" || :
	[[ -z "${found}" ]] || fail special "${GB_TOP%/}/${found#./}"
fi

# ── git's settings ───────────────────────────────────────────────────────────
# The environment outranks every config file. Hooks and fsmonitor are off
# because a refusing hook or a watcher missing from the image must not cost the
# user the snapshot. A split index would write its shared half into .git.
export GIT_DIR="${GB_GIT_DIR}"
[[ -n "${GB_BARE:-}" ]] || export GIT_WORK_TREE="${GB_TOP}"
[[ "${GB_COMMON}" == "${GB_GIT_DIR}" ]] || export GIT_COMMON_DIR="${GB_COMMON}"
export GIT_NO_LAZY_FETCH=1 GIT_TERMINAL_PROMPT=0
# Both make git show other parents or another commit than an object names, so
# what is handed over would lack history. git opens the grafts file
# (.git/info/grafts by default) only when it is there.
export GIT_GRAFT_FILE=/nonexistent/grafts GIT_NO_REPLACE_OBJECTS=1
GIT_CONFIG_COUNT=0
setting() {
	export "GIT_CONFIG_KEY_${GIT_CONFIG_COUNT}=$1" "GIT_CONFIG_VALUE_${GIT_CONFIG_COUNT}=$2"
	export GIT_CONFIG_COUNT=$((GIT_CONFIG_COUNT + 1))
}
# First, so that those below win: what the user set in the environment.
setting include.path "${GB_IN}/gitconfig-env"
setting core.hooksPath /dev/null
setting core.fsmonitor false
setting core.splitIndex false
setting gc.auto 0
setting maintenance.auto false
setting advice.sparseIndexExpanded false
setting log.showSignature false
setting log.mailmap false
# Files that speed git up by saying what the objects or the worktree hold. An
# agent can write one that lies.
setting core.commitGraph false
setting core.multiPackIndex false
setting core.untrackedCache false
setting pack.useBitmaps false
setting pack.readReverseIndex false
# RiotBox reads what git prints and what it writes into a commit.
setting i18n.commitEncoding UTF-8
setting i18n.logOutputEncoding UTF-8
# It only makes git refuse a file, and with it the snapshot.
setting core.safecrlf false
# With a wrong answer git takes a new README for the readme it knows. So ask the
# file system, as git init does. A second name of HEAD would be a planted link.
names=("${GB_COMMON}"/[hH][eE][aA][dD])
if [[ "${#names[@]}" -eq 1 && "${GB_COMMON}/HEAD" -ef "${GB_COMMON}/hEAD" ]]; then
	setting core.ignorecase true
else
	setting core.ignorecase false
fi

# Reads HEAD and the config, so only a planted FIFO makes it slow.
timeout 20 git rev-parse --git-dir >/dev/null || fail repo

# guest_config_wanted <key> — does git here need this setting of the project's?
# An agent can set any of them. So a key is here only if git cannot do without
# it, and if a false value changes nothing that RiotBox reports, stores or
# restores, or nothing that the agent could not change without it. Nothing here
# is or leads to a program.
guest_config_wanted() {
	case "$1" in
	extensions.worktreeconfig) return 1 ;; # what it adds is in the copy already
	# How to read the repository. git refuses what it does not know; a wrong
	# value makes it fail, and the user's git with it.
	core.repositoryformatversion | extensions.* | core.bare) ;;
	# Some file systems have no executable bit, and without this every file on
	# them would look changed. A false value hides a change of that bit only.
	core.filemode) ;;
	# Some have no links, so git keeps each as a plain file that holds the target.
	# Without this it would go into the snapshot as one. A false value hides only
	# that such a file took the place of a link; what it holds is stored.
	core.symlinks) ;;
	# A checkout with converted line ends would look changed as a whole. A
	# tracked or untracked .gitattributes can do the same.
	core.autocrlf | core.eol) ;;
	# More ignore patterns and attributes, like .gitignore, .gitattributes and
	# the files in .git/info, which are the agent's to write as well.
	core.excludesfile | core.attributesfile) ;;
	# Says of a file that is not there that it was not deleted.
	core.sparsecheckout | core.sparsecheckoutcone) ;;
	# Whom the files that git writes into the repository belong to, and which
	# changes of a branch it logs. RiotBox does not read that log.
	core.sharedrepository | core.logallrefupdates) ;;
	# install-hooks tells where git looks for hooks. None runs here.
	core.hookspath) ;;
	# Who the user is in this project, and whether they sign. reown shows the
	# identity before it uses it, and a snapshot is listed without its author.
	user.name | user.email | user.useconfigonly | author.* | committer.* | commit.gpgsign) ;;
	# Whether notes follow a rewritten commit: reown warns, install-hooks sets it.
	notes.rewriteref) ;;
	# Conditions in the user's config can ask for a remote's URL. The other two
	# explain why objects are missing.
	remote.*.url | remote.*.promisor | remote.*.partialclonefilter) ;;
	*) return 1 ;;
	esac
}

# Everything the project's config says now, with its includes resolved. A
# config that is not there says nothing.
project_config="${GB_OUT}/project-config"
: >"${project_config}"
worktree_config=""
if [[ -f "${GB_COMMON}/config" ]]; then
	timeout 20 git config --local --includes -z --list >"${project_config}" || fail repo
fi
if [[ -f "${GB_GIT_DIR}/config.worktree" && "$(git config --local --includes --type=bool --get extensions.worktreeConfig)" == true ]]; then
	worktree_config=1
	timeout 20 git config --worktree --includes -z --list >>"${project_config}" || fail repo
fi

# The names of the filters in it. A file that one would change is stored as it
# is on disk: no filter runs, Git LFS's included. The image may lack the
# program, and a filtered snapshot restores only while the filter's own data is
# there. An LFS pointer needs .git/lfs, which the agent can delete.
declare -A filters=()

# write_guest_config <file> — write the wanted settings, and set filters.
write_guest_config() {
	local entry key name value
	while IFS= read -r -d '' entry; do
		key="${entry%%$'\n'*}"
		if [[ "${key}" == filter.*.@(clean|process|required) ]]; then
			# The name can be empty, or hold any character but a newline.
			key="${key#filter.}"
			filters["x${key%.*}"]=1
			continue
		fi
		guest_config_wanted "${key}" || continue
		name="${key##*.}" key="${key%.*}"
		if [[ "${key}" == *.* ]]; then
			value="${key#*.}" value="${value//\\/\\\\}"
			printf '[%s "%s"]\n' "${key%%.*}" "${value//\"/\\\"}"
		else
			printf '[%s]\n' "${key}"
		fi
		if [[ "${entry}" != *$'\n'* ]]; then
			# A key without "=": true.
			printf '\t%s\n' "${name}"
		else
			value="${entry#*$'\n'}" value="${value//\\/\\\\}" value="${value//\"/\\\"}"
			printf '\t%s = "%s"\n' "${name}" "${value//$'\n'/\\n}"
		fi
	done <"${project_config}" >"$1"
}

# private_git_dir <git-dir> <private>
#   Make a git dir that links to every part of the real one but the config. git
#   makes its lock files beside HEAD, where the real directory may be read-only,
#   so that is a copy: a branch update does not change it. In mode linked
#   packed-refs is one too, and what a deletion leaves in the real one is for
#   git-box-refs.sh unpack; elsewhere git follows the link and rewrites it.
private_git_dir() {
	local entry
	local -a links=()
	mkdir -- "$2" || return 1
	for entry in "$1"/* "$1"/.[!.]*; do
		[[ -e "${entry}" || -L "${entry}" ]] || continue
		case "${entry##*/}" in
		config | config.worktree | commondir | gitdir | *.lock) ;;
		# These are linked below, also when they are not there yet.
		info | logs) ;;
		HEAD) cp -a -- "${entry}" "$2/" || return 1 ;;
		packed-refs) [[ "${GB_MODE}" != linked ]] || cp -a -- "${entry}" "$2/" || return 1 ;;
		*) links+=("${entry}") ;;
		esac
	done
	links+=("$1/info" "$1/logs")
	[[ "${GB_MODE}" == linked ]] || links+=("$1/packed-refs")
	printf '%s\0' "${links[@]}" | xargs -0 ln -s -t "$2" --
}
# git makes this one with the first log, but not behind a link.
[[ "${GB_MODE}" != project || -e "${GB_COMMON}/logs" ]] || mkdir -- "${GB_COMMON}/logs" || fail step logs
private_git_dir "${GB_COMMON}" "${GB_OUT}/common" && write_guest_config "${GB_OUT}/common/config" || exit 1
GIT_DIR="${GB_OUT}/common"
if [[ "${GB_COMMON}" != "${GB_GIT_DIR}" ]]; then
	private_git_dir "${GB_GIT_DIR}" "${GB_OUT}/worktree" || exit 1
	GIT_DIR="${GB_OUT}/worktree" GIT_COMMON_DIR="${GB_OUT}/common"
	# git's ref code reads this file and not the variable.
	printf '%s\n' "${GIT_COMMON_DIR}" >"${GIT_DIR}/commondir" || exit 1
fi
rm -f -- "${project_config}"

# The filters of the user's own config are not here at all, but their names.
declare -A user_filters=()
while IFS= read -r -d '' key; do user_filters["x${key}"]=1; done <"${GB_IN}/filters"

# has_filter <value of the filter attribute>
#   Does the user's git, or the project's, pass such a file through a program?
#   Git LFS has a check of its own, lfs_unchanged.
has_filter() {
	[[ "$1" != lfs && (-n "${filters["x$1"]:-}" || -n "${user_filters["x$1"]:-}") ]]
}

# lfs_unchanged <path> <revision>
#   Is the file what the Git LFS pointer at <revision>:<path> names? An empty
#   revision means the index. LFS need not be installed for that.
lfs_unchanged() {
	local pointer
	pointer="$(git cat-file blob "$2:$1" 2>/dev/null | head -c 1024 | tr -d '\0')"
	[[ "${pointer}" == "version https://git-lfs.github.com/spec/v1"$'\n'* ]] &&
		[[ "${pointer}" =~ $'\n'"oid sha256:"([0-9a-f]{64}) ]] &&
		[[ "$(sha256sum <"$1")" == "${BASH_REMATCH[1]} "* ]]
}

# report_outside_config
#   git passes over a file that a config names and that is not there. Say which
#   ones the repository's config takes from outside the mounts, where the user's
#   git may find them:
#       outside <kind> <path> <identity>
#   kind is include, ignore or attributes; identity is 1 for an include that
#   could set the user.name or user.email in effect.
report_outside_config() {
	local -a includes=()
	local name_hidden="" email_hidden="" path
	_scan_config "${GB_COMMON}/config" 0
	[[ -z "${worktree_config}" ]] || _scan_config "${GB_GIT_DIR}/config.worktree" 0
	_scan_config "${GB_IN}/gitconfig-env" 0
	for path in "${includes[@]}"; do say outside include "${path}" "${name_hidden:-${email_hidden}}"; done
	_report_outside_file ignore core.excludesFile
	_report_outside_file attributes core.attributesFile
}
_report_outside_file() {
	local path
	path="$(git config --type=path --get "$2")" || return 0
	# A relative one is a file in the worktree, or in none.
	[[ "${path}" != /* ]] || _is_mounted "${path}" || say outside "$1" "${path}" ""
}
_is_mounted() {
	local path dir
	path="$(realpath -m -- "$1")"
	for dir in "${GB_TOP}" "${GB_COMMON}" "${GB_GIT_DIR}" "${GB_IN}"; do
		[[ "${path}/" != "${dir}/"* ]] || return 0
	done
	return 1
}

# _scan_config <file> <depth> — for report_outside_config, whose variables it
# sets. In git's order: a later setting overrides an earlier include.
_scan_config() {
	local file="$1" depth="$2" entry key value
	[[ -f "${file}" && "${depth}" -le 10 ]] || return 0
	while IFS= read -r -d '' entry; do
		key="${entry%%$'\n'*}" value="${entry#*$'\n'}"
		case "${key}" in
		user.name) name_hidden="" ;;
		user.email) email_hidden="" ;;
		include.path | includeif.*.path)
			[[ "${key}" == include.path ]] || _condition_holds "${file}" "${key}" || continue
			# shellcheck disable=SC2088 # git's own "~/", expanded here
			case "${value}" in
			"~/"*) value="${HOME}/${value#\~/}" ;;
			/* | "~"*) ;;
			*) value="$(dirname -- "${file}")/${value}" ;;
			esac
			if [[ "${value}" != "~"* ]] && _is_mounted "${value}"; then
				_scan_config "${value}" "$((depth + 1))"
			else
				includes+=("${value}")
				name_hidden=1 email_hidden=1
			fi
			;;
		*) ;;
		esac
	done < <(timeout 20 git config -f "${file}" --no-includes -z --list 2>/dev/null)
}

# _condition_holds <config-file> <includeif key> — git decides it, by where the
# project's git dir is.
_condition_holds() {
	local condition="${2#includeif.}" config="${GB_OUT}/condition"
	condition="${condition%.path}"
	# "./" is the directory of the file the condition is in.
	[[ "${condition}" != gitdir*:./* ]] || condition="${condition%%:*}:$(dirname -- "$(realpath -m -- "$1")")/${condition#*:./}"
	condition="${condition//\\/\\\\}"
	printf '[riotbox]\n\tholds = true\n' >"${config}.holds"
	printf '[includeIf "%s"]\n\tpath = condition.holds\n' "${condition//\"/\\\"}" >"${config}"
	[[ "$(GIT_DIR="${GB_GIT_DIR}" GIT_COMMON_DIR="${GB_COMMON}" GIT_CONFIG_GLOBAL="${config}" git config --get riotbox.holds 2>/dev/null)" == true ]]
}
