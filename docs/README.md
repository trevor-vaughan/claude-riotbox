# RiotBox documentation

**Using RiotBox?** Start at the [project README](../README.md), then the
[usage guide](usage/README.md): install, commands, and every user-facing feature.

The pages under `dev/` are **maintainer-facing**: how the internals work, and why
they are the way they are.

## What are you trying to do?

| Goal | Read |
|---|---|
| Add a new CLI agent (aider, goose, codex, …) | [dev/adding-an-agent.md](dev/adding-an-agent.md) |
| Look up what a manifest verb must do | [dev/agent-contract.md](dev/agent-contract.md) |
| Add or change an OS plugin (a distro's package mirrors in egress mode) | [dev/os-contract.md](dev/os-contract.md) |
| Understand how Context Mode is wired | [dev/context-mode.md](dev/context-mode.md) |
| Change how egress mode (`RIOTBOX_EGRESS=1`) builds, enforces or updates its proxy | [dev/egress.md](dev/egress.md) |
| Change how the exec trace (`RIOTBOX_EXEC_TRACE`) is launched, run under strace or read | [dev/exec-trace.md](dev/exec-trace.md) |
| Change `scripts/mount-projects.sh` without breaking it | [dev/mount-projects.md](dev/mount-projects.md) |
| Build, test or release `riotbox-core`, or change how session keys are computed | [dev/riotbox-core.md](dev/riotbox-core.md) |
| Set up a dev environment, run the tasks, cut a release | [dev/development.md](dev/development.md) |
| Understand how the image is built and what a launch wires together | [dev/how-it-works.md](dev/how-it-works.md) |

## Layout

```
docs/
  usage/                for people running RiotBox (see usage/README.md)
  dev/
    development.md       how-to      — prerequisites, tasks, tests, releases
    adding-an-agent.md   how-to      — the three steps, with a worked example
    agent-contract.md    reference   — every manifest verb, in detail
    context-mode.md      explanation — how the Context Mode integration works today
    egress.md            reference   — the egress proxy: topology, security argument, reloads
    how-it-works.md      explanation — how the image is built and what a launch wires together
    exec-trace.md        reference   — the exec trace: strace flags and why, invariants, spike results
    os-contract.md       reference   — OS plugins: each distro's mirrors and repo rewrite
    mount-projects.md    reference   — invariants you must not break
    riotbox-core.md      reference   — the Go binary: verbs, build, tests, release
```

Each page states its mode at the top. Reference pages are for looking things up;
how-to pages are for following start to finish. Design history is not kept here: read
the code, and `git log` for why it changed.

## What is not here

`docs/superpowers/` holds specs and implementation plans generated while working.
It is gitignored on purpose: those are working artifacts, not deliverables, and
they go stale the moment the work lands. Nothing outside that directory should
link into it.
