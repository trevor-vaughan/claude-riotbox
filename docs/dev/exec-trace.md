# How the exec trace works

Back to the [docs index](../README.md) · [project README](../../README.md).

Maintainer-facing reference for `RIOTBOX_EXEC_TRACE=fast|full`: what a traced
launch builds, the invariants a change must keep, how to test it and what was
never verified.

- **Using the feature** → [README § Exec trace](../usage/safety.md#exec-trace)
- **Its place in the threat model** → [THREAT_MODEL](../../THREAT_MODEL.md) row CT-024

## Where the code is

| Path | What it does |
|---|---|
| `libexec/trace-lib.sh` | The launch side: `trace_gate` (validate the value, before any side effect) and `trace_start` (vet the root, sweep, make the session dir, set `TRACE_FLAGS`, print the notice) |
| `libexec/launch.sh` | Calls `trace_gate` early, `trace_start` last of the checks that can abort, and adds `TRACE_FLAGS` to the `run` command after the egress flags and before `RIOTBOX_EXTRA_ARGS` |
| `scripts/mount-projects.sh` | `resolve_data_roots` sets `RIOTBOX_TRACE_ROOT` (`${XDG_DATA_HOME:-~/.local/share}/riotbox-trace`) |
| `scripts/lib/trace-wrap.sh` | Inside the container: `trace_prefix` builds the strace argv for the mode and creates the log with mode 0600 |
| `container/entrypoint.sh` | Sources `trace-wrap.sh`, calls `trace_prefix /riotbox-trace`, and exits if strace is missing from the image |
| `container/run-main.sh` | `run_main_command` runs the agent under `TRACE_PREFIX` and forwards SIGTERM to it |
| `Containerfile` | Installs `strace` |
| `libexec/trace.sh` | `riotbox trace list\|log`: parses the command line, supplies `--state-root`, calls the core |
| `cmd/riotbox-core/trace.go` | `trace-list`, `trace-log`, `trace-sweep`; the hostile-log reader (`followTrace`, `escapeControl`) |
| `cmd/riotbox-core/main.go` | Usage text and the `verbs` entries |
| `internal/trace/dir.go` | The session dir (`Open`, `Dir`), `List`, `Latest`, `Sweep` |
| `internal/trace/parse.go` | `Parser.Feed`: an strace `execve` line to `Exec`; `Exec.String` |
| `bin/riotbox` | Help text and the `trace` dispatch |

## Command lines

| Mode | Command |
|---|---|
| `fast` | `strace -D -I 4 -f -ttt -s 4096 -e trace=execve,execveat -o <dir>/trace.log` |
| `full` | `strace -D -I 4 -f -ttt -s 256 -o <dir>/trace.log` |

The agent's container also gets `--cap-add=SYS_PTRACE`, `-e RIOTBOX_EXEC_TRACE=<mode>`
and the session dir mounted read-write at `/riotbox-trace`.

## Invariants a change must keep

| Invariant | Why |
|---|---|
| `-I 4` | At strace's default (`-I 2`) Ctrl-C in the agent's terminal kills strace, which detaches and silently stops logging. `-I 4` survives it. |
| `-D` | Makes the tracer a detached grandchild, so the agent stays a direct child of `run_main_command`'s subshell. SIGTERM, `wait` and the exit status then behave as untraced, and a background process the agent leaves behind cannot hold the session open (without `-D`, `strace -f` as the agent's parent lives until every traced descendant exits, and `podman stop` ends in SIGKILL, skipping teardown). strace does not forward SIGTERM itself. |
| No `--seccomp-bpf` | strace then sets `no_new_privs` on the tracee, and `sudo` refuses to run. |
| `--cap-add=SYS_PTRACE` on traced launches | Without it the kernel ignores the setuid bit of anything a tracer stops, which breaks `sudo`. |
| `SYS_PTRACE` is added by riotbox only | It sits in `TRACE_FLAGS`, which `launch.sh` places after the egress flags and before `RIOTBOX_EXTRA_ARGS`. Egress mode still refuses a user-supplied `--cap-add`; do not route the capability through `RIOTBOX_EXTRA_ARGS`. |
| A bad value is refused before any side effect | `trace_gate` runs early; `trace_start` is last of the checks that can abort, so an abort leaves nothing behind. `trace_prefix` refuses it again inside the container rather than run the agent untraced. |
| `RIOTBOX_EXEC_TRACE` may come from the environment or the riotbox config | `launch.sh` sources the config files before `trace_gate` reads the variable, so a value exported there enables tracing like any `RIOTBOX_*` switch. |
| Never fall back to untraced | A missing `strace`, or a log that cannot be created, stops the session. |
| `trace_start` vets the root | The root is writable by an agent that mounted the data dir (`riotbox ~`). It must be a real directory owned by the user, not a symlink: a planted link would redirect `chmod` and become the next agent's read-write mount. The session dir is made with plain `mkdir` (fails on any existing path, a symlink included); container names are unique per launch. |
| Modes: root and session dir 0700, log 0600 | The log holds argv and, in `full`, I/O buffers. `trace_prefix` creates the log under `umask 077` because strace would use 0644 and keeps the mode of an existing file. |
| The trace root is separate from the egress root | Egress masks its own root; sharing it would couple the two features. |
| Only the session's own dir is mounted | An agent must not see or alter other sessions' logs through its mount. |
| The notice is never silenced by a `*_QUIET` variable | The log holds sensitive data; the user must always be told it exists. |
| The sweep is not a gate | A failed sweep prints a warning and the launch goes on. |
| Sweep distrusts mtimes | The agent can set them. A time more than an hour in the future is not believed (the dir's mtime is used, and if that is also future-dated the session is removed), so a future-dated log cannot pin a session. Only real dirs with a valid name are touched. |
| The host never trusts the log | The agent writes it. `Parser.Feed` returns errors and never panics, holds at most `maxPending` (65536) unfinished execs (a hostile log cannot grow it; the line over the cap is an error, counted as skipped), and requires the errno to be an upper-case token so `Exec.String` can print it as is. `trace-log` refuses a FIFO, symlink or directory as `trace.log` (`O_NOFOLLOW`, `O_NONBLOCK`, a regular-file check), holds at most 4 MiB of one line (`maxTraceLine`) and escapes control and other non-printable characters in raw output. `--execs` prints no ppid because strace does not. |

## How to test

- Go (Ginkgo): `go test ./internal/trace/... ./cmd/riotbox-core/...`, or `task go:test`.
- Venom: `tests/exec-trace.venom.yml` (launch, container-wrapper and CLI
  cases): `task test:direct -- tests/exec-trace.venom.yml`.
- Lint: `task lint`.
- By hand, without the image: make a log with
  `strace -f -ttt -e trace=execve,execveat -o <root>/<name>/trace.log bash -c '/bin/true'`
  and read it with `libexec/riotbox-core trace-log --execs --state-root <root> --session <name>`.

## Spike results (2026-12-14, strace 6.12, rootless podman, centos:stream10 + strace/sudo/procps-ng)

Run so the next maintainer need not repeat it.

- **Overhead** (200x `/bin/true` plus a `tar` of `/usr/lib`), wall clock:
  none 0.56 s; `fast` (`-I 4 -f -e trace=execve,execveat`) 1.20 s (about 2.2x);
  `full` (`-I 4 -f`) 2.54 s (about 4.6x). One micro-benchmark; indicative only.
  Plain `-e trace=execve` was not measured against `--seccomp-bpf`, which
  is not used because it breaks `sudo`.
- **Signals**: `pkill -TERM -P <strace pid>` reached the traced bash, strace
  exited 0 and the log held 2 `execve` lines.
- **TTY**: driven through a real host pty with `podman run -it`: prompt shown,
  input echoed, no garbling.
- **Flag sets**: the nested/keep-id set (userns keep-id, `--user`, `SYS_ADMIN`,
  `SYS_PTRACE`, `label=disable`, `unmask=ALL`) and the egress set
  (`--cap-drop NET_ADMIN,NET_RAW`, `--network none`) both traced with rc=0 and
  an `execve` line logged.
- **`sudo`**: breaks without `CAP_SYS_PTRACE` and with `--seccomp-bpf`;
  works with the capability and no `--seccomp-bpf`.

## Unverified

- Engines other than podman. `launch.sh` adds `--userns=keep-id` and
  `--user` only when `CONTAINER_CMD` is podman. The 0700 host-owned session
  dir relies on them to be writable by the container user, so under another
  engine `trace_prefix` would fail to create the log and the session would
  refuse to start (never run untraced).
- Inner `podman run` under strace (`RIOTBOX_NESTED=1`): the spike image had no
  podman, so `bash -c "echo hi"` was traced instead.
- The container image: `Containerfile`'s `strace` install was not built during
  development, and the container-side wrapper was exercised only outside it.
- Disk-full behaviour is as documented for strace, not measured.
- A hostile agent tampering with the log or the trace root through a mount
  that reaches the data dir (`riotbox ~`): the launch refuses a planted
  symlink; the rest is accepted, see THREAT_MODEL CT-024.
