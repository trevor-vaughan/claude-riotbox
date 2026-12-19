# RiotBox - Letting your coding agent run wild

______________________________________________________________________

> 🤖 LLM/AI WARNING 🤖
>
> This project was largely written by an AI coding agent. It has been reviewed and tested, but use in production at your own discretion.
>
> 🤖 LLM/AI WARNING 🤖

______________________________________________________________________

**Status:** maintained

Container-based isolation for running AI coding agents autonomously against your projects. The container ships [Claude Code](https://docs.anthropic.com/en/docs/claude-code), [opencode](https://opencode.ai/) and [Pi](https://pi.dev/) and mirrors your host dev environment (nvm, uv, Go, Rust, Ruby) so the agent has the same toolchain you do, but runs isolated from your credentials and secrets.

> **Security:** This project has an AI-generated [threat model](THREAT_MODEL.md) covering the container isolation boundary, auth handling, mount surface, and nested container mode. Read it before use.

## Prerequisites

Required:

- [Podman](https://podman.io/) with [fuse-overlayfs](https://github.com/containers/fuse-overlayfs), or Docker (podman preferred, auto-detected)
- Claude credentials: an `ANTHROPIC_API_KEY` environment variable, or `~/.claude.json` from running `claude` once on the host and completing the OAuth flow
- `flock` (from util-linux; installed on most Linux systems, and a dependency of the rpm and deb packages) — serializes the host-side config sync of concurrent launches of one project
- `jq` (installed on most Linux systems, and a dependency of the rpm and deb packages) — used by `session-list`, the overlay commands and the `doctor` checks

Only if you need them:

- Rootless install from a checkout: Go 1.26.4 or newer for `--build`, or curl, tar, sha256sum and [cosign](https://github.com/sigstore/cosign) 2.6.2+ (or 3.0.4+) for `--binary`. The rpm and deb packages need neither.
- `riotbox reown`: [git-filter-repo](https://github.com/newren/git-filter-repo) (`pip install git-filter-repo`)
- Your host toolchains inside the container: nvm, uv, Go, rustup or RVM installed locally — the image build mirrors whatever it finds

## Install

```sh
# 1. Install (pick one)
sudo dnf install ./riotbox-<ver>-1.<arch>.rpm   # Fedora/RHEL/CentOS; arch: x86_64 or aarch64
sudo apt install ./riotbox_<ver>_<arch>.deb     # Debian/Ubuntu; arch: amd64 or arm64
./setup.sh [--build|--binary]                   # rootless, from a checkout, also does step 2; asks to build riotbox-core (Go) or download it

# 2. Get the host ready: configure podman, check credentials, build the image
riotbox setup

# 3. Go
cd /path/to/your/project
riotbox run "add tests for the auth module"
```

- Rootless podman needs fuse-overlayfs and changes to `storage.conf` and `containers.conf`; `riotbox setup` offers each one and asks before making it. Ctrl-D at a prompt answers no.
- The first image build takes a while: it installs toolchains and security tools. If you skip it, the first `riotbox run` on a terminal offers to build.
- Your Claude credentials are synced into each session; see [How it works](#how-it-works) and the [safety model](docs/usage/safety.md).

Layouts, upgrading, `riotbox setup` in detail and manual setup are in [Installing and setting up RiotBox](docs/usage/installation.md).

## Quick start

```sh
cd /path/to/your/project

# Run the agent autonomously against the current directory
riotbox run "add tests for the auth module"

# Or specify a project directory explicitly
riotbox run "fix lint errors" /path/to/other/project

# Interactive shell in the riotbox
riotbox shell

# After a run, rewrite the agent's commits to use your identity
riotbox reown

# Everyday commands; `help --all` lists every command
riotbox help
```

Start from the main checkout, not a linked `git worktree`. A worktree's `.git`
file points at the main repository, which is not mounted into the container, so
git does not work there. RiotBox warns and asks `Continue in the current
directory? [y/N]` (default No); without a TTY it warns and continues.

## How it works

1. **`scripts/build.sh`** introspects your local environment (nvm, uv, Go, Rust/rustup, Ruby/RVM, UID, tool configs) and passes them as build args.
1. The **Containerfile** uses a multi-stage build: a `tools` stage downloads standalone binaries (trivy, grype, syft, task, venom), and the `runtime` stage assembles the final CentOS Stream 10 image with all toolchains. The agent CLIs are installed last — OpenCode 2 via its [V2 installer](https://opencode.ai/v2/install), Pi from the lockfile pi.dev publishes for each release, then Claude Code via the [official installer](https://claude.ai/install.sh) — for
   optimal layer caching.
1. At runtime your project directory is bind-mounted into the container. Auth credentials are synced into an isolated session directory: `~/.claude/.credentials.json` is bind-mounted read-write (so token refreshes write back to the host), and `~/.claude.json` is copied so each container gets a writable snapshot without host contention.
1. **A single generic wrapper** (`container/agent-wrapper.sh`) shadows the real agent binaries via per-agent symlinks under `~/.riotbox/bin/`. The wrapper detects which agent it's running as from its own filename, looks up that agent's manifest at `agents/<name>/manifest.sh`, and applies the manifest's flag-injection rules. The RiotBox autonomy prompt lives at `/etc/claude-code/CLAUDE.md`
   (managed-policy path read by Claude) and at `~/.config/opencode/AGENTS.md` and `~/.pi/agent/AGENTS.md` (placed at runtime by each agent's setup hook). Selection happens via `--agent=claude|opencode|pi` (default `claude`); see `riotbox agents` to list the registered set.

## Where to go next

- **Using it day to day:** [usage guide](docs/usage/README.md): commands, mounts, agents, egress control and every other feature.
- **Looking up a setting:** [environment variables](docs/usage/environment-variables.md).
- **Help or a question:** [SUPPORT.md](SUPPORT.md).
- **Something is not working:** [Troubleshooting and Podman setup](docs/usage/troubleshooting.md).
- **Upgrading or what changed:** [CHANGELOG.md](CHANGELOG.md).
- **Security:** [SECURITY.md](SECURITY.md) for reporting a vulnerability, [safety and security model](docs/usage/safety.md) for what the agent can break, [THREAT_MODEL.md](THREAT_MODEL.md) for the full analysis.
- **Contributing or understanding the internals:** [CONTRIBUTING.md](CONTRIBUTING.md), [docs/](docs/README.md).
- **How it is built and run:** [How it works](#how-it-works).
- **License:** [LICENSE](LICENSE).

## Why did I build this?

Claude has [Sandboxing](https://code.claude.com/docs/en/sandboxing), but I wanted the opposite of what that does. I wanted unbridled insanity, the ability to install whatever it needed, and the ability to map in multiple projects easily for complex coordinated development while I was sleeping.

I also use CentOS/RHEL and wanted something that would work natively in that environment.

Finally...it was fun!
