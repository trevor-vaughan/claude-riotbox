#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# riotbox reown — Rewrite the agent's commits to use your identity.
#
# After a riotbox run, the agent's commits carry its generic identity
# ("LLM (riotbox)" <llm@riotbox>). This rewrites the author and committer on
# those commits to your git name and email, so the history looks like yours,
# keeping the Co-Authored-By trailer. A commit counts as the agent's when its
# author OR its committer is the agent (a rebase, amend or cherry-pick leaves
# the agent as committer only).
#
# Older RiotBox versions used other identities; their commits are recognised
# too: claude@riotbox, llm@localhost, riotbox@local.
#
# A backup tag is created before rewriting so you can verify the result
# and easily restore if needed. If GPG signing is enabled the rewritten
# commits are re-signed; the list you confirm then also names the files
# that each of them changes.
#
# Usage:
#   riotbox reown [<since-ref>] [--force]
#
#   riotbox reown                          # rewrite all of the agent's commits
#   riotbox reown <since-ref>              # rewrite since a specific ref
#   riotbox reown --force                  # skip confirmation prompt
#   riotbox reown --help                   # print this text
#
# Without a terminal to confirm on, --force is required.
# Refuses to run while tracked files have uncommitted changes (even with
# --force), because they would not be part of the commits you take over.
# Your name/email are read from your git config.
# Requires: git-filter-repo (pip install git-filter-repo)
# ─────────────────────────────────────────────────────────────────────────────
#
# Maintainers: container identities live in CONTAINER_EMAILS below and must
# match hooks/pre-push.
#
# git never runs on the repository here: its config and hooks are the agent's to
# write. It runs in the git box (scripts/lib/git-box.sh), in three steps of
# scripts/lib/git-box-reown.sh:
#   inspect   what is there; read-only
#   rewrite   git-filter-repo with a mailmap, in a scratch repository;
#             the project is still read-only
#   apply     one transaction: backup tag, branch and attribution notes
# This script asks between the last two. Nothing is written before `apply`, so a
# failure, a declined prompt or a Ctrl-C leaves everything as it was.
#
# Signing happens here, with the user's keyring and without a repository. The
# rewritten commits come out of the box as raw objects, and with them the ones
# they were made from. An ID is the hash of its commit, so the latter are what
# the user reviewed under the IDs listed. Each new commit must have the tree, the
# parents, the author and the message of its old one, but for the identity this
# script puts in; then it is signed and handed back. The files listed for a
# commit are the box's answer. Whether to sign, with which key and by which
# program is decided here, from the user's own config only. The name and address
# may come from the repository's, which people use for that; they are shown.
#
# Functions here return their verdict, so testing one in a condition is its use
# (SC2310); output that cannot be read counts as empty and is refused by the
# check that follows (SC2312). git_box_task calls the ones that take a message
# (SC2317).
# shellcheck disable=SC2310,SC2312,SC2317
set -euo pipefail

# Container identities that get rewritten. The first entry is the current
# primary (matches the Containerfile); the rest are legacy identities still
# present in older history. To recognise a new identity, append it here.
CONTAINER_EMAILS=(
	"llm@riotbox"    # current primary — matches Containerfile
	"claude@riotbox" # legacy: pre-rename, Claude-specific identity
	"llm@localhost"  # legacy: pre-domain-rename
	"riotbox@local"  # legacy: oldest squash-merge identity (pre-ff-only fix)
)

# Anchored ERE alternation: matches exactly one container email (a whole
# `%ae` / `%ce` field), never a longer address containing one.
EMAIL_REGEX="^($(
	IFS='|'
	echo "${CONTAINER_EMAILS[*]}"
))\$"

# ── Help ─────────────────────────────────────────────────────────────────────
# Handled before any dependency or repository check so it works anywhere.
# Prints this file's header comment (everything between the two rule lines).

for arg in "$@"; do
	if [[ "${arg}" == "--help" || "${arg}" == "-h" ]]; then
		sed -n '3,/^# ─/{/^# ─/d;s/^# \{0,1\}//;p;}' "${BASH_SOURCE[0]}"
		exit 0
	fi
done

# ── Dependency check ─────────────────────────────────────────────────────────

if ! LAUNCHER="$(command -v git-filter-repo)"; then
	echo "ERROR: git-filter-repo is not installed." >&2
	echo "Install it with:  pip install git-filter-repo" >&2
	exit 1
fi

# ── Parse arguments ──────────────────────────────────────────────────────────

FORCE=false
REF_ARG=""
for arg in "$@"; do
	case "${arg}" in
	--force | -f) FORCE=true ;;
	-*)
		echo "ERROR: Unknown option '${arg}'." >&2
		echo "Usage: riotbox reown [<since-ref>] [--force]" >&2
		exit 1
		;;
	*) REF_ARG="${arg}" ;;
	esac
done

ROOT_DIR="$(cd "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/.." && pwd)"
# shellcheck source=scripts/mount-projects.sh
source "${ROOT_DIR}/scripts/mount-projects.sh"
# shellcheck source=scripts/lib/git-box.sh
source "${ROOT_DIR}/scripts/lib/git-box.sh"
resolve_data_roots

# WORK holds what goes from one box to the next, after each check.
WORK=""
clean_up() {
	git_box_cleanup
	[[ -z "${WORK}" ]] || rm -rf -- "${WORK}"
}
trap clean_up EXIT
trap 'echo >&2; echo "Interrupted; nothing was changed." >&2; exit 130' INT
trap 'exit 143' TERM
# ── What is there ────────────────────────────────────────────────────────────

here="$(pwd -P)" named="$(pwd)"
# Host git must not find the project here.
cd /
git_box_locate "${here}" "${named}"
IDENTITY="${BOX_IDENTITY}"
if [[ "${BOX_KIND}" == none ]]; then
	echo "ERROR: not inside a git repository." >&2
	echo "  CWD: ${here}" >&2
	exit 1
fi
if [[ "${BOX_KIND}" != repo ]]; then
	echo "ERROR: ${here}: $(git_box_clean "${BOX_WHY:-there is no worktree here}")." >&2
	git_box_show_fix >&2
	exit 1
fi
TOP="${BOX_TOP}"
# Before any work: a rewrite that cannot be written back is wasted.
if ! git_box_allow_write ""; then
	echo "ERROR: $(git_box_clean "${BOX_WHY}")." >&2
	exit 1
fi

# ── git-filter-repo for the box ──────────────────────────────────────────────
# The agent can write a git-filter-repo, a Python or a module of its own, and an
# active virtualenv or a relative PATH entry leads into the project. So nothing
# in there is run or used to find the real one.

# in_project <path> — can the agent have put this file there? A link counts by
# where it is and by where it leads, and so does the directory: Python takes its
# modules from beside the link it was started by.
in_project() {
	local path
	for path in "$(realpath -ms -- "$1")" "$(realpath -m -- "$1")" "$(realpath -m -- "$(dirname -- "$1")")"; do
		[[ -n "${path}" ]] && ! git_box_in_project "${path}" || return 0
	done
	return 1
}

# outside_path — print PATH without the directories in the project.
outside_path() {
	local dir kept=""
	local -a dirs=()
	IFS=: read -r -d '' -a dirs < <(printf '%s:\0' "${PATH}")
	for dir in "${dirs[@]}"; do
		if [[ "${dir}" == /* ]] && ! in_project "${dir}/."; then kept+="${kept:+:}${dir}"; fi
	done
	printf '%s\n' "${kept}"
}

# launcher_python <launcher> — print the Python that runs a launcher, or fail
# when it is something else, such as the shell shim of a version manager.
launcher_python() {
	local first second word
	local -a words=()
	{
		IFS= read -r first && IFS= read -r second
	} < <(tr -d '\0' <"$1") || return 1
	if [[ "${first}" == '#!/bin/sh' && "${second}" == "'''exec' "* ]]; then
		# pip's form for a path that is too long for a #! line or has a space.
		word="${second#"'''exec' "}"
		# shellcheck disable=SC2016 # as pip writes it
		word="${word%' "$0" "$@"'}"
		word="${word#\"}"
		words=("${word%\"}")
	elif [[ "${first}" == '#!'* ]]; then
		read -r -a words <<<"${first#\#!}"
	fi
	if [[ "${words[0]:-}" == */env ]]; then
		words=("${words[@]:1}")
		[[ "${words[0]:-}" != -S ]] || words=("${words[@]:1}")
	fi
	[[ "${words[0]:-}" =~ (^|/)(python|pypy)[0-9.]*$ ]] || return 1
	command -v -- "${words[0]}"
}

# module_file <python> — print where this Python has git_filter_repo, without
# loading it. -E: PYTHONPATH can name the project.
module_file() {
	(cd / && "$1" -E -c 'import importlib.util; print(importlib.util.find_spec("git_filter_repo").origin)' 2>/dev/null)
}

# filter_repo_file — print the path of git-filter-repo itself. pip installs a
# small launcher that imports it; the Python that launcher names knows where it
# is. Behind a shim, the Python on PATH or pyenv does.
filter_repo_file() {
	local launcher python file
	local -a launchers=()
	PATH="$(outside_path)"
	launcher="$(command -v git-filter-repo)" && launchers+=("${launcher}")
	launcher="$(cd / && pyenv which git-filter-repo 2>/dev/null)" && launchers+=("${launcher}")
	for launcher in "${launchers[@]}"; do
		if in_project "${launcher}" || [[ ! -f "${launcher}" ]]; then continue; fi
		if grep -q '^class RepoFilter' "${launcher}"; then
			readlink -f -- "${launcher}"
			return 0
		fi
		python="$(launcher_python "${launcher}")" || python="$(command -v python3)" || continue
		if in_project "${python}" || ! file="$(module_file "${python}")"; then continue; fi
		if [[ -f "${file}" ]] && ! in_project "${file}"; then
			printf '%s\n' "${file}"
			return 0
		fi
	done
	return 1
}
if ! FILTER_REPO="$(filter_repo_file)"; then
	{
		echo "ERROR: cannot find the git_filter_repo module behind $(git_box_clean "${LAUNCHER}")."
		echo "A copy inside the project does not count, because the agent can change it."
		echo "If that file is a version manager's shim or a wrapper, put the real script on PATH before it,"
		echo "or install the module for the python3 on PATH, outside the project:"
		echo "  python3 -m pip install --force-reinstall git-filter-repo"
	} >&2
	exit 1
fi

git_box_require
if ! git_box_temp_parent; then
	echo "ERROR: $(git_box_clean "${BOX_WHY}")." >&2
	exit 1
fi
if ! WORK="$(mktemp -d "${GIT_BOX_TEMP}/.reown.XXXXXX" 2>/dev/null)"; then
	echo "ERROR: cannot create temporary files (is ${GIT_BOX_TEMP} writable?)." >&2
	exit 1
fi

YOUR_NAME="" YOUR_EMAIL="" SIGN="" SIGN_ASKED="" SIGNING_KEY="" GPG_FORMAT="" BRANCH="" TIP=""
BASE="" BASE_SHORT="" BASE_SUBJECT="" DIRTY="" FILTER="" FILTERED="" FILTERED_COUNT=0 PROJECT_FILTER="" HIDDEN_INCLUDE="" ALREADY_PUSHED=false STASHED="" NOTES_UNCOVERED="" LENGTH=0
# Newest first. SHOWN is the line for the user, AGENT whether it is the agent's,
# SHORT the start of the ID, as long as git makes it.
OIDS=()
declare -A SHOWN=() AGENT=() SHORT=()

# short_id <object-id> <git's short form> — of the latter only the length counts.
short_id() {
	local length="${#2}"
	[[ "${length}" -ge 7 && "${length}" -le 64 ]] || length=7
	printf '%s\n' "${1:0:length}"
}

# undecided_signing
#   Print the lines of BOX_UNDECIDED that could change whether or how this run
#   signs. Which one holds depends on the branch or the remotes, and those are
#   the agent's to change.
undecided_signing() {
	local line key value own
	for line in "${BOX_UNDECIDED[@]}"; do
		IFS=$'\t' read -r key _ value <<<"${line}"
		if [[ "${key}" == commit.gpgsign ]]; then
			own="${SIGN:+true}"
			value="$(git -C / config --type=bool --default "${value}" --get riotbox.sign 2>/dev/null)" || value=""
			[[ "${value}" != false ]] || value=""
		else
			[[ -n "${SIGN}" ]] || continue
			own="$(git_box_own_setting --get "${key}")" || own=""
		fi
		[[ "${value}" == "${own}" ]] || printf '%s\n' "${line}"
	done
}

# inspected <kind> <field>... — one message of the inspecting box.
inspected() {
	case "$1" in
	identity) YOUR_NAME="${2:-}" YOUR_EMAIL="${3:-}" ;;
	signing) [[ -n "${SIGN}" || "${2:-}" != true ]] || SIGN_ASKED=1 ;;
	outside)
		# A file that is not there is not in use by the user's git either.
		if [[ "${2:-}" == include && "${4:-}" == 1 && -z "${HIDDEN_INCLUDE}" ]] && git_box_exists "${3:-}"; then HIDDEN_INCLUDE="$3"; fi
		;;
	filtered)
		[[ -n "${FILTERED}" ]] || FILTER="${2:-}" FILTERED="${3:-}"
		[[ -z "${4:-}" || -n "${PROJECT_FILTER}" ]] || PROJECT_FILTER="${2:-}"
		FILTERED_COUNT=$((FILTERED_COUNT + 1))
		;;
	branch) BRANCH="${2:-}" TIP="${3:-}" ;;
	base)
		[[ "${2:-}" =~ ^[0-9a-f]{40,64}$ ]] || return 0
		BASE="$2" BASE_SHORT="$(short_id "$2" "${3:-}")" BASE_SUBJECT="${4:-}"
		;;
	commit)
		[[ "${2:-}" =~ ^[0-9a-f]{40,64}$ ]] || return 0
		OIDS+=("$2")
		SHORT["$2"]="$(short_id "$2" "${3:-}")"
		AGENT["$2"]="${4:-}"
		SHOWN["$2"]="${6:-}"$'\t'"${5:-}"
		;;
	state)
		case "${2:-}" in
		dirty | dirty-unknown) DIRTY="$2" ;;
		pushed) ALREADY_PUSHED=true ;;
		stash) STASHED=1 ;;
		notes-uncovered) NOTES_UNCOVERED=1 ;;
		*) ;;
		esac
		;;
	*) ;;
	esac
}

# box_failed — print BOX_WHY as an error and exit. A caller that has its own
# words for a kind of failure checks GIT_BOX_FAIL first.
box_failed() {
	echo "ERROR: $(git_box_clean "${BOX_WHY}")." >&2
	exit 1
}

mode="${BOX_MODE}"
git_box_read_only
inspect_ok=1
git_box_prepare || box_failed
[[ "$(git_box_own_setting --type=bool --get commit.gpgsign)" != true ]] || SIGN=1
SIGNING_KEY="$(git_box_own_setting --get user.signingkey)" || SIGNING_KEY=""
GPG_FORMAT="$(git_box_own_setting --get gpg.format)" || GPG_FORMAT=""
UNDECIDED="$(undecided_signing)"
git_box_task 600 inspected git-box-reown.sh GB_EMAILS="${EMAIL_REGEX}" -- inspect "${REF_ARG}" || inspect_ok=""

if [[ -z "${inspect_ok}" && ! "${GIT_BOX_FAIL}" =~ ^(detached|unborn|bad-ref|none)$ ]]; then
	box_failed
fi

# The file is one the repository's config names, so an agent may have chosen it:
# it is not read. Not even --force goes on with a name that may be the wrong one.
if [[ -n "${HIDDEN_INCLUDE}" ]]; then
	{
		echo "ERROR: this repository's git config includes $(git_box_clean "${HIDDEN_INCLUDE}"),"
		echo "which is outside the project, so RiotBox does not read it. It could set your name and address."
		echo "Set them in the repository itself (below the include, if its config has a [user] section already):"
		echo "  git -C $(git_box_word "${BOX_TOP}") config user.name <name>"
		echo "  git -C $(git_box_word "${BOX_TOP}") config user.email <address>"
		echo "Or remove the include and put it into your own config, for this project:"
		echo "  git config --global includeIf.gitdir:$(git_box_word "${BOX_TOP}/").path $(git_box_word "${HIDDEN_INCLUDE}")"
	} >&2
	exit 1
fi

# Names and addresses go into commit headers and a mailmap; git strips the
# same characters.
YOUR_NAME="$(tr -d '<>\000-\037\177' <<<"${YOUR_NAME}")"
YOUR_EMAIL="$(tr -d '<> \000-\037\177' <<<"${YOUR_EMAIL}")"
if [[ -z "${YOUR_NAME}" ]] || [[ -z "${YOUR_EMAIL}" ]]; then
	echo "ERROR: git user.name and user.email must be configured." >&2
	exit 1
fi

# ── GPG pre-flight check ─────────────────────────────────────────────────────
# Fail before the rewrite if signing is enabled but the key is not available.

if [[ -n "${UNDECIDED}" ]]; then
	{
		echo "ERROR: whether this run signs, or how, depends on the project's branch or remotes, which"
		echo "the agent can change. RiotBox does not guess. Your own git config sets:"
		while IFS=$'\t' read -r key condition value; do
			echo "  $(git_box_clean "${key} = ${value}")  under includeIf \"${condition}\""
		done <<<"${UNDECIDED}"
		echo "Settle it for this project: below that include, add one that sets the same keys"
		echo "(commit.gpgsign, user.signingkey), for signing or against it:"
		echo "  [includeIf \"gitdir:$(git_box_clean "${BOX_GIT_DIR}")\"]"
		echo "      path = <file>"
	} >&2
	exit 1
fi

GPG=gpg
if [[ -n "${SIGN}" ]]; then
	SHOWN_KEY="$(git_box_clean "${SIGNING_KEY}")"
	if [[ -n "${GPG_FORMAT}" && "${GPG_FORMAT}" != openpgp ]]; then
		echo "ERROR: commit.gpgsign is true with gpg.format=$(git_box_clean "${GPG_FORMAT}"); reown signs with OpenPGP keys only." >&2
		echo "Turn signing off in your own git config while you reown:" >&2
		echo "  git config --global commit.gpgsign false" >&2
		exit 1
	fi
	if [[ -z "${SIGNING_KEY}" ]]; then
		echo "ERROR: commit.gpgsign is true but no user.signingkey is configured." >&2
		echo "Set it with:" >&2
		echo "  git config --global user.signingkey <key-id>" >&2
		exit 1
	fi
	if [[ "${SIGNING_KEY}" == -* || "${SIGNING_KEY}" == *[[:cntrl:]]* ]]; then
		echo "ERROR: user.signingkey is not a key: $(git_box_clean "${SIGNING_KEY}")" >&2
		exit 1
	fi
	GPG="$(git_box_own_setting --type=path --get gpg.openpgp.program ||
		git_box_own_setting --type=path --get gpg.program || echo gpg)"
	if ! echo "riotbox-gpg-preflight" |
		"${GPG}" --local-user "${SIGNING_KEY}" --sign --batch --no-tty --pinentry-mode loopback --output /dev/null 2>/dev/null; then
		echo "ERROR: GPG key '${SHOWN_KEY}' is not unlocked or not accessible." >&2
		echo "Unlock your key before running reown. For example:" >&2
		echo "  echo test | gpg --local-user $(git_box_word "${SIGNING_KEY}") --sign --output /dev/null" >&2
		exit 1
	fi
	echo "GPG key ${SHOWN_KEY} is unlocked and ready."
	echo ""
elif [[ -n "${SIGN_ASKED}" ]]; then
	echo "This repository's git config asks for signed commits, but your own does not, so these are not signed."
	echo ""
fi

if [[ "${GIT_BOX_FAIL}" == detached ]]; then
	echo "ERROR: detached HEAD state — checkout a branch first." >&2
	exit 1
fi
if [[ "${GIT_BOX_FAIL}" != unborn ]] && { ! git check-ref-format "refs/heads/${BRANCH}" || [[ ! "${TIP}" =~ ^[0-9a-f]{40,64}$ ]]; }; then
	BOX_WHY="git named no usable branch"
	box_failed
fi
LENGTH="${#TIP}"
# git allows control characters above ASCII in a branch name.
SHOWN_BRANCH="$(git_box_clean "${BRANCH}")"
SHOWN_REF="$(git_box_clean "${REF_ARG}")"

echo "Repository: ${TOP}"
echo "Branch:     ${SHOWN_BRANCH}"
echo ""

case "${GIT_BOX_FAIL}" in
unborn)
	echo "The branch has no commits yet. Nothing to do."
	exit 0
	;;
bad-ref)
	echo "ERROR: '${SHOWN_REF}' is not a valid git ref." >&2
	echo "Usage: riotbox reown [<since-ref>] [--force]" >&2
	exit 1
	;;
none)
	echo "No container-authored commits found on ${SHOWN_BRANCH}. Nothing to do."
	exit 0
	;;
*) ;;
esac

if [[ -n "${REF_ARG}" ]]; then
	RANGE_DESC="commits since ${SHOWN_REF}"
elif [[ -n "${BASE}" ]]; then
	RANGE_DESC="commits since $(git_box_clean "${BASE_SHORT} ${BASE_SUBJECT}")"
else
	RANGE_DESC="all commits on ${SHOWN_BRANCH} (container commit is root)"
fi
TOTAL_IN_RANGE="${#OIDS[@]}"
CONTAINER_COUNT=0
for oid in "${OIDS[@]}"; do
	[[ -z "${AGENT["${oid}"]}" ]] || CONTAINER_COUNT=$((CONTAINER_COUNT + 1))
done
if [[ "${CONTAINER_COUNT}" -eq 0 ]]; then
	echo "No container-authored commits found in range (${RANGE_DESC}). Nothing to do."
	exit 0
fi

# The rewrite keeps every tree, so it would not touch the working tree. But the
# commits a user reowns are the ones they have reviewed, and an edit that is
# still uncommitted is not in them. Deliberately NOT bypassed by --force, which
# only skips the confirmation prompt.
if [[ "${DIRTY}" == dirty ]]; then
	echo "ERROR: you have uncommitted changes to tracked files; reown rewrites history and they would not be part of it." >&2
	echo "Commit or stash them first (git stash), then run 'riotbox reown' again." >&2
	exit 1
elif [[ -n "${DIRTY}" ]]; then
	echo "ERROR: could not check the working tree for uncommitted changes." >&2
	exit 1
elif [[ "${FILTERED_COUNT}" -gt 0 ]]; then
	other_files=""
	[[ "${FILTERED_COUNT}" -eq 1 ]] || other_files=" and $((FILTERED_COUNT - 1)) more file(s)"
	{
		echo "ERROR: cannot tell whether $(git_box_clean "${FILTERED}")${other_files} changed since the last commit:"
		echo "only the git filter '$(git_box_clean "${FILTER}")' could, and RiotBox does not run it."
		if [[ -n "${PROJECT_FILTER}" ]]; then
			echo "The project's git config sets '$(git_box_clean "${PROJECT_FILTER}")', so the agent may have written it,"
			echo "and any git status in this project runs it as you. Look at it first:"
			echo "  git -C $(git_box_word "${TOP}") config --get-regexp '^filter\\.'"
		fi
		echo "Your own git can tell. It also takes note of it, so if this shows no changes, run reown again:"
		echo "  git -C $(git_box_word "${TOP}") status"
	} >&2
	exit 1
fi

# ── The rewrite, in a scratch repository ─────────────────────────────────────

NEW_TIP=""
rewritten() {
	[[ "$1" != rewritten || ! "${2:-}" =~ ^[0-9a-f]{40,64}$ ]] || NEW_TIP="$2"
}

echo "Preparing the rewrite of author and committer (nothing is changed yet)..."
git_box_relocate "${here}" "${named}" "${IDENTITY}" || box_failed
git_box_read_only
git_box_prepare || box_failed
cp -- "${FILTER_REPO}" "${GIT_BOX_IN}/git-filter-repo"
# mailmap format: New Name <new@email> <old@email>
for email in "${CONTAINER_EMAILS[@]}"; do
	printf '%s <%s> <%s>\n' "${YOUR_NAME}" "${YOUR_EMAIL}" "${email}"
done >"${GIT_BOX_IN}/mailmap"
if ! git_box_task 3600 rewritten git-box-reown.sh GB_BRANCH="${BRANCH}" GB_TIP="${TIP}" GB_BASE="${BASE}" GB_SIGN="${SIGN}" -- rewrite; then
	case "${GIT_BOX_FAIL}" in
	filter-repo) BOX_WHY="git-filter-repo failed (see above); nothing was changed" ;;
	content) BOX_WHY="the rewrite would have changed files; nothing was changed" ;;
	*) ;;
	esac
	box_failed
fi

# rewrite_map — copy the box's "<old> <new>" list if every line is one, about a
# commit in range, and none is missing.
rewrite_map() {
	git_box_output map 67108864 || return 1
	printf '%s\n' "${OIDS[@]}" | LC_ALL=C awk -v n="${LENGTH}" '
		function hex(v) { return length(v) == n && v !~ /[^0-9a-f]/ }
		FNR == NR { want[$1] = 1; next }
		NF != 2 || !hex($1) || !hex($2) || !($1 in want) || ($1 in seen) { exit bad = 1 }
		{ seen[$1] = 1; print }
		END { exit bad }
	' - "${GIT_BOX_OUT}/map" >"${WORK}/map"
}
if [[ -z "${NEW_TIP}" ]] || ! rewrite_map || ! git_box_output pack 9223372036854775807; then
	BOX_WHY="the git box returned no usable result"
	box_failed
fi

# ── Commits to sign ──────────────────────────────────────────────────────────

# object_id <file> — the ID git gives a file as a commit.
object_id() {
	local size sum=sha1sum
	[[ "${LENGTH}" -eq 40 ]] || sum=sha256sum
	size="$(stat -c %s -- "$1")"
	{
		printf 'commit %s\0' "${size}"
		cat -- "$1"
	} | "${sum}" | cut -d' ' -f1
}

# commit_header <raw-commit> <parent-map>
#   Check that a file is one commit, in the exact form git writes, and print the
#   header to sign: without the old signature, with parents mapped, and with the
#   user as committer. Both dates stay, as in a rewrite without signatures. The
#   user's key must not sign anything else that the box might pass off as a
#   commit.
commit_header() {
	NAME="${YOUR_NAME}" EMAIL="${YOUR_EMAIL}" LC_ALL=C awk -v n="${LENGTH}" '
		function hex(v) { return length(v) == n && v !~ /[^0-9a-f]/ }
		function person(v) { return v ~ /^[^<>]*<[^<>]*> [0-9]+ [+-][0-9][0-9][0-9][0-9]$/ }
		function die() { bad = 1; exit 1 }
		FILENAME == ARGV[1] { map[$1] = $2; next }
		$0 == "" { complete = 1; exit }
		{ line++ }
		line == 1 { if (!/^tree / || !hex(substr($0, 6))) die(); print; step = "parent"; next }
		step == "parent" && /^parent / {
			p = substr($0, 8)
			if (!hex(p)) die()
			print "parent " ((p in map) ? map[p] : p)
			next
		}
		step == "parent" {
			if (!/^author / || !person(substr($0, 8))) die()
			print
			step = "committer"
			next
		}
		step == "committer" {
			if (!/^committer / || !person(substr($0, 11))) die()
			match($0, /> [0-9]+ [+-][0-9]+$/)
			date = substr($0, RSTART + 2)
			print "committer " ENVIRON["NAME"] " <" ENVIRON["EMAIL"] "> " date
			step = "rest"
			next
		}
		/^ / { if (header == "") die(); if (header !~ /^gpgsig/) print; next }
		{
			header = $1
			if (header !~ /^[A-Za-z][A-Za-z0-9:-]*$/ || header ~ /^(tree|parent|author|committer)$/) die()
			if (header !~ /^gpgsig/) print
		}
		END { exit bad || !complete || step != "rest" }
	' "$2" "$1"
}

# take_raw <object-id> — copy a raw commit from the box to WORK/raw, if it is
# the one that goes by this ID.
take_raw() {
	local file="${WORK}/raw/$1"
	git_box_output "raw/$1" 16777216 || return 1
	# A NUL would hide the rest of a commit from git log.
	LC_ALL=C tr -d '\0' <"${GIT_BOX_OUT}/raw/$1" >"${file}"
	[[ "$(object_id "${file}")" == "$1" ]] && commit_header "${file}" "${WORK}/none" >/dev/null
}

# same_message <old-raw> <new-raw>
#   Is the text after the header the same? git-filter-repo replaces the IDs of
#   rewritten commits that a message names, by as many digits of the new ones.
same_message() {
	sed '1,/^$/d' "$1" >"${WORK}/old-message"
	sed '1,/^$/d' "$2" >"${WORK}/new-message"
	cmp -s -- "${WORK}/old-message" "${WORK}/new-message" && return 0
	[[ "$(stat -c %s -- "${WORK}/old-message")" == "$(stat -c %s -- "${WORK}/new-message")" ]] || return 1
	LC_ALL=C awk '
		FILENAME == ARGV[1] { old[++n] = $1; new[n] = $2; next }
		FILENAME == ARGV[2] { text[++lines] = $0; next }
		{
			was = text[++line]
			if (length(was) != length($0)) exit bad = 1
			at = 1
			while (match(substr(was, at), /[0-9a-f]+/)) {
				start = at + RSTART - 1
				if (substr(was, at, RSTART - 1) != substr($0, at, RSTART - 1)) exit bad = 1
				a = substr(was, start, RLENGTH); b = substr($0, start, RLENGTH)
				at = start + RLENGTH
				if (a == b) continue
				for (i = 1; i <= n; i++) if (index(old[i], a) == 1 && index(new[i], b) == 1) break
				if (i > n || length(a) < 7) exit bad = 1
			}
			if (substr(was, at) != substr($0, at)) exit bad = 1
		}
		END { exit bad || line != lines }
	' "${WORK}/map" "${WORK}/old-message" "${WORK}/new-message"
}

# same_commit <old-id> <new-id>
#   Does the new commit say what the old one does, at the same dates, with the
#   user in the place of the agent, and the parents rewritten? git-filter-repo
#   drops headers it does not know, a mergetag for one, but it adds none: each
#   other header of the new commit must be in the old one, in the same order.
#   Old signatures do not count, because commit_header leaves them out.
same_commit() {
	local old="${WORK}/raw/$1" new="${WORK}/raw/$2" encoding
	encoding="$(sed -n '/^$/q; s/^encoding //p' "${old}")"
	if [[ -n "${encoding}" && -z "$(sed -n '/^$/q; s/^encoding //p' "${new}")" ]]; then
		# git-filter-repo makes it UTF-8.
		[[ "${encoding}" =~ ^[A-Za-z0-9][A-Za-z0-9._:-]*$ ]] || return 1
		iconv -f "${encoding}" -t UTF-8 "${old}" >"${WORK}/utf8" 2>/dev/null || return 1
		old="${WORK}/utf8"
	fi
	NAME="${YOUR_NAME}" EMAIL="${YOUR_EMAIL}" AGENTS="${CONTAINER_EMAILS[*]}" LC_ALL=C awk '
		BEGIN { n = split(ENVIRON["AGENTS"], list, " "); for (i = 1; i <= n; i++) agent[list[i]] = 1 }
		FILENAME == ARGV[1] { map[$1] = $2; next }
		FNR == 1 { file++; header = 1 }
		$0 == "" { header = 0 }
		!header { next }
		/^ / { if (!signature) extra[file, extras[file]] = extra[file, extras[file]] "\n" $0; next }
		{ signature = /^gpgsig(-sha256)? / }
		signature { next }
		!/^(tree|parent|author|committer) / { extra[file, ++extras[file]] = $0; next }
		# Signing makes the user the committer of all. The date stays.
		/^committer / { sub(/^.*> /, "committer ") }
		file == 1 && /^parent / && ($2 in map) { $0 = "parent " map[$2] }
		file == 1 && /^author / {
			match($0, /<[^<>]*> [0-9]+ [+-][0-9]+$/)
			who = substr($0, RSTART + 1); sub(/>.*/, "", who)
			if (who in agent) $0 = "author " ENVIRON["NAME"] " <" ENVIRON["EMAIL"] substr($0, RSTART + 1 + length(who))
		}
		{ said[file] = said[file] $0 "\n" }
		END {
			for (i = j = 1; i <= extras[1] && j <= extras[2]; i++) if (extra[1, i] == extra[2, j]) j++
			exit said[1] == "" || said[1] != said[2] || j <= extras[2]
		}
	' "${WORK}/map" "${old}" "${new}" && same_message "${old}" "${new}"
}

# read_raw_commits — take over the raw commits: the list, in order, each file
# with the ID it goes by, and the old one that the map names for it. Replaces
# what the user is shown with what is in them.
read_raw_commits() {
	local oid old subject author
	local -A old_of=() used=()
	mkdir "${WORK}/raw" "${WORK}/changes"
	: >"${WORK}/none"
	git_box_output order 67108864 && [[ -d "${GIT_BOX_OUT}/raw" && ! -L "${GIT_BOX_OUT}/raw" ]] &&
		[[ -d "${GIT_BOX_OUT}/changes" && ! -L "${GIT_BOX_OUT}/changes" ]] || return 1
	LC_ALL=C awk -v n="${LENGTH}" 'length($0) != n || /[^0-9a-f]/ || ($0 in seen) { exit 1 } { seen[$0] = 1; print }' \
		"${GIT_BOX_OUT}/order" >"${WORK}/order" || return 1
	while read -r old oid; do old_of["${oid}"]="${old}"; done <"${WORK}/map"
	RAW=()
	while read -r oid; do
		old="${old_of["${oid}"]:-${oid}}"
		# One line for each: two commits behind one would hide the second.
		[[ -n "${SHOWN["${old}"]:-}" && -z "${used["${old}"]:-}" ]] || return 1
		used["${old}"]=1
		take_raw "${old}" && { [[ "${oid}" == "${old}" ]] || take_raw "${oid}"; } && same_commit "${old}" "${oid}" || return 1
		subject="$(sed -n '1,/^$/d; /./{p;q;}' "${WORK}/raw/${oid}")"
		author="$(sed -n 's/^author \(.*\) <.*/\1/p;/^$/q' "${WORK}/raw/${oid}")"
		SHOWN["${old}"]="${subject}"$'\t'"${author}"
		if git_box_output "changes/${old}" 1048576; then cp -- "${GIT_BOX_OUT}/changes/${old}" "${WORK}/changes/${old}"; fi
		RAW+=("${oid}")
	done <"${WORK}/order"
	[[ ${#RAW[@]} -gt 0 && "${RAW[-1]}" == "${NEW_TIP}" && ${#RAW[@]} -le ${#OIDS[@]} ]]
}

if [[ -n "${SIGN}" ]]; then
	if ! read_raw_commits; then
		BOX_WHY="the git box returned something other than the commits it listed; nothing was signed or changed"
		box_failed
	fi
else
	cp -- "${GIT_BOX_OUT}/pack" "${WORK}/pack"
fi

# ── The question ─────────────────────────────────────────────────────────────

echo ""
echo "Found ${CONTAINER_COUNT} container-authored commit(s) in range (${RANGE_DESC})."
echo "  ${TOTAL_IN_RANGE} total commit(s) in hash chain will be rewritten."
echo "  New author: $(git_box_clean "${YOUR_NAME} <${YOUR_EMAIL}>")"
[[ -z "${SIGN}" ]] || echo "  ${#RAW[@]} commit(s) will be signed with your key ${SHOWN_KEY}."
echo ""

# show_changes <object-id> — the files a commit to be signed changes, on up to
# ten lines, as long as CHANGE_LINES lasts.
show_changes() {
	local total status path shown=0
	# LC_ALL=C: see git_box_records.
	{
		LC_ALL=C IFS= read -r -d '' total && [[ "${total}" =~ ^[0-9]{1,5}\+?$ ]] || total='?'
		while [[ "${CHANGE_LINES}" -gt 0 && "${shown}" -lt 10 ]] && LC_ALL=C IFS= read -r -d '' status && LC_ALL=C IFS= read -r -d '' path; do
			[[ "${status}" =~ ^[A-Z]$ ]] || status='?'
			printf '      %s %s\n' "${status}" "${path//$'\n'/?}"
			shown=$((shown + 1)) CHANGE_LINES=$((CHANGE_LINES - 1))
		done
	} < <(cat -- "${WORK}/changes/$1" 2>/dev/null)
	if [[ "${total}" == '?' ]]; then
		echo "      (git could not list all files it changes; look at git show --stat $1)"
	elif [[ "${total}" == *+ ]]; then
		echo "      and more than $((${total%+} - shown)) more"
	elif [[ "$((10#${total}))" -gt "${shown}" ]]; then
		echo "      and $((10#${total} - shown)) more"
	fi
}

# show_commits <agent: 1 or empty> — oldest first. The text is the project's.
show_commits() {
	local i oid subject author CHANGE_LINES=200
	for ((i = ${#OIDS[@]} - 1; i >= 0; i--)); do
		oid="${OIDS[i]}"
		[[ "${AGENT["${oid}"]}" == "$1" ]] || continue
		subject="${SHOWN["${oid}"]%$'\t'*}" author="${SHOWN["${oid}"]##*$'\t'}"
		if [[ -n "$1" && (-z "${SIGN}" || "${author}" == "${YOUR_NAME}") ]]; then author=""; else author=" (${author//$'\n'/ })"; fi
		printf '  %s %s%s\n' "${SHORT["${oid}"]}" "${subject//$'\n'/ }" "${author}"
		[[ -z "${SIGN}" ]] || show_changes "${oid}"
	done | terminal_clean line
}
echo "Commits to reown:"
show_commits 1
echo ""
NON_CONTAINER_COUNT=$((TOTAL_IN_RANGE - CONTAINER_COUNT))
if [[ "${NON_CONTAINER_COUNT}" -gt 0 ]]; then
	# They get rewritten too, due to the hash chain.
	echo "Also in range (${NON_CONTAINER_COUNT} commit(s) by other authors — hashes will change):"
	show_commits ""
	echo ""
fi

if [[ "${FORCE}" != true ]]; then
	if [[ ! -t 0 ]]; then
		echo "No terminal to confirm; re-run with --force to rewrite without asking." >&2
		exit 1
	fi
	read -rp "Proceed with rewrite? [y/N] " confirm || confirm=""
	if [[ ! "${confirm}" =~ ^[Yy]$ ]]; then
		echo "Aborted."
		exit 0
	fi
	echo ""
fi

# ── Signing ──────────────────────────────────────────────────────────────────

# sign_commits — sign RAW in order, parents first, since a signature changes a
# commit's ID and with it every child. Fills WORK/signed and WORK/signed-order,
# and extends WORK/map to the signed IDs.
sign_commits() {
	local oid new header="${WORK}/header" buffer="${WORK}/buffer" field=gpgsig count=0
	[[ "${LENGTH}" -eq 40 ]] || field=gpgsig-sha256
	mkdir "${WORK}/signed"
	: >"${WORK}/parents"
	: >"${WORK}/signed-order"
	if [[ -t 0 ]]; then GPG_TTY="$(tty)" && export GPG_TTY; fi
	for oid in "${RAW[@]}"; do
		count=$((count + 1))
		[[ ! -t 1 ]] || printf '\r  signing %s of %s' "${count}" "${#RAW[@]}"
		commit_header "${WORK}/raw/${oid}" "${WORK}/parents" >"${header}" || return 1
		# The rest of the raw commit, from the blank line on, byte for byte.
		{
			cat -- "${header}"
			sed '/^$/,$!d' "${WORK}/raw/${oid}"
		} >"${buffer}"
		if ! "${GPG}" --status-fd=2 -bsau "${SIGNING_KEY}" <"${buffer}" >"${WORK}/sig" 2>"${WORK}/gpg" ||
			! grep -q '^\[GNUPG:\] SIG_CREATED ' "${WORK}/gpg"; then
			echo "" >&2
			grep -v '^\[GNUPG:\]' "${WORK}/gpg" >&2 || :
			return 1
		fi
		{
			cat -- "${header}"
			tr -d '\r' <"${WORK}/sig" | sed "1s/^/${field} /; 2,\$s/^/ /"
			sed '/^$/,$!d' "${WORK}/raw/${oid}"
		} >"${buffer}"
		new="$(object_id "${buffer}")"
		mv -- "${buffer}" "${WORK}/signed/${new}"
		printf '%s\n' "${new}" >>"${WORK}/signed-order"
		printf '%s %s\n' "${oid}" "${new}" >>"${WORK}/parents"
	done
	[[ ! -t 1 ]] || echo ""
	NEW_TIP="${new}"
	# A commit that filter-repo left alone is not in its map.
	awk 'FNR == NR { signed[$1] = $2; next }
		{ done[$2] = 1; print $1, ($2 in signed) ? signed[$2] : $2 }
		END { for (oid in signed) if (!(oid in done)) print oid, signed[oid] }
	' "${WORK}/parents" "${WORK}/map" >"${WORK}/map.signed" && mv -- "${WORK}/map.signed" "${WORK}/map"
}

if [[ -n "${SIGN}" ]]; then
	echo "Signing ${#RAW[@]} rewritten commit(s) with GPG key ${SHOWN_KEY}..."
	if ! sign_commits; then
		echo "ERROR: GPG did not sign; nothing was changed." >&2
		exit 1
	fi
else
	echo "GPG signing not enabled — the rewritten commits are not signed."
fi

# ── Writing it back ──────────────────────────────────────────────────────────

BACKUP_TAG="backup/pre-reown-$(date +%Y%m%d-%H%M%S)-$(head -c4 /dev/urandom | od -An -tx1 | tr -d ' \n')"

MOVED_NOTES=0
applied() {
	case "$1" in
	notes) [[ ! "${2:-}" =~ ^[0-9]{1,9}$ ]] || MOVED_NOTES=$((10#$2)) ;;
	dropped) echo "NOTE: $(git_box_clean "${2:-}") was dropped by the rewrite — its attribution note is left in place." >&2 ;;
	*) ;;
	esac
}

if ! git_box_relocate "${here}" "${named}" "${IDENTITY}"; then
	BOX_WHY+="; nothing was changed"
	box_failed
fi
if ! git_box_allow_write "" || [[ "${BOX_MODE}" != "${mode}" ]] || ! git_box_prepare; then
	box_failed
fi
trap 'echo >&2; echo "Interrupted while the result was written; look at git log before you try again." >&2; exit 130' INT
cp -- "${WORK}/map" "${GIT_BOX_IN}/map"
if [[ -n "${SIGN}" ]]; then
	cp -r -- "${WORK}/signed" "${GIT_BOX_IN}/signed"
	cp -- "${WORK}/signed-order" "${GIT_BOX_IN}/order"
else
	cp -- "${WORK}/pack" "${GIT_BOX_IN}/pack"
fi
if ! git_box_task 1800 applied git-box-reown.sh GB_BRANCH="${BRANCH}" GB_TIP="${TIP}" GB_NEW="${NEW_TIP}" GB_TAG="${BACKUP_TAG}/${BRANCH}" -- apply; then
	case "${GIT_BOX_FAIL}" in
	changed) BOX_WHY="${SHOWN_BRANCH} or its attribution notes changed in the meantime, or could not be written; nothing was changed" ;;
	content) BOX_WHY="the rewritten commits are not complete; nothing was changed" ;;
	notes) BOX_WHY="the attribution notes could not be moved; nothing was changed" ;;
	start) BOX_WHY+="; nothing was changed" ;;
	timeout | broken) BOX_WHY+="; look at git log before you try again" ;;
	*) BOX_WHY+="; nothing was changed" ;;
	esac
	box_failed
fi

quoted="$(git_box_word "${BACKUP_TAG}/${BRANCH}")"
echo "Backup tag created: ${BACKUP_TAG}/${SHOWN_BRANCH}"
echo "  Restore with:"
echo "    git reset --hard ${quoted}"
[[ "${MOVED_NOTES}" -eq 0 ]] || echo "Remapped ${MOVED_NOTES} git-ai attribution note(s)."

# ── Warn when the next rebase will orphan attribution ───────────────────────
#
# Notes were carried through THIS rewrite. reown cannot carry them through a
# rebase that already happened: those notes sit on SHAs it never saw, so they
# stay lost. git will carry them itself across rebase and amend, but only for
# refs named in notes.rewriteRef, which defaults to refs/notes/commits.
#
# Said here rather than up front because the fix applies to the user's NEXT
# session, not this one, and this is the point in the workflow where they are
# still reading output. Silent for repos with no attribution to lose.
if [[ -n "${NOTES_UNCOVERED}" ]]; then
	echo "" >&2
	echo "WARNING: git will not carry refs/notes/ai across a rebase." >&2
	echo "  This run remapped the attribution notes, but a rebase done BEFORE" >&2
	echo "  reown orphans them first, and nothing downstream can recover them." >&2
	echo "  Fix it once:" >&2
	echo "    git config --global notes.rewriteRef 'refs/notes/*'" >&2
	echo "  Use the glob, not refs/notes/ai: setting this key replaces git's" >&2
	echo "  default of refs/notes/commits instead of adding to it." >&2
	echo "  Or run: riotbox install-hooks" >&2
fi

echo ""
echo "Done. ${CONTAINER_COUNT} commit(s) rewritten."
echo ""
echo "Review and compare with:"
echo "  git log --oneline -${TOTAL_IN_RANGE}"
echo "  git diff ${quoted}..$(git_box_word "${BRANCH}")"
echo ""
if [[ -n "${STASHED}" ]]; then
	echo "You have stashed changes; restore them with 'git stash pop' if you stashed them for reown."
	echo ""
fi
if [[ "${ALREADY_PUSHED}" == true ]]; then
	echo "IMPORTANT: History was rewritten — commit hashes have changed."
	echo "Some of these commits were already pushed, so a normal 'git push' will be rejected."
	echo "You must force-push:"
	echo "  git push --force-with-lease"
else
	echo "None of the rewritten commits were pushed, so a plain 'git push' is fine."
fi
echo ""
echo "Once satisfied, delete the backup tag:"
echo "  git tag -d ${quoted}"
