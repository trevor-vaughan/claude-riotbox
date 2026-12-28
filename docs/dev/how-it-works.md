# How RiotBox is built and run

Back to the [docs index](../README.md) · [project README](../../README.md).

Maintainer-facing explanation. This describes how the image is built and what a launch wires together, at overview level.

- **Using RiotBox** → [usage guide](../usage/README.md)
- **Adding support for a new agent** → [adding-an-agent.md](adding-an-agent.md)

1. **`scripts/build.sh`** introspects your local environment (nvm, uv, Go, Rust/rustup, Ruby/RVM, UID, tool configs) and passes them as build args.
1. The **Containerfile** uses a multi-stage build: a `tools` stage downloads standalone binaries (trivy, grype, syft, task, venom), and the `runtime` stage assembles the final CentOS Stream 10 image with all toolchains. The agent CLIs are installed last — OpenCode 2 via its [V2 installer](https://opencode.ai/v2/install), Pi from the lockfile pi.dev publishes for each release, then Claude Code via the [official installer](https://claude.ai/install.sh) — for
   optimal layer caching.
1. At runtime your project directory is bind-mounted into the container. For each agent that `RIOTBOX_HOST_CONFIG` names (none by default), auth credentials are synced into an isolated session directory: `~/.claude/.credentials.json` is bind-mounted read-write (so token refreshes write back to the host), and `~/.claude.json` is copied so each container gets a writable snapshot without host contention.
1. **A single generic wrapper** (`container/agent-wrapper.sh`) shadows the real agent binaries via per-agent symlinks under `~/.riotbox/bin/`. The wrapper detects which agent it's running as from its own filename, looks up that agent's manifest at `agents/<name>/manifest.sh`, and applies the manifest's flag-injection rules. The RiotBox autonomy prompt lives at `/etc/claude-code/CLAUDE.md`
   (managed-policy path read by Claude) and at `~/.config/opencode/AGENTS.md` and `~/.pi/agent/AGENTS.md` (placed at runtime by each agent's setup hook). Selection happens via `--agent=claude|opencode|pi` (default `claude`); see `riotbox agents` to list the registered set.
