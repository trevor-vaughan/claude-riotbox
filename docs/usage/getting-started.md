# Getting started: your first session

For a developer who has installed RiotBox (see [installation.md](installation.md)) and wants to know what happens when they run it: what the agent can touch, how to review its work, and how to keep or undo it. This page walks through one session and links to the reference pages for detail.

Back to the [usage guide](README.md) · [project README](../../README.md)

## Before you run

- **The agent has read-write access to your project and passwordless `sudo` inside the container.** It can delete files, rewrite git history and install packages. Your SSH keys and everything else outside the mounted directories are out of its reach, but some credentials are shared: the sign-ins and API keys of each agent you name in [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in) (none until you do; Claude's OAuth file is then bind-mounted read-write), and the cloud credential files named by `GOOGLE_APPLICATION_CREDENTIALS`, `AWS_SHARED_CREDENTIALS_FILE`, `AWS_CONFIG_FILE` and `KUBECONFIG` are mounted read-only when those variables are set. See [safety.md](safety.md), [mounts.md](mounts.md) and `RIOTBOX_CREDFILE_VARS` in [agents.md](agents.md).
- **The network is open by default.** The container has the same outbound access as any rootless podman container. `RIOTBOX_EGRESS=1` restricts it to an allowlist ([egress.md](egress.md)); `RIOTBOX_NETWORK=none` removes it.
- **A checkpoint is taken before every read-write session.** RiotBox snapshots the project, including uncommitted and untracked files but not gitignored ones, to `refs/riotbox/checkpoints/<timestamp>` and copies it to a backup under `~/.local/share/riotbox/backups/` that the agent cannot reach. Your branch, index and working tree are not touched. Untracked secret-like files (`.env*`, `*.pem`, `*.key`, `id_rsa*`, `.npmrc` and similar) and dependency trees (`node_modules/`, `.venv/`, `target/`, `vendor/` and similar) are never snapshotted; committed files always are ([full list](safety.md#built-in-protections)). `RIOTBOX_CHECKPOINT=0` turns this off, and the session then has no undo.
- **Some files vanish from `git status` and `git add -A`, for you as well as the agent.** The checkpoint adds a managed block to `.git/info/exclude`, between `>>> riotbox managed excludes <<<` markers. New untracked `.env*`, `*.pem`, `*.key`, `.npmrc`, `vendor/`, `node_modules/` and similar paths match it, so git treats them as ignored. [Review](#review-what-it-did) shows how to see them.
- **Untracked files over 10 MB are not in the snapshot.** RiotBox lists each one on stderr when it skips it. Raise the limit with `RIOTBOX_SNAPSHOT_MAX_MB`, or `git add` the file.
- **A clone made with `git clone --shared` or `--reference` has no checkpoint** until you make it independent; the launch warns and prints the command. So do a few other layouts ([list](safety.md#repositories-riotbox-does-not-open)).
- **A project that is not a git repository has no checkpoint.** `run` warns and continues; `shell` and `resume` offer to create a repository first, on a terminal only.
- **`run` works on your current branch.** `shell` and `resume` offer to create a `riotbox/<id>` session branch instead; on a clean exit it is fast-forward merged into your branch and deleted ([session branches](safety.md#session-branches)).
- **Commits carry the RiotBox identity**, `LLM (riotbox) <llm@riotbox>`, until you run `riotbox reown`.
- **Sessions of one project can overlap.** RiotBox does not stop you starting a second one, but both agents edit the same checkout, so they can conflict, and separate branches do not help. Run one session per project at a time, work from a separate clone, or use `RIOTBOX_OVERLAY=1` ([overlay.md](overlay.md)).

## Choose what the agent gets from your host

By default a session has none of your agents' sign-ins, keys or config, so Claude Code starts signed out. Either share the host's, once, in `~/.config/riotbox/config`:

```sh
: "${RIOTBOX_HOST_CONFIG:=claude}"   # or opencode, pi, a list such as claude,pi, or all
```

or leave it out, open `riotbox shell`, and sign in there. That sign-in stays with this project's sessions. [Host agent config](mounts.md#host-agent-config-opt-in) explains the difference.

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

`git status` and `git add -A` do not show files that match the managed block in `.git/info/exclude` (see [Before you run](#before-you-run)): a new `.env`, `*.key` or `vendor/` file the agent wrote is invisible to both. To list them, run `git status --ignored`. To commit one on purpose, run `git add -f <path>`. The block sits between the `>>> riotbox managed excludes <<<` markers; add your own patterns outside them, because RiotBox rewrites what is inside.

If you do not have the ref, `riotbox checkpoints` lists it.

To look around in the same environment, with the same toolchains, run `riotbox shell` (also `riotbox .`).

## Keep it

Rewrite the agent's commits to your name and email, then push as usual:

```sh
riotbox reown
git push
```

Commit or stash your own edits to tracked files first: `reown` refuses to run while tracked files have staged or unstaged changes, and `--force` does not bypass that. Untracked files do not block it. `reown` needs [git-filter-repo](https://github.com/newren/git-filter-repo) (`pip install git-filter-repo`), asks for confirmation, and **rewrites commit hashes** on the current branch only. It creates a backup tag and prints its exact name with a restore command. Only reown commits you have not pushed to a shared remote. See [authorship.md](authorship.md).

To stop an agent-identity commit reaching a remote by accident, install the pre-push guard once per repository (or `riotbox install-hooks global` for every repository; that sets `core.hooksPath`, which overrides each repository's own `.git/hooks`):

```sh
riotbox install-hooks
```

The hook aborts a push whose range contains a RiotBox-identity commit.

## Throw it away

Restoring a snapshot **deletes files**, so read this before you paste anything. The recipe below puts the working tree and the index back to the snapshot. That overwrites files, recreates deleted ones, and deletes every *tracked* file the snapshot lacks: files the agent staged with `git add`, and files the agent committed. That includes a file of yours over 10 MB that the snapshot skipped, if the agent's `git add -A` or `git add` took it. It never moves `HEAD` or a branch. Do not add `--overlay` to avoid the deletions: it keeps the agent's files and so does not throw anything away. Needs git 2.23 or newer.

Do these in order, from the project's top-level directory (`git clean` only reaches the directory you run it in). `<ref>` is `refs/riotbox/checkpoints/<timestamp>`; `riotbox checkpoints` lists them. For a snapshot it marks with `*`, use the two restore commands it prints in place of step 2. They leave a file under a git filter that was new at the launch untracked, so **step 3 would delete it**: keep each one with `-e`, or `git add` it first.

1. **Preview.** `git diff --name-status <ref>` marks each file step 2 will touch. `A` = deleted, `M` = overwritten, `D` = recreated. If an `A` line names a file of yours, copy it somewhere safe first. `git diff` never shows untracked files, so one the snapshot holds shows as `D` here and is recreated by the restore.
2. **Restore working tree and index.** `git restore --source=<ref> --staged --worktree -- .`
3. **Remove what the agent left untracked.** Preview with `git clean -n -d`. After step 2 the index equals the snapshot, so it lists **only files the snapshot does not hold**: the agent's new files, and a file of yours that the snapshot skipped (over 10 MB, named on stderr at launch) if it was only ever untracked. Remove them with `git clean -f -d`, and protect your skipped file with `-e`: `git clean -f -d -e big.bin`.
4. **Unstage.** `git reset -q` sets the index back to `HEAD` and changes no file.

If the agent did not commit (`git log` shows nothing new), you are done: the working tree is back to what it was at launch. If it did commit, those commits are still in history and the working tree now differs from `HEAD` by exactly the undo; commit that, or drop the commits. To drop them and return exactly to the pre-session state, run this **before step 2**. `riotbox checkpoints` prints the snapshot's `pre-session HEAD` (a short sha) at the end of its row:

```sh
git reset --hard <pre-session HEAD>
```

Then do steps 2-4: step 2 brings back the uncommitted work the reset just removed. Do **not** `git reset --hard <ref>`: when your tree was dirty, `<ref>` is a synthetic commit RiotBox made to hold that work, so the reset parks your branch on it and turns your untracked files into tracked content. If `pre-session HEAD` reads `none`, the project had no commits at launch; there is nothing to reset to, so delete the branch the agent committed on and then do steps 2-4: `git update-ref -d "$(git symbolic-ref HEAD)"`.

The reset is destructive. It moves your branch to the pre-session commit. The agent's commits stay reachable from `git reflog`, but nothing else keeps them. Files you had staged come back unstaged.

Files that match the managed excludes ([Before you run](#before-you-run)) are invisible to `git clean -n -d` in step 3. Preview them with `git clean -n -d -X`, which lists **every** ignored file, including your own `.env`, `node_modules/` and `vendor/`. A snapshot never held your untracked `.env` or `*.key`, so deleting one is permanent. Remove by hand only what you recognise as the agent's, or narrow the clean to one path: `git clean -f -d -X -- <path>`.

Resetting the branch to a snapshot, and recovering from the backup when the repository itself is gone, are in [Recovery](safety.md#recovery).

## Next time

A **session** is the agent's saved state for one project (or one set of projects): its conversation history, config and tool data, stored on your host under `~/.local/share/riotbox/` and `~/.local/share/riotbox-state/`. The same project always maps to the same session ([session-state.md](session-state.md)).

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
