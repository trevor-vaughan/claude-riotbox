#!/usr/bin/env bash
set -euo pipefail
# Set up mounts and launch a container with the given command.
# Required env: CONTAINER_CMD, IMAGE_NAME, ROOT_DIR
# Optional env: RIOTBOX_PROJECTS, RIOTBOX_NETWORK, RIOTBOX_NESTED, RIOTBOX_SOCKET,
#               RIOTBOX_HEADROOM, RIOTBOX_CONTEXT_MODE, RIOTBOX_EGRESS,
#               RIOTBOX_EGRESS_CONF, RIOTBOX_EXEC_TRACE
# Arguments: command and args to run inside the container

# Source config for persistent defaults (e.g. RIOTBOX_NETWORK=none). These
# files use the `: "${VAR:=default}"` pattern, so sourcing the user (XDG) file
# BEFORE the system (/etc) file yields the documented precedence:
#   env  >  $XDG_CONFIG_HOME/riotbox  >  /etc/riotbox  >  built-in default
# (env wins because := only assigns when unset; XDG wins over /etc because a
# value it sets first survives the later /etc source). RIOTBOX_SYSCONF_DIR
# overrides the system dir (default /etc/riotbox) for relocatable installs/tests.
# riotbox_config_vet refuses a config that anyone else could have written.
# shellcheck source=../scripts/lib/bind-mounts.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../scripts/lib/bind-mounts.sh"
# shellcheck source=../scripts/lib/host-config.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../scripts/lib/host-config.sh"
# shellcheck disable=SC2310 # it has already said why it failed
riotbox_config_vet || exit 1
# The directory was chosen before any config ran; a config file must not move it.
# XDG_CONFIG_HOME, else HOME, selects the default directory, which consumers
# re-derive after this, so that is held fixed too, as the resolver derives it.
_riotbox_config_dir_chosen="${RIOTBOX_CONFIG_DIR:-}"
_riotbox_default_chosen="${XDG_CONFIG_HOME:-${HOME:-}/.config}"
for _riotbox_config in "${RIOTBOX_CONFIG_FILES[@]}"; do
	# shellcheck disable=SC1090
	source "${_riotbox_config}"
done
unset _riotbox_config
if [[ "${RIOTBOX_CONFIG_DIR:-}" != "${_riotbox_config_dir_chosen}" ]]; then
	echo "ERROR: a config file changed RIOTBOX_CONFIG_DIR (from '${_riotbox_config_dir_chosen}' to '${RIOTBOX_CONFIG_DIR:-}'): it would redirect which config is read. Set it in the environment, not in a config file." >&2
	exit 1
fi
if [[ "${XDG_CONFIG_HOME:-${HOME:-}/.config}" != "${_riotbox_default_chosen}" ]]; then
	echo "ERROR: a config file changed XDG_CONFIG_HOME or HOME, moving the default config dir \${XDG_CONFIG_HOME:-\${HOME}/.config} (from '${_riotbox_default_chosen}' to '${XDG_CONFIG_HOME:-${HOME:-}/.config}'): it would redirect which config is read. Set them in the environment, not in a config file." >&2
	exit 1
fi
unset _riotbox_config_dir_chosen _riotbox_default_chosen

# A value nobody defined must not read as "off": each of these changes what the
# agent can reach, and a typo in one that tightens the sandbox would open it.
# shellcheck source=../scripts/lib/env-bool.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../scripts/lib/env-bool.sh"
# shellcheck disable=SC2310 # it has already said why it failed
env_bool_check RIOTBOX_OVERLAY RIOTBOX_READONLY RIOTBOX_NESTED RIOTBOX_SOCKET || exit 1
# shellcheck source=../agents/registry.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../agents/registry.sh"
# shellcheck disable=SC2310 # it has already said why it failed
agent_host_config_check || exit 1
case "${RIOTBOX_NETWORK:-}" in
"" | none) ;;
*)
	printf 'ERROR: RIOTBOX_NETWORK must be none, or unset for a network (got %q)\n' "${RIOTBOX_NETWORK}" >&2
	exit 1
	;;
esac

# Mutual-exclusion guard for the two container-runtime delegation modes.
# Fires before any side-effectful work (mount setup, image lookup, podman
# invocation) so an obviously-broken env never reaches the run command.
if [[ "${RIOTBOX_NESTED:-}" = "1" ]] && [[ "${RIOTBOX_SOCKET:-}" = "1" ]]; then
	cat >&2 <<'EOF'
ERROR: RIOTBOX_NESTED=1 and RIOTBOX_SOCKET=1 are mutually exclusive.

  RIOTBOX_NESTED=1   Run a podman engine inside the container. Isolated,
                     uses vfs storage, every session re-pulls images.
  RIOTBOX_SOCKET=1   Bind-mount the host podman socket. Shared image
                     cache and auth across sessions; container has
                     effective root on the host.

Pick one. See "Container runtime modes" in
https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/runtime-modes.md for trade-offs.
EOF
	exit 1
fi

# Mutual-exclusion guard for the two context-reduction features. Both keep tool
# output out of the model's context, at different layers — headroom compresses
# payloads in flight through a local proxy, Context Mode keeps them out of the
# transcript through a PreToolUse hook. They compose in principle, but the
# combination is unmeasured and doubles the surface where a session can
# misbehave, so only one is supported at a time. Fires here, beside the
# NESTED/SOCKET guard and before any side-effectful work, so an obviously
# contradictory env never reaches mount setup.
if [[ "${RIOTBOX_CONTEXT_MODE:-}" = "1" ]] && [[ "${RIOTBOX_HEADROOM:-}" = "1" ]]; then
	cat >&2 <<'EOF'
ERROR: RIOTBOX_CONTEXT_MODE=1 and RIOTBOX_HEADROOM=1 are mutually exclusive.

  RIOTBOX_HEADROOM=1      Compress payloads in flight through a local
                          proxy. Unconditional — the proxy sees every
                          request.
  RIOTBOX_CONTEXT_MODE=1  Keep large tool output out of the transcript
                          entirely, searchable on demand from a local
                          FTS5 store.

Pick one. See "Context Mode" in
https://github.com/trevor-vaughan/claude-riotbox/blob/main/docs/usage/context-compression.md for trade-offs.
EOF
	exit 1
fi

# RIOTBOX_EGRESS=1 refuses, before any side effect, the settings that would
# let the agent route around its egress proxy. See libexec/egress-lib.sh.
# Any other value is an error: a security switch must not fail open.
case "${RIOTBOX_EGRESS:-}" in
"" | 0 | 1) ;;
*)
	printf 'ERROR: RIOTBOX_EGRESS must be 0 or 1 (got %q)\n' "${RIOTBOX_EGRESS}" >&2
	exit 1
	;;
esac
# RIOTBOX_EGRESS_CONF=<file> gives the session its own egress.conf in place
# of the user's (libexec/egress-lib.sh egress_start, egress_guard_conf)
# and turns egress mode on. With RIOTBOX_EGRESS=0 it is a contradiction,
# refused rather than run without the proxy; a file that cannot be read is
# refused rather than read as empty, which would widen the allowlist.
if [[ -n "${RIOTBOX_EGRESS_CONF:-}" ]]; then
	if [[ "${RIOTBOX_EGRESS:-}" = "0" ]]; then
		echo "ERROR: RIOTBOX_EGRESS_CONF needs egress mode, but RIOTBOX_EGRESS=0" >&2
		exit 1
	fi
	if ! _egress_conf="$(realpath -e -- "${RIOTBOX_EGRESS_CONF}" 2>/dev/null)"; then
		printf 'ERROR: RIOTBOX_EGRESS_CONF: %q does not exist\n' "${RIOTBOX_EGRESS_CONF}" >&2
		exit 1
	fi
	if [[ ! -f "${_egress_conf}" || ! -r "${_egress_conf}" ]]; then
		printf 'ERROR: RIOTBOX_EGRESS_CONF: %q is not a readable regular file\n' "${RIOTBOX_EGRESS_CONF}" >&2
		exit 1
	fi
	RIOTBOX_EGRESS_CONF="${_egress_conf}"
	RIOTBOX_EGRESS=1
	unset _egress_conf
fi
if [[ "${RIOTBOX_EGRESS:-}" = "1" ]]; then
	# shellcheck source=./egress-lib.sh disable=SC1091
	source "$(dirname "${BASH_SOURCE[0]}")/egress-lib.sh" || exit 1
	# shellcheck disable=SC2310 # it has already said why it failed
	egress_gate || exit 1
fi

# RIOTBOX_EXEC_TRACE=fast|full records what the agent runs (libexec/trace-lib.sh).
# A value that is not one of those is refused here, before any side effect.
# shellcheck source=./trace-lib.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/trace-lib.sh"
# shellcheck disable=SC2310 # it has already said why it failed
trace_gate || exit 1

# RIOTBOX_ANYWHERE=1 (set only by `riotbox anywhere`) publishes the Yep
# Anywhere port. Gated here, before any side effect, so a refused bind address
# or an incompatible mode leaves nothing behind. See libexec/anywhere-lib.sh.
ANYWHERE_FLAGS=()
if [[ "${RIOTBOX_ANYWHERE:-}" = "1" ]]; then
	# shellcheck source=./anywhere-lib.sh disable=SC1091
	source "$(dirname "${BASH_SOURCE[0]}")/anywhere-lib.sh"
	# shellcheck disable=SC2310 # it has already said why it failed
	anywhere_gate || exit 1
fi

# From here on each project is the directory it is now (pin_projects).
source "${ROOT_DIR}/scripts/mount-projects.sh"
# shellcheck disable=SC2310 # it has already said why it failed
pin_projects "${RIOTBOX_PROJECTS:-}" || exit 1

# A linked git worktree has no usable .git inside the container. Ask before any
# session state is created, so declining leaves nothing behind.
# shellcheck source=./worktree-prompt.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/worktree-prompt.sh"
worktree_prompt || exit 1

# Overlay guard, part 1: an overlay-accept's snapshot holds reviewed changes
# that were never applied or put back. Checked before setup_projects, which
# creates overlay/<name>/upper: an accept still at its prompt has renamed its
# upper to the snapshot, and can put it back only while no upper exists.
# Checked again afterwards for a snapshot the migration just adopted.
refuse_stranded_overlay_snapshot() {
	local snapshot
	for snapshot in "${RIOTBOX_STATE_DIR}/overlay"/*/; do
		snapshot="${snapshot%/}"
		# shellcheck disable=SC2310 # designed to be tested in conditions
		overlay_is_stranded_snapshot "${snapshot}" || continue
		echo "ERROR: An overlay-accept that was interrupted (or is still running) left its changes in ${snapshot}." >&2
		echo "  Put them back, then review them again:" >&2
		# shellcheck disable=SC2312 # quoting cannot fail
		echo "    mv -T $(quote_words "${snapshot}" "${snapshot%.accepting.*}/upper")" >&2
		print_overlay_commands diff
		exit 1
	done
}
if [[ "${RIOTBOX_OVERLAY:-}" = "1" ]]; then
	# shellcheck source=../scripts/lib/overlay-ignore.sh disable=SC1091
	source "${ROOT_DIR}/scripts/lib/overlay-ignore.sh"
	resolve_projects "${RIOTBOX_PROJECTS:-}"
	# The snapshot check reads the state dir, so an old-key session must be
	# under this set's key first (setup_projects' call is then a no-op).
	# shellcheck disable=SC2310 # it has already said why it failed
	migrate_session_key || exit 1
	refuse_stranded_overlay_snapshot
fi

setup_projects "${RIOTBOX_PROJECTS:-}"

# The session key labels every container of the session, so overlay-accept and
# overlay-reject (scripts/overlay.sh) can refuse while one still runs and can
# change the overlay. Container names cannot serve: generate_container_name
# gives every launch a random suffix. detect-mounts.sh needs it too:
# RIOTBOX_CACHE_SCOPE=project names the cache volumes from it.
SESSION_KEY="$(basename "${RIOTBOX_SESSION_DIR}")"
MOUNTS="$("${ROOT_DIR}/scripts/detect-mounts.sh" "--session-key=${SESSION_KEY}")"
# shellcheck disable=SC2310 # stat has already said why it failed
pin_mounts "${MOUNTS}" || exit 1

# RIOTBOX_OVERLAY=1 requires podman (Docker has no equivalent)
if [[ "${RIOTBOX_OVERLAY:-}" = "1" ]]; then
	if [[ "$(basename "${CONTAINER_CMD}")" != "podman" ]]; then
		echo "ERROR: Overlay mode requires podman. Docker is not supported." >&2
		exit 1
	fi
fi

# Overlay guard, part 2: block launch if pending overlay data exists, or a
# snapshot, checked after setup_projects, whose migration may have just
# adopted either. Derived
# caches (a CodeGraph index) are not pending data — a session that only
# rebuilt its index must not lock the next launch. See
# scripts/lib/overlay-ignore.sh.
if [[ "${RIOTBOX_OVERLAY:-}" = "1" ]]; then
	refuse_stranded_overlay_snapshot
	overlay_base="${RIOTBOX_STATE_DIR}/overlay"
	if [[ -d "${overlay_base}" ]]; then
		for overlay_subdir in "${overlay_base}"/*/; do
			[[ -d "${overlay_subdir}/upper" ]] || continue
			# shellcheck disable=SC2310 # designed to be tested in conditions
			if overlay_upper_has_changes "${overlay_subdir}/upper"; then
				echo "ERROR: Pending overlay data exists. Accept or reject before starting a new session." >&2
				echo "  Review the changes, then apply them to the project(s) or discard them:" >&2
				print_overlay_commands diff accept reject
				exit 1
			fi
		done
	fi
fi

# Generate a unique session identifier for this container run.
# Passed into the container so the entrypoint can name the session branch.
_session_ts="$(date +%Y%m%d-%H%M%S)"
_session_rand="$(head -c4 /dev/urandom | od -An -tx1 | tr -d ' \n')"
SESSION_ID="${_session_ts}-${_session_rand}"

# Podman rootless --userns=keep-id preserves the host user's UID/GID inside
# the container. Both uid= and gid= are passed explicitly: podman's default
# substitution fills the inner GID slot from host_uid (not host_gid), so when
# host uid != gid (a user whose primary group differs from their useradd-
# implicit group) the kernel-level gid_map keep-id slot lands on host_uid
# rather than the real host_gid.
#
# --user is layered on top of --userns=keep-id for a second, independent
# reason: podman's /etc/passwd rewrite for keep-id stamps the image's user
# entry as `llm:x:HOST_UID:HOST_UID` regardless of `:gid=`, so the
# process started from the image's USER directive would run with
# egid=HOST_UID, not HOST_GID — even though the kernel gid_map is now
# correct. --user X:Y bypasses /etc/passwd and forces the process's runtime
# uid/gid directly, so id -g returns HOST_GID, nested-podman-setup.sh
# derives /etc/subgid by splitting around the right value, and inner
# podman's newgidmap call references the kernel's keep-id slot. Without
# both knobs set, inner podman fails with `newgidmap: write to gid_map
# failed: Operation not permitted` on the first `podman run`. With
# host uid == host gid both are no-ops; with mismatched uid/gid both are
# load-bearing. The Containerfile builds llm with the host user's UID *and*
# GID (build.sh threads both as build-args), so an image built for the
# running user has its USER entry already aligned and these flags become
# no-ops; they remain in place as defense for images built without
# HOST_GID (older builds, manual `podman build` invocations, or an image
# shared across hosts with different uid/gid combinations).
#
# Default mode uses the bare 1-uid mapping; nested mode widens to
# size=65536 so the inner container can carve out subordinate uids for
# itself while this outer container still owns its bind-mounted host paths
# (project dirs and the RiotBox session dir keep their on-disk owner:group).
USERNS_FLAG=""
INIT_FLAG=""
USER_FLAG=""
if [[ "$(basename "${CONTAINER_CMD}")" = "podman" ]]; then
	_uid="$(id -u)"
	_gid="$(id -g)"
	if [[ "${RIOTBOX_NESTED:-}" = "1" ]]; then
		USERNS_FLAG="--userns=keep-id:uid=${_uid},gid=${_gid},size=65536"
	else
		USERNS_FLAG="--userns=keep-id:uid=${_uid},gid=${_gid}"
	fi
	USER_FLAG="--user ${_uid}:${_gid}"
	# catatonit (podman's --init) segfaults on EL10; not needed anyway
	INIT_FLAG="--init=false"
fi

# RIOTBOX_NETWORK=none disables outbound network (prevents exfiltration)
NET_FLAG=""
if [[ "${RIOTBOX_NETWORK:-}" = "none" ]]; then
	NET_FLAG="--network=none"
fi

# Say what the session can reach, for `shell` as well as `run`. RIOTBOX_EGRESS
# is final here: RIOTBOX_EGRESS_CONF has already turned it on.
if [[ -n "${NET_FLAG}" ]]; then
	echo "   Network : none (outbound network disabled)"
elif [[ "${RIOTBOX_EGRESS:-}" = "1" ]]; then
	echo "   Network : enabled, through the egress proxy"
else
	echo "   Network : enabled"
fi
echo "   Mounts  : see 'riotbox mounts' (includes any credential files)"

# RIOTBOX_NESTED=1 enables podman-in-podman. This is intentionally a much
# broader trust model than the default — turning it on requires loosening
# every protection that prevents an inner OCI runtime from initializing.
# All of these are scoped to nested mode; default mode keeps the tighter
# profile (single-uid keep-id, masked /proc/sys, no SYS_ADMIN cap).
#
#   --device /dev/fuse                 fuse-overlayfs (outer) storage driver
#   --device /dev/net/tun              pasta networking (TAP device)
#   --security-opt label=disable       SELinux confinement off (transition
#                                      between outer container_t and inner
#                                      container processes is disallowed
#                                      under default policy)
#   --security-opt unmask=ALL          Removes every default OCI mask AND
#                                      readonly path on /proc and /sys.
#                                      Inner crun's setup writes to
#                                      /proc/sys/net/ipv4/ping_group_range
#                                      and mounts a fresh /proc, neither of
#                                      which works under the default mask.
#                                      Narrower targets (unmask=/proc/sys
#                                      or unmask=…ping_group_range) DO NOT
#                                      WORK — verified empirically.
#   --cap-add=SYS_ADMIN                Inner crun calls sethostname() and
#                                      mount() during container setup; the
#                                      default rootless bounding set
#                                      excludes CAP_SYS_ADMIN. The cap is
#                                      bounded by the outer userns.
#
# Inner storage MUST be vfs (not overlay/fuse-overlayfs); the inner crun
# fails on `mkdir /run/secrets` under nested overlay. The vfs override,
# /etc/sub{u,g}id alignment, and v3 file caps on newuidmap/newgidmap (v2
# caps don't apply when the running process isn't root in its userns) are
# handled at runtime by container/nested-podman-setup.sh.
NESTED_FLAGS=""
if [[ "${RIOTBOX_NESTED:-}" = "1" ]]; then
	NESTED_FLAGS="--device /dev/fuse \
        --device /dev/net/tun \
        --security-opt label=disable \
        --security-opt unmask=ALL \
        --cap-add=SYS_ADMIN"
fi

# RIOTBOX_OVERLAY=1 needs FUSE device access for fuse-overlayfs
OVERLAY_FLAGS=""
if [[ "${RIOTBOX_OVERLAY:-}" = "1" ]]; then
	OVERLAY_FLAGS="--device /dev/fuse"
fi

# RIOTBOX_SOCKET=1 bind-mounts the host's podman socket and sets
# CONTAINER_HOST so in-container podman is a remote client of the host
# engine. Detection and the failure path live in socket-vars.sh — a missing
# or non-responsive socket fails loud here, not silently at runtime.
SOCKET_FLAGS=""
if [[ "${RIOTBOX_SOCKET:-}" = "1" ]]; then
	# shellcheck source=./socket-vars.sh disable=SC1091  # source path resolves only from libexec/; safe to skip follow
	source "$(dirname "${BASH_SOURCE[0]}")/socket-vars.sh"
	SOCKET_FLAGS="$(socket_flags)" || exit 1
fi

# ── SELinux pre-labeling ─────────────────────────────────────────────────────
# Files created by setup_projects (mkdir, cp) inherit the parent directory's
# SELinux type (e.g. user_home_t). The :z mount flag asks the runtime to
# relabel at start, but with nested mounts the ordering is non-deterministic —
# the container process can hit files before their mount's relabel completes.
# In Enforcing mode this produces AVC denials; in Permissive mode the denials
# are logged without blocking, but still pollute the audit log and mask real
# issues. Pre-label everything we created — the session dir and the state dir
# whose subdirs are mounted — so the context is already correct.
#
# Guard on chcon (the tool we actually call), not getenforce — a system can
# have SELinux in the kernel without the getenforce binary installed, but if
# chcon is missing there is nothing we can do regardless.
if command -v chcon &>/dev/null; then
	chcon -R -t container_file_t "${RIOTBOX_SESSION_DIR}" "${RIOTBOX_STATE_DIR}" 2>/dev/null || true
fi

# shellcheck source=./passthrough-vars.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/passthrough-vars.sh"
# Must run before passthrough_flags: KEY=VALUE entries are exported into
# this shell's env so the podman child process (which receives `-e KEY`
# without a value) can read them by name. Inside a subshell the export
# would die — that's why this call is direct, not $(...).
# Failure (invalid KEY) propagates via `return 1`; `set -euo pipefail`
# at the top of this file aborts the launch. Do NOT add `|| true` or
# wrap this call in a subshell — either would silently swallow KEY
# validation failures and start the container with missing env vars.
passthrough_export
PASSTHROUGH_FLAGS="$(passthrough_flags)"

# While nobody has decided about host config, say what the agent does not get.
# shellcheck source=./host-config-notice.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/host-config-notice.sh"
host_config_notice "${RIOTBOX_AGENT:-claude}"

# Must run before credfile_flags(): if the user accepts, this exports
# GOOGLE_APPLICATION_CREDENTIALS, which credfile-vars.sh then picks up and
# turns into the bind-mount + env-rewrite pair.
# shellcheck source=./vertex-adc-prompt.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/vertex-adc-prompt.sh"
# Only for a session that will route to Vertex.
if [[ " ${PASSTHROUGH_FLAGS} " == *" -e CLAUDE_CODE_USE_VERTEX "* ]]; then
	vertex_adc_prompt
fi

# RIOTBOX_EXTRA_ARGS is a raw relief valve into the engine run command. Gate it
# before assembling the command: prompt on a TTY, require RIOTBOX_EXTRA_ARGS_ACK=1
# to proceed without a TTY, abort otherwise. See extra-args.sh for the contract.
# NOTE: setup_projects (above) has already created the session directory and run
# agent host_sync hooks by this point; aborting here does not roll those back.
# The session dir is idempotent across runs, so this is acceptable.
# shellcheck source=./extra-args.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/extra-args.sh"
extra_args_gate || exit 1

# shellcheck source=./credfile-vars.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/credfile-vars.sh"
CREDFILE_FLAGS="$(credfile_flags)"

# config_protect_mounts pins the user's riotbox config dir read-only wherever
# an agent mount reaches it (`riotbox ~`): the agent runs as the user, and
# the config runs on the host at the next launch.
# shellcheck disable=SC2310 # it has already said why it failed
config_protect_mounts || exit 1

# RIOTBOX_EGRESS=1: start this launch's proxy last, after every check
# that can abort, so an abort leaves nothing to clean up. The one exception
# is egress_gate_env, which needs the injected names egress_start returns;
# when it refuses, the EXIT trap removes the proxy. egress_start sets
# EGRESS_FLAGS and an EXIT trap that removes the proxy when the agent exits,
# and exports a placeholder over each key the proxy injects, which
# PASSTHROUGH_FLAGS (set above) then passes instead of the key.
# egress_mask_data hides the egress root (every session's proxy config) from
# the agent wherever its mounts reach it, e.g. `riotbox ~`.
# egress_guard_conf refuses a read-write mount that reaches RIOTBOX_EGRESS_CONF.
EGRESS_FLAGS=()
EGRESS_MASK_FLAGS=()
if [[ "${RIOTBOX_EGRESS:-}" = "1" ]]; then
	# shellcheck disable=SC2310 # it has already said why it failed
	egress_gate_mounts || exit 1
	# shellcheck disable=SC2310 # it has already said why it failed
	egress_mask_data || exit 1
	# shellcheck disable=SC2310 # it has already said why it failed
	egress_guard_conf || exit 1
	# shellcheck disable=SC2310 # it has already said why it failed
	egress_start || exit 1
	# shellcheck disable=SC2310 # it has already said why it failed
	egress_gate_env || exit 1
fi

# RIOTBOX_EXEC_TRACE: make the session's trace dir and its flags. Last of the
# checks that can abort, as egress_start is, so an abort leaves nothing behind.
# shellcheck disable=SC2310 # it has already said why it failed
trace_start || exit 1

# The riotbox config dir: the container reads plugins.conf and
# startup_scripts/ from ~/.config/riotbox, and a nested riotbox its config.
# It gets a copy made for this launch, never the directory: the host runs
# config, mounts.conf and egress.conf as the user, and a read-only bind is
# undone by an agent with CAP_SYS_ADMIN (RIOTBOX_NESTED=1). Each launch has
# its own copy, removed on exit, so no launch reads a copy another session
# could have changed. A dry run makes no state dir, so it mounts none.
CONFIG_COPY_FLAGS=()
CONFIG_COPY_DIR=""
# shellcheck disable=SC2310 # it has already said why it failed
riotbox_config_dir || exit 1
# shellcheck disable=SC2154 # set by riotbox_config_dir
config_copy_src="${RIOTBOX_ACTIVE_CONFIG_DIR}"
# _agents_sync_back — let each agent take back what a session renewed of the
# sign-ins its host_sync gave out. When the terminal closes before the session
# ends, the next launch's host_sync does it.
# shellcheck disable=SC2317,SC2329 # called by _launch_on_exit
_agents_sync_back() {
	local agent
	# shellcheck disable=SC2154 # AGENT_REGISTRY is set by agents/registry.sh, sourced above
	for agent in "${AGENT_REGISTRY[@]}"; do
		# shellcheck disable=SC2310 # a predicate
		agent_host_mapped "${agent}" || continue
		# shellcheck disable=SC2310 # it has already said why it failed
		! declare -F "agent_${agent}_host_sync_back" >/dev/null || agent_call "${agent}" host_sync_back "${RIOTBOX_STATE_ROOT}" || :
	done
}
# shellcheck disable=SC2317,SC2329 # called by the EXIT trap
_launch_on_exit() {
	local rc=$?
	trap '' INT TERM HUP
	[[ -z "${CONFIG_COPY_DIR}" ]] || rm -rf -- "${CONFIG_COPY_DIR}"
	if [[ "${RIOTBOX_EGRESS:-}" = "1" ]]; then
		# It exits, and this is not all there is to do.
		(_egress_on_exit "${rc}") || :
	fi
	# shellcheck disable=SC2310 # nothing after it depends on it
	_agents_sync_back || :
	# Set while a session runs: this launch was cut short.
	# shellcheck disable=SC2310 # nothing after it depends on it
	[[ -z "${git_commands_due:-}" ]] || _git_commands_after || :
	exit "${rc}"
}
if [[ "${RIOTBOX_DRY_RUN:-0}" != "1" ]]; then
	# Replaces egress_start's EXIT trap, which _launch_on_exit runs.
	trap _launch_on_exit EXIT
	trap 'exit 129' HUP
	trap 'exit 130' INT
	trap 'exit 143' TERM
fi
if [[ -d "${config_copy_src}" && "${RIOTBOX_DRY_RUN:-0}" != "1" ]]; then
	CONFIG_COPY_DIR="$(mktemp -d "${RIOTBOX_STATE_DIR}/riotbox-config.XXXXXX")" || exit 1
	if ! cp -a -- "${config_copy_src}/." "${CONFIG_COPY_DIR}/"; then
		echo "ERROR: could not copy ${config_copy_src} for the container; nothing was started." >&2
		echo "       Make every entry in it readable by you, or move out what the container should not see." >&2
		exit 1
	fi
	CONFIG_COPY_FLAGS=(-v "${CONFIG_COPY_DIR}:/home/llm/.config/riotbox:ro,z")
fi

# -t only on a terminal: podman warns "input device is not a TTY" otherwise,
# on every piped or scheduled run.
TTY_FLAG=()
if [[ -t 0 ]]; then
	TTY_FLAG=(-t)
fi

# What each project's repository tells git to run: the agent can add to it, and
# the user's own next git command there obeys. Compared with what the last launch
# saw, because that one may have been cut short or still have a session running,
# and again after this session.
# shellcheck source=../scripts/lib/repo-commands.sh disable=SC1091
source "$(dirname "${BASH_SOURCE[0]}")/../scripts/lib/repo-commands.sh"

# _git_commands_warn <project> <new lines> <who changed it>
#   Of a hash in a line, its first digits are enough to read.
_git_commands_warn() {
	{
		printf 'WARNING: %s changed what git runs in %q:\n' "$3" "$1"
		printf '%s\n' "$2" | sed -E 's/^/           /; s/\(([0-9a-f]{12})[0-9a-f]{52}\)$/(\1)/'
		echo "         Your own git, your editor's included, runs these as you. Check them"
		echo "         before you use git there: names that start with ./ are in the project, the"
		echo "         others in its repository ($(printf '%q' "$1")/.git)."
	} >&2
}

# _git_commands_unknown <project>
_git_commands_unknown() {
	printf 'WARNING: could not check whether a session changed what git runs in %q.\n' "$1" >&2
}

# _git_commands_after — report what is new since this launch looked.
_git_commands_after() {
	local i now added before
	for i in "${!PROJECT_DIRS[@]}"; do
		if ! now="$(repo_commands "${PROJECT_DIRS[i]}")"; then
			_git_commands_unknown "${PROJECT_DIRS[i]}"
			continue
		fi
		# What the first look did not reach was known before, unless this one is
		# as shallow: then what is new to it was not there.
		before="${git_commands_before[i]}"
		# shellcheck disable=SC2310 # an answer
		if [[ -z "${git_commands_shallow[i]}" ]] || ! repo_commands_shallow "${now}"; then
			before="$(printf '%s\n' "${before}" "${git_commands_known[i]}" | LC_ALL=C sort -u)"
		fi
		added="$(repo_commands_new "${PROJECT_DIRS[i]}" "${now}" "${before}")"
		[[ -z "${added}" ]] || _git_commands_warn "${PROJECT_DIRS[i]}" "${added}" "${git_commands_who[i]}"
		# With the terminal gone nobody has read it: the next launch says it again.
		[[ -n "${git_commands_due}" ]] || repo_commands_keep "${PROJECT_DIRS[i]}" "${now}" || :
	done
}

# git_commands_before is what was there and known, git_commands_who the culprit
# for what is not in it. After an incomplete look git_commands_known has what
# earlier ones saw, and git_commands_shallow tells which kind it was.
git_commands_before=() git_commands_known=() git_commands_shallow=() git_commands_who=() git_commands_due=""
if [[ "${RIOTBOX_DRY_RUN:-0}" != "1" ]]; then
	for _project in "${PROJECT_DIRS[@]}"; do
		_who="this session" _known="" _shallow=""
		if _now="$(repo_commands "${_project}")"; then
			_added="$(repo_commands_new "${_project}" "${_now}")"
			repo_commands_keep "${_project}" "${_now}" ||
				echo "WARNING: cannot write to ${RIOTBOX_STATE_ROOT}: if this session is cut short, nobody will tell what it made git run in ${_project}." >&2
			# shellcheck disable=SC2310 # an answer
			if repo_commands_partial "${_now}"; then
				_known="$(repo_commands_known "${_project}")" || _known=""
				! repo_commands_shallow "${_now}" || _shallow=1
				_who="this session, or something before it that RiotBox had not seen yet,"
			fi
			if [[ -n "${_added}" ]]; then
				_git_commands_warn "${_project}" "${_added}" "something, since the last session here began or ended,"
				echo "         It can be a session that is still running or was cut short, or you." >&2
				# A full-screen agent hides this, so it is said again afterwards.
				_now="$(LC_ALL=C comm -23 <(printf '%s\n' "${_now}") <(printf '%s\n' "${_added}"))"
				_known="$(LC_ALL=C comm -23 <(printf '%s\n' "${_known}") <(printf '%s\n' "${_added}"))"
				_who="this session, or one before or beside it,"
			fi
		else
			_git_commands_unknown "${_project}"
		fi
		git_commands_before+=("${_now}")
		git_commands_known+=("${_known}")
		git_commands_shallow+=("${_shallow}")
		git_commands_who+=("${_who}")
	done
	git_commands_due=1
fi

# The container checks its mounts before the image's entrypoint runs. After
# repo_commands, so that the host looks at the projects as late as it can.
# shellcheck disable=SC2310 # each has already said why it failed
# shellcheck disable=SC2154 # TRACE_FLAGS is set by trace-lib.sh
if ! mount_flags_check || ! pin_mounts "${CONFIG_COPY_FLAGS[*]} ${TRACE_FLAGS[*]} ${EGRESS_FLAGS[*]} ${CONFIG_PROTECT_FLAGS[*]}" ||
	! mount_pins_entrypoint || ! mount_pins_prepare; then
	exit 1
fi

engine_rc=0
# shellcheck disable=SC2086,SC2248  # intentional word splitting for multi-flag vars
# shellcheck disable=SC2154  # IMAGE_NAME is required env — set by the caller (riotbox CLI)
# shellcheck disable=SC2310,SC2312 # mount_pins_guest prints a function and a file of this tree
${CONTAINER_CMD} run --rm -i "${TTY_FLAG[@]}" --log-driver=none ${USERNS_FLAG} ${USER_FLAG} ${INIT_FLAG} \
	--name "${CONTAINER_NAME}" \
	--label "riotbox.session=${SESSION_KEY}" \
	${NET_FLAG} \
	"${EGRESS_FLAGS[@]}" \
	"${ANYWHERE_FLAGS[@]}" \
	"${TRACE_FLAGS[@]}" \
	${NESTED_FLAGS} \
	${OVERLAY_FLAGS} \
	${SOCKET_FLAGS} \
	${PROJECT_VOLUME_FLAGS} \
	${MOUNTS} \
	"${CONFIG_COPY_FLAGS[@]}" \
	${PASSTHROUGH_FLAGS} \
	${CREDFILE_FLAGS} \
	-e SESSION_ID="${SESSION_ID}" \
	${SESSION_BRANCH:+-e SESSION_BRANCH="${SESSION_BRANCH}"} \
	${RIOTBOX_PLUGINS:+-e RIOTBOX_PLUGINS="${RIOTBOX_PLUGINS}"} \
	${RIOTBOX_AGENT:+-e RIOTBOX_AGENT="${RIOTBOX_AGENT}"} \
	${RIOTBOX_NESTED:+-e RIOTBOX_NESTED="${RIOTBOX_NESTED}"} \
	${RIOTBOX_HEADROOM:+-e RIOTBOX_HEADROOM="${RIOTBOX_HEADROOM}"} \
	${RIOTBOX_GIT_AI:+-e RIOTBOX_GIT_AI="${RIOTBOX_GIT_AI}"} \
	${RIOTBOX_CONTEXT_MODE:+-e RIOTBOX_CONTEXT_MODE="${RIOTBOX_CONTEXT_MODE}"} \
	${RIOTBOX_CONTEXT_MODE:+-e RIOTBOX_SESSION_KEY="${SESSION_KEY}"} \
	${RIOTBOX_HEADROOM_PROXY_TIMEOUT:+-e RIOTBOX_HEADROOM_PROXY_TIMEOUT="${RIOTBOX_HEADROOM_PROXY_TIMEOUT}"} \
	${RIOTBOX_EXTRA_ARGS:-} \
	"${EGRESS_MASK_FLAGS[@]}" \
	"${CONFIG_PROTECT_FLAGS[@]}" \
	-w "${WORKDIR}" \
	--entrypoint /usr/bin/bash \
	"${IMAGE_NAME}" \
	-p -c "$(mount_pins_guest)" riotbox-mounts "${MOUNT_PIN_ARGS[@]}" -- "${MOUNT_PIN_ENTRYPOINT[@]}" \
	"$@" || engine_rc=$?

if [[ -n "${git_commands_due}" ]]; then
	git_commands_due=""
	_git_commands_after
fi
exit "${engine_rc}"
