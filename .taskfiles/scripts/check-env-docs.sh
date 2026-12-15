#!/usr/bin/env bash
# check-env-docs.sh — fail when the environment-variable reference and the
# code disagree.
#
# Every RIOTBOX_* name the runtime code (and the Containerfile) mentions must
# appear exactly once in either
# docs/usage/environment-variables.md (a table row whose first cell is
# the backticked name) or docs/usage/environment-variables.internal (names a
# user never sets). A name in a doc file that no code mentions is stale.
# Adding a variable therefore forces a decision: document it or mark it
# internal.
#
# Usage: check-env-docs.sh [root]   (root defaults to the current directory)
# Exits 1 on any disagreement, 2 when a doc file is missing.
set -euo pipefail

root="${1:-.}"
page="${root}/docs/usage/environment-variables.md"
internal="${root}/docs/usage/environment-variables.internal"

for f in "${page}" "${internal}"; do
	[[ -f "${f}" ]] || {
		printf 'error: %s not found\n' "${f}" >&2
		exit 2
	}
done

existing=()
for p in bin libexec scripts container agents os internal cmd setup.sh install.sh Containerfile; do
	[[ -e "${root}/${p}" ]] && existing+=("${p}")
done

declare -A in_code=() in_table=() in_internal=()
status=0
report() {
	printf '%s\n' "$1" >&2
	status=1
}

code_names="$(cd "${root}" && git grep -ohE 'RIOTBOX_[A-Z0-9_]+' -- "${existing[@]}" ':!*_test.go')" || true
while IFS= read -r name; do
	[[ -n "${name}" ]] && in_code["${name}"]=1
done <<<"${code_names}"

table_names="$(grep -oE "^\\| \`RIOTBOX_[A-Z0-9_]+\`" "${page}")" || true
while IFS= read -r cell; do
	[[ -n "${cell}" ]] || continue
	name="${cell//[|\` ]/}"
	if [[ -n "${in_table[${name}]:-}" ]]; then
		report "duplicate: ${name} appears more than once in the table"
	fi
	in_table["${name}"]=1
done <<<"${table_names}"

while IFS= read -r line; do
	line="${line//[[:space:]]/}"
	[[ -z "${line}" || "${line}" == \#* ]] && continue
	in_internal["${line}"]=1
done <"${internal}"

for name in "${!in_code[@]}"; do
	[[ -n "${in_table[${name}]:-}${in_internal[${name}]:-}" ]] ||
		report "undocumented: ${name} is used in the code but is in neither environment-variables.md nor environment-variables.internal"
done
for name in "${!in_table[@]}"; do
	[[ -n "${in_code[${name}]:-}" ]] || report "stale: ${name} is documented but no code mentions it"
	[[ -z "${in_internal[${name}]:-}" ]] || report "ambiguous: ${name} is in both the table and the internal list"
done
for name in "${!in_internal[@]}"; do
	[[ -n "${in_code[${name}]:-}" ]] || report "stale: ${name} is listed as internal but no code mentions it"
done

exit "${status}"
