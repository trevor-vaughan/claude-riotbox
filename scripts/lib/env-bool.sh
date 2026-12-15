#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# scripts/lib/env-bool.sh — strict validation of on/off environment variables.
#
# Sourced by every script that reads a RIOTBOX_* switch whose values are
# "1 = on, 0 or unset = off" (the same contract as RIOTBOX_EGRESS in
# libexec/launch.sh). The caller still reads the value itself, with
# `[[ "${NAME:-}" = 1 ]]`, once it has been validated here.
#
# Public:
#   env_bool_check <NAME>...
#     Returns 0 when every named variable is unset, empty, 0 or 1. Otherwise
#     prints one error per bad variable to stderr, naming it and the accepted
#     values, and returns 1. A caller that must stop does `|| exit 1`; this
#     function never exits, so it is safe to call from a sourced library.
# ─────────────────────────────────────────────────────────────────────────────

env_bool_check() {
	local name rc=0
	for name in "$@"; do
		case "${!name:-}" in
		"" | 0 | 1) ;;
		*)
			printf 'ERROR: %s must be 0 or 1 (got %q)\n' "${name}" "${!name}" >&2
			rc=1
			;;
		esac
	done
	return "${rc}"
}
