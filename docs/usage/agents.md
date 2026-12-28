# Using each agent

For someone running opencode or Pi instead of Claude Code, or wondering how the in-container agent wrapper works.

Back to the [usage guide](README.md) · [project README](../../README.md)

> Everything below about config, sign-ins and keys that come from your host needs [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in) to name the agent. Otherwise the agent starts with an empty home of its own.

## Using opencode

RiotBox ships with [opencode](https://opencode.ai/) installed alongside Claude Code. Pick the agent per command with the `--agent` flag:

```sh
# Run opencode against the current directory
riotbox --agent=opencode run "fix the build"

# Resume the last opencode session
riotbox --agent=opencode resume

# Open a shell with every agent binary on PATH (use any)
riotbox shell
```

Default is `claude` if `--agent` is omitted. You can persist a default in `~/.config/riotbox/config` by uncommenting the `RIOTBOX_AGENT` line.

Which integrations each agent gets (`on` means RiotBox wires it for that agent):

| Integration | `--agent=claude` | `--agent=opencode` (OpenCode 2) | `--agent=pi` |
|---|---|---|---|
| [Context Mode](context-compression.md#context-mode-opt-in) | on | on | on |
| [git-ai](authorship.md#ai-authorship-attribution-git-ai) | on | on | on |
| [Headroom](context-compression.md#headroom-context-compression-opt-in) | on | on | off |
| [CodeGraph](context-compression.md#codegraph-code-intelligence) CLI (no MCP server) | on | on | on |

The image build loads Context Mode, git-ai and headroom into the real OpenCode 2 binary (`container/opencode/smoke.sh`) and fails if any of them does not load, so none of them is switched off for OpenCode.

> Want to add another agent (aider, goose, cursor-agent, codex, …)? See [`docs/dev/adding-an-agent.md`](../dev/adding-an-agent.md). The agent registry at `agents/registry.sh` is the single source of truth — adding an agent is a manifest plus a Containerfile install line, no edits to dispatch sites or wrappers.

### Opencode auth

1. **`opencode auth login` on the host** (recommended) — each launch gets a copy of `~/.local/share/opencode/auth.json`. Nothing a session does to it reaches your host. OpenCode 2 imports the file into its own database at the project's first launch and does not read it again. So a later `opencode auth login` on the host does not reach a project that has already launched. To sign in again there, run `opencode auth login` in the session (`riotbox shell`). Or delete the session with `riotbox session-reset`, and the next launch imports the file again; this also deletes what [session state](session-state.md) keeps, such as the conversation history and unaccepted overlay changes. A token renewed in a session never comes back to the host. A provider that accepts a refresh token only once can then sign your host, or another project, out; for the host, run `opencode auth login` there again.
1. **Provider env vars** — direct API keys (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, etc.) and Claude Code routing vars (`CLAUDE_CODE_USE_VERTEX`, `ANTHROPIC_VERTEX_PROJECT_ID`, `AWS_PROFILE`, etc.) are passed through automatically when set on the host. See `~/.config/riotbox/config` for the full default list and how to extend it.
1. **Cloud SDK credential files** — `GOOGLE_APPLICATION_CREDENTIALS` (Vertex), `AWS_SHARED_CREDENTIALS_FILE` (Bedrock), `KUBECONFIG`, and `AWS_CONFIG_FILE` are auto-mounted **read-only** at a fixed in-container path and the env var is rewritten to that path. Configure via `RIOTBOX_CREDFILE_VARS`.

If `CLAUDE_CODE_USE_VERTEX` is forwarded to the session but `GOOGLE_APPLICATION_CREDENTIALS` is unset, the launcher additionally checks for `~/.config/gcloud/application_default_credentials.json` (the file `gcloud auth application-default login` writes) and prompts before bind-mounting it. Answer `n` if you'd rather plumb credentials yourself; the launcher will skip the mount and print a notice. The
prompt is TTY-only — non-interactive launches always skip with a notice.

Long-lived AWS access keys (`AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` / `AWS_SESSION_TOKEN`) are **not** passed through by default — use a profile + credentials file instead. SSH agent forwarding is also out of scope.

### Opencode config

Your host `~/.config/opencode/` (agents, commands, themes, `opencode.json`, `opencode.jsonc`) is copied into the session's state dir (`~/.local/share/riotbox-state/<session>/opencode-config/`) at every launch; sessions of the same project that are already running see the refreshed copy. The container then merges `opencode.json` and `opencode.jsonc` into a single `opencode.jsonc` (jsonc wins on key conflict) and forces these keys to RiotBox values regardless of host input:

- `permission = "allow"` — the container is RiotBox; per-tool permission prompts are pointless inside it.
- `share = "disabled"` — no session telemetry from the container.
- `autoupdate = false` — the image pins opencode at build time.
- `instructions` includes `~/.config/opencode/AGENTS.md` — the RiotBox autonomy prompt is always loaded.
- `disabled_providers` includes `opencode` — unless your config opts in (see below).

With no provider credentials, OpenCode 2 does not stop. It falls back to the free models of its built-in hosted `opencode` provider (shown as `build · big-pickle`) and sends your prompt and code to `opencode.ai`. RiotBox turns that fallback off, so a session with nothing configured fails with `Error: No model is available for session …`. Your own `disabled_providers` entries are kept.

To use the hosted models on purpose, name the provider in your host config. Any one of these works: a top-level `model` or `small_model` such as `"opencode/big-pickle"`, a `provider` (or `providers`) entry keyed `opencode`, or `opencode` in `enabled_providers`. When your config names it, RiotBox writes no disable.

A per-agent `model` alone does not count as opting in, so add `"provider": {"opencode": {}}` if only an agent uses it.

A banner comment in the generated `opencode.jsonc` records these forced keys. To change anything else (model, theme, agents, commands, etc.), edit your host `opencode.json` or `opencode.jsonc`; the next launch picks up the change.

### Opencode plugins

Plugins listed in your `opencode.jsonc` `plugin` array (npm packages or git URLs) are installed by opencode itself via `bun install` the first time you run a session. The install output (`node_modules/`, `package.json`, `package-lock.json`, `bun.lock`, `.gitignore`) is **not** copied from your host — those files are platform-specific and opencode's own `.gitignore` marks them disposable. Instead
the install lands in `~/.cache/opencode`, which RiotBox keeps in a persistent named volume (`riotbox-cache-opencode`, or `riotbox-cache-project-<h>-opencode` or `riotbox-cache-<name>-opencode` when [`RIOTBOX_CACHE_SCOPE`](mounts.md#cache-scope) is set). The cold install takes ~15s; later sessions resolve plugins from the warm cache in ~2s, offline. Because the plugins are built inside the container, their native dependencies always match the container platform regardless of your host OS.

## Using pi

RiotBox also ships the [Pi](https://pi.dev/) coding agent:

```sh
riotbox --agent=pi run "fix the build"   # headless: pi -p -- "<prompt>"
riotbox --agent=pi resume                # continue the last session for this project
riotbox shell                            # interactive: run `pi` at the prompt
```

Pi core tracks the latest release, like opencode and Claude Code: each image build installs whatever is current from the exact lockfile pi.dev publishes for that release, and `riotbox update` picks up a newer one. These extensions are pinned and preinstalled, giving Pi the equivalents of Claude Code's Task, AskUserQuestion and TodoWrite tools:

| Extension | Provides |
|---|---|
| `pi-subagents@0.91.0` | `subagent` tool and its `subagent_*` companions (status, steer, resume, stop, workflow and others) — delegate work to child agents |
| `@juicesharp/rpiv-ask-user-question@2.16.0` | `ask_user_question` tool — structured questions instead of guesses |
| `@juicesharp/rpiv-todo@2.16.0` | `todo` tool and `/todos` |

Pi runs without approval prompts and trusts every project: a project's `.pi/` settings, extensions, skills, prompt templates and MCP servers load without a prompt. As with the other agents, the container is the security boundary.

Pi is not wired for [headroom](context-compression.md#headroom-context-compression-opt-in) (headroom has no Pi wrapper). It is wired for [Context Mode](context-compression.md#context-mode-opt-in) and [git-ai](authorship.md#ai-authorship-attribution-git-ai).

### Pi auth

1. **Run `pi` on the host and `/login`** — sessions get a copy of `~/.pi/agent/auth.json` (and `mcp-auth.json` for MCP OAuth), shared by all your sessions. When a session renews a sign-in that your host has, the new refresh token is copied back when the session ends. Nothing else is: a key or a sign-in added in a session stays off your host, the launch says so when it ends, and it is gone at the next launch. Do not `/login` again in a session for a provider your host is signed in to: with some providers (Anthropic, for one) RiotBox cannot tell the new login from a renewal, so your host then uses that account too. Using Pi on the host while a session runs can sign one of the two out, and so can sessions of two projects that renew at the same moment; sign in again on the host. Without any entry (sign-in or API key) in the host's `auth.json` there is no copy: a `/login` inside the container is saved in the session's state directory (`~/.local/share/riotbox-state/<session>/pi-agent/auth.json`), so it lasts for that project set only and never reaches the host. Once the host's `auth.json` has any entry, its copy takes precedence.
1. **Provider env vars** — the same eight provider keys as opencode (see `~/.config/riotbox/config`) are forwarded automatically. Pi supports many more providers; forward their keys with `RIOTBOX_PASSTHROUGH_EXTRA_VARS`, e.g. `RIOTBOX_PASSTHROUGH_EXTRA_VARS="NVIDIA_API_KEY"`. They are not forwarded by default because the passthrough list is shared: every key it holds reaches every agent's container.

The shared copies hold refresh tokens and MCP tokens, and they stay on disk when you remove sessions; `riotbox session-remove --all` does not delete them. To delete them, exit every RiotBox session, then run:

```sh
rm -rf -- "${XDG_DATA_HOME:-$HOME/.local/share}/riotbox-state/.pi-auth"
```

The next launch makes new copies from the host's files. A renewed token that the end of a session could not write to the host (it prints a warning) exists only in the copy, so deleting it means signing in again on the host. A `/login` saved in one session's state directory is deleted with that session.

### Pi config

At every launch RiotBox copies these from your host agent directory (`$PI_CODING_AGENT_DIR`, else `~/.pi/agent`) into the session: `settings.json`, `models.json`, `mcp.json`, `keybindings.json`, `AGENTS.md`, `SYSTEM.md`, `APPEND_SYSTEM.md`, `skills/`, `prompts/` (Pi's `/` commands), `themes/`, `extensions/`. Symlinks are followed. An entry you delete on the host disappears from the session at the next launch.

Pi's own state in the session — sessions, `trust.json`, the model catalog cache, and a `/login` made when the host's `auth.json` has no entry — is kept between runs and never copied from the host.

Changes Pi makes inside the container to the synced files (for example a model picked with `/model`, which writes `settings.json`, or edits under `skills/`, `prompts/` or `extensions/`) are replaced at the next launch; edit the host copy instead.

When `RIOTBOX_HOST_CONFIG` names `pi` and the host has no Pi directory, every launch prints one line, `Notice: <dir> not found on host — pi will use the container baseline.` It is harmless.

A host `AGENTS.md` takes the place of RiotBox's autonomy prompt, as it does for opencode; without one the session gets RiotBox's template. A `RIOTBOX_PROMPT` override beats both. The container then forces these `settings.json` keys:

- `packages` — the preinstalled extensions above (plus Context Mode when `RIOTBOX_CONTEXT_MODE=1`). Host entries are dropped with a notice: local paths name host directories, and npm or git entries would install unpinned code at startup. Put extensions you want in the container in `extensions/` instead.
- `defaultProjectTrust = "always"`, `enableInstallTelemetry = false`, `enableAnalytics = false`.

The `pi` command also runs with `PI_TELEMETRY=0` and `PI_SKIP_VERSION_CHECK=1`. Pi's model catalog refresh from pi.dev stays on, like opencode's models.opencode.ai fetch.

`riotbox tokscale` always counts Pi usage in RiotBox sessions. For your native Pi sessions on the host it relies on tokscale, which looks for them through `PI_CONFIG_DIR`, not `PI_CODING_AGENT_DIR`. If you relocated your Pi directory, native usage is missed unless you also set `PI_CONFIG_DIR`; the value tokscale expects has not been verified.

## Agent wrapper

Inside the container, each agent binary is shadowed by a single generic wrapper (`container/agent-wrapper.sh`) that injects the agent's autonomy flags (Claude Code: `--dangerously-skip-permissions`; opencode: `--auto`; Pi has no approval prompts to switch off, so nothing is injected) — this is safe here because the container **is** RiotBox. The agent can't escape to the host, and the mounted project directory has a git checkpoint for easy rollback.

The system prompt is pre-rendered at build time into `/etc/claude-code/CLAUDE.md` (the managed policy path). This location is loaded automatically by Claude Code, cannot be excluded, and survives context compression. Build-time rendering avoids SELinux AVC denials that occur when `container_t` writes to `etc_t` paths in the overlay filesystem. The `RIOTBOX_PROMPT` env var can override the
template at runtime if needed. The launcher does not forward it from the host on its own. It is read inside the container, so it must name a file the container can see, such as one in your project: set `RIOTBOX_PASSTHROUGH_EXTRA_VARS="RIOTBOX_PROMPT=/workspace/prompt.md"` (a project mounted next to others sits at `/workspace/<dirname>`). If the file is missing, opencode and Pi fall back to the default template; Claude Code fails to render. The file is a template; `{{OS_PRETTY_NAME}}` in it is replaced with the container's OS name. Using the managed policy path frees `~/.claude/CLAUDE.md` for the user's own instructions — personal CLAUDE.md and rules from the host are synced into the session directory at launch.
