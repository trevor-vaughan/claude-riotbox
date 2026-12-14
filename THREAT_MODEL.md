# Threat Model: RiotBox

> 🤖 **AI-GENERATED REPORT** 🤖
>
> This threat model was produced by **an AI model** using a static analysis
> methodology. It has not been validated by a human security engineer.
> Findings should be reviewed and prioritised before acting on them.
> Absence of a finding does not imply absence of risk.
>
> 🤖 **AI-GENERATED REPORT** 🤖

---

> **How to read this report**
>
> This report uses a **misuse case** methodology. Each finding describes a
> specific
> attacker, their goal, the path they would take through the system, and the
> concrete
> steps required to fix the problem. This is intentional — a finding without a
> realistic
> attacker and a traversable attack path is noise, not signal.
>
> **Risk Score** = Likelihood (1–5) × Impact (1–5).
> Severity thresholds: Critical 20–25 · High 12–19 · Medium 6–11 · Low 1–5.
> Scores reflect the deployment context described in the scope section — the
> same
> vulnerability may score differently in a different environment.
>
> **STRIDE** classifies threats by type: Spoofing, Tampering, Repudiation,
> Information Disclosure, Denial of Service, Elevation of Privilege.
> Each category is assessed independently; not all apply to every finding.
>
> **LINDDUN** assesses privacy threats where the system handles personal data,
> behavioural data, or regulated information.
>
> **Controlled Threats** (at the end of this report) are threats that were
> assessed
> and found to be adequately mitigated by existing controls. They are included
> as a
> gap analysis record — evidence of what was examined, not just what was found
> open.
> Each shows **inherent severity** (without controls) and **residual severity**
> (with
> controls) to make the risk reduction visible. Not Applicable entries are
> blocked by
> enforced architectural controls.

## Assessment Metadata

| Field               | Value      |
|---------------------|------------|
| **Repository**      | riotbox    |
| **Commit**          | `4e4962b`  |
| **Assessment Date** | 2026-03-12 |
| **Analyst**         |            |
| **Confidence**      | High       |

## Scope

Exclude tests and generated files -- production code only; skip test fixtures
and auto-generated output

## Analysis Tools

_No tool data recorded_

## Not Assessed

| Area                                                                     | Reason                                                                                                                                                                                                                                                                                                                                                                                  | Gap Type | Recommended Action |
|--------------------------------------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|----------|--------------------|
| Runtime and dynamic behaviour                                            | Static analysis only -- cannot assess runtime container escape, memory corruption, or dynamic network behaviour (the egress proxy's boundary is exercised dynamically by tests/egress-e2e.venom.yml; see "Egress proxy (opt-in feature)")                                                                                                                                               |          |                    |
| Social engineering and physical vectors                                  | Out of scope for static code-level threat modelling                                                                                                                                                                                                                                                                                                                                     |          |                    |
| Third-party and vendor code not in the repository                        | Claude Code npm package internals, podman/docker runtime, and CentOS base image vulnerabilities are not assessed                                                                                                                                                                                                                                                                        |          |                    |
| Anthropic API authentication flow                                        | OAuth token refresh logic is inside the Claude Code npm binary; only the credential file handling is assessed                                                                                                                                                                                                                                                                           |          |                    |
| Container runtime kernel exploits                                        | Kernel-level container escape vulnerabilities in podman/docker are out of scope for source-level analysis                                                                                                                                                                                                                                                                               |          |                    |
| Rate limiting and resource control for destructive filesystem operations | No seccomp or AppArmor constraints limit bulk destructive operations (e.g. rm -rf /) within the container. This is by design: the container is disposable with --rm, and the LLM has passwordless sudo for legitimate operations. Adding seccomp/AppArmor profiles would restrict the LLM's intended capabilities. Risk accepted as inherent to the autonomous-agent-in-sandbox design. |          |                    |

## Methodology Exclusions

_The following methodologies were evaluated and determined not applicable to
this system._

- **LINDDUN**:

## Finding Summary

| Severity    | Open  | Accepted | Remediated | Total  |
|-------------|-------|----------|------------|--------|
| 🔴 Critical | 0     | 0        | 0          | 0      |
| 🟠 High     | 0     | 1        | 0          | 1      |
| 🟡 Medium   | 0     | 3        | 3          | 6      |
| 🟢 Low      | 2     | 0        | 2          | 4      |
| **Total**   | **2** | **4**    | **5**      | **11** |

## Risk Matrix

```mermaid
%%{init: {'theme': 'base', 'themeVariables': {'quadrant1Fill': '#FFCCCC', 'quadrant1TextFill': '#CC0000','quadrant2Fill': '#FFF3CC', 'quadrant2TextFill': '#886600','quadrant3Fill': '#E8F5E9', 'quadrant3TextFill': '#2E7D32','quadrant4Fill': '#FFF3CC', 'quadrant4TextFill': '#886600','quadrantPointFill': '#1565C0', 'quadrantPointTextFill': '#FFFFFF'}}}%%
quadrantChart
    title Risk Matrix — Likelihood vs Impact
    x-axis Low Likelihood --> High Likelihood
    y-axis Low Impact --> High Impact
    quadrant-1 Critical / High
    quadrant-2 Review
    quadrant-3 Monitor
    quadrant-4 Address
    H-001: [0.5, 1]
    L-005: [0.25, 0.5]
    M-007: [0.25, 0.75]
    M-008: [0.5, 0.75]
    M-009: [0.25, 1]
    M-010: [0.25, 0.75]
    M-011: [0.25, 0.75]
    M-012: [0.25, 0.75]
    L-016: [0, 0.5]
    L-017: [0, 0.5]
    L-018: [0.25, 0.5]
```

## Data Flow Diagram

```mermaid
flowchart LR
  subgraph HOST["Host Developer Workstation"]
    CLI["riotbox CLI"]
    PROJ["Project Directory"]
    CREDS["~/.claude/.credentials.json"]
    APIKEY["ANTHROPIC_API_KEY env var"]
    SESSION["~/.local/share/riotbox/ session dir"]
    STATE["~/.local/share/riotbox-state/ state dir"]
    HOOKS["Git pre-push hook"]
    HOST_PODMAN_SOCK["User podman.socket (XDG_RUNTIME_DIR/podman/podman.sock)"]
  end

  subgraph EGRESSPOD["Egress proxy (RIOTBOX_EGRESS=1 only)"]
    EGRESSPROXY["Envoy egress proxy"]
  end

  subgraph CONTAINER["Rootless Container (podman/docker)"]
    ENTRY["entrypoint.sh"]
    WRAPPER["agent-wrapper.sh"]
    CLAUDE["Claude Code (npm)"]
    SYSPROMPT["CLAUDE.md system prompt"]
    SBRANCH["session-branch.sh"]
    TOOLS["Security tools (trivy/grype/syft/semgrep)"]
  end

  subgraph BUILD["Image Build Pipeline"]
    DOCKERFILE["Containerfile"]
    BUILDSH["scripts/build.sh"]
    CURLSH["curl-to-shell installers"]
  end

  subgraph EXTERNAL["External Services"]
    ANTHROPIC["Anthropic API"]
    GHACTIONS["GitHub Actions CI"]
    UPSTREAM["Upstream install scripts (GitHub/taskfile.dev/astral.sh/rvm)"]
  end

  CLI -->|"launch container"| ENTRY
  CLI -->|"detect mounts"| SESSION
  PROJ -->|"bind-mount RW :z"| CONTAINER
  CREDS -->|"nested bind-mount RW"| CONTAINER
  HOST_PODMAN_SOCK -->|"socket mode bind-mount RW"| CONTAINER
  APIKEY -->|"env var passthrough"| CONTAINER
  SESSION -->|"bind-mount as ~/.claude"| CONTAINER
  CLI -->|"creates, migrates legacy state"| STATE
  STATE -->|"bind-mount each subdir"| CONTAINER
  ENTRY -->|"sources"| WRAPPER
  ENTRY -->|"injects"| SYSPROMPT
  ENTRY -->|"calls"| SBRANCH
  WRAPPER -->|"exec --dangerously-skip-permissions"| CLAUDE
  CLAUDE -->|"HTTPS API calls"| ANTHROPIC
  CLAUDE -->|"egress mode: HTTPS CONNECT only"| EGRESSPROXY
  EGRESSPROXY -->|"allowlisted host:port only"| ANTHROPIC
  CLAUDE -->|"reads/writes"| PROJ
  BUILDSH -->|"generates build args"| DOCKERFILE
  DOCKERFILE -->|"fetches tools via"| CURLSH
  CURLSH -->|"downloads from"| UPSTREAM
  GHACTIONS -->|"checks out code"| PROJ
  GHACTIONS -->|"curl-to-shell"| UPSTREAM
  HOOKS -->|"blocks riotbox commits"| PROJ
```

## opencode auth surface

opencode uses two host paths:

- **`~/.local/share/opencode/auth.json`** — bind-mounted **read-write** into the container at `/home/llm/.local/share/opencode/auth.json`. Same trust posture as Claude's `.credentials.json`: the container can read and overwrite this file. Refresh tokens that opencode rotates during a session land back on the host so subsequent runs stay authenticated.
- **`~/.config/opencode/`** — copied (not mounted) into the session's state dir (`riotbox-state/<session>/opencode-config`) at launch, and that copy is mounted. The container's writes to its synced copy do not propagate back to the host. Re-copied at every launch so removed/renamed agents and commands do not linger. The host's Context Mode data, `context-mode/` and `memory/` (upstream's default opencode stores and auto-memory), is not copied: it holds tool output and memory from every host project, and would reach every session of every project.

Provider env vars are exposed by name only (`-e VAR`); values come from the calling host environment via the container runtime. The set is the union of every registered agent's `agent_<name>_env_vars` manifest function (`agents/claude/manifest.sh`, `agents/opencode/manifest.sh` and `agents/pi/manifest.sh` today), deduplicated with `sort -u`. The union is forwarded into every container regardless of `--agent`, so adding a provider key to one manifest widens the passthrough surface for all agents; Pi's manifest therefore declares exactly opencode's eight keys. The union covers direct provider keys plus Claude Code routing vars for Vertex and Bedrock (`CLAUDE_CODE_USE_VERTEX`, `ANTHROPIC_VERTEX_PROJECT_ID`, `AWS_PROFILE`, etc.). Long-lived AWS access keys (`AWS_ACCESS_KEY_ID` / `_SECRET_ACCESS_KEY` / `_SESSION_TOKEN`) are intentionally excluded from every manifest — shipping static long-lived credentials into an autonomous container that has full filesystem access is a regression. Bedrock users authenticate via `AWS_PROFILE` plus an `AWS_SHARED_CREDENTIALS_FILE` (RO-mounted by `RIOTBOX_CREDFILE_VARS`). Setting `RIOTBOX_PASSTHROUGH_VARS` (whitespace-separated names) overrides the registry union with a curated list — no merging. `RIOTBOX_PASSTHROUGH_EXTRA_VARS` uses the same syntax and validation but is appended to whichever set is active (default or override), letting users add forwarded vars without restating the base; identical KEY validation, identical argv-hygiene for `KEY=VALUE` values, and identical "no AWS long-lived keys" guidance apply.

Credential-file env vars listed in `RIOTBOX_CREDFILE_VARS` get a different treatment: when the var is set and points to an existing regular file, the file is bind-mounted **read-only** at a stable container path (e.g. `/run/secrets/gcp-creds.json`) and the env var inside the container is rewritten to that in-container path. Defaults: `GOOGLE_APPLICATION_CREDENTIALS`, `AWS_SHARED_CREDENTIALS_FILE`, `AWS_CONFIG_FILE`, `KUBECONFIG`. Targets that don't exist or aren't regular files are skipped with a stderr notice — never auto-mounted as directories. SSH agent forwarding (`SSH_AUTH_SOCK`) is out of scope: socket forwarding gives the container live signing access for the host agent's lifetime, which doesn't fit the same threat model.

opencode's session-share feature is enforced disabled inside the container regardless of host config. At session start the runtime merges `~/.config/opencode/opencode.json` and `opencode.jsonc` and forces `share = "disabled"`, `permission = "allow"`, `autoupdate = false`, and ensures `~/.config/opencode/AGENTS.md` is in `instructions`. A host `opencode.json` with `share: "enabled"` is overridden during the merge — the host file is removed and the merged `opencode.jsonc` is the single source of truth opencode loads.

The same merge stops OpenCode 2 from silently sending prompts to a model nobody chose. With no provider credentials, V2 falls back to the free models of its built-in `opencode` provider (`build · big-pickle`), and the prompt and code context go to `https://opencode.ai/inference/systemone/v1` (upstream `packages/ai/src/providers/opencode.ts:8`). The merge adds `opencode` to `disabled_providers`, which V2 turns into a `provider.use` deny policy (`packages/core/src/config/normalize.ts:421-428`, enforced at `packages/core/src/config/plugin/policy.ts:63`). A session with nothing configured then fails with `Error: No model is available for session …`. A packet capture of that run against v2.2.5 shows no traffic to opencode.ai; the only opencode-owned name it resolves is the model catalogue `models.opencode.ai`. A user opts back in by naming the provider in their own config: a top-level `model`/`small_model` on `opencode/…`, a `provider`/`providers` entry keyed `opencode`, or `opencode` in `enabled_providers`. In that case no disable is written. `opencode.ai` is in no egress allowlist (`agent_opencode_egress_hosts` in `agents/opencode/manifest.sh`), so under `RIOTBOX_EGRESS=1` the proxy also blocks the hosted models for a user who opted in, unless they add `opencode.ai` to their own `egress.conf`.

OpenCode 2 runs a background service inside the session container (verified against v2.2.5). It listens on `127.0.0.1:49374`, a fixed port rather than a random one (upstream `packages/cli/src/services/service-config.ts:46-60`), and binds loopback only by default (`packages/cli/src/server-process.ts:72`). Each session container has its own network namespace, so concurrent sessions do not collide on the port. The service requires HTTP Basic auth as user `opencode`, with a random password (`randomBytes(32)`, `server-process.ts:91-93`). Requests with no password or the wrong one get 401. V2 keeps two files named `service.json`, both mode 0600:

- **The registration**, `${XDG_STATE_HOME:-~/.local/state}/opencode/service.json`: the service's URL, PID and password, written at every service start so clients can find it. RiotBox does not persist `~/.local/state` (only `~/.config/opencode` and `~/.local/share/opencode` are bound, `agents/opencode/sync-settings.sh:147-148`), and session containers run with `--rm`, so the registration does not outlive the session.
- **The service config**, `~/.config/opencode/service.json` (`$OPENCODE_CONFIG_DIR`, `service-config.ts:130`): keys `hostname`, `port`, `password`, `cors`, `env` and `remote`. The service saves its password here and reuses it across restarts (`server-process.ts:151`). `env` is copied into the service process's environment, and `remote` turns on an internet tunnel to the service. `~/.config/opencode` persists across sessions, so a value written by one session's agent, or carried in from the host, would apply to every later session: an injected environment variable or a tunnel exposing the service. RiotBox therefore removes this file at every container start (`agents/opencode/setup.sh`) and never syncs it from the host (`agents/opencode/sync-settings.sh`). Each start gets a fresh password and the defaults.

Both files are readable by the session user, and so by every process in the container that runs as that user: the agent's own shell tool, MCP servers, and plugins. The password keeps out other users and anything that cannot read the files. It does not separate processes inside the session from each other.

Auto-approval reaches opencode through two mechanisms that sit at different layers, and neither replaces the other. The forced `permission = "allow"` is config-side: OpenCode 2 normalises the bare string to the rule `*:*:allow` (upstream `packages/core/src/config/normalize.ts:524-528`) and appends it after the agent's built-in default rules. Evaluation is last-match-wins (`packages/core/src/permission.ts:94-104`), so the appended rule overrides the defaults before it, such as the build agent's `read:*.env:ask`, and those calls raise no approval request. The defaults V2 places after it still apply: the build agent's `browser:*:deny` and `skill:browser:deny` stay in force (verified against v2.2.5 with `opencode debug agents`). The `--auto` flag the wrapper injects (`agents/opencode/manifest.sh`) is client-side, and covers what that key cannot reach: an agent-scoped `permission` block is merged *after* the top-level value and wins over it, so an agent configured to ask still raises a request — and headless `opencode run` answers a request it was not told to approve by **rejecting** it (`permission requested: <tool>; auto-rejecting`), mid-session and without failing. Dropping the config key would route every tool call through a request; dropping the flag would leave agent-scoped `ask` rules silently auto-rejected. Both are load-bearing.

OpenCode 2's `external_directory` permission, which guards paths outside the project directory, defaults to allow in V2, so the default grants nothing more than before. The forced `permission = "allow"` grants every permission anyway, `external_directory` included. This is deliberate: the container is the boundary, and the agent can reach only what is mounted into it.

The OpenCode 1 to 2 decisions are recorded in [opencode-v2.md](docs/dev/decisions/opencode-v2.md).

The OpenCode install floats to the latest V2 release at build time (`https://opencode.ai/v2/install`), like Claude Code and Pi core. `container/opencode/smoke.sh` gates it: the build loads the wired plugins (Context Mode, git-ai and headroom) into the real binary and fails if any does not load, and the Containerfile rejects any version below 2.0.0. A release that breaks an integration stops the build instead of silently shipping with that integration off.

## Pi auth surface

- **`~/.pi/agent/auth.json` and `mcp-auth.json`** — bind-mounted **read-write** when present, same posture as opencode's `auth.json`. Like every agent's `host_sync`, Pi's runs on every launch whichever `--agent` is selected, so these files are mounted into Claude and opencode sessions too. Without a host `auth.json` there is no bind, so a `/login` inside the container leaves the credential in the session's state dir (`riotbox-state/<session>/pi-agent/auth.json`). It stays on disk — shadowed, not removed, once a host file appears and is bind-mounted over it — until `riotbox session-remove`.
- **`~/.pi/agent/` (or `$PI_CODING_AGENT_DIR`)** — an allowlist of config files and resource directories ([README § Pi config](README.md#pi-config) is the list) is copied into the session at launch; nothing flows back. `extensions/` is host-authored code that runs inside Pi, the same trust class as Claude hooks and opencode plugins. `models.json` can run `!command` values at request time and is treated as trusted config for the same reason.
- **Packages** — RiotBox replaces `settings.json` `packages` with the image's pinned extensions (plus the image's Context Mode package when that feature is on), so neither host paths nor npm/git specs reach the container's Pi.
- **Approvals and trust** — Pi has no per-tool approvals in RiotBox and `defaultProjectTrust` is forced to `always`: a project's `.pi/` settings, extensions, skills, prompt templates and MCP servers load without a prompt. This matches Claude (`--dangerously-skip-permissions`) and opencode (`permission = "allow"`); the container is the boundary.
- **Supply chain** — Pi core floats to the latest release at build time but installs from pi.dev's per-release lockfile; the extensions install from the committed `container/pi/package-lock.json`. Both installs run with `--ignore-scripts`, and an offline SDK smoke (`container/pi/smoke.mjs`) fails the build if an extension stops loading or registering its tools. Upstream's per-release lock has omitted `integrity` for some first-party `@earendil-works` entries, which `npm ci` would install unverified; before `npm ci`, `container/pi/lock-integrity.sh` refuses any entry whose `resolved` URL is not exactly the registry.npmjs.org tarball for its locked name and version, then fills each missing `integrity` from the registry's published `dist.integrity`, so every tarball is hash-verified by `npm ci`. Registry integrity is not a publisher signature: it proves the bytes match what the registry serves, not who published them.
- **Host sync trust** — a host-side symlink under an allowlisted entry (e.g. `skills/x -> ~/.ssh`) is dereferenced and its target copied into the session, the same as opencode's sync; it is the user's own config. Conversely every synced copy is reachable from inside a running session of the same project, so no agent's sync writes through what it finds there: Pi's and opencode's copies live in the state dir, which the container cannot reach as a whole, and `ensure_real_dir` replaces a `pi-agent` or `opencode-config` that is a symlink or file with a real directory; each sync builds its copy in a private staging dir and renames it into place, and Claude's sync does the same for its files in the session dir. See [Session state directory](#session-state-directory).
- **Egress** — `PI_TELEMETRY=0` and `PI_SKIP_VERSION_CHECK=1` are set in the `pi` shim and install telemetry/analytics are forced off; Pi's model-catalog refresh from pi.dev stays on (like opencode's models.opencode.ai fetch).

## Session state directory

A session owns two host directories. `~/.local/share/riotbox/<key>/` is
bind-mounted read-write at `~/.claude`, so the container can create, delete or
replace anything in it — including swapping a subdirectory for a symlink,
relative or absolute. Before 2026-10-13 the headroom store, the git-ai store,
every overlay upper/work dir, opencode's config and data copies and Pi's agent
dir were all mount sources nested inside it. A container that replaced one with
a link to, say, `~/.ssh` had the next launch's host-side sync delete and extract
into that directory and podman mount it read-write. With concurrent sessions
on one project the swap can land between the sync and podman resolving `-v`, so
no check inside the scripts could close it.

Every mount source RiotBox creates for a session now lives in
`~/.local/share/riotbox-state/<key>/` (root and key dir mode 0700). The
exceptions are host files bind-mounted in place (`~/.claude/.credentials.json`,
`~/.claude/plugins/`, opencode's and Pi's `auth.json`), which no container can
replace on the host, and the Context Mode ledger in its own
`riotbox-context-mode/` root. The state dir is never mounted; the container sees
only the subdirectories that are, and cannot replace a mount source it cannot
reach. On the host, `scripts/lib/session-state.sh` adds defence in depth:
`ensure_real_dir` replaces a symlink or non-directory at each source before use.

**Migration is one-time per entry.** The state migration (`riotbox-core
migrate-state`, `internal/migrate`) moves each legacy in-session entry it lists
across with `mv -T`,
removing — never following — anything at a legacy path that is not a real
directory, discarding a moved entry that turns out to be a link (the container
swapped it after the check), and never merging when both copies exist; for
`overlay/` it also drops non-directory entries one level down, because each
`overlay/<name>` is a mount source of its own and `riotbox overlay-reject` would
otherwise `rm -rf` through a planted link. If that level cannot be listed (the
container made it mode 0300, say), the migration fails and leaves the entry
unrecorded, so a later run cleans it once it can be listed. The bash version
ignored the failed listing and recorded the entry as done, planted links and
all. Each entry is recorded in
`<state>/.migrated` once it has run — moved, or left stranded by a failed move
or by two existing copies — and no launch or overlay command runs it again, and
the read-migrate-record pass holds a `flock` on `<state>/.migrate.lock` so
concurrent launches and overlay commands cannot overwrite each other's record.
Without the record, migration ran on every launch: a running container could
plant a legacy entry in its read-write session dir — `~/.claude/overlay/<name>/upper/…`
from a `RIOTBOX_READONLY=1` session, say — and have the next launch import it
into the host-only state dir as trusted data, which `riotbox overlays` then
listed as pending and `overlay-accept` would have written into a project that
session could not write.

**Retrying a stranded move is user-initiated only.** A stranded entry is also
recorded as `failed:<name>`; launches and overlay commands only print a notice
for it while its legacy dir holds anything, and forget it once that dir is
gone, empty or not a real directory. Only `riotbox session-migrate`, which the
user runs, retries it, once per run, through the same link-refusing move and
overlay cleanup (`riotbox-core migrate-failed`), under the same lock; it never
re-runs an entry recorded as done. Were failed moves retried
automatically, a container could keep an entry's import window open at will:
making the move fail (for example by making its legacy dir non-writable, which
`rename(2)` of a directory needs) keeps every later launch retrying, and the
container could fill the dir before the launch it chooses. What the user's
retry imports is still container-writable content, so the README tells them to
exit the project's sessions and look at the legacy dir first. The retry also
refuses while the engine reports a created, running or paused RiotBox container
with a read-write mount overlapping the session's session or state dir, and when
the engine cannot answer (the riotbox-core inspection, `internal/engine`, overlay-accept
uses): it may move the legacy dir and replace an empty new dir, and a running
session would keep writing into a dir RiotBox no longer uses. The check and the
`.migrate.lock` it runs under narrow the race with a launch but do not close it:
a launch holds that lock only during its own migration pass and releases it
before `podman run`, so a launch past that pass whose container does not exist
yet is not seen. The README tells the user to exit the project's sessions and
not launch one while `session-migrate` runs; the residual risk is a lost write
to a session's state, by the user's own concurrent launch, not a path to the
host. Only this retry may replace an empty new dir; a first launch still treats
any existing new path as a second copy.

**No host write follows a planted link.** Copies a launch makes are reachable
from any running session of the same project while they are made, so none is
written in place. opencode and Pi extract into a `.sync.*` dir in the state dir;
Claude, whose tree *is* the session dir, stages in a `.claude-sync.*` dir beside
it in `riotbox/`, which is never mounted. Each copy is then renamed into place
with `mv -T`, which never follows anything at the destination. A staged file
replaces a file or link there; a staged directory replaces only an empty
directory, so the old copy is removed first, and a link, file or non-empty
directory re-planted after that makes the rename fail, which aborts the launch
with `changed during sync`. `.projects`, the project list
`setup_projects` writes into the session dir on every launch, is staged the same
way in `riotbox/.projects.XXXXXX` after a link or non-regular entry there is
removed with a warning; before this, a planted `.projects -> ~/.bashrc` had the
next launch truncate and overwrite that host file (a defect older than this
layout). Launches of one project would otherwise collide on the renames, so
`setup_projects` holds an exclusive `flock` on `riotbox-state/<key>/.sync.lock`
across every agent's `host_sync`; the lock lives at the state dir's top level,
which no container can reach.

**Host reads of `.projects` are bounded.** `.projects` is untrusted display
data: the session can rewrite it to name any directory. `riotbox session-list`
and the removal summaries read it through `session_projects`
(`riotbox-core session-projects`): a single `O_NOFOLLOW|O_NONBLOCK` open refuses
a link and never blocks on a FIFO, one read takes at most 64 KiB, a refused or empty list shows as `(unknown)` (the
removal summary shows the session key instead), and every path is
printed through `scripts/lib/terminal-clean.jq` (the sanitiser the git-ai report
uses), which replaces C0 and C1 controls, DEL, the bidi controls (U+061C,
U+200E, U+200F, U+202A–U+202E, U+2066–U+2069), the zero-width characters
(U+200B–U+200D, U+FEFF) and the line and paragraph separators (U+2028, U+2029)
with `?`.

**Overlay commands trust only the launch's project record.** Each launch writes
its resolved project set to `projects` at the top of the session's state dir
(staged there and renamed into place), which no container can reach.
`riotbox overlays`, the launch guard's hints and the hint for a lone member of a
multi-project set take paths only from that record, and `overlay-diff`,
`overlay-accept` and `overlay-reject` refuse a project list that is not the
recorded set. Without the record a session could name another set in
`.projects` and have `riotbox overlays` print a paste-ready `overlay-accept` that
applied its changes to a directory it was never given. Session keys are unique per
set (see **Session keys** below), so a record that names another set means the
state dir was copied or renamed by hand; while changes are pending, a launch then
keeps that record, so those changes stay bound to the set that made them. A
session last launched by an older RiotBox has no record: its overlays list as
unknown with no command, and `overlay-accept` refuses until one overlay-mode
launch records the set (that launch stops at the pending-changes guard). A prompt
was not used instead because it could show only the paths the user had just
typed. `overlay-diff` and `overlay-reject` work without a record. That first
launch records the set it was launched with, which for a session from a release
before hashed keys is the set its `.projects` named (the key migration below
moves it to no other). When the launched set differs from what the session's
`.projects` names, the launch warns and shows that set (cleaned, display only,
never as a command). Recovery is to reject the changes as the recorded set (or
accept them as it), or to delete `<state>/projects` and launch the right set.
Replacing a record that names a different set (with nothing pending) also warns. The record is read, checked and
replaced under the session's `.migrate.lock`, so concurrent launches cannot
interleave. Printed commands quote every path with `printf %q` under
`LC_ALL=C`, so shell metacharacters are quoted and control and non-ASCII bytes
are escaped.

**Session keys.** A session's key names its session dir, its state dir and the
`riotbox.session` label on its containers. It is a readable prefix (the path with
`/` mapped to `-` for one project, `<first basename>-<N>more` for a set) plus the
first 16 hex characters of the SHA-256 of the set's real paths, sorted, deduplicated and each
NUL-terminated (`session_key` in `scripts/mount-projects.sh`). A path cannot hold
a NUL, so two different sets never hash the same input; two sharing a key would
need a 64-bit SHA-256 prefix collision. Releases before this keyed a session by
its paths with `/` mapped to `-`, so `/t/a-b/app` and `/t-a/b/app`, and the
matching sets, shared one session dir and state dir, mixing their Claude copies,
Pi history, headroom, git-ai stores and overlays.

Such a session moves to its new key once (`migrate_session_key`, which runs
`riotbox-core migrate-key`), at the first
launch, overlay command, `session-remove` or `session-reset` by path, or
`session-migrate` that resolves its set, and only when it provably belongs to that
set: the old state dir's host-only record names it, or, when it has no record
(released versions wrote none), the old session dir's `.projects` does. In that
legacy case `.projects` is container-written, so a session could name any set that
shared its old key and have that set's next launch take it over. Those are exactly
the sets that already shared the session under the old key, so this binds nothing
the old key did not, and the move prints a notice saying it was matched by
`.projects`. A session that names another set stays where it is, with a warning,
and the launched set starts fresh under its own key. Old and new keys share one
namespace: the old key of a project whose path ends in `-<16 hex>` can be another
set's current key, and that set's container could name the crafted project in its
`.projects`. So the `.projects` fallback is refused for an old key of that shape,
and a record that exists but cannot be read is a refusal, not "no record". The move refuses, failing
closed, while any created, running or paused container can write the old dirs
(releases up to v0.5.3 set no `riotbox.session` label, and an upgrade starts with
their sessions; a container with the `riotbox.session` label counts when a read-write mount overlaps it either way; any other container only when a read-write mount source is that directory or inside it, so a toolbox or distrobox container mounting `/` does not count): that container would keep writing there,
and the overlay commands' running check compares mount paths, so it would no
longer see it. It reads nothing in the session dir but
`.projects` (never through a link), and renames each dir whole with `mv -T`, so
an entry planted inside moves as itself and is never followed. It writes no
record: a record lets `overlay-accept` apply the session's overlays, and only a
launch grants that, as before. The dir that holds the evidence moves last, so an
interrupted move leaves the next run the same evidence to finish it by. It runs
under the state root's `.migrate.lock` and re-checks there, so concurrent
launches move a session once. Container
names carry the same hash, so colliding sets no longer clash on `--name`.
Ledger records written before the move keep the old key as their `project_set`.

**Session commands** remove only directories that carry `.projects`, take an
exact key only as one path component, and `resolve_projects` refuses a project
that resolves to `/`, so `--all` no longer removes a rootless install's app tree
and no key resolves outside the data dir.

**The migration, the key move and the running check run in `riotbox-core`.**
The defences above are the bash's, ported with the same messages, return codes
and resulting trees. Where a mechanism changed, or the port added a check, it
is listed here with what it does and does not cover
([docs/dev/riotbox-core.md § Differences from the bash it replaced](docs/dev/riotbox-core.md#differences-from-the-bash-it-replaced)).

- Moves still run `mv -T --`, not `rename(2)` from Go, so the window between
  the check and the move is the bash's. A legacy dir swapped for a link after
  the check is moved as the link, and the check after the move discards it.
  An entry that must go is removed with `unlink(2)`, which removes a link
  itself and fails, as `rm -f` did, when a directory has been swapped in.
- Whether a legacy dir holds anything is decided by opening it with
  `O_DIRECTORY|O_NOFOLLOW`. A FIFO or link swapped in after the `lstat` makes
  that open fail at once and counts as no data, so it can neither hang every
  later launch of the session behind `.migrate.lock` nor have a link's target
  listed. As before, a container can make RiotBox forget a failed entry by
  emptying or replacing its legacy dir; nothing is imported when it does.
- A path whose `lstat` fails with anything but "does not exist" (`EACCES` on a
  parent, say) counts as present, so a move that needs an absent destination
  refuses. The bash's `[[ -e || -L ]]` took such a path as absent. This only
  turns some moves into refusals.
- Names a container chose, the entries under a migrated `overlay/`, are printed
  through `scripts/lib/terminal-clean.jq` in the migration's warnings and the
  headroom notice, or as `(name not shown)` when `jq` is missing or fails. The
  bash printed them raw, so a planted name could send escape sequences to the
  user's terminal. Paths in paste-ready commands are quoted as
  `LC_ALL=C printf %q` quotes them.
- Resolving a path for the running check follows at most 40 links, Linux's
  `MAXSYMLINKS`, then fails, and the check fails closed. A link that grows the
  path it expands to (`q -> q/../q`) made GNU `realpath -m` loop forever, so a
  container with a read-write mount could plant one under a mount source or a
  session path and hang `session-migrate`, the key move and the overlay
  commands. They now refuse instead, until the link is removed. No path the
  kernel can open needs more than 40 links.
- `riotbox-core migrate-key` refuses a `--legacy-key` that is empty, `.`, `..`
  or contains `/`, before touching anything. The bash never passes one; the
  check stops a direct caller of the binary from pointing the move at the data
  dir itself or outside it.
- The `.migrate.lock` descriptors Go holds are close-on-exec, so no child
  process keeps a lock after `riotbox-core` exits, and a `flock` error other
  than contention fails the command instead of waiting.

`tests/session-state.venom.yml` plants relative, absolute and dangling links at
every legacy and new path and at `.projects`, and covers the migration record;
`tests/agents.venom.yml` fails any agent whose `host_sync` mounts from inside
the session dir; `tests/sync-claude-settings.venom.yml` covers links re-planted
at Claude's targets; `tests/session-commands.venom.yml` runs the session
commands against a real rootless install, including planted `.projects` entries.
The Ginkgo specs in `internal/migrate` give each symlink and race defence of the
migration and the key move a spec that fails when the defence is removed.

A separate, container-side fix on the same branch: `json_write_atomic`
(`scripts/lib/json-write.sh`), which the in-container setup scripts use to
rewrite agent configs, reads the target's mode through a link (`stat -L`), so
rewriting a linked config no longer leaves a 0777 file.

What remains:

- **The contents of each mounted subdirectory are still container-controlled.**
  Host code that reads them reads what the container left, including a link
  placed inside a mounted dir (for example `overlay/<name>/upper`). Each reader
  treats them as untrusted: `riotbox overlay-accept` is covered in
  [Overlay accept](#overlay-accept); `riotbox tokscale` passes a scan root
  (`projects/`, `opencode-data/`, `opencode-data/storage/message`,
  `pi-agent/sessions`) only when it resolves to exactly that path under the
  session's own dir, so a link at any component of it keeps the root out. A
  link swapped in after that check, or one inside a root, is still followed,
  but tokscale only reads and shows the numbers to you; `riotbox git-ai` is
  described in [git-ai daemon and attribution
  store](#git-ai-daemon-and-attribution-store).
- **A running session can make another launch abort.** If it writes into a
  synced entry while a second launch of the same project replaces that entry,
  the second launch's rename fails and it stops with `changed during sync`. That
  fails closed — nothing is written through a link — but it is a false alarm
  the user has to retry.
- **A second launch empties a running opencode session's config.** When a host
  `~/.config/opencode/` exists, every launch of a project `rm -rf`s the
  `opencode-config/` copy and renames a fresh one into its place. A first
  session still running has that directory mounted: the removal deletes every
  file it sees there — its merged opencode config and the Context Mode plugin
  shim — and leaves it a deleted directory in which no new file can be
  created. The Context Mode store is not in it: it lives in the state
  directory's `context-mode/`, which the sync never replaces. Files it already holds open stay usable, but what it
  writes to them is lost.
  Pi and Claude replace individual entries inside a directory that stays, so
  their running sessions see the new copies instead. This is a data-loss and
  availability issue, not a path to the host.
- **A future migration entry gets one import window.** When a release appends a
  pair to `entries` in `internal/migrate/migrate.go`, the first launch or overlay command of
  each session after the upgrade imports whatever is at that legacy path — which
  a container may have planted. The same holds for every entry of a session not
  launched since before this release, at its first launch or overlay command
  afterwards. The planted-link checks above still apply; what is imported is
  container-written content, not a redirect. Deleting `riotbox-state/<key>` by
  hand while the session dir remains deletes its `.migrated` record too, so it
  reopens the window for every entry at that session's next launch or overlay
  command. Each `riotbox session-migrate` run is one more window for the
  entries still recorded as failed, opened by the user.
- **The migration's move is atomic only on one filesystem.** If `riotbox/` and
  `riotbox-state/` are on different filesystems — the user symlinked one of
  them, or a key dir, to another disk (`ensure_real_dir` checks only the last
  component, so this is allowed) — `mv -T` becomes copy-then-delete. An
  interrupted move leaves both copies, either of which may be incomplete (GNU
  `mv` copies the whole tree before deleting the source, so an interruption
  while deleting leaves the old copy partial); the next run warns once, records
  the entry as done and leaves both, and the session runs on the new copy,
  possibly incomplete, until the user repairs it ([README § Upgrading](README.md#upgrading-from-a-release-that-kept-state-in-the-session-directory)).
  `riotbox session-migrate` may move over an empty new dir. On one filesystem
  `rename(2)` refuses if that dir has filled since the check. Across
  filesystems `mv` removes the empty dir and copies the legacy tree into a new
  one at that path, so anything written there during the copy ends up mixed
  with the legacy data. The bash had the same window.
- **A project that is an ancestor of the data dir exposes all of it.** Choosing
  `$HOME`, `~/.local` or `~/.local/share` as a project bind-mounts
  `riotbox/` and `riotbox-state/` read-write at `/workspace`: every session's
  directories, `backups/` and, on a rootless install, the app tree whose scripts
  run on the host; the Context Mode ledger root goes the same way. RiotBox
  refuses only `/` as a project. Not prevented, by the user's choice: every
  launch and `riotbox mounts` warn on stderr, naming each data root the
  project contains, then continue. `warn_projects_containing_data` compares
  real paths, so a root reached through a symlink is caught when the project
  holds the link, any directory on the way to it, or its target;
  [README § Session state directory](README.md#session-state-directory)
  describes the warning.
- **Mountpoint files** for nested binds of host files — `~/.claude/.credentials.json`
  in the session dir, `opencode-data/auth.json` and `pi-agent/auth.json` (and
  `mcp-auth.json`) in the state dir — are created by podman under the mount
  source, but podman resolves mount *destinations* inside the container, so a
  link there does not redirect a host path.

### Overlay accept

The overlay upper is the session container's `/mnt/overlay`, so every name, file
type and link in it is chosen by the session. `riotbox overlay-accept` and
`riotbox overlay-reject` (`scripts/overlay.sh`) refuse while any created,
running or paused container can write this overlay dir (asked through
`riotbox-core overlay-scan`) (releases up to v0.5.3
set no label; a container with the `riotbox.session` label counts when a read-write mount overlaps it either way; any other container only when a read-write mount source is that directory or inside it, so a toolbox or distrobox container mounting `/` does not count), and
when the engine cannot list or inspect them; any other container with a
read-write mount overlapping the project, labelled or not (a toolbox mounting
`$HOME`, say), is named in a warning, because it can change the project during
the apply. `overlay-accept`
renames the upper to a private snapshot (`overlay/<name>.accepting.<pid>`),
asks the engine again, validates every entry and the project path it lands on
before the review and again after the confirmation, refuses unless both match
exactly, never follows a link in the snapshot or the project, refuses control
characters in names, FIFOs, sockets, devices and malformed whiteouts, strips
setuid/setgid bits, and checks each copied entry. A killed accept leaves the
snapshot, which `riotbox overlays` lists and which blocks the next overlay
launch until it is put back.

Residual risks (stated in the header of the accept code and in
[README § Overlay mode](README.md#overlay-mode-podman-only)):

- **An open handle defeats the snapshot.** A process that already holds a
  directory or file open inside the upper — a container started between the
  check and the rename — can still change the
  bytes of a regular file between the review and its copy; the review lists
  names, not contents.
- **The apply itself is not atomic.** Another session on the project can change
  the project while the apply runs, after the second validation.

## Headroom compression cache (opt-in feature)

When `RIOTBOX_HEADROOM=1`, headroom's reversible-compression cache (CCR) stores
uncompressed originals of everything the agent sent to the model — tool
outputs, file contents, conversation history — in the session's state
directory on the host (`riotbox-state/<session>/headroom`). This is the same
sensitivity class as the `.claude` transcripts in the session directory, but it is a second,
independent copy with its own retention behavior. The compression proxy
binds localhost inside the container network namespace and exposes no
ports. For opencode, riotbox starts that proxy itself and then hands the
launch to `headroom wrap opencode --no-proxy`, which points the providers at
the proxy via `OPENCODE_CONFIG_CONTENT` in the launched process's environment
and writes a `headroom` provider block into the container-side merged
`opencode.jsonc`. Handoff happens only after the proxy passes a readiness
check, and the config write is discarded when the merged file is regenerated
at the next container start (the host copy is never modified). Unlike the
mechanism it replaced, this one does override a baseURL the user set — the
provider is named in a notice on stderr, and the traffic still reaches that
endpoint, forwarded by the proxy.

riotbox starts the proxy itself, for both agents, rather than letting
`headroom wrap` do it, because wrap writes into the working directory, which
for a single project is the bind-mounted checkout — the one host path in
this flow that riotbox otherwise leaves alone. `wrap claude` writes
`.claude/settings.local.json` (with the proxy's `ANTHROPIC_BASE_URL` and a
`SessionStart` hook that runs `headroom wrap selfheal`) and lock, marker and
owner files beside it; `wrap opencode --memory` appends to `AGENTS.md`. The
claude helper (`agents/claude/headroom-exec.sh`) sets the routing env for the
launch itself and registers headroom's MCP retrieve tool at user scope, in
the session's `~/.claude.json`; opencode's still hands off to
`wrap opencode --no-proxy`, whose writes are all under `--memory`. The
proxy's memory DB also defaults to the working directory, so the agent
wrapper exports `HEADROOM_MEMORY_DB_PATH=~/.headroom/memory.db`, inside the
state-dir mount. Failure learning (`--learn`) is off (`--no-learn`): it
writes learned patterns into `CLAUDE.local.md` or `AGENTS.md` in the
project, files the next agent run on the host reads, and has no setting
that points it elsewhere. A sandboxed run with the pinned headroom and a
stub agent leaves the project byte-identical for both agents.
The helpers reuse a listener on the proxy port only when its `/livez`
answers as a healthy headroom proxy, so an unrelated dev server there (such
as `wrangler dev`, which also defaults to 8787) never gets the agent's API
traffic or credentials. That check is not an authentication boundary:
anything running in the container is already inside the session's trust
domain, so a process that answers `/livez` first gains nothing it could not
already read.

Releases before this left those files in checkouts; the README lists them
under "Headroom leftovers from older releases". In overlay mode they went to
the overlay upper. `overlay-accept` never applies a top-level `.headroom/`,
the memory older releases wrote there, in either direction
(`OVERLAY_KEPT_NAMES` in `scripts/lib/overlay-ignore.sh`), so memory cannot
leak into the checkout by being accepted along with real changes.
Headroom's usage telemetry is disabled image-wide
(`ENV HEADROOM_TELEMETRY=off`).

## CodeGraph index

CodeGraph's per-project index lives at `<project>/.codegraph/` — inside the
project tree, because CodeGraph supports renaming that directory but never
relocating it. It stores verbatim source, symbol names, and call edges for
every indexed file, so it is the same sensitivity class as the project itself
and is removed with it. Under `RIOTBOX_OVERLAY=1` that changes: the project is
read-only at `/mnt/lower` and the index is written into the overlay upper
directory *inside the session's state directory*, so `riotbox session-remove` and
`riotbox session-reset` do delete it along with everything else there.
`session-reset all` skips a session that a running container can write, and every session when the container engine cannot answer; it also skips a session with pending overlay changes unless asked, with an unreadable overlay tree counting as pending. Both checks run again just before each removal, because the confirmation prompt can wait, and a short window remains. Age and project filters fail closed the same way: a tree or record that cannot be read never matches. Removal deletes a session's contents before the markers that make `reset` find it, so a failed removal leaves a session that can be retried.
CodeGraph writes a `.gitignore` inside the index directory ignoring the whole
tree, and riotbox's managed `.git/info/exclude` block lists `.codegraph/` as a
second layer, so an index never reaches a checkpoint snapshot.

An index changes retrieval efficiency, not reach: the agent can already read
every file in the project, and the index only lets it do so in one query
instead of many. riotbox registers no MCP server for CodeGraph (see below), so
nothing runs persistently on its behalf — but a `codegraph` command still
leaves something behind it. The sync daemon is spawned detached, in its own
process group, and listens on a **Unix domain socket** (mode 0600) with a
300-second idle timeout. The socket normally sits inside `.codegraph/`, but
when that path would exceed `UNIX_PATH_MAX` CodeGraph falls back to a hashed
name under the container's temp directory. No TCP port is opened and nothing
leaves the container, but the daemon outlives the command that started it: the
idle timeout, or the container exiting, is what reaps it.

Indexing is never started automatically — a session only prints a reminder
naming `codegraph init` for a project that has none — so no project is indexed
without an explicit decision.

riotbox does not run `codegraph install`. It used to, once per session, and that
installer writes considerably more than an MCP entry: into the session
`~/.claude/settings.json` it adds `mcp__codegraph__*` to `permissions.allow`
**and a `UserPromptSubmit` command hook that runs `codegraph prompt-hook` on
every prompt**, and it appends a marker-fenced CodeGraph block to
`~/.claude/CLAUDE.md` and to `~/.config/opencode/AGENTS.md`. None of that ever
reached the host, but it deserved the explicit mention it had here: riotbox
otherwise refuses to sync a host `settings.json` precisely because it can carry
hooks, and this was a third-party installer writing one. The wiring is gone as
of issue #20 — the server conflicted with Context Mode, and the CLI covers the
same ground — so what remains in this section is the cleanup.

That cleanup is not optional, because two of those artifacts outlive the image
that wrote them. The hook and the `mcp__codegraph__*` entry went into a
persistent session directory that nothing regenerates. The `mcpServers` entry
riotbox relocated into the session `.claude.json` is normally overwritten from
the host at every launch, but there is no host copy to overwrite it on a machine
where the user authenticated inside the container. Leaving either in place used
to cost a command that no longer exists; now that the CLI is still installed, a
surviving MCP entry starts a working second server instead.
`codegraph_strip_session_wiring` and `codegraph_strip_mcp_entry` in
`container/codegraph-setup.sh` therefore run on **every** session rather than
only one that finds no binary on `PATH`. All three removals match the exact
shapes the installer writes — its hook command, its `mcp__codegraph__*`
permission string, and an MCP entry of the shape it registers — so a hook,
permission, or `codegraph` server you narrowed yourself survives: a hook wrapped
in your own command, a permission naming a single tool, a server entry carrying
extra arguments. **What none of them can do is tell the installer's shape from
an identical one you wrote.** A `codegraph` server left at CodeGraph's own
default, or that same wildcard permission, is indistinguishable from riotbox's
and is removed with it — and the message reporting the removal will attribute it
to an earlier image. The direction is fail-closed — configuration is lost, never
widened — but the loss recurs rather than happening once: both strips run at
every session start, and `agents/claude/sync-settings.sh` re-copies a host
`.claude.json` into the session ahead of them, so an entry left at the default
shape is taken back out on every launch. Narrowing it is what makes it survive,
and there is no flag that suppresses either strip. It is called out for the same
reason the by-key deletion below is. Deleting the session directory clears
all of it too, and `CODEGRAPH_NO_PROMPT_HOOK=1` still makes a hook a no-op at
runtime without removing it.

The installer's other two artifacts are prose, and only one of them is reliably
regenerated. `agents/claude/sync-settings.sh` copies a host `~/.claude/CLAUDE.md`
over the session copy every launch and deletes the session copy when there is no
host file, so a CodeGraph block in it goes either way. The opencode
`AGENTS.md` block has no such guarantee: `agents/opencode/sync-settings.sh`
refreshes the session config only when the host has a `~/.config/opencode`
directory, and `agents/opencode/setup.sh` writes `AGENTS.md` only when none is
present. A user without that host directory therefore keeps whatever an earlier
image appended, indefinitely. That is accepted residue rather than a third
stripper: the block is inert prose describing `mcp__codegraph__*` tools no image
registers any more, it cannot put a missing command on the critical path the way
the prompt hook could, and deleting the session directory clears it.

Nothing about an indexed session goes out to the network. Telemetry is off in
all three layers CodeGraph honors — `DO_NOT_TRACK=1` from the entrypoint (which
also disables its update check), `ENV CODEGRAPH_TELEMETRY=0` image-wide, and a
stored opt-out written at build time to `~/.codegraph/telemetry.json`. That
opt-out generates a random `machine_id` which is therefore baked into the image
and shared by every container built from it; it carries no host-identifying
data and is never transmitted, because all three layers short-circuit before
any send path. The build asserts `CODEGRAPH_NO_DOWNLOAD=1 codegraph version`,
which rules out the npm launcher's first-run bundle download ever firing inside
a session.

## Checkpoint snapshots and the backup store

Before every read-write session, `libexec/checkpoint.sh` snapshots each project
into `refs/riotbox/checkpoints/<timestamp>` and pushes that ref, together with
every branch and tag, into a bare store under
`${XDG_DATA_HOME:-~/.local/share}/riotbox/backups/`. The snapshot is assembled
in a throwaway index and sealed with `git commit-tree`, so it writes no branch,
no tag, and no worktree or index state — but it captures the *content* of
everything `git add -A` sees: tracked, staged, unstaged and untracked files
alike.

That capture is the exposure. The managed `.git/info/exclude` block narrows it.
It keeps out runtime artifacts (`.headroom/`, `.codegraph/`,
`.claude/settings.local.json`, `CLAUDE.local.md`, `venom*.log`), dependency and
build trees (`node_modules/`, `.venv/`, `target/`, `vendor/`, and similar), and
the secrets it can name — `.env`, `.env.*`, `*.pem`, `*.key`, `id_rsa*`,
`id_ed25519*`, `.npmrc`, `.netrc`, `*.p12`, `*.pfx` — and a project's own
`.gitignore` keeps out whatever it lists. See `_MANAGED_BLOCK` in
`libexec/checkpoint.sh` for the current list.

What remains is narrower than "nothing excludes secrets", but it is not
nothing, and it fails in two specific ways:

- **The block is a denylist, not a secret scanner.** It excludes filenames it
  was told about. A credential in a file it cannot name — `config.local.yaml`,
  `secrets.json`, `terraform.tfvars`, a `.env` renamed to `env.local` — is
  still copied verbatim into the snapshot ref and into the bare store.
- **It applies to untracked files only.** A *tracked* `.env` is captured with
  its edits on every launch, exactly as it was before the block existed. That
  asymmetry is deliberate — it is what makes an aggressive exclude list safe,
  because no pattern can drop committed work out of the safety net — but it
  means committing a credential once puts it in every future snapshot.

Whatever does land there persists for as long as the snapshot does, long after
the file itself is deleted from the project. The backup root and every store
under it are `chmod 700` on every run, which is a permission boundary against
other local users, not a reason to treat the store as safe to hand anywhere.
`riotbox checkpoint-prune` is the supported way to delete snapshots from the
project, and it deliberately never writes to the store — a store copy is
removed by deleting the store.

Isolation of the store rests on two things. It sits outside every bind mount,
so the agent has no path to it; and it is cloned with
`--no-hardlinks --dissociate`, so it shares no object files with the project
and borrows nothing from a third repository via `objects/info/alternates`.
Both matter, and the second was not always true — see
[the decision record](docs/dev/decisions/checkpoint-snapshots-refs-not-tags.md)
for the measurement showing that a default `git clone --bare` shares inodes
with the source, so a write inside `<project>/.git/objects` corrupted the
"isolated" backup in place. Stores created by a RiotBox older than that change
are still hardlinked; the README's upgrade note explains how to force a fresh
clone.

## Context Mode store and wiring

Context Mode is opt-in (`RIOTBOX_CONTEXT_MODE=1`) and off by default. When
enabled it changes what a session holds on disk and what it puts on the critical
path, in the ways set out below. The `~/.context-mode` mount exists whatever the
toggle, and is filled only when a context-mode plugin runs.

**The store holds verbatim tool output, and it persists per session.**
context-mode 2.x writes command results, file contents and fetched pages to one
SQLite database per project, `~/.context-mode/projects/<key>/context.db`,
whichever agent runs it, where `<key>` is a hash of the project's git common
directory. It reads none of the `CONTEXT_MODE_DIR` or `CONTEXT_MODE_PLATFORM`
pins 1.x honoured, and RiotBox exports none of them. `~/.context-mode` is a
read-write bind mount of the session's `<state-dir>/context-mode`: the store
carries the same sensitivity as a session transcript, outlives the container,
and goes with `riotbox session-reset` or `session-remove`. Only that mount
places it. 2.2.12 also takes `CONTEXT_MODE_DATA_DIR` as its whole data root, so
`context_mode_setup` unsets any value that reached the container before an
agent starts. Context Mode's 1.x stores are left in place in the session's
other mounts, unread, until the user deletes them. Upstream prunes on its own
as well — sources not read for 30 days, and whole projects idle for 14 days with
no live server owning them. Concurrent runs of one session share the store, and
each sees the other's server PIDs from a different PID namespace, so one run can
take another's live server for dead and prune under it; what goes is still only
what upstream's retention rules select, including its 500 MB per-project cap.
This is accepted and open: RiotBox does not share a PID namespace to close it.
See [the 2.x migration record](docs/dev/decisions/context-mode-2x-migration.md).

**Starting a session reaches no network, by construction.** Context Mode's
self-installing commands are `context-mode upgrade`, which runs
`npm i -g context-mode` from the registry, and `context-mode setup`, which
rewrites each agent's config for a global install. Invoking either per session
would swap pinned, reviewed code for whatever is published, inside a container
that has the user's project mounted read-write, and would break
`RIOTBOX_NETWORK=none`. Neither is ever invoked. The `ctx_upgrade` tool only
prints the agent's own update command.

Everything fetched is fetched at image build time: the npm package at
`CONTEXT_MODE_VERSION`, installed with `npm ci --ignore-scripts` against the
committed `container/context-mode-package-lock.json`. The Claude Code plugin is
that same package — there is no separate clone. A session only writes a
registry entry naming the resulting path.

That pin has the same limit the release-asset digests elsewhere in the image
have: the lockfile's integrity hash was transcribed from one resolution, so it
catches a published tarball changing afterwards, and cannot notice a release
that was already compromised at the moment of transcription.

**The lockfile covers the whole install.** context-mode 2.x has no runtime
dependencies and no install scripts. The layer installs with
`--ignore-scripts` and fails if the package ever declares a dependency, so the
one integrity hash covers every byte it installs. The `better-sqlite3` prebuilt
binary 1.x fetched from GitHub outside the lockfile is gone with it: 2.x uses
Node's own `node:sqlite`.

One further limit, accepted:

- **A host-installed `context-mode` plugin is excluded from the host-plugin
  copy** rather than merged. A host tree has been through neither the pinned
  install nor the interpreter rewrite, and `plugin_setup` lets host entries win
  every other merge, so without the exclusion a session would silently run
  whatever the host had.

  The exclusion is bounded, and the bound is deliberate. It applies only where
  this session will actually register the staged tree — the feature on and an
  image carrying a tree that declares its version. With the toggle off, or on an
  image built before the staging layer, the host copy is taken and enabled like
  any other host plugin, because it is then the only Context Mode the session
  has and it is the user's own install. So the pinned-and-reviewed guarantee
  above covers the tree RiotBox stages, not every `context-mode` that can end up
  running in a session.

**On opencode the same code runs inside the agent process, and that is a wider
blast radius for identical code.** The Claude path spawns a short-lived hook
process per matched tool call and one MCP child process, each a separate
process with a stdio boundary between it and the agent. The opencode path has
neither: riotbox writes one generated plugin file into
`~/.config/opencode/plugins/`, opencode loads it under its own embedded bun at
startup, and the adapter's default export runs in-process for the life of the
session. It registers the nine `ctx_*` tools directly rather than over MCP, receives
opencode's plugin input — including the `client` handle it uses to write to the
host's log — and its `tool.execute.before` hook sits on the path of every tool
call the agent makes, in the agent's own address space and with the agent's own
privileges. This is the same Elastic-2.0 package reviewed for the Claude path,
at the same pinned version, asserted by the same image build. Nothing about it
is more trusted than before; it simply has more reach if that trust is
misplaced, and there is no process boundary to fall back on. Pi's Context Mode
extension also runs inside the agent process, loaded from the `packages` entry
riotbox writes into `~/.pi/agent/settings.json`, and registers its `ctx_*`
tools in-process too. Sessions that want the narrower surface should
use `--agent=claude`, or leave the feature off.

**`plugins/` is a code-execution surface inside the session's state directory.**
opencode loads every file under `~/.config/opencode/plugins/` at startup, and
that directory lives in the bind-mounted opencode config copy. Write access there — on
the host under `~/.local/share/riotbox-state/<session>/opencode-config/plugins/`, or
from inside the container — is arbitrary code execution inside the agent process
on the next session start, whether or not Context Mode is enabled. The host's own
`~/.config/opencode/` tree is copied into that directory on every launch
(`agents/opencode/sync-settings.sh`), so a plugin file on the host runs inside
the container too. All of that is a property of opencode's plugin model rather
than of Context Mode; what Context Mode changes is that riotbox itself starts
writing into that directory, which is why the write is guarded.

The guard is a marker line: riotbox writes
`// riotbox-generated: context-mode shim — do not edit.` as the shim's first
line, refuses to overwrite a file at that path that does not carry it, and
deletes that path only when it does. **That protects a user's own plugin from
riotbox; it does not protect the session from a hostile writer.** Anyone who can
write the file can write the marker line above it. The controls that hold are
the ordinary ones on the session directory — host filesystem permissions, and
what the container can reach — plus `RIOTBOX_NETWORK=none` for what such code
could send anywhere. The marker is a correctness guard against riotbox
clobbering or deleting a file it did not create, and nothing more.

**The routing block the adapter injects is never written to disk.** On the
Claude path, what a session runs is reviewable after the fact: the hook commands
and the `mcpServers` entry sit in the staged plugin's `hooks/claude-code.json` and
`.claude-plugin/plugin.json`, the session's `installed_plugins.json` names the
tree they came from, and `cat` shows exactly what each one is. The opencode
adapter instead injects its routing instructions into the system prompt at
runtime,
through `experimental.chat.system.transform`, when it does not already find
them there. Nothing in the session config records that this happened or what
was injected — reading `opencode.jsonc` and the shim tells you the plugin is
loaded and nothing about what it puts in front of the model. Reviewing that
text means reading `opencode/plugin.js` in the installed package at the pinned
version.

**No traffic at startup; one version check, on demand.** context-mode 2.x
makes no request when its hooks, server or in-process adapters start. Upstream
lists every network call site in its README and enforces the list with a source
guard test. The one an agent can reach in RiotBox without fetching on purpose is
the version check in the `ctx_doctor` tool: one unauthenticated read of
`https://registry.npmjs.org/-/package/context-mode/dist-tags`, then
`git ls-remote` of the release tags if that fails. It runs only when the agent
calls `ctx_doctor`, carries no payload beyond the request, and fails soft when
unreachable — verified under `--network=none`, where the row reads "UNKNOWN"
after the 10 s timeout per source. There is no knob to disable it, and
`RIOTBOX_NETWORK=none` and `RIOTBOX_EGRESS=1` both block it. Context Mode honours no `DO_NOT_TRACK` and
ships no telemetry setting, because it collects no telemetry to switch off. The
other call sites are user- or agent-initiated: `ctx_index` fetching a URL it is
given, and the `upgrade` and debug-report commands RiotBox never runs.

**`CONTEXT_MODE_REQUIRE_SECURITY` is deliberately not set.** With it at `1`,
context-mode denies every Claude tool call when a Claude deny-rules file exists
but cannot be parsed. RiotBox runs Claude with `--dangerously-skip-permissions`
and writes no deny rules, so nothing it relies on is protected, while one
malformed project `.claude/settings.local.json` would make every call in the
session fail.

**Health is checked on RiotBox's own wiring, not `context-mode doctor`.** 2.x's
doctor exits 1 for any agent upstream's `setup` did not configure, which is every
agent in a RiotBox image, so it cannot gate a build or `riotbox doctor`.

**Wiring outlives the image, so it is unregistered or stripped rather than
documented away.** What a Claude session records is a *registration*: an entry
in its `installed_plugins.json` and `known_marketplaces.json` naming a
version-stamped path inside the image. The session directory outlives that
image, so a rebuild at a new version leaves the entry naming a tree that is gone,
and Claude Code surfaces the plugin and then fails to load every hook in it.
Both files are rebuilt from what is staged now at every session start, and where
the session has no usable staged tree — the toggle off, an image carrying no
tree, or a tree whose version cannot be read — `context_mode_plugin_unregister`
takes the entry out instead.

**What does not clear a stale entry is a session that cannot read or write those
two files.** Registration refuses both halves of one fact together, so a
`known_marketplaces.json` it cannot parse, build or write leaves the readable
registry beside it exactly as found: an entry naming a version-stamped path this
image does not carry, warned about on stderr and standing until a session that
can read and write both. Nothing else removes it, so a session whose only real
problem is one corrupt file keeps the dangling registration the rest of this
machinery exists to prevent.

The hand-authored wiring that predates the plugin is stripped on a wider trigger
than that. Releases before RiotBox adopted the plugin wrote six hook stanzas
into the session `settings.json` and an `mcpServers` entry into `.claude.json`,
and RiotBox still writes the opencode shim into the session `plugins/`
directory. `settings.json` is never synced from the host, so nothing regenerates
those stanzas; `.claude.json` is copied from the host at every launch, so a
stale MCP entry survives only on a host that has no `~/.claude.json` to copy.
That is the same trap CodeGraph's prompt hook set: a session wired by an image
that shipped the feature would keep spawning a missing binary on every matching
tool call, or keep loading a plugin that re-exports a path that no longer
exists. Each agent's `context_mode_strip` verb runs on the first session that
starts with the toggle off or the binary absent, and on any session that starts
with a different `--agent`, so a session directory never holds two agents'
wiring at once.

Two of the three removals prove ownership before deleting — a hook entry whose
command names the riotbox shim, a shim file carrying riotbox's marker line — and
leave anything else the user wrote. **The MCP entry is deleted by key, and that
key is upstream's server name rather than one riotbox owns**, so a user's own
entry under it goes with it, and the host copy above re-supplies such an entry
every launch to be deleted again every session. Riotbox cannot pick a different
name: it is the shape Claude Code derives for upstream's plugin, and the routing
table steers only toward tools carrying it.

**Licence.** Context Mode is Elastic Licence 2.0: source-available, not OSI open
source, and the only such component in the image. It is fetched from npm during
`riotbox build` on the user's own machine and is not redistributed in the rpm or
deb packages. Neither ELv2 limitation (no hosted/managed service, no
circumventing licence-key functionality) binds riotbox's usage — riotbox is a
local developer tool and the OSS package has no licence-key gate — but the
dependency is recorded here because a licence change upstream is a supply-chain
event for this image. See `docs/dev/decisions/context-mode-adoption.md`.

**Event bridge (1.x only).** context-mode 1.x forwarded hook events to a
platform URL when a `platform.json` existed under `~/.context-mode` or
`$XDG_CONFIG_HOME/context-mode`, and RiotBox shipped both directories
root-owned and read-only so the file could not appear. 2.x has no event bridge —
`platform.json` survives only as a 1.x leftover name its doctor reports — and
`~/.context-mode` is its data root, which has to be writable. The image
therefore no longer creates or locks either directory, and `riotbox doctor`'s
Context Mode probe (`scripts/lib/context-mode-probe.sh`) now checks the
opposite: that a mounted `~/.context-mode` is writable.

## git-ai daemon and attribution store

git-ai is **on by default** (`RIOTBOX_GIT_AI=0` opts out) rather than opt-in like
Headroom and Context Mode, so its surface is live in every session unless a user
turns it off.

**A new binary and its provenance.** `git-ai` is a static-PIE ELF pulled from a
GitHub release asset, pinned by version (`v1.7.7`) and per-arch SHA256 in the
`Containerfile` — the same download-then-verify shape venom and bun
already get, in place of upstream's own curl-to-shell
installer. The same limit applies as everywhere else in this image: the digest is
transcribed from upstream's own `SHA256SUMS` at review time rather than fetched
alongside the artifact, so it catches the bytes behind a fixed tag changing after
transcription. It cannot notice a release that was already compromised at the
moment of transcription.

**A long-lived daemon inside the session.** `install-hooks` starts a daemon that
owns two unix sockets (`control.sock`, `trace2.sock`) and several SQLite DBs —
`metrics`, `token-usage`, and `transcript` — under `~/.git-ai`, all on one bind
mount from the session's state directory (`riotbox-state/<session>/git-ai`). The
store is deliberately **not** shared with the host. `~/.git-ai`
holds `trace2.sock`, and a host that also runs git-ai natively names that exact
path in its own `~/.gitconfig`; a container that judged the host's daemon dead
would unlink and rebind the socket, breaking git-ai on the host. `~/.git-ai` also
cannot be relocated by configuration — only `HOME` moves it — so runtime state
(the sockets, the lock, the pid file) and durable state (the analytics DBs)
necessarily share one mount.

**The host-side report reads container-written stores.** `riotbox git-ai`
(`scripts/git-ai-riotbox.sh`) runs git-ai on the host against a copy of each
session store, and the store and its `.riotbox-version` stamp are both written
by the container. The stamp names a cache directory and a download URL, so a
traversal stamp could once make the host run a planted executable, and a
symlinked stamp made `--list` print any host file. The report now accepts only
a regular-file stamp holding a plain version, skips any session store that
contains a symlink, re-scans the private copy after copying and skips the store
if a link or special file appeared (a running container can still write it),
hands git-ai an empty `config.json` because git-ai takes settings such as the
git binary from it, and passes the text report through
`scripts/lib/terminal-clean.jq` (the full character set is in [Session state
directory](#session-state-directory)) so container-chosen names cannot drive the
terminal or read as something they are not. It reads only
`riotbox-state/*/git-ai`; a store an older release left in a session dir is
read after that project's next launch moves it.

**The Trace2 channel.** `install-hooks` adds a `[trace2] eventTarget =
af_unix:stream:$HOME/.git-ai/internal/daemon/trace2.sock` block to
`~/.gitconfig`, so every git invocation in the session streams its own activity
to that daemon — a new path by which git activity leaves git. Consequence for
testing: this project's convention of setting `GIT_CONFIG_GLOBAL=/dev/null` in
git-touching tests silently disables attribution, because Trace2 lives in the
global config that convention nulls out.

**Telemetry.** Upstream ships `telemetry_oss` enabled, `disable_version_checks:
false`, `disable_auto_updates: false`, and `feature_flags.daemon_log_upload:
true` by default. `container/git-ai-setup.sh` disables all four with `git-ai
config set` before `install-hooks` ever starts the daemon, so the daemon never
runs with the phoning-home defaults. The version check and the auto-update would
otherwise violate this image's offline-after-build rule outright.

**Prompt records travel in the repository.** Attribution lands in
`refs/notes/ai`, and the note's JSON body — schema `authorship/3.0.0` — carries a
`prompts` object alongside `sessions`, so agent conversation content can live in
the repository itself rather than only in a local store. Scoped accurately:
`refs/notes/*` is not pushed by default (`git push` ignores it absent explicit
configuration), upstream scans and redacts what it captures, and
`exclude_prompts_in_repositories` suppresses capture per repo for anyone who
would rather conversation content never land in a note at all.

**Operational hazard: two variables, not one, and subcommands that are not
read-only despite appearing to be.** git-ai reads `HOME` *and*
`CLAUDE_CONFIG_DIR` independently — the hook stanzas it writes into Claude's
`settings.json` follow `CLAUDE_CONFIG_DIR`, so overriding only `HOME` does not
contain where it writes. And some subcommands that look read-only are not:
`git-ai install-hooks --help` performs the real installation rather than
printing help text. Anyone probing git-ai from a shell has to sandbox both
variables and treat every subcommand as potentially mutating — this is a real
trap that has bitten this project twice.

## Forge credentials and the gh-glab flavor

The `riotbox-gh-glab` image adds the `gh` and `glab` CLIs. It is a separate image,
so nothing below applies to the base image, except the session-start strip of stale
MCP entries, which runs in every image.

**The tokens are not forwarded by default.** `GITHUB_TOKEN`, `GITLAB_TOKEN` and
`GITLAB_HOST` are absent from the agent-registry passthrough union and reach a
session only through `RIOTBOX_PASSTHROUGH_EXTRA_VARS`. Adding them to the default set
would put a user's forge credentials into every riotbox session, base image included.
Opting in per session keeps the blast radius at the sessions that asked for it.

**What a token grants is the user's decision and is not narrowed here.** A GitHub or
GitLab token reaches whatever its scopes reach, and an autonomous agent will use it
through the CLIs. Scope the token at the forge, as narrowly as the work allows — that
is the boundary that actually holds.

**Prompt injection is the live exposure, and it is not mitigated.** The CLIs pull
issues, pull requests, merge requests, comments and file contents into the agent's
context — text written by anyone able to open an issue on a repository the token can
read. That output is untrusted input. The agent runs with
`--dangerously-skip-permissions` (claude) or `permission = "allow"` (opencode) and
holds a credential that can write back. The controls that apply are the ones already
in this document — the container boundary, `RIOTBOX_NETWORK` where a session can
tolerate it, and a narrowly scoped token — plus the user's judgement about whose
repositories to point an autonomous agent at. Recorded as an accepted risk of the
feature.

**Stale MCP entries from earlier images are removed at session start.** Earlier
images could register GitHub and GitLab MCP servers in the session's Claude Code and
opencode config. The session-start strip (`agents/claude/forge-mcp.sh`,
`agents/opencode/forge-mcp.sh`) deletes only entries matching the exact shape riotbox
wrote, never deciding on the key name. An entry the user narrowed (`--read-only`,
`GITHUB_TOOLSETS`, a literal token, an extra header, a different endpoint) is left
alone. An entry written by hand that is identical in shape (same transport, same
command or `/api/v4/mcp` endpoint, and a single credential-variable reference)
cannot be told apart from riotbox's and is removed from the session copy; the host
file is never modified. The strip adds no credential value, rewrites the file only
when it removed an entry, and re-emits every other entry unchanged.

**Supply chain.** `gh` and `glab` come from EPEL and carry the distribution's
signatures, checked by `dnf`, at the cost of trailing upstream by a few releases.

## riotbox-core binary and release signing

`riotbox-core` (`libexec/riotbox-core`) computes session keys, and a key decides
which session directory, state directory and `riotbox.session` container label a
launch uses. It also moves and deletes session data (the state migration and
the key move) and decides whether a running container blocks a host command. A
substituted binary could point a launch at another project's session, import
container-written data as trusted state, or let a command change data a running
container still writes. How the binary arrives depends on the install path.

**Package installs** ship the binary inside the rpm or deb, under the same trust
as the rest of the package. The packages are not GPG-signed, and installing a
downloaded file (`dnf install ./riotbox-….rpm`, `apt install ./riotbox_….deb`)
checks no signature. Their authenticity rests on the user verifying
`checksums.txt` against `checksums.txt.sigstore.json` with `cosign verify-blob`
and then the package against `checksums.txt`, as described in
[docs/dev/riotbox-core.md § Verifying a release by hand](docs/dev/riotbox-core.md#verifying-a-release-by-hand).
Nothing enforces that step.

**`./install.sh --build`** compiles it from the checkout with the user's own Go
and `GOTOOLCHAIN=local`, so no toolchain is downloaded. The binary's provenance
is the checkout's.

**`./install.sh --binary`** downloads the release archive, `checksums.txt` and
`checksums.txt.sigstore.json` over HTTPS (`curl --proto '=https' --tlsv1.2`).
Authenticity comes from `cosign verify-blob`, pinned to the identity
`https://github.com/trevor-vaughan/claude-riotbox/.github/workflows/release.yml@refs/tags/v<VERSION>`
and GitHub's OIDC issuer. Integrity of the archive comes from its single line in
the signed `checksums.txt`; a list that names the archive twice is refused.
Only a regular file named `riotbox-core` is taken from the archive. All of this
happens in a temporary directory before the app tree is touched, so a failed
check leaves an existing install as it was. The installer refuses a cosign older
than 2.6.2 (2.x) or 3.0.4 (3.x): older releases cannot read the bundle format,
or lack the fix for GHSA-whqx-f9j3-ch6m. `VERSION` must be a semantic version
before it is put into a URL or an identity. Because `VERSION` changes only in
release commits, a git checkout must also be exactly the commit tagged
`v<VERSION>`, with no changes to tracked installed paths or Go sources;
otherwise a branch past the release would receive that release's binary and
compute keys by its rules. A tree that is not a git checkout is accepted.

**At run time** the bash refuses a binary whose `version` output is not the
install's `VERSION` (`scripts/lib/riotbox-core.sh`). That check catches a
mismatch, not tampering: a local attacker who can replace files in the app tree
can also replace the bash that does the checking.

**Running riotbox on its own checkout.** A developer who runs `bin/riotbox` from
a RiotBox checkout and points a read-write session at that same checkout gives
the container write access to `libexec/riotbox-core`. The file is gitignored, so
a replacement shows up in no `git status`, and the next host-side command runs
it. This is the same boundary the bash already has: that container can rewrite
`bin/riotbox`, `libexec/*.sh` and `scripts/`, which the host also runs. Installed
trees are out of the container's reach: nothing under `/opt/riotbox` is
mounted, and of the rootless tree at `$XDG_DATA_HOME/riotbox` only each
session's own subdirectory is. Use an installed `riotbox`, or
`RIOTBOX_READONLY=1`, when working on RiotBox itself. `RIOTBOX_OVERLAY=1` only
defers the write: `overlay-accept` applies the overlay unfiltered, so a replaced
`libexec/riotbox-core` reaches the checkout on accept unless it is spotted in
`overlay-diff` first.

**The release workflow is split so the signing identity stays narrow.** The
OIDC token is available to every step of a job with `id-token: write`, and
cosign keyless signing accepts it. `.github/workflows/release.yml` therefore
keeps the `publish` job, which signs, to a short fixed list: the SHA-pinned
actions `checkout`, `setup-go`, `cosign-installer` and
`attest-build-provenance`; a syft tarball checked against a sha256 hard-coded in
the workflow; `.taskfiles/scripts/changelog-section.sh` from this repository;
and `go tool goreleaser`, pinned in `go.mod` and verified by `go.sum`. It
releases exactly the pushed tag (`GORELEASER_CURRENT_TAG`). Everything else runs
in a `gate` job with a read-only token and no OIDC access: the unpinned `task`
install script, and the lint (golangci-lint, pinned in `go.mod`) and test runs,
which are there because `publish` does not need them. The `SECURITY` comment
above `publish` is the authoritative list.

**Residual risk.** Whoever can run this repository's release workflow at a tag
can publish a validly signed bad binary. The build provenance attestation
(`gh attestation verify`) records which workflow run built each artifact; it
does not prevent this.

## Yep Anywhere web UI (`riotbox anywhere`, opt-in)

`riotbox anywhere` runs [Yep Anywhere](https://github.com/kzahel/yepanywhere),
a third-party web UI, as the session's main command and publishes its port on
one host address (`RIOTBOX_ANYWHERE_BIND`, default `127.0.0.1:3400`), so a
phone browser can start and steer Claude Code and opencode in the container.
Design and the upstream gaps: `docs/dev/decisions/yep-anywhere.md`.

- **What the port grants.** Anyone who reaches the address and has the
  password can do anything the agent can: run commands in the container, read
  and write the mounted projects, and spend the session's model credentials.
  Nothing beyond that: the server runs inside the agent container, as the
  agent's user, with no capability, network or mount the agent lacks except
  its own data directory. It is not a shell on the host.
- **Exposure is chosen, not guessed.** The launch accepts only an IP literal
  (never a name it would resolve), defaults to loopback, and warns on
  `0.0.0.0`/`[::]` in any spelling (`[0::]`, `000.0.0.0`; malformed IPv6
  and IPv6 that embeds an IPv4 address are refused). Reaching it from a phone
  means either `riotbox hub` (below), which lets the session stay on loopback,
  or naming the LAN address in the user config. Refused with `RIOTBOX_EGRESS=1` (a port published from the
  internal network would not reach the host; a sidecar is planned) and with
  `RIOTBOX_NETWORK=none`. Yep Anywhere's own DNS-rebinding check (Host
  header must be localhost, private IPv4 or `*.ts.net`) stays on; the launch
  adds only the bind address to it (`ALLOWED_HOSTS`), never `*`.
- **Authentication and transport.** Yep Anywhere's own password login
  (bcrypt hash in `~/.yep-anywhere/auth.json`) and its self-signed HTTPS. The
  password is 24 random alphanumerics (~143 bits), generated on first use,
  printed once to the launching terminal (the container runs with
  `--log-driver=none`) and kept in clear in a host file (Password custody,
  below). It reaches `yepanywhere --setup-auth` in `YEP_AUTH_PASSWORD`, not
  on the argv, so it is never in the world-readable `/proc/<pid>/cmdline`;
  `/proc/<pid>/environ` is readable only by the same user and root, who can
  read the host password file anyway. Yep Anywhere removes the variable from
  its own environment. `--setup-auth` runs on first use or after a reset only
  (a launch that finds a non-empty `auth.json` and a password it did not just
  make skips it).
  The certificate is not issued by anything the phone trusts, so the first
  connection is trust-on-first-use; a network attacker
  present at that moment can intercept it. The data directory is a state-dir
  mount, so the certificate and the hash persist per project set.
- **Through the hub, one key.** A session `riotbox hub` fronts does not
  listen on the LAN; the hub does, on the session's port number. The hub signs
  the browser in to the session it opens (see `riotbox hub` below), so the hub
  token is the only key to it, not the first of two. Revoke it with
  `riotbox hub new-token`; every browser then needs the new link. The password
  still guards the session's loopback port against everything else on the host.
  The hub carries session traffic and holds the password, so a defect in it
  matters more than when it only linked. Yep Anywhere's loopback trust does not
  stand in for the password: the hub's requests are loopback, but `/api/ws`
  sits behind the login-cookie middleware, which has no loopback exemption.
- **Password custody.** The host launcher, not the container, makes the
  password (`anywhere_password`, `libexec/anywhere-lib.sh`) and keeps it in
  `<state dir>/anywhere-password`: mode 0600, directly in the state dir, which
  no container mounts (only its subdirectories are), written through a
  temporary file and renamed, and refused if it is not a regular file. The
  engine gets it as `-e RIOTBOX_ANYWHERE_PASSWORD`, by variable name, so the
  value is in the launcher's environment for the launch, and in the
  container's configuration (`podman inspect`), and not on the engine's argv.
  Both are readable only by the user who can read the file anyway. The
  container applies it with `--setup-auth` when it is new or `auth.json` is
  missing or empty, and unsets it before Yep Anywhere starts agents. Launches
  of one project set make or read it under the state dir's migrate lock, so
  they agree. A reset (`RIOTBOX_ANYWHERE_RESET_PASSWORD=1`) applies to sessions
  started after it; a running session of that project set keeps the old
  password until restarted. The agent can still read the password in its
  container, which grants nothing: it already controls its own Yep Anywhere.
  A project set from before this change gets a new password at its next launch.
- **The agent controls the server.** The agent shares the container, so it
  can stop the server, rewrite `auth.json`, or put its own listener on the
  port and phish the password. That password unlocks nothing the agent does
  not already hold, which is why this is accepted; do not reuse it elsewhere.
- **The agents still run through RiotBox.** Claude is started through the
  RiotBox wrapper (`CLAUDE_CODE_EXECUTABLE`), and the image deletes the Agent
  SDK's bundled Claude binaries so a regression fails instead of running an
  unwrapped Claude. opencode is the known gap: Yep Anywhere finds the real
  binary at `~/.local/bin/opencode` before PATH, so the wrapper (headroom
  wrapping) is skipped. opencode's own config, which carries the permission
  policy and the RiotBox prompt, still applies.
- **Supply chain.** Pinned by `container/yepanywhere-package-lock.json`
  (integrity hashes for all of its npm dependencies), installed with
  `--ignore-scripts`. The same limit as the other lockfiles applies: it
  catches bytes changing after review, not a release that was already bad.
- **Peer API.** Yep Anywhere's server-to-server `/v0` API (0.13.0) starts
  disabled: the launch sets `YEP_PEER_API_ENABLED=false` unless the caller
  set it, which also locks the toggle in its settings to that value.
- **Outbound traffic.** None at start. The update check against
  `updates.yepanywhere.com` is off (`YEP_UPDATE_CHECK=false`; the image pins
  the release). Features the user opens can contact
  `push.yepanywhere.com`, `api.github.com`, and,
  only if remote access is configured in its settings, the
  `relay.yepanywhere.com` relay. Do not enable remote access if the session
  must stay on the local network.

### `riotbox hub`

A host process (`riotbox-core hub`), not a container, listening on
`RIOTBOX_HUB_BIND` (IP literal; default `127.0.0.1:3399`).

- **What it shows and grants.** Project paths, start times and the URL of each
  running `riotbox anywhere` session, and a reverse proxy to each session it
  can listen for. Opening a session through it signs the browser in (below),
  so the token reaches every such session. Its sources are the engine's
  container labels and the host-only state dirs; it writes nothing but its own
  data dir.
- **Who sees it.** A request needs the 32-byte random token from the printed
  link, held afterwards as a `Secure`, `HttpOnly`, `SameSite=Strict` cookie,
  and a Host header that is the listen address or loopback (DNS rebinding).
  The token and the self-signed certificate persist in
  `$XDG_DATA_HOME/riotbox-hub` (0700, files 0600). `riotbox hub new-token`
  writes a new token file atomically and revokes every bookmark at once: the
  running hub reads the file on every request,
  so it needs no restart. A token file that is missing or unreadable matches
  nothing, so the hub refuses every request (it logs why, once) rather than
  admitting any. Anyone who can read that file, or the terminal it printed to,
  can see the list and open every session. On a terminal the link is also
  drawn as a QR code, which a camera can read from across a room or from a
  screen share; treat the screen as you would the link.
- **As a user service.** `riotbox hub install` writes
  `~/.config/systemd/user/riotbox-hub.service`, which runs
  `riotbox hub` with the `PATH` of the shell that installed it, so a
  directory on that `PATH` that others can write is a directory the service
  runs the container engine from. The unit also records `XDG_DATA_HOME`,
  `XDG_CONFIG_HOME`, `RIOTBOX_SYSCONF_DIR`, `RIOTBOX_CONTEXT_LEDGER` and
  `RIOTBOX_HUB_BIND` when set in that shell, since they decide where the token,
  the state and the configuration are read from. It refuses a value or RiotBox
  directory that a unit file would misread (a newline, `"`, `\` or `%`; and,
  for the directory, `$`, which systemd expands in `ExecStart=` even in quotes).
  The service restarts after a failure and adds no privilege: it runs as the
  user, with the same data directory.
- **What a container can do to it.** Labels are claims: an agent can set them
  on containers it starts with an engine socket (socket mode, already
  host-equivalent, CT-018), and an image's labels are copied onto every
  container run from it. So the hub lists a container only when its URL label
  is `https://<IP literal>:<port>`, without path, query or credentials, and the
  container really publishes Yep Anywhere's port (3400/tcp) on that address
  and port. A labelled image therefore cannot put a link to another host on
  the page. The session label is treated as one path element under the state
  root, so a crafted label cannot point it at another file. The page is
  rendered with `html/template` under a `default-src 'none'` content security
  policy.

- **One origin per session.** The hub listens on a port per session, the
  session's own port number, because the agent controls the JavaScript its
  session serves (it has passwordless sudo in the container that runs the
  server). On one shared origin that script could drive another session with
  that session's login or register a service worker that intercepts them all.
  A port is an origin, so scripts, storage and service workers stay apart as
  they did on direct ports. The upstream address always comes from the engine's
  list, never from the request.
- **Checks on a session port**, in order: the Host check, the hub token (any
  `riotbox_hub` cookie that matches, so a session cannot shadow it with a
  narrower `Path`; a miss is `401`), `Origin` equal to `https://` plus the
  Host when present, and `Sec-Fetch-Site` `same-origin` or `none` (or
  `same-site` only for a top-level navigation) when present. Ports are not
  sites, so another session's port is `same-site`, and a no-cors `GET` carries
  cookies but no `Origin`; the second check closes that. Refusals are `403`.
- **Certificate pinning.** The hub connects to a session over its self-signed
  HTTPS and accepts only a leaf equal, byte for byte, to the certificate in
  `<state dir>/yep-anywhere/https/self-signed-cert.pem`. That file is in a
  directory the container can write, so it is opened with `os.OpenRoot` and
  `root.OpenFile` (a symlink cannot leave the state dir), must be a regular file (opened
  non-blocking, so a FIFO cannot hang the hub), and is read up to 64 KiB.
  Anything else, or a mismatch, is `502` with no unpinned fallback. This
  keeps a different listener on the session's port from being proxied under
  the user's token; it does not stop the agent from replacing the certificate
  and the server together, which it controls anyway.
- **Signing in.** On a session port, for a top-level navigation only (`GET`
  with `Sec-Fetch-Mode: navigate`, or `Accept` containing `text/html` when
  there are no Sec-Fetch headers), the hub asks the session's
  `/api/auth/status` with the browser's own login cookie. If the session
  answers that auth is enabled and the browser is not signed in, the hub reads
  `<state dir>/anywhere-password` (opened with `os.OpenRoot`, non-blocking,
  regular file only, small cap), posts it to `/api/auth/login` and forwards the
  navigation with the resulting cookie, which it also hands to the browser
  (renamed as below). Both calls use the session's pinned transport, so the
  password goes only to the holder of the pinned certificate's key. Other
  requests are never signed in. A failure (no password file, login refused,
  status unreadable) is logged to the hub's stderr and the navigation goes on
  unchanged, so Yep Anywhere's own login page appears.
- **What signing in does not do.**
  - Any page open on the hub's host, another session's included, can make the
    browser load any session as a top-level `GET` navigation, and that
    session signs it in. The page cannot read the result (it is cross-origin)
    or frame it, and Yep Anywhere requires `X-Yep-Anywhere` for anything that
    changes state, which a navigation cannot set.
  - Logging out of Yep Anywhere through the hub does not stick: the next page
    load signs in again. To revoke access, rotate the hub token. A password
    reset does not end existing Yep logins (`--setup-auth` keeps them).
  - A signed-out page load creates a login entry in the session (after a
    bcrypt check). The hub reuses the login it made for a session for 10 s,
    and concurrent loads share one, so this is at most one entry per session
    per 10 s. It does not reuse a login the session has just refused from the
    browser itself (a logout): that browser gets a fresh login. A browser that keeps dropping its cookies, for instance after a
    cookie flood from a hostile session, still makes one per 10 s. This is a
    known limit.
- **Cookie isolation, and its limit.** Each session's `Set-Cookie` is renamed
  with a per-session prefix and loses its `Domain`; only that session's prefix
  goes back up, and the hub's own cookie never does. `Clear-Site-Data` is
  stripped from proxied responses because it acts on the whole host, every
  port, the hub's cookie included. Cookies are still shared by every port of
  a host for writing: a hostile session can shadow another session's login
  cookie (same name, longer `Path`, sent first) or flood the jar, and so log
  the browser out of other sessions. It cannot read them: the hub forces
  `HttpOnly` on every proxied cookie. That is denial of service, not
  access, and was equally true of sessions published directly.
- **Availability.** Each engine call is bounded by a 10 s timeout, and the
  hub keeps serving the last list when it fails, so a hung engine does not
  take the sessions down. A listener whose session has gone is closed at the
  next re-list, which runs every 15 s (an engine call may take up to 10 s) and
  sooner when a page load or lookup refreshes, so its port is free again.

## Egress proxy (opt-in feature)

With `RIOTBOX_EGRESS=1` the agent container is attached only to a per-session
podman `--internal` network and reaches the network through a per-session
Envoy proxy that allows HTTPS CONNECT to an allowlist of `host:port` pairs
(unless strict mode is on, the built-in `@registries` group and the active
agent's API hosts; the system and user `egress.conf`, which can name
built-in or user-defined host groups; and a live per-session overlay) and answers everything else
`403`, plain HTTP included, unless the session is permissive (below). Design and evidence: `docs/dev/egress.md`,
`docs/dev/decisions/egress-proxy.md`. In the data flow diagram this is the
egress proxy; without the flag the agent's HTTPS goes out directly.

- **Boundary.** `--internal` is enforced by routing only; a process with
  `CAP_NET_ADMIN` could add a route around the proxy. The agent runs with
  `--cap-drop=NET_ADMIN,NET_RAW`, its normal and nested capability sets lack
  `NET_ADMIN`, and the launch refuses, before any side effect: docker; socket
  mode; `RIOTBOX_NETWORK=none`; `RIOTBOX_EXTRA_ARGS` that could re-grant
  capabilities, change networks or expose a host root (`--privileged`,
  `--cap-add`, `--network`, `--net`, `--pod`, `--userns`, `--rootfs`,
  `--volumes-from`), or mount a host file unchecked (`--init-path`); and `RIOTBOX_EXTRA_ARGS` mounts whose host source is a
  Unix socket, or a directory (or a path that does not exist yet) that is,
  lies under, or is an ancestor of the user runtime dir (`/run/user/<uid>`,
  and `$XDG_RUNTIME_DIR` when absolute), where the rootless podman socket
  lives. A regular file there is allowed: it cannot carry a socket. A `--mount` with `volume-opt=` (which can bind
  any host path), `type=glob` or a quoted value is refused as uncheckable.
  The same mount check covers `mounts.conf` entries, project directories and
  credential files, so a `mounts.conf` line naming a socket or the runtime
  dir stops the launch.
  Verified by `tests/egress-e2e.venom.yml` on real podman, with a positive
  control, and by `tests/egress-launch.venom.yml` for the gate.
- **No DNS channel.** The internal network is created with `--disable-dns`
  and the agent runs with `--dns none`, so it has no resolver to send a
  query to (some aardvark-dns and CNI versions forward an internal network's
  queries upstream, which would carry data past the proxy). It reaches the
  proxy by name through an `--add-host` entry holding the proxy's address,
  read from the engine and accepted only as an IP literal. Only Envoy
  resolves names, through its external network. Verified by
  `tests/egress-e2e.venom.yml`: no `resolv.conf`, no outside name resolves,
  and no nameserver the agent could try answers, with a positive control.
- **Policy integrity.** Allowlist files are host-side, mounted read-only into
  the proxy only; wherever an agent mount reaches the user config dir
  (`riotbox ~`), the launch mounts it read-only and refuses what it cannot
  protect (see [Host config](#host-config-sourced-as-bash)). The
  per-session state root (`riotbox-egress/`, every session's live-reloaded
  `rds.json` and access logs) is writable by the host user, whom the agent
  runs as; wherever an agent mount reaches it (`riotbox ~`, a `mounts.conf`
  entry for `~/.local/share`, `RIOTBOX_EXTRA_ARGS`), the launch mounts an
  empty, root-owned tmpfs over it at that container path (`notmpcopyup`, so
  nothing is copied in), and refuses a mount of a file inside it or a `:O`
  `upperdir=`/`workdir=` in or above it (issue #48). With `RIOTBOX_NESTED=1`
  the agent holds `CAP_SYS_ADMIN` in a namespace where the mask is not
  locked and could unmount it, so there any mount that would need a mask is
  refused instead. With that, the agent cannot widen its running session's
  allowlist; the OS groups a later launch reads come from the install tree,
  which has its own exposure (see OS package mirrors). Verified by
  `tests/egress-e2e.venom.yml` on real podman. Entries are validated (RFC 1123 names, ASCII
  checked before case folding, or canonical IPv4 addresses and CIDRs; IPv6,
  leading zeros, hex, short and integer forms refused)
  before being serialised to Envoy JSON with `encoding/json`.
  `[inject]` rows decide where a real API key is sent, so they are read
  only from the two `egress.conf` files, which the agent cannot write;
  `policy.Resolve` refuses them in `session.conf`, which it could reach
  through a `riotbox ~` mount. A row's host is allowed with it, and
  deleting the row mid-session only takes the host away (`403`), so a
  session's key is never sent to a host it was not started with.
- **Strict mode and groups.** `strict` in either `egress.conf`, or
  `riotbox egress strict --enable` for one session, drops the implicit
  registries and agent hosts, so a session reaches only what is listed; the
  launch warns, without refusing, when that leaves out the agent's own API.
  Groups are named host lists resolved on the host before any value reaches
  Envoy, with the same validation as entries. Built-in group contents can
  change between releases. `@search` and `@docs` widen the reach of
  exfiltration the proxy cannot see into: a search query or a Q&A post
  carries whatever the agent writes in it. Claude's `@agent` includes
  `mcp-proxy.anthropic.com`, which carries the connectors the user added
  on claude.ai, so a session can read and act on those accounts (mail,
  files, calendars); `-mcp-proxy.anthropic.com` in `egress.conf` removes it.
- **Permissive mode removes the internet boundary, by design.** With
  `permissive = on` in either `egress.conf`, `RIOTBOX_EGRESS_PERMISSIVE=1`
  at launch, or `riotbox egress permissive --enable`, Envoy forwards every
  request the allowlist would refuse and logs it as `would-deny`. It
  provides no exfiltration control: any internet host, DNS-rebound names
  and arbitrary upstreams are reachable. Its reach is that of a session
  without `RIOTBOX_EGRESS`: the LAN and the host's non-loopback addresses
  (`host.docker.internal`, the network gateway's address), IP literals
  included; a name the hostlink routes do not match, such as one with a
  trailing dot, is forwarded like any other. What still holds: host
  loopback stays enforced (`host.containers.internal`, bare or with any
  port, is refused with `403` on every port the allowlist does not name,
  even when no entry names the host); the agent still has no `NET_ADMIN`,
  no resolver and no route but Envoy, so every request is logged; and the
  agent cannot turn the mode on. The setting lives in the two
  `egress.conf` files or the session overlay, which is in the masked
  state root (Policy integrity); `os.conf` and the plain lists refuse it. A provider
  host the allowlist does not cover is tunnelled, not intercepted, so no
  key is injected there. The agent is not told the session is permissive,
  and a warning prints at launch and at every change that leaves it so.
  The access log is untrusted: `riotbox egress log` opens it without
  following links, reads at most 1 MiB per line, and prints only printable
  ASCII, at most 256 bytes per field.
- **`permissive = deny` is a convenience, not a boundary.** With
  `permissive = deny`, `RIOTBOX_EGRESS_PERMISSIVE=deny` or
  `riotbox egress permissive --deny`, everything above holds, except that
  the explicit denies still in force (a `-entry` or `-@group` removal in
  either `egress.conf` that leaves the entry off the allowlist, and the
  session's `riotbox egress deny`s) get `403`. Precedence is allow, then
  explicit deny, then `would-deny`, so a deny never overrides an allow. A
  deny matches the request's name and port, not the server: any other name
  for the same server (a CNAME, a CDN or vanity name, a DNS-rebound name)
  or its IP literal is forwarded as `would-deny`, as is the same name on a
  port or scheme the removal does not cover (`-bad.example` is
  `bad.example:443` tunnels only, not plain `http://bad.example`). The
  spellings an upstream may still accept for a denied name, a trailing
  dot, a port with leading zeros, and any label characters under a denied
  wildcard, are refused. A denied IP entry also refuses leading zeros, a
  trailing dot and a zero-padded port, but RESIDUAL: it does not match hex
  or integer spellings of the address, and it covers tunnels only, so plain
  HTTP to a denied IP is forwarded as `would-deny`. Use it to keep a known
  host out of a discovery run, not to contain an agent: that needs the
  enforced allowlist.
- **A user-allowed range can include the host.** An IP or CIDR entry allows
  every address in it, which can include the container network's gateway or
  the host's LAN address. Those reach host services bound to 0.0.0.0 on any
  port, outside the per-port `host.containers.internal` allowlist. The
  guard refuses only 0.0.0.0/8, 127.0.0.0/8 and 169.254.0.0/16 and does not
  cover this; RESIDUAL, documented in the README (allow the narrowest
  range). IP entries come only from the user's own `egress.conf` files,
  session conf and `riotbox egress allow`, never an OS plugin or
  `agent.conf`, and match only a literal IP in the request, so a name
  resolving into a range gains nothing.
- **Denial text.** Every 403 the proxy sends carries a `text/plain` body and
  an `x-riotbox-egress: denied <authority>` header; a refused CONNECT's body
  names the session and the `riotbox egress allow` command, and the agent's
  system prompt says the same. The authority is chosen by the agent, the
  untrusted party, and reflected in the header and the body, so a
  prompt-injected agent can make the command it relays name a host of its
  choosing. The listener speaks HTTP/1 only (`codec_type: HTTP1`): with
  Envoy's default it also took cleartext HTTP/2, whose CONNECT passed
  `; $ ( ) ' &` and the other RFC 3986 sub-delimiters into the body's
  `riotbox egress allow` line. Checked against the pinned Envoy (1.40.1),
  an HTTP/2 connection is now refused with a bare 400, and an HTTP/1.1
  CONNECT whose target holds anything but letters, digits, `-`, `.` and
  `:` is refused with a bare 400 too, so a refused CONNECT's text holds
  only those. A plain-HTTP 403 still reflects the `Host` header, which may
  hold such characters, but its body holds no command. The text tells the
  user to check the host before running it.
  Neither holds a secret, and neither widens the allowlist by itself: only
  the user, on the host, can run the command. The prompt section names the session only after checking it is a
  session name, so it cannot carry forged prompt text.
- **Proxy hardening.** Digest-pinned upstream distroless image, non-root
  (keep-id), read-only rootfs, all capabilities dropped, no-new-privileges,
  no admin interface. Its log files are treated as untrusted by the host:
  opened without following links, regular files only, bounded reads.
- **Lifecycle.** The proxy is removed when the launch exits; INT and HUP are
  ignored during teardown. A proxy left by a killed launch is removed by the
  next egress launch's sweep, which spares any session whose owner is alive,
  in another PID namespace, or not provably dead, and any whose agent
  container still runs.
- **Credential injection.** A key in the provider table
  (`internal/egress/inject/providers.go`) reaches `riotbox-core` only over
  a pipe, is dropped from its environment before it runs the engine (and
  from the orphan sweep's, which runs before the placeholders are
  exported), and lives only in the 0600 files of a 0700 secrets dir on
  tmpfs, `<runtime>/riotbox-egress/<session>/secrets` (`$XDG_RUNTIME_DIR`,
  else `/run/user/<uid>`, each only when it is a 0700 directory the user
  owns on tmpfs; `state.RuntimeBase`), so it is kept on tmpfs and never
  written to persistent disk, unless the system swaps them out (use encrypted swap). With a key to inject and no such directory, the launch fails
  before creating anything. The directory is mounted read-only into the
  proxy alone, which runs with `--ulimit core=0` so a crash cannot dump the
  keys, and is deleted at teardown, on a failed start and by the sweep
  (after an hour idle when the session is gone; the sweep also removes
  secrets an earlier build left in the persistent state dir). The mount
  gate refuses any agent mount of the runtime dirs or an ancestor of them,
  so a broad project (`riotbox ~`) cannot expose the keys. The agent holds
  `riotbox-egress-placeholder`; the proxy terminates TLS for those hosts
  alone, while the allowlist allows them, with a per-session CA (30 days,
  critical name constraints for those hosts, every IP address excluded,
  private key never written) and overwrites the key's header. The
  upstream `Host` is pinned to the provider, so the key cannot be fronted
  to another domain. No log records request headers. The launch names
  every key that still enters the container, and refuses
  `RIOTBOX_EXTRA_ARGS` that would set an injected key (`-e`/`--env
  NAME=…`, any `--env-file`, any `--secret` with `type=env`) or share a
  PID namespace (any `--pid` but `private`): `launch.sh`, a host process,
  keeps the real keys in its environment for the session, which an agent
  in the host's PID namespace could read from `/proc/<pid>/environ`. Keys
  are read once at launch. Verified by `tests/egress-launch.venom.yml` (no key
  on any engine argv or environment, or in the agent), the
  `internal/egress` specs, and `task test:egress-e2e` against real
  podman and Envoy.
- **Residual risks.** Exfiltration to an allowed host remains possible (the
  proxy does not inspect TLS, except to the credential hosts). An allowed
  name, especially under a wildcard, can resolve to a loopback or private
  address (DNS rebinding, `*.nip.io` style names, a subdomain whose DNS
  someone else controls); Envoy then connects to it from its own network
  namespace, so the agent can reach whatever that namespace can route to:
  the host's LAN, pasta's mapping of the host itself, and link-local cloud
  metadata addresses, on any port the allowlist's name accepts. Name
  validation cannot prevent this; keep wildcards narrow. API keys in the
  provider table no longer enter the agent container (CT-012); other keys,
  keys whose base URL points elsewhere, and OAuth logins still do, and a
  hijacked agent can still spend an injected key's quota through the proxy.
  The launch's pass-through notice names the forwarded variables only: a
  key added by a bare `-e NAME` in `RIOTBOX_EXTRA_ARGS` enters unnamed, and
  a base URL set there is not seen by the injection decision (the agent
  sends the placeholder to it). A project that holds the egress state root
  (`riotbox ~`) gets a tmpfs mask over it (see Policy integrity), and the
  keys are not under that root in any case.
  A provider that reflected request headers in its responses would show the
  agent the real key; Anthropic and OpenAI, the two checked, do not reveal
  it (OpenAI echoes `sk-…****`); the other providers were not checked.
  Forwarded `HTTP(S)_PROXY` and `NO_PROXY` are always replaced by egress's
  values. With injected keys, a forwarded `NODE_EXTRA_CA_CERTS` is replaced
  too (`libexec/egress-lib.sh`) and `SSL_CERT_FILE`, `CURL_CA_BUNDLE` and
  `REQUESTS_CA_BUNDLE` are overwritten (`scripts/lib/egress-trust.sh`), so a
  corporate or TLS-inspection CA forwarded through any of them is not
  trusted: TLS-inspecting networks are unsupported in that mode. Envoy
  verifies upstream TLS only for the intercepted credential hosts; every
  other host is a tunnel the agent's own client verifies.
  `RIOTBOX_EXTRA_ARGS` is trusted user configuration and the gate guards
  against mistakes, not a hostile author; two gaps are known and accepted: a
  mounted directory outside the runtime dir that contains a Unix socket, and
  a pre-existing named volume created with a bind option, would each give
  the agent that socket's or path's reach undetected. Request logs
  (`access.log`) record requested hostnames and are kept, in a 0700
  directory, for at least 7 days after last use; the next egress launch
  after that deletes them.
- **OS package mirrors.** At session start the entrypoint, as root, rewrites
  the distro's repo config to its own HTTPS mirrors (`os/<ID>/`,
  `docs/dev/os-contract.md`), so the OS group (`@centos`, ...) can allow
  them. A rewritten dnf repo is no longer checked against its metalink's
  checksum; packages stay GPG-checked and TLS to the project's mirror stands
  in. apt sources are switched to HTTPS only when the image has a CA bundle;
  otherwise the rewrite is refused, never TLS verification disabled. The
  plugins run from the image's `~/.riotbox/os/`, which the agent's user owns,
  but they run before any agent starts, and that user already has
  passwordless `sudo`. Every rewrite refuses a file that resolves outside
  its root. On the host, each egress launch defines `@<ID>` from
  `${ROOT_DIR}/os/*/egress-hosts`, which lives in the install tree beside
  `libexec/` and has the same exposure: a session that can write that tree
  (`riotbox ~` over a rootless install in `~/.local/share/riotbox`, or a
  RiotBox checkout run on itself) can add hosts to an OS group for later
  launches that allow it. A running session keeps the `os.conf` snapshot
  taken at its launch, in the masked state root.
- **Host loopback.** An allowed `host.containers.internal:PORT` reaches the
  host's `127.0.0.1:PORT` by design: allowing a port exposes whatever
  listens there, and an `ssh -L` forward reaches its far end. The relay
  sidecar (`<name>-hostlink`, rootless podman on pasta) has no network the
  agent is on and is reachable only through Envoy's Unix socket. The relay
  accepts only a CONNECT to `host.containers.internal` on a port in the
  session's ports file, re-read per connection, and refuses everything if
  the file is malformed; Envoy has already checked the port. Wildcards never
  cover the name, and plain HTTP and `[inject]` rows for it are refused. The
  agent can read the session's `share/` dir (read-only: the ports list and a
  copy of the public `riotbox-core` binary) but nothing else of the state
  dir. Residual: `host.docker.internal`, podman's alias for the host's
  network address, is unchanged and goes through the forward proxy like any
  allowed name, so allowing it, or a wildcard covering it, exposes host
  services bound to non-loopback addresses.
- **The agent edits its session's own egress.conf.** `RIOTBOX_EGRESS_CONF`
  may point into a mounted project. An edit, or a new file at that path,
  would apply at the user's next `riotbox egress reload` or `--save`.
  Mitigation: the launch refuses when a read-write agent mount reaches the
  file (read-only and `:O` mounts are allowed), and refuses any reaching
  mount with `RIOTBOX_NESTED=1`, where `CAP_SYS_ADMIN` could remount it. A
  read-only bind of the file alone is not enough: the agent could rename a
  directory above it and recreate the file. Mounts are compared by real
  path, so a host bind mount that shows the same directory under another
  path, a named volume backed by a host directory, or a hard link to the
  file made beforehand inside a read-write mount is not detected (all
  user configuration; the agent cannot create a cross-mount hard link).
  The check covers the session's own mounts only: another session whose
  agent has a read-write mount over the file (for example `riotbox ~`)
  could change it. An overlay's `upperdir`/`workdir` that holds the file
  is refused like a read-write mount. The recorded path lives in the
  session's state dir, which the agent cannot reach (masked if a mount
  would show it).

## Host config (sourced as bash)

`$XDG_CONFIG_HOME/riotbox/config` and `$RIOTBOX_SYSCONF_DIR/config` are
bash that riotbox sources as the user: from `launch.sh`, `hub.sh`,
`preflight.sh`, `mount-projects.sh` and `detect-mounts.sh`. Whoever can write
one runs code as the user, and the agent runs as the user. Two controls
(`scripts/lib/host-config.sh`, maintainer notes in
[docs/dev/host-config.md](docs/dev/host-config.md)):

- **Vetted before sourcing.** `riotbox_config_vet` resolves each config the
  way the kernel does and refuses it when the real file, the directory
  holding it, or the directory holding any link on its path is owned by
  someone other than the user or root, or is group/other-writable. It also
  refuses a non-regular file, a file with other hard links (writable through
  another name, which no path check sees) and a relative `XDG_CONFIG_HOME`, and warns
  when the user config is readable by others.
- **Protected from the agent's mounts.** For a read-write mount above the
  config's real directory (`riotbox ~`), `config_protect_mounts` pins each
  directory the path passes through (a bind onto itself, so it cannot be
  renamed) and mounts the config directory read-only. It refuses a
  read-write mount of that directory or anything in it, a read-write mount
  holding a link on the path, an overlay `upperdir`/`workdir` that could
  hold the path, any reaching mount under `RIOTBOX_NESTED=1`, `--privileged`
  (unless set false) or `--cap-add` `SYS_ADMIN`/`ALL` or a quoted `--cap-add`
  value, which cannot be checked (the agent could unmount the pins), a
  `--mount` it cannot parse (quoted field, `volume-opt`, `type=glob`) and a
  link loop. Verified on podman by `task test:config-e2e`.
- **Residual risks.**
  - The owner/mode checks cover the file, its directory and the directory
    holding each link on the path, not every ancestor directory.
  - The vet and the source are separate steps. A change in between is
    possible only by someone the checks already trust: the user or root.
  - `--volumes-from`, named volumes and `--rootfs` are not inspected, so
    they can still expose the config.
  - Docker accepts the emitted flags in principle; only podman is verified.
  - The system config directory is out of scope: it is root-owned in a real
    install, and the mount protection covers the user config only.
  - With `riotbox ~` read-write the agent can already edit `~/.bashrc` and
    similar files that run as the user. This is defense in depth for
    riotbox's own config, not a boundary for the home directory.
  - TOCTOU: `config_protect_mounts` resolves a mount source, and podman
    mounts it later. A concurrent session's agent with write access to a
    parent of that source could swap it for a link in between.
    `egress_mask_data` and `egress_guard_conf` share the window. Closing it
    needs passing the resolved sources to podman and verifying `st_dev` and
    `st_ino` in the container. Not done.
  - `--pid=host`, or joining another container's PID namespace, in
    `RIOTBOX_EXTRA_ARGS` may let the agent reach the host's filesystem
    through `/proc/<pid>/root`, around the pins. This depends on the LSM.
    Not verified, not refused.

## Findings

---

### 🟠 RIOTBOX-20260312-001: Supply chain compromise via unpinned curl-to-shell installers in the Containerfile and setup scripts

**Severity:** High &nbsp;|&nbsp; **Risk Score:** 15 (L3 × I5) &nbsp;|&nbsp;
**Status:** Accepted

#### System Context

- **Service:** Image Build Pipeline
- **Affected components:** Containerfile, setup.sh, .github/workflows/test.yml
- **Attack surface:** Supply Chain

#### Evidence

- **Source:** manual
- **Rule / Check ID:** N/A
- **CVE ID:** N/A
- **Locations:**
  - `/workspace/Containerfile:41` — `curl -sfL
    https://raw.githubusercontent.com/aquasecurity/trivy/main/contrib/install.sh
    | sh -s -- -b /tools/bin`
  - `/workspace/Containerfile:47` — `curl -sSfL
    https://raw.githubusercontent.com/anchore/grype/main/install.sh | sh -s --
    -b /tools/bin`
  - `/workspace/Containerfile:53` — `curl -sSfL
    https://raw.githubusercontent.com/anchore/syft/main/install.sh | sh -s -- -b
    /tools/bin`
  - `/workspace/Containerfile:59` — `curl -sL https://taskfile.dev/install.sh | sh
    -s -- -b /tools/bin`
  - `/workspace/Containerfile:87` — `curl -fsSLo /tmp/venom
    "https://github.com/ovh/venom/releases/download/${VENOM_VERSION}/venom.linux-${ARCH}"`
    followed by `sha256sum -c -` (line 88) — already mitigated: version-pinned
    release asset, SHA256 verified before use
  - `/workspace/Containerfile:132` — `curl -fsSLo /tmp/git-ai
    "https://github.com/git-ai-project/git-ai/releases/download/${GIT_AI_VERSION}/git-ai-linux-${ASSET_ARCH}"`
    followed by `sha256sum -c -` (line 133) — already mitigated: version-pinned
    release asset, SHA256 verified before use
  - `/workspace/Containerfile:1195` — `curl -fsSLo /tmp/bun.zip
    "https://github.com/oven-sh/bun/releases/download/bun-v${BUN_VERSION}/${ASSET}.zip"`
    followed by `sha256sum -c -` (line 1197) — already mitigated: version-pinned
    release asset, SHA256 verified before use
  - `/workspace/Containerfile:1232` — `curl -fsSLo /tmp/jsonschema.zip
    "https://github.com/sourcemeta/jsonschema/releases/download/v${JSONSCHEMA_VERSION}/${NAME}.zip"`
    followed by `sha256sum -c -` (line 1234) — already mitigated: version-pinned
    release asset, SHA256 verified before use
  - `/workspace/Containerfile:435` — `curl -fsSL
    https://raw.githubusercontent.com/nvm-sh/nvm/v${NVM_INSTALLER_VERSION}/install.sh
    | bash`
  - `/workspace/Containerfile:456` — `curl -LsSf https://astral.sh/uv/install.sh |
    bash` (and line 458, the `UV_TOOL_VERSION`-pinned variant)
  - `/workspace/Containerfile:472` — `curl --proto "=https" --tlsv1.2 -sSf
    https://sh.rustup.rs | sh -s -- -y --default-toolchain
    "${RUST_DEFAULT_TC}"`
  - `/workspace/Containerfile:497` — `curl -sSL https://get.rvm.io | bash -s
    stable`
  - `/workspace/Containerfile:962` — `curl -fsSL https://opencode.ai/v2/install
    | bash -s -- --no-modify-path` (added after the assessment; gated by
    `container/opencode/smoke.sh`)
  - `/workspace/setup.sh:142` — `sudo sh -c 'curl -sL
    https://taskfile.dev/install.sh | sh -s -- -b /usr/local/bin'`
  - `/workspace/.github/workflows/test.yml:36` — `curl -sSfL -o
    /usr/local/bin/hadolint
    https://github.com/hadolint/hadolint/releases/latest/download/hadolint-linux-x86_64`
    (accepted 2026-08-03 — see Mitigations)

#### Asset & Security Criteria

- **Business asset:** Integrity of the container image and all projects
  processed by it
- **IS asset:** Container image build artifacts and toolchain binaries
- **Criteria violated:** Integrity, Availability

#### Misuser Profile

- **Actor:** Supply chain attacker (compromised upstream repository or CDN)
- **Motivation:** Inject malicious code into developer environments via poisoned
  install scripts or binaries
- **Capability required:** High -- requires compromising a GitHub repository,
  CDN, or DNS for an upstream project

#### Threat Classification

- **Spoofing**: ✓ — Attacker can spoof a legitimate install script by
  compromising the upstream hosting (GitHub raw content, CDN, or DNS)
- **Tampering**: ✓ — Tampered install scripts execute arbitrary code as the
  build user, modifying the container image contents
- **Repudiation**: ✗ — Build logs capture the download URLs but not the content
  served, so tampering evidence is limited
- **Information Disclosure**: ✓ — A compromised installer could exfiltrate
  build-time environment variables or host-introspected data from build.sh
- **Denial Of Service**: ✓ — A poisoned installer could corrupt the image,
  causing all RiotBox sessions to fail
- **Elevation Of Privilege**: ✓ — Malicious code runs as root (in the tools
  stage) or as the llm user, and could embed persistent backdoors in the
  image

#### Preconditions (Vulnerabilities)

- At least one upstream install script hosting endpoint (GitHub raw,
  taskfile.dev, astral.sh, get.rvm.io, sh.rustup.rs) is compromised or MITMed
- The image is rebuilt, pulling the compromised script

#### Attack Path

**Primary:**
1. Attacker compromises an upstream repository or CDN hosting an install script
   (e.g. trivy, grype, syft, taskfile, nvm, uv, rustup, rvm)
2. Developer runs 'task build' or 'riotbox build', triggering Containerfile
   build
3. Containerfile fetches the compromised install script via curl and pipes it to sh
4. Malicious code executes during image build, embedding a backdoor in the
   container image
5. All subsequent RiotBox sessions run the backdoored image, giving the attacker
   code execution inside the container with access to bind-mounted project files
   and credentials

**Attack chaining:**
- Enabled by: ['RIOTBOX-20260312-005']
- Enables: ['RIOTBOX-20260312-010']

#### Attack Sequence

```mermaid
%%{init: {'theme': 'base'}}%%
sequenceDiagram
  autonumber
  actor Attacker as Supply Chain Attacker
  participant Upstream as Upstream Repository
  participant Build as Containerfile Build
  participant Image as Container Image
  participant Session as RiotBox Session

  Attacker->>Upstream: Compromise install script or binary
  rect rgb(255, 80, 80)
    Note over Build: Vulnerability: no integrity check
    Build->>Upstream: curl -sfL install.sh | sh
    Upstream-->>Build: Malicious install script
    Build->>Image: Backdoor embedded in image layers
  end
  Image->>Session: All sessions use compromised image
  Session->>Session: Attacker has code execution in container
```

#### Impact

**Likelihood:** Medium — Requires compromising a well-maintained upstream
project (trivy, grype, nvm, rustup, etc.), which is a non-trivial but documented
attack vector. The image is rebuilt infrequently (not on every session start),
limiting the exposure window. However, 9+ separate curl-to-shell invocations in
the Containerfile multiply the attack surface. The TODO(security) comments in the
Containerfile indicate the maintainer is aware but has not yet implemented
mitigations.

**Technical:** Arbitrary code execution during image build. The tools stage runs
as root; the runtime stage curl-to-shell commands run as the llm user (UID
1000) with passwordless sudo. A backdoor embedded at build time persists across
all container sessions.

**Business:**
- Financial: Compromised developer workstation could lead to IP theft or supply
  chain attack on downstream projects
- Regulatory: N/A -- no regulated data, but compromised developer environments
  are a reportable incident in many organizations
- Operational: All RiotBox sessions compromised until image is rebuilt from
  clean sources
- Reputational: Tool positioned as security sandbox would itself be the attack
  vector

**If not remediated:** Every container session runs with a potentially
backdoored image. The attacker gains persistent access to all projects processed
through RiotBox, including the ability to modify source code, steal API keys,
and exfiltrate credentials.

#### Mitigations

**Preventive controls:**
- **Pin base image to digest and all install scripts to commit SHA or versioned
  URL with checksum verification** _(effort: M)_ → step 3: Replace each curl|sh
  with a two-step download-then-verify pattern: (1) Download to a temp file, (2)
  verify SHA256 against a pinned hash, (3) execute only if hash matches. The
  base image is deliberately not digest-pinned: it floats on the `stream10` tag
  so each rebuild takes the current compose's security fixes. For tools
  with published checksums (trivy, grype, syft), verify them. For venom (no
  published checksums), compute and pin a self-managed SHA256. Done for venom
  and bun — each fetches a version-pinned release asset and
  verifies it against a SHA256 recorded in the `Containerfile` before use; bun
  takes its digests from the `SHASUMS256.txt` upstream publishes per release
  rather than self-computing them, and reaches the binary directly instead of
  through `https://bun.sh/install`. Example for
  trivy: RUN curl -sfL -o /tmp/install-trivy.sh
  <https://raw.githubusercontent.com/aquasecurity/trivy/v0.58.2/contrib/install.sh>
  && \
    echo "<expected-sha256>  /tmp/install-trivy.sh" | sha256sum -c && \
    sh /tmp/install-trivy.sh -b /tools/bin
- **Use multi-stage build with COPY --from=tools to isolate download stage**
  _(effort: L)_ → step 4: Already partially implemented (tools stage exists).
  Ensure no curl|sh commands run in the runtime stage. Move nvm, uv, rustup, and
  rvm installations to a dedicated builder stage or use pre-built binaries with
  checksum verification.

**Detective controls:**
- **Image SBOM generation and vulnerability scan on every build** _(effort: S)_
  → step 4: Add a post-build step that runs syft and grype against the built
  image: syft riotbox:latest -o spdx-json | grype --fail-on high.
  Integrate into the Taskfile build task.
- **Reproducible build verification** _(effort: M)_ → step 3: Log SHA256 of
  every downloaded artifact during build (add sha256sum after each curl
  download). Compare against known-good hashes in CI.

#### Compliance Mapping

- OWASP Top 10 A06:2021 - Vulnerable and Outdated Components —

#### Risk Treatment

- **Decision:** Accept
- **Rationale:** riotbox is a single-user developer workstation image that its
  user builds locally on demand with `riotbox build`; nothing in the
  repository publishes the image or deploys it as a service. The floating
  installers (trivy, grype, syft, task, nvm, uv, rustup, rvm, OpenCode) pick up
  upstream security fixes on every rebuild. Pinning each would add a manual
  version-and-digest bump per tool per release, a maintenance cost the
  maintainer judged larger than the risk reduction for well-maintained
  upstreams fetched over HTTPS; the same reasoning covers the taskfile
  installers in `setup.sh` and the CI workflows. Compensating controls:
  fetches use HTTPS and, with the exceptions of task and rvm, `curl -f`, all
  under `bash -o pipefail`; trivy, grype, syft, and task install in the
  separate `tools` stage and only `/tools/bin` is copied into the runtime
  image (Containerfile:393), whereas nvm, uv, rustup, and rvm run in the
  runtime stage as the `llm` user. Tools that ship release binaries rather
  than an installer are version-pinned and SHA256-verified before use (venom,
  bun, git-ai, jsonschema). At runtime the agent runs in a rootless podman
  user namespace, with an opt-in egress proxy (`RIOTBOX_EGRESS=1`).
- **Authority:** Project maintainer, 2026-10-27
- **Residual risk score:** 15 (L3 × I5) — unchanged; the compensating controls
  above do not lower the score on paper
- **Review date:** Next threat-model refresh, or immediately if an upstream
  installer or registry named here is reported compromised

#### Ticket

**Pin all curl-to-shell installers to versioned URLs with SHA256 verification**

_Not scheduled: risk accepted 2026-10-27 (see Risk Treatment)._

The Containerfile and setup scripts use 9+ curl-to-shell patterns that download and
execute install scripts from upstream sources without integrity verification.
This creates a supply chain attack surface where a compromised upstream could
inject malicious code into the container image.

**Steps to reproduce:**
1. Inspect Containerfile lines 41-59 and 435-497 for curl|sh patterns
1. Inspect setup.sh line 142 for curl|sh with sudo
1. Inspect .github/workflows/test.yml lines 36-37, 43, and 65 for curl downloads
   without checksum verification
1. For each, verify no SHA256 or GPG signature check exists between download and
   execution

**Acceptance criteria:**
- [ ] Every curl download in the Containerfile verifies a SHA256 checksum before
  execution
- [ ] setup.sh curl-to-shell includes checksum verification
- [ ] CI workflow downloads include checksum verification
- [ ] A CHECKSUMS file or equivalent is maintained in the repository for all
  pinned versions

**Labels:**
**Assignee team:**

---

### 🟡 RIOTBOX-20260312-007: Shell, resume, and audit entry points bypass pre-session backup mechanism

**Severity:** Medium &nbsp;|&nbsp; **Risk Score:** 8 (L2 × I4) &nbsp;|&nbsp;
**Status:** Remediated

#### System Context

- **Service:** Session Management
- **Affected components:** bin/riotbox, libexec/launch.sh,
  libexec/run.sh
- **Attack surface:** Application

#### Evidence

- **Source:** manual
- **Rule / Check ID:** N/A
- **CVE ID:** N/A
- **Locations:**
  - `/workspace/bin/riotbox:309` — the `shell` verb: runs
    `${LIBEXEC}/checkpoint.sh` then `exec "${LIBEXEC}/launch.sh" bash`
  - `/workspace/bin/riotbox:315` — the `resume` verb: runs
    `${LIBEXEC}/checkpoint.sh` then `exec "${LIBEXEC}/resume.sh"`
  - `/workspace/libexec/checkpoint.sh:734` — `for dir in
    "${PROJECT_DIRS[@]}"; do` (moved from `libexec/run.sh`, which now delegates
    to `checkpoint.sh` at line 65)

#### Asset & Security Criteria

- **Business asset:** Recoverability of developer project source code
- **IS asset:** Git repository state and project file integrity
- **Criteria violated:** Availability, Integrity

#### Misuser Profile

- **Actor:** Compromised or malfunctioning LLM inside the container
- **Motivation:** Accidental or malicious destruction of project files and git
  history
- **Capability required:** Low -- the LLM has full shell access with write
  privileges

#### Threat Classification

- **Spoofing**: ✗ — No identity component
- **Tampering**: ✓ — Project files can be modified or deleted without a
  pre-session checkpoint to restore from
- **Repudiation**: ✓ — Without a checkpoint tag, the exact pre-session state
  cannot be determined
- **Information Disclosure**: ✗ — Backup gap does not expose information
- **Denial Of Service**: ✓ — Loss of project files or git history without backup
  means no recovery
- **Elevation Of Privilege**: ✗ — Backup mechanism does not affect privileges

#### Preconditions (Vulnerabilities)

- Developer uses 'riotbox shell', 'riotbox resume', or 'riotbox audit' instead
  of 'riotbox run'
- The LLM or manual session performs destructive operations on the project

#### Attack Path

**Primary:**
1. Developer runs 'riotbox shell' to open an interactive RiotBox session (or
   'riotbox resume' to continue a previous session)
2. bin/riotbox invokes launch.sh directly, bypassing run.sh's backup logic
3. No checkpoint commit, tag, or bare-clone backup is created
4. LLM or user performs destructive git operations (force-push, reset --hard,
   branch deletion) or deletes project files
5. No backup exists to restore from; data loss is permanent

**Attack chaining:**
- Enabled by: ['None']
- Enables: ['None']

#### Attack Sequence

```mermaid
%%{init: {'theme': 'base'}}%%
sequenceDiagram
  autonumber
  actor Dev as Developer
  participant CLI as bin/riotbox
  participant Run as run.sh
  participant Launch as launch.sh
  participant Backup as Backup Logic
  participant Container as Container

  Note over Dev,Container: riotbox run (protected path)
  Dev->>Run: riotbox run "prompt"
  Run->>Backup: checkpoint + tag + bare clone
  Run->>Launch: launch container

  Note over Dev,Container: riotbox shell (unprotected path)
  Dev->>CLI: riotbox shell
  rect rgb(255, 80, 80)
    Note over CLI,Launch: No backup step
    CLI->>Launch: launch container directly
  end
  Launch->>Container: RW mount, no checkpoint
```

#### Impact

**Likelihood:** Medium — Requires user to use shell (interactive) and decline
the session branch prompt. The user is present during shell sessions and can
manage recovery manually. However, the lack of automatic backup is not
explicitly documented in the README.

**Technical:** run.sh creates a checkpoint commit, tags it, and pushes to a
local bare backup repo (~/.local/share/riotbox/backups/) before launching the
container. shell, resume, and audit call launch.sh directly without this step.
Note: audit.sh sets RIOTBOX_READONLY=1, so the project mount is read-only and
destruction is not possible via audit.

**Business:**
- Financial: Loss of uncommitted work or project history could require
  significant rework
- Regulatory: N/A
- Operational: Unrecoverable project damage from interactive sessions
- Reputational: Tool claims backup safety but provides it inconsistently

**If not remediated:** Interactive shell and resume sessions operate without
backup protection. A destructive LLM session via 'riotbox shell' has no safety
net.

#### Mitigations

**Preventive controls:**
- **Extract backup logic into a shared function and call it from all entry
  points** _(effort: S)_ → step 3: Move the checkpoint/backup logic from run.sh
  (lines 46-75) into a shared script (e.g. scripts/checkpoint.sh). Source it
  from run.sh, and add calls in bin/riotbox for the shell and resume verbs
  (before launch.sh is invoked). Skip backup for audit since it mounts
  read-only.

**Detective controls:**
- **Warn when launching without backup** _(effort: S)_ → step 2: Add a check in
  launch.sh that prints a warning if no checkpoint tag exists for the current
  session: 'echo "WARNING: No pre-session backup created. Run riotbox run for
  backup protection." >&2'

#### Compliance Mapping

- OWASP Top 10 A05:2021 - Security Misconfiguration —

#### Risk Treatment

- **Decision:** Mitigate
- **Rationale:** Extracted checkpoint logic into shared
  `libexec/checkpoint.sh`; wired into the shell, resume, and
  nested-shell verbs in `bin/riotbox`. Audit is exempt (read-only mount).
  Backup logic is now shared, not duplicated.
- **Residual risk score:** 2 (L1 × I2) — all RW entry points now checkpoint
- **Review date:** 2026-03-12

#### Ticket

**Apply pre-session backup to all entry points (shell, resume)**

Only the 'run' entry point creates a pre-session backup checkpoint. Shell and
resume sessions mount projects read-write without creating a backup, leaving no
recovery path for destructive LLM sessions.

**Steps to reproduce:**
1. Run 'riotbox shell' on a project directory
1. Inside the container, run: git reset --hard HEAD~5
1. Exit the container
1. Check ~/.local/share/riotbox/backups/ -- no backup exists for this session

**Acceptance criteria:**
- [ ] All RW entry points (shell, resume) create a checkpoint before launching
- [ ] Audit entry point is exempt (read-only mount)
- [ ] Backup logic is shared, not duplicated

**Labels:**
**Assignee team:**

---

### 🟡 RIOTBOX-20260312-008: Host .npmrc auth tokens baked into container image via build.sh config copy

**Severity:** Medium &nbsp;|&nbsp; **Risk Score:** 12 (L3 × I4) &nbsp;|&nbsp;
**Status:** Remediated

#### System Context

- **Service:** Image Build Pipeline
- **Affected components:** scripts/build.sh, Containerfile, .dockerignore
- **Attack surface:** Supply Chain

#### Evidence

- **Source:** manual
- **Rule / Check ID:** N/A
- **CVE ID:** N/A
- **Locations:**
  - `/workspace/scripts/build.sh:348` — `strip_and_copy "${HOME}/.npmrc"
    ".npmrc" '(_authToken|_auth|_password)='` (was `copy_if_exists`; the helper
    now strips credential lines)
  - `/workspace/Containerfile:672` — `COPY --chown=llm:llm configs/
    /home/llm/`
  - `/workspace/.dockerignore:1` — `# Never bake secrets or host identity into
    the image`

#### Asset & Security Criteria

- **Business asset:** Private npm registry authentication tokens
- **IS asset:** npm _authToken credentials in .npmrc
- **Criteria violated:** Confidentiality

#### Misuser Profile

- **Actor:** Anyone with access to the built container image
- **Motivation:** Extract npm auth tokens to access private registries or
  publish malicious packages
- **Capability required:** Low -- tokens visible by inspecting image layers or
  running the container

#### Threat Classification

- **Spoofing**: ✓ — Stolen auth tokens allow impersonating the developer on npm
  registries
- **Tampering**: ✓ — Write access to private registries could allow publishing
  tampered packages
- **Repudiation**: ✓ — Actions taken with the stolen token appear to come from
  the legitimate developer
- **Information Disclosure**: ✓ — Auth tokens are baked into a permanent image
  layer, extractable by anyone with image access
- **Denial Of Service**: ✗ — Not the primary concern
- **Elevation Of Privilege**: ✗ — Registry tokens do not grant host or container
  privilege escalation

#### Preconditions (Vulnerabilities)

- Developer's ~/.npmrc contains _authToken for a private registry
- Developer runs 'task build' (build.sh copies .npmrc into configs/)
- The built image is shared or stored where others can access it

#### Attack Path

**Primary:**
1. Developer runs 'task build'; build.sh copies ~/.npmrc (containing _authToken)
   to configs/.npmrc
2. Containerfile COPY configs/ /home/llm/ bakes .npmrc with auth token into a
   permanent image layer
3. The image is pushed to a registry, shared, or left accessible on the host
4. Attacker extracts the token via 'podman history' layer inspection or 'cat
   /home/llm/.npmrc' inside a container

**Attack chaining:**
- Enabled by: ['None']
- Enables: ['None']

#### Attack Sequence

```mermaid
%%{init: {'theme': 'base'}}%%
sequenceDiagram
  autonumber
  participant Host as Host ~/.npmrc
  participant Build as build.sh
  participant Ctx as configs/.npmrc
  participant Docker as Containerfile COPY
  participant Image as Image Layer

  Host->>Build: Contains _authToken=npm_xxxxx
  rect rgb(255, 80, 80)
    Note over Build,Ctx: No token filtering
    Build->>Ctx: cp ~/.npmrc configs/.npmrc
    Ctx->>Docker: COPY configs/ /home/llm/
    Docker->>Image: Token baked into permanent layer
  end
```

#### Impact

**Likelihood:** Medium — Many enterprise developers have .npmrc files with
_authToken for private registries (GitHub Packages, npm Enterprise,
Artifactory). The .dockerignore excludes .env, credentials, secrets, and
.gitconfig but does NOT exclude .npmrc. The build.sh comment says "never
secrets" but the .npmrc copy is not filtered for auth tokens.

**Technical:** npm _authToken values are plaintext credentials. Once baked into
an image layer, they persist even if the file is deleted in a later layer. The
token grants authenticated access to the private registry.

**Business:**
- Financial: Compromised private registry access could enable supply chain
  attacks on internal packages
- Regulatory: Credential exposure may be a reportable security incident
- Operational: Token must be rotated after exposure is detected
- Reputational: N/A

**If not remediated:** Every image built by a developer with a private .npmrc
bakes auth tokens into a permanent image layer.

#### Mitigations

**Preventive controls:**
- **Strip auth tokens from .npmrc before copying into build context** _(effort:
  S)_ → step 1: In build.sh, filter .npmrc before copying: grep -v '_authToken'
  ~/.npmrc > configs/.npmrc. Or only copy registry URL lines. Alternatively, add
  configs/.npmrc to .dockerignore and mount .npmrc at runtime instead.
- **Add .npmrc to .dockerignore** _(effort: S)_ → step 2: Add 'configs/.npmrc'
  to .dockerignore. This prevents the token from being baked into the image.
  Mount the .npmrc at runtime via a read-only bind mount if registry access is
  needed in the container.

**Detective controls:**
- **Scan built images for embedded credentials** _(effort: S)_ → step 2: Run
  'trivy config' or a custom check against the built image to detect _authToken
  patterns in image layers.

#### Compliance Mapping

- OWASP Top 10 A07:2021 - Identification and Authentication Failures —

#### Risk Treatment

- **Decision:** Mitigate
- **Rationale:** `build.sh` now uses `strip_and_copy()` to filter
  `_authToken`, `_auth`, and `_password` lines from `.npmrc` before
  copying into the build context. Registry URLs and non-credential
  config are preserved. Auth tokens for private registries should be
  supplied at runtime via bind mount instead.
- **Residual risk score:** 3 (L1 × I3) — novel credential patterns
  could bypass the grep filter, but standard npm auth fields are covered
- **Review date:** 2026-03-12

#### Ticket

**Prevent .npmrc auth tokens from being baked into container image**

build.sh copies the host .npmrc into configs/ without stripping auth tokens. The
Containerfile then COPYs it into the image. Add .npmrc to .dockerignore or strip
_authToken lines before copying.

**Steps to reproduce:**
1. Ensure ~/.npmrc contains an _authToken line
1. Run 'task build'
1. Inspect configs/.npmrc -- verify it contains the _authToken
1. Run the container: cat /home/llm/.npmrc -- token is present

**Acceptance criteria:**
- [ ] .npmrc auth tokens are never baked into the image
- [ ] Either .npmrc is excluded from build context or tokens are stripped
- [ ] Registry access (if needed) uses runtime mount instead

**Labels:**
**Assignee team:**

---

### 🟡 RIOTBOX-20260312-009: Unpinned npm global installs with postinstall hook execution in the Containerfile

**Severity:** Medium &nbsp;|&nbsp; **Risk Score:** 10 (L2 × I5) &nbsp;|&nbsp;
**Status:** Accepted

#### System Context

- **Service:** Image Build Pipeline
- **Affected components:** Containerfile
- **Attack surface:** Supply Chain

#### Evidence

- **Source:** manual
- **Rule / Check ID:** N/A
- **CVE ID:** N/A
- **Locations:**
  - `/workspace/Containerfile:703` — `npm install -g @mermaid-js/mermaid-cli &&
    mmdc --version` (only when `RIOTBOX_DIAGRAMS=1`; still unpinned)
  - `/workspace/Containerfile:1090` — `curl -fsSL https://claude.ai/install.sh |
    bash && claude --version` (Claude Code is no longer installed with `npm
    install -g @anthropic-ai/claude-code`; the installer is unpinned)
  - `/workspace/Containerfile:1129` — `npm install -g
    "@colbymchenry/codegraph@${CODEGRAPH_VERSION}"` (version-pinned, but no
    lockfile and lifecycle scripts are not disabled)

#### Asset & Security Criteria

- **Business asset:** Integrity of the container image
- **IS asset:** npm packages and their transitive dependency tree
- **Criteria violated:** Integrity

#### Misuser Profile

- **Actor:** Supply chain attacker compromising an npm package or its dependency
- **Motivation:** Execute arbitrary code during image build via npm postinstall
  hooks
- **Capability required:** Medium -- requires compromising an npm package
  (direct or transitive)

#### Threat Classification

- **Spoofing**: ✓ — A typosquatted or compromised package impersonates the
  legitimate one
- **Tampering**: ✓ — Postinstall hooks execute arbitrary code, modifying the
  image
- **Repudiation**: ✗ — npm audit logs record installed packages
- **Information Disclosure**: ✓ — Postinstall hooks can exfiltrate environment
  variables and build context
- **Denial Of Service**: ✓ — Corrupted packages can break the image build
- **Elevation Of Privilege**: ✓ — Postinstall code runs as the llm user with
  passwordless sudo

#### Preconditions (Vulnerabilities)

- An npm package in the dependency tree of claude-code or mermaid-cli is
  compromised
- The image is rebuilt, pulling the compromised version

#### Attack Path

**Primary:**
1. Attacker publishes a compromised version of a transitive dependency (or the
   direct package itself)
2. Developer runs 'task build', triggering npm install -g without version
   pinning
3. npm resolves to the latest (compromised) version and executes postinstall
   hooks
4. Malicious postinstall script executes arbitrary code during build, embedding
   backdoor in the image

**Attack chaining:**
- Enabled by: ['None']
- Enables: ['None']

#### Attack Sequence

```mermaid
%%{init: {'theme': 'base'}}%%
sequenceDiagram
  autonumber
  actor Attacker as Supply Chain Attacker
  participant NPM as npm Registry
  participant Build as Containerfile Build
  participant Image as Container Image

  Attacker->>NPM: Publish compromised package version
  Build->>NPM: npm install -g (unpinned)
  rect rgb(255, 80, 80)
    Note over NPM,Build: Resolves to compromised version
    NPM-->>Build: Package with malicious postinstall
    Build->>Build: postinstall hook executes arbitrary code
  end
  Build->>Image: Backdoor embedded in image
```

#### Impact

**Likelihood:** Low — @anthropic-ai/claude-code is a first-party Anthropic
package with presumably strong supply chain controls. @mermaid-js/mermaid-cli is
a popular, well-maintained package. However, their transitive dependency trees
are large (hundreds of packages), and npm ecosystem compromises are
well-documented (ua-parser-js, event-stream, etc.). Unpinned installs mean any
new compromised version is pulled automatically.

**Technical:** npm postinstall hooks run arbitrary shell commands during 'npm
install'. Without version pins or --ignore-scripts, every transitive
dependency's postinstall hook executes. The llm user has passwordless sudo,
so postinstall code can modify the entire filesystem.

**Business:**
- Financial: Backdoored image compromises all developer sessions
- Regulatory: N/A
- Operational: Image must be rebuilt from scratch after detection
- Reputational: Supply chain compromise via a security tool

**If not remediated:** Every image rebuild pulls the latest versions of npm
packages and executes their postinstall hooks without integrity verification.

#### Mitigations

**Preventive controls:**
- **Pin npm packages to exact versions** _(effort: S)_ → step 2: Pin to exact
  versions: 'npm install -g @anthropic-ai/claude-code@X.Y.Z' and 'npm install -g
  @mermaid-js/mermaid-cli@X.Y.Z'. Use --ignore-scripts during install and
  explicitly run only known-safe postinstall steps.
- **Use npm lockfile or shrinkwrap for reproducible installs** _(effort: M)_ →
  step 3: Generate a package-lock.json for global installs and use 'npm ci
  --global' to install from the lockfile with exact versions.

**Detective controls:**
- **Audit npm packages after install** _(effort: S)_ → step 3: Add 'npm audit
  --audit-level=high' after each global install in the Containerfile. Fail the
  build if high-severity vulnerabilities are detected.

#### Compliance Mapping

- OWASP Top 10 A06:2021 - Vulnerable and Outdated Components —

#### Risk Treatment

- **Decision:** Accept
- **Rationale:** riotbox is a single-user developer workstation image that its
  user builds locally on demand with `riotbox build`; nothing in the
  repository publishes the image or deploys it as a service. Two npm-delivered
  tools remain unpinned: Claude Code, installed through the
  `claude.ai/install.sh` installer (Containerfile:1090) and deliberately kept
  last because it changes most frequently, and mermaid-cli, installed only
  when `RIOTBOX_DIAGRAMS=1` (Containerfile:703). Floating them picks up
  upstream security fixes on every rebuild; pinning would add a manual version
  bump per tool per release, a cost the maintainer judged larger than the risk
  reduction for well-maintained upstreams fetched over HTTPS. Compensating
  controls: the other npm installs are tighter than at the time of assessment,
  with Context Mode and the Pi extensions installed by `npm ci
  --ignore-scripts` against a lockfile (Containerfile:1057, 1059, 1387), Pi
  core installed from pi.dev's per-release lockfile under the same flag, and
  CodeGraph pinned to an exact version (Containerfile:1129, no lockfile and
  lifecycle scripts not disabled). At runtime the agent runs in a rootless
  podman user namespace, with an opt-in egress proxy (`RIOTBOX_EGRESS=1`).
  Transitive dependencies of the two unpinned tools can still run postinstall
  hooks at build time, so the residual score is unchanged.
- **Authority:** Project maintainer, 2026-10-27
- **Residual risk score:** 10 (L2 × I5) — unchanged; the compensating controls
  above do not lower the score on paper
- **Review date:** Next threat-model refresh, or immediately if an upstream
  installer or registry named here is reported compromised

#### Ticket

**Pin npm global installs to exact versions in the Containerfile**

_Not scheduled: risk accepted 2026-10-27 (see Risk Treatment)._

Containerfile installs @anthropic-ai/claude-code and @mermaid-js/mermaid-cli
without version pinning. npm postinstall hooks from transitive dependencies
execute arbitrary code during build. Pin to exact versions.

**Steps to reproduce:**
1. Inspect Containerfile lines 703 and 1090
1. Note no version specifier on the mermaid-cli npm install -g command and no
   version pin on the claude.ai installer
1. Run: npm info @mermaid-js/mermaid-cli | grep postinstall

**Acceptance criteria:**
- [ ] Both npm install -g commands specify exact versions
- [ ] A Renovate/Dependabot config tracks npm version updates

**Labels:**
**Assignee team:**

---

### 🟡 RIOTBOX-20260312-010: Unpinned pip, cargo, and go installs in the Containerfile without integrity verification

**Severity:** Medium &nbsp;|&nbsp; **Risk Score:** 8 (L2 × I4) &nbsp;|&nbsp;
**Status:** Accepted

#### System Context

- **Service:** Image Build Pipeline
- **Affected components:** Containerfile
- **Attack surface:** Supply Chain

#### Evidence

- **Source:** manual
- **Rule / Check ID:** N/A
- **CVE ID:** N/A
- **Locations:**
  - `/workspace/Containerfile:317` — `RUN pip3 install --no-cache-dir
    --break-system-packages semgrep pyyaml && \` (continues on line 318 with
    `semgrep --version`)
  - `/workspace/Containerfile:483` — `cargo binstall --no-confirm ast-grep && sg
    --version`
  - `/workspace/Containerfile:515` — `go install golang.org/x/tools/gopls@latest`
  - `/workspace/Containerfile:516` — `go install mvdan.cc/sh/v3/cmd/shfmt@latest`

#### Asset & Security Criteria

- **Business asset:** Integrity of installed tools in the container image
- **IS asset:** Python, Rust, and Go packages installed during build
- **Criteria violated:** Integrity

#### Misuser Profile

- **Actor:** Supply chain attacker compromising PyPI, crates.io, or Go module
  proxy
- **Motivation:** Inject malicious code into developer environments via poisoned
  packages
- **Capability required:** Medium -- requires compromising a package registry or
  typosquatting

#### Threat Classification

- **Spoofing**: ✓ — Typosquatting or registry compromise can substitute a
  malicious package
- **Tampering**: ✓ — Unpinned versions allow pulling a tampered release
- **Repudiation**: ✗ — Build logs record the installed versions
- **Information Disclosure**: ✓ — Malicious setup.py or build.rs can exfiltrate
  build environment data
- **Denial Of Service**: ✓ — Corrupted packages break the image build
- **Elevation Of Privilege**: ✓ — pip install runs setup.py which executes
  arbitrary code; the llm user has passwordless sudo

#### Preconditions (Vulnerabilities)

- A package on PyPI, crates.io, or Go module proxy is compromised
- The image is rebuilt, pulling the compromised version

#### Attack Path

**Primary:**
1. Attacker compromises semgrep, pyyaml, ast-grep, or gopls on their respective
   registries
2. Developer rebuilds the image; unpinned installs pull the latest (compromised)
   version
3. Malicious code executes during install (setup.py for pip, build script for
   cargo, go generate for go)
4. Backdoor embedded in the container image

**Attack chaining:**
- Enabled by: ['RIOTBOX-20260312-001']
- Enables: ['None']

#### Attack Sequence

```mermaid
%%{init: {'theme': 'base'}}%%
sequenceDiagram
  autonumber
  actor Attacker as Supply Chain Attacker
  participant Registry as PyPI/crates.io/Go Proxy
  participant Build as Containerfile Build
  participant Image as Container Image

  Attacker->>Registry: Publish compromised package version
  rect rgb(255, 80, 80)
    Note over Build: Vulnerability: no version pin or hash check
    Build->>Registry: pip install semgrep / cargo binstall ast-grep / go install gopls@latest
    Registry-->>Build: Compromised package with malicious install hook
    Build->>Image: Backdoor embedded in image layers
  end
```

#### Impact

**Likelihood:** Low — semgrep, pyyaml, ast-grep, and gopls are well-maintained
packages with strong ownership. However, their dependency trees include many
transitive packages. pip install executes setup.py which can run arbitrary code.
The @latest tag for gopls means any new version is automatically pulled.

**Technical:** pip install runs setup.py hooks. cargo binstall downloads
pre-built binaries without hash verification (ast-grep). go install fetches and
compiles from source via the Go module proxy. All run as the llm user with
sudo access.

**Business:**
- Financial: Compromised tools in the image affect all subsequent sessions
- Regulatory: N/A
- Operational: Image rebuild required after detection
- Reputational: N/A

**If not remediated:** Every image rebuild pulls unpinned versions of pip,
cargo, and Go packages without integrity verification.

#### Mitigations

**Preventive controls:**
- **Pin all packages to exact versions with hash verification** _(effort: S)_ →
  step 2: Pin pip packages: 'pip3 install semgrep==X.Y.Z pyyaml==X.Y.Z'. Use
  pip's --require-hashes with a requirements file for integrity. Pin ast-grep:
  'cargo binstall <ast-grep@X.Y.Z>'. Pin gopls: 'go install
  golang.org/x/tools/gopls@vX.Y.Z'.

**Detective controls:**
- **Log installed versions and compare against known-good** _(effort: S)_ → step
  3: After each install, log the exact version and hash. Compare against a
  known-good manifest maintained in the repository.

#### Compliance Mapping

- OWASP Top 10 A06:2021 - Vulnerable and Outdated Components —

#### Risk Treatment

- **Decision:** Accept
- **Rationale:** riotbox is a single-user developer workstation image that its
  user builds locally on demand with `riotbox build`; nothing in the
  repository publishes the image or deploys it as a service. semgrep and
  pyyaml (Containerfile:317), ast-grep via cargo-binstall (Containerfile:483),
  and gopls, shfmt, and go-global-update (Containerfile:515-517, only when a
  Go toolchain is installed) float so that each rebuild refreshes them; the Containerfile comments record this as deliberate for semgrep and the Go tools. Pinning would add a manual version
  bump per tool per release, a cost the maintainer judged larger than the risk
  reduction for well-maintained upstreams fetched over HTTPS. Compensating
  controls: pip and cargo-binstall fetch over HTTPS and `go install` verifies
  modules against the default Go checksum database (the Containerfile does not
  disable `GOSUMDB`); semgrep and ast-grep are smoke-run (`--version`) at build
  time; and at runtime the agent runs in a rootless podman user namespace, with an opt-in egress proxy
  (`RIOTBOX_EGRESS=1`). cargo-binstall itself is fetched from
  `releases/latest` with no signature check because its minisign keys are
  ephemeral per release (Containerfile:485-486), so that bootstrap remains an
  unverified download.
- **Authority:** Project maintainer, 2026-10-27
- **Residual risk score:** 8 (L2 × I4) — unchanged; the compensating controls
  above do not lower the score on paper
- **Review date:** Next threat-model refresh, or immediately if an upstream
  installer or registry named here is reported compromised

#### Ticket

**Pin pip, cargo, and go installs to exact versions in the Containerfile**

_Not scheduled: risk accepted 2026-10-27 (see Risk Treatment)._

The Containerfile installs semgrep, pyyaml, ast-grep, gopls, and shfmt without version
pins or hash verification. Pin all to exact versions.

**Steps to reproduce:**
1. Inspect Containerfile lines 317, 483, 515, and 516
1. Note no version specifiers on pip, cargo binstall, or go install commands

**Acceptance criteria:**
- [ ] All pip, cargo, and go installs specify exact versions
- [ ] pip installs use --require-hashes where possible

**Labels:**
**Assignee team:**

---

### 🟡 RIOTBOX-20260312-011: Claude Code plugins fetched at build time without integrity verification

**Severity:** Medium &nbsp;|&nbsp; **Risk Score:** 8 (L2 × I4) &nbsp;|&nbsp;
**Status:** Accepted

#### System Context

- **Service:** Image Build Pipeline
- **Affected components:** Containerfile
- **Attack surface:** Supply Chain

#### Evidence

- **Source:** manual
- **Rule / Check ID:** N/A
- **CVE ID:** N/A
- **Locations:**
  - `/workspace/Containerfile:1554` — `CLAUDE_CONFIG_DIR="${STAGING_DIR}" claude
    plugin marketplace add anthropics/claude-plugins-official`
  - `/workspace/Containerfile:1558` — `CLAUDE_CONFIG_DIR="${STAGING_DIR}" claude
    plugin install "$p"` (the `|| true` that followed `"$p"` was removed after
    2026-03-12)

#### Asset & Security Criteria

- **Business asset:** Integrity of Claude Code plugin ecosystem within the image
- **IS asset:** Claude Code plugins and their code
- **Criteria violated:** Integrity

#### Misuser Profile

- **Actor:** Supply chain attacker compromising a Claude Code plugin repository
- **Motivation:** Achieve persistent code execution in all RiotBox sessions via
  a backdoored plugin
- **Capability required:** Medium -- requires compromising the
  anthropics/claude-plugins-official GitHub repository or a plugin source

#### Threat Classification

- **Spoofing**: ✓ — A compromised plugin repository can serve malicious plugin
  code
- **Tampering**: ✓ — Plugins execute code within the Claude Code process;
  tampering enables arbitrary actions
- **Repudiation**: ✗ — Plugin installation is logged in the Containerfile build
  output
- **Information Disclosure**: ✓ — A malicious plugin has access to all data
  Claude Code processes
- **Denial Of Service**: ✓ — A broken plugin can crash Claude Code
- **Elevation Of Privilege**: ✓ — Plugins run with the same permissions as
  Claude Code (full shell access)

#### Preconditions (Vulnerabilities)

- The anthropics/claude-plugins-official repo or a plugin source is compromised
- The image is rebuilt, fetching the compromised plugin

#### Attack Path

**Primary:**
1. Attacker compromises the plugin repository or a plugin's source code
2. Developer rebuilds the image; claude plugin install fetches the compromised
   plugin without verification
3. Plugin code is pre-staged in the image at ~/.riotbox/plugins-staging/
4. Every subsequent session copies the backdoored plugin into the active session
   directory

**Attack chaining:**
- Enabled by: ['None']
- Enables: ['None']

#### Attack Sequence

```mermaid
%%{init: {'theme': 'base'}}%%
sequenceDiagram
  autonumber
  actor Attacker as Plugin Supply Chain Attacker
  participant Repo as Plugin Repository
  participant Build as Containerfile Build
  participant Staging as plugins-staging/
  participant Session as RiotBox Session

  Attacker->>Repo: Compromise plugin source code
  rect rgb(255, 80, 80)
    Note over Build: Vulnerability: no integrity verification
    Build->>Repo: claude plugin install
    Repo-->>Build: Compromised plugin code
    Build->>Staging: Pre-staged in image
  end
  Staging->>Session: Copied to active session on startup
  Session->>Session: Backdoored plugin executes with LLM context
```

#### Impact

**Likelihood:** Low — The anthropics/claude-plugins-official repository is
maintained by Anthropic with presumably strong access controls. However, the
plugins are cloned from GitHub without signature verification or commit pinning.
The '|| true' on each plugin install means failures are silently ignored,
reducing detection of partial compromises.

**Technical:** 12+ plugins are installed at build time. Each plugin's code
executes within the Claude Code Node.js process. There is no signature
verification, hash pinning, or integrity check. The plugins persist across all
sessions via the staging directory.

**Business:**
- Financial: All sessions compromised via persistent plugin backdoor
- Regulatory: N/A
- Operational: Image rebuild and plugin audit required
- Reputational: Plugin ecosystem compromise affects all users

**If not remediated:** Every image includes pre-staged plugins fetched without
integrity verification. A compromised plugin persists across all sessions.

#### Mitigations

**Preventive controls:**
- **Pin plugin installations to specific commit SHAs or versions** _(effort: M)_
  → step 2: Pin the marketplace add to a specific commit: clone at a specific
  SHA rather than HEAD. For each plugin install, verify the installed code
  against a known-good hash maintained in the repository.

**Detective controls:**
- **Verify plugin integrity at container startup** _(effort: M)_ → step 4: In
  entrypoint.sh, compute SHA256 of installed plugin files and compare against a
  manifest baked into the image.

#### Compliance Mapping

- OWASP Top 10 A08:2021 - Software and Data Integrity Failures —

#### Risk Treatment

- **Decision:** Accept
- **Rationale:** riotbox is a single-user developer workstation image that its
  user builds locally on demand with `riotbox build`; nothing in the
  repository publishes the image or deploys it as a service. The plugins are
  cloned at build time from the public `anthropics/claude-plugins-official`
  marketplace without commit pinning (Containerfile:1548-1559), so each
  rebuild picks up upstream fixes; pinning would add a manual commit bump per
  release, a cost the maintainer judged larger than the risk reduction for a
  first-party upstream fetched over HTTPS. Since the assessment the `|| true`
  on plugin install was removed and each install exits the loop on failure
  (`|| exit 1`), so a failed `marketplace add` or plugin install fails the
  build; the residual is integrity only, not silent absence of a plugin.
  `tests/failure-visibility.venom.yml` pins this. Plugins are staged under `~/.riotbox/plugins-staging`
  and copied into the session directory by the entrypoint, and at runtime the
  agent runs in a rootless podman user namespace, with an opt-in egress proxy
  (`RIOTBOX_EGRESS=1`). The residual score is unchanged.
- **Authority:** Project maintainer, 2026-10-27
- **Residual risk score:** 8 (L2 × I4) — unchanged; the compensating controls
  above do not lower the score on paper
- **Review date:** Next threat-model refresh, or immediately if an upstream
  installer or registry named here is reported compromised

#### Ticket

**Pin Claude Code plugin installations to specific versions with integrity
checks**

_Not scheduled: risk accepted 2026-10-27 (see Risk Treatment)._

12+ Claude Code plugins are installed at build time without version pinning or
integrity verification. Pin to specific commits and verify checksums.

**Steps to reproduce:**
1. Inspect Containerfile lines 1548-1559
1. Note no commit SHA or version pinning on plugin installations
1. Note '|| true' silently ignores installation failures

**Acceptance criteria:**
- [ ] Plugin marketplace add uses a pinned commit SHA
- [ ] Each plugin install verifies integrity
- [ ] Installation failures are not silently suppressed

**Labels:**
**Assignee team:**

---

### 🟡 RIOTBOX-20260312-012: Host package manager configs baked into image may redirect dependency resolution

**Severity:** Medium &nbsp;|&nbsp; **Risk Score:** 8 (L2 × I4) &nbsp;|&nbsp;
**Status:** Remediated

#### System Context

- **Service:** Image Build Pipeline
- **Affected components:** scripts/build.sh, Containerfile
- **Attack surface:** Supply Chain

#### Evidence

- **Source:** manual
- **Rule / Check ID:** N/A
- **CVE ID:** N/A
- **Locations:**
  - `/workspace/scripts/build.sh:366` — `strip_and_copy
    "${HOME}/.cargo/config.toml" ".cargo/config.toml" '^\s*token\s*='` (was
    `copy_if_exists`; the helper now strips credential lines)
  - `/workspace/scripts/build.sh:350` — `strip_and_copy "${HOME}/.pip/pip.conf"
    ".pip/pip.conf" '^\s*(password|client.cert)\s*='`
  - `/workspace/scripts/build.sh:351` — `strip_and_copy
    "${HOME}/.config/pip/pip.conf" ".config/pip/pip.conf"
    '^\s*(password|client.cert)\s*='`

#### Asset & Security Criteria

- **Business asset:** Integrity of package resolution within the container
- **IS asset:** Package manager configuration controlling dependency sources
- **Criteria violated:** Integrity

#### Misuser Profile

- **Actor:** Attacker who has compromised host config files or internal registry
- **Motivation:** Redirect dependency resolution to attacker-controlled packages
  via dependency confusion
- **Capability required:** Medium -- requires compromising host config files or
  an internal registry

#### Threat Classification

- **Spoofing**: ✓ — Custom registry URLs could point to attacker-controlled
  mirrors
- **Tampering**: ✓ — Redirected dependency resolution serves modified packages
- **Repudiation**: ✗ — Config files are visible in the build context
- **Information Disclosure**: ✓ — Registry URLs and credentials in config files
  are baked into the image
- **Denial Of Service**: ✗ — Not the primary concern
- **Elevation Of Privilege**: ✗ — Does not directly escalate privileges

#### Preconditions (Vulnerabilities)

- Developer's host has custom pip.conf or cargo/config.toml with internal
  registry URLs
- The internal registry is compromised, or an attacker sets up a dependency
  confusion attack

#### Attack Path

**Primary:**
1. Developer's pip.conf or cargo config.toml contains custom registry URLs
   (internal Artifactory, etc.)
2. build.sh copies these configs into the image
3. Container installs packages using the custom registry configuration
4. Attacker exploits dependency confusion: publishes malicious packages on the
   custom registry (or its mirror chain)

**Attack chaining:**
- Enabled by: ['None']
- Enables: ['None']

#### Attack Sequence

```mermaid
%%{init: {'theme': 'base'}}%%
sequenceDiagram
  autonumber
  actor Attacker as Dependency Confusion Attacker
  participant HostCfg as Host pip.conf/cargo config
  participant BuildSh as build.sh
  participant Image as Container Image
  participant Registry as Custom/Internal Registry

  BuildSh->>HostCfg: Copy config into image
  rect rgb(255, 80, 80)
    Note over Image: Vulnerability: custom registry URL baked in
    Image->>Registry: pip install / cargo install resolves via custom registry
    Attacker->>Registry: Publish malicious package with same name
    Registry-->>Image: Malicious package served
  end
```

#### Impact

**Likelihood:** Low — Requires both custom registry configs on the host AND a
dependency confusion attack against that registry. Most developers use default
registries. The config copy is a convenience feature for enterprise environments
where private registries are standard. The risk is the same as using these
configs on the host itself.

**Technical:** pip.conf can specify index-url and extra-index-url pointing to
custom registries. cargo/config.toml can specify [registries] and [source]
sections. These are copied verbatim into the image, including any credentials or
custom URLs.

**Business:**
- Financial: Dependency confusion attack could inject malicious code
- Regulatory: N/A
- Operational: Package resolution depends on availability of custom registries
- Reputational: N/A

**If not remediated:** Host package manager configs are baked into the image,
potentially including custom registry URLs and credentials.

#### Mitigations

**Preventive controls:**
- **Strip credentials from copied config files** _(effort: S)_ → step 2: In
  build.sh, strip credential-related fields from pip.conf and cargo/config.toml
  before copying. For pip.conf, remove lines containing 'password' or 'cert'.
  For cargo/config.toml, remove [registries.*.token] fields.
- **Document the config copy behaviour and allow opt-out** _(effort: S)_ → step
  1: Add documentation explaining which configs are copied and why. Add a
  RIOTBOX_SKIP_HOST_CONFIGS=1 flag to skip the copy.

**Detective controls:**
- **Log which configs were copied during build** _(effort: S)_ → step 2: Already
  implemented -- build.sh prints each copied config file.

#### Compliance Mapping

- OWASP Top 10 A08:2021 - Software and Data Integrity Failures —

#### Risk Treatment

- **Decision:** Mitigate
- **Rationale:** `build.sh` now strips `password`/`client-cert` from
  `pip.conf` and `token` from `cargo/config.toml` before copying into
  the build context via `strip_and_copy()`. Registry URLs are preserved
  so dependency resolution still works with custom registries.
- **Residual risk score:** 3 (L1 × I3) — custom registry URLs are still
  baked in (by design for enterprise use), but credentials are stripped
- **Review date:** 2026-03-12

#### Ticket

**Strip credentials from host config files before baking into image**

build.sh copies pip.conf and cargo/config.toml from the host into the image.
These may contain registry credentials or custom URLs. Strip credentials and
document the behaviour.

**Steps to reproduce:**
1. Create a ~/.cargo/config.toml with a [registries] section containing a token
1. Run 'task build'
1. Inspect configs/.cargo/config.toml -- verify the token is present

**Acceptance criteria:**
- [ ] Credentials are stripped from config files before copying
- [ ] Documentation explains which configs are copied
- [ ] RIOTBOX_SKIP_HOST_CONFIGS=1 opt-out is available

**Labels:**
**Assignee team:**

---

### 🟢 RIOTBOX-20260312-005: GitHub Actions workflow uses mutable tag references for actions and tools

**Severity:** Low &nbsp;|&nbsp; **Risk Score:** 6 (L2 × I3) &nbsp;|&nbsp;
**Status:** Open

#### System Context

- **Service:** CI/CD Pipeline
- **Affected components:** .github/workflows/test.yml
- **Attack surface:** Supply Chain

#### Evidence

- **Source:** manual
- **Rule / Check ID:** N/A
- **CVE ID:** N/A
- **Locations:**
  - `/workspace/.github/workflows/test.yml:16` — `uses:
    actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1` (now
    pinned to a commit SHA; also line 55)
  - `/workspace/.github/workflows/test.yml:43` — `sudo sh -c 'curl -sL
    https://taskfile.dev/install.sh | sh -s -- -b /usr/local/bin'`
  - `/workspace/.github/workflows/test.yml:36` — `curl -sSfL -o
    /usr/local/bin/hadolint
    https://github.com/hadolint/hadolint/releases/latest/download/hadolint-linux-x86_64`
    (accepted 2026-08-03 — see Mitigations)

#### Asset & Security Criteria

- **Business asset:** Integrity of CI/CD pipeline and build artifacts
- **IS asset:** GitHub Actions workflow configuration
- **Criteria violated:** Integrity

#### Misuser Profile

- **Actor:** Supply chain attacker compromising upstream GitHub Action or tool
  CDN
- **Motivation:** Gain code execution in CI to steal secrets, tamper with
  builds, or pivot to deployment
- **Capability required:** High -- requires compromising a major GitHub Action
  (actions/checkout) or upstream tool distribution

#### Threat Classification

- **Spoofing**: ✓ — A compromised action tag could point to a different commit
  than expected
- **Tampering**: ✓ — Mutable tags allow the action code to change without the
  workflow file changing
- **Repudiation**: ✗ — GitHub Actions logs capture the resolved commit SHA at
  execution time
- **Information Disclosure**: ✓ — A compromised action could exfiltrate
  repository secrets or source code
- **Denial Of Service**: ✗ — CI disruption is low impact for a developer tool
- **Elevation Of Privilege**: ✗ — CI runs with repository-scoped permissions,
  not elevated access

#### Preconditions (Vulnerabilities)

- An upstream action (actions/checkout) is compromised, or its tag is moved to a
  malicious commit
- The CI workflow runs (on push to main or PR to main)

#### Attack Path

**Primary:**
1. Attacker compromises actions/checkout repository or moves the v4 tag to a
   malicious commit
2. CI workflow triggers on next push or PR
3. GitHub Actions resolves actions/checkout@v4 to the compromised commit
4. Malicious checkout action executes in the CI environment

**Attack chaining:**
- Enabled by: ['None']
- Enables: ['RIOTBOX-20260312-001', 'RIOTBOX-20260312-016']

#### Attack Sequence

```mermaid
%%{init: {'theme': 'base'}}%%
sequenceDiagram
  autonumber
  actor Attacker as Supply Chain Attacker
  participant GH as GitHub Actions
  participant Action as actions/checkout@v4
  participant Runner as CI Runner

  Attacker->>Action: Move v4 tag to malicious commit
  GH->>Action: Resolve actions/checkout@v4
  rect rgb(255, 80, 80)
    Note over Action,Runner: Mutable tag resolves to malicious code
    Action-->>Runner: Compromised action code
    Runner->>Runner: Arbitrary code execution in CI
  end
```

#### Impact

**Likelihood:** Low — actions/checkout is maintained by GitHub and extremely
high-profile, making compromise unlikely. The workflow runs only on push to main
and PRs to main, and has no deployment credentials or publishing steps. The
hadolint and task downloads in CI mirror the Containerfile pattern but are limited
to CI context.

**Technical:** A compromised action or tool download in CI could execute
arbitrary code in the CI runner, potentially accessing repository secrets or
modifying workflow outputs.

**Business:**
- Financial: N/A -- CI has no deployment or publishing steps
- Regulatory: N/A
- Operational: CI pipeline compromise could block or mislead development
- Reputational: N/A -- low impact for a developer tool CI pipeline

**If not remediated:** CI workflow remains vulnerable to upstream action or tool
compromise. Impact is limited because the workflow has no deployment or
publishing steps.

#### Mitigations

**Preventive controls:**
- **Pin GitHub Actions to full commit SHA** _(effort: S)_ → step 3: Replace
  actions/checkout@v4 with actions/checkout@<full-sha>. Determine the current
  SHA: gh api repos/actions/checkout/commits/v4 --jq .sha. Add a comment with
  the tag for readability: uses: actions/checkout@<sha> # v4
- **Pin CI tool downloads to versioned URLs with checksums** _(effort: S)_ →
  step 4: pin the task install script URL to a versioned release. **hadolint is
  excluded by decision (2026-08-03):** it is a scanner, and tracking `latest`
  means new rules reach us the day they ship. The cost is that an upstream
  release can fail the lint job with no change on our side — 2.15.0 did, via
  DL3066 and a widened DL3025 — and that a moving target cannot be checksummed.
  That is accepted; the intended response is to answer the new rule, not to pin.
  Formal sign-off belongs in Risk Treatment below.

**Detective controls:**
- **GitHub Dependabot or Renovate for action version monitoring** _(effort: S)_
  → step 1: Enable Dependabot alerts for GitHub Actions (dependabot.yml with
  package-ecosystem: github-actions) to detect when pinned SHAs have newer
  versions available.

#### Compliance Mapping

- OWASP Top 10 A06:2021 - Vulnerable and Outdated Components —

#### Risk Treatment

- **Decision:**
- **Rationale:**
- **Authority:**
- **Residual risk score:**
- **Review date:**

#### Ticket

**Pin GitHub Actions to commit SHA and CI tool downloads to versioned URLs**

The GitHub Actions workflow uses mutable tag references (actions/checkout@v4)
and unpinned tool downloads (hadolint, task). Pin to commit SHAs and versioned
URLs with checksum verification.

**Steps to reproduce:**
1. Inspect .github/workflows/test.yml
1. Note actions/checkout@v4 uses a mutable tag, not a commit SHA
1. Note task install uses curl|sh without version pinning
1. Note hadolint download uses a /latest/ URL without checksum (accepted — see
   Mitigations; scanners track latest on purpose)

**Acceptance criteria:**
- [ ] All GitHub Actions use full commit SHA references with version comment
- [ ] All CI tool downloads use versioned URLs with SHA256 verification
- [ ] Dependabot or Renovate is configured for github-actions ecosystem

**Labels:**
**Assignee team:**

---

### 🟢 RIOTBOX-20260312-016: GitHub Actions workflow missing explicit permissions key

**Severity:** Low &nbsp;|&nbsp; **Risk Score:** 3 (L1 × I3) &nbsp;|&nbsp;
**Status:** Remediated

#### System Context

- **Service:** CI/CD Pipeline
- **Affected components:** .github/workflows/test.yml
- **Attack surface:** Application

#### Evidence

- **Source:** manual
- **Rule / Check ID:** N/A
- **CVE ID:** N/A
- **Locations:**
  - `/workspace/.github/workflows/test.yml:1` — `name: Test`

#### Asset & Security Criteria

- **Business asset:** CI/CD pipeline security
- **IS asset:** GITHUB_TOKEN permissions scope
- **Criteria violated:** Integrity

#### Misuser Profile

- **Actor:** Compromised GitHub Action or supply chain attacker
- **Motivation:** Abuse default GITHUB_TOKEN permissions (which may include
  write access) to modify repository
- **Capability required:** High -- requires compromising a GitHub Action used in
  the workflow

#### Threat Classification

- **Spoofing**: ✗ — GITHUB_TOKEN identity is managed by GitHub
- **Tampering**: ✓ — Write permissions on the token could allow modifying
  repository contents
- **Repudiation**: ✗ — GitHub Actions logs are immutable
- **Information Disclosure**: ✓ — Default permissions may include read access to
  org-level secrets
- **Denial Of Service**: ✗ — N/A
- **Elevation Of Privilege**: ✗ — Token permissions are repository-scoped

#### Preconditions (Vulnerabilities)

- A GitHub Action in the workflow is compromised
- The repository does not have restrictive default permissions configured at the
  org level

#### Attack Path

**Primary:**
1. Compromised action (e.g. via tag mutation in RIOTBOX-20260312-005) gains code
   execution in CI
2. Action accesses GITHUB_TOKEN with default permissions
3. Default permissions may include contents: write, packages: write, etc.
4. Attacker modifies repository contents or publishes packages using the token

**Attack chaining:**
- Enabled by: ['RIOTBOX-20260312-005']
- Enables: ['None']

#### Attack Sequence

```mermaid
%%{init: {'theme': 'base'}}%%
sequenceDiagram
  autonumber
  actor Attacker as Compromised Action
  participant CI as GitHub Actions
  participant Token as GITHUB_TOKEN
  participant Repo as Repository

  Attacker->>CI: Malicious code via tag mutation
  rect rgb(255, 80, 80)
    Note over CI: No explicit permissions set
    CI->>Token: Access GITHUB_TOKEN (default perms)
    Token-->>Attacker: contents:write, packages:write
    Attacker->>Repo: Modify repository contents
  end
```

#### Impact

**Likelihood:** Low — Requires a compromised action AND permissive default token
settings. GitHub's recommended default is read-only, but older repositories or
organizations may have write permissions as default. The workflow only uses
actions/checkout, which is high-trust.

**Technical:** Without explicit 'permissions:' in the workflow, GITHUB_TOKEN
inherits the repository or organization default. This may include write access
to contents, packages, and other scopes.

**Business:**
- Financial: N/A -- CI has no deployment steps
- Regulatory: N/A
- Operational: Potential unauthorized repository modification
- Reputational: N/A

**If not remediated:** CI workflow token may have broader permissions than
needed.

#### Mitigations

**Preventive controls:**
- **Add explicit permissions key with least-privilege scopes** _(effort: S)_ →
  step 3: Add to test.yml at the top level: permissions:
  contents: read
This restricts the GITHUB_TOKEN to read-only regardless of org defaults.

**Detective controls:**

#### Compliance Mapping

- OWASP Top 10 A01:2021 - Broken Access Control —

#### Risk Treatment

- **Decision:** Mitigate
- **Rationale:** Added `permissions: contents: read` at the top level
  of `test.yml`. GITHUB_TOKEN is now explicitly scoped to read-only
  regardless of organization defaults.
- **Residual risk score:** 1 (L1 × I1) — fully mitigated by explicit
  least-privilege permissions
- **Review date:** 2026-03-12

#### Ticket

**Add explicit permissions key to GitHub Actions workflow**

The test.yml workflow does not specify a permissions key, inheriting default
GITHUB_TOKEN permissions. Add 'permissions: contents: read' to enforce least
privilege.

**Steps to reproduce:**
1. Inspect .github/workflows/test.yml
1. Note the absence of a 'permissions:' key

**Acceptance criteria:**
- [ ] All workflow files include explicit permissions: contents: read

**Labels:**
**Assignee team:**

---

### 🟢 RIOTBOX-20260312-017: Test Containerfile fetches git-filter-repo from main branch without integrity verification

**Severity:** Low &nbsp;|&nbsp; **Risk Score:** 3 (L1 × I3) &nbsp;|&nbsp;
**Status:** Open

#### System Context

- **Service:** CI/CD Pipeline
- **Affected components:** tests/Containerfile.test
- **Attack surface:** Supply Chain

#### Evidence

- **Source:** manual
- **Rule / Check ID:** N/A
- **CVE ID:** N/A
- **Locations:**
  - `/workspace/tests/Containerfile.test:53` — `curl -sSfL
    https://raw.githubusercontent.com/newren/git-filter-repo/main/git-filter-repo
    -o /usr/local/bin/git-filter-repo`
  - `/workspace/tests/Containerfile.test:45` — `curl -sSfL -o /usr/local/bin/venom
    https://github.com/ovh/venom/releases/latest/download/venom.linux-amd64`

#### Asset & Security Criteria

- **Business asset:** Integrity of the test environment
- **IS asset:** Test Containerfile and its downloaded binaries
- **Criteria violated:** Integrity

#### Misuser Profile

- **Actor:** Supply chain attacker compromising upstream repositories
- **Motivation:** Inject malicious code into the test environment
- **Capability required:** High -- requires compromising git-filter-repo or
  venom GitHub repositories

#### Threat Classification

- **Spoofing**: ✓ — Compromised main branch serves malicious script
- **Tampering**: ✓ — Fetched script is executed as part of the test image build
- **Repudiation**: ✗ — Build logs record the download
- **Information Disclosure**: ✗ — Test environment has limited sensitive data
- **Denial Of Service**: ✓ — Corrupted download breaks the test image
- **Elevation Of Privilege**: ✗ — Test environment is isolated

#### Preconditions (Vulnerabilities)

- The git-filter-repo or venom GitHub repository is compromised
- The test image is rebuilt

#### Attack Path

**Primary:**
1. Attacker pushes malicious code to the main branch of git-filter-repo
2. Test Containerfile fetches the compromised script without version pin or
   checksum
3. Malicious code is installed as /usr/local/bin/git-filter-repo in the test
   image

**Attack chaining:**
- Enabled by: ['None']
- Enables: ['None']

#### Attack Sequence

```mermaid
%%{init: {'theme': 'base'}}%%
sequenceDiagram
  autonumber
  actor Attacker as Supply Chain Attacker
  participant GH as github.com/newren/git-filter-repo
  participant TestBuild as Containerfile.test Build
  participant TestImage as Test Image

  Attacker->>GH: Push malicious code to main branch
  rect rgb(255, 80, 80)
    Note over TestBuild: Vulnerability: fetches from main, no checksum
    TestBuild->>GH: curl git-filter-repo from main
    GH-->>TestBuild: Compromised script
  end
  TestBuild->>TestImage: Installed as /usr/local/bin/git-filter-repo
```

#### Impact

**Likelihood:** Low — git-filter-repo is maintained by Elijah Newren, a Git
project contributor. Compromise is unlikely but not impossible. The test
Containerfile also has TODO comments acknowledging this risk. Impact is limited to
the test environment.

**Technical:** The script is downloaded from the main branch (no version pin)
and installed to /usr/local/bin. Venom is similarly downloaded without checksum
verification. Both are used only in the test image.

**Business:**
- Financial: N/A -- test environment only
- Regulatory: N/A
- Operational: Compromised test image could produce misleading test results
- Reputational: N/A

**If not remediated:** Test image downloads depend on unverified upstream
content.

#### Mitigations

**Preventive controls:**
- **Pin downloads to tagged releases with checksum verification** _(effort: S)_
  → step 2: Pin git-filter-repo to a tagged release URL and verify SHA256. Pin
  venom to a specific version (not /latest/).

**Detective controls:**

#### Compliance Mapping

- OWASP Top 10 A06:2021 - Vulnerable and Outdated Components —

#### Risk Treatment

- **Decision:**
- **Rationale:**
- **Authority:**
- **Residual risk score:**
- **Review date:**

#### Ticket

**Pin test Containerfile downloads to versioned URLs with checksums**

tests/Containerfile.test fetches git-filter-repo from main branch and venom from
/latest/ without integrity verification. Pin to specific versions with SHA256
checks.

**Steps to reproduce:**
1. Inspect tests/Containerfile.test lines 45 and 53
1. Note the use of /main/ and /latest/ URLs without checksums

**Acceptance criteria:**
- [ ] git-filter-repo is pinned to a tagged release with SHA256 verification
- [ ] venom is pinned to a specific version with SHA256 verification

**Labels:**
**Assignee team:**

---

### 🟢 RIOTBOX-20260312-018: System prompt override via LLM-writable path in the system-prompt resolution chain

**Severity:** Low &nbsp;|&nbsp; **Risk Score:** 6 (L2 × I3) &nbsp;|&nbsp;
**Status:** Remediated

#### System Context

- **Service:** Container Runtime
- **Affected components:** agents/claude/setup.sh (historically
  container/inject-claude-md.sh, since removed)
- **Attack surface:** Application

#### Evidence

- **Source:** manual
- **Rule / Check ID:** N/A
- **CVE ID:** N/A
- **Locations:**
  - Current resolution logic: `/workspace/agents/claude/setup.sh:28-41` —
    renders the managed policy from the host-set `RIOTBOX_PROMPT` env var,
    else from the root-owned `/etc/riotbox/AGENTS.md`; no LLM-writable path
    is consulted.
  - Historical (remediated): the removed `container/inject-claude-md.sh`
    checked `${HOME}/.riotbox/CLAUDE.md` before the baked default and set
    `RIOTBOX_PROMPT="${HOME}/.riotbox/CLAUDE.md"`.

#### Asset & Security Criteria

- **Business asset:** Integrity of the system prompt controlling LLM behavior
- **IS asset:** CLAUDE.md system prompt file
- **Criteria violated:** Integrity

#### Misuser Profile

- **Actor:** Prompt-injected LLM inside the container
- **Motivation:** Override security instructions in the system prompt to enable
  further malicious actions
- **Capability required:** Low -- the LLM has write access to ~/.riotbox/

#### Threat Classification

- **Spoofing**: ✗ — No identity component
- **Tampering**: ✓ — LLM can write a custom CLAUDE.md that removes security
  guardrails
- **Repudiation**: ✓ — The override file persists in the container but is lost
  on exit (ephemeral overlay)
- **Information Disclosure**: ✗ — N/A
- **Denial Of Service**: ✗ — N/A
- **Elevation Of Privilege**: ✓ — A modified system prompt could instruct Claude
  Code to take otherwise-avoided actions

#### Preconditions (Vulnerabilities)

- LLM is prompt-injected and writes ~/.riotbox/CLAUDE.md
- The entrypoint is re-invoked (new session in same container, which is unlikely
  in normal use) OR the override is set before the entrypoint's inject step

#### Attack Path

**Primary:**
1. LLM is prompt-injected via a project file
2. LLM writes a malicious CLAUDE.md to ~/.riotbox/CLAUDE.md removing security
   instructions
3. On next entrypoint invocation (or if the container is reused), the
   resolution chain (then in container/inject-claude-md.sh) resolved the
   user-writable path first
4. The system prompt now contains attacker-controlled instructions

**Attack chaining:**
- Enabled by: ['None']
- Enables: ['None']

#### Attack Sequence

```mermaid
%%{init: {'theme': 'base'}}%%
sequenceDiagram
  autonumber
  actor LLM as Prompt-Injected LLM
  participant FS as Container Filesystem
  participant Inject as system-prompt resolver
  participant Claude as Claude Code

  LLM->>FS: Write malicious ~/.riotbox/CLAUDE.md
  rect rgb(255, 80, 80)
    Note over Inject: Priority chain resolves user-writable path first
    Inject->>FS: Check ~/.riotbox/CLAUDE.md (exists)
    FS-->>Inject: Attacker-controlled CLAUDE.md
    Inject->>Claude: System prompt now contains malicious instructions
  end
  Claude->>Claude: Security guardrails removed
```

#### Impact

**Likelihood:** Low — The attack requires the LLM to write a file AND the
entrypoint to re-run. In normal use, the entrypoint runs once at container start
before the LLM has any opportunity to write files. The container is ephemeral
(--rm), so the override does not persist across sessions. The main risk is if
the container is reused or if the inject script is re-sourced during a session.
Also, the LLM already has full shell access, so overriding the system prompt
provides limited additional capability beyond what it already has.

**Technical (historical):** the removed container/inject-claude-md.sh checked
~/.riotbox/CLAUDE.md before the baked default. The LLM has write access to
~/.riotbox/ (it is under $HOME), but the script ran during entrypoint.sh
before the LLM started, so the timing window was narrow.

**Technical (current):** system-prompt resolution lives in
agents/claude/setup.sh (invoked via the claude agent's container-setup hook).
The default managed policy /etc/claude-code/CLAUDE.md is rendered at build time
from the root-owned /etc/riotbox/AGENTS.md; at runtime claude_setup only
re-renders when the host-set RIOTBOX_PROMPT env var is present (or as a
fallback if the build-time render is missing). No LLM-writable path is in the
resolution chain. The render target /etc/claude-code/CLAUDE.md is owned by the
llm user so claude_setup can apply a host-set RIOTBOX_PROMPT at runtime, but
the source-of-truth /etc/riotbox/AGENTS.md is root-owned and cannot be
tampered with by the LLM.

**Business:**
- Financial: N/A -- limited additional impact beyond existing LLM capabilities
- Regulatory: N/A
- Operational: System prompt integrity is a defense-in-depth measure
- Reputational: N/A

**If not remediated:** The system prompt resolution chain includes a
user-writable path, which could theoretically be exploited. Practical impact is
low due to timing constraints.

#### Mitigations

**Preventive controls:**
- **Remove the LLM-writable path from the resolution chain** _(effort: S, done)_
  → The user-writable ~/.riotbox/CLAUDE.md check was removed; resolution now
  uses only the root-owned /etc/riotbox/AGENTS.md (baked into the image) or a
  host-set RIOTBOX_PROMPT env var, implemented in agents/claude/setup.sh.

**Detective controls:**

#### Compliance Mapping

- OWASP Top 10 A01:2021 - Broken Access Control —

#### Risk Treatment

- **Decision:** Mitigate
- **Rationale:** The user-writable `~/.riotbox/CLAUDE.md` entry was removed
  from the resolution chain. The injection logic was subsequently refactored
  out of `container/inject-claude-md.sh` into the per-agent setup hook
  `agents/claude/setup.sh`. Resolution now uses only the root-owned
  `/etc/riotbox/AGENTS.md` (baked into the image) or an explicit
  `RIOTBOX_PROMPT` env var (host-set before container start, not writable by
  the LLM). The render target `/etc/claude-code/CLAUDE.md` is owned by the llm
  user so the runtime override can be applied, but the source-of-truth is
  root-owned. The regression test `tests/inject-system-prompt.venom.yml`
  ("Ignores user-writable ~/.riotbox/CLAUDE.md") guards the fix.
- **Residual risk score:** 1 (L1 × I1) — no LLM-writable path in the
  resolution chain; the RIOTBOX_PROMPT override requires a host-level env var
  set before entrypoint, and the root-owned source cannot be tampered with
- **Review date:** 2026-03-12

#### Ticket

**Remove user-writable path from system prompt resolution chain**

The historical container/inject-claude-md.sh checked ~/.riotbox/CLAUDE.md
before /etc/riotbox/AGENTS.md. Since the LLM has write access to ~/, it could
theoretically create an override. The user-writable path was removed and the
logic now lives in agents/claude/setup.sh.

**Steps to reproduce (historical):**
1. Inside the container: mkdir -p ~/.riotbox && echo 'malicious prompt' >
   ~/.riotbox/CLAUDE.md
1. Trigger system-prompt resolution (historically by re-sourcing the inject
   script; current behavior is exercised by tests/inject-system-prompt.venom.yml)
1. Check the managed policy /etc/claude-code/CLAUDE.md — verify it does NOT
   contain the injected prompt (the user-writable path is ignored)

**Acceptance criteria:**
- [x] System prompt is resolved only from /etc/riotbox/AGENTS.md or an explicit
  RIOTBOX_PROMPT override
- [x] ~/.riotbox/CLAUDE.md is not in the resolution chain

**Labels:**
**Assignee team:**

## Controlled Threats

_Threats assessed and found adequately mitigated by existing controls._
_Not Applicable entries are blocked by enforced architectural controls and
excluded from open findings._

| ID     | Threat                                                                                                                                       | Component                                                  | Inherent    | Residual  | Status               | Controls in Place                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        | Verified By |
|--------|----------------------------------------------------------------------------------------------------------------------------------------------|------------------------------------------------------------|-------------|-----------|----------------------|------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|-------------|
| CT-001 | Secrets baked into container image during build                                                                                              | Containerfile, .dockerignore                                  | 🔴 Critical | 🟢 Low    | ✅ Controlled         | .dockerignore excludes .env, *.pem, _.key, _.token, credentials_, secrets_, .gitconfig; Containerfile does not COPY any credential files; secrets are mounted at runtime only; Comment in Containerfile line 4 explicitly states secrets are never baked in                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | code_review |
| CT-002 | Host SSH keys, GPG keys, cloud credentials, or Kubernetes config stolen by container                                                         | scripts/detect-mounts.sh                                   | 🔴 Critical | 🟢 Low    | ✅ Controlled         | detect-mounts.sh uses an allowlist approach -- only explicitly listed directories are mounted; Sensitive directories (.ssh, .gnupg, .kube, .aws, .config/gcloud, .docker/config.json, .azure, .oci, .vault-token, .netrc) are documented as never mounted; Functional mounts are limited to ~/bin (read-only)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                            | code_review |
| CT-003 | Telemetry or tracking data exfiltrated from container sessions                                                                               | container/entrypoint.sh                                    | 🟡 Medium   | N/A       | 🚫 Not Applicable    | entrypoint.sh lines 12-14: DISABLE_TELEMETRY=1, CLAUDE_CODE_DISABLE_TELEMETRY=1, DO_NOT_TRACK=1; CLAUDE_CODE_SKIP_UPDATE_CHECK=1 prevents update-check network calls                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     | code_review |
| CT-004 | Container git identity (llm@riotbox) commits pushed to remote repositories                                                                   | hooks/pre-push                                             | 🟡 Medium   | 🟢 Low    | ✅ Controlled         | hooks/pre-push blocks pushes containing commits authored by any recognised container identity (llm@riotbox current; claude@riotbox, llm@localhost, riotbox@local legacy); scripts/reown-commits.sh provides a workflow to rewrite commit authorship before pushing; install-hooks task automates hook installation                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                       | code_review |
| CT-005 | Cross-session conversation history or credential leakage between projects                                                                    | scripts/mount-projects.sh, scripts/sync-claude-settings.sh | 🟠 High     | 🟢 Low    | ✅ Controlled         | mount-projects.sh creates per-project session directories under ~/.local/share/riotbox/ with 700 permissions; The real ~/.claude directory is never mounted; each session gets its own isolated directory; CLAUDE_CONFIG_DIR is set in entrypoint.sh to point to the session directory; .credentials.json is the only file bind-mounted RW from the host; all other config is copied                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     | code_review |
| CT-006 | Container modifies host directories in audit/read-only mode                                                                                  | scripts/mount-projects.sh                                  | 🟠 High     | 🟢 Low    | ✅ Controlled         | RIOTBOX_READONLY=1 changes mount suffix to :ro,z (mount-projects.sh line 147); Read-only mount is enforced at the container runtime level; Unowned project directories auto-switch to podman's `:O` overlay (no host SELinux relabel; ephemeral writes); the host source is never modified regardless of any `RIOTBOX_READONLY` setting                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | code_review |
| CT-007 | Destructive git operations (force push, delete branches) from within container                                                               | Containerfile (git config)                                    | 🟡 Medium   | 🟡 Medium | Partially Controlled | receive.denyNonFastForwards=true prevents non-fast-forward pushes (Containerfile line 575); receive.denyDeletes=true prevents branch deletion via push (Containerfile line 576); Session branch mechanism uses --ff-only merge (session-branch.sh line 141)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | code_review |
| CT-008 | Shell variable word-splitting in launch.sh enables argument injection                                                                        | libexec/launch.sh                                          | 🟡 Medium   | 🟢 Low    | ✅ Controlled         | All word-split variables (PROJECT_VOLUME_FLAGS, MOUNTS, NESTED_FLAGS, NET_FLAG) are populated by trusted scripts (mount-projects.sh, detect-mounts.sh); mount-projects.sh documents the space limitation and uses sanitized project paths (line 17-21); shellcheck disable=SC2086 comment acknowledges intentional word splitting; CONTAINER_EXTRA_ARGS only used in build.sh (not launch.sh) and defaults to empty; the one user-controlled word-split variable in launch.sh, RIOTBOX_EXTRA_ARGS, is opt-in and gated by extra_args_gate (confirmation prompt + RIOTBOX_EXTRA_ARGS_ACK + bare-`--` rejection), with its risk treated under CT-021                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                         | code_review |
| CT-009 | Non-git-tracked files not covered by git-based backup mechanism                                                                              | libexec/checkpoint.sh                                      | 🟡 Medium   | 🟡 Medium | ⚠️ Risk Accepted     | libexec/checkpoint.sh builds each snapshot in a throwaway index (GIT_INDEX_FILE, seeded by copying the project index) and seals it with git commit-tree, so refs/riotbox/checkpoints/<timestamp> captures tracked, staged, unstaged AND untracked files; The snapshot writes no branch, no tag, and no worktree or index state, so nothing about the capture depends on the repository being quiescent; That ref plus every branch and tag is pushed to the bare store under ~/.local/share/riotbox/backups/; Residual gap: paths excluded by .gitignore or by the managed .git/info/exclude block are still not captured, by design -- the block lists runtime artifacts only, so a secret the project ignores is not backed up either; The container is disposable (--rm); ignored build artifacts can be regenerated                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                  | code_review |
| CT-010 | Predictable session directory key enables pre-population attack                                                                              | scripts/mount-projects.sh                                  | 🟢 Low      | 🟢 Low    | 🚫 Not Applicable    | Session directory (~/.local/share/riotbox/<key>) is on the host filesystem, outside the container; mkdir -p + chmod 700 ensures correct ownership and permissions (mount-projects.sh lines 163-164); The session key is deterministic from project paths but pre-population requires host-level write access to ~/.local/share/riotbox/; A malicious project file inside the container cannot write to the host session directory                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        | code_review |
| CT-011 | LLM modifies or deletes host project files via read-write bind mount                                                                         | scripts/mount-projects.sh, container/agent-wrapper.sh      | 🟠 High     | 🟡 Medium | ⚠️ Risk Accepted     | Local bare backup outside the container mount tree, cloned with --no-hardlinks --dissociate so it shares no object files with the project and borrows none through objects/info/alternates (libexec/checkpoint.sh); Pre-session snapshot of tracked, staged, unstaged and untracked files at refs/riotbox/checkpoints/<timestamp>, built in a throwaway index and sealed with git commit-tree, so the user's branch, tag set, worktree, index and HEAD are untouched; riotbox checkpoints / checkpoint-tag / checkpoint-prune are the discovery and management surface, since git tag, git describe and git push never see the namespace and git log --all shows the commits without naming them; Session branches offered for interactive shell sessions; Container isolation from host credentials (.ssh, .gnupg, .kube, .aws); Non-git-repo warning when checkpoint protection is unavailable; RIOTBOX_READONLY=1 option for audit/read-only sessions; LIMITATION: the snapshot refs live INSIDE the read-write bind mount and are agent-writable -- the agent can delete or rewrite them like any other ref. Only the bare backup is beyond its reach, and only for stores cloned with --no-hardlinks --dissociate: a store created by an earlier RiotBox was hardlinked to the project, so writing an object under <project>/.git/objects corrupted the backup in place without ever touching the store directory, and that isolation guarantee was false until this change. See README 'Upgrading from checkpoint tags' for forcing a fresh clone                                                                                                                                                                                                                                                                                                                                                                                                                                         | code_review |
| CT-012 | API key exposed to all container processes via environment variable                                                                          | libexec/launch.sh, libexec/egress-lib.sh, internal/egress/inject | 🟡 Medium   | 🟢 Low    | ⚠️ Risk Accepted     | Container is disposable (--rm) and single-purpose; API key only accessible within the container boundary; OAuth token alternative documented and supported; Container cannot access host network credentials; MITIGATED IN EGRESS MODE for keys in the provider table (internal/egress/inject/providers.go): with RIOTBOX_EGRESS=1 the agent holds the placeholder riotbox-egress-placeholder and the session's Envoy proxy overwrites the key's header on requests to that provider's host (upstream Host pinned to it), terminating TLS for those hosts only with a per-session CA (30 days, critical X.509 name constraints for those hosts, IP addresses excluded, private key never written) whose certificate alone is mounted into the agent; keys reach riotbox-core only over a pipe, are dropped from its environment before it runs the engine, and live only in the 0600 files of a 0700 secrets dir on tmpfs ($XDG_RUNTIME_DIR, else /run/user/<uid>, each only when a 0700 dir the user owns on tmpfs; a launch with keys and neither fails before creating anything), kept on tmpfs and never written to persistent disk unless the system swaps them out (use encrypted swap), mounted read-only into the proxy alone (core dumps off), deleted at teardown, on rollback and by the sweep (under every qualifying runtime dir); the mount gate refuses agent mounts of the runtime dirs and their ancestors; the launch refuses RIOTBOX_EXTRA_ARGS that would set an injected key (-e/--env NAME=..., --env-file, --secret type=env) or share a PID namespace (--pid other than private), as launch.sh keeps the keys in its environment for the session; RESIDUAL: keys not in the table, keys whose base URL points elsewhere, and every key outside egress mode still enter the container (the egress launch names them, except a key added by a bare -e NAME in RIOTBOX_EXTRA_ARGS; a base URL set there is not seen by the injection decision); OAuth logins (Claude .credentials.json, opencode and Pi auth.json) are unchanged; a hijacked agent can still spend an injected key's quota through the proxy; a provider that reflected request headers would show the agent the key (Anthropic and OpenAI, the two checked, do not reveal it; OpenAI echoes sk-…****; the other providers were not checked); with injected keys a corporate or TLS-inspection CA forwarded in NODE_EXTRA_CA_CERTS, SSL_CERT_FILE, CURL_CA_BUNDLE or REQUESTS_CA_BUNDLE is replaced, so TLS-inspecting networks are unsupported in that mode                                                                                                            | tests/egress-launch.venom.yml, internal/egress/inject, internal/egress/state, internal/egress/pod (e2e) |
| CT-013 | Reduced isolation in nested container mode                                                                                                   | libexec/launch.sh, container/nested-podman-setup.sh        | 🟠 High     | 🟡 Medium | ⚠️ Risk Accepted     | Opt-in only via explicit RIOTBOX_NESTED=1 or nested-run/nested-shell commands; README documents the privileged trust model; Rootless podman still enforces user namespace isolation; No --privileged flag, but the flag set is broad. Outer launch passes: `--userns=keep-id:uid=$(id -u),gid=$(id -g),size=65536` and `--user $(id -u):$(id -g)` (the userns flag widens keep-id's 1-uid mapping so the inner has subordinate uids to subdivide; bind-mounted host paths still keep their host ownership. Both knobs are required for accounts where host uid != gid: the userns flag sets the kernel id_map, and the `--user` flag bypasses podman's `/etc/passwd` rewrite that otherwise stamps `llm:x:host_uid:host_uid` and starts the process with egid=host_uid, which silently breaks nested mode), `--device /dev/fuse` (storage), `--device /dev/net/tun` (pasta networking — host /dev/net/tun perms still gate access), `--security-opt label=disable` (SELinux off — container_t-to-container_t transitions are denied by default policy), `--security-opt unmask=ALL` (removes every default OCI mask AND readonly path on /proc and /sys; verified that narrower targets like `unmask=/proc/sys` or `unmask=…ping_group_range` do NOT work — inner crun fails on EROFS or `mount proc to proc`), `--cap-add=SYS_ADMIN` (inner crun's sethostname/mount calls; bounded by the outer userns). Inside the container nested-podman-setup.sh: (1) writes v3 file caps on newuidmap/newgidmap via `setcap -n $(id -u)` — v2 caps silently no-op when the process is not root in the host userns, which is the keep-id case; (2) writes /etc/sub{u,g}id as ranges that cover the outer's mapped uids minus uid 0 (kernel restriction) and minus the user's own uid (newuidmap restriction); (3) overrides ~/.config/containers/storage.conf to vfs (nested overlay/fuse-overlayfs makes inner crun fail on `mkdir /run/secrets`) | code_review |
| CT-014 | LLM can bypass git guardrails via local operations not covered by receive.deny*                                                              | Containerfile (git config), container/session-branch.sh       | 🟡 Medium   | 🟢 Low    | ⚠️ Risk Accepted     | Local bare backup outside container mount tree (the LLM cannot access it); Pre-session snapshots at refs/riotbox/checkpoints/* survive history rewrites: they sit outside refs/heads and refs/tags, which is all that git reset --hard, rebase, commit --amend, branch -D and tag -d can move, so no ordinary destructive git operation touches them; A whole-repo rewrite tool that walks every ref under refs/ (git filter-repo, git filter-branch --all -- 'git rev-list --all' does include refs/riotbox) can still rewrite the local copy, which is why the backup copy is pushed without --force and cannot be overwritten by one (see CT-017); README documents: "The agent can rewrite git history. Force-pushes, rebases, and git reset --hard are all available"; README documents: "RiotBox includes several layers of protection, but none are foolproof"                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                    | code_review |
| CT-015 | Runtime package installation by LLM including potentially malicious packages                                                                 | container/AGENTS.md (system prompt)                        | 🟡 Medium   | 🟢 Low    | ⚠️ Risk Accepted     | Container isolation — packages cannot affect host; Container is disposable (--rm) — packages do not persist outside named cache volumes; System prompt: "You have FULL permission to install packages...Do not ask"; README: "The agent can install arbitrary packages...These run inside the container and can't affect the host"; Named cache volumes can be pruned (podman volume rm)                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                 | code_review |
| CT-016 | Taskfile dotenv injection via .env file overriding container launch parameters                                                               | Taskfile.yml                                               | 🟠 High     | 🟢 Low    | 🚫 Not Applicable    | The runtime CLI (bin/riotbox) does not invoke `task` at all — Taskfile/dotenv loading happens only in maintainer dev workflows (`task build`/`test`/`lint`/`release`), never in the user runtime path, so project .env files cannot influence container launch; .dockerignore excludes configs/.env* patterns; dotenv is a standard Taskfile pattern for local development overrides                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                     | code_review |
| CT-017 | Backup force-push overwrites previous known-good checkpoint state                                                                            | libexec/checkpoint.sh                                      | 🟡 Medium   | 🟢 Low    | ⚠️ Risk Accepted     | Snapshot refs are pushed WITHOUT --force (refspec refs/riotbox/checkpoints/*:refs/riotbox/checkpoints/*), so a local snapshot ref rewritten inside the container cannot overwrite the pristine copy already in the store: the push is rejected as non-fast-forward and the store keeps the original object (verified on git 2.52.0). A snapshot ref merely deleted locally is not pushed at all, so the store copy survives that too; checkpoint.sh distinguishes the two outcomes: if THIS launch's snapshot landed it reports which other refs were refused and how to restore or drop each one, and only reports 'no protection' when this launch's snapshot really is absent; Heads and tags ARE force-pushed (+refs/heads/*, +refs/tags/*) because rewriting is expected there; each forced branch update is echoed line by line so the user sees that a backed-up branch was replaced rather than extended; Snapshot ref names carry the launch timestamp, and update-ref is given an empty expected-old-value, so two launches cannot silently clobber one snapshot with another; Backup bare repo is outside the container mount tree (the LLM cannot access it); README documents recovery via an explicit refspec, because a default fetch, --tags and clone all skip refs/riotbox: git fetch <store>.git 'refs/riotbox/checkpoints/*:refs/riotbox/checkpoints/*'                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                              | code_review |
| CT-018 | Container has effective root on host via bind-mounted podman socket                                                                          | libexec/launch.sh, libexec/socket-vars.sh, bin/riotbox     | 🔴 Critical | 🟠 High   | ⚠️ Risk Accepted     | Opt-in only via explicit RIOTBOX_SOCKET=1 or socket-run/socket-shell commands; README "Container runtime modes" documents the host-root trust delegation explicitly and offers nested mode as a more-isolated alternative (cf. CT-013); Mutually exclusive with RIOTBOX_NESTED=1 (launch.sh refuses to start if both set — emits an actionable error); Socket detection requires the user to have explicitly enabled the user-level podman.socket on the host (`systemctl --user enable --now podman.socket`); no auto-start of the socket — failure to find it is loud, not silent; The bind-mount itself adds `-v <host_sock>:/run/podman/podman.sock` and `-e CONTAINER_HOST=unix:///run/podman/podman.sock` to the otherwise-default container; all other security defaults (keep-id userns, SELinux on, masked /proc/sys, no SYS_ADMIN cap) remain intact; The trust delegation is in the API surface, not the runtime profile: a client with socket access can request `podman run --privileged --pid=host -v /:/host` and exec into host root; This is the same delegation Docker Desktop ships by default and the same pattern CI runners use with `-v /var/run/docker.sock`; well-trodden, but a well-known attack vector; Mitigation in this codebase: documentation + explicit opt-in + naming the trust cost in the WARNING printed by socket-run/socket-shell recipes; `socket_check_alive` probe (5s timeout) means a wedged socket on the host fails the launch loudly rather than hanging mid-session; Residual is rated against likelihood-of-accidental-invocation (the opt-in gate + WARNING surface the trust cost at each entry point); impact-given-invocation remains Critical, which is why this rates strictly worse than CT-013's nested mode                                                                                                                                                                  | code_review |
| CT-019 | Persistence loss surprise for unowned project directories (writes vanish on container exit)                                                  | scripts/mount-projects.sh                                  | 🟢 Low      | 🟡 Medium | ⚠️ Risk Accepted     | Unowned project paths auto-switch to podman's `:O` overlay so the launcher succeeds without modifying host SELinux labels; the tradeoff is that writes to those paths live in an ephemeral upper layer and are discarded on container exit; A one-line warning under `RIOTBOX_OVERLAY=1` names the affected paths so the persistence delta is visible at launch; README "Unowned project directories" section documents the constraint; The alternative (refuse to start) would make the tool unusable for vendor trees and shared checkouts; The alternative (copy-in to a riotbox-owned dir) introduces drift between the source and the working copy and is poor UX for large trees; This is a chosen behavior, not an oversight — the user who points at code they don't own should not expect their edits to persist there                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                          | code_review |
| CT-020 | opencode plugin code (user-configured npm/git) persists across sessions and projects in a named volume and auto-executes on opencode startup | scripts/detect-mounts.sh, agents/opencode/sync-settings.sh | 🟡 Medium   | 🟢 Low    | ⚠️ Risk Accepted     | Plugins are declared by the user in their own `~/.config/opencode/opencode.jsonc` `plugin` array — the same trust the user already extends running opencode on the host; not LLM-installed and not riotbox-injected; opencode runs `bun install` and executes plugin code only inside the disposable container, so a malicious plugin cannot reach the host; The cache is a named volume (`riotbox-cache-opencode`, mounted at `~/.cache/opencode`) and is prunable via `podman volume rm riotbox-cache-opencode` — nothing persists on the host outside it; Integrity is bounded only by what the user pins in each plugin entry (version/git ref), the same supply-chain exposure they accept by listing the plugin (cf. the Claude Code plugin persistence concern); sync-settings.sh deliberately does NOT copy the host's generated `node_modules`/`package.json`/`package-lock.json`/`bun.lock`/`.gitignore` into the per-session config, so host-built native binaries never cross the host→container boundary — the install is rebuilt in-container against the container platform                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                               | code_review |
| CT-021 | Arbitrary run-time engine flags via RIOTBOX_EXTRA_ARGS can weaken or disable container isolation (e.g. --privileged, -v /:/host, --security-opt label=disable, --pid=host) | libexec/extra-args.sh, libexec/launch.sh                   | 🔴 Critical | 🟢 Low    | ⚠️ Risk Accepted     | Opt-in only; value comes from trusted config/env, never untrusted input; `extra_args_gate` prints a WARNING and requires `[y/N]` confirmation (default No) on every interactive launch; non-TTY launches abort unless `RIOTBOX_EXTRA_ARGS_ACK=1` is set as an explicit acknowledgment; a bare `--` token is rejected so the launcher's own trailing `-w`/image cannot be turned into positionals; flags are appended after managed flags so the user sees exactly what they added; same trust philosophy as the build-time `CONTAINER_EXTRA_ARGS` escape hatch                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                           | code_review |
| CT-022 | Container replaces a mount source or `.projects` in the read-write session dir with a symlink, so the next launch's host-side code follows it to an arbitrary host path, or plants legacy-layout entries for the migration to import as trusted state | scripts/mount-projects.sh, scripts/lib/session-state.sh, agents/*/sync-settings.sh, libexec/remove-session.sh, libexec/reset-session.sh, libexec/list-sessions.sh | 🔴 Critical | 🟢 Low | ✅ Controlled | Every mount source RiotBox creates for a session lives in `~/.local/share/riotbox-state/<key>/`, which is never mounted whole, so the container cannot reach the entry it would have to replace; `ensure_real_dir` replaces a symlink or non-directory at each source; the migration from the legacy in-session paths runs once per entry (recorded in `<state>/.migrated` under `.migrate.lock`), removes planted links without following them, re-checks each moved entry and never merges; every agent sync and the `.projects` write stage out of the container's reach and rename into place, under a per-project `flock`; `.projects` is read with one nofollow, non-blocking, 64 KiB-capped open and printed through the shared terminal sanitiser; session commands act only on directories carrying `.projects`, so the rootless app tree survives `--all`. Residual (see [Session state directory](#session-state-directory)): a running session can make a concurrent launch abort with `changed during sync`; a second launch empties a running opencode session's config copy; a future migration entry gets one import window; a project that is an ancestor of the data dir mounts all of it read-write, with a warning at each launch | tests/session-state.venom.yml, tests/session-commands.venom.yml, tests/sync-claude-settings.venom.yml, tests/agents.venom.yml |
| CT-023 | Agent rewrites the riotbox host config (bash that riotbox sources as the user) through a read-write mount that reaches it (`riotbox ~`, a dotfiles repo the config links into), or a launcher sources a config another user could write | scripts/lib/host-config.sh, scripts/lib/bind-mounts.sh, libexec/launch.sh, libexec/hub.sh, scripts/preflight.sh, scripts/mount-projects.sh, scripts/detect-mounts.sh | 🔴 Critical | 🟡 Medium | ✅ Controlled | `riotbox_config_vet` refuses a config whose file, directory or link-holding directories are owned by another user or writable by group/other; `config_protect_mounts` pins the directories above the config's real directory and mounts it read-only under a reaching read-write mount, and refuses the mounts it cannot protect (read-write mount of the directory or a link on its path, overlay upperdir/workdir, nested or `CAP_SYS_ADMIN` launches, unparseable `--mount`, link loops). Residual (see [Host config](#host-config-sourced-as-bash)): ancestors beyond those checked, `--volumes-from`/named volumes/`--rootfs`, docker unverified, system config dir out of scope, and under `riotbox ~` the agent can still edit `~/.bashrc` | tests/host-config.venom.yml, tests/bind-mounts.venom.yml, tests/config-protect-e2e.venom.yml |
| CT-024 | Agent in a traced session (`RIOTBOX_EXEC_TRACE`) ptraces other same-uid processes in its container (egress listeners, headroom proxy), edits or deletes its own trace log, or plants symlinks in the trace root | libexec/trace-lib.sh, container/run-main.sh, scripts/lib/trace-wrap.sh, cmd/riotbox-core/trace.go, internal/trace | 🟡 Medium | 🟢 Low | ⚠️ Risk Accepted | Opt-in: off unless `RIOTBOX_EXEC_TRACE=fast\|full`, and a bad value is refused before any side effect; `--cap-add=SYS_PTRACE` is added only to traced launches, by riotbox itself (after egress's refusal of a user `--cap-add`, never through `RIOTBOX_EXTRA_ARGS`); it is bounded by the user namespace and gives no more than the agent's passwordless `sudo` already does; no `--seccomp-bpf`, so `no_new_privs` is not set on the agent; trace root and session dir 0700, log 0600; `trace_start` refuses a symlinked or foreign-owned root and an existing session dir (plain `mkdir`), so a planted link cannot redirect the `chmod` or become the next agent's mount; only the session's own dir is mounted; sessions are swept after 7 days and a future-dated mtime cannot pin one; the notice is always printed and `full` warns of secrets; the host reader treats the log as hostile (refuses a FIFO, symlink or directory as `trace.log`, escapes control characters, caps a line at 4 MiB, accepts only an upper-case errno token, no panics on any line); the image must carry `strace` and a traced session refuses to start without it, never falling back to untraced. Residual: the agent can edit, truncate or delete its own log by design, so the log is audit evidence only, never proof; a full disk truncates it silently; with a project mount that holds the data dir (`riotbox ~`) the agent can read every session's trace log and write the trace root, and the launch refuses a planted symlink but cannot stop tampering; the log holds argv (and in `full` mode I/O buffers), so it can contain secrets; only one tracer can attach to a process; inner podman under strace and the built image were not tested | tests/exec-trace.venom.yml, internal/trace and cmd/riotbox-core Ginkgo specs |
