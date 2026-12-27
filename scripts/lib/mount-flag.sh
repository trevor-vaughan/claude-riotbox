#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# mount-flag.sh — the one place a path becomes an engine mount flag.
# Sourced; sourcing only defines functions.
#
# Mount flags travel between scripts as text (the agents' host_sync hooks and
# detect-mounts.sh print them), and launch.sh splits that text into the words
# of the engine's command line. A path is not always the user's choice: a
# project may be named through a link, and an agent that can write the parent
# directory chooses where the link leads. A real path such as
# "/a --pid=host -v /home/u:/mnt/h" would then be three options.
#
# Public:
#   mount_flag <source> <container path> [options]  print one -v flag
#   mount_path_check <path>   can it be part of a flag? Says why not.
#   mount_flags_check         launch.sh's last look at the text it will split
# ─────────────────────────────────────────────────────────────────────────────

# mount_path_check <path>
#   Refuse what the shell splits at or expands (whitespace, * ? [), what the
#   engine splits a mount at or unescapes (: , \) and control characters.
mount_path_check() {
	local LC_ALL=C
	[[ "$1" == *[[:space:][:cntrl:]:,*?\[\\]* || -z "$1" ]] || return 0
	{
		printf 'ERROR: %q cannot be mounted: a path with whitespace, a control\n' "$1"
		echo "       character or one of : , * ? [ \\ would change the container engine's options."
		echo "       Rename the directory. If you named a link that you did not make, an agent"
		echo "       whose session can write the directory it is in may have made it."
	} >&2
	return 1
}

# mount_flag <source> <container path> [options]
#   Print "-v <source>:<container path>[:<options>]", or fail, saying why.
mount_flag() {
	# shellcheck disable=SC2310 # it has already said why it refused
	mount_path_check "$1" && mount_path_check "$2" || return 1
	printf -- '-v %s:%s%s\n' "$1" "$2" "${3:+:$3}"
}

# mount_flags_check
#   Fail unless the text launch.sh splits (PROJECT_VOLUME_FLAGS, MOUNTS,
#   CREDFILE_FLAGS, SOCKET_FLAGS) is only -v mounts and -e variables, so a
#   producer that did not use mount_flag cannot add another option. Except in
#   MOUNTS (the user's own mounts.conf), nothing may be mounted over what
#   mount-pins-guest.sh trusts: the image's shell, tools and libraries, /proc.
mount_flags_check() {
	local name flag spec dst own i
	local -a words=()
	for name in PROJECT_VOLUME_FLAGS MOUNTS CREDFILE_FLAGS SOCKET_FLAGS; do
		# read fails at the end of the text, after filling words.
		IFS=$' \t\n' read -r -d '' -a words <<<"${!name:-}" || :
		for ((i = 0; i < ${#words[@]}; i += 2)); do
			flag="${words[i]}" spec="${words[i + 1]:-}"
			[[ "${flag}" != -e || -z "${spec}" ]] || continue
			if [[ "${flag}" != -v || ! "${spec}" =~ ^[^:]+:(/[^:]*)(:[^:]*)?$ ]]; then
				printf 'ERROR: %q is not a mount or a variable (in %s); nothing was started.\n' "${flag} ${spec}" "${name}" >&2
				return 1
			fi
			[[ "${name}" != MOUNTS ]] || continue
			dst="$(realpath -ms -- "${BASH_REMATCH[1]}")"
			for own in /bin /etc/ld.so.cache /etc/ld.so.conf /etc/ld.so.preload /lib /lib64 /proc /usr/bin /usr/lib /usr/lib64; do
				if [[ "${own}/" == "${dst%/}/"* || "${dst}/" == "${own}/"* ]]; then
					printf 'ERROR: %q would be mounted over %s, which the container needs to check its mounts; nothing was started.\n' "${spec}" "${own}" >&2
					return 1
				fi
			done
		done
	done
}
