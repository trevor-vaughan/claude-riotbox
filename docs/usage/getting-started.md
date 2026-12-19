# Getting started: your first session

For a developer who has installed RiotBox (see [installation.md](installation.md)) and wants to know what happens when they run it: what the agent can touch, how to review its work, and how to keep or undo it. This page walks through one session and links to the reference pages for detail.

Back to the [usage guide](README.md) · [project README](../../README.md)

## Before you run

- **The agent has read-write access to your project and passwordless `sudo` inside the container.** It can delete files, rewrite git history and install packages. Your SSH keys and everything else outside the mounted directories are out of its reach, but some credentials are shared on purpose: your Claude OAuth file is bind-mounted read-write, the cloud credential files named by `GOOGLE_APPLICATION_CREDENTIALS`, `AWS_SHARED_CREDENTIALS_FILE`, `AWS_CONFIG_FILE` and `KUBECONFIG` are mounted read-only when those variables are set, and `AWS_PROFILE` and `AWS_REGION` are passed through. See [safety.md](safety.md), [mounts.md](mounts.md) and `RIOTBOX_CREDFILE_VARS` in [agents.md](agents.md).
- **The network is open by default.** The container has the same outbound access as any rootless podman container. `RIOTBOX_EGRESS=1` restricts it to an allowlist ([egress.md](egress.md)); `RIOTBOX_NETWORK=none` removes it.
- **A checkpoint is taken before every read-write session.** RiotBox snapshots the project, including uncommitted and untracked files but not gitignored ones, to `refs/riotbox/checkpoints/<timestamp>` and pushes it to a backup under `~/.local/share/riotbox/backups/` that the agent cannot reach. Your branch, index and working tree are not touched. Untracked secret-like files (`.env*`, `*.pem`, `*.key`, `id_rsa*`, `.npmrc` and similar) and dependency trees (`node_modules/`, `.venv/`, `target/`, `vendor/` and similar) are never snapshotted; committed files always are ([full list](safety.md#built-in-protections)). `RIOTBOX_CHECKPOINT=0` turns this off, and the session then has no undo.
- **Untracked files over 10 MB are not in the snapshot.** RiotBox lists each one on stderr when it skips it. Raise the limit with `RIOTBOX_SNAPSHOT_MAX_MB`, or `git add` the file.
- **A project that is not a git repository has no checkpoint.** `run` warns and continues; `shell` and `resume` offer to create a repository first, on a terminal only.
- **`run` works on your current branch.** `shell` and `resume` offer to create a `riotbox/<id>` session branch instead; on a clean exit it is fast-forward merged into your branch and deleted ([session branches](safety.md#session-branches)).
- **Commits carry the RiotBox identity**, `LLM (riotbox) <llm@riotbox>`, until you run `riotbox reown`.
- **Sessions of one project can overlap.** RiotBox does not stop you starting a second one, but both agents edit the same checkout, so they can conflict, and separate branches do not help. Run one session per project at a time, work from a separate clone, or use `RIOTBOX_OVERLAY=1` ([overlay.md](overlay.md)).

## Your first run

From the project's main checkout:

```sh
cd /path/to/your/project
riotbox run "add tests for the auth module"
```

RiotBox prints a banner (agent, project, task, working directory), takes the checkpoint (`checkpoint: <project> → refs/riotbox/checkpoints/<timestamp> (backed up)`), and starts the agent in the container with your project at `/workspace`. The agent runs non-interactively, and the container exits when it finishes. The agent is Claude Code unless you put `--agent=opencode` or `--agent=pi` before the command, as in `riotbox --agent=pi run "..."` ([agents.md](agents.md)).

If you launch from a linked `git worktree`, RiotBox takes the checkpoint and then warns that git will not work in the container: a worktree's `.git` file points at the main repository, which is not mounted. It asks `Continue in the current directory? [y/N]` (the default is No). Without a TTY it warns and continues. Start from the main checkout instead.

## Review what it did

The agent worked in your checkout. `run` printed the checkpoint it took, `refs/riotbox/checkpoints/<timestamp>`; diff against that ref to see exactly what the agent changed:

```sh
git diff refs/riotbox/checkpoints/<timestamp>   # the agent's changes, committed or not
git status                                      # new untracked files, which git diff omits
git log --oneline -10                           # commits the agent made
```

If you do not have the ref, `riotbox checkpoints` lists it.

To look around in the same environment, with the same toolchains, run `riotbox shell` (also `riotbox .`).

## Keep it

Rewrite the agent's commits to your name and email, then push as usual:

```sh
riotbox reown
git push
```

Commit or stash your own edits to tracked files first: `reown` refuses to run while tracked files have staged or unstaged changes, and `--force` does not bypass that. Untracked files do not block it. `reown` needs [git-filter-repo](https://github.com/newren/git-filter-repo) (`pip install git-filter-repo`), asks for confirmation, and **rewrites commit hashes** on the current branch only. It creates a backup tag first and prints its exact name with a restore command. Only reown commits you have not pushed to a shared remote. See [authorship.md](authorship.md).

To stop an agent-identity commit reaching a remote by accident, install the pre-push guard once per repository (or `riotbox install-hooks global` for every repository; that sets `core.hooksPath`, which overrides each repository's own `.git/hooks`):

```sh
riotbox install-hooks
```

The hook aborts a push whose range contains a RiotBox-identity commit.

## Throw it away

List the snapshots, look at what one would change, and restore it:

```sh
riotbox checkpoints
git diff refs/riotbox/checkpoints/<timestamp>
git restore --source=refs/riotbox/checkpoints/<timestamp> -- .
```

`git restore` needs git 2.23 or newer. It overwrites files and recreates deleted ones, but does not move `HEAD` or any branch and does not delete files the agent added. To remove those, preview with `git clean -n -d`, then run `git clean -f -d`; it also deletes your own untracked files, so read the preview first. If the agent committed, those commits stay in history. To drop them, run `git reset --hard refs/riotbox/checkpoints/<timestamp>`. That is destructive and moves your branch to the snapshot; if the tree was dirty when the snapshot was taken, the snapshot is a commit holding that uncommitted work, which then becomes branch history. Resetting the branch to a snapshot, and recovering from the backup when the repository itself is gone, are in [Recovery](safety.md#recovery).

## Next time

A **session** is the agent's saved state for one project (or one set of projects): its conversation history, config and tool data, stored on your host under `~/.local/share/riotbox/`. The same project always maps to the same session ([session-state.md](session-state.md)).

- `riotbox resume` continues the agent's last conversation in that session (`claude --continue`, `opencode run --continue` or `pi -c`).
- `riotbox session-list` lists your sessions.
- `riotbox shell` opens a shell instead of running the agent.
- Every session adds a snapshot ref, and the backup store grows with it. `riotbox checkpoint-prune --keep <N>` and `riotbox backup-prune --keep <N>` trim them ([safety.md](safety.md#recovery)).

## Where next

- [agents.md](agents.md): run opencode or Pi instead of Claude Code.
- [mounts.md](mounts.md): choose which host files and credentials the session sees.
- [egress.md](egress.md): restrict and inspect the session's network access.
- [overlay.md](overlay.md): let the agent work on a copy-on-write view of the project and accept its changes afterwards.
- `riotbox help --all`: every command.
