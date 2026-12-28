# The agent contract

Back to the [docs index](../README.md) · [project README](../../README.md).

Reference for every function an `agents/<name>/manifest.sh` may define. The table
says which are required; the rest are optional and probed with `declare -F` — absence is harmless,
except that `egress_hosts` is needed to launch with `RIOTBOX_EGRESS=1`.

**Adding an agent for the first time?** Start at
[adding-an-agent.md](adding-an-agent.md), which walks the three steps and shows a
complete worked example. This page is the per-verb detail that how-to links into.

Function names are mechanical: `agent_<name>_<verb>`.

## Verbs at a glance

| Verb | Required | Runs |
|---|---|---|
| [`real_binary`](#agent_name_real_binary) | yes | wrapper, per invocation |
| [`run_argv`](#agent_name_run_argv) | yes | `riotbox run` |
| [`resume_argv`](#agent_name_resume_argv) | yes | `riotbox resume` |
| [`audit_argv`](#agent_name_audit_argv) | yes | `riotbox audit` |
| [`wrapper_inject`](#agent_name_wrapper_inject) | yes | wrapper, per invocation |
| [`container_setup`](#agent_name_container_setup) | yes | container start |
| [`host_sync`](#agent_name_host_sync) | yes | host, before launch |
| [`host_sync_back`](#agent_name_host_sync_back) | no | host, when a launch ends |
| [`home_dirs`](#agent_name_home_dirs) | yes | host, before launch, when not mapped |
| [`host_paths`](#agent_name_host_paths) | yes | host, for the launch notice |
| [`env_vars`](#agent_name_env_vars) | yes | host, building passthrough |
| [`headroom_argv`](#agent_name_headroom_argv) | no | wrapper, when `RIOTBOX_HEADROOM=1` |
| [`context_mode_wire`](#agent_name_context_mode_wire) | no | session start |
| [`context_mode_strip`](#agent_name_context_mode_strip) | no | session start |
| [`context_mode_build_assert`](#agent_name_context_mode_build_assert) | no | image build |
| [`git_ai_strip`](#agent_name_git_ai_strip) | no | session start |
| [`egress_hosts`](#agent_name_egress_hosts) | for `RIOTBOX_EGRESS=1` | host, before launch, when `RIOTBOX_EGRESS=1` |

## Required verbs

Every `agents/<name>/manifest.sh` must define this fixed set of
functions. The function names are mechanical: `agent_<name>_<verb>`.

### `agent_<name>_real_binary`

```bash
agent_<name>_real_binary() {
    printf '<binary-on-PATH>\n'
}
```

Print the name of the agent's binary as it appears on PATH inside the
container. The generic wrapper in `container/agent-wrapper.sh` uses this
name (via `find-real-bin.sh`) to resolve the real binary, skipping the
riotbox shim at `~/.riotbox/bin/`.

### `agent_<name>_run_argv`

```bash
agent_<name>_run_argv() {
    local prompt="${1:?run_argv requires a prompt argument}"
    printf '%s\0' <binary> <flags...> "${prompt}"
}
```

Print the argv (one NUL-terminated token per write) for non-interactive
"run with prompt" mode. Examples:

| Agent      | argv tokens                   |
|------------|-------------------------------|
| `claude`   | `claude`, `-p`, `<prompt>`    |
| `opencode` | `opencode`, `run`, `<prompt>` |
| `pi`       | `pi`, `-p`, `--`, `<prompt>`  |

The caller does `mapfile -d '' -t argv < <(agent_call <name> run_argv
"$prompt")` and `exec` from there. NUL framing keeps multi-line argv
tokens (e.g. a `-p` prompt with embedded newlines) intact; argv tokens
cannot contain NUL bytes by the `execve(2)` contract.

### `agent_<name>_resume_argv`

```bash
agent_<name>_resume_argv() {
    printf '%s\0' <binary> <continue-flags...>
}
```

Print the argv to resume the most recent session in the current project.
Examples: `claude --continue`; `opencode run --continue`; `pi -c`.

### `agent_<name>_audit_argv`

```bash
agent_<name>_audit_argv() {
    local prompt="${1:?audit_argv requires a prompt argument}"
    printf '%s\0' <binary> <flags...> "${prompt}"
}
```

Print the argv for read-only audit mode. The launcher already configures
`RIOTBOX_READONLY=1` so the project mount is read-only — `audit_argv`
typically returns the same tokens as `run_argv`.

### `agent_<name>_wrapper_inject`

```bash
agent_<name>_wrapper_inject() {
    # Read the user's argv as positional parameters.
    # Print the rewritten argv on stdout (NUL-terminated tokens).
    # Append KEY=VAL lines to "${RIOTBOX_INJECT_ENV_FILE}" for env hints
    # (e.g. CI=true) the wrapper should export to the agent.
    ...
}
```

This is the only function with non-trivial logic. It's called by
`container/agent-wrapper.sh` to decide:

- **What flags to inject** (claude: `--dangerously-skip-permissions`;
  opencode: `--auto`; pi: none — it has no approval prompts, and project
  trust comes from `settings.json`)
- **Where to inject them**
  - claude: at the root.
  - opencode: immediately after the `run` subcommand, or at the root only
    when argv carries no positional token at all. `--auto` is registered on
    `run` and on the default `[project]` command, not globally, so injecting
    it ahead of a subcommand stops that subcommand from being dispatched at all.
    - The rule keys on "is there a positional?" rather than on a list of
      subcommand names, because a list that fell behind upstream would inject
      in front of a subcommand it did not recognise.
    - The cost is that a bare positional gets nothing even when it is really
      the TUI's project path: `opencode /workspace` runs ask-first.
  - The position is per-CLI, which is exactly why this is a hook and not a
    constant.
- **When to set `CI=true`** (claude: when `-p`/`--prompt` is present;
  opencode: when `run` is present; pi: when `-p`/`--print` or the two-token
  `--mode json`/`--mode rpc` appears before `--`)

The contract is:

- Read the user's argv from `"$@"`.
- Write the rewritten argv to stdout as NUL-terminated tokens
  (`printf '%s\0' <token>`); the wrapper reads them with
  `mapfile -d ''`. NUL framing preserves multi-line argv tokens.
- For each env var the agent should see set, append a `KEY=VAL` line to
  the file pointed to by `${RIOTBOX_INJECT_ENV_FILE}` (the wrapper
  allocates a fresh tmpfile per call and exports the var before calling
  this function). The wrapper reads the file and exports each entry
  after the function returns.
- Stderr is reserved for user-facing diagnostics; nothing on stderr is
  parsed by the wrapper.

Two different failures live here, and they are loud in different ways.

A flag this function never emits is **quiet**. Nothing downstream can
observe that the agent is running without auto-approval, and the agent
does not treat it as an error: opencode's headless `run` answers each
request with `permission requested: <tool>; auto-rejecting` on stderr
and carries on, and the TUI simply starts in its normal ask-first mode.
That is the case the symptom table in `adding-an-agent.md` troubleshoots.

A flag the CLI no longer recognises is **loud but late**. opencode's
parser is strict, so an unknown flag exits 1 with usage: an upstream
rename does not degrade the session, it breaks it, when the
user tries to work. So the `Containerfile` asserts the flag at build
time — it requires OpenCode 2 (>= 2.0.0, which carries `--auto`)
*and* greps the installed binary's help for the flag at both sites the
wrapper injects into, `opencode run --help` and root `--help`. That
moves the failure from the user's session to the image build, where it
names what moved. Same reasoning as
`agent_<name>_context_mode_build_assert` below.

The same gate covers the
wired plugins: `container/opencode/smoke.sh` loads
Context Mode, git-ai and headroom into the real OpenCode 2 binary at build time
and fails the image build if any of them does not load.

For opencode the injected flag is not the only thing granting autonomy —
`agents/opencode/setup.sh` also forces `permission = "allow"` into the
merged config on every container start. `THREAT_MODEL.md` records how the
two divide the work and why neither replaces the other.

See `agents/claude/manifest.sh`, `agents/opencode/manifest.sh` and
`agents/pi/manifest.sh` for three complete implementations.

### `agent_<name>_container_setup`

```bash
agent_<name>_container_setup() {
    :   # no-op if nothing runtime-side to do
}
```

Called by `container/entrypoint.sh` on every container start. Use this for
agents that need runtime config placement (e.g. opencode's
`agents/opencode/setup.sh` writes `AGENTS.md` and `opencode.json`). For agents
whose config is fully baked at build time, this is a no-op.

Every agent with a system prompt file also calls one of the functions in
`scripts/lib/egress-prompt.sh` (which the entrypoint sources first) on the
file its agent reads, to add the section that tells the agent a proxy 403
is the egress allowlist and to ask the user
([egress.md](egress.md#telling-the-agent-about-denials)):

| Agent | Prompt file | Call |
|---|---|---|
| claude | `${RIOTBOX_MANAGED_POLICY_DIR:-/etc/claude-code}/CLAUDE.md` | `egress_prompt_apply` |
| pi | `~/.pi/agent/AGENTS.md` | `egress_prompt_apply_shared` |
| opencode | `~/.config/opencode/AGENTS.md` | `egress_prompt_apply_shared` |

Use `egress_prompt_apply` for a file that is fresh in each container: in
egress mode it writes the section naming the session, otherwise it strips
an old one. Use `egress_prompt_apply_shared` for a file every session of a
project shares (a persistent agent dir): it writes the same
session-agnostic section at every start and never strips it, so concurrent
sessions cannot take it from each other. Both only warn on failure. A new
agent that reads no prompt file at start gets only the proxy's 403 text,
which most clients do not show; say so in its manifest.

The claude and opencode implementations also run a session-start strip of stale
GitHub or GitLab MCP entries that earlier images wrote (`agents/<name>/forge-mcp.sh`,
issue #19). A new agent needs none: no image ever wired forge MCP servers for it.

If your agent has runtime setup, place its body in
`agents/<name>/setup.sh` and have `agent_<name>_container_setup` source
it and call its main function — that keeps long setup bodies out of the
manifest.

### `agent_<name>_host_sync`

```bash
agent_<name>_host_sync() {
    local state_dir="${2:?host_sync requires a state_dir argument}"
    "${_AGENT_<NAME>_DIR}/sync-settings.sh" \
        "${HOME}/.config/<name>" \
        "${state_dir}"
}
```

Called by `scripts/mount-projects.sh` on the host as
`agent_<name>_host_sync <session_dir> <state_dir>`. Should:

- Copy whatever the agent needs from `${HOME}` into its own subdirectory of
  `<state_dir>` (the session's `${XDG_DATA_HOME}/riotbox-state/<key>/`), for
  example `<state_dir>/<name>-config`.
- Print `-v` flags on stdout (one per line) that bind-mount those state-dir
  copies, or host files in place, into the container's filesystem. Print each
  with `mount_flag <host path> <container path> [options]`
  (`scripts/lib/mount-flag.sh`), and stop if it fails: launch.sh splits these
  lines into words, so a hand-made flag lets a path add engine options.
- Print notices on stderr if the host has no config to sync.
- Never mount a host file or directory read-write. Agents run commands named in
  their own files, credential files included: Pi runs an API key that starts
  with `!`, and opencode takes config from a server that a credential names.
  Mount a copy, and take back only what
  [`host_sync_back`](#agent_name_host_sync_back) has checked. The one exception
  is Claude's `.credentials.json`; `tests/agents.venom.yml` enforces this.
- Empty stdout is allowed (means "nothing to mount").
- Exit non-zero to abort the launch; `setup_projects` stops at the first
  failing `host_sync`.
- **Never write into, or mount anything from inside, `<session_dir>`.** It is
  mounted read-write at `~/.claude`, so the container can swap anything nested
  in it for a symlink to any host directory before the next launch, and podman
  would mount the link's target. The container cannot reach `<state_dir>`
  itself, only the subdirectories that are mounted. The one exception is
  Claude, whose whole tree *is* the session dir; its `host_sync` ignores
  `<state_dir>`. `tests/agents.venom.yml` enforces both rules for every
  registered agent.

It runs for **every agent that `RIOTBOX_HOST_CONFIG` names**, whichever
`--agent` was selected, so whatever it mounts reaches every agent in that
container. For the others it does not run at all, and
[`home_dirs`](#agent_name_home_dirs) says what they get instead. Every
mapped agent's `host_sync` runs while `setup_projects` holds an exclusive per-project
lock (`<state_dir>/.sync.lock`), so two launches of one project never sync at
once; a running session of that project can still change a mounted copy at
any moment.

So never write into a mounted directory in place. Create each mount source with
`ensure_real_dir` from `scripts/lib/session-state.sh` (sync scripts are
executed, not sourced, so they source it from their own path, as
`agents/opencode/sync-settings.sh` and `agents/pi/sync-settings.sh` do); it
replaces a symlink or file with a real directory instead of following it.

Then build the copy in a fresh `mktemp -d "<state_dir>/.sync.XXXXXX"` dir —
the state dir's top level is never mounted, and it is on the same filesystem —
and install each top-level entry with `rm -rf` of the old one followed by
`mv -T`. Install entries inside the mount source, never the mount source
itself: a bind mount holds the directory's inode, not its path, so replacing
the directory leaves every running session of the project holding a deleted,
empty one.

The rename never follows anything at the destination. A staged file silently replaces a
file or link there; a staged directory silently replaces an empty directory and
fails on anything else — a link, a file or a non-empty directory re-planted
after the `rm -rf`. Treat that failure as `changed during sync`, say so on
stderr and exit 1.

A single file at the state dir's top level, as in
the aider example in [adding-an-agent.md](adding-an-agent.md), can be copied
directly: the container cannot reach that level to plant a link there. An agent that keeps its own state beside its
config, as Pi does, renames only an allowlist of entries; opencode renames
every entry except those its sessions write at runtime. See each script's
header. Claude's sync applies the same staging to the
session dir, using a `.claude-sync.*` dir in `riotbox/` (see
`agents/claude/sync-settings.sh`).

If the agent has no host config story (e.g. it reads everything from env
vars and never persists state), make this a no-op:

```bash
agent_<name>_host_sync() {
    :
}
```

### `agent_<name>_host_sync_back`

Optional. `libexec/launch.sh` calls `agent_<name>_host_sync_back <state_root>`
for every mapped agent that defines it when a launch ends, also when it was cut short.
It takes back what a session renewed of the sign-ins that `host_sync` handed
out. All of it was written by an untrusted container, so take single values
that can only be a token, never an entry or a file (`internal/piauth` does this
for Pi). A session can outlive its launch, so `host_sync` must do the same
before it overwrites a copy. A failure is reported and changes nothing else.

### `agent_<name>_home_dirs`

Print one `<name> <container path>` line for each directory the agent keeps its
own files in: the same container paths that `host_sync` mounts directories at.
When `RIOTBOX_HOST_CONFIG` does not name the agent, `_add_agent_homes`
(`scripts/mount-projects.sh`) mounts an empty `<state_dir>/local/<name>` at each,
kept between launches. `<name>` must be unique among all agents, and must be the
name of the directory in `<state_dir>` that `host_sync` mounts at that path (Claude's
is the session directory instead): with `RIOTBOX_HOST_CONFIG` unset, a launch looks
there for data of earlier sessions to name in its notice. Print nothing
if the agent has no such directory.

They are separate directories because those that `host_sync` fills keep the
host's data, and because sessions of one project with different settings may run
at once. So never mount a `host_sync` directory for an agent that is not mapped.

### `agent_<name>_host_paths`

Print the absolute host paths that `host_sync` reads, one per line, sign-in
files first. With `RIOTBOX_HOST_CONFIG` unset, a launch names those that exist,
for the agent it runs (`libexec/host-config-notice.sh`).

### `agent_<name>_env_vars`

```bash
agent_<name>_env_vars() {
    cat <<'EOF'
PROVIDER_KEY_VAR
ANOTHER_VAR
EOF
}
```

Print the env var **names** this agent reads — one per line, no values.
The launcher (`libexec/passthrough-vars.sh`) sources the
registry, calls this verb on every agent that `RIOTBOX_HOST_CONFIG` names, dedupes the union
with `sort -u`, and emits `-e <NAME>` for each name whose value is set
on the host. Adding a new provider key for an agent is a one-line edit
to its manifest — no central list to maintain. The union reaches every
session that shares the agent's host config, whatever `--agent` says, so a key added for one agent is
readable by all of them; that is why `agents/pi/manifest.sh` lists only opencode's
eight keys and leaves Pi's other providers to
`RIOTBOX_PASSTHROUGH_EXTRA_VARS`.

Constraints:

- Names only. No `=value` pairs. The container runtime copies the value
  from the caller's environment, which keeps secrets out of process argv.
- One per line. Env var names cannot contain whitespace or NULs, so
  newline framing is unambiguous and round-trips through `mapfile -t`.
- Return at least one name (the contract test asserts it). An agent
  that genuinely reads no env vars is rare; if you have one, put a
  single innocuous routing var there or revisit the design.
- Excluded by policy: AWS access keys (`AWS_ACCESS_KEY_ID` etc.) and
  `SSH_AUTH_SOCK`. See `THREAT_MODEL.md`. Use credential-file mounts
  (`RIOTBOX_CREDFILE_VARS`) for AWS instead.

Users can still override the registry-derived default with
`RIOTBOX_PASSTHROUGH_VARS` (whitespace-separated) for power-user setups
that want a curated list, or add to it without restating the base via
`RIOTBOX_PASSTHROUGH_EXTRA_VARS` (same syntax, appended after the base).

## Optional verbs: headroom

Beyond the required functions, a manifest may implement optional
verbs. Every caller probes with `declare -F agent_<name>_<verb>`; absence is
never an error.

### `agent_<name>_headroom_argv`

Emits (NUL-terminated, like the other argv verbs) the command line the
wrapper execs instead of the real binary when `RIOTBOX_HEADROOM=1`. The
wrapper exports `RIOTBOX_HEADROOM_ACTIVE=1` first, so when the emitted
command eventually re-invokes the agent by name, the shim's second pass
takes the normal inject-and-exec path.

The one rule above all others: **headroom must write nothing into the CWD**,
which in a session is the caller's bind-mounted project. That rules out
emitting `headroom wrap <tool>` directly for every tool checked so far:
`wrap claude --memory` creates `.headroom/` there, `wrap claude
--project-settings` (the default through 0.40.0) writes
`.claude/settings.local.json`, lock, marker and owner files and a
`SessionStart` hook there, and `wrap opencode --memory` appends to
`AGENTS.md` (headroom 0.46.0). So the verb emits an executable helper
co-located in your agent's directory, followed by the caller args verbatim:

```bash
agent_<name>_headroom_argv() {
	printf '%s\0' "${_AGENT_<NAME>_DIR}/headroom-exec.sh"
	local arg
	for arg in "$@"; do
		printf '%s\0' "${arg}"
	done
}
```

The helper owns whatever routing the tool needs and MUST:

- ensure the proxy with `headroom_proxy_ensure <agent-type> <plan-fn>`
  from `agents/lib/headroom-proxy.sh`:
  - `<plan-fn> <port>` sets `HEADROOM_PROXY_ARGS` and exports the routing env
    the agent needs with a proxy on that port.
  - Under a start lock (`proxy.lock` in the container-local
    `/tmp/riotbox-headroom-<uid>/`; `RIOTBOX_HEADROOM_RUN_DIR` overrides it,
    for tests only), the library scans up to 100 ports from `HEADROOM_PORT`.
  - It reuses a port only when `/livez` answers as a healthy headroom proxy
    AND `proxy.<port>` there records the same launch config (the arguments and
    the env that decides the upstream) for a process still alive with the same
    start time.
  - The proxy fixes its upstream when it starts, so a proxy started for another
    provider must not be shared.
  - The records are container-local because `~/.headroom` is the state-dir
    mount, shared by every concurrent container of the project, each with its
    own network and PID namespace.
  - Otherwise it starts `headroom proxy --memory --no-learn` on the first free
    port, logs to `~/.headroom/logs/proxy.log`, waits for `/livez` until a
    deadline (`RIOTBOX_HEADROOM_PROXY_TIMEOUT` seconds), writes the record and
    releases the lock.
  - The port actually used is in `HEADROOM_PROXY_PORT`.
  - The wrapper has already exported `HEADROOM_MEMORY_DB_PATH=~/.headroom/memory.db`,
    which keeps the proxy's memory out of the CWD; do not override it.
  - `--no-learn` is not optional: the traffic learner writes into the project
    and cannot be pointed elsewhere (the library's header has the evidence),
- apply agent-specific routing only AFTER the proxy answers,
- degrade to unwrapped on any failure — warn on stderr, leave config
  untouched, `exec <real-binary-name> "$@"`,
- end by exec'ing something that reaches `<real-binary-name>`, so the shim's
  guarded second pass applies the agent's normal injection rules. That may
  be the binary directly (claude), or `headroom wrap <tool> --no-proxy` when
  that subcommand provably writes nothing into the CWD with the flags passed
  (opencode, without `--memory`),
- be verified by a sandboxed run with the pinned headroom and a stub agent
  that leaves the project byte-identical.

`agents/claude/headroom-exec.sh` sets the routing env itself and documents
what it keeps from and drops relative to `wrap claude`;
`agents/opencode/headroom-exec.sh` delegates routing to
`wrap opencode --no-proxy`.

Agents without the verb run unwrapped under `RIOTBOX_HEADROOM=1`, with a
warning on stderr.

Contract coverage lives in `tests/agents.venom.yml` ("Headroom optional
verb" cases), `tests/headroom.venom.yml` (wrapper gate, guard, fallbacks,
and the untouched-project run), `tests/headroom-claude.venom.yml` and
`tests/headroom-opencode.venom.yml` (helper behavior).

## Optional verbs: Context Mode

Three optional verbs carry [Context Mode](../usage/context-compression.md#context-mode-opt-in)
support for an agent. Two run per session; the third runs at image build
time. Claude implements two of them, opencode and Pi all three:

| Verb | When | Contract |
|------|------|----------|
| `context_mode_wire` | session start | Write this agent's wiring. All-or-nothing: return 0 only when every artifact landed. Omit it when the agent's support arrives some other way. |
| `context_mode_strip` | session start | Remove any wiring this agent could be carrying — from `context_mode_wire`, or from an older release that wrote some. Idempotent, always returns 0. |
| `context_mode_build_assert "$tree_root"` | image build | Assert the upstream contract this agent's support depends on. Non-zero fails the build. |

None of them says where Context Mode keeps its stores. context-mode 2.x keeps
every store under `~/.context-mode` whichever agent runs it, so there is
nothing per agent to pin. The 1.x verbs that did (`context_mode_store_dir`,
`context_mode_data_dir`, `context_mode_platform`) are gone, and no session
exports the variables they fed.

Every caller probes with `declare -F agent_<name>_<verb>` before calling —
`container/context-mode-setup.sh` at session start, `scripts/preflight.sh`
for the `riotbox doctor` check, and the Context Mode layer in the
`Containerfile` for the build guard. An agent that implements none of them
is not an error: the session warns naming the agent, strips any wiring an
earlier session left in the same session directory, and runs with the
feature off.

**`context_mode_build_assert` is the verb that answers "does this agent have
Context Mode support at all."** An agent whose support rests on an upstream
contract declares that contract here, and an agent that never reaches Context
Mode has none. It is what `container/context-mode-setup.sh` probes before
anything else, and what `scripts/preflight.sh` reports on. It is deliberately
not `context_mode_wire`: Claude Code reaches Context Mode through a plugin the
image stages and `container/plugin-setup.sh` registers, so it has no wire
verb, and a probe on `wire` would read the best-supported agent as
unsupported.

**Implementing `context_mode_wire` obliges the agent to implement
`context_mode_build_assert` and `context_mode_strip` as well.** The
orchestrator gives up before wiring an agent it counts as unsupported,
so a `wire` without `build_assert` never runs; and every give-up path —
including the ones inside `wire` itself — calls the stripper, so a `wire`
without `strip` leaves wiring behind that nothing removes, for the life of a
session directory that outlives the image that wrote it.

The reverse does not hold. **`context_mode_strip` outlives the wiring it
undoes**, and Claude is the worked example: it has `strip` and
`build_assert`, and no `wire`. Session directories outlive images, one wired
by an older release still holds that release's hook stanzas, and
`settings.json` is never synced from the host — so the stripper is the only
thing that converges a reused directory on one form of wiring. Delete a
`wire` verb; keep its `strip` for as long as a session directory might still
carry what it wrote.

Put the bodies in `agents/<name>/context-mode.sh` and have `manifest.sh`
source it:

```bash
# Context Mode verbs (optional contract — see docs/dev/agent-contract.md).
# shellcheck source=./context-mode.sh
source "${_AGENT_<NAME>_DIR}/context-mode.sh"
```

That keeps the upstream constants, whatever depends on them, and the build
guard that asserts them in one file. `agents/claude/context-mode.sh` (no
wiring — a build assert, and a stripper for what an older release wrote),
`agents/opencode/context-mode.sh` (one generated plugin file) and
`agents/pi/context-mode.sh` (one entry in a RiotBox-owned `packages` list)
are the three worked examples, and they are deliberately different shapes —
the registry contract is about the lifecycle, not about what wiring looks
like.

### `agent_<name>_context_mode_wire`

Implement this only when riotbox has to author something for the agent to
reach Context Mode. Claude Code does not: the image stages upstream's
package, which carries its Claude Code plugin manifest, and
`container/plugin-setup.sh` registers it against the session, so there is nothing left for a wire verb to write and the verb was
removed. opencode still needs one, because its support is a plugin file in
the session config directory that only riotbox can put there. So does Pi: its
support is an entry in `settings.json` `packages`, a list `agents/pi/setup.sh`
rewrites on every container start (before `context_mode_setup` runs), so the
wire verb appends the entry and the strip verb removes it.

Write whatever form of wiring this agent needs, and return 0 **only** when
every artifact landed. On any failure: warn on stderr, leave nothing behind
— calling the agent's own `context_mode_strip` on the way out is the
straightforward way to guarantee that — and return non-zero.

The status is not advisory. `container/context-mode-setup.sh` reads it to
decide whether the session may claim the feature ran, so a give-up that
returned 0 would hand a session running with Context Mode off an exit
report saying it was wired — a false claim in the one place the user
actually looks. A half-wired session is worse than an unwired one for the
same reason on both agents: partial wiring changes the agent's behaviour
while delivering none of the feature.

**An agent with no wire verb still has to earn that claim.** `_CONTEXT_MODE_WIRED`
is not set unconditionally for want of a verb to ask. For Claude,
`context_mode_setup` calls `context_mode_plugin_installed`, which reads
`~/.claude/plugins/installed_plugins.json` and `settings.json` and answers yes
only for a registered entry whose `installPath` is on disk and which
`settings.json` has not explicitly disabled. A no warns on stderr and leaves the
flag unset, so the exit report and the ledger record stay silent rather than
claiming a run that never happened.

That probe deliberately asks what the
*session* has rather than what RiotBox staged: a `context-mode` the user
installed on the host is copied in and registered by the ordinary host-plugin
path, and it counts. An agent adding support that arrives from outside riotbox
owes the same kind of evidence — the rule is "prove the feature is live", and
`wire`'s return status is only how an agent that authors its wiring proves it.

Two further rules, both learned the hard way:

- **Parse, build and format everything before writing anything**, so a
  failure that can be seen at all is seen while the session config is still
  untouched.
- **Never overwrite something riotbox did not write.** Config in the
  session directory is the user's, hand-edited, and not regenerated from
  the host. Identify riotbox's own output before replacing it — opencode
  does so by a generated marker on the shim's first line, and Claude's
  stripper still does it by the shim path inside a hook command — and refuse
  the write otherwise, so the session degrades to the feature being off
  rather than destroying a file the user cannot get back.

### `agent_<name>_context_mode_strip`

Remove everything riotbox could have put in this session directory for this
agent, and nothing else. That is a wider set than the current
`context_mode_wire` writes: it includes wiring an *older release* wrote, so
the verb outlives the wiring it undoes and Claude keeps a stripper with no
wire verb at all. It runs for every registered agent on every session start,
including sessions that never had Context Mode and sessions wired by an
older image, so:

- **It is idempotent and always returns 0.** A failure to clean is a
  warning on stderr, not a non-zero status; nothing upstream of it has a
  better answer than carrying on.
- **It is silent when there was nothing to remove.** The common case is a
  session that never had the feature, and it must not be told about a
  cleanup that did not happen. Report on stderr only what was actually
  removed.
- **It under-removes rather than over-removes.** Touch only what can be
  positively identified as riotbox's own; leave anything else — a
  user-written hook that merely mentions `context-mode`, a user's own file
  at the shim path — exactly as found. For a hook command that means two
  things:
  - The shim path has to appear as a whole whitespace-delimited token
  once quote characters are stripped, so a user's `<shim>-wrapper` beside
  ours is theirs and stays.
  - The verdict is per hook entry, not per
  stanza: Claude Code groups hooks under a shared matcher, so a hook the
  user added under the same matcher as ours survives, and the stanza around
  it goes only once pruning has emptied it.

This verb is what keeps a session directory from outliving the image that
wired it while still holding wiring that points at a binary that is gone.
It is also what makes "at most one agent's wiring exists in a session
directory at a time" enforceable: switching `--agent` strips the other
agent's wiring through this verb.

### `agent_<name>_context_mode_build_assert`

```bash
agent_<name>_context_mode_build_assert() {
    local root="${1:?upstream tree root required}"
    ...
}
```

Called once for every registered agent that implements it, by the Context
Mode layer in the `Containerfile`, with the staged `context-mode` package as
`$1` — the one tree the CLI shim, the opencode shim, the Pi `packages` entry
and the Claude Code registration all point at. An agent whose artifact is
staged separately owes a call against that artifact too: asserting one copy
and calling another covered rests the guarantee on two pins naming the same
release, which no build layer can see.

Assert every upstream contract this agent's wiring silently depends on —
a file the wiring re-exports, a symbol it names, a config key it reproduces
— and on any mismatch print a diagnostic that names the *consequence* (not
just the mismatch) on stderr and return non-zero.

The point is where the failure lands. Without the guard, an upstream rename
between pinned versions surfaces as a user session that quietly runs with
the feature broken; with it, the image build fails and names what moved.
Guards live in the same file as the constants they check, because a guard
that lives apart from what it guards stops guarding it the first time
either one moves.

Contract coverage lives in `tests/context-mode.venom.yml` (the Claude
path, plus the strip-every-other-agent rule),
`tests/context-mode-opencode.venom.yml` (the opencode path, including the
foreign-file refusal),
`tests/context-mode-pi.venom.yml` (the Pi path, including the strip that
leaves user entries merely containing `context-mode`), and
`tests/doctor-context-mode.venom.yml` (the preflight check for an agent
with no support).

## Optional verbs: git-ai

One optional verb carries [git-ai](../usage/authorship.md#ai-authorship-attribution-git-ai)
cleanup for an agent — there is no `wire` verb, and that absence is deliberate rather
than a gap.

| Verb | When | Contract |
|------|------|----------|
| `git_ai_strip` | session start | Remove wiring this project's binary owns, deciding on the entry's shape and under-removing. Idempotent, always returns 0. |

**RiotBox does not write git-ai's wiring — upstream's `install-hooks` does.**
`container/git-ai-setup.sh` calls it once per session and lets it write the Claude
hook stanzas, the opencode plugin, the Pi extension, and the `~/.gitconfig` Trace2
target. RiotBox does not hand-author any of those shapes, for the same reason
`agent_<name>_context_mode_wire` is missing on Claude Code: upstream's own docs
have already drifted from what its binary installs once — the documented Claude
matcher is `Write|Edit|MultiEdit`, the matcher v1.7.4 actually writes is `"*"` — so
a hand-maintained stanza in this repo would be one more place that drift could go
unnoticed. Letting upstream own the shape keeps RiotBox out of it.

What upstream
cannot do is clean up a session directory that outlives the image: a session wired
by an on-run and reopened with `RIOTBOX_GIT_AI=0` would otherwise keep firing hooks
at a binary whose config this session stopped maintaining. That gap is what
`git_ai_strip` exists to close, and it is the only thing this verb set owns.

**An agent with no git-ai verbs simply gets no cleanup, which is safe.** Nothing
calls `install-hooks` on behalf of an agent riotbox does not register, so an agent
missing from `AGENT_REGISTRY` never gets wiring in the first place and has nothing
for a stripper to remove.

Put the body in `agents/<name>/git-ai.sh` and have `manifest.sh` source it, the
same layout as the Context Mode verb set.

### `agent_<name>_git_ai_strip`

Remove only what this project's own git-ai binary could have written, deciding on
the entry's **shape** — never a key name — and under-removing rather than
over-removing, the same rule `agent_<name>_context_mode_strip` follows. It is
idempotent, silent when there is nothing to remove, and always returns 0: a failure to clean is a warning on stderr, not a non-zero status,
because nothing upstream of it has a better answer than carrying on.

The three shipped agents decide ownership by different means, because the wiring
upstream writes for each one has a different shape:

- **`agents/claude/git-ai.sh`** matches the binary as a **whole
  whitespace-delimited token** inside a hook's `command`, after stripping quote
  characters — not a substring match.
  - A `contains($bin)` test was tried first and over-removed: the binary's path
    is a prefix of any sibling script a user might keep beside it, so a hook
    naming `<bin>-wrapper` read as ours and was deleted. Token comparison leaves
    that hook alone.
  - The verdict is per hook **entry**, not per stanza — Claude Code groups hooks
    under a shared matcher, so a hook the user added under the same matcher as
    ours survives, and the stanza around it is removed only once pruning has
    emptied it of every entry.
- **`agents/opencode/git-ai.sh`** is content-gated, not path-gated.
  - Upstream regenerates `~/.config/opencode/plugins/git-ai.ts` on every session.
    The binary's absolute path is baked into the file at install time, so path
    alone cannot identify a stale copy left by an older image.
  - So the strip instead requires upstream's own banner, `git-ai plugin for OpenCode`,
    to appear as a **block-comment line within the first 10 lines** of the file.
  - A free-substring match was tried first and deleted a user's own plugin whose
    comment read `// replaces the git-ai plugin for OpenCode`: the phrase appears,
    but not as a block-comment line at the position upstream's generator actually
    writes it.
  - The tighter gate leaves that file alone and only takes the file whose shape
    matches what a real `git-ai install-hooks` run produces.
- **`agents/pi/git-ai.sh`** is content-gated too, but upstream's Pi template
  (v1.7.5 to v1.7.8) carries no banner.
  - It removes `~/.pi/agent/extensions/git-ai.ts` only when the file's first 12
    lines hold **both** of two template lines exactly as upstream writes them:
    the comment `// Optional user-owned override file. Managed installer never writes it.`
    as a whole line, and a line starting `const GIT_AI_BIN = '`.
  - Anything lacking either is left in place with a NOTE on stderr.
  - Because `install-hooks` runs after `host_sync`, it also replaces any host copy
    the sync brought in, whose baked binary path is a host path.

## Optional verbs: egress

### `agent_<name>_egress_hosts`

```bash
agent_<name>_egress_hosts() {
    cat <<'EOF'
api.provider.example
models.example.dev
EOF
}
```

Print the hosts this agent must reach when `RIOTBOX_EGRESS=1` confines the
session to an allowlist, one `egress.conf` entry per line: `host`,
`host:port` or `*.domain` (see [egress.md](egress.md)). `egress_start` in
`libexec/egress-lib.sh` calls it once per launch, on the host, for the
**active** agent only. Unlike `env_vars`, lists are not unioned across agents,
so a session allows only its own agent's hosts.

The verb is optional for the contract but not for egress mode: a launch with
`RIOTBOX_EGRESS=1` stops when the active agent lacks it, because a proxy that
blocks the agent's API is useless. `riotbox-core` validates every line and
refuses the launch on a bad one. `tests/egress-manifests.venom.yml` requires
every registered agent to declare a non-empty, well-formed list.

List only what the agent needs to start or answer (its API, its login
and token-refresh hosts, a catalogue it fetches at start), with a comment per
host above the function. Optional provider routes (Vertex, Bedrock) belong in
the user's `egress.conf`. The package registries are the built-in
`@registries` group and need no listing. The hosts this verb prints are the
session's `@agent` group: in strict mode they are allowed only where a conf
file or `riotbox egress allow` names `@agent` (or the hosts), and the launch
warns when they are left out.
