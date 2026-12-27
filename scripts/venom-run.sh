#!/usr/bin/env bash
# venom-run.sh — direct, container-free venom invocation that contains its spew.
#
# Why this script exists
# ----------------------
# `venom run` writes `venom.log` to CWD on every invocation and rotates
# prior runs to `venom.0.log`, `venom.1.log`, etc. Venom 1.3.0 has no flag
# to redirect this log; `--output-dir` only controls test-result files
# (XML/JSON). Run `venom run tests/foo.venom.yml` from the repo root and
# you litter `/workspace/venom.log` (plus rotated siblings) every time.
#
# The container-driven path (`task test`) avoids this because the repo is
# mounted read-only — venom's log write fails silently and is discarded
# with `--rm`. But developers iterating locally, agent sandboxes without
# the test image, and anyone invoking venom directly all hit the spew.
#
# This wrapper exists so there is one supported way to run venom directly:
# it routes everything (logs and result files) into `.test-output/` by
# `cd`-ing there before invoking venom. Test files passed as arguments are
# resolved to absolute paths up front so the `cd` does not break them.
#
# Usage
# -----
#   scripts/venom-run.sh tests/socket.venom.yml
#   scripts/venom-run.sh --stop-on-failure tests/wrapper.venom.yml
#   scripts/venom-run.sh --format=json tests/
#
# Any additional `venom run` flags pass through unchanged. TEST_MODE=llm
# (set by `task test:direct MODE=llm`) swaps the console output for an
# errors-only summary; see .taskfiles/scripts/venom-output.sh.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUTPUT_DIR="${ROOT_DIR}/.test-output"

mkdir -p "${OUTPUT_DIR}"

# Resolve any positional argument that looks like a path under the repo
# (a venom suite or a directory of suites) to an absolute path. Flags and
# `--key=value` arguments are passed through untouched.
resolved_args=()
for arg in "$@"; do
	case "${arg}" in
	-*)
		resolved_args+=("${arg}")
		;;
	*)
		if [[ -e "${arg}" ]]; then
			# shellcheck disable=SC2312  # cd/dirname/basename failures on a verified existing path are unreachable
			resolved_args+=("$(cd "$(dirname "${arg}")" && pwd)/$(basename "${arg}")")
		elif [[ -e "${ROOT_DIR}/${arg}" ]]; then
			resolved_args+=("${ROOT_DIR}/${arg}")
		else
			resolved_args+=("${arg}")
		fi
		;;
	esac
done

# Hermetic runtime mode. A suite must see the same riotbox settings under
# this script as under `task test` (clean container), whatever shell or
# riotbox session it is run from. Inside a session RIOTBOX_NESTED=1,
# RIOTBOX_AGENT, ... are exported, and the host config files set more; both
# change launch.sh behaviour (e.g. NESTED refuses project mounting), so cases
# that launch without setting them fail. Unset every inherited RIOTBOX_*
# variable except the test opt-ins below, which suites read from the caller;
# suites export anything else they need themselves. A new caller opt-in must
# be added to this allowlist. RiotBox's config lookups point at an empty directory.
allowed_opt_ins=" RIOTBOX_CONFIG_E2E RIOTBOX_EGRESS_E2E RIOTBOX_EGRESS_IMAGE RIOTBOX_GITBOX_E2E RIOTBOX_GITBOX_IMAGE RIOTBOX_REQUIRE_ACL RIOTBOX_REQUIRE_GIT_AI RIOTBOX_REQUIRE_CM_NODE RIOTBOX_TEST_NVAPIKEY "
# shellcheck disable=SC2312  # grep exits 1 when no RIOTBOX_* variable is set
while IFS= read -r inherited_var; do
	if [[ "${allowed_opt_ins}" != *" ${inherited_var} "* ]]; then
		unset "${inherited_var}"
	fi
done < <(compgen -e | grep '^RIOTBOX_')
EMPTY_CONFIG_DIR="${OUTPUT_DIR}/empty-config"
mkdir -p "${EMPTY_CONFIG_DIR}"
# The one thing linked into it is podman's own configuration: storage.conf says
# where the images are, so without it a suite on real podman does not find the
# image its task has just built. A run started by a suite keeps the link.
caller_config="${XDG_CONFIG_HOME:-${HOME}/.config}"
if [[ "${caller_config}" != "${EMPTY_CONFIG_DIR}" ]]; then
	if [[ -d "${caller_config}/containers" ]]; then
		ln -sfn "${caller_config}/containers" "${EMPTY_CONFIG_DIR}/containers"
	else
		rm -f "${EMPTY_CONFIG_DIR}/containers"
	fi
fi
export XDG_CONFIG_HOME="${EMPTY_CONFIG_DIR}" RIOTBOX_SYSCONF_DIR="${EMPTY_CONFIG_DIR}"

cd "${OUTPUT_DIR}"

# shellcheck disable=SC2312  # var assembly — command -v/cat fallbacks are intentional
"${ROOT_DIR}/.taskfiles/scripts/venom-output.sh" "${OUTPUT_DIR}" venom run \
	--output-dir=. \
	--var root="${ROOT_DIR}" \
	--var riotbox_dir="${ROOT_DIR}" \
	--var container_cmd="$(command -v podman 2>/dev/null || command -v docker 2>/dev/null || echo '')" \
	--var expected_version="$(cat "${ROOT_DIR}/VERSION")" \
	--var helpers="${ROOT_DIR}/tests/lib/git-test-helpers.sh" \
	--var wrapper_helpers="${ROOT_DIR}/tests/lib/wrapper-test-helpers.sh" \
	--var overlay_helpers="${ROOT_DIR}/tests/lib/overlay-test-helpers.sh" \
	--var inject_helpers="${ROOT_DIR}/tests/lib/inject-test-helpers.sh" \
	--var opencode_helpers="${ROOT_DIR}/tests/lib/opencode-test-helpers.sh" \
	--var agent_helpers="${ROOT_DIR}/tests/lib/agent-test-helpers.sh" \
	--var shared_helpers="${ROOT_DIR}/tests/lib/wrapper-shared.sh" \
	--var sync_helpers="${ROOT_DIR}/tests/lib/sync-settings-test-helpers.sh" \
	--var startup_helpers="${ROOT_DIR}/tests/lib/startup-scripts-test-helpers.sh" \
	--var release_helpers="${ROOT_DIR}/tests/lib/release-test-helpers.sh" \
	--var egress_helpers="${ROOT_DIR}/tests/lib/egress-test-helpers.sh" \
	--var e2e_helpers="${ROOT_DIR}/tests/lib/egress-e2e-helpers.sh" \
	"${resolved_args[@]}"
