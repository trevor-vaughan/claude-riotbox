# Environment variables

For anyone changing RiotBox behavior: every setting you can put in your environment or `~/.config/riotbox/config`. Precedence is in [Installing](installation.md#install).

Back to the [usage guide](README.md) · [project README](../../README.md)

A variable in your environment wins over `~/.config/riotbox/config`, which wins over `/etc/riotbox/config`, which wins over the built-in default. A variable that is unset takes its default. In the config file, write `: "${NAME:=value}"` so an environment value can still override it.

## Launch and agents

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_AGENT` | `claude` | Picks the agent that `run`, `resume` and `shell` start (`claude`, `opencode` or `pi`); `--agent=<name>` overrides it. | [agents.md](agents.md) |
| `RIOTBOX_HOST_CONFIG` | unset (nothing shared, with a notice) | Names the agents whose config, sign-ins and API keys sessions get from the host: a list of `claude`, `opencode` and `pi`, or `all`, or `none`. Any other value stops the launch. | [mounts.md](mounts.md#host-agent-config-opt-in) |
| `RIOTBOX_PLUGINS` | unset | Comma-separated Claude Code marketplace plugins to install, replacing `plugins.conf` entirely. | [commands-and-tools.md](commands-and-tools.md#plugins) |
| `RIOTBOX_PASSTHROUGH_VARS` | the provider variables of the agents `RIOTBOX_HOST_CONFIG` names | Replaces the list of host variables forwarded into the container, as bare names or `KEY=VALUE` lines. | [agents.md](agents.md) |
| `RIOTBOX_PASSTHROUGH_EXTRA_VARS` | unset | Adds to the forwarded list without replacing it; an entry here wins over the same key in the base list. | [agents.md](agents.md) |
| `RIOTBOX_CREDFILE_VARS` | `GOOGLE_APPLICATION_CREDENTIALS`, `AWS_SHARED_CREDENTIALS_FILE`, `AWS_CONFIG_FILE` and `KUBECONFIG`, each mapped to a path under `/run/secrets/` | Whitespace-separated `VAR:/container/path` entries; each host file the variable names is mounted read-only at that path. A launch stops if the path is on, above or below the image's own shell, tools and libraries (`/bin`, `/lib`, `/lib64`, `/usr/bin`, `/usr/lib`, `/usr/lib64`, `/etc/ld.so.*`) or `/proc`. | [agents.md](agents.md) |
| `RIOTBOX_PROMPT` | unset | Path of a system-prompt template to use instead of RiotBox's, read inside the container, so it must name a file the container can see (for example under `/workspace`). It is not forwarded from the host by itself; pass it with `RIOTBOX_PASSTHROUGH_EXTRA_VARS="RIOTBOX_PROMPT=/workspace/prompt.md"`. | [agents.md](agents.md#agent-wrapper) |
| `RIOTBOX_EXTRA_ARGS` | unset | Raw flags inserted into the `podman run` or `docker run` command, which can weaken isolation. | [runtime-modes.md](runtime-modes.md#extra-engine-arguments-riotbox_extra_args) |
| `RIOTBOX_EXTRA_ARGS_ACK` | unset | Set to `1` to apply `RIOTBOX_EXTRA_ARGS` without the confirmation prompt; without it and without a terminal the launch aborts. | [runtime-modes.md](runtime-modes.md#extra-engine-arguments-riotbox_extra_args) |

## Runtime modes and network

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_NETWORK` | unset | `none` removes the container's outbound network; unset leaves it on, and any other value is an error. | [runtime-modes.md](runtime-modes.md) |
| `RIOTBOX_NESTED` | unset | `1` lets the agent run podman inside the container and disables SELinux confinement for it; `0` or unset leaves it off, and any other value is an error. | [runtime-modes.md](runtime-modes.md#nested-mode-podman-in-podman) |
| `RIOTBOX_SOCKET` | unset | `1` shares the host's podman socket with the container; it cannot be combined with `RIOTBOX_NESTED=1` or `RIOTBOX_EGRESS=1`. `0` or unset leaves it off, and any other value is an error. | [runtime-modes.md](runtime-modes.md#socket-mode-shared-host-podman-engine) |
| `RIOTBOX_OVERLAY` | unset | `1` mounts projects through fuse-overlayfs so changes stay in the container until you accept them (podman only); `0` or unset leaves it off, and any other value is an error. | [overlay.md](overlay.md#overlay-mode-podman-only) |

## Mounts and config

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_READONLY` | unset | `1` mounts the projects you own read-only (one you do not own keeps its throwaway overlay), withholds the context-mode ledger, and downgrades every `:rw` entry in `mounts.conf` to read-only, listing the changed paths on stderr; `0` or unset leaves them as they are, and any other value stops the launch with an error. | [mounts.md](mounts.md) |
| `RIOTBOX_CACHE_SCOPE` | unset | Which package-cache volumes a session mounts: unset, empty or `shared` use one set for every session; `project` gives each project set its own; a `[a-z0-9][a-z0-9_.-]{0,31}` name (not `shared`, not starting `project-`) gives a named set. Any other value is refused. A nested riotbox sees only a config-file value. | [mounts.md](mounts.md#cache-scope) |
| `RIOTBOX_CONFIG_DIR` | `${XDG_CONFIG_HOME:-~/.config}/riotbox` | Directory the user `config`, `mounts.conf` and `egress.conf` are read from. Must be an absolute path (a `~` is refused: let your shell expand it). A missing directory means no user config. Read from the environment only; a config file cannot change it. | [mounts.md](mounts.md) |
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
| `RIOTBOX_CHECKPOINT_QUIET` | `0` | `1` silences the warning printed before a checkpoint when the project has more than 100 untracked files or about 50 MB of them (the files RiotBox is about to bundle into the snapshot and its backup). `0` or unset keeps the warning, and any other value stops the launch with an error. It never silences the report of files skipped for being over `RIOTBOX_SNAPSHOT_MAX_MB`, which names data left unprotected. | [safety.md](safety.md#built-in-protections) |
| `RIOTBOX_SNAPSHOT_MAX_MB` | `10` | Untracked files larger than this many whole megabytes are left out of the checkpoint and its backup, and each is named on stderr; raise it to include them. Tracked files are never capped. A value that is not a positive whole number falls back to `10` with a warning. | [safety.md](safety.md#built-in-protections) |
| `RIOTBOX_GIT_INIT` | unset (ask on a terminal) | `1` creates a git repository in a non-git project directory, `0` never does; unset asks on a terminal and declines otherwise. | [safety.md](safety.md#initializing-a-git-repo) |

## Authorship

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_GIT_AI` | `1` | `0` turns off git-ai authorship attribution in the session; any value other than `0` or `1` fails `riotbox doctor`. | [authorship.md](authorship.md#ai-authorship-attribution-git-ai) |
| `RIOTBOX_GIT_AI_NO_FETCH` | `0` | `1` stops the git-ai report (`git-ai-riotbox.sh`) from downloading a git-ai binary. The report needs the release that wrote each session store; when none is cached or on `PATH`, it names that store as unreadable and skips it, instead of fetching a verified copy. | [authorship.md](authorship.md#ai-authorship-attribution-git-ai) |

## Context tools

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_HEADROOM` | `0` | `1` compresses payloads in flight through a local Headroom proxy; it cannot be combined with `RIOTBOX_CONTEXT_MODE=1`. | [context-compression.md](context-compression.md#headroom-context-compression-opt-in) |
| `RIOTBOX_HEADROOM_PROXY_TIMEOUT` | `120` | Seconds a launch with `RIOTBOX_HEADROOM=1` waits for the Headroom proxy to become ready. If it is not ready in time, the proxy is stopped and the agent runs without Headroom, with a warning. Raise it on a slow machine. A value that is not a non-negative integer falls back to `120` with a notice. | [context-compression.md](context-compression.md#headroom-context-compression-opt-in) |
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
| `RIOTBOX_NONINTERACTIVE_BUILD` | `0` | `1` skips the proceed prompt before the image build; `0` or unset keeps it, and any other value is an error. | — |
| `RIOTBOX_SETUP_YES` | `0` | `1` makes `riotbox setup` and `./setup.sh` answer yes to every prompt except `podman system reset` and the kernel metacopy change, which it never runs, like `--yes`; `0` or unset asks, and any other value is an error. | [installation.md](installation.md#setup) |
| `RIOTBOX_SETUP_NO_IMAGE` | `0` | `1` makes `riotbox setup` and `./setup.sh` skip building the image, like `--no-image`; `0` or unset builds it, and any other value is an error. | [installation.md](installation.md#setup) |

## Diagnostics

| Variable | Default | What it does | Details |
| --- | --- | --- | --- |
| `RIOTBOX_EXEC_TRACE` | unset (off) | `fast` or `full` records every program the agent runs; `0` is off and any other value is an error. | [safety.md](safety.md#exec-trace) |
| `RIOTBOX_DOCTOR_QUIET` | `0` | `1` makes `riotbox doctor` print only failures; `0` or unset prints every check, and any other value is an error. | [troubleshooting.md](troubleshooting.md) |
| `RIOTBOX_DOCTOR_JSON` | `0` | `1` makes `riotbox doctor` print one JSON line per check; `0` or unset prints text, and any other value is an error. | [troubleshooting.md](troubleshooting.md) |
| `RIOTBOX_DOCTOR_FIRST_FAIL` | `0` | `1` makes `riotbox doctor` stop at the first failure; `0` or unset runs every check, and any other value is an error. | [troubleshooting.md](troubleshooting.md) |
