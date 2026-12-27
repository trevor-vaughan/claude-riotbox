#!/usr/bin/env bash
# hostile-repo.sh — make a git repository try to run code on whoever runs git
# in it, the way an agent with write access to the project could. Source it
# after git-test-helpers.sh (needs TEST_DIR).
#
# Every payload appends its name to ${HOSTILE_MARK}, outside the repository, and
# exits 1. The payloads themselves lie in the repository's .git, so that they
# can also run in a box that sees only the repository. None of them reads
# stdin: git keeps some of them waiting on a pipe.

HOSTILE_MARK="${TEST_DIR:?source git-test-helpers.sh and init a repo first}/PWNED"

# Config keys whose value git runs.
HOSTILE_KEYS=(
	core.fsmonitor core.sshCommand core.pager core.editor core.askpass
	core.alternateRefsCommand gpg.program diff.external credential.helper
	sequence.editor uploadpack.packObjectsHook filter.x.clean filter.x.smudge
	diff.x.textconv diff.x.command merge.x.driver
)
HOSTILE_HOOKS=(
	reference-transaction pre-commit prepare-commit-msg commit-msg post-commit
	post-checkout post-rewrite post-index-change pre-push pre-rebase pre-receive
	post-receive update post-update pre-auto-gc
)

# _hostile_payload <name> — uses the caller's HOSTILE_BIN.
_hostile_payload() {
	mkdir -p "${HOSTILE_BIN}"
	printf '#!/bin/sh\necho "%s" >>"%s"\nexit 1\n' "$1" "${HOSTILE_MARK}" >"${HOSTILE_BIN}/$1"
	chmod +x "${HOSTILE_BIN}/$1"
}

# hostile_arm <worktree> — plant every payload in the repository's config,
# attributes and hooks. The config file is edited directly, as an agent would.
hostile_arm() {
	local git_dir key hook HOSTILE_BIN
	git_dir="$(git -C "$1" rev-parse --absolute-git-dir)"
	HOSTILE_BIN="${git_dir}/hostile-bin"
	for key in "${HOSTILE_KEYS[@]}"; do
		_hostile_payload "${key}"
		git config -f "${git_dir}/config" "${key}" "${HOSTILE_BIN}/${key}"
	done
	git config -f "${git_dir}/config" log.showSignature true
	git config -f "${git_dir}/config" tag.gpgSign true
	git config -f "${git_dir}/config" protocol.ext.allow always
	mkdir -p "${git_dir}/info" "${git_dir}/hooks"
	echo '* filter=x diff=x merge=x' >"${git_dir}/info/attributes"
	for hook in "${HOSTILE_HOOKS[@]}"; do
		_hostile_payload "hook-${hook}"
		cp "${HOSTILE_BIN}/hook-${hook}" "${git_dir}/hooks/${hook}"
	done
	rm -f "${HOSTILE_MARK}"
}

# hostile_assert_quiet <what> — fail, naming the payloads, if any ran.
hostile_assert_quiet() {
	[[ -e "${HOSTILE_MARK}" ]] || return 0
	echo "BAD: $1 ran repository-controlled code on the host:" >&2
	# shellcheck disable=SC2312 # display only
	sort "${HOSTILE_MARK}" | uniq -c >&2
	return 1
}

# hostile_victims — make host files a planted link could reach, and record
# them: ${VICTIM}/bashrc and the empty directory ${VICTIM}/dir.
hostile_victims() {
	VICTIM="${TEST_DIR}/victim"
	mkdir -p "${VICTIM}/dir"
	echo mine >"${VICTIM}/bashrc"
}

# hostile_victims_intact <what> — fail if a write went through a link.
hostile_victims_intact() {
	local content listing
	content="$(cat "${VICTIM}/bashrc")"
	listing="$(ls -A "${VICTIM}/dir")"
	[[ "${content}" == mine && -z "${listing}" ]] && return 0
	echo "BAD: $1 wrote through a link: bashrc='${content}' dir='${listing}'" >&2
	return 1
}

# hostile_store_refs <store> — print every ref of a backup store, to compare.
hostile_store_refs() {
	git -C "$1" for-each-ref --format='%(objectname) %(refname)'
}
