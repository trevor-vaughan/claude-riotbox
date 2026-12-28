# Safety and security model

For someone assessing what the agent can break, and what RiotBox does about it, including the exec trace that records every program the agent runs. The formal analysis is in the [threat model](../../THREAT_MODEL.md).

Back to the [usage guide](README.md) · [project README](../../README.md)

## What could go wrong

The agent runs autonomously with full write access to your project directory and passwordless sudo inside the container. This is powerful but comes with real risks:

- **The agent can delete your entire project and start over.** It may decide your codebase is too messy to fix and `rm -rf` everything. This has happened.
- **The agent can rewrite git history.** Force-pushes, rebases, and `git reset --hard` are all available.
- **The agent can install arbitrary packages** via dnf, npm, pip, cargo, etc. These run inside the container and can't affect the host, but they can affect the project.
- **The agent can make sweeping refactors** that look correct but subtly break things. Always review changes before merging.
- **Multiple riotbox runs on the same project can conflict** if run concurrently: they share one bind-mounted checkout, so separate branches do not isolate them. Run one session per project at a time, use a separate clone, or use [overlay mode](overlay.md).

### Built-in protections

RiotBox includes several layers of protection, but none are foolproof:

- **Local bare backup**: Before every read-write session (`run`, `shell`, `resume`, and the `nested-`/`socket-` variants), every branch, tag, git-notes ref and checkpoint snapshot is copied to a bare repository under `~/.local/share/riotbox/backups/`.
  - Notes are included because [git-ai attribution](authorship.md#ai-authorship-attribution-git-ai) lives in `refs/notes/ai`, which is outside git's default push refspec and so exists in only one place on disk otherwise.
  - Like branches and tags, notes in the backup are overwritten when they differ, since a `riotbox reown` legitimately rewrites them.
  - The store is named after the project's full path with each `/` turned into `-`, so `/home/you/work/my-project` is backed up to `home-you-work-my-project.git`. Two projects that share a basename never share a store.
  - It holds objects of its own and shares none with the project.
  - A snapshot is stored once and never replaced. If the project's copy of an earlier snapshot no longer matches, the launch warns `some refs were rejected` and the store keeps its own. In releases up to v0.9.0 a session could change stored snapshots, so do not rely on those they stored for a project you suspect was attacked.
  - Only snapshots RiotBox made are copied. It keeps their names and commits in `backups/.made/`, because an agent can create a ref under `refs/riotbox/checkpoints/` too. If the project holds others, the launch prints a `NOTE` with their number and the command that drops one. The commands it prints for such refs turn the project's hooks off. git 2.54 cannot do that for hooks defined in `.git/config`: look for `[hook ...]` there in an editor first. A store you delete or move is filled again with the snapshots on record. Those from v0.9.0 and earlier are not on record, so copy them from the old store ([below](#upgrading-from-checkpoint-tags)).
  - git runs on your project inside a container without a network (from the RiotBox image), not on your host, because an agent can change what git runs in a repository. That adds about a second to a launch, more in a large repository.
  - The snapshot of a project stops after 30 minutes. The launch then warns `the snapshot took over 30 minutes and was stopped — no checkpoint protection!` and continues without one. Ctrl-C ends the launch, also during the backup.
  - git checks every object on its way into the store. The check stops after 5 minutes plus 1 second for each 100 KB to copy (30 minutes at most), or when it needs more memory than half of what the machine has (2 GiB at least). The launch then says that the backup failed and why. A small repository that hits a limit is suspicious: an object can be made to unpack to a huge size.
  - **Some projects have snapshots only here.** A linked worktree and a submodule keep their repository outside the project, and RiotBox does not write snapshots there. `riotbox checkpoints` lists them with the commands to restore one.
  - **Some projects get no checkpoint**, with a warning at each launch: see [Repositories RiotBox does not open](#repositories-riotbox-does-not-open).
  - A partial clone (`git clone --filter`) that lacks objects cannot be backed up: the launch says so and prints the command that fetches them.
  - **Files under a git filter can be stored unencrypted.** RiotBox does not run the filters your config names (git-crypt, sops, nbstripout). A file under one that is new, changed, or only *looks* changed (after `touch`, `cp -a` or a fresh clone) is stored as it is on disk. The launch names up to 10 such files and says `UNENCRYPTED`. `git status` refreshes git's record of the files that did not change, and the next snapshot then holds those as git does. `riotbox checkpoints` marks such a snapshot with `*` and prints how to restore it.
  - For Git LFS, RiotBox compares each file with its pointer, so only changed and new files are stored whole. `riotbox checkpoints` marks such a snapshot with `*` too: use the two commands it prints, or your next commit would put the whole files into history instead of pointers. LFS content that is already committed is not copied to the store, only its pointer.
  - A file outside the project that the project's own git config names (an `include`, `core.excludesFile` or `core.attributesFile`) is not read, because an agent may have chosen it. The launch warns and names it. The same settings in your own `~/.gitconfig`, or in `GIT_CONFIG_COUNT`, do apply.
  - `info/grafts` is not applied: the backup holds the history as it was committed.
  - It lives outside the container's mount tree, so the agent cannot access or modify it.
  - Even if the agent deletes every file and rewrites all history, the backup is intact.
  - **If the backup fails, the session still starts.** A backup that cannot be written (an unwritable data directory, an unreadable or non-repository store, a full disk, a failed object check) prints `WARNING: <project>: backup to <store> FAILED:` with git's error, then `This session has NO protection outside the container mount tree`, and the launch continues with `checkpoint: <project> → <ref> (local only — backup failed)`. Attended and unattended (`run`) launches behave the same: nothing waits for an answer, so a scripted run proceeds. What is still protected is the snapshot ref in the project's own `.git`; it sits inside the read-write mount, so the agent can delete it. Fix the cause and relaunch to get the off-host copy. A snapshot that failed outright (`no checkpoint protection!`) is the same: the launch continues without it.
- **Checkpoint snapshots**: Before each session RiotBox writes a snapshot of the project — tracked, staged, unstaged and untracked files alike — to `refs/riotbox/checkpoints/<timestamp>`.
  - Of a submodule or another repository inside the project it records only the checked-out commit. Commit or copy your work in there before a session.
  - It is built in a throwaway index and sealed with `git commit-tree`.
  - **Nothing is committed to your branch, no tag is created, and your working tree, index and HEAD are left exactly as they were.**
  - Because the ref lives outside `refs/heads` and `refs/tags`, it never appears in `git tag`, never affects `git describe`, and is never published by `git push --tags` (or `git push --all`).
  - One place git does surface it: `--all` means every ref under `refs/`, so `git log --all`, `gitk --all` and any GUI defaulting to all refs show the snapshot *commits*. They are undecorated, with no ref name attached, because no branch or tag points at them.
  - Nothing in git names the snapshots, which is what `riotbox checkpoints` is for. See [Recovery](#recovery).
- **Session branches**: On `shell`, `resume` and `anywhere` sessions, the container offers to create a `riotbox/<id>` branch. The agent works there; on exit the branch is fast-forward merged back so the full commit history lands seamlessly on your branch. See [Session branches](#session-branches).
- **Git repo bootstrapping**: If a project directory isn't a git repo, RiotBox offers to create one so the checkpoint mechanism has something to protect. Empty repos (no commits yet) are handled gracefully — see [Initializing a git repo](#initializing-a-git-repo).
- **Managed `.git/info/exclude` block**: Before each snapshot, RiotBox injects a managed block into the project's `.git/info/exclude` file so three classes of file are never swept into a snapshot or copied to the backup. It is a git ignore list, so it applies to everything that reads ignores, not only snapshots: untracked files that match it are also hidden from `git status`, `git add -A` and `git clean`, for you and for the agent. That includes a new `.env` the agent wrote, and it keeps the agent's own `git add -A` from committing a secret or a dependency tree. See them with `git status --ignored`; commit one on purpose with `git add -f <path>`; list the ignored files `git clean` skips with `git clean -n -d -X`:
  - **Runtime artifacts** — `.headroom/`, `.codegraph/`, `.lola/`, `.claude/settings.local.json`, `CLAUDE.local.md`, `venom.log`, `venom.*.log`.
  - **Dependency and build trees** — `node_modules/`, `.venv/`, `venv/`, `__pycache__/`, `target/`, `.next/`, `.nuxt/`, `vendor/`, `.gradle/`, `.m2/`, `Pods/`, `.terraform/`, `*.egg-info/`, `.pytest_cache/`, `.mypy_cache/`, `.ruff_cache/`. These are reproducible from a lockfile and cost real time and disk: one unignored `node_modules` measured 3.4 s and an 83 MB backup on *every* launch, against 70 ms and 8 KB with it excluded. `dist/` and `build/` are deliberately **not** excluded — they are real source directories often enough that guessing would be worse.
  - **Secrets** — `.env`, `.env.*`, `*.pem`, `*.key`, `id_rsa*`, `id_ed25519*`, `.npmrc`, `.netrc`, `*.p12`, `*.pfx`. A snapshot is copied to the off-host backup, so a credential the project forgot to gitignore would otherwise be copied out of the project on every launch.

  These patterns affect **untracked files only**. Anything you have already committed keeps being snapshotted with its edits — a tracked `vendor/lib/dep.go` or a deliberately committed `.env` template is captured exactly as before. Nothing in the list can drop committed work out of the safety net.

  This file is per-clone and never reaches collaborators (it lives in `.git/`, which is not tracked). You can add your own exclusion patterns anywhere outside the `>>> riotbox managed excludes <<<` markers; RiotBox only ever touches content between them.
- **Per-file size cap on untracked files**: An untracked file larger than **10 MB** is left out of the snapshot, because it would otherwise be hashed and copied into the backup on every launch.
  - Tracked files are never capped. They are already in git, so re-snapshotting one costs nothing.
  - Every skipped file is reported by name and size on stderr.
  - That report is **not** silenced by `RIOTBOX_CHECKPOINT_QUIET`, because it names data that is deliberately left unprotected:

  ```
    WARNING: my-project: snapshot skipped 1 untracked file(s) over 10 MB:
               fixtures/dump.iso        (1.4 GB)
             These are NOT in the snapshot and NOT in the backup.
             Add them to .gitignore, or `git add` them to include them.
             Raise the limit with RIOTBOX_SNAPSHOT_MAX_MB.
  ```

  A skipped file **is not protected**: it stays on disk in the project the agent is handed read-write, and no copy of it exists in the checkpoint or the backup. Set `RIOTBOX_SNAPSHOT_MAX_MB` to change the threshold (for example `RIOTBOX_SNAPSHOT_MAX_MB=500`), or `git add` the file so it is tracked and therefore always captured.
- **Turning checkpoints off**: `RIOTBOX_CHECKPOINT=0` skips the checkpoint for every project in that launch: no snapshot, no backup, and no `git init` offer. It is meant for projects too large to snapshot on each launch; the first backup of a repo copies all of its objects. The agent then works on the project **with no undo**, so every launch says so on stderr, even with `RIOTBOX_CHECKPOINT_QUIET=1`. Only `0` turns it off; any other value still checkpoints.

  ```
  RIOTBOX_CHECKPOINT=0 riotbox ~/src/huge-monorepo
    WARNING: /home/me/src/huge-monorepo: skipped (RIOTBOX_CHECKPOINT=0) — no checkpoint protection!
  ```
- **Git guardrails**: Inside the container, `receive.denyNonFastForwards` and `receive.denyDeletes` are enabled to prevent the most destructive git operations.
- **Container isolation**: The agent can't access your SSH keys, cloud credentials, or anything outside the mounted directories.

### Recovery

Every read-write session starts by snapshotting the whole project — tracked,
staged, unstaged and untracked files — into
`refs/riotbox/checkpoints/<timestamp>`, in the project repo and in the bare
backup. Recovery is finding the right snapshot and putting it back. The
commands below need **git 2.23 or newer** for `git restore`.

**1. Find the snapshot.** No git command lists these refs by name, so ask
RiotBox:

```sh
cd /path/to/my-project
riotbox checkpoints
```

```
Project: /path/to/my-project
  Snapshots (in refs/riotbox/checkpoints — no branch, no tag, so git tag, git describe
  and git push never show them; git log --all shows the commits, unnamed):
    20260804-144825  2 files    refs/riotbox/checkpoints/20260804-144825
  Restore one into the working tree (HEAD and your branches do not move).
  It overwrites files and recreates deleted ones, and DELETES every tracked file
  the snapshot lacks (staged or committed by the agent). It leaves untracked
  files alone. Before you run it, read the throw-away steps in
  docs/usage/getting-started.md:
    git -C /path/to/my-project restore --source=<ref> --staged --worktree -- .
  See what it would change first (git diff never looks at untracked files,
  so a file the snapshot captured that is untracked today shows as a deletion).
  In the name-status list, A = restore deletes it, M = overwritten, D = recreated:
    git -C /path/to/my-project diff <ref>
    git -C /path/to/my-project diff --name-status <ref>
```

The middle column says how much each snapshot holds. RiotBox notes it when it
takes the snapshot, so it does not change meaning as you keep committing:

- `clean` — the tree was clean, so the ref points straight at the commit HEAD
  was on. Nothing uncommitted was captured, because there was nothing to
  capture.
- `initial` — the snapshot has no parent: it was taken on a repo with no
  commits yet, so it holds uncommitted work and nothing else.
- `N files` — the number of paths that differ between the snapshot and the
  commit it was taken on: how much uncommitted work it is holding. RiotBox stops
  counting at 10000 and shows `10000+ files`. `?` means that git could not tell.

The paths it names are always the worktree top level, even when you run
`riotbox checkpoints` from a subdirectory — `restore ... -- .` is relative to
the directory `git -C` puts it in, so a hint naming a subdirectory would
quietly restore only that subtree.

A snapshot marked `*` holds files as they were on disk instead of filtered
([why](#built-in-protections)). For these, use the two `git log ... | git ... restore`
commands that the listing prints instead of the one in step 3. The first
restores all other files, the second those files with their filter switched off.
The second does not touch the index, so that git does not take the unencrypted
content for what to commit. A file that was new is untracked afterwards, and
`git clean -f` deletes it.

A session can write to the project's snapshots, so the listing also says which
ones you can trust to be RiotBox's:

- `(no record)` — RiotBox cannot tell whether it made this one. That is normal for
  a snapshot of v0.9.0 or older whose backup is gone. In any other case look at it
  before you restore it: a session can make one that looks real.
- `REPLACED` — RiotBox made another snapshot under this name. Do not restore this
  one; take the real one from the backup store, which the listing shows below it.

It shows at most 50 of each, and `checkpoint-prune --keep <N>` counts them apart
from the others, so they never cost you a real one.

A file that you or a session told git to overlook (`git update-index
--skip-worktree` or `--assume-unchanged`) is in the snapshot with your edits, and
counts as changed.

The list works without podman, and without the image. RiotBox then shows what the
backup store holds, says why it could not look into the project, and exits with
status 1. `checkpoint-tag` and `checkpoint-prune` need both, because they run git
on the project in a container. Without the image they offer to build it on a
terminal, and otherwise exit with an error.

**2. See what the snapshot would change.**

```sh
git diff refs/riotbox/checkpoints/20260804-144825
```

This diffs the snapshot against your current working tree. One thing to know:
`git diff` never looks at untracked files, so a file that the snapshot captured
and that is untracked in your tree today shows up as a deletion even when it is
sitting on disk.

**3. Put the files back** — this overwrites and deletes files:

```sh
git restore --source=refs/riotbox/checkpoints/20260804-144825 --staged --worktree -- .
```

This overwrites your working-tree files and the index with the snapshot's and
recreates the ones that are missing, including files that were only ever
untracked. It does **not** move HEAD or any branch. It **does delete every
tracked file the snapshot lacks**: files the agent staged with `git add` and
files the agent committed. That includes a file of yours over the size cap that
the snapshot skipped, if the agent's `git add -A` committed it; the copy then
survives only in the agent's commit. It never deletes untracked files, so what
the agent left untracked is still there; removing it, and the `git reset -q`
that unstages the result, are in
[Throw it away](getting-started.md#throw-it-away). `git diff --name-status <ref>`
lists what the restore will do first (`A` = deleted, `M` = overwritten,
`D` = recreated). `--overlay` makes restore delete nothing, which also means
it removes none of the agent's additions.

**4. Or drop the agent's commits too** — the destructive option. Before step 3's
restore, move the branch back to the commit HEAD was on at launch. The listing
prints it as `pre-session HEAD <sha>` on each snapshot's row:

```sh
git reset --hard <pre-session HEAD>
git restore --source=refs/riotbox/checkpoints/20260804-144825 --staged --worktree -- .
```

The second command puts your uncommitted work back, and the rest of
[Throw it away](getting-started.md#throw-it-away) then applies. Do **not** run
`git reset --hard refs/riotbox/checkpoints/<timestamp>`: for a snapshot of a
dirty tree that ref is a synthetic commit holding your uncommitted work, so the
reset makes it your branch tip and turns files that were merely untracked into
committed history. A snapshot labelled `clean` is the pre-session commit
itself, so there both forms agree. `pre-session HEAD none` means the project had
no commits at launch; delete the agent's branch instead
(`git update-ref -d "$(git symbolic-ref HEAD)"`).

**If the repository itself is gone**, restore from the bare backup. Snapshot
refs live outside `refs/heads` and `refs/tags`, so they need an explicit
refspec: a plain `git clone`, a default `git fetch`, and `git fetch --tags` all
bring back branches and tags and **zero** snapshots.

```sh
# Find your store — it is the project's full path with '/' turned into '-'.
# /home/you/work/my-project → home-you-work-my-project.git
ls ~/.local/share/riotbox/backups/

# Into the existing project:
git fetch ~/.local/share/riotbox/backups/home-you-work-my-project.git \
    'refs/riotbox/checkpoints/*:refs/riotbox/checkpoints/*'

# Or into a fresh clone — the clone brings the branches, the fetch brings the snapshots:
git clone ~/.local/share/riotbox/backups/home-you-work-my-project.git my-project-restored
cd my-project-restored
git fetch ~/.local/share/riotbox/backups/home-you-work-my-project.git \
    'refs/riotbox/checkpoints/*:refs/riotbox/checkpoints/*'
```

Then go back to step 1 — `riotbox checkpoints` now lists the recovered
snapshots.

**Keeping one around.** `riotbox checkpoint-tag <timestamp>` promotes a
snapshot to a real tag, `riotbox-snapshot/<timestamp>`, when you want ordinary
git commands to see it. That tag *is* a real tag: until you delete it, it
appears in `git tag`, it changes what `git describe --tags` reports, and
`git push --tags` publishes it. `riotbox checkpoint-prune` deletes snapshots
when you no longer want them; it needs an explicit selector (`--keep <N>`,
`--older-than <N>d`, or `--legacy`), it never writes to the backup store, and
it marks any ref the store has no copy of before asking you to confirm.

`checkpoint-tag` cannot tag a snapshot that is only in the backup store, as all
those of a linked worktree or a submodule are. It exits with an error and prints
the command that fetches it as a tag, with your paths filled in:

```sh
git -C <project> fetch --no-tags ~/.local/share/riotbox/backups/<store>.git \
    refs/riotbox/checkpoints/<timestamp>:refs/tags/riotbox-snapshot/<timestamp>
```

**Reclaiming backup space.** `riotbox checkpoint-prune` never touches the backup
stores, so they keep every snapshot ever taken. `riotbox backups` shows each
store's size. `riotbox backup-prune --keep <N>` or `--older-than <N>d` deletes
snapshot refs from the stores for the current project (or every store with
`--all`), marks any the project no longer holds whole as the only copy, and runs
`git gc` so the space is actually freed. A store never shrinks below the size of
the project's own history, because it mirrors the branches, tags and notes too.
The command also removes temporary files that a killed launch left beside the
stores, and so does the next launch.
`riotbox backup-prune --orphans` deletes whole stores whose project is gone. A
project on an unmounted drive or in a moved directory also counts as gone, so
read the list before confirming. If the project's directory is still there and
only its `.git` is missing, the store is kept: an agent may have deleted the
`.git`, and the store is then the only copy.

### Repositories RiotBox does not open

A `.git` file, or an `alternates` file in the repository, can name any directory
on your machine, and an agent can write both. RiotBox opens a repository outside
the project only if that repository names the project as its checkout, which an
agent of a session on the project cannot arrange. Otherwise there is **no snapshot
and no backup**. The launch goes on, says so, and prints the command that helps:

| Project | What to do |
|---------|------------|
| Clone that borrows objects (`git clone --shared` or `--reference`) | `git repack -a -d`, then remove `.git/objects/info/alternates`. RiotBox up to v0.9.0 did back these up; until you do this, they now have no protection. |
| `git init --separate-git-dir` | `git -C <project> config core.worktree <project>` |
| Linked worktree that was moved | `git -C <main repository> worktree repair <worktree>` |
| `.git` that is a symbolic link, or made by `git-new-workdir` | make a clone of its own, and work there |
| File or directory in `.git` that is a link to outside the project, such as `.git/info/exclude` in your dotfiles | replace the link with a copy of what it leads to |
| FIFO or device in `.git`, or one named `.gitignore` or `.gitattributes` | remove it |

A project whose path a container cannot mount, such as one with a `:` or a space
in it, is not launched at all: see
["cannot be mounted"](troubleshooting.md#cannot-be-mounted).

### Upgrading from checkpoint tags

Earlier versions of RiotBox committed uncommitted work to your branch and
tagged it `riotbox-checkpoint/<timestamp>`. If you used one of those versions:

- **`riotbox build` is required.** `container/session-branch.sh` is baked into
  the image and sourced by the entrypoint, so upgrading the package alone
  leaves the old copy running inside the container.
- **Old `riotbox-checkpoint/*` tags are inert but not harmless.** Nothing
  creates or reads them any more, and they still change what
  `git describe --tags` reports. `riotbox checkpoints` lists them separately;
  `riotbox checkpoint-prune --legacy` removes them all.
- **Old `checkpoint:` commits in your history are left alone.** They are
  ordinary commits on your branch and RiotBox never rewrites your history;
  removing them is yours to do, or not.
- **Backups made before this change were cloned with hardlinks**, so they share
  object files with the project the agent is handed read-write and are not
  actually isolated from it. RiotBox does not re-clone a store that already
  exists, so force a fresh one:

  ```sh
  # 1. Move the old store aside (do not delete it until step 4 checks out)
  mv ~/.local/share/riotbox/backups/home-you-work-my-project.git \
     ~/.local/share/riotbox/backups/home-you-work-my-project.git.hardlinked
  # 2. Relaunch — the next checkpoint makes a fresh, fully isolated backup
  riotbox shell /path/to/my-project
  # 3. Copy the older snapshots over: RiotBox has no record of them, so it does not
  git -C ~/.local/share/riotbox/backups/home-you-work-my-project.git fetch \
      ~/.local/share/riotbox/backups/home-you-work-my-project.git.hardlinked \
      'refs/riotbox/checkpoints/*:refs/riotbox/checkpoints/*'
  # 4. Confirm the new store has your branches and snapshots, then remove the old one
  git -C ~/.local/share/riotbox/backups/home-you-work-my-project.git for-each-ref
  ```

- **Backup stores have moved** from `<basename>.git` to the path-derived name
  above. When RiotBox can prove an old basename store belongs to the project it
  is backing up — the store's recorded origin URL is that project — it renames
  it in place and says so. When it cannot, it leaves it alone: on a basename
  collision that store is some other project's history.

### Session branches

When you start an interactive session (`riotbox shell`, `resume` or `anywhere`) against a single-repo workspace, the container prompts you to create a session branch:

```
  Git repo detected on branch 'main'.
  Create session branch 'riotbox/20260309-143022-a1b2c3d4'? [Y/n]
```

If you say yes, the agent works on `riotbox/<id>` instead of your current branch. On clean exit, the session branch is fast-forward merged back so all commits land directly on your branch with their original messages and timestamps:

```
  [session-branch] Session complete. Merging riotbox/... → main...
  [session-branch] 7 commit(s) to fast-forward.
  [session-branch] Fast-forward complete. 7 commit(s) on main, session branch removed.
```

**If the fast-forward fails** (the base branch has diverged since the session started): the session branch is preserved and a recovery hint is printed. No data is lost.

**If the working tree still has uncommitted edits** that checking out the base branch would overwrite: the switch back is refused, so the merge is skipped and the session branch stays checked out. The container says so and prints the resolution (`git stash`, switch, `git merge --ff-only`, `git stash pop`). This one is sticky — until you resolve it, later sessions just continue on that branch, because setup sees it is already a session branch and neither creates nor merges a new one. Untracked scratch files and edits to files that are identical on both branches do not trigger this; git only refuses when the checkout would destroy work.

**If the container is stopped** (`podman stop`): the SIGTERM is passed to the agent, and teardown runs once it exits, as on a normal exit. An agent still running when the stop timeout expires (10 seconds by default) is hard-killed.

**If the container is hard-killed** (SIGKILL, OOM): teardown doesn't run, but the session branch persists on disk and can be merged manually:

```sh
git checkout main
git merge --ff-only riotbox/<id>
```

**Controlling session branch behavior** via environment variable:

| Value              | Behavior                                      |
|--------------------|-----------------------------------------------|
| *(unset)*          | Prompt at session start (default for `shell`, `resume`, `anywhere`) |
| `SESSION_BRANCH=1` | Auto-create, no prompt                        |
| `SESSION_BRANCH=0` | Skip silently (default for `run`)             |

```sh
SESSION_BRANCH=1 riotbox shell   # always create a session branch
SESSION_BRANCH=0 riotbox shell   # never create one
```

Session branching is automatically disabled for `riotbox run` (non-interactive) since those runs are scripted and already checkpoint before starting.

### Initializing a git repo

Checkpoint protection needs a git repo. RiotBox handles the three "missing repo" cases so a session never errors out:

- **Empty repo (no commits yet):** Starting in a freshly `git init`'d directory is fine.
  - A repo with no commits *and* no files has nothing to capture, so the checkpoint step prints `empty git repo (no commits yet) — nothing to checkpoint` and the session continues.
  - If the directory does have files in it, they are snapshotted as a parentless commit in `refs/riotbox/checkpoints/<timestamp>`.
  - Still nothing is committed to a branch and no tag is created, so the repo has no commits and no branch when the session starts, exactly as you left it.

- **Not a git repo:** In an interactive session (`shell`, `resume`), RiotBox asks before creating one:

  ```
    /path/to/project is not a git repository.
    Create one so your work can be checkpointed? [Y/n]
  ```

  RiotBox runs that `git init` in its container, with a copy of your template directory if you have one (`init.templateDir` or `GIT_TEMPLATE_DIR`). If it is over 10 MB or 1000 files, or not readable, RiotBox warns and goes on without it.

  Answer yes (the default) and the directory is initialized and immediately snapshotted to `refs/riotbox/checkpoints/<timestamp>`; nothing is committed to a branch and no tag is created. Answer no and the session continues without checkpoint protection (you'll see the no-protection warning).

- **Inside another repo, with no repo of its own** (e.g. `~/src/parent/sub`, where only `~/src/parent` has a `.git`): in an interactive session RiotBox asks which repo to checkpoint:

  ```
    /home/you/src/parent/sub is inside the git repository /home/you/src/parent.
      1) Use /home/you/src/parent for checkpoints
      2) Create a new git repository in /home/you/src/parent/sub
      3) Do not use a git repository for this run
    Choice [1/2/3] (default 3):
  ```

  `1` snapshots and backs up the whole parent repo, exactly as a launch from the parent would. git warns `adding embedded git repository` for any other repo nested inside the parent. `2` initializes and snapshots `sub` on its own. `3` (the default, and any other answer) runs without checkpoint protection. Only `sub` is mounted into the container either way.

**Controlling repo creation** via environment variable:

| Value                | Behavior                                                                                       |
|----------------------|------------------------------------------------------------------------------------------------|
| *(unset)*            | Prompt on an interactive terminal (default Yes); skip without creating on non-interactive runs |
| `RIOTBOX_GIT_INIT=1` | Always create the repo, no prompt                                                              |
| `RIOTBOX_GIT_INIT=0` | Never create; warn that there's no checkpoint protection                                       |

Inside another repo, the same values apply: `1` creates a repo in the directory, while `0` and non-interactive runs use none. Checkpointing through the enclosing repo is only available from the interactive prompt.

```sh
RIOTBOX_GIT_INIT=1 riotbox run "scaffold a new project" ./new-dir   # init non-interactively
RIOTBOX_GIT_INIT=0 riotbox shell ./scratch                          # never touch the dir
```

Non-interactive callers (`riotbox run`, CI, scripts) never block on the prompt: with `RIOTBOX_GIT_INIT` unset they skip creation rather than create a repo in your directory without consent.

### Recommendations

- **Always use git repos.** The checkpoint and backup mechanisms are your primary safety net.
- **Push to a remote before running the agent.** Belt and suspenders.
- **Review changes before merging.** Run `riotbox checkpoints` for the pre-session snapshot, then `git diff refs/riotbox/checkpoints/<timestamp>` to see everything the agent did — committed and uncommitted alike.
- **Look before you run git in a project after a session you do not trust.** See [below](#git-in-a-project-the-agent-can-write).
- **Use branches.** Run the agent on a feature branch, not main. Session branching automates this.

### Git in a project the agent can write

The agent can write the project's `.git/config` and `.git/hooks`, and git runs commands named there as you: a hook, a `core.fsmonitor`, a filter. Something as harmless as `git status` is enough, and so is an editor or shell prompt that runs it for you.

RiotBox's own commands (the checkpoint before each session, `checkpoints`, `reown`, `repair-notes`, `install-hooks`) run git in a container, where such a command cannot reach your files or the network. Your own git runs on your host, and RiotBox cannot change that. When a session adds such an entry, the launch ends with:

```text
WARNING: this session changed what git runs in /home/you/work/my-project:
           core.fsmonitor=/workspace/tools/watch
           hook hooks/post-checkout (1f3a90c2d4e5)
         Your own git, your editor's included, runs these as you. Check them
         before you use git there: names that start with ./ are in the project, the
         others in its repository (/home/you/work/my-project/.git).
```

RiotBox keeps the list of what it last saw for each project, outside every session's reach. So if a launch is cut short (a closed terminal, a crash), or another session is still running on the project, the next launch reports what was added since: `something, since the last session here began or ended, changed what git runs in ...`. That can also be a change you made yourself. Each change is reported once. The first launch on a project has nothing to compare with and stays silent.

Some tools add entries for good reasons: `git lfs install --local` adds filters, and a hook manager adds hooks. A config or a `.git` that RiotBox cannot check (a link, unreadable, over 1 MB, or not in the usual form) is named as well. Open `.git/config` in an editor, not with git, and remove what you do not recognise. The warning covers every repository in the project, its worktrees and submodules included, and what their settings lead to: files they include, and the hooks in a `core.hooksPath` directory. A project that is no repository itself but holds some is covered too. Such a file is shown as `./<path in the project>`. What lies outside the project is not opened, and the line says `not checked`.

The warning does not cover a script that a hook or a setting calls. With husky, the hooks in `.husky/_` never change and call your `.husky/pre-commit`. So nothing is reported when you switch to a branch with another `.husky/pre-commit`, and nothing when a session edits it: review that file like any other code. The check stops after about 20 seconds, or when there is too much to read, and then says at each launch that the rest is not checked. In a project too large to search in 3 seconds, such as a home directory, it finds repositories in the first three levels only. **A missing warning proves nothing.** It catches what tools and agents do in the ordinary course; a hostile session may find a way to silence it. After a session you do not trust, look at `.git/config` and `.git/hooks` yourself, in an editor, before you use git there. If your project keeps the hooks themselves in version control, such as a `.githooks` directory, you get a line whenever a branch switch brings another version of one. In overlay mode the project is unchanged until you accept, so look for `.git/config` and `.git/hooks` in `riotbox overlay-diff`.

## Security model

### What's exposed to the container

The rows for `~/.claude*`, opencode and Pi apply only to agents that [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in) names; by default none is.

| Resource                                 | Access                       | Notes                                         |
|------------------------------------------|------------------------------|-----------------------------------------------|
| Project directory                        | read-write bind mount        | Your code — the agent needs full access       |
| Session data (`~/.local/share/riotbox/`) | bind mount (`:z`)            | Isolated per project set. Mounted only when `RIOTBOX_HOST_CONFIG` names `claude` |
| Session state (`~/.local/share/riotbox-state/<session>/`) | one bind mount (`:z`) per subdirectory | Never mounted whole, so the container cannot replace a mount source |
| `~/.claude/.credentials.json`            | nested bind mount (RW)       | OAuth token refreshes must write back to host |
| `~/.claude.json`                         | file copy into session dir   | Each container gets a writable snapshot       |
| Agents' API key variables               | environment variables        | Those the named agents read, or the `RIOTBOX_PASSTHROUGH_VARS` list in their place. `RIOTBOX_PASSTHROUGH_EXTRA_VARS` is added whichever agents are named |
| opencode and Pi auth files (`~/.local/share/opencode/auth.json`, `~/.pi/agent/auth.json`, `~/.pi/agent/mcp-auth.json`) | file copies (RW) | Readable whichever `--agent` runs. Only a renewed Pi refresh token is copied back; see [Pi auth](agents.md#pi-auth) |
| Pi config allowlist (`~/.pi/agent/`)     | file copy into state dir     | See [Pi config](agents.md#pi-config); nothing flows back |
| RiotBox config (`~/.config/riotbox/`)    | per-launch copy (read-only, `:z`) | `plugins.conf`, `config`, `mounts.conf`, `egress.conf`; changes never reach the host |
| Host plugins (`~/.claude/plugins/`)      | read-only bind mount         | Merged into session at startup                |
| User scripts (`~/bin`)                   | read-only bind mount         | Available but not writable                    |
| User-defined mounts                      | read-only bind mount by default | From `~/.config/riotbox/mounts.conf`; per-entry `:rw` opt-in. A build cache shared with the host is [a way out](mounts.md#shared-build-caches) |
| Package caches                           | named volumes                | Shared across containers, not with host       |
| Network                                  | enabled; with `RIOTBOX_EGRESS=1`, only through a per-session allowlisting proxy | The agent needs npm/PyPI/crates.io etc. See [Egress proxy](egress.md#egress-proxy) |

### What's NOT exposed

`~/.ssh`, `~/.gnupg`, `~/.kube`, `~/.aws`, `~/.claude` (host conversations), cloud credentials, and anything beyond what is explicitly listed above (unless added to `mounts.conf`). The `.dockerignore` also blocks secrets (`.env`, `*.pem`, `*.key`, etc.) from being baked into the image.

### Other design choices

- **Sudo**: the container user has passwordless `sudo`. The agent often needs to `dnf install` build dependencies, and the container is disposable. This does **not** grant any host privileges.

- **UID and GID mapping**: the container user's UID and primary GID match your host UID and GID.
  - The image is built per-host-user via `--build-arg HOST_UID=$(id -u) --build-arg HOST_GID=$(id -g)`, so the baked-in llm entry already carries the correct UID and GID for the building user.
  - This is the load-bearing alignment that keeps podman's keep-id /etc/passwd rewrite from producing an inconsistent state.
  - At runtime, `--userns=keep-id:uid=$(id -u),gid=$(id -g)` and `--user $(id -u):$(id -g)` are passed explicitly as belt-and-suspenders, for cases where an image is used by a different host user than the one that built it.
  - `fuse-overlayfs` is required for acceptable performance on large images.

- **SELinux**: session bind mounts use `:z`. On a project RiotBox sets the same shared label itself, so that only the directory you named is relabelled, even if another session replaces its path meanwhile. Package caches use named volumes to avoid relabeling overhead. `.claude.json` is copied rather than mounted to avoid `:z` relabeling issues on 600-permission files; `.credentials.json` is bind-mounted RW inside the session directory (a nested mount that avoids the relabeling problem).

- **Tool configs** (`.npmrc`, `.editorconfig`, etc.) are copied at build time, not mounted, so edits inside the container don't affect the host.
  - Auth tokens are stripped from `.npmrc`, `pip.conf`, and `cargo/config.toml` before baking into the image.
  - Credentials embedded in URLs (`https://user:token@host/…`) are removed from those files and from `uv.toml`, leaving the bare URL.
  - Use `mounts.conf` to supply live credentials at runtime.
  - Your `~/.gitignore_global` is copied the same way, and the image's git config sets `core.excludesFile` to it, so your global ignores apply inside the container.
  - If you have none, the image gets [`container/gitignore_global`](../../container/gitignore_global) instead: OS and editor junk, `.env`, and per-user agent state.
  - Your `~/.gitconfig` is never copied. The container's `~/.gitconfig` is baked by the Containerfile and commits as `LLM (riotbox)`, so `reown` and the pre-push guard can recognise them.

- **Nested containers**: `RIOTBOX_NESTED=1` is a privileged mode for running podman-in-podman; default mode keeps a tighter profile. The flag set is:

  - `--userns=keep-id:uid=$(id -u),gid=$(id -g),size=65536` — widens the keep-id mapping so the inner container has a subordinate uid range to carve from, while the outer process still owns its bind-mounted host paths (project dirs and session dir keep their host ownership). Explicit `uid=` and `gid=` are required: podman's default `keep-id` fills the inner GID slot from host_uid, which silently
    misaligns the in-container `/etc/subgid` for users whose host UID and primary GID differ.
  - `--security-opt label=disable` — SELinux confinement off (the default container_t policy denies inner-to-inner transitions).
  - `--security-opt unmask=ALL` — removes every default OCI mask AND readonly path on `/proc` and `/sys`. Inner crun writes `/proc/sys/net/ipv4/ping_group_range` and mounts a fresh `/proc`; narrower targets (verified) do not work.
  - `--cap-add=SYS_ADMIN` — inner crun calls `sethostname` and `mount` during setup; the cap is bounded by the outer userns.
  - `--device /dev/fuse`, `--device /dev/net/tun` — outer storage and pasta networking.

  Inside the container, entrypoint runs `nested-podman-setup.sh` which: (a) writes **v3** file capabilities on `newuidmap`/`newgidmap` via `setcap -n $(id -u) cap_setuid/setgid+ep` — v2 caps don't apply when the running process isn't root in the host's userns, which is why setuid-via-setcap silently no-ops without the `-n` flag; (b) writes `/etc/sub{u,g}id` as up to two ranges that cover the
  outer's mapped uids minus uid 0 (kernel restriction) and minus the user's own uid (newuidmap restriction); (c) overrides `~/.config/containers/storage.conf` to use the `vfs` driver, since nested overlay/fuse-overlayfs makes inner crun fail on `mkdir /run/secrets`. Only used when explicitly requested via `nested-run`/`nested-shell` or `RIOTBOX_NESTED=1`.

- **Socket mode**: `RIOTBOX_SOCKET=1`:
  - bind-mounts the invoking user's rootless `podman.sock` (at `$XDG_RUNTIME_DIR/podman/podman.sock`, or `/run/user/$(id -u)/podman/podman.sock` when `XDG_RUNTIME_DIR` is unset);
  - sets `CONTAINER_HOST` so the in-container `podman` is a thin remote client of the host engine;
  - deliberately does not consider the rootful socket `/run/podman/podman.sock`, because with `--userns=keep-id` it would be unreachable from the in-container user;
  - shares image cache and registry credentials across sessions, but grants the container effective root on the host (anyone with API access to the socket can `podman run --privileged -v /:/host alpine chroot /host`);
  - is mutually exclusive with `RIOTBOX_NESTED=1`.

## Exec trace

`RIOTBOX_EXEC_TRACE` records every program the agent, and everything it
starts, executes in a session. Use it to audit what the agent ran ("did it
curl that?") or to debug why a tool failed. It is off by default.

It is a best-effort audit aid, not a security control: the agent has
passwordless `sudo` and can edit or delete its own log (see
[Limits](#limits-of-the-exec-trace)).

### Using it

Set the variable in the environment for one launch, or export it in your
riotbox config (`~/.config/riotbox/config`, sourced before the launch reads
it) like any other `RIOTBOX_*` switch.

```bash
RIOTBOX_EXEC_TRACE=fast riotbox ~/src/myproject
```

| Value | Records | Cost |
|---|---|---|
| unset or `0` | nothing; the launch is unchanged | none |
| `fast` | every `execve`/`execveat`: time, pid, path, arguments | indicatively 2.2x wall time on an exec-heavy micro-benchmark |
| `full` | every syscall, with I/O buffers cut at 256 bytes | indicatively 4.6x on the same benchmark, and a large log |

Any other value is refused before anything is created. The overhead figures
come from one micro-benchmark (200 runs of `/bin/true` plus a `tar`); real
sessions spend most of their time elsewhere, so treat them as indicative.

Every traced launch prints the log path on stderr. That notice is never
silenced by a `*_QUIET` variable, because the log is sensitive. `full` adds a
warning about the slowdown and about secrets in the log.

A traced container is started with `--cap-add=SYS_PTRACE`. Without it the
kernel ignores the setuid bit of traced programs, which would break the
agent's `sudo`. The image must contain `strace`; run `riotbox rebuild` once
after upgrading, because a traced session refuses to start in an image
without it rather than run untraced.

### Where the log is

```text
${XDG_DATA_HOME:-~/.local/share}/riotbox-trace/<container-name>/trace.log
```

The trace root and each session directory are mode 0700 and the log is mode
0600. The launch refuses to start if the root is a symlink or is owned by
someone else, or if the session directory already exists. Only the session's
own directory is mounted into the container, read-write.

A session directory is removed on the next traced launch once its log has not
been written for 7 days. A modification time set in the future does not keep
a session alive.

### Reading it

```bash
riotbox trace list
riotbox trace log [--session NAME] [--execs] [--follow]
```

`list` shows each session that has a log, newest write first:

```text
SESSION       STARTED               LAST-WRITE            SIZE
demo-session  2026-12-14T05:30:58Z  2026-12-14T05:30:58Z  559
```

`log` prints the strace output as written, with control and other
non-printable characters escaped (`\xNN`, `\uNNNN`) so a log cannot drive
your terminal. Without `--session` it reads the session written last and
names it on stderr. `--follow` keeps printing new lines until interrupted.

`--execs` prints one line per program run: UTC time, pid, path, arguments,
and the errno in brackets when the exec failed. It skips every other
syscall, and reports on stderr how many lines it could not read (a full disk
can cut the last one short). There is no parent pid: strace does not print
it. For a log made by
`strace -f -ttt -e trace=execve,execveat -o trace.log bash -c '/bin/true; /bin/echo hi'`:

```text
2026-12-14T05:30:58.129Z pid=384276 /usr/bin/bash -c "/bin/true; /bin/echo hi"
2026-12-14T05:30:58.133Z pid=384277 /bin/true
2026-12-14T05:30:58.136Z pid=384276 /bin/echo hi
```

The reader treats the log as hostile, since the agent writes it: it refuses
a FIFO, symlink or directory in place of `trace.log`, holds at most 4 MiB of
one line, and rejects an errno that is not an upper-case token.

### Limits of the exec trace

- **Best effort.** The agent has `sudo`, so it can edit, truncate or delete
  its own log, or stop the tracer. Do not treat the log as evidence.
- **One tracer per process.** `gdb` or `strace` run inside the session cannot
  attach to a traced process.
- **A full disk truncates the log silently.** The agent keeps running.
- **The log is sensitive.** It holds the arguments of every program, which
  can include tokens. In `full` mode it also holds I/O buffers. Environment
  values are not printed. Keep the file private.
- **`riotbox ~` exposes it.** A project mount that contains the data
  directory lets the agent read every session's trace log and write the
  trace root. The launch refuses a planted symlink there but cannot stop
  tampering.
- **The tail can be missing.** A program still starting when the session ends
  may not be in the log; the last line is the last exec that finished
  starting.
- **`--follow` follows one file.** It keeps reading the file it opened. If the
  agent truncates, deletes or replaces the log, follow shows nothing new and
  gives no warning.
- **Only podman is verified.** The session directory is mode 0700 and owned by
  you on the host. Inside the container it is writable only because launch.sh
  adds `--userns=keep-id` and `--user` for podman. It adds neither for any
  other engine, so there the container user is likely not you, the log cannot
  be created, and the session refuses to start.
- **Not tested:** inner `podman` under strace (`RIOTBOX_NESTED=1`), and the
  container image itself was not built while this was developed.

How it works: [docs/dev/exec-trace.md](../dev/exec-trace.md).
