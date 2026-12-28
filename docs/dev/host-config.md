# How host config protection works

Back to the [docs index](../README.md) · [project README](../../README.md).

Maintainer-facing reference for `scripts/lib/host-config.sh`: why the host
config is guarded and what each function guarantees.

- **Using it** → [README § Config file security](../usage/mounts.md#config-file-security)
- **Its place in the threat model** → [THREAT_MODEL § Host config](../../THREAT_MODEL.md#host-config-sourced-as-bash)

## The problem

`$XDG_CONFIG_HOME/riotbox/config` and `$RIOTBOX_SYSCONF_DIR/config` are bash
that riotbox sources as the user. The agent also runs as the user, so any
path where it can write one, or move a name on the way to one, is code
execution on the host at the next launch. Two gaps: a config that others can
write (`riotbox_config_vet`), and one that the agent can (`config_protect_mounts`).

## `riotbox_config_dir`

Sets `RIOTBOX_ACTIVE_CONFIG_DIR`, the directory every host-side consumer reads the user config from (`riotbox_config_vet`, `detect-mounts.sh` for `mounts.conf`, `egress-lib.sh` for `egress.conf`, the config copy in `libexec/launch.sh`, `config_protect_mounts`). None re-derives the path.

- The value is `RIOTBOX_CONFIG_DIR` from the environment; when it is unset or empty, `${XDG_CONFIG_HOME:-${HOME}/.config}/riotbox`. It is not the variable itself because `detect-mounts.sh` used `RIOTBOX_CONFIG_DIR` internally before the override existed.
- A set value must be absolute. A trailing slash is stripped (`/` stays). A leading `~` gets its own message: only the shell expands it, and it did not. Any other relative value is refused. Both return 1.
- A missing directory is valid: it means no user config.
- It must run before any config file is sourced. `libexec/launch.sh` records `RIOTBOX_CONFIG_DIR` and the default directory `${XDG_CONFIG_HOME:-${HOME}/.config}`, sources the configs, and refuses the launch if either changed (for `RIOTBOX_CONFIG_DIR` unset and empty compare equal, as the resolver treats them alike; the default is compared as the resolver derives it, so a config that sets `HOME` while `XDG_CONFIG_HOME` is unset is refused too, and the message names both variables). A config that moved one would otherwise make `launch.sh`'s children read a different directory from the one that was vetted.
- `libexec/hub.sh` refuses a non-empty `RIOTBOX_CONFIG_DIR` before vetting: the hub is a systemd unit whose environment does not carry it.
- `RIOTBOX_CONFIG_DIR` is not forwarded into the container.

## `riotbox_config_vet`

Called by everything that sources a config: `libexec/launch.sh`,
`libexec/hub.sh`, `scripts/preflight.sh`, `scripts/mount-projects.sh`,
`scripts/detect-mounts.sh`, `bin/riotbox` for its `mounts` verb, and
`riotbox_config_values` (below) for `bin/riotbox` before a launch and for
`libexec/setup.sh`.
`tests/host-config.venom.yml` checks that each of the six scripts calls it and
sources a config path only through a loop over `RIOTBOX_CONFIG_FILES`, and that a
launch through `bin/riotbox` runs nothing of a config that is refused.

- It sets `RIOTBOX_CONFIG_FILES` to the resolved paths and the **caller**
  sources them. A `source` inside the function would define the config's
  variables in the function's scope, not the caller's.
- `_config_walk` resolves the path component by component, as the kernel
  does (absolute link target restarts at `/`, `..` pops the resolved
  directory, 40 links at most). `realpath` is not used: it resolves `..`
  lexically in `-s` mode and diverges from the kernel.
- It checks the real file, the directory holding it, **and the directory
  holding every link on the path**. A link in a group-writable directory
  lets its writer repoint it at a config of their own, so the target's
  directory alone is not enough.
- It refuses a real file with a link count above 1 (`stat -c %h`): the
  other name is writable by whoever owns its directory, and no check on
  this path sees that directory.
- Check-then-source is one race window. Every path checked is owned by the
  user or root and neither group- nor other-writable, so only they could win it.
- Ancestors above those directories are not checked (a writable `/home`
  could rename a directory in it). Accepted, and listed in the threat model.

## `riotbox_config_values`

Prints the named variables as they are once the configs are sourced on top of the
environment. `bin/riotbox` calls it for the commands that launch, because the
agent and the checkpoint settings are used before `launch.sh` runs. So a launch
sources each config here first, and `launch.sh` sources it again.
`libexec/setup.sh` calls it for `RIOTBOX_HOST_CONFIG` alone, to report on Claude's
sign-in as a launch would see it; a refused config is a warning there, not a stop.

- It calls `riotbox_config_vet` itself and returns 1 when that refuses, before
  anything is sourced.
- It sources in a subshell: nothing else that a config sets reaches `bin/riotbox`,
  and what a config prints goes to stderr. Its side effects do happen.
- `riotbox setup` is the only command that launches nothing and still calls it. `--help` never does.

## `config_protect_mounts`

Called once in `libexec/launch.sh`, after `agent_bind_mounts`'s inputs
(`PROJECT_VOLUME_FLAGS`, `MOUNTS`, `CREDFILE_FLAGS`, `RIOTBOX_EXTRA_ARGS`)
are final. It sets `CONFIG_PROTECT_FLAGS`.

- **Reaching.** `F` is the config's real file, `P` its directory. A mount
  reaches `F` when its real source is `P` or inside it, or holds `F`, a
  directory the walk passed through or a link it met.
- **Pins, not a lone read-only bind.** A read-only bind of `P` alone lets the
  agent rename a directory above `P` and recreate `P` at its host path
  (verified on podman, 2026-11-17). A mount point cannot be renamed, so each
  walked directory under the source is bind-mounted onto itself, outermost
  first, and `P` gets `readonly`. Dotfile links work because the walk's
  directories include the link target's.
- **Two configs.** With an override, the default `${XDG_CONFIG_HOME:-~/.config}/riotbox/config` is protected too. A session launched with the override could otherwise plant code in the default config, which the next plain launch sources. The two walks feed one reach list and one list of directories to pin, each pinned once, ancestors first; a `P` that either config uses is read-only whichever walk listed it. So a shared, nested or symlinked directory emits no duplicate destination (podman refuses one). With no override, or an override that resolves to the default, there is one config and the flags are unchanged.
- **Creating the directory.** A config directory that does not exist is created (mode 0700) and pinned only when a read-write mount reaches it, for the default as for the active one: a read-only pin needs a directory, and leaving it absent would let the agent create `config` there. Which directories are missing is decided before any is created, so a nested pair gets 0700 on both. When no mount reaches it, nothing is created.
- **Messages.** Errors name `RIOTBOX_CONFIG_DIR` or `XDG_CONFIG_HOME`, whichever produced the failing path. A relative `XDG_CONFIG_HOME` still refuses the launch with an override set, since the default path cannot be protected.
- **Skipped destinations.** A destination an agent mount already uses is
  skipped: it is a mount point already and podman refuses a duplicate.
- **Refused, not protected.** A read-write mount holding a link on the path
  (the agent could repoint it), or `P` or anything in it; an overlay
  `upperdir`/`workdir` that could hold the path (podman writes there); a
  `--mount` that `mount_unreadable_why` flags (quoted field, `volume-opt`,
  `type=glob`); a relative config path or a link loop; a walked directory
  that does not exist and cannot be pinned.
- **Elevated launches.** With `RIOTBOX_NESTED=1`, `--privileged` (any
  value but a `strconv.ParseBool` false: podman parses it so), `--cap-add`
  `SYS_ADMIN`/`ALL`, or a quoted `--cap-add` value (podman reads it as CSV,
  so a quote can hide `SYS_ADMIN`; refused as unreadable) in
  `RIOTBOX_EXTRA_ARGS`, the agent could
  unmount a pin, so any mount reaching `F` is refused, read-only ones too.
  This mirrors `egress_guard_conf` in `libexec/egress-lib.sh`.
- **Flags.** Emitted as `--mount type=bind,"source=…","destination=…"` with
  CSV quoting, with `readonly` and never `rw`, the spelling Docker's
  `--mount` grammar takes too. Only podman is verified.

## Tests

- `tests/host-config.venom.yml`: unit cases for these functions.
- `tests/bind-mounts.venom.yml`: the parser and `mount_unreadable_why`.
- `tests/config-protect-e2e.venom.yml`: real podman, run by
  `task test:config-e2e`. CI runs it (`.github/workflows/test.yml`).
