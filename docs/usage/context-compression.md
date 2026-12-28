# Context compression and code intelligence

For someone enabling Headroom, Context Mode or CodeGraph to cut token use.

Back to the [usage guide](README.md) · [project README](../../README.md)

## Headroom context compression (opt-in)

[Headroom](https://github.com/headroomlabs-ai/headroom) compresses tool outputs,
logs, and conversation history before they reach the model — typically a
60–95% token reduction. RiotBox ships it in the image (pinned version,
telemetry permanently off) and activates it per session:

```bash
RIOTBOX_HEADROOM=1 riotbox run "fix the failing tests"
# or persist it:
echo ': "${RIOTBOX_HEADROOM:=1}"' >> ~/.config/riotbox/config
```

On a slow machine the proxy may need longer than the default 120 seconds to become ready; set `RIOTBOX_HEADROOM_PROXY_TIMEOUT` to the number of seconds to wait.

What changes when enabled:

- The agent launches through a localhost-only compression proxy inside the
  container. Nothing is exposed outside the container.
- Cross-session memory is on. Memory and the rest of headroom's state
  persist per project set in the session's state directory
  (`~/.local/share/riotbox-state/<session>/headroom`) and are shared by all
  agents of that project set. RiotBox sets `HEADROOM_MEMORY_DB_PATH` because
  headroom would otherwise keep its memory in `.headroom/` in the working
  directory.
- Headroom writes nothing into your project. RiotBox starts `headroom proxy`
  itself and points the agent at it, instead of using `headroom wrap`,
  because `wrap claude` can write `.headroom/`, `.claude/settings.local.json`
  and lock, marker and hook entries into the working directory.
- Failure learning (headroom's `--learn`) is off. It writes what it learns
  into the project (`CLAUDE.local.md` for Claude, `AGENTS.md` for opencode),
  and headroom has no setting to send it anywhere else.
- Model inference is fully offline — the compression models are baked into
  the image at build time.
- Wired for `--agent=claude` and `--agent=opencode`. Other agents, including
  `--agent=pi` (headroom has no Pi support), print a warning and run
  uncompressed.
- For Claude, RiotBox:
  - exports `ANTHROPIC_BASE_URL` (or, on Vertex or Azure AI Foundry,
    `ANTHROPIC_VERTEX_BASE_URL` / `ANTHROPIC_FOUNDRY_BASE_URL`) for the launch;
  - keeps on-demand tool loading on with `ENABLE_TOOL_SEARCH=true` unless you
    set it;
  - registers headroom's MCP retrieve tool at user scope in the session's
    `~/.claude.json`;
  - passes the same two values as `--settings` for background sessions
    (`/bg`, `claude --bg`), because Claude Code's daemon often runs those in a
    worker that does not inherit the launch's environment;
  - merges the routing into your own `--settings` `env` when you pass one (your
    keys win) and hands claude the result as a private file in the container's
    `/tmp`, so the settings' secrets stay out of the process list;
  - if it cannot read that file or JSON, gives claude the settings unchanged and
    prints a notice that background sessions of that launch reach the API
    directly;
  - leaves a value your user, project or local `settings.json` sets in `env` to
    that file, as it was before. With `ANTHROPIC_BASE_URL` there, for example,
    the launch goes to your gateway rather than through headroom.
- For opencode, RiotBox starts the proxy and then hands off to
  `headroom wrap opencode --no-proxy`, which routes the providers through it
  via `OPENCODE_CONFIG_CONTENT` and writes nothing into the project.
- If the proxy does not start, RiotBox warns and runs the agent uncompressed.
  If something other than headroom already listens on the proxy port
  (`HEADROOM_PORT`, default 8787 — `wrangler dev` uses it too), RiotBox
  leaves it alone and starts the proxy on the next free port.
- If the proxy dies mid-session, the agent gets connection errors until you
  relaunch it.
- Each container tracks the proxies it started in its own `/tmp`. If you
  share the host's `/tmp` between containers (for example with
  `RIOTBOX_EXTRA_ARGS`), they stop recognising their own proxies and each
  launch may start another one.
- If you set a provider `baseURL` yourself in `opencode.json(c)`, headroom
  routes that provider through the proxy anyway and riotbox prints a notice
  naming it. Your endpoint still receives the traffic — the proxy forwards
  upstream — but the request goes through the proxy first.
- Nested agent invocations inside a wrapped session (e.g. the agent's own
  shell running `claude`) intentionally run uncompressed.

Headroom keeps reversible copies of compressed content (originals the model
can retrieve on demand) in that state directory — treat it with the same
sensitivity as your `.claude` session transcripts. `riotbox session-remove`
deletes both together.

The toggle accepts only the literal `1` — anything else disables the feature
(`riotbox doctor` flags unrecognized values). If a session misbehaves under
compression, drop the variable and rerun — default behavior is untouched
when `RIOTBOX_HEADROOM` is unset.

### Headroom leftovers from older releases

Older releases let headroom write into a single-project checkout (in overlay
mode, into the overlay). Nothing current writes these; remove what you find:

- `.headroom/`, headroom's memory. The first headroom launch of each session
  prints, once, the commands to delete it, to copy it into the state
  directory (after exiting every session), or, if it was committed, to
  untrack it and add it to `.gitignore`. RiotBox never moves or deletes it
  itself, and `overlay-accept` never copies one from the overlay into the
  project.
- `.claude/settings.local.json` entries from `headroom wrap claude`: a
  `SessionStart` hook whose command mentions `headroom-wrap-selfheal` (it
  runs `/home/llm/.local/bin/headroom wrap selfheal`, so a `claude` run on the
  host in that project tries to run it at startup), and, after a session was
  killed, `env.ANTHROPIC_BASE_URL` pointing at `127.0.0.1` and
  `env.ENABLE_TOOL_SEARCH`. Delete those entries, or the whole file if it
  holds nothing else.
- `.claude/.headroom_wrap_settings.lock`, `.claude/.headroom_wrap_marker.json`
  and `.claude/.headroom_wrap_owners.json`: delete them.
- A headroom block (between headroom's marker comments) in `CLAUDE.local.md`
  or `AGENTS.md`, written by failure learning: delete the block, or the file
  if headroom created it.

## Context Mode (opt-in)

[Context Mode](https://github.com/mksglu/context-mode) keeps large tool output out
of the model's context window. Two layers do the work. **Interception** catches
the calls that produce large output — `Bash`, `Read`, `Grep`, `WebFetch`,
`Agent`, and every external MCP tool — before their bytes reach the transcript,
and parks the raw output in a local SQLite FTS5 store the agent searches on
demand instead of re-reading. **Continuity** records what the session did into a
second, per-project store, which is replayed into the next session and after each
compact. RiotBox ships it in the image (pinned version, no telemetry) and wires it
per session:

```bash
RIOTBOX_CONTEXT_MODE=1 riotbox run "fix the failing tests"
# or persist it:
echo ': "${RIOTBOX_CONTEXT_MODE:=1}"' >> ~/.config/riotbox/config
```

**All three agents are supported, and the paths have little in common.**
Upstream reaches Claude Code through hooks and an MCP server, opencode
through a TypeScript plugin that runs inside the agent process, and Pi through
a Pi package whose extension runs inside Pi and bridges to the MCP server;
there is no shared shape to abstract over.

On Claude the image stages upstream's own marketplace plugin and the session registers it — riotbox
writes no Claude wiring at all. On opencode riotbox generates a plugin file,
from `agents/opencode/context-mode.sh`. On Pi riotbox adds the installed
`context-mode` package to `settings.json` `packages`, from
`agents/pi/context-mode.sh`. `container/context-mode-setup.sh` drives the
per-session part without naming any agent — see
[`docs/dev/agent-contract.md`](../dev/agent-contract.md#optional-verbs-context-mode)
for the contract. An agent with no support runs with the feature off after a
warning naming it.

| | `--agent=claude` | `--agent=opencode` | `--agent=pi` |
|---|---|---|---|
| Where the support comes from | upstream's npm package, which carries its Claude Code plugin manifest, staged in the image at a pinned version and registered against the session in place | one generated plugin file, `~/.config/opencode/plugins/riotbox-context-mode.js` | upstream's Pi package: the installed `context-mode` package root, listed in `~/.pi/agent/settings.json` `packages` |
| Where the code runs | a short-lived hook process per matched tool call, plus an MCP child process | in-process, inside opencode's own embedded bun | in-process, inside Pi |
| How the `ctx_*` tools arrive | over MCP, named `mcp__plugin_context-mode_context-mode__ctx_*` | nine native opencode tools the plugin registers directly — no MCP server at all | native Pi tools the extension registers in-process on the first prompt |
| Where interception happens | a `PreToolUse` matcher in the plugin's `hooks/claude-code.json` | `tool.execute.before`, enforced in-process | Pi's `tool_call` event, enforced in-process |
| Slash commands | `/context-mode:*`, one per bundled skill | none — opencode has no equivalent surface | `/ctx-stats` and `/ctx-doctor` |
| Store | `~/.context-mode` | `~/.context-mode` | `~/.context-mode` |

What changes when enabled:

- `WebFetch` is redirected to Context Mode's own fetch tools, which store the
  response and return a summary. Large `Bash` output gets a routing suggestion
  rather than a hard redirect, so savings there depend on the model taking it.
- **`WebSearch` is not intercepted on Claude Code.**
  - At the pinned version it appears in no alternative of the `PreToolUse`
    matcher in the plugin's `hooks/hooks.json`.
  - A `PreToolUse` hook only runs for the tools its matcher names, so search
    results still land in the transcript in full.
- **opencode has no matcher at all:** routing is decided in-process inside
  `tool.execute.before`.
- On both agents the intercepted set is upstream's decision.
  - On Claude a change to it fails the image build. The staged `hooks.json` is
    compared against `container/context-mode-hooks-expected.json`, so a bump
    that drops a tool has to be looked at rather than discovered in a session.
  - On opencode there is no such check. A version bump can change what routes
    without riotbox noticing until a session does.
- **On Claude Code you get `/context-mode:*` slash commands and Context Mode's
  bundled skills.**
  - Both come from the plugin and neither is in the npm package, so a riotbox
    session used to have the hooks and the MCP tools and nothing else.
  - There is no `commands/` directory upstream. The commands *are* the eight
    skills under `skills/`, which `.claude-plugin/plugin.json` declares with
    `"skills": "./skills/"`.
  - `/context-mode:ctx-stats`, `/context-mode:ctx-search`,
    `/context-mode:ctx-doctor` and the rest surface the same operations as the
    `ctx_*` MCP tools without having to ask the model to call one. Type `/` in a
    Claude session to list them.
  - opencode has no equivalent: its `ctx_*` tools are registered in-process and
    there is no skill or command surface to attach.
- **`/context-mode:ctx-upgrade`, `context-mode upgrade` and the `ctx_upgrade`
  tool do not work inside riotbox, by design.**
  - The slash command is listed with the rest because the plugin ships it; it
    simply cannot do its job here.
  - `context-mode upgrade` reinstalls from the npm registry, and `ctx_upgrade`
    points at the agent's own plugin update command. The plugin is pinned to the
    image at a version the build asserted its contracts against.
  - `RIOTBOX_NETWORK=none` forbids the fetch outright, and the staged tree
    carries an interpreter rewrite a fresh install would undo.
  - The version is a property of the image, so moving it is a maintainer change
    plus a `riotbox rebuild`, not something a session can do. The recipe is in
    the `Containerfile`, in the Context Mode block above the
    `CONTEXT_MODE_VERSION` ARG.
- The store is one SQLite database per project under `~/.context-mode`, the same
  for every agent. It holds verbatim tool output — treat it with the same
  sensitivity as your session transcripts. It is kept per session, in
  `~/.local/share/riotbox-state/<session>/context-mode/`, so it survives the
  container, is shared by every agent and every concurrent run of the session,
  and `riotbox session-reset` deletes it with the rest of the session.
  A `CONTEXT_MODE_DATA_DIR` passed into the container is unset at startup, so
  it cannot move the store off that mount.
- **Stores written by context-mode 1.x are no longer read.** They lived under
  `~/.claude/context-mode`, `~/.pi/agent/context-mode` and
  `~/.local/share/opencode/context-mode` in the container — on the host,
  `~/.local/share/riotbox/<session>/context-mode/` and
  `~/.local/share/riotbox-state/<session>/{pi-agent,opencode-data}/context-mode/`.
  2.x does not import them, and RiotBox leaves them in place: an enabled session
  prints one `[context-mode] NOTE:` line naming each one it finds. Delete them
  when you no longer need them.
- **The session prints what it kept out when it exits**, the same way
  `RIOTBOX_HEADROOM=1` prints its token summary:

  ```text
  ── context-mode ─────────────────────────────────────
   this run 279 KB kept out · 4.0 KB re-read via ctx_search · 10 tool calls recorded
   store total 427 KB kept out
   store: /home/llm/.context-mode (this project set)
  ```

  - "Kept out" counts the bytes a tool call produced that the model never
    received, summed call by call.
    - It covers shell commands whose output the hooks replaced and the
      `ctx_execute` and `ctx_batch` sandboxes.
    - It leaves out the diagnostic tools and `ctx_index`, because indexed content
      may be text the model wrote itself.
  - "Re-read" is what `ctx_search` and `ctx_resume` brought back out of the
    store. It is omitted when it is zero.
  - Both come from the `events` rows context-mode 2.x writes. Those rows cover
    shell commands, edits, tool errors and `ctx_*` calls, and (context-mode
    2.2.12 and later) any other tool whose output the hook replaced, such as a
    large `Read`.
  - A `Read`, `Grep` or `WebFetch` whose output is passed through unchanged saves
    nothing and leaves no row.
  - This is deliberately **not** what upstream's `ctx_stats` shows. That headline
    nets re-reads against savings within each session, counts diagnostic and
    index bytes as saved, and prints a percentage. See
    `container/context-mode-summary.sh`.
- **A wired session always prints the report, including when it saved nothing.**
  That is the case worth reading closely:

  ```text
  ── context-mode ─────────────────────────────────────
   this run 0 B kept out · 7 tool calls recorded
   store total 0 B kept out
   store: /home/llm/.context-mode (this project set)
  ```

  - The hooks fired and withheld nothing.
  - "Tool calls recorded" counts the calls context-mode logged during the run:
    shell commands, edits, tool errors and `ctx_*` calls only, so a session of
    nothing but `Read` and `Grep` shows none. It is on the line as proof of life:
    non-zero means the hooks ran, which beside a zero kept-out is the whole
    diagnosis.
  - A missing report means something else entirely: the wiring did not complete.
    Look for `[context-mode] WARN` on stderr at session start, and see
    "Context Mode does not appear to do anything" below.
  - "This run" counts only rows written after the session started, by the
    session's agent. Concurrent sessions of the **same** agent on one project set
    share the stores, and nothing in them tells the sessions apart, so each
    report includes the other's rows. With one session per project set at a time
    the figure is exact.
  - "Store total" is every kept-out byte the stores still hold for this agent. It
    is not a time window: context-mode deletes these rows only on `ctx_purge`, or
    when it sweeps a project that has been idle for 14 days. A total that drops
    between sessions was one of those two.
  - Nothing prints in two cases: the store could not be read at exit (it does not
    exist yet, or it is locked or corrupt), or the session degraded to Context
    Mode off.
  - A store that exists but cannot be read also leaves one stderr line,
    `[context-mode] NOTE: exit report skipped, cannot read <path>: <reason>`,
    naming the file.
  - A zero run prints a row of zeros rather than nothing, so an absent report
    always means one of those two.
- **Each session exit also writes a durable record**, one small JSON file per
  run, into `${RIOTBOX_CONTEXT_LEDGER:-${XDG_DATA_HOME:-~/.local/share}/riotbox-context-mode}/runs/`.
  - It is deliberately outside `RIOTBOX_DATA_DIR`, so `riotbox session-reset`
    and `riotbox session-remove` cannot erase it along with a session directory.
  - That separation matters because upstream prunes the stores: `ctx_purge` and
    the idle-project sweep delete them, and `session-reset` removes them with the
    session.
  - A total spanning longer than that exists only because it was captured into
    the ledger when each session exited. There is nothing left in the store to
    re-derive it from later.
- **`riotbox ctx-stats` aggregates the ledger.** It runs entirely on the host —
  no container starts — and reads every record under the ledger directory.
  Default view, run against a ledger with two runs from before the context-mode
  2.x upgrade, two after it (one with a `baseline_unknown` run), one record
  from a newer schema, and one unreadable file:

  ```text
  ── context-mode rollup ──────────────────────────────
   4 runs  2026-10-28 → 2026-11-07
   kept out  493 KB
   re-read   25.0 KB
   hook log  18.2 KB (disk, not tokens; 1.x runs only)
   1 run saved nothing
   1 run excluded (baseline unknown)
   2 runs through 2026-11-03 measured by context-mode 1.x (214 KB of kept out)
   1 record from a newer schema (upgrade riotbox)
   1 file skipped (unreadable)
   ledger: /tmp/riotbox-context-mode-demo/runs
  ```

  Records written under context-mode 1.x and 2.x are summed together, because
  both count only bytes withheld from the model. The `measured by context-mode
  1.x` line marks where the measurement changed; `--runs` also marks each 1.x
  row with `(1.x)`. The hook log is a 1.x-only counter, so it appears only when
  1.x records do.

  Other views:

  - `--by-project` — the same totals grouped by project set. A project whose
    every run is `baseline_unknown` prints `unmeasured` rather than `0 B`,
    which would read as measured-and-saved-nothing.
  - `--runs [N|all]` — a per-run table, newest first, 20 rows by default.
    `--runs 0` is rejected at parse time (exit 2) rather than silently
    producing an empty table that would be mistaken for an empty ledger.
  - `--json` — the aggregation as JSON, for scripting.
  - `--ledger-dir DIR` — read records from `DIR` instead of the mounted
    ledger.

  `--by-project` and `--runs` are mutually exclusive view selectors:
  `ctx-stats --by-project --runs 5` exits 2 with `choose one of --by-project
  or --runs` rather than letting the second flag silently win. Repeating the
  same selector is fine.
- **The record schema**, one file per run, written by
  `context_mode_ledger_append` in `container/context-mode-summary.sh`:

  ```json
  {
    "schema": 2,
    "started_at": "2026-11-06T09:02:11Z",
    "ended_at": "2026-11-06T09:48:03Z",
    "session_id": "a3f9c1d4e8b27f60",
    "project_set": "riotbox",
    "agent": "claude",
    "kept_out_bytes": 285914,
    "re_read_bytes": 4096,
    "tool_calls": 10,
    "retained_total_bytes": 437014,
    "baseline_unknown": false
  }
  ```

  - `kept_out_bytes`, `re_read_bytes` and `tool_calls` are `null` and
    `baseline_unknown` is `true` when the run has no usable starting point.
    That happens when the store could not be read when the session started
    (locked or corrupt), or when a store was recreated during the session and
    had not yet grown back past its starting point.
  - `ctx-stats` counts those runs (they happened) but excludes them from the
    totals, because a run whose start point is unknown has no honest figure to
    add.
  - Records written before the 2.x upgrade are schema 1, with `hook_log_bytes`
    where schema 2 has `tool_calls`; `ctx-stats` reads both.
- **Audit sessions are not recorded.** `riotbox audit` runs with
  `RIOTBOX_READONLY=1` and gets no ledger mount at all. The mount is an
  ordinary read-write bind mount — nothing enforces "write-only" at the
  podman level — and its filenames and record contents name every other
  project set you work on. An untrusted repo being audited does not get
  handed that.
- **Three kinds of records get disclosed, not silently dropped:**
  - files that cannot be parsed as valid records ("N files skipped (unreadable)");
  - records written by a newer schema than this reader understands ("N records
    from a newer schema (upgrade riotbox)");
  - runs excluded from the aggregate totals because their baseline was unknown
    ("N runs excluded (baseline unknown)").
  - The first two are reported by every view, including the empty-ledger message
    when they're the only thing the ledger holds.
  - The third is specific to the default aggregate view. `--by-project` and
    `--runs` surface baseline-unknown runs per row instead (`unmeasured`,
    `baseline unknown`).
  - A reader that silently skipped any of these would under-report a total while
    still presenting it as complete — the wrong answer, stated with confidence.
- **Starting a session needs no network, on any agent.**
  - On Claude the plugin is the npm package, installed from a committed lockfile
    at image build time, and the session only writes a registry entry naming
    that path.
  - On opencode riotbox generates the plugin file itself.
  - On Pi the `packages` entry is the absolute path of the copy installed in the
    image, so Pi never installs it from npm.
  - No path runs `context-mode upgrade`, which reinstalls from the npm registry
    whatever is published.
  - On opencode the same reasoning is why the generated plugin file re-exports
    the copy **vendored in the image, by absolute path**, instead of riotbox
    adding `"plugin": ["context-mode"]` to the opencode config. An npm plugin
    entry makes opencode `bun install` the package from the registry at every
    startup, which needs network (`RIOTBOX_NETWORK=none` forbids it) and floats
    the version off the pin the image build asserts against.
- One outbound request can still happen, on any agent, and it is not RiotBox's:
  when the agent calls the `ctx_doctor` tool (`/context-mode:ctx-doctor`),
  upstream reads the npm registry's dist-tags for `context-mode` to check for a
  newer version, falling back to `git ls-remote` of its release tags.
  - It carries no payload and fails soft.
  - Unlike headroom and CodeGraph, it has no off switch; `RIOTBOX_NETWORK=none`
    is what suppresses it.
  - Nothing is fetched when a session starts.
  - See [Context Mode store and
    wiring](../../THREAT_MODEL.md#context-mode-store-and-wiring) in the threat model.
- **A `context-mode` plugin installed on your host is skipped on Claude, and
  riotbox does *not* say so.**
  - Host plugins otherwise win every merge (see
    [Plugins](commands-and-tools.md#plugins)).
  - A host Context Mode tree has not been through the interpreter rewrite the
    staged one has. Its hooks would start on the image's default Node, below the
    24.15 floor context-mode needs, and do nothing.
  - The skip is narrow. It applies only when `RIOTBOX_CONTEXT_MODE=1` *and*
    riotbox has actually registered the tree the image staged for that session.
  - With the toggle off, on an image built before the staging layer, or where
    that registration did not go through (an unreadable staged tree, or a plugin
    registry file riotbox could not parse), your host copy is copied in and
    enabled as usual. It is then the only Context Mode the session has, which
    riotbox leaves alone.
  - Unlike the opencode case below, nothing is printed either way. Check
    `~/.local/share/riotbox/<session>/plugins/installed_plugins.json` if
    you need to know which tree a session is running.
  - All of this applies only when
    [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in) names `claude`.
    Otherwise the session gets no host plugins, and its file is
    `~/.local/share/riotbox-state/<session>/local/claude/plugins/installed_plugins.json`.
- **A `context-mode` entry in your own opencode config is dropped, and riotbox
  says so.**
  - opencode loads a local plugin file and an npm plugin of the same name as two
    separate plugins, so leaving both in place would register the nine `ctx_*`
    tools twice and fire every hook twice.
  - When `RIOTBOX_CONTEXT_MODE=1`, `context-mode` and `context-mode@<version>`
    are filtered out of the `plugin` array of the generated `opencode.jsonc`,
    and a warning on stderr names what was dropped and why.
  - Your host config is not modified. With the toggle off nothing is filtered,
    and the entry is then your own plugin choice.
  - On Pi a `context-mode` entry in your host `packages` is dropped with every
    other host package (see [Pi config](agents.md#pi-config)), whatever the
    toggle says.
- Context Mode runs on its own pinned Node 24 inside the image on the Claude
  path, independent of whichever Node versions the build mirrored from your host:
  context-mode 2.x uses Node's built-in `node:sqlite` and refuses anything below
  24.15. **The opencode path does not use it**: the plugin runs in-process under
  opencode's embedded bun. Pi runs on its own pinned Node, the same version,
  because the extension opens `node:sqlite` inside Pi's process.
- **`ctx_execute` runs TypeScript because the image ships [bun](https://github.com/oven-sh/bun).**
  Without it upstream reports `TypeScript: not available (install bun, tsx, or
  ts-node)` and TS snippets do not run at all. The version is pinned and the
  download is checked against a SHA256 — see [Pre-installed
  tools](commands-and-tools.md#pre-installed-tools). This is separate from the bun opencode embeds:
  the hooks on the Claude path do not use either, they run the pinned Node.
- **One degradation is specific to opencode, and it is not a riotbox bug:**
  *weaker session-resume attribution.* opencode has no `SessionStart` hook
  upstream — the adapter cites issues #14808 and #5409 for it. The adapter
  compensates with plugin-init cleanup and a resume snapshot injected into the
  system prompt, but continuity across sessions is not as strong as on Claude
  Code, where `SessionStart` replays the store directly.
- **OpenCode 2 has no `--pure`.** OpenCode 1's `--pure` ran without external
  plugins, which also switched Context Mode off. OpenCode 2 rejects the flag
  (`Unrecognized flag: --pure in command opencode run`, exit 1) and has no flag
  that replaces it. To run a session without Context Mode, launch it with
  `RIOTBOX_CONTEXT_MODE=0`.
- `riotbox doctor` reports the agent as well as the image. Ask for Context Mode
  with an agent that has no support in riotbox and the check passes with a
  message saying the session will run with the feature off, rather than reporting
  a bare `[ok]` that says nothing about the agent you selected.
- Two separate removals keep a reused session directory honest.
  - The **plugin registration** is rebuilt from whatever the image stages at
    every session start, and taken out the first time a session starts without
    the toggle. A session does not carry a registration pointing at a plugin tree
    an image rebuild took away.
  - **Wiring riotbox authored** is stripped on that same session start. This is
    the opencode shim, plus the hook stanzas and MCP entry a pre-plugin release
    wrote into Claude's `settings.json` and `.claude.json`.
  - Starting with a different `--agent` strips the other agent's wiring. A
    session directory never holds hooks that point at a binary that is gone, or
    one agent's wiring while another agent runs.

**Mutually exclusive with `RIOTBOX_HEADROOM=1`.** Both reduce context, at
different layers; the combination is unmeasured, so the launcher refuses the pair
rather than shipping an unsupported configuration. Headroom compresses payloads in
flight and is unconditional; Context Mode keeps output out of the transcript
entirely but relies on the model's cooperation for the `Bash` path.

The toggle accepts only the literal `1` — anything else disables the feature
(`riotbox doctor` flags unrecognized values).

> **Licence note:** Context Mode is [Elastic Licence
> 2.0](https://github.com/mksglu/context-mode/blob/main/LICENSE) — source-available,
> not OSI open source, unlike everything else in the image. It is pulled from npm
> onto your machine at `riotbox build` time and is not redistributed in the rpm/deb
> packages.

## CodeGraph code intelligence

[CodeGraph](https://github.com/colbymchenry/codegraph) is a pre-built knowledge graph of
every symbol, call edge, and dependency in a project. Agents answer structural questions
("how does X reach Y?") from one query instead of a grep-and-read loop, which is where
most of the token spend on a large codebase goes. It runs entirely locally.

RiotBox ships it in the image (pinned version, telemetry permanently off) and leaves it
at that — the MCP server is not registered, because it conflicts with Context Mode and
`codegraph explore` answers the same questions from the shell. Building the index is a
one-time step per project, and RiotBox does not do it for you:

```sh
riotbox shell ~/code/myproject
# inside the container:
codegraph init
```

The container prints a reminder for any project that has no index yet. After `init`,
query it from the shell:

```sh
codegraph explore "how does the launcher decide which mounts to pass?"
```

The index lives in `.codegraph/` at the project root. Because nothing runs in the
background on its behalf, it is brought up to date when you run CodeGraph again rather
than continuously. On an ordinary read-write project mount it persists across restarts
through the same bind mount as your code; the overlay and `:O` cases below are the
exceptions.

Details worth knowing:

- **Shell scripts are not indexed.** CodeGraph covers many languages — TypeScript,
  JavaScript, Python, Go, Rust, Java, C#, C/C++, Ruby, PHP, Swift, Kotlin, and so on —
  but Bash is not among them. `codegraph init` on a shell-only project reports
  `No files found to index` and leaves an empty index, which is why RiotBox's own
  codebase gains nothing from it. Check the
  [supported languages](https://github.com/colbymchenry/codegraph#supported-languages)
  before indexing.
- **Telemetry is off in three independent ways**: `DO_NOT_TRACK=1` from the entrypoint
  (which also disables CodeGraph's update check), `CODEGRAPH_TELEMETRY=0` in the image,
  and a stored opt-out written at build time.
- **The index is never committed.** CodeGraph writes a `.codegraph/.gitignore` that
  ignores the whole directory, and RiotBox's managed `.git/info/exclude` block lists
  `.codegraph/` as well.
- **RiotBox registers no MCP server, and cleans up after the images that did.**
  - Releases before this one ran `codegraph install` at every session start.
    That wrote an `mcp__codegraph__*` permission and a `UserPromptSubmit` hook
    running `codegraph prompt-hook` into the session's `~/.claude/settings.json`,
    plus an `mcpServers` entry into the session `.claude.json`.
  - RiotBox never syncs `settings.json` in either direction, so that wiring
    outlives the image that wrote it.
  - Because the CLI is still installed, a surviving MCP entry does not fail
    quietly. It starts a second code intelligence server alongside Context Mode.
  - Every session now strips both back out and reports what it removed.
  - Both strips match only the exact shapes the installer wrote, so a hook,
    permission, or `codegraph` server you narrowed yourself is left alone.
  - What they cannot do is tell the installer's shape from an identical one you
    wrote. A `codegraph` server left at CodeGraph's own default, or the bare
    `mcp__codegraph__*` wildcard, goes with the rest, and goes again on every
    session start, not just the first. Re-adding it unchanged will not make it
    stick.
  - Give it a shape of its own if you want one to survive: an extra argument on
    the server entry, or a permission naming a single tool rather than the
    wildcard.
  - You never have to run `codegraph uninstall`.
  - See [THREAT_MODEL.md](../../THREAT_MODEL.md) for the full analysis.
- **The index contains your source.** It stores verbatim code and symbol names — treat
  `.codegraph/` with the same sensitivity as the project itself.
- **In overlay mode**, the index is written into the overlay rather than your project and
  is treated as a rebuildable cache rather than a change: it never appears in `riotbox
  overlay-diff` and never blocks the next session. Because it lives in the session's
  state directory there, `riotbox session-remove` and `riotbox session-reset` delete it. See
  [Overlay mode](overlay.md#overlay-mode-podman-only) for what `overlay-accept` and
  `overlay-reject` do with it.
- **Only a `.codegraph/` at the project root is treated as a cache.** If you index a
  subdirectory of a mounted project, that index counts as an ordinary change everywhere —
  it shows up in `overlay-diff` and will hold up the next overlay session. The filter is
  anchored deliberately: matching at any depth would let anything under a directory named
  `.codegraph` reach your project through `overlay-accept` without ever appearing in the
  review you ran first.
- **On unowned project directories** (podman `:O` mounts — see [Unowned project
  directories](overlay.md#unowned-project-directories)), all writes are ephemeral, so the index is
  discarded when the container exits and `codegraph init` runs again next session.
