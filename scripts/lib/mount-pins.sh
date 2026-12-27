#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# mount-pins.sh — the container gets the directories the launch resolved.
# Sourced by libexec/launch.sh; sourcing only defines functions.
#
# The engine opens a mount source by its path, long after the launch resolved
# it. A session that can write the parent of a source can put a link to any
# host directory there in between. The engine cannot be handed an open
# directory instead: podman mounts from its own user and mount namespaces,
# where the launch's /proc/<pid>/fd is not readable and a directory opened
# outside cannot be bind-mounted (EINVAL). So the path stays, and the
# container compares what it got before it runs anything.
#
# Public:
#   pin_mounts <flags>     record the directories <flags> mounts (MOUNT_PINS)
#   mount_pins_prepare     check them on the host, label the projects, and set
#                          MOUNT_PIN_ARGS. Takes :z off the project mounts.
#   mount_pins_guest       print the script the container starts with
#   mount_pins_entrypoint  set MOUNT_PIN_ENTRYPOINT, what it then runs
#
# MOUNT_PINS has four fields per mount: kind, "<device>:<inode>", source,
# container path. Kind `entries` is a podman :O mount, whose device and inode
# are the overlay's own; its top-level entries are compared instead.
#
# Not compared: files (credentials, auth.json, a mounts.conf file), named
# volumes, --mount flags, and a :O mount of anything but a project.
# ─────────────────────────────────────────────────────────────────────────────
# CONTAINER_CMD and IMAGE_NAME come from the launch. A failed command in a
# comparison leaves it unequal.
# shellcheck disable=SC2154,SC2312

# pin_mounts <flags>
#   Add each directory that the engine flags <flags> mount with -v to
#   MOUNT_PINS: a project with the identity resolve_projects recorded
#   (PROJECT_PINS), any other with the one it has now. Files are left out:
#   credentials are replaced by a rename when their token is refreshed.
pin_mounts() {
	local spec src rest dst opts id kind
	# shellcheck disable=SC2086 # split as launch.sh splits it into the run command
	for spec in $1; do
		[[ "${spec}" == /*:/* ]] || continue
		src="${spec%%:*}"
		rest="${spec#*:}"
		dst="${rest%%:*}"
		opts=",${rest#"${dst}"},"
		opts="${opts/:/}"
		id="${PROJECT_PINS["${src}"]:-}"
		if [[ -z "${id}" ]]; then
			[[ -d "${src}" ]] || continue
			id="$(stat -L -c '%d:%i' -- "${src}")" || return 1
		fi
		kind=dir
		if [[ "${opts}" == *,O,* ]]; then
			[[ -n "${PROJECT_PINS["${src}"]:-}" ]] || continue
			kind=entries
		fi
		MOUNT_PINS+=("${kind}" "${id}" "${src}" "${dst}")
	done
}

# mount_pin_entries
#   Print a digest of the current directory's entries: type, mode, time in
#   nanoseconds and name of each. An overlay shows these as the directory
#   below it has them.
mount_pin_entries() {
	find . -mindepth 1 -maxdepth 1 -printf '%y %m %T@ %P\0' | LC_ALL=C sort -z | sha256sum | cut -d' ' -f1
}

# mount_pins_prepare
#   Fail, saying why, when a project is not the directory it was when it was
#   resolved, or cannot be labelled.
mount_pins_prepare() {
	local i kind id src dst value opts
	MOUNT_PIN_ARGS=()
	for ((i = 0; i < ${#MOUNT_PINS[@]}; i += 4)); do
		kind="${MOUNT_PINS[i]}" id="${MOUNT_PINS[i + 1]}" src="${MOUNT_PINS[i + 2]}" dst="${MOUNT_PINS[i + 3]}"
		value="${id}"
		if [[ -n "${PROJECT_PINS["${src}"]:-}" ]]; then
			# From inside the directory, once it is the right one, the path
			# no longer matters.
			if ! value="$(cd -P -- "${src}" 2>/dev/null && [[ "$(stat -c '%d:%i' .)" == "${id}" ]] &&
				if [[ "${kind}" == entries ]]; then mount_pin_entries; else echo "${id}"; fi)"; then
				project_replaced "${src}"
				return 1
			fi
			# shellcheck disable=SC2310 # designed to be tested in conditions
			if [[ "${kind}" == dir ]] && ! _mount_pins_engine_refuses "${src}"; then
				# shellcheck disable=SC2310 # it has already said why it failed
				_mount_pins_label "${src}" "${id}" || return 1
				for opts in :ro,z :z; do
					PROJECT_VOLUME_FLAGS="${PROJECT_VOLUME_FLAGS/"-v ${src}:${dst}${opts}"/"-v ${src}:${dst}${opts%[:,]z}"}"
				done
			fi
		fi
		MOUNT_PIN_ARGS+=("${kind}" "${value}" "${dst}")
	done
}

# _mount_pins_engine_refuses <dir>
#   Is <dir> one the engine refuses to relabel (excludePaths in
#   opencontainers/selinux)? Its mount keeps :z, so that the engine refuses it
#   as before, by name and without touching it.
_mount_pins_engine_refuses() {
	case "$1" in
	/bin | /boot | /dev | /etc | /etc/pki | /home | /lib | /lib64 | /media | /opt | /proc | /root | /run | /sbin | /srv | /sys | /tmp | /usr | /var | /var/lib | /var/log) return 0 ;;
	*) [[ "$1" == "${HOME%/}" ]] ;;
	esac
}

# _mount_pins_label <dir> <identity>
#   Do what :z does, on that directory only: the engine relabels whatever the
#   path leads to, before the container can compare anything. As podman's
#   relabel and opencontainers/selinux Chcon do: the shared label (level s0)
#   on every entry, links themselves and not what they lead to; an entry that
#   vanished and a file system without labels are no failure. As the engine
#   does, once <dir> itself has the label (chcon -R sets it last) only what
#   lacks it is written to: each write changes the file's ctime, after which
#   git reads the file again. -execdir runs chcon in the entry's own directory,
#   because another session could swap a directory on a longer path. If any of
#   that fails, everything is labelled as at first.
#   Rootless podman relabels in its user namespace, where it may label a
#   sub-uid's file or a mode-000 directory (a database a container made), so
#   this does too; what fails there fails for podman as well and stops the
#   launch. Anyone else is the plain user: what that user may not label is
#   named in a warning, because docker's own daemon could have labelled it.
_mount_pins_label() {
	local type uid rc=125 left
	# The namespace is entered by path (podman unshare changes to the working
	# directory again), so the comparison is made inside it.
	# shellcheck disable=SC2016 # expands in the inner shell
	local script='cd -P -- "$1" 2>/dev/null && [[ "$(stat -c "%d:%i" .)" == "$2" ]] || exit 97
		export LC_ALL=C
		label="system_u:object_r:$3:s0"
		[[ -z "$(find . -maxdepth 0 -context "${label}" 2>/dev/null)" ]] ||
			! find . ! -context "${label}" -execdir chcon -h "${label}" {} + >/dev/null 2>&1 || exit 0
		chcon -R -h -P "${label}" . 2>&1 |
			grep -vE ": (No such file or directory|Operation not supported)$" || exit 0
		exit 98'
	type="$(_mount_pins_label_type)"
	[[ -n "${type}" ]] || return 0
	uid="$(id -u)"
	if [[ "$(basename "${CONTAINER_CMD}")" == podman && "${uid}" -ne 0 ]]; then
		rc=0
		left="$(${CONTAINER_CMD} unshare bash -p -c "${script}" riotbox-label "$1" "$2" "${type}" 2>/dev/null)" || rc=$?
		if [[ "${rc}" -eq 98 ]]; then
			{
				echo "ERROR: could not set the SELinux label a container needs on $1:"
				printf '%s\n' "${left}" | head -n 5 | sed 's/^/         /'
			} >&2
			return 1
		fi
	fi
	# Any status but these is podman's own: a remote client has no unshare.
	if [[ "${rc}" -ne 0 && "${rc}" -ne 97 ]]; then
		rc=0
		left="$(bash -p -c "${script}" riotbox-label "$1" "$2" "${type}")" || rc=$?
	fi
	if [[ "${rc}" -eq 97 ]]; then
		project_replaced "$1"
		return 1
	fi
	[[ "${rc}" -ne 0 ]] || return 0
	{
		echo "WARNING: could not set the SELinux label on some of $1; the container may not"
		echo "         be able to use it:"
		printf '%s\n' "${left}" | head -n 5 | sed 's/^/           /'
	} >&2
}

# _mount_pins_label_type
#   Print the type :z would set, or nothing where the engine would not relabel:
#   SELinux off (its file system is mounted writable where it is on; a
#   container sees it read-only or not at all), docker without SELinux
#   support, or a container that will not be confined.
_mount_pins_label_type() {
	local type=container_file_t arg prev=""
	[[ -w "${RIOTBOX_SELINUXFS:-/sys/fs/selinux}/context" && "${RIOTBOX_NESTED:-}" != 1 ]] || return 0
	# shellcheck disable=SC2086 # split as launch.sh splits it into the run command
	for arg in ${RIOTBOX_EXTRA_ARGS:-}; do
		case "${prev}${arg}" in
		*label=disable | *label:disable | --privileged | --privileged=true | --pid=host | --pid\ host | --ipc=host | --ipc\ host) return 0 ;;
		*label=filetype:*) type="${arg##*label=filetype:}" ;;
		*) ;;
		esac
		prev=""
		[[ "${arg}" != --pid && "${arg}" != --ipc ]] || prev="${arg} "
	done
	# shellcheck disable=SC2312 # no answer reads as no support
	if [[ "$(basename "${CONTAINER_CMD}")" == docker ]] &&
		[[ "$(${CONTAINER_CMD} info --format '{{.SecurityOptions}}')" != *selinux* ]]; then
		return 0
	fi
	echo "${type}"
}

mount_pins_guest() {
	declare -f mount_pin_entries
	cat "$(dirname "${BASH_SOURCE[0]}")/mount-pins-guest.sh"
}

# mount_pins_entrypoint
#   Read the image's entrypoint, which mount_pins_guest takes the place of.
#   An image without one gives an empty list, as for the engine.
mount_pins_entrypoint() {
	# shellcheck disable=SC2312 # the engine's status is checked through wait below
	mapfile -d '' -t MOUNT_PIN_ENTRYPOINT < <(${CONTAINER_CMD} image inspect \
		--format '{{range .Config.Entrypoint}}{{.}}{{"\x00"}}{{end}}' "${IMAGE_NAME}")
	# shellcheck disable=SC2154 # $! is the process substitution's PID
	if ! wait "$!"; then
		echo "ERROR: could not read the entrypoint of the image ${IMAGE_NAME}; nothing was started." >&2
		return 1
	fi
	# The engine ends its output with a newline.
	if [[ "${#MOUNT_PIN_ENTRYPOINT[@]}" -gt 0 && "${MOUNT_PIN_ENTRYPOINT[-1]}" == $'\n' ]]; then
		unset 'MOUNT_PIN_ENTRYPOINT[-1]'
	fi
}
