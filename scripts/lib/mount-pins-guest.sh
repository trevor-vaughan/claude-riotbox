#!/usr/bin/env bash
# mount-pins-guest.sh — the first thing a session's container runs: are its
# mounts the directories the launch resolved?
#
# libexec/launch.sh passes this file's text to the image's bash (`bash -p -c`)
# in place of the image's entrypoint, so the check comes from the RiotBox that
# launches and an older image gets it too. mount_pin_entries is put in front
# of it (scripts/lib/mount-pins.sh, which explains the comparison).
#
# Arguments: (<kind> <identity> <container path>)... -- <command>...
#   kind dir      identity is the directory's "<device>:<inode>"
#   kind entries  identity is what mount_pin_entries prints in it
# Runs <command> when every directory is as named, else says which is not and
# exits 96. Before that it runs nothing from a mount and reads only what it
# compares: bash -p reads no BASH_ENV, and the tools come from the image.
set -uo pipefail

pins=()
while [[ "${1:-}" != -- ]]; do
	if [[ $# -lt 3 ]]; then
		echo "ERROR: riotbox could not check this session's mounts; nothing was run." >&2
		exit 96
	fi
	pins+=("$1" "$2" "$3")
	shift 3
done
shift

(
	# Out of the project (the container's working directory), and with the
	# image's own tools, whatever PATH the session was given.
	cd / || exit 96
	PATH=/usr/bin:/bin
	for ((i = 0; i < ${#pins[@]}; i += 3)); do
		found=""
		case "${pins[i]}" in
		dir) found="$(stat -L -c '%d:%i' -- "${pins[i + 2]}")" ;;
		entries) found="$(cd -- "${pins[i + 2]}" && mount_pin_entries)" ;;
		*) ;;
		esac
		if [[ -z "${found}" || "${found}" != "${pins[i + 1]}" ]]; then
			echo "ERROR: ${pins[i + 2]} is not the directory this session was started for: it was" >&2
			echo "       replaced on the host while the container started. Nothing was run in it." >&2
			echo "       Another session that can write its parent directory may have done this." >&2
			[[ "${pins[i]}" != entries ]] ||
				echo "       You do not own it, so an ordinary change to its top level looks the same." >&2
			echo "       Check that directory on the host, then launch again." >&2
			exit 96
		fi
	done
) || exit 96

exec "$@"
