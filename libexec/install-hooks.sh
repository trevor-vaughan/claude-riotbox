#!/usr/bin/env bash
set -euo pipefail
# Install the RiotBox git pre-push hook (blocks pushes containing commits
# authored by any riotbox container identity).
#
# Required env: ROOT_DIR
# Arguments: [global] [--force]
#   global   install to the user-global core.hooksPath instead of the
#            current repo's hooks dir.
#   --force  overwrite an existing hook that wasn't installed by RiotBox; with
#            global, also skip the confirmation (required without a terminal).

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
            confirms the core.hooksPath change.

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

default_global_dir="${HOME}/.config/git/hooks"
global_needs_hookspath=false

if [[ "${scope}" = "global" ]]; then
	global=true
	repo_root="${HOME}"
	# Expand ~ if present
	hooks_dir="$(git config --global core.hooksPath 2>/dev/null || true)"
	hooks_dir="${hooks_dir/#\~/$HOME}"
	if [[ -z "${hooks_dir}" ]]; then
		# A global value would override the system one, silently displacing
		# whatever the administrator (or their hook manager) set up.
		system_hooks_dir="$(git config --system core.hooksPath 2>/dev/null || true)"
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
	git_common_dir="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || {
		echo "ERROR: not a git repository" >&2
		exit 1
	}
	# Where git itself looks for hooks: honours core.hooksPath from the repo,
	# global or system config, which a hard-coded .git/hooks does not.
	hooks_dir="$(git rev-parse --path-format=absolute --git-path hooks)"
	repo_root="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
fi
hook_dst="${hooks_dir}/pre-push"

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

# ── Refuse a target git will not run, or must not be overwritten ───────────
# Writing to .git/hooks while core.hooksPath points elsewhere would install a
# hook git never runs, and writing into a directory a manager or another tool
# owns would clobber its files. So: refuse and say how to chain.
hook_needed=true
if [[ "${global}" = true ]]; then
	if [[ "${global_needs_hookspath}" = false && "${hooks_dir}" != "${default_global_dir}" ]] &&
		! grep -qs 'RIOTBOX-HOOK' "${hook_dst}"; then
		echo "ERROR: core.hooksPath is already set globally to ${hooks_dir}, which is not RiotBox's." >&2
		echo "       Nothing was changed." >&2
		echo "" >&2
		print_chain_snippet "${hook_dst}" >&2
		exit 1
	fi
elif [[ "${hooks_dir}" != "${git_common_dir}/hooks" ]]; then
	if grep -qs 'RIOTBOX-HOOK' "${hook_dst}"; then
		echo "The RiotBox pre-push hook already guards this repo through core.hooksPath (${hooks_dir}); no repo hook needed."
		hook_needed=false
	else
		echo "ERROR: core.hooksPath points git at ${hooks_dir}, not .git/hooks, so a hook installed" >&2
		echo "       in .git/hooks would never run. Nothing was installed." >&2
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
		if grep -q 'RIOTBOX-HOOK' "${hook_dst}"; then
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
		git config --global core.hooksPath "${hooks_dir}"
		echo "Set core.hooksPath to ${hooks_dir}"
	fi

	mkdir -p "${hooks_dir}"
	cp "${hook_src}" "${hook_dst}"
	chmod +x "${hook_dst}"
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

if [[ "${global}" = true ]]; then
	notes_scope=(--global)
else
	notes_scope=(--local)
fi

# Setting this key REPLACES git's default rather than extending it, so what is
# already there decides what is safe to write.
notes_refs_raw="$(git config "${notes_scope[@]}" --get-all notes.rewriteRef 2>/dev/null || true)"

if [[ -z "${notes_refs_raw}" ]]; then
	# Unset: the glob covers the ai ref AND keeps refs/notes/commits working,
	# which naming the ai ref alone would silently switch off.
	git config "${notes_scope[@]}" notes.rewriteRef "${NOTES_REF_GLOB}"
	echo "Set notes.rewriteRef to ${NOTES_REF_GLOB} so attribution notes survive a rebase."
else
	notes_covered=false
	while IFS= read -r ref; do
		if [[ "${ref}" = "${AI_NOTES_REF}" || "${ref}" = "${NOTES_REF_GLOB}" ]]; then
			notes_covered=true
			break
		fi
	done <<<"${notes_refs_raw}"

	if [[ "${notes_covered}" = true ]]; then
		echo "notes.rewriteRef already carries ${AI_NOTES_REF} — left as configured."
	else
		# Appended, never overwritten: the existing value is carrying the
		# user's own notes and replacing it would strand those instead.
		git config "${notes_scope[@]}" --add notes.rewriteRef "${AI_NOTES_REF}"
		echo "Added ${AI_NOTES_REF} to notes.rewriteRef so attribution notes survive a rebase."
	fi
fi
