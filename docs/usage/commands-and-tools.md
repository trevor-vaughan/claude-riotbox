# Commands, tools and plugins

For daily users: the `riotbox` subcommands, the tools in the image, plugins, and the status bar.

Back to the [usage guide](README.md) · [project README](../../README.md)

## Commands

`riotbox help` shows the everyday commands; `riotbox help --all` lists every command, and `riotbox help <command>` (or `riotbox <command> --help`) shows one.

| Command                               | Description                                                                                                                                 |
|---------------------------------------|---------------------------------------------------------------------------------------------------------------------------------------------|
| `riotbox setup [--yes] [--no-image]`  | Check and configure this host (podman, credentials), build the image, run doctor. Every change asks first; see [installation.md](installation.md#setup)|
| `riotbox build`                       | Introspect host environment and build the container image                                                                                   |
| `riotbox rebuild`                     | Force a clean rebuild with no layer cache                                                                                                   |
| `riotbox update`                      | Re-pull LLM CLI tools — opencode, Pi core, Claude Code, plugins to latest; Pi's extensions, headroom, CodeGraph, Context Mode at pinned versions (large re-download) |
| `riotbox . \| <dir>...`               | Open a shell in the current directory, or in the given directories (same as `shell`)                                                        |
| `riotbox run "<task>" [project ...]`  | Run the agent autonomously (projects default to the current directory). A task starting with `-` goes after `--`: `riotbox run -- "-x …"` |
| `riotbox shell [project ...]`         | Interactive shell (projects default to the current directory)                                                                               |
| `riotbox resume [project ...]`        | Continue the last agent session                                                                                                             |
| `riotbox reown [<since-ref>] [--force]` | Rewrite container-authored commits to your git identity: all of them, or only those since `<since-ref>`; `--force` skips the prompt (required without a terminal) |
| `riotbox mounts [project ...]`        | Show auto-detected mounts (useful for debugging)                                                                                            |
| `riotbox nested-run "<task>" [project ...]` | Run with podman-in-podman support (disables SELinux)                                                                                  |
| `riotbox nested-shell [project ...]`  | Shell with podman-in-podman support (disables SELinux)                                                                                      |
| `riotbox socket-run "<task>" [project ...]` | Run with shared host podman socket (WARNING: grants host root)                                                                        |
| `riotbox socket-shell [project ...]`  | Shell with shared host podman socket (WARNING: grants host root)                                                                            |
| `riotbox session-list`                | List all RiotBox sessions                                                                                                                   |
| `riotbox session-remove <key\|path>... \| --all [filters]` | Remove sessions — their session and state dirs, and their `project`-scope [cache volumes](mounts.md#cache-scope) — by key or project path (at least one is required), or `--all` with the same filters as `session-reset all` (see below) |
| `riotbox session-prune [force]`       | List the sessions whose projects no longer exist, then remove them, and their `project`-scope [cache volumes](mounts.md#cache-scope), after a prompt (`session-reset all --project-missing`)                  |
| `riotbox session-reset [all] [force] [--older-than Nd] [--larger-than SIZE] [--project-missing] [--pending-overlays]` | Delete the current dir's session and state dirs, pending overlays too ([see](session-state.md#session-state-directory)), and the session's `project`-scope [cache volumes](mounts.md#cache-scope); `all`: every one, narrowed by the options (ANDed; refused without `all`); `force`: no prompt. `all` skips sessions with pending overlay changes unless `--pending-overlays`, and always skips sessions with a running container |
| `riotbox session-migrate [project...]` | Retry moving the current dir's old session data where an upgrade's move failed ([see](session-state.md#upgrading-from-a-release-that-kept-state-in-the-session-directory)) |
| `riotbox overlays`                    | List sessions with pending overlay data (podman-only); exits 0 when there are none                                                          |
| `riotbox overlay-diff [project...]`   | Show overlay changes vs host project(s); name every project of a multi-project session ([see](overlay.md#overlay-mode-podman-only))                   |
| `riotbox overlay-accept [project...]` | Apply overlay changes to host project(s)                                                                                                    |
| `riotbox overlay-reject [project...]` | Discard overlay changes                                                                                                                     |
| `riotbox checkpoints [dir...]`        | List the pre-session snapshots RiotBox holds for a project, also those that are only in its backup store; marks those it has no record of making (read-only; defaults to the current directory) — see [Recovery](safety.md#recovery)       |
| `riotbox checkpoint-tag <ts> [dir]`   | Promote snapshot `<ts>` to a real tag `riotbox-snapshot/<ts>` that ordinary git commands can see                                            |
| `riotbox checkpoint-prune [dir...] <selector> [--force]` | Delete snapshot refs; needs one selector: `--keep <N>`, `--older-than <N>d`, or `--legacy` (old `riotbox-checkpoint/*` tags); `--force` (`-f`) skips the confirmation |
| `riotbox backups`                     | List checkpoint backup stores, largest first, with snapshot counts and whether each project still exists                                    |
| `riotbox backup-prune [dir...] <selector> [--all] [--force]` | Free backup space; one selector: `--keep <N>`, `--older-than <N>d` (then `git gc`), or `--orphans` (whole stores); `--all` for every store; `--force` (`-f`) skips the confirmation |
| `riotbox audit "<task>" [project ...]` | Read-only session for inspecting untrusted code (workspace mounted RO)                                                                      |
| `riotbox anywhere [project ...]`      | Serve [Yep Anywhere](anywhere.md#using-riotbox-from-your-phone-riotbox-anywhere), a phone-friendly web UI that drives Claude Code and opencode in the session |
| `riotbox hub [install\|status\|logs\|link\|new-token\|uninstall]` | Serve one page, on `RIOTBOX_HUB_BIND`, that lists every running `riotbox anywhere` session and proxies the one you open, on a port per session ([see](anywhere.md#several-sessions-riotbox-hub)). `install` runs it as a systemd user service, `uninstall` removes that, `status` and `link` print the link, `logs` shows the journal, `new-token` replaces the token |
| `riotbox install-hooks [global] [--force]` | Install the pre-push hook that blocks container-identity commits ([details](authorship.md#reclaiming-authorship))                                        |
| `riotbox agents`                      | List registered agents (riotbox name + binary)                                                                                              |
| `riotbox tokscale [args...]`          | Unified [tokscale](https://github.com/IvGolovach/tokscale) usage across your native agent home + every riotbox session, offline (no telemetry); args pass through to tokscale                     |
| `riotbox ctx-stats [args...]`         | Context Mode savings recorded across sessions, read on the host from the run ledger — see [Context Mode](context-compression.md#context-mode-opt-in)               |
| `riotbox git-ai [args...]`            | Unified [git-ai](https://usegitai.com/) usage merged across every session store plus your own `~/.git-ai` — see [AI-authorship attribution](authorship.md#ai-authorship-attribution-git-ai)                     |
| `riotbox repair-notes [--all] [--force]` | Reattach orphaned git-ai attribution notes to the commits that replaced them after a history rewrite; `--force` skips the confirmation — see [AI-authorship attribution](authorship.md#ai-authorship-attribution-git-ai) |
| `riotbox egress <list\|groups\|allow\|deny\|strict\|permissive\|log\|reload>` | Show or change a running `RIOTBOX_EGRESS=1` session's allowlist without restarting it, or see what its proxy allowed and refused — see [Egress proxy](egress.md#egress-proxy) |
| `riotbox trace <list\|log>`        | List or read the exec traces a `RIOTBOX_EXEC_TRACE=fast\|full` launch records — see [Exec trace](safety.md#exec-trace) |
| `riotbox version`                     | Show the current version                                                                                                                    |
| `riotbox help [--all \| <command>]`   | Show the short help, every command, or one command's help (same as `riotbox <command> --help`)                                              |
| `riotbox doctor`                      | Walks every preflight check; prints each result with a fix hint. Exits with the first failure's code (0 on full pass).                      |

## Pre-installed tools

The image comes with a broad set of tools pre-installed so the agent can start working immediately without spending time on setup.

**Development toolchains** (auto-detected from your host):

- Node.js (via nvm), Python/uv, Rust/cargo, Go, Ruby/RVM, git-lfs

**Security scanners:**

- [trivy](https://github.com/aquasecurity/trivy), [grype](https://github.com/anchore/grype), [syft](https://github.com/anchore/syft), [semgrep](https://semgrep.dev/), ShellCheck

**Testing:**

- [venom](https://github.com/ovh/venom) (integration and end-to-end test suites)

**AI tooling:**

- [`lola`](https://github.com/LobsterTrap/lola) — AI Skills Package Manager (cross-assistant skill distribution)
- [`context-mode`](https://github.com/mksglu/context-mode) — context-window optimization (opt-in per session, see [Context Mode](context-compression.md#context-mode-opt-in))
- [`git-ai`](https://github.com/git-ai-project/git-ai) v1.7.8 — AI-authorship attribution via git notes, pinned per-arch and SHA256-verified (**on by default**, see [AI-authorship attribution](authorship.md#ai-authorship-attribution-git-ai))
- [`bun`](https://github.com/oven-sh/bun) — JS and TS runtime, pinned and SHA256-verified. It is here for Context Mode's `ctx_execute` sandbox, which needs it to run TypeScript snippets; it is on `PATH` and usable directly. Context Mode's Claude hooks do **not** use it — they run the image's pinned Node.
- [`jsonschema`](https://github.com/sourcemeta/jsonschema) — JSON Schema validator, linter and formatter CLI, pinned and SHA256-verified. It replaces the `python3-jsonschema` library the image used to carry.

**Diagram rendering (opt-in):**

- `mmdc` ([mermaid-cli](https://github.com/mermaid-js/mermaid-cli)) and Chromium — Mermaid diagram rendering. Only in an image built with `RIOTBOX_DIAGRAMS=1` (see [environment variables](environment-variables.md)); the default image has neither.

**Containers:**

- podman, fuse-overlayfs, slirp4netns (for nested container support)

**Forge CLIs** (only in the `riotbox-gh-glab` image — see [GitHub and GitLab](gh-glab.md#github-and-gitlab-the-riotbox-gh-glab-flavor)):

- [`gh`](https://github.com/cli/cli) — GitHub CLI
- [`glab`](https://gitlab.com/gitlab-org/cli) — GitLab CLI

## Plugins

Claude Code [plugins](https://docs.anthropic.com/en/docs/claude-code/plugins) are managed by `container/plugin-setup.sh`, which runs at every container startup. Plugins are loaded in order of precedence (lowest to highest):

1. **Pre-staged defaults** — baked into the image at build time (defined in the `Containerfile`). Copied into the session on first run.
1. **Marketplace plugins** — installed from `~/.config/riotbox/plugins.conf` (one plugin name per line) or the `RIOTBOX_PLUGINS` environment variable (comma-separated). Already-installed plugins are skipped to avoid spawning Node.js on every startup.
1. **Host plugins** — only when [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in) shares Claude's config, which it does not by default. Your host `~/.claude/plugins/` directory is bind-mounted read-only at `~/.host-plugins` and merged into the session with highest precedence. Host plugin paths are rewritten to the container's filesystem automatically.

**One plugin does not follow that order: `context-mode`.** When `RIOTBOX_CONTEXT_MODE=1` and riotbox has registered a Context Mode tree of the image's own for the session, your host copy is skipped in favour of it, and riotbox prints nothing to say so. With the toggle off, on an image that carries no such tree, or where that registration did not go through, your host copy is used and enabled like any other plugin — see [Context Mode](context-compression.md#context-mode-opt-in) for why the image's copy has to win when it exists.

```sh
# Install extra plugins via env var
RIOTBOX_PLUGINS=superpowers,ralph-loop riotbox shell

# Or configure permanently
cat > ~/.config/riotbox/plugins.conf << 'EOF'
# One plugin per line (comments and blank lines OK)
superpowers
ralph-loop
EOF
```

**Startup steps that can take a while** — copying plugins, installing one from a marketplace — report how long they have been running. A first start against a fresh session directory can spend minutes inside a single install, and the counter is what distinguishes that from a wedged session:

```text
  [plugins] Installing superpowers... 12s
  [plugins] Installing superpowers... done (14s)
```

The live counter only appears on a terminal, and only once a step has run for more than two seconds — quick steps look exactly as they always did. Piped or captured output gets the start and completion lines without the redraw, so logs stay readable. A step that fails prints `failed` with the elapsed time and replays the command's output; a failed plugin install is still not fatal to the session.

**User extensions** from your host `~/.claude/` are copied into the session directory at every launch when [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in) shares Claude's config, so newly installed resources are available immediately. The covered directories are `skills/`, `agents/` (subagents), `commands/` (slash commands), and `output-styles/`. Symlinks are dereferenced during copy, and removing a directory on the host removes it from the next session too.

## Status bar customization

Claude Code can display a custom status line beneath the input box. To enable it, create an executable script at `~/.claude/statusline-command.sh` on your host. When [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in) shares Claude's config, RiotBox copies it into the session directory on every launch and wires it into Claude Code's settings automatically.

The script receives a JSON object on stdin and its stdout is displayed in the status bar. The JSON includes:

```json
{
  "context_window": {
    "used_percentage": 42.0,
    "total_input_tokens": 50000,
    "total_output_tokens": 5000
  },
  "model": {
    "id": "claude-sonnet-4-6",
    "display_name": "Claude Sonnet 4.6"
  }
}
```

A minimal example that shows context usage:

```sh
#!/usr/bin/env bash
input=$(cat)
pct=$(echo "$input" | jq -r '.context_window.used_percentage // "?"')
model=$(echo "$input" | jq -r '.model.display_name // "unknown"')
echo "${model} | ctx ${pct}%"
```

RiotBox ships a more complete default script with a Unicode progress bar and color coding — run `/statusline` inside Claude Code to regenerate or customise it.
