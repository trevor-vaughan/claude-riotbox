#!/usr/bin/env bash
# ─────────────────────────────────────────────────────────────────────────────
# host-config.sh — the host config files ($XDG_CONFIG_HOME/riotbox/config,
# $RIOTBOX_SYSCONF_DIR/config) are bash that riotbox sources as the user, so
# anyone able to write one runs code as the user. See docs/dev/host-config.md.
# Sourcing only defines functions.
#
# Public:
#   riotbox_config_dir
#                 set RIOTBOX_ACTIVE_CONFIG_DIR to the user config directory
#                 ($RIOTBOX_CONFIG_DIR, else $XDG_CONFIG_HOME/riotbox); return
#                 1, saying why, for a value that is not an absolute path.
#   riotbox_config_vet
#                 set RIOTBOX_CONFIG_FILES to the config files to source, in
#                 order; return 1, saying why, when one is not safe to
#                 source. The caller sources each at its own scope.
#   riotbox_config_values <NAME>...
#                 vet the config files and source them in a subshell; print
#                 NAME=value, NUL-terminated, for each of these variables that
#                 is not empty then. Return 1 when one is refused or fails.
#   config_protect_mounts
#                 set CONFIG_PROTECT_FLAGS so no agent mount lets the agent
#                 change the user config; return 1, saying why, for what
#                 cannot be protected. Requires: scripts/lib/bind-mounts.sh
#                 and its four flag variables.
# ─────────────────────────────────────────────────────────────────────────────

# _riotbox_config_why <path> — print why <path> must not be trusted, or
# nothing: it is owned by neither this user nor root, or group or other may
# write it. Each reason carries its fix.
_riotbox_config_why() {
	local out uid mode
	if ! out="$(stat -c '%u %a' -- "$1" 2>&1)"; then
		echo "cannot be checked (${out})"
		return
	fi
	read -r uid mode <<<"${out}"
	if [[ "${uid}" != "${EUID}" && "${uid}" != 0 ]]; then
		echo "is owned by uid ${uid}, not you or root (chown ${EUID} $1)"
	elif ((8#${mode} & 8#022)); then
		echo "is writable by group or other (chmod go-w $1)"
	fi
}

# riotbox_config_dir — set RIOTBOX_ACTIVE_CONFIG_DIR (absolute, no trailing
# slash unless it is /) to the directory the user's config, mounts.conf and
# egress.conf are read from: RIOTBOX_CONFIG_DIR from the environment, or when
# that is unset or empty ${XDG_CONFIG_HOME:-${HOME}/.config}/riotbox. Return 1,
# saying why on stderr, when RIOTBOX_CONFIG_DIR is not an absolute path (a
# leading ~ gets its own hint: only the shell expands it, and it did not). The
# directory need not exist: that means no user config. Call it before any
# config file is sourced: launch.sh compares RIOTBOX_CONFIG_DIR around the
# sourcing and refuses a config that changed it.
riotbox_config_dir() {
	local dir="${RIOTBOX_CONFIG_DIR:-}"
	RIOTBOX_ACTIVE_CONFIG_DIR=""
	if [[ -z "${dir}" ]]; then
		RIOTBOX_ACTIVE_CONFIG_DIR="${XDG_CONFIG_HOME:-${HOME}/.config}/riotbox"
		return 0
	fi
	if [[ "${dir}" == "~"* ]]; then
		echo "ERROR: RIOTBOX_CONFIG_DIR=${dir} starts with ~, which only the shell expands: let your shell expand it (leave the ~ unquoted, or use \$HOME)." >&2
		return 1
	fi
	if [[ "${dir}" != /* ]]; then
		echo "ERROR: RIOTBOX_CONFIG_DIR='${dir}' is not an absolute path: riotbox would read it relative to the current directory. Set it to an absolute path, or unset it." >&2
		return 1
	fi
	while [[ "${dir}" == ?*/ ]]; do
		dir="${dir%/}"
	done
	RIOTBOX_ACTIVE_CONFIG_DIR="${dir}"
}

# riotbox_config_vet — set RIOTBOX_CONFIG_FILES to the resolved paths of the
# user config (in riotbox_config_dir's directory) then the system config (the
# precedence the callers document), leaving out a file that does not exist (a
# dangling link included). Return 1, saying why on stderr, when a present
# file's path is not absolute or cannot be resolved (_config_walk), when it
# does not resolve to a regular file, when that file has other hard links
# (writable through another name, which no path check sees), or when that file,
# the directory holding it, or the directory holding any link on its path fails
# _riotbox_config_why: whoever could write any of them could put code in the
# file, or point a name on its path at their own. Warn when the user config is
# readable by others: it often holds keys. The caller sources after this
# returns, so a change in between is possible, but only by someone these checks
# already trust: the user or root.
riotbox_config_vet() {
	local file real path link why mode nlink user
	local -a paths=()
	RIOTBOX_CONFIG_FILES=()
	# shellcheck disable=SC2310 # it has already said why it failed
	riotbox_config_dir || return 1
	user="${RIOTBOX_ACTIVE_CONFIG_DIR%/}/config"
	for file in "${user}" "${RIOTBOX_SYSCONF_DIR:-/etc/riotbox}/config"; do
		[[ -e "${file}" ]] || continue
		path="${file}"
		real=""
		why=""
		# shellcheck disable=SC2310 # _config_walk's failure, in the elif below, is reported here
		if [[ "${file}" != /* ]]; then
			why="is not an absolute path (set XDG_CONFIG_HOME or RIOTBOX_SYSCONF_DIR to one)"
		elif ! _config_walk "${file}"; then
			why="cannot be resolved (a link loop, or more than 40 links)"
		elif real="${CONFIG_WALK_FILE}" && [[ ! -f "${real}" ]]; then
			why="is not a regular file (replace it with one)"
			path="${real}"
		elif nlink="$(stat -c '%h' -- "${real}")" && ((nlink > 1)); then
			why="has ${nlink} hard links, so it is writable through its other names (replace it with a copy or a symlink)"
			path="${real}"
		else
			paths=("${real}" "${real%/*}")
			for link in "${CONFIG_WALK_LINKS[@]}"; do
				link="${link%/*}"
				paths+=("${link:-/}")
			done
			for path in "${paths[@]}"; do
				why="$(_riotbox_config_why "${path}")"
				[[ -z "${why}" ]] || break
			done
		fi
		if [[ -n "${why}" ]]; then
			echo "ERROR: riotbox will not source ${file}: ${path} ${why}." >&2
			echo "       Whoever can write it can run commands as you." >&2
			echo "       See \"Config file security\" in" >&2
			echo "       https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/mounts.md" >&2
			return 1
		fi
		if [[ "${file}" == "${user}" ]] &&
			mode="$(stat -c '%a' -- "${real}")" && ((8#${mode} & 8#044)); then
			echo "WARNING: ${file} is readable by other users and may hold keys: chmod 600 ${real}" >&2
		fi
		RIOTBOX_CONFIG_FILES+=("${real}")
	done
}

# riotbox_config_values <NAME>... — print NAME=value, NUL-terminated, for each
# named variable that is set and not empty once the config files are sourced on
# top of the environment. For what runs before launch.sh, which sources them
# itself: in a subshell, so nothing else a config does reaches the caller, and
# with its output on stderr. Return 1 when a config is refused or fails.
riotbox_config_values() (
	exec 3>&1 1>&2
	# shellcheck disable=SC2310 # it has already said why it failed
	riotbox_config_vet || exit 1
	for _riotbox_config in "${RIOTBOX_CONFIG_FILES[@]}"; do
		# Without 3, which a program that the config leaves running would hold
		# open: the caller reads to the end.
		# shellcheck disable=SC1090
		source "${_riotbox_config}" 3>&- || exit 1
	done
	for _riotbox_name in "$@"; do
		[[ -z "${!_riotbox_name:-}" ]] || printf '%s=%s\0' "${_riotbox_name}" "${!_riotbox_name}" >&3
	done
)

# _config_walk <path> — resolve the absolute <path> as the kernel does,
# component by component, following every link: an absolute target restarts
# at /, a relative one is spliced in front of the components left, . is
# skipped and .. leaves the directory resolved so far. Set CONFIG_WALK_DIRS
# to each real directory descended into, once, in order, / excluded (a
# component that does not exist yet counts as one; the set holds every
# ancestor along each descent); CONFIG_WALK_LINKS to the real location of
# each link met (the resolved directory holding it, plus its name); and
# CONFIG_WALK_FILE to the real path. Return 1 past 40 links (a loop), as
# the kernel does, or when a link cannot be read.
_config_walk() {
	local cur="" comp target links=0
	local -a todo=() more=()
	local -A walked=()
	CONFIG_WALK_DIRS=() CONFIG_WALK_LINKS=() CONFIG_WALK_FILE=""
	IFS=/ read -ra todo <<<"$1"
	while ((${#todo[@]})); do
		comp="${todo[0]}"
		todo=("${todo[@]:1}")
		case "${comp}" in
		"" | .) ;;
		..) cur="${cur%/*}" ;;
		*)
			if [[ -L "${cur}/${comp}" ]]; then
				((++links <= 40)) || return 1
				CONFIG_WALK_LINKS+=("${cur}/${comp}")
				target="$(readlink -- "${cur}/${comp}")" || return 1
				[[ "${target}" != /* ]] || cur=""
				IFS=/ read -ra more <<<"${target}"
				todo=("${more[@]}" "${todo[@]}")
			elif ((${#todo[@]})); then
				cur+="/${comp}"
				[[ -z "${walked["${cur}"]:-}" ]] || continue
				walked["${cur}"]=1
				CONFIG_WALK_DIRS+=("${cur}")
			else
				CONFIG_WALK_FILE="${cur}/${comp}"
			fi
			;;
		esac
	done
	[[ -n "${CONFIG_WALK_FILE}" ]] || CONFIG_WALK_FILE="${cur:-/}"
}

# _config_under <dir> <path>... — succeed when any <path> is <dir> or is
# inside it.
_config_under() {
	local dir="${1%/}" path
	shift
	for path in "$@"; do
		[[ "${path}" != "${dir}" && "${path}" != "${dir}/"* ]] || return 0
	done
	return 1
}

# config_protect_mounts — set CONFIG_PROTECT_FLAGS to --mount flags that keep
# the agent from changing a user config F, where the host resolves
# riotbox_config_dir's config and, when RIOTBOX_CONFIG_DIR overrides it, the
# default $XDG_CONFIG_HOME/riotbox/config too (_config_walk), through a
# read-write bind mount whose real source reaches it without holding it
# (`riotbox ~`, or a dotfiles repo the config links into): a bind onto itself
# of each directory walked through under that source, then a read-only bind of
# F's directory P, at the matching container paths. A read-only bind of P
# alone is not enough: the agent could rename a directory above it and
# recreate P at its host path; a mount point cannot be renamed. The default is
# protected as well because the next plain launch sources it. Both configs'
# walked directories form one list, each once, ancestors first, and each P is
# read-only whichever config's walk listed it first (configs may nest or
# resolve to one file). A destination an agent mount already uses is skipped
# (it is a mount point already, and podman refuses a duplicate); each is
# listed once, CSV quoted as podman reads --mount. P is created (0700) first
# if a mount needs it protected. A mount reaches F when its source is P or
# inside P, or holds F, a directory walked through or a link met. Return 1,
# saying why (naming RIOTBOX_CONFIG_DIR or XDG_CONFIG_HOME, whichever gave the
# path), for: a relative config path or a link loop; a --mount that
# agent_bind_mounts cannot read (mount_unreadable_why); an overlay upperdir or
# workdir in P or reaching F (podman writes there); a mount reaching F when the
# agent gets CAP_SYS_ADMIN, which could remove a pin (RIOTBOX_NESTED=1, or
# --privileged unless given a false ParseBool spelling, or --cap-add SYS_ADMIN
# or ALL, or any quoted --cap-add value, which cannot be read, in
# RIOTBOX_EXTRA_ARGS); a read-write mount holding a link met, which the agent
# could repoint, or P or anything in it; and a walked directory under a
# read-write mount that does not exist and cannot be pinned. Read-only and
# overlay mounts need no pins (bind_mount_access).
# shellcheck disable=SC2154 # agent_bind_mounts reads launch.sh's flags
config_protect_mounts() {
	local cfg file parent spec origin src dst opts host field upper rsrc access link dir dest flag elevated="" word prev="" cap why i j k reached
	local -a recs=() fields=() caps=() reach=() reach_src=() reach_dst=() cfgs=() vars=() files=() parents=() reach_at=() reach_n=() link_at=() link_n=() links=() dirs=() dir_cfg=() need_src=() missing=()
	local -A taken=() pinned=() ro_dirs=() listed=()
	CONFIG_PROTECT_FLAGS=()
	# shellcheck disable=SC2310 # it has already said why it failed
	riotbox_config_dir || return 1
	cfgs=("${RIOTBOX_ACTIVE_CONFIG_DIR%/}/config" "${XDG_CONFIG_HOME:-${HOME}/.config}/riotbox/config")
	vars=(XDG_CONFIG_HOME XDG_CONFIG_HOME)
	[[ -z "${RIOTBOX_CONFIG_DIR:-}" ]] || vars[0]=RIOTBOX_CONFIG_DIR
	for ((k = 0; k < ${#cfgs[@]}; k++)); do
		cfg="${cfgs[k]}"
		if [[ "${cfg}" != /* ]]; then
			echo "ERROR: the riotbox config path ${cfg} is not absolute: riotbox would read it relative to the current directory, which the agent may be able to write." >&2
			echo "       Set ${vars[k]} to an absolute path, or unset it." >&2
			echo "       See \"Config file security\" in" >&2
			echo "       https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/mounts.md" >&2
			return 1
		fi
		# shellcheck disable=SC2310 # its failure is reported here
		if ! _config_walk "${cfg}"; then
			echo "ERROR: the riotbox config path ${cfg} cannot be resolved: it meets a link loop, or more than 40 links." >&2
			echo "       Fix the links on its path." >&2
			echo "       See \"Config file security\" in" >&2
			echo "       https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/mounts.md" >&2
			return 1
		fi
		files[k]="${CONFIG_WALK_FILE}"
		parents[k]="${CONFIG_WALK_FILE%/*}"
		ro_dirs["${parents[k]}"]=1
		reach_at[k]="${#reach[@]}" reach_n[k]=$((1 + ${#CONFIG_WALK_DIRS[@]} + ${#CONFIG_WALK_LINKS[@]}))
		reach+=("${CONFIG_WALK_FILE}" "${CONFIG_WALK_DIRS[@]}" "${CONFIG_WALK_LINKS[@]}")
		link_at[k]="${#links[@]}" link_n[k]="${#CONFIG_WALK_LINKS[@]}"
		links+=("${CONFIG_WALK_LINKS[@]}")
		for dir in "${CONFIG_WALK_DIRS[@]}"; do
			[[ -z "${listed["${dir}"]:-}" ]] || continue
			listed["${dir}"]=1
			dirs+=("${dir}") dir_cfg+=("${k}")
		done
	done
	for spec in "PROJECT_VOLUME_FLAGS:project" "MOUNTS:mounts.conf" "CREDFILE_FLAGS:credential files" "RIOTBOX_EXTRA_ARGS:RIOTBOX_EXTRA_ARGS"; do
		origin="${spec#*:}"
		spec="${spec%%:*}"
		# shellcheck disable=SC2312 # engine_args_split only prints
		mapfile -d '' -t recs < <(engine_args_split "${!spec:-}")
		for ((i = 0; i < ${#recs[@]}; i++)); do
			[[ "${recs[i]}" == m* ]] || continue
			i=$((i + 1))
			[[ "${recs[i - 1]}" == m--mount ]] || continue
			why="$(mount_unreadable_why "${recs[i]}")"
			[[ -n "${why}" ]] || continue
			echo "ERROR: ${origin} has a --mount with ${why}, which riotbox cannot check for a mount reaching the riotbox config (${cfgs[0]})." >&2
			echo "       Write it as type=bind,source=…,destination=… without quotes, or as -v." >&2
			echo "       See \"Config file security\" in" >&2
			echo "       https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/mounts.md" >&2
			return 1
		done
	done
	[[ "${RIOTBOX_NESTED:-}" != 1 ]] || elevated="RIOTBOX_NESTED=1"
	# shellcheck disable=SC2312 # engine_args_split only prints
	mapfile -d '' -t recs < <(engine_args_split "${RIOTBOX_EXTRA_ARGS:-}")
	for ((i = 0; i < ${#recs[@]} && ${#elevated} == 0; i++)); do
		[[ "${recs[i]}" == m* ]] && i=$((i + 1)) && continue
		[[ "${recs[i]}" == w* ]] || continue
		word="${recs[i]#w}"
		cap=""
		case "${word}" in
		--privileged=0 | --privileged=f | --privileged=F | --privileged=false | --privileged=FALSE | --privileged=False) ;;
		--privileged | --privileged=*) elevated="RIOTBOX_EXTRA_ARGS ${word}" ;;
		--cap-add=*) cap="${word#*=}" flag="${word}" ;;
		*) [[ "${prev}" != --cap-add ]] || cap="${word}" flag="--cap-add ${word}" ;;
		esac
		prev="${word}"
		[[ "${cap}" != *'"'* ]] || elevated="RIOTBOX_EXTRA_ARGS ${flag} (its capabilities cannot be checked: podman reads the value as CSV, and a quote can hide SYS_ADMIN)"
		IFS=, read -ra caps <<<"${cap^^}"
		for cap in "${caps[@]}"; do
			[[ "${cap#CAP_}" != SYS_ADMIN && "${cap#CAP_}" != ALL ]] || elevated="RIOTBOX_EXTRA_ARGS ${flag}"
		done
	done
	# shellcheck disable=SC2312 # agent_bind_mounts only prints
	mapfile -d '' -t recs < <(agent_bind_mounts)
	for ((i = 0; i + 4 < ${#recs[@]}; i += 5)); do
		[[ -z "${recs[i + 2]}" ]] || taken["${recs[i + 2]}"]=1
	done
	for ((i = 0; i + 4 < ${#recs[@]}; i += 5)); do
		origin="${recs[i]}" src="${recs[i + 1]}" dst="${recs[i + 2]}" opts="${recs[i + 3]}" host="${recs[i + 4]}"
		IFS=, read -ra fields <<<"${opts}"
		for field in "${fields[@]}"; do
			[[ "${field}" == upperdir=* || "${field}" == workdir=* ]] || continue
			upper="$(realpath -m -- "${field#*=}")"
			for ((k = 0; k < ${#cfgs[@]}; k++)); do
				cfg="${cfgs[k]}" parent="${parents[k]}"
				# shellcheck disable=SC2310 # a test, not an action
				_config_under "${parent}" "${upper}" || _config_under "${upper}" "${reach[@]:reach_at[k]:reach_n[k]}" || continue
				echo "ERROR: ${origin} sets ${field}: podman writes the agent's changes there, and it reaches the riotbox config (${cfg}), which runs as you on the host." >&2
				echo "       Keep the overlay's upperdir and workdir away from ${parent} and the path to it." >&2
				echo "       See \"Config file security\" in" >&2
				echo "       https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/mounts.md" >&2
				return 1
			done
		done
		[[ "${host}" = 1 && -n "${src}" && -n "${dst}" ]] || continue
		rsrc="$(realpath -m -- "${src}")"
		reached=""
		for ((k = 0; k < ${#cfgs[@]}; k++)); do
			cfg="${cfgs[k]}" file="${files[k]}" parent="${parents[k]}"
			# shellcheck disable=SC2310 # a test, not an action
			_config_under "${parent}" "${rsrc}" || _config_under "${rsrc}" "${reach[@]:reach_at[k]:reach_n[k]}" || continue
			if [[ -n "${elevated}" ]]; then
				echo "ERROR: ${elevated} refuses ${origin} mounting ${src}: it reaches the riotbox config (${cfg}), and CAP_SYS_ADMIN could let the agent undo the read-only mount that protects it." >&2
				echo "       Mount a narrower directory, or run without ${elevated}." >&2
				echo "       See \"Config file security\" in" >&2
				echo "       https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/mounts.md" >&2
				return 1
			fi
			access="$(bind_mount_access "${opts}")"
			[[ "${access}" == rw ]] || continue
			for link in "${links[@]:link_at[k]:link_n[k]}"; do
				[[ "${link}" == "${rsrc%/}/"* ]] || continue
				echo "ERROR: ${origin} mounts ${src} read-write, and ${link} is a link on the path to the riotbox config (${cfg}): the agent could point it at a config of its own, which would run as you on the host." >&2
				echo "       Mount it read-only (:ro), or replace the link with what it points at." >&2
				echo "       See \"Config file security\" in" >&2
				echo "       https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/mounts.md" >&2
				return 1
			done
			# shellcheck disable=SC2310 # a test, not an action
			if _config_under "${parent}" "${rsrc}"; then
				echo "ERROR: ${origin} mounts ${src} read-write: it holds the riotbox config (${file}), which runs as you on the host at every launch." >&2
				echo "       Mount it read-only (:ro), or mount a different directory." >&2
				echo "       See \"Config file security\" in" >&2
				echo "       https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/mounts.md" >&2
				return 1
			fi
			[[ -n "${need_src[k]:-}" ]] || need_src[k]="${rsrc}"
			reached=1
		done
		[[ -z "${reached}" ]] || reach_src+=("${rsrc}") reach_dst+=("${dst}")
	done
	((${#reach_src[@]})) || return 0
	# Which config dirs are missing is decided before any is created: mkdir
	# -p of a nested one would create the outer with umask permissions, and
	# the outer would then no longer look missing to get its chmod 700.
	for ((k = 0; k < ${#cfgs[@]}; k++)); do
		[[ -z "${need_src[k]:-}" || -d "${parents[k]}" ]] || missing+=("${k}")
	done
	for k in "${missing[@]}"; do
		parent="${parents[k]}"
		if ! mkdir -p -- "${parent}" || ! chmod 700 -- "${parent}"; then
			echo "ERROR: could not create ${parent} to mount it read-only under ${need_src[k]}." >&2
			echo "       Create it yourself (mkdir -m 700 ${parent})." >&2
			echo "       See \"Config file security\" in" >&2
			echo "       https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/mounts.md" >&2
			return 1
		fi
	done
	for ((i = 0; i < ${#reach_src[@]}; i++)); do
		src="${reach_src[i]}" dst="${reach_dst[i]}"
		for ((j = 0; j < ${#dirs[@]}; j++)); do
			dir="${dirs[j]}"
			[[ "${dir}" == "${src%/}/"* ]] || continue
			dest="${dst%/}${dir#"${src%/}"}"
			[[ -z "${taken["${dest}"]:-}" && -z "${pinned["${dest}"]:-}" ]] || continue
			pinned["${dest}"]=1
			if [[ ! -d "${dir}" ]]; then
				echo "ERROR: ${dir}, on the path to the riotbox config (${cfgs[dir_cfg[j]]}), does not exist, so it cannot be protected under ${src}, and the agent could create it as a link." >&2
				echo "       Create it yourself, or fix ${vars[dir_cfg[j]]}." >&2
				echo "       See \"Config file security\" in" >&2
				echo "       https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/mounts.md" >&2
				return 1
			fi
			flag="type=bind,\"source=${dir//\"/\"\"}\",\"destination=${dest//\"/\"\"}\""
			[[ -z "${ro_dirs["${dir}"]:-}" ]] || flag+=",readonly"
			CONFIG_PROTECT_FLAGS+=(--mount "${flag}")
		done
	done
}
