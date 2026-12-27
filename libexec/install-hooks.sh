#!/usr/bin/env bash
# Functions tested in a condition say themselves why they failed (SC2310), and
# the BOX_ and GIT_BOX_ variables are scripts/lib/git-box.sh's (SC2154).
# shellcheck disable=SC2154,SC2310
set -euo pipefail
# Install the RiotBox git pre-push hook (blocks pushes containing commits
# authored by any riotbox container identity).
#
# For one repository, git and every write run in the git box
# (scripts/lib/git-box.sh, scripts/lib/git-box-hooks.sh): the agent can change
# the repository's config and plant links in its hooks directory. `global`
# touches only the user's own configuration and needs no container.
#
# Required env: ROOT_DIR
# Optional env: CONTAINER_CMD, IMAGE_NAME (as bin/riotbox exports them)
# Arguments: [global] [--force]
#   global   install to the user-global core.hooksPath instead of the
#            current repo's hooks dir.
#   --force  overwrite an existing hook that wasn't installed by RiotBox; with
#            global, also skip the confirmation (required without a terminal);
#            in a repo, install although its config includes an outside file.

scope=""
force=0
for arg in "$@"; do
	case "${arg}" in
	global) scope="global" ;;
	--force | -f) force=1 ;;
	-h | --help)
		cat <<'EOF'
Usage: riotbox install-hooks [global] [--force]

Install the RiotBox pre-push hook that blocks pushes containing
container-identity commits (llm@riotbox, etc.) the user hasn't reowned.

  global    Install at the user-global core.hooksPath. Applies to every
            repo that doesn't have its own hooksPath override. The hook
            runs the repo's own .git/hooks/pre-push after its check, but
            git stops running every OTHER per-repo hook (pre-commit and the
            rest) in all repos once core.hooksPath is set. You are asked to
            confirm (default No); without a terminal pass --force. If a
            core.hooksPath that is not RiotBox's is already set, nothing is
            changed.
  --force   Overwrite a pre-existing pre-push that was not installed by
            RiotBox (the hook content is replaced). Use only if you do
            not need the existing hook's behavior. With global, also
            confirms the core.hooksPath change. In a repo, also install when
            its git config includes a file outside the project: RiotBox does
            not read that file, and it could point git at other hooks.

The hook is installed where git actually looks for it. If the repo has a
core.hooksPath (a hook manager's directory, say) the hook is not written
there; the command prints how to call it from that hook instead.

Detection:
  - lefthook / pre-commit / husky managers are detected by their config
    files. RiotBox does not auto-merge with these; it prints a
    manager-specific hint (for lefthook, the stanza to paste) whenever one
    is detected, and a snippet that calls the hook when it cannot install.

It also sets git config notes.rewriteRef (in the repo, or globally with
global) so attribution notes survive a rebase: when unset it becomes
refs/notes/*; when already set, refs/notes/ai is appended and your existing
values are kept.

See "Reclaiming authorship" in
https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/authorship.md for context.
EOF
		exit 0
		;;
	*)
		echo "ERROR: unknown argument '${arg}'" >&2
		echo "Usage: riotbox install-hooks [global] [--force]" >&2
		exit 1
		;;
	esac
done

# shellcheck disable=SC2154  # ROOT_DIR is exported by the caller (bin/riotbox)
hook_src="${ROOT_DIR}/hooks/pre-push"
if [[ ! -f "${hook_src}" ]]; then
	echo "ERROR: ${hook_src} is missing." >&2
	echo "       The RiotBox install is probably incomplete; reinstall RiotBox." >&2
	exit 1
fi

# print_chain_snippet <hook-file>
# How to call the RiotBox hook from a pre-push hook that someone else owns:
# first, with the original arguments and the pushed refs git sends on stdin.
print_chain_snippet() {
	cat <<EOF
To use RiotBox's check, call it near the top of ${1}:

  push_refs="\$(cat)"
  printf '%s\\n' "\${push_refs}" | ${hook_src} "\$@" || exit 1

git sends the pushed refs on stdin, so read them from "\${push_refs}" in the
rest of that hook rather than from stdin. Works in sh as well as bash.
EOF
}

# has_marker <hook-file> — is it RiotBox's hook? A file inside the project is
# read without following a link. grep reads to the end: with -q it would leave
# early, and pipefail then reports the reader's broken pipe.
has_marker() {
	if [[ "${global}" != true && ("$1" == "${BOX_COMMON}"/* || "$1" == "${BOX_TOP}"/*) ]]; then
		# shellcheck disable=SC2312 # a file that cannot be read has no marker
		git_box_read "$1" 1048576 | grep 'RIOTBOX-HOOK' >/dev/null
	elif [[ "${global}" != true ]]; then
		# The project's config may have named it, so it can be anything.
		# shellcheck disable=SC2312 # as above
		git_box_read "$(realpath -m -- "$1")" 1048576 | grep 'RIOTBOX-HOOK' >/dev/null
	else
		grep -qs 'RIOTBOX-HOOK' "$1"
	fi
}

# is_hook <hook-file> — does git run this release's hook there? The mark alone
# proves nothing: an agent can write it into a file that does nothing.
is_hook() {
	local file
	file="$(realpath -m -- "$1")"
	[[ -x "${file}" ]] && (set -o pipefail; _git_box_bytes "${file}" 1048576 | cmp -s -- - "${hook_src}")
}

# hook_setting <kind> [<value>] — one message of the reading box.
hook_setting() {
	case "$1" in
	hookspath) hooks_dir="${2:-}" hooks_path_empty="$([[ -n "${2:-}" ]] || echo 1)" ;;
	rewriteref) notes_refs+=("${2:-}") ;;
	outside)
		# A file that is not there is not in use by the user's git either.
		if [[ "${2:-}" == include && -z "${hidden_include}" ]] && git_box_exists "${3:-}"; then hidden_include="$3"; fi
		;;
	*) ;;
	esac
}

notes_refs=()
hidden_include=""
hooks_path_empty=""
default_global_dir="${HOME}/.config/git/hooks"
global_needs_hookspath=false

if [[ "${scope}" = "global" ]]; then
	global=true
	repo_root="${HOME}"
	# Expand ~ if present
	# From /, or git would look for a repository in the current directory.
	hooks_dir="$(git -C / config --global core.hooksPath 2>/dev/null || true)"
	hooks_dir="${hooks_dir/#\~/$HOME}"
	if [[ -z "${hooks_dir}" ]]; then
		# A global value would override the system one, silently displacing
		# whatever the administrator (or their hook manager) set up.
		system_hooks_dir="$(git -C / config --system core.hooksPath 2>/dev/null || true)"
		if [[ -n "${system_hooks_dir}" ]]; then
			echo "ERROR: core.hooksPath is already set system-wide to ${system_hooks_dir}; a global value would override it." >&2
			echo "       Nothing was changed." >&2
			echo "" >&2
			print_chain_snippet "${system_hooks_dir}/pre-push" >&2
			exit 1
		fi
		hooks_dir="${default_global_dir}"
		global_needs_hookspath=true
	fi
else
	global=false
	# shellcheck source=../scripts/mount-projects.sh disable=SC1091
	source "${ROOT_DIR}/scripts/mount-projects.sh"
	# shellcheck source=../scripts/lib/git-box.sh disable=SC1091
	source "${ROOT_DIR}/scripts/lib/git-box.sh"
	resolve_data_roots
	trap git_box_cleanup EXIT
	trap 'exit 130' INT
	trap 'exit 143' TERM
	here="$(pwd -P)"
	named="$(pwd)"
	# Host git must not find the project here.
	cd /
	git_box_locate "${here}" "${named}"
	identity="${BOX_IDENTITY}"
	if [[ "${BOX_KIND}" = none ]]; then
		echo "ERROR: not a git repository" >&2
		exit 1
	fi
	if [[ -n "${BOX_TOP}" ]]; then git_box_require; fi
	hooks_dir=""
	git_box_read_only
	if [[ -z "${BOX_TOP}" ]] || ! git_box_prepare || ! git_box_task 300 hook_setting git-box-hooks.sh -- read; then
		# shellcheck disable=SC2312 # display only
		echo "ERROR: $(git_box_clean "${BOX_WHY:-git cannot read the repository}")." >&2
		git_box_show_fix >&2
		exit 1
	fi
	git_common_dir="${BOX_COMMON}"
	repo_root="${here}"
	[[ "${BOX_KIND}" != repo ]] || repo_root="${BOX_TOP}"
	# Where git itself looks for hooks: honours core.hooksPath from the repo,
	# global or system config, which a hard-coded .git/hooks does not.
	if [[ -n "${hooks_path_empty}" ]]; then
		echo "ERROR: core.hooksPath is set to nothing, so git does not run hooks from .git/hooks. Nothing was installed." >&2
		# No pager: the project's config can name one, and git would run it.
		echo "       Remove the setting, then run this again. To see where it is:" >&2
		echo "         git --no-pager config --show-origin --get-all core.hooksPath" >&2
		exit 1
	elif [[ -z "${hooks_dir}" ]]; then
		hooks_dir="${git_common_dir}/hooks"
	else
		[[ "${hooks_dir}" = /* ]] || hooks_dir="${BOX_TOP}/${hooks_dir}"
		hooks_dir="$(realpath -ms -- "${hooks_dir}")"
		# shellcheck disable=SC2312 # when that fails, the two differ
		if [[ "$(git_box_clean "${hooks_dir}")" != "${hooks_dir}" ]]; then
			echo "ERROR: core.hooksPath has characters that cannot be shown: $(git_box_word "${hooks_dir}"). Nothing was installed." >&2
			exit 1
		fi
	fi
	if [[ "${hooks_dir}" = "${git_common_dir}/hooks" && (-L "${hooks_dir}" || -L "${hooks_dir}/pre-push") ]]; then
		echo "ERROR: ${hooks_dir}, or the pre-push hook in it, is a symbolic link. Nothing was installed:" >&2
		echo "       the hook would be written to wherever the link points. Remove the link first." >&2
		exit 1
	fi
fi
hook_dst="${hooks_dir}/pre-push"

# An agent may have chosen the file the config names, so it is not read. If it
# sets core.hooksPath, the hook would be in place and never run.
if [[ -n "${hidden_include}" ]]; then
	# shellcheck disable=SC2312 # display only
	included="this repository's git config includes $(git_box_clean "${hidden_include}"),"
	if [[ "${force}" = "1" ]]; then
		echo "WARNING: ${included}" >&2
		echo "         which RiotBox does not read. If it sets core.hooksPath, git does not run this hook." >&2
	else
		{
			echo "ERROR: ${included}"
			echo "       which is outside the project, so RiotBox does not read it. It could set core.hooksPath,"
			echo "       and git would then never run the hook. Nothing was installed. See where git looks:"
			# shellcheck disable=SC2312 # display only
			echo "  git -C $(git_box_word "${repo_root}") config --get core.hooksPath"
			echo "If that prints nothing, re-run with --force, which also replaces a pre-push hook that is not"
			echo "RiotBox's. If it prints a directory, call this from the pre-push hook there: ${hook_src}"
		} >&2
		exit 1
	fi
fi

# ── Detect known hook managers ──────────────────────────────────────────
# Auto-merging into a managed hook tree (lefthook.yml, .husky/, etc.) is
# tricky and tool-specific — getting it wrong can silently break the
# user's existing hooks. Instead, print an inline snippet the user can
# add to their existing manager config, and explain the riotbox path.
detected_manager=""
manager_hint=""
snippet_target="${hook_dst}"
if [[ -f "${repo_root}/lefthook.yml" ]] || [[ -f "${repo_root}/lefthook.yaml" ]] || [[ -f "${repo_root}/.lefthook.yml" ]]; then
	detected_manager="lefthook"
	manager_hint=$(
		cat <<EOF
Add this stanza to your lefthook.yml under \`pre-push\`:

  pre-push:
    commands:
      riotbox-identity-guard:
        run: ${hook_src} {1} {2}
        use_stdin: true

Or symlink/copy the hook directly and disable lefthook for pre-push.
EOF
	)
fi
if [[ -d "${repo_root}/.husky" ]]; then
	detected_manager="husky"
	manager_hint="Husky keeps its hooks in .husky/; add the call to .husky/pre-push."
	snippet_target="${repo_root}/.husky/pre-push"
fi
if [[ -f "${repo_root}/.pre-commit-config.yaml" ]] && [[ -z "${detected_manager}" ]]; then
	# pre-commit does not manage pre-push by default but might
	detected_manager="pre-commit"
	manager_hint=$(
		cat <<EOF
pre-commit doesn't manage pre-push hooks by default. Either:
  - Install ours directly (re-run with --force if appropriate), or
  - Add 'default_install_hook_types: [pre-commit, pre-push]' to your
    .pre-commit-config.yaml and define a local pre-push hook that calls
    ${hook_src}.
EOF
	)
fi

# change_repo <setting> <what a failure leaves> — git-box-hooks.sh install, or
# exit with the reason.
change_repo() {
	if git_box_relocate "${here}" "${named}" "${identity}" && git_box_allow_write entry && git_box_prepare && cp -- "${hook_src}" "${GIT_BOX_IN}/pre-push" &&
		git_box_task 300 : git-box-hooks.sh "$1" -- install; then
		return 0
	fi
	[[ "${GIT_BOX_FAIL:-}" != hook-link ]] || BOX_WHY="${hooks_dir}, or the pre-push hook in it, is a symbolic link"
	# shellcheck disable=SC2312 # display only
	echo "ERROR: $2: $(git_box_clean "${BOX_WHY}")." >&2
	exit 1
}

# ── Refuse a target git will not run, or must not be overwritten ───────────
# Writing to .git/hooks while core.hooksPath points elsewhere would install a
# hook git never runs, and writing into a directory a manager or another tool
# owns would clobber its files. So: refuse and say how to chain.
hook_needed=true
if [[ "${global}" = true ]]; then
	if [[ "${global_needs_hookspath}" = false && "${hooks_dir}" != "${default_global_dir}" ]] &&
		! has_marker "${hook_dst}"; then
		echo "ERROR: core.hooksPath is already set globally to ${hooks_dir}, which is not RiotBox's." >&2
		echo "       Nothing was changed." >&2
		echo "" >&2
		print_chain_snippet "${hook_dst}" >&2
		exit 1
	fi
elif [[ "${hooks_dir}" != "${git_common_dir}/hooks" ]]; then
	# shellcheck disable=SC2310 # an answer
	if is_hook "${hook_dst}"; then
		echo "The RiotBox pre-push hook already guards this repo through core.hooksPath (${hooks_dir}); no repo hook needed."
		hook_needed=false
	else
		echo "ERROR: core.hooksPath points git at ${hooks_dir}, not .git/hooks, so a hook installed" >&2
		echo "       in .git/hooks would never run. Nothing was installed." >&2
		if has_marker "${hook_dst}"; then
			echo "       The pre-push hook there names RiotBox but is not the hook of this release, or" >&2
			echo "       cannot be executed. It can be an older one (for your global hook, run" >&2
			echo "       'riotbox install-hooks global'), or a session changed it." >&2
		fi
		echo "" >&2
		if [[ -n "${detected_manager}" ]]; then
			echo "Detected hook manager: ${detected_manager}" >&2
			echo "" >&2
			printf '%s\n\n' "${manager_hint}" >&2
		fi
		print_chain_snippet "${snippet_target}" >&2
		exit 1
	fi
fi

if [[ "${hook_needed}" = true ]]; then
	if [[ -f "${hook_dst}" ]]; then
		if has_marker "${hook_dst}"; then
			echo "Updating existing RiotBox pre-push hook."
		elif [[ "${force}" = "1" ]]; then
			echo "Overwriting existing pre-push hook at ${hook_dst} (--force)."
		else
			echo "ERROR: ${hook_dst} already exists and was not installed by RiotBox." >&2
			echo "" >&2
			if [[ -n "${detected_manager}" ]]; then
				echo "Detected hook manager: ${detected_manager}" >&2
				echo "" >&2
				printf '%s\n\n' "${manager_hint}" >&2
			fi
			echo "Options:" >&2
			echo "  - Re-run with --force to replace the existing hook (destructive)." >&2
			echo "  - Or call the RiotBox hook from your existing one:" >&2
			echo "" >&2
			print_chain_snippet "${snippet_target}" >&2
			exit 1
		fi
	fi

	if [[ "${global_needs_hookspath}" = true ]]; then
		echo "This sets git's global core.hooksPath to ${hooks_dir}."
		echo "Git then stops running every per-repo .git/hooks hook other than pre-push"
		echo "(pre-commit and the rest) in ALL your repositories. The RiotBox pre-push"
		echo "hook still runs a repo's own pre-push after its check."
		if [[ "${force}" != "1" ]]; then
			if [[ ! -t 0 ]]; then
				echo "ERROR: no terminal to confirm on; re-run with --force to set core.hooksPath." >&2
				exit 1
			fi
			read -rp "Set core.hooksPath globally? [y/N] " confirm || confirm=""
			if [[ ! "${confirm}" =~ ^[Yy]$ ]]; then
				echo "Aborted; nothing was changed." >&2
				exit 1
			fi
		fi
		git -C / config --global core.hooksPath "${hooks_dir}"
		echo "Set core.hooksPath to ${hooks_dir}"
	fi

	if [[ "${global}" = true ]]; then
		mkdir -p "${hooks_dir}"
		cp "${hook_src}" "${hook_dst}"
		chmod +x "${hook_dst}"
	else
		change_repo GB_HOOK=1 "nothing was changed"
	fi
	echo "Installed pre-push hook to ${hook_dst}"
	if [[ -n "${detected_manager}" ]]; then
		echo ""
		echo "Notice: detected ${detected_manager} in ${repo_root}. Your manager's"
		echo "pre-push (if any) may shadow the RiotBox hook depending on which"
		echo "config wins on your install. Verify with: git push --dry-run."
		echo ""
		printf '%s\n' "${manager_hint}"
	fi
fi

# ── git-ai attribution notes across rewrites ────────────────────────────────
#
# git already carries notes through `rebase` and `commit --amend`, but only for
# the refs named in notes.rewriteRef — which defaults to refs/notes/commits.
# That leaves refs/notes/ai, where git-ai records AI authorship, excluded: the
# rebase half of the documented rebase-then-reown workflow orphans every note
# before `riotbox reown` ever runs, and the notes are then on SHAs filter-repo
# never sees, so nothing downstream can recover them. reown's own filter-repo
# rewrite is handled separately in scripts/reown-commits.sh, because
# filter-repo is neither rebase nor amend and git's machinery never fires for it.
#
# Configured here because this script is already the host-side step that arms
# the authorship workflow, and already knows the repo/global split git config
# needs.
AI_NOTES_REF="refs/notes/ai"
NOTES_REF_GLOB="refs/notes/*"

# set_rewrite_ref <value>
set_rewrite_ref() {
	if [[ "${global}" = true ]]; then
		git -C / config --global --add notes.rewriteRef "$1"
	else
		change_repo "GB_REWRITEREF=$1" "the pre-push hook is in place, but notes.rewriteRef was not set (you can run this again)"
	fi
}

if [[ "${global}" = true ]]; then
	# shellcheck disable=SC2312 # not set is an answer
	mapfile -t notes_refs < <(git -C / config --global --get-all notes.rewriteRef 2>/dev/null)
fi

# Setting this key REPLACES git's default rather than extending it, so what is
# already there decides what is safe to write.
if [[ ${#notes_refs[@]} -eq 0 ]]; then
	# Unset: the glob covers the ai ref AND keeps refs/notes/commits working,
	# which naming the ai ref alone would silently switch off.
	set_rewrite_ref "${NOTES_REF_GLOB}"
	echo "Set notes.rewriteRef to ${NOTES_REF_GLOB} so attribution notes survive a rebase."
else
	notes_covered=false
	for ref in "${notes_refs[@]}"; do
		if [[ "${ref}" = "${AI_NOTES_REF}" || "${ref}" = "${NOTES_REF_GLOB}" ]]; then
			notes_covered=true
			break
		fi
	done

	if [[ "${notes_covered}" = true ]]; then
		echo "notes.rewriteRef already carries ${AI_NOTES_REF} — left as configured."
	else
		# Appended, never overwritten: the existing value is carrying the
		# user's own notes and replacing it would strand those instead.
		set_rewrite_ref "${AI_NOTES_REF}"
		echo "Added ${AI_NOTES_REF} to notes.rewriteRef so attribution notes survive a rebase."
	fi
fi
