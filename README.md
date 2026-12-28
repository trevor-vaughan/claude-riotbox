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

## Before your first run

- The agent has full read-write access to your project and can delete it. RiotBox snapshots a git project before each read-write session, but not gitignored files, untracked secret-like files, dependency trees or untracked files over 10 MB; see [restoring a checkpoint](docs/usage/getting-started.md#throw-it-away).
- The network is open by default. `RIOTBOX_EGRESS=1` restricts it to an allowlist ([egress](docs/usage/egress.md)).
- Commits use the `LLM (riotbox)` identity until you run `riotbox reown`.

[Getting started](docs/usage/getting-started.md) covers these in order; the [safety model](docs/usage/safety.md) has the full picture.

## Prerequisites

Required:

- [Podman](https://podman.io/) with [fuse-overlayfs](https://github.com/containers/fuse-overlayfs), or Docker (podman preferred, auto-detected)
- Claude credentials: an `ANTHROPIC_API_KEY` environment variable, or `~/.claude.json` from running `claude` once on the host and completing the OAuth flow. Sessions get them only once you [share them](docs/usage/mounts.md#host-agent-config-opt-in)
- `flock` (from util-linux; installed on most Linux systems, and a dependency of the rpm and deb packages) — serializes the host-side config sync of concurrent launches of one project
- `jq` (installed on most Linux systems, and a dependency of the rpm and deb packages) — used by `session-list`, the overlay commands and the `doctor` checks

Only if you need them:

- Rootless install from a checkout: Go 1.26.7 or newer for `--build`, or curl, tar, sha256sum and [cosign](https://github.com/sigstore/cosign) 2.6.2+ (or 3.0.4+) for `--binary`. The rpm and deb packages need neither.
- `riotbox reown`: [git-filter-repo](https://github.com/newren/git-filter-repo) (`pip install git-filter-repo`)
- Your host toolchains inside the container: nvm, uv, Go, rustup or RVM installed locally — the image build mirrors whatever it finds

## Install

Packages are on the [Releases page](https://github.com/trevor-vaughan/claude-riotbox/releases). For the rootless path, clone the repository first: `git clone https://github.com/trevor-vaughan/claude-riotbox.git && cd claude-riotbox`.

```sh
# 1. Install (pick one)
sudo dnf install ./riotbox-<ver>-1.<arch>.rpm   # Fedora/RHEL/CentOS; arch: x86_64 or aarch64
sudo apt install ./riotbox_<ver>_<arch>.deb     # Debian/Ubuntu; arch: amd64 or arm64
./setup.sh [--build|--binary]                   # rootless, from a checkout, also does step 2; asks to build riotbox-core (Go) or download it

# 2. Get the host ready: configure podman, check credentials, build the image
riotbox setup

# 3. Share your Claude sign-in with sessions (or opencode, pi, all; leave it out to share nothing)
(umask 077; mkdir -p ~/.config/riotbox; echo ': "${RIOTBOX_HOST_CONFIG:=claude}"' >> ~/.config/riotbox/config)

# 4. Go
cd /path/to/your/project
riotbox run "add tests for the auth module"
```

- Rootless podman needs fuse-overlayfs and changes to `storage.conf` and `containers.conf`; `riotbox setup` offers each one and asks before making it. Ctrl-D at a prompt answers no.
- The first image build takes a while: it installs toolchains and security tools. If you skip it, the first `riotbox run` on a terminal offers to build.
- No agent's credentials or config reach a session until `RIOTBOX_HOST_CONFIG` names that agent; see [mounts](docs/usage/mounts.md) for what is shared and the [safety model](docs/usage/safety.md).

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

New to RiotBox? Read [Getting started](docs/usage/getting-started.md).

## Where to go next

- **Your first session:** [Getting started](docs/usage/getting-started.md): what the agent can touch, how to review, keep or undo its work.
- **Using it day to day:** [usage guide](docs/usage/README.md): commands, mounts, agents, egress control and every other feature.
- **Looking up a setting:** [environment variables](docs/usage/environment-variables.md).
- **Help or a question:** [SUPPORT.md](SUPPORT.md).
- **Something is not working:** [Troubleshooting and Podman setup](docs/usage/troubleshooting.md).
- **Upgrading or what changed:** [CHANGELOG.md](CHANGELOG.md).
- **Security:** [SECURITY.md](SECURITY.md) for reporting a vulnerability, [safety and security model](docs/usage/safety.md) for what the agent can break, [THREAT_MODEL.md](THREAT_MODEL.md) for the full analysis.
- **Contributing or understanding the internals:** [CONTRIBUTING.md](CONTRIBUTING.md), [docs/](docs/README.md).
- **How it is built and run:** [How it works](docs/dev/how-it-works.md).
- **License:** [LICENSE](LICENSE).

## Why did I build this?

Claude has [Sandboxing](https://code.claude.com/docs/en/sandboxing), but I wanted the opposite of what that does. I wanted unbridled insanity, the ability to install whatever it needed, and the ability to map in multiple projects easily for complex coordinated development while I was sleeping.

I also use CentOS/RHEL and wanted something that would work natively in that environment.

Finally...it was fun!
