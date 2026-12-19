# Commit authorship

For someone who wants agent commits rewritten to their identity or tracked with git-ai.

Back to the [usage guide](README.md) · [project README](../../README.md)

## Reclaiming authorship

After a riotbox run, the container's commits will carry its generic identity (`LLM (riotbox)` \<`llm@riotbox`>). Use `riotbox reown` from the project directory to rewrite those commits with your name and email (read from your `~/.gitconfig`).

By default, `reown` finds every commit on the current branch whose author **or committer** is a container identity (an agent's rebase, amend or cherry-pick of one of your commits leaves it as committer only), starts the rewrite from the oldest one's parent (minimising hash changes to pre-container commits), and rewrites the container identity in the author and committer fields. It asks before rewriting; with no terminal to ask on, pass `--force`. Running it twice is safe — the second run is a no-op.

`reown` refuses to run while tracked files have staged or unstaged changes; commit or stash them first. Untracked files do not block it, and `--force` does not bypass the check.

```sh
cd /path/to/project
riotbox reown              # rewrites all container-authored commits
riotbox reown abc123       # rewrites only commits since a specific ref
```

> **Note:** This uses `git filter-repo` under the hood, which rewrites commit hashes. Only use this on commits that haven't been pushed to a shared remote, or be prepared to force-push. A backup tag named `backup/pre-reown-<YYYYMMDD-HHMMSS>-<hex>/<branch>` is created before rewriting and printed — use `git diff <backup-tag>..<branch>` to verify the result. The tag points at the pre-reown commits, which carry the container identity: delete it (`git tag -d <backup-tag>`) once you are satisfied, because `git push --tags` would publish it. The pre-push guard below blocks such a push, but only where it is installed.
>
> `reown` recognises the current container identity (`llm@riotbox`) and three legacy identities used by older RiotBox versions (`claude@riotbox`, `llm@localhost`, `riotbox@local`), so old commits are also caught.

**Forgetting to reown is a footgun** — pushing a container-identity commit to a shared remote leaks `llm@riotbox` into your project's history. To make that mistake hard to make accidentally, install the pre-push guard hook:

```sh
# Per-repo
cd /path/to/project
riotbox install-hooks

# Or globally (applies to every repo without its own hooksPath)
riotbox install-hooks global
```

The hook checks the push range for any commit whose author or committer email is a container identity (whole-address match; the commit subject is not searched) and aborts the push with a hint to run `riotbox reown` if it finds any. Pushed annotated tags are checked too: the tagger email is matched the same way.

Where it goes depends on where git looks for hooks:

- **Per-repo** installs into the directory git resolves, so a `core.hooksPath` set in the repo, your global config or the system config is honoured. If that directory is not the repo's own `.git/hooks` (a hook manager's `.husky/`, say), `install-hooks` writes nothing, exits 1 and prints a snippet that calls the RiotBox hook from the pre-push file you own. If the global RiotBox hook already covers the repo, it says so instead.
- **`global`** sets git's global `core.hooksPath`. Git then stops running every per-repo `.git/hooks/*` hook other than `pre-push` (`pre-commit` and the rest) in **all** your repositories, so `install-hooks global` asks first (default No) and, without a terminal, needs `--force`. The global hook runs a repo's own `.git/hooks/pre-push` after its own check, passing the same arguments and stdin. If a global `core.hooksPath` that is not RiotBox's is already set, nothing is changed and the command exits 1 with the same snippet.

Existing hook managers (lefthook, husky, pre-commit) are detected and a hint is printed. `riotbox install-hooks --help` lists the options.

`install-hooks` also sets **`notes.rewriteRef`**, which is what keeps [git-ai attribution](#ai-authorship-attribution-git-ai) alive through the rewrites this workflow depends on. git carries notes across `rebase` and `commit --amend` on its own, but only for the refs that key names — and it defaults to `refs/notes/commits`, leaving `refs/notes/ai` out. Rebase before reowning, as most people do, and every attribution note is orphaned before `reown` runs, where nothing can recover it. The value is written to the repo's config for a per-repo install and to your global config for `install-hooks global`; the glob is:

```sh
git config notes.rewriteRef 'refs/notes/*'   # add --global for a global install
```

Use the glob rather than `refs/notes/ai`: setting this key **replaces** git's default instead of adding to it, so naming only the git-ai ref would silently stop carrying your own `git notes` across rebases. An existing value that already covers `refs/notes/ai` is left alone; any other existing value is appended to, never overwritten. `reown` warns if it finds the key unset in a repo that has attribution notes.

## AI-authorship attribution (git-ai)

RiotBox ships [git-ai](https://usegitai.com/) and wires it into every session
automatically — unlike every other feature in this file, it is **on by default**:

| Variable | Effect |
|---|---|
| `RIOTBOX_GIT_AI` | AI-authorship attribution via git-ai (**on by default**; set `0` to disable) |

The check is a strict `1` comparison — enabled when unset or exactly `1`, and
**any other value disables it, including `RIOTBOX_GIT_AI=true`.** `riotbox doctor`
reports such a value as an error. Most other RiotBox flags are also exact
comparisons (`RIOTBOX_CHECKPOINT` is the reverse: only `0` changes anything), but
not all of them are, so check [environment-variables.md](environment-variables.md)
before assuming `true` works.

What lands where:

- Attribution lands in **`refs/notes/ai`** in your repo — not `refs/notes/git-ai`.
  Because the repo is bind-mounted, the notes reach the host with the rest of your
  commits; nothing extra has to be shared.
- **Notes are keyed by commit SHA, so every history rewrite has to carry them.**
  Two mechanisms cover the two rewrites in the usual workflow, and both are
  needed: `notes.rewriteRef` (set by [`riotbox install-hooks`](#reclaiming-authorship))
  covers your `rebase`, and `riotbox reown` remaps them itself across its
  `filter-repo` pass — filter-repo is neither `rebase` nor `amend`, so git's own
  machinery never fires for it. Without the config, a rebase orphans every note
  before `reown` can help.
- **What goes wrong beyond that.** `notes.rewriteRef` only carries notes across
  `rebase` and `commit --amend`. A cherry-pick, a squash, a `reset --soft` and
  recommit, or a rebase whose `--exec` amends each commit orphans the note
  anyway — as does any rewrite done where no git-ai daemon was running to
  re-derive it. **`riotbox repair-notes`** reattaches what content alone can
  still prove:

  ```sh
  riotbox repair-notes            # repair the current branch
  riotbox repair-notes --all      # every local branch and tag
  ```

  It matches in order: an identical tree, then an identical `git patch-id`,
  then per-file byte identity for a squash. A match that is not unique is
  refused and reported rather than guessed — it will not pick a side of a tie
  for you. No line range is ever recomputed: a file's entries transpose only
  where the blob is byte-identical on both sides of the rewrite, which is what
  keeps the recorded line numbers true, and files that churned contribute
  nothing and read `unknown`. It never overwrites a commit that already
  carries a note, because the in-session daemon re-derives notes from its own
  checkpoint store and does that better than any reconstruction here. It
  exits non-zero if any orphan is left unrepaired, so it is usable from a
  script. Progress for each pass goes to stderr and the plan goes to stdout,
  so redirecting stdout captures just the plan.
- `git ai stats`, `git ai blame`, `git ai log`, and `git ai show-prompt` need nothing
  but the repository — they read the notes straight out of it, so no store has to be
  shared.
  - The **binary** is a different matter: RiotBox installs git-ai into the
    image, never onto the host, so these verbs run there only if you have installed
    git-ai on the host yourself.
  - Until you do, the host answers every one of them with
    `git: 'ai' is not a git command` — which looks like missing attribution and is not.
- The daemon's own analytics store (`~/.git-ai` in-container, bind-mounted from
  `~/.local/share/riotbox-state/<session>/git-ai`) is **session-local**, so a bare
  `git ai usage` on the host reports on the host's own store and sees no session at
  all. **`riotbox git-ai`** closes that gap — it merges every session store plus
  your own `~/.git-ai` into one report:

  ```sh
  riotbox git-ai                 # merged summary, last 30 days
  riotbox git-ai --period 7d     # narrow the window
  riotbox git-ai --json          # the merged document
  riotbox git-ai --list          # which stores exist, and what can read them
  ```

  Each store is read through a temporary `HOME` holding a **copy**, never the
  store itself. Reading is not read-only for git-ai — it creates its metrics DB
  and caches a pricing catalogue under `$HOME/.git-ai` — so reading in place
  would make every report mutate the sessions it reports on, archived ones
  included. Reflink makes the copy near-free where the filesystem supports it,
  and only one store is copied at a time. Stores are still read where they live
  rather than registered anywhere, so a `riotbox session-reset` drops that
  session from the report. On a terminal, each store is announced on stderr
  (`[3/20] reading …`) as it is read; redirected stderr stays clean.

  The read also runs with **no network** (`unshare -rn`, the same rule
  [`riotbox tokscale`](commands-and-tools.md#commands) applies). git-ai fetches a models.dev pricing
  catalogue at runtime and offers no setting to stop it — see the note below.
  Every row already carries its cost priced at the time it was written, so
  removing the network leaves every reported figure identical.

  Each store records the git-ai release that wrote it in `.riotbox-version`, and
  that release is the correct reader for its SQLite files, so stores are grouped by
  version. A group with no matching binary is **named and skipped** rather than read
  with a mismatched one, as is a store with no stamp at all. Resolution order per
  group is `$GIT_AI_BIN`, a previously cached binary, a matching `git-ai` on `PATH`,
  then a one-time download verified against the release `SHA256SUMS`. Set
  `RIOTBOX_GIT_AI_NO_FETCH=1` to refuse that download.

  A session store and its stamp are written by the container, so the report does
  not trust them. A stamp that is not a regular file holding a plain version
  number (`1.7.5`, say) gets the store skipped with `has an invalid
  .riotbox-version`, and a store that contains a symlink is skipped with
  `contains a symlink`. The stale `control.sock` and `trace2.sock` that git-ai's
  daemon leaves behind are removed from the private copy and do not cause a skip;
  any other special file, a FIFO say, still does, as does a copy the sockets cannot
  be removed from (`could not be cleaned of sockets`). The private copy is checked
  again after copying, in case a running session changed the store meanwhile. git-ai reads that copy with an
  empty `config.json`. The text report prints as `?` every character from a store
  that a terminal acts on or that makes text read differently from its bytes:
  C0 and C1 controls, DEL, bidirectional-text controls, zero-width characters
  and the Unicode line and paragraph separators.

  `git ai analyze` has no `--json`, so there is nothing machine-readable to merge; it
  stays a per-session command.
- RiotBox disables telemetry, version checks, auto-updates, and daemon log upload
  before the daemon ever starts. **That is not the same as offline.**
  - git-ai also fetches a [models.dev](https://models.dev) pricing catalogue at runtime, into
    `~/.git-ai/internal/models_dev_pricing.json`, and exposes no config key to
    disable it — the four settings above do not cover it.
  - Commit and token figures do not depend on it: each usage row stores the cost computed from the release's
    *embedded* price table when the row was written.
  - `riotbox git-ai` reads with the network removed for this reason; a session container does not.
  - Under `RIOTBOX_EGRESS=1` an opencode session's allowlist no longer includes
    `models.dev` (OpenCode 2 fetches its catalogue from `models.opencode.ai`), so
    git-ai's fetch is refused there.
  - That is harmless for the same reason: the stored costs come from the embedded table.

**Prompts are kept out of the note.** The `authorship/3.0.0` schema carries a
`prompts` object alongside `sessions`, and git-ai can populate it with your
prompt text — the transcript's `user_message` values. The note is the one git-ai
artifact that travels with the repository, so a prompt embedded there is
conversation content a later `git push` could publish without anyone deciding
to. RiotBox therefore pins both `prompt_storage` and `default_prompt_storage` to
`local`, the mode that keeps prompts out of the note. The second key matters
because it is the fallback upstream applies to repositories absent from
`include_prompts_in_repositories`; pinning only the first leaves that path on
whatever upstream ships.

Two honest limits. Upstream offers no `off` — the modes are `default`, `notes`
and `local` — so this keeps prompts out of the shared artifact rather than
stopping capture; prompts may still reach the session-local store, which is
disposable and wiped by `riotbox session-reset`. And
`exclude_prompts_in_repositories` is deliberately **not** used: upstream's help
describes other keys as globs and this one only as "Repos", so there is no
evidence a `*` entry matches anything, and a setting that looks protective while
matching nothing is worse than none.

Independently of all this, `refs/notes/*` is **not pushed by default** — `git
push` ignores it absent explicit configuration — so notes stay in your clone
unless you push them deliberately.
