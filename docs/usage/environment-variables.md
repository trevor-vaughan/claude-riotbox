# Environment variables

For anyone changing RiotBox behavior: every setting you can put in your environment or `~/.config/riotbox/config`. Precedence is in [Installing](installation.md#install).

Back to the [usage guide](README.md) · [project README](../../README.md)

A variable in your environment wins over `~/.config/riotbox/config`, which wins over `/etc/riotbox/config`, which wins over the built-in default. A variable that is unset takes its default. In the config file, write `: "${NAME:=value}"` so an environment value can still override it.

## Launch and agents

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_AGENT` | `claude` | Picks the agent that `run`, `resume` and `shell` start (`claude`, `opencode` or `pi`); `--agent=<name>` overrides it. | [agents.md](agents.md) |
| `RIOTBOX_PLUGINS` | unset | Comma-separated Claude Code marketplace plugins to install, replacing `plugins.conf` entirely. | [commands-and-tools.md](commands-and-tools.md#plugins) |
| `RIOTBOX_PASSTHROUGH_VARS` | the union of every agent's provider variables | Replaces the list of host variables forwarded into the container, as bare names or `KEY=VALUE` lines. | [agents.md](agents.md) |
| `RIOTBOX_PASSTHROUGH_EXTRA_VARS` | unset | Adds to the forwarded list without replacing it; an entry here wins over the same key in the base list. | [agents.md](agents.md) |
| `RIOTBOX_CREDFILE_VARS` | `GOOGLE_APPLICATION_CREDENTIALS`, `AWS_SHARED_CREDENTIALS_FILE`, `AWS_CONFIG_FILE` and `KUBECONFIG`, each mapped to a path under `/run/secrets/` | Whitespace-separated `VAR:/container/path` entries; each host file the variable names is mounted read-only at that path. | [agents.md](agents.md) |
| `RIOTBOX_EXTRA_ARGS` | unset | Raw flags inserted into the `podman run` or `docker run` command, which can weaken isolation. | [runtime-modes.md](runtime-modes.md#extra-engine-arguments-riotbox_extra_args) |
| `RIOTBOX_EXTRA_ARGS_ACK` | unset | Set to `1` to apply `RIOTBOX_EXTRA_ARGS` without the confirmation prompt; without it and without a terminal the launch aborts. | [runtime-modes.md](runtime-modes.md#extra-engine-arguments-riotbox_extra_args) |

## Runtime modes and network

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_NETWORK` | unset | `none` removes the container's outbound network; any other value leaves it on. | [runtime-modes.md](runtime-modes.md) |
| `RIOTBOX_NESTED` | unset | `1` lets the agent run podman inside the container and disables SELinux confinement for it. | [runtime-modes.md](runtime-modes.md#nested-mode-podman-in-podman) |
| `RIOTBOX_SOCKET` | unset | `1` shares the host's podman socket with the container; it cannot be combined with `RIOTBOX_NESTED=1` or `RIOTBOX_EGRESS=1`. | [runtime-modes.md](runtime-modes.md#socket-mode-shared-host-podman-engine) |
| `RIOTBOX_OVERLAY` | unset | `1` mounts projects through fuse-overlayfs so changes stay in the container until you accept them (podman only). | [overlay.md](overlay.md#overlay-mode-podman-only) |

## Mounts and config

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_READONLY` | unset | `1` downgrades every `:rw` entry in `mounts.conf` to read-only and lists the changed paths on stderr. | [mounts.md](mounts.md) |
| `RIOTBOX_SYSCONF_DIR` | `/etc/riotbox` | Directory the system-wide `config`, `mounts.conf` and `egress.conf` are read from. | [installation.md](installation.md#install) |

## Egress

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_EGRESS` | unset (proxy off) | `1` routes the session through its own Envoy proxy, which allows only what `egress.conf` lists; `0` forces it off, and any other value is an error. | [egress.md](egress.md#egress-proxy) |
| `RIOTBOX_EGRESS_CONF` | unset | Path of an `egress.conf` that replaces your user one for this session and turns egress mode on. | [egress.md](egress.md#a-sessions-own-egressconf) |
| `RIOTBOX_EGRESS_PERMISSIVE` | unset | With egress on, `1` forwards everything and only logs what would be denied, `deny` forwards everything except explicit denies, and `0` forces enforcement. | [egress.md](egress.md#permissive-mode) |
| `RIOTBOX_EGRESS_IMAGE` | the Envoy image pinned by digest in the launcher | Envoy image the egress proxy runs. | [egress.md](egress.md#egress-proxy) |

## Checkpoints and git

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_CHECKPOINT` | unset (checkpoints on) | Only `0` skips the checkpoint of every project in that launch, with a warning. | [safety.md](safety.md#built-in-protections) |
| `RIOTBOX_CHECKPOINT_QUIET` | unset | Any non-empty value silences the large-untracked-set warning; the skipped-large-file report is never silenced. | [safety.md](safety.md#built-in-protections) |
| `RIOTBOX_SNAPSHOT_MAX_MB` | `10` | Per-file size cap in whole megabytes for untracked files in a checkpoint; tracked files are never capped. | [safety.md](safety.md#built-in-protections) |
| `RIOTBOX_GIT_INIT` | unset (ask on a terminal) | `1` creates a git repository in a non-git project directory, `0` never does; unset asks on a terminal and declines otherwise. | [safety.md](safety.md#initializing-a-git-repo) |

## Authorship

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_GIT_AI` | `1` | `0` turns off git-ai authorship attribution in the session; any value other than `0` or `1` fails `riotbox doctor`. | [authorship.md](authorship.md#ai-authorship-attribution-git-ai) |
| `RIOTBOX_GIT_AI_NO_FETCH` | `0` | `1` stops the authorship tool from downloading a git-ai binary and reports unreadable groups instead. | [authorship.md](authorship.md#ai-authorship-attribution-git-ai) |

## Context tools

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_HEADROOM` | `0` | `1` compresses payloads in flight through a local Headroom proxy; it cannot be combined with `RIOTBOX_CONTEXT_MODE=1`. | [context-compression.md](context-compression.md#headroom-context-compression-opt-in) |
| `RIOTBOX_HEADROOM_PROXY_TIMEOUT` | `120` | Seconds to wait for the Headroom proxy to start, as a non-negative integer; anything else falls back to `120`. | [context-compression.md](context-compression.md#headroom-context-compression-opt-in) |
| `RIOTBOX_CONTEXT_MODE` | `0` | `1` keeps large tool output out of the transcript with Context Mode; only `1` enables it. | [context-compression.md](context-compression.md#context-mode-opt-in) |
| `RIOTBOX_CONTEXT_LEDGER` | `${XDG_DATA_HOME:-~/.local/share}/riotbox-context-mode` | Directory where Context Mode runs are recorded and `ctx-stats` reads them. | [context-compression.md](context-compression.md#context-mode-opt-in) |

## Phone and hub

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_ANYWHERE_BIND` | `127.0.0.1:3400` | Host `IP:PORT` that `riotbox anywhere` publishes its web UI on; each session takes the first free port up to 19 above it. | [anywhere.md](anywhere.md) |
| `RIOTBOX_ANYWHERE_RESET_PASSWORD` | `0` | `1` generates and prints a new `riotbox anywhere` password at launch. | [anywhere.md](anywhere.md) |
| `RIOTBOX_HUB_BIND` | `127.0.0.1:3399` | Host `IP:PORT` that `riotbox hub` serves its session list on. | [anywhere.md](anywhere.md#several-sessions-riotbox-hub) |

## Build and install

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_GH_GLAB` | `0` | `1` builds the `riotbox-gh-glab` flavor with the `gh` and `glab` CLIs. | [gh-glab.md](gh-glab.md#github-and-gitlab-the-riotbox-gh-glab-flavor) |
| `RIOTBOX_DIAGRAMS` | `0` | `1` adds Chromium and `mmdc` to the image for rendering diagrams. | — |
| `RIOTBOX_NONINTERACTIVE_BUILD` | unset | Any non-empty value skips the proceed prompt before the image build. | — |
| `RIOTBOX_SETUP_YES` | unset | Any non-empty value makes `setup.sh` accept its defaults without asking, like `--yes`. | [installation.md](installation.md#setup) |
| `RIOTBOX_SETUP_NO_IMAGE` | unset | Any non-empty value makes `setup.sh` skip building the image, like `--no-image`. | [installation.md](installation.md#setup) |
| `RIOTBOX_SETUP_NO_BUILD` | unset | Deprecated alias of `RIOTBOX_SETUP_NO_IMAGE`, used only when that one is unset. | [installation.md](installation.md#setup) |

## Diagnostics

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_EXEC_TRACE` | unset (off) | `fast` or `full` records every program the agent runs; `0` is off and any other value is an error. | [safety.md](safety.md#exec-trace) |
| `RIOTBOX_DOCTOR_QUIET` | unset | Any non-empty value makes `riotbox doctor` print only failures. | [troubleshooting.md](troubleshooting.md) |
| `RIOTBOX_DOCTOR_JSON` | unset | Any non-empty value makes `riotbox doctor` print one JSON line per check. | [troubleshooting.md](troubleshooting.md) |
| `RIOTBOX_DOCTOR_FIRST_FAIL` | unset | Any non-empty value makes `riotbox doctor` stop at the first failure. | [troubleshooting.md](troubleshooting.md) |
