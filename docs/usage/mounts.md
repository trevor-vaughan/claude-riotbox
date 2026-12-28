# Mounts and host agent config

For someone controlling which host files and credentials a session can see.

Back to the [usage guide](README.md) · [project README](../../README.md)

## Host agent config (opt-in)

A session gets an agent's config, sign-in and API keys from your host only when `RIOTBOX_HOST_CONFIG` names that agent:

| Value | Shared with sessions |
|---|---|
| unset or empty, in the environment and the config files | nothing; the launch names what the agent you run did not get |
| `none` | nothing, and no notice |
| `claude`, `opencode`, `pi`, or a list such as `claude,pi` | those agents' config, sign-ins and keys |
| `all` | every agent's |

Any other value stops the launch. Set it in `~/.config/riotbox/config`, or in the environment for one launch:

```sh
# ~/.config/riotbox/config
: "${RIOTBOX_HOST_CONFIG:=claude}"
```

```sh
RIOTBOX_HOST_CONFIG=none riotbox --agent=pi shell   # an experiment that stays local
```

To share nothing for one launch, use `none`: an empty value in the environment falls through to the config file.

It does not depend on `--agent`, because `riotbox shell` has every agent on `PATH`. For an agent that is not named:

- **No host files.** Nothing under "Per-launch" below that comes from its host directories is mounted or copied.
- **No default keys.** The variables it reads (`ANTHROPIC_API_KEY` and so on) are not forwarded. opencode and Pi read `ANTHROPIC_API_KEY` too, so naming either forwards it. To forward exactly the variables you choose, use [`RIOTBOX_PASSTHROUGH_VARS`](environment-variables.md); it works whatever is shared. A local model server, for example: `RIOTBOX_PASSTHROUGH_EXTRA_VARS="ANTHROPIC_BASE_URL=http://…"`.
- **A home of its own.** Its config and history live in `~/.local/share/riotbox-state/<session>/local/`, kept between launches of the project (except `AGENTS.md` of opencode and Pi, which is RiotBox's prompt and is written anew at each launch). Signing in inside the session works and stays in that directory.

History is therefore separate: a session without the host's config does not see, and `resume` does not find, the conversations of sessions that had it. Nothing is deleted. Change the setting back and they are there again. Until you set it, a launch also names the directories in which earlier sessions that shared the agent's config left data.

The setting covers what RiotBox shares by itself. It does not cover what you share by other means:

- [credential files](environment-variables.md) that a variable such as `GOOGLE_APPLICATION_CREDENTIALS` names (`RIOTBOX_CREDFILE_VARS`);
- `mounts.conf` and `RIOTBOX_EXTRA_ARGS`;
- a project directory that holds your agent directories, such as `riotbox ~`;
- the Context Mode, headroom, git-ai and Yep Anywhere stores, which all sessions of a project share, and which can hold conversation data from sessions that had the host's config.

**Upgrading from 0.9.0 or older.** Those releases shared all three agents with every session. `: "${RIOTBOX_HOST_CONFIG:=all}"` keeps that.

## Auto-detected mounts

The mount set comes from two scripts, applied in this order:

1. **`scripts/detect-mounts.sh`** — always-on mounts that don't depend on a project: `~/bin` and the named cache volumes. Uses an allowlist (only paths listed in the script are mounted).
2. **`scripts/mount-projects.sh`** — per-launch mounts: the project bind, the session directory mount, the state-directory mounts (headroom, git-ai, overlay), and the per-agent contributions from `agents/<name>/manifest.sh::host_sync` (credentials nest, opencode config copy and auth, Pi config copy and auth, host plugins, host `~/.claude/{skills,agents,…}` copies, statusline script copy).

Run `riotbox mounts [project ...]` to print the projected mount set — it lists the always-on group, the project + session group, and what the host_sync hook of each shared agent would add at launch.

**Always-on** (from `detect-mounts.sh`):

| Host path            | Container path       | How                          |
|----------------------|----------------------|------------------------------|
| `~/.config/riotbox/` | `~/.config/riotbox/` | copy made for each launch (read-only, `:z`), removed when the launch ends; added by `launch.sh` |
| `~/bin`              | `~/bin`              | bind mount (read-only, `:z`) |
| named cache volumes  | `~/.npm`, `~/.cargo/registry`, … | named volumes (rw)     |

**Per-launch** (from `mount-projects.sh`). The rows for Claude, opencode and Pi apply when [`RIOTBOX_HOST_CONFIG`](#host-agent-config-opt-in) names that agent; otherwise its directories come from `riotbox-state/<session>/local/`:

| Host path                                           | Container path                | How                                  |
|-----------------------------------------------------|-------------------------------|--------------------------------------|
| Each `<project>` path                               | `/workspace[/<basename>]`     | bind mount (labelled by RiotBox as `:z` would, or `:O` overlay) |
| `~/.local/share/riotbox/<session>/`                 | `~/.claude`                   | bind mount (`:z`)                    |
| `~/.local/share/riotbox-state/<session>/headroom/`  | `~/.headroom`                 | bind mount (`:z`), when `RIOTBOX_HEADROOM=1` |
| `~/.local/share/riotbox-state/<session>/git-ai/`    | `~/.git-ai`                   | bind mount (`:z`), when `RIOTBOX_GIT_AI` is unset, empty or `1` |
| `~/.local/share/riotbox-state/<session>/context-mode/` | `~/.context-mode`          | bind mount (`:z`)                    |
| `~/.local/share/riotbox-state/<session>/overlay/<name>/` | `/mnt/overlay[/<name>]`  | bind mount (`:z`), when `RIOTBOX_OVERLAY=1` (owned projects) |
| `~/.claude/.credentials.json`                       | `~/.claude/.credentials.json` | nested bind mount (`:z`, read-write) |
| `~/.claude.json`                                    | copied into session dir       | file copy                            |
| `~/.claude/{skills,agents,commands,output-styles}/` | copied into session dir       | file copy (symlinks dereferenced)    |
| `~/.claude/statusline-command.sh`                   | copied into session dir       | file copy (chmod +x enforced)        |
| `~/.claude/plugins/`                                | `~/.host-plugins`             | bind mount (read-only, `:z`)         |
| `~/.config/opencode/`                               | copied into state dir (`opencode-config/`), mounted at `~/.config/opencode` | file copy (symlinks dereferenced) |
| `~/.local/share/riotbox-state/<session>/opencode-data/` | `~/.local/share/opencode` | bind mount (`:z`)                    |
| `~/.local/share/opencode/auth.json`                 | copied into state dir (`opencode-auth.json`), mounted at the same path | file copy, new for each launch |
| `~/.pi/agent/` allowlist (see [Pi config](agents.md#pi-config)) | copied into state dir (`pi-agent/`), mounted at `~/.pi/agent` | file copy (symlinks dereferenced) |
| `~/.pi/agent/{auth.json,mcp-auth.json}`             | copied into `~/.local/share/riotbox-state/.pi-auth/`, mounted at the same path | file copy, shared by all sessions; see [Pi auth](agents.md#pi-auth) |

RiotBox sessions are isolated from your host `~/.claude` — it is never mounted directly. `.credentials.json` is bind-mounted read-write so OAuth token refreshes write directly back to the host file (rotating refresh tokens require this). `.claude.json` is copied so each container gets a writable snapshot without host contention.

The headroom, git-ai and overlay mounts and the opencode and Pi copies come from the session's state directory, `~/.local/share/riotbox-state/<session>/`, not from the session directory — see [Session state directory](session-state.md#session-state-directory), which also covers upgrading from an older release and going back.

> `detect-mounts.sh` and `mount-projects.sh` both accept `--format=podman` (default; one `-v host:container[:flag]` line per mount) and `--format=triple` (one `host:container:mode` line per mount, where `mode` is `rw`/`ro`/`ovl`). The triple format is for tooling that needs to parse the mount table — config generators, tests — without regexing podman flags.

**Package caches** (named volumes). The volume names depend on `RIOTBOX_CACHE_SCOPE`; `<tool>` is `npm`, `cargo`, `go`, `pip`, `uv`, `bundler`, `m2`, `gradle`, `bun` or `opencode`:

| Tool (`<tool>`) | Container path      |
|-----------------|---------------------|
| `npm`           | `~/.npm`            |
| `cargo`         | `~/.cargo/registry` |
| `go`            | `~/go/pkg`          |
| `pip`           | `~/.cache/pip`      |
| `uv`            | `~/.cache/uv`       |
| `bundler`       | `~/.bundle/cache`   |
| `m2`            | `~/.m2/repository`  |
| `gradle`        | `~/.gradle/caches`  |
| `bun`           | `~/.bun/install`    |
| `opencode`      | `~/.cache/opencode` |

Package caches use named podman or docker volumes rather than bind mounts. This avoids SELinux relabeling overhead — bind-mounting gigabytes of cache with `:z` causes recursive `chcon` on every container start, which can take minutes. Named volumes get `container_file_t` automatically. The tradeoff is that caches are not shared with the host.

### Cache scope

By default every session mounts the same cache volumes. A session that installs a poisoned package therefore leaves it in the cache that every other project's session installs from, and a session can read what the others downloaded. `RIOTBOX_CACHE_SCOPE` separates them:

| Value                 | Volume names                       | Shared by                      |
|-----------------------|------------------------------------|--------------------------------|
| unset, empty, `shared` | `riotbox-cache-<tool>`            | every session (the default)    |
| `project`             | `riotbox-cache-project-<h>-<tool>` | sessions of one project set    |
| `<name>`              | `riotbox-cache-<name>-<tool>`      | every session that sets `<name>` |

Set it in your environment or in `~/.config/riotbox/config` as `: "${RIOTBOX_CACHE_SCOPE:=project}"`; the environment wins. A launch with `project` uses the scope of the project set it opens: `<h>` is the first 16 hex of the SHA-256 of that set's session key (see [Session state directory](session-state.md#session-state-directory)), so the same projects always get the same volumes.

`<name>` must match `[a-z0-9][a-z0-9_.-]{0,31}`, must not be `shared`, and must not start with `project-`. Anything else is refused before launch with an `ERROR:` naming the rule. The check keeps `:`, `/`, whitespace and a leading `.` or `-` out of the `-v` flag.

What to expect:

- **Disk.** Each scope has its own downloads, so `project` keeps one copy of a dependency per project set and a cold cache on the first launch of each.
- **Named scopes are yours to prune.** RiotBox never removes them. List one with `podman volume ls --filter 'name=^riotbox-cache-<name>-(npm|cargo|go|pip|uv|bundler|m2|gradle|bun|opencode)$'` (the tool suffix keeps a scope `a` from listing scope `a-b`) and delete each with `podman volume rm <volume>` (use `docker` for the docker engine).
- **`project` volumes go with the session.** `riotbox session-remove`, `session-prune` and `session-reset` (including `all`) delete a session's `riotbox-cache-project-<h>-*` volumes after its directories. A volume a container still mounts, or an engine that cannot list volumes, gives a `WARNING:` on stderr and the session is still removed; the warning names the `volume rm` command to run later. Shared and named volumes are never touched.
- **`riotbox mounts`** prints the volume names the current setting selects. With `project` it needs a session key for the listed paths; if none can be resolved, it refuses and stops before the project section.
- **Nested riotbox.** A riotbox run inside a session reads only the value in the config file, not your environment. Its volumes live in the inner engine's storage, not the host's.
- **Older releases** ignore `RIOTBOX_CACHE_SCOPE` and keep using the shared volumes.

A host path with whitespace, a control character or one of `: , * ? [ \` in it cannot be mounted, and a launch that needs one stops: see ["cannot be mounted"](troubleshooting.md#cannot-be-mounted).

Sensitive directories (`.ssh`, `.gnupg`, `.kube`, `.aws`, etc.) are never mounted. Run `riotbox mounts` to see what would be mounted for your system.

**User-defined mounts** (`~/.config/riotbox/mounts.conf`):

If you need additional host files inside the container (e.g., `.npmrc` for private npm registries), list them in `mounts.conf`:

```sh
(umask 077; mkdir -p ~/.config/riotbox)
cat > ~/.config/riotbox/mounts.conf << 'EOF'
# Private npm registry auth (mount live token, read-only)
.npmrc
# Yarn config
# .yarnrc.yml
# Maven settings with server credentials
# .m2/settings.xml
# A scratch directory the session is meant to write back to
# .cache/mytool:rw
EOF
```

Each line is a path relative to `$HOME` (or absolute with `/`). Mounts are **read-only by default** — the container can read your live tokens but cannot modify the host files. This is the recommended way to provide private registry credentials at runtime, since auth tokens are [stripped from configs at build time](safety.md#other-design-choices) and never baked into image layers.

An entry can end in `:rw` to mount that one path read-write, or `:ro` to be explicit about the default:

| Entry | Result |
|-------|--------|
| `.npmrc`             | Read-only (the default) |
| `.npmrc:ro`          | Read-only, said out loud |
| `.cache/mytool:rw`   | Read-write |

Only lowercase `:rw` and `:ro` are recognised; anything else is read as part of the path, which then does not exist and is skipped. A typo can therefore drop a mount or leave it read-only — it can never widen one.

Weigh `:rw` before you use it. The agent in the container is autonomous, and a read-write entry is a direct hole to that path on your host, outside the git checkpoint that protects `/workspace`. Keep credentials and configs read-only; reach for `:rw` when a session is meant to produce something, such as an output directory. A build cache needs [more thought](#shared-build-caches). RiotBox prints one line to stderr at launch counting how many paths are mounted read-write, and `riotbox mounts` lists every mount with its podman flags — `:ro,z` for read-only, a bare `:z` for read-write.

Two guard rails apply:

- `RIOTBOX_READONLY=1` overrides every `:rw` entry back to read-only and lists the downgraded paths on stderr, so a read-only session is read-only everywhere.
- A `:rw` entry that resolves to your home directory, any ancestor of it, or `/` is refused with a warning. That covers `~/`, `.`, `./`, `..` and `/` — a writable mount of any of them would hand the agent the run of your host. A project mount of home (`riotbox ~`) is a different case: the launch protects your riotbox config under it (see [Config file security](#config-file-security)).

Entries in your file are **added to** the system ones in `/etc/riotbox/mounts.conf`, not merged with them. Listing a path the system file already mounts produces two mounts of the same container destination, which podman rejects outright — so a user entry cannot re-mount a system entry at a different mode.

**Persistent defaults** (`~/.config/riotbox/config`):

You can set default values for any `RIOTBOX_*` environment variable in the `config` file. Values use shell `:=` syntax so explicit env vars and command-line flags always take precedence:

```sh
# ~/.config/riotbox/config
# Disable network by default (air-gapped sessions)
: "${RIOTBOX_NETWORK:=none}"
```

**Startup scripts** (`~/.config/riotbox/startup_scripts/*.sh`):

Drop executable scripts at `~/.config/riotbox/startup_scripts/*.sh` to run arbitrary setup inside the container after plugins, agent setup, overlay, and session branch are all in place — for example, registering a CA, exporting credentials assembled at runtime, or warming a local cache.

```sh
(umask 077; mkdir -p ~/.config/riotbox/startup_scripts)
cat > ~/.config/riotbox/startup_scripts/10-register-ca.sh << 'EOF'
#!/usr/bin/env bash
# CA file is sourced from the riotbox config dir (bind-mounted read-only).
sudo trust anchor --store ~/.config/riotbox/internal-ca.crt
EOF
chmod +x ~/.config/riotbox/startup_scripts/10-register-ca.sh
```

Conventions:

- Scripts must have the executable bit (`chmod +x`); non-executable files are skipped with a notice on stderr.
- Scripts run in lexicographic filename order; prefix with `10-`, `20-`, etc. to control ordering.
- The script's shebang chooses the interpreter (`#!/usr/bin/env bash`, `#!/usr/bin/env python3`, etc.).
- A failing script (non-zero exit) prints a warning and the session continues. One broken hook will not brick your sessions.

**XDG directory layout:**

All RiotBox paths follow the [XDG Base Directory Specification](https://specifications.freedesktop.org/basedir-spec/latest/):

| XDG variable      | Default                   | Contents                  |
|-------------------|---------------------------|---------------------------|
| `XDG_CONFIG_HOME` | `~/.config/riotbox/`      | `mounts.conf`, `config`   |
| `XDG_DATA_HOME`   | `~/.local/share/riotbox/`, `~/.local/share/riotbox-state/` | Session dirs and git backups; per-session state mounted into the container |

### Shared build caches

A build cache that your host and your sessions share is a way out of the container. Sharing one saves a lot of disk space, and you may decide it is worth it. But a build cache holds programs, and your next build on the host can run what a session put there, as you:

| Entry (example) | What a session could replace |
|-------|--------|
| `/srv/cache/cargo-target:rw` | Compiled build scripts and procedural macros, which `cargo` runs while it builds, and your binaries |
| `/srv/cache/go-build:rw`     | Compiled packages, which end up in the binaries and tests you build and run |

The same goes for any cache of compiled output, such as `sccache`, `ccache` or a `node_modules` directory. To keep the saving without this risk, share the cache between sessions only: give them a directory that no build on your host uses (`CARGO_TARGET_DIR`, `GOCACHE`). You then have two copies instead of one for each project. If you do share one with the host, clear it after a session you do not trust. The [package caches](#cache-scope) that RiotBox sets up itself are never shared with the host.

### Config file security

`~/.config/riotbox/config` (and `/etc/riotbox/config`) is bash that riotbox runs as you each time it reads it: every launch, `riotbox mounts`, `riotbox doctor`, the hub. Whoever can write it runs commands as you, and the agent runs as you too, so riotbox guards it two ways.

- **Vetting.** Before reading a config, riotbox resolves its path as the kernel would and refuses it when the real file, the directory holding it, or the directory holding any link on the path is owned by someone other than you or root, or is writable by group or other.
  - It also refuses a config that is not a regular file, a config with other hard links (replace it with a copy or a symlink), and a relative `XDG_CONFIG_HOME`.
  - The error says how to fix it (`chmod go-w`, `chown`).
  - It warns when your own config is readable by others, as it often holds keys (`chmod 600`).
  - The checks cover those paths only, not every ancestor directory.
- **Mount protection.** With a read-write mount above the config's real directory (`riotbox ~`), the launch mounts that directory read-only in the session and pins each directory above it so the agent cannot rename one and recreate the path. A config you manage as a dotfile link (`~/.config/riotbox/config -> ~/dotfiles/riotbox/config`) is protected where it really lives.

The launch refuses instead:

- a read-write mount of the config directory or of anything in it;
- a read-write mount holding a link on the config's path, since the agent could repoint it. For a dotfile-managed config, mount home read-only (`:ro`) or keep the link outside the mount;
- an overlay `upperdir` or `workdir` that could hold the path;
- any mount reaching the config when the agent could unmount the protection: `RIOTBOX_NESTED=1`, or `--privileged` (unless set false), `--cap-add` `SYS_ADMIN`/`ALL`, or a quoted `--cap-add` value (it cannot be checked) in `RIOTBOX_EXTRA_ARGS`;
- a `--mount` it cannot check: a quoted field, `volume-opt` or `type=glob`. Write it as `-v`, or as `type=bind,source=…,destination=…` without quotes;
- a link loop on the path.

**Another config directory.** `RIOTBOX_CONFIG_DIR=/abs/dir riotbox …` reads `config`, `mounts.conf` and `egress.conf` from `/abs/dir` instead of the default `${XDG_CONFIG_HOME:-~/.config}/riotbox`, and mounts the per-launch copy of `/abs/dir` at `/home/llm/.config/riotbox` in the session, so `startup_scripts/` and `plugins.conf` come from it too. Vetting and mount protection apply to it unchanged. Details:

- Set it in the environment, as an absolute path; unset or empty means the default. A trailing slash is dropped; a relative path is refused, and a `~` with a hint to let your shell expand it. A directory that does not exist means no user config. `/etc/riotbox` is unaffected.
- A config file that changes `RIOTBOX_CONFIG_DIR`, or changes `XDG_CONFIG_HOME` or `HOME` so that the default `${XDG_CONFIG_HOME:-~/.config}` moves, makes the launch refuse, since it would redirect which config is read.
- A running session keeps the `egress.conf` of the `RIOTBOX_CONFIG_DIR` it was launched with (or its own `RIOTBOX_EGRESS_CONF` file, when it has one): `riotbox egress reload`, `allow`, `deny`, `strict`, `permissive` and their `--save` use that file whichever `RIOTBOX_CONFIG_DIR` is set in the shell that runs them, so `reload` without `--session` re-reads each session's own. A session an older release started has no record and uses the shell's. `riotbox egress groups` lists the shell's.
- `riotbox hub` refuses it (see [Several sessions](anywhere.md#several-sessions-riotbox-hub)).
- The default `~/.config/riotbox` stays protected as well, because the next launch without the override sources it. With an override you may therefore see:
  - a read-write mount reaching `~/.config/riotbox` (`riotbox ~`) creates it (mode 0700) if it is missing, and mounts it read-only;
  - a mount that reaches only the default config is refused where it would be for the active one: under `RIOTBOX_NESTED=1` or `SYS_ADMIN`, or when it mounts the default directory itself read-write;
  - when both configs share a directory, an error names `RIOTBOX_CONFIG_DIR`.

With `riotbox ~` read-write the agent can already edit `~/.bashrc` and similar files. This protects riotbox's own config; it does not make your home directory safe to share. `--volumes-from`, named volumes and `--rootfs` are not inspected, and only podman is verified. [docs/dev/host-config.md](../dev/host-config.md) has the details.

**Make a missing secret stop the launch.** A failed or empty command substitution leaves the variable empty and the launch goes on without it. Test the value and `exit`:

```sh
# ~/.config/riotbox/config
_tok="$(pass show work/api-token)" && [[ -n "${_tok}" ]] || { echo "riotbox: could not read work/api-token" >&2; exit 1; }
RIOTBOX_PASSTHROUGH_EXTRA_VARS="
    WORK_TOKEN=${_tok}
"
```

`exit` ends the riotbox command, and the config runs every time riotbox reads it, so `pass` runs on `riotbox mounts` and `riotbox doctor` too.
