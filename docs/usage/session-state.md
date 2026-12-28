# Session state directory

For someone who needs to know where session data lives, how it migrates, and how to go back.

Back to the [usage guide](README.md) · [project README](../../README.md)

## Session state directory

A session owns two directories on your host:

- `~/.local/share/riotbox/<session>/`, the **session directory**, mounted read-write at `~/.claude` when [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in) names `claude`. It holds Claude Code's files and `.projects`, the project list `riotbox session-list` shows.
- `~/.local/share/riotbox-state/<session>/`, the **state directory** (mode 0700). It holds every other directory RiotBox creates for the session to mount, one subdirectory each: `headroom/`, `git-ai/`, `overlay/<name>/`, `opencode-config/`, `opencode-data/` and `pi-agent/`, and the session's copy of opencode's `auth.json`. Pi's sign-in copies, which all sessions share (`~/.local/share/riotbox-state/.pi-auth/`), host files mounted in place (`.credentials.json`, `~/.claude/plugins/`) and the [Context Mode ledger](context-compression.md#context-mode-opt-in) are not in it. `local/` holds the homes of the agents whose host config [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in) does not share; for Claude, `local/claude/` is then mounted at `~/.claude` instead of the session directory.

`<session>` is the session key `riotbox session-list` shows: a readable part, then `-` and 16 hex characters that are a hash of the project set's real paths. For one project the readable part is its path with each `/` turned into `-` (`/home/you/src/app` → `home-you-src-app-ccf7e90bf413702b`); for several it is the first project's directory name and how many more there are (`app-2more-…`).

The hash makes the key unique to the set, so two projects whose paths differ only by a `-` where the other has a `/` (`/t/a-b/app` and `/t-a/b/app`) get separate sessions. A key that would exceed 255 bytes loses the front of its readable part.

A project named twice, directly or through a symlink, is one project: mounted once and keyed as if named once.

Container names are not session keys and are not deterministic. Each launch's container is `riotbox-<project>-<8 random hex>`, or `riotbox-<first project>-<n>more-<hash>-<8 random hex>` for a set, so any number of sessions of one project or set can run side by side. Don't script against a name. Find a session's containers by its label instead: `podman ps --filter label=riotbox.session=<session>`.

The container can change anything in the session directory, including swapping an entry for a symlink to somewhere else on your host. It cannot reach the state directory itself, only the subdirectories that are mounted, so it cannot redirect a mount. The host-side steps of a launch — copying your Claude, opencode and Pi config, writing `.projects`, creating each mount and moving old data across — never write through a link a session planted; they replace it, with a warning where RiotBox did not expect one. Host commands that read what a session wrote (`riotbox session-list`, `riotbox overlays`, `riotbox overlay-accept`, `riotbox git-ai`, `riotbox tokscale`) treat it as untrusted; see [THREAT_MODEL § Session state directory](../../THREAT_MODEL.md#session-state-directory).

Launches of one project sync your config one at a time, which is why RiotBox needs `flock`. If a launch stops with `Error: <entry> in <dir> changed during sync (…); aborting.`, something modified that entry while the launch was replacing it — most likely a running session of the same project writing to its config. Nothing was written through a link; launch again.

**Removing sessions.** `riotbox session-remove` and `riotbox session-reset` delete the state directory together with the session directory, and `riotbox session-list` counts both in a session's size. That deletes the session's unaccepted overlay changes, Pi session history, headroom memory, opencode data and git-ai store, and `session-remove` by key or path and a single-session `session-reset` do not check for pending overlay changes first (`session-remove --all` and `session-prune` are `session-reset all`, which does): run `riotbox overlays` before using them.

Both act only on directories RiotBox marked as sessions (they hold `.projects`, or their state directory holds the project record a launch writes, so a session launched by this release or later cannot hide by replacing its own `.projects`), and `session-remove` takes a key only as a single name, so `--all` leaves `backups/` and a rootless install's app tree alone; both share `~/.local/share/riotbox/` with the sessions.

`riotbox session-reset all` and `riotbox session-remove --all` can be narrowed (`session-remove --all` runs `session-reset all`, so it takes the same options and has the same safeguards). `riotbox session-prune` is `session-reset all --project-missing`. The options combine with AND and are refused without `all`; giving `--older-than` or `--larger-than` twice is refused too.

- `--older-than Nd` (N from 1 to 999999): nothing under the session or state directory changed in the last N days. This looks at the newest file anywhere in them, not the directory's own timestamp, and a tree RiotBox cannot fully read is never treated as old.
- `--larger-than SIZE`: the session and state directories together are bigger than SIZE, with IEC suffixes (`500M`, `1G`).
- `--project-missing`: every project path recorded for the session is gone. The record is the one the host wrote at launch; a session from an older release uses `.projects`. If a parent directory or the record cannot be read, RiotBox cannot tell and the session does not match. A project on a filesystem that is not mounted right now counts as missing, so read the list before you confirm.
- `--pending-overlays`: include sessions with unaccepted overlay changes (see below).

Some sessions are skipped, and the skips are listed by reason before the prompt:

- A session with a running container is always skipped, and so is every session when the container engine does not answer, so with no working engine `session-reset all` removes nothing and says why. There is no option to override either.
- A session with pending overlay changes is skipped unless you pass `--pending-overlays`. That covers an interrupted `overlay-accept`, overlay folders whose names start with a dot, and trees RiotBox cannot read.

The prompt can wait, so RiotBox asks again about a running container and pending overlay changes for each session just before it removes it, and skips any that changed; a short window remains between that check and the removal. If a session entry is a symlink, only the link is removed, the target stays, and a note says so. If a removal fails, the run stops, prints what remains and a command to finish by hand, and reports how many sessions were removed; the session that failed can be found by `session-reset` again. `riotbox session-list` and the removal summary show "last used" as the time of the newest file in the session and state directories.

**Avoid using a directory that contains your RiotBox data as a project**, such as `$HOME` or `~/.local`. The project is mounted read-write, and with it `~/.local/share/riotbox/`, `~/.local/share/riotbox-state/`, `riotbox-egress/` and `riotbox-trace/` beside them, and the Context Mode ledger: every session's files, the git backups and, on a rootless install, the RiotBox scripts that run on your host. RiotBox refuses only `/` as a project. For any other project that contains one of these directories, every launch and `riotbox mounts` print `WARN: project <dir> contains RiotBox data:` on stderr, list the directories it contains, and carry on.

The check uses real paths, so a data directory you symlinked to another disk is caught when the project contains the link or its target. A project inside the data directory gets no warning.

### Upgrading from a release that kept state in the session directory

Before your first launch or `riotbox overlays` after upgrading, exit every session the older release started. This is required when the two directories are on different disks (see below), where a session still writing would race the copy.
Stop running opencode sessions of a project before its first launch after upgrading: that launch moves opencode's data directory between two mounts by copying, which would race a session still writing it.

Older releases kept `.config-opencode`, `.local-share-opencode`, `.pi-agent`, `headroom`, `git-ai` and `overlay` inside the session directory. Each session moves them into its state directory once, at its first launch after the upgrade or at the first `riotbox overlays`, `riotbox overlay-diff`, `riotbox overlay-accept` or `riotbox overlay-reject` for it, and prints `Notice: moved <old> to <new>` per entry. After that RiotBox never looks at those old paths again, so nothing a session leaves there later is picked up. A later release that moves something else gets the same one-time move for that entry.

- An old entry that is a symlink or not a directory is removed with a warning, never followed.
- If both an old and a new copy exist, RiotBox warns, naming both, and leaves both; it never merges them. Every later launch repeats a one-line notice until you resolve it (see below). The session uses the new copy. Move anything you need out of the old one, then delete it.
- If a move fails, RiotBox does not retry it on its own. The warning says so, names `riotbox session-migrate`, and prints the `mv -T -- <old> <new>` that does the same move by hand, which is useful when the cause is not obvious. The old data stays where it was; the new directory may be empty, or partly copied if the move crossed disks, and later launches write to it. If it exists when you run the `mv`, move it aside first.
- After either of those, every launch and overlay command prints one line while the old directory still holds anything, with the `riotbox session-migrate` command for the session's projects:
  - `Notice: legacy data is still at <old>; once the cause is fixed, run riotbox session-migrate <projects>.`
  - or, when the new directory holds data too, `Notice: two copies of legacy session data need resolving, <old> and <new>; run riotbox session-migrate <projects> to see how.`
- The notice stops, and RiotBox forgets the entry, once the old directory is gone or empty (podman leaves empty directories there, which hold nothing to recover).
- `riotbox session-migrate`, run from the project's directory (or with every project of a multi-project session, as for `overlay-diff`; run from one member, it prints the whole-set command), retries only those failed moves, once each, after you have fixed the cause.
  - It refuses while any session of the project is running or starting, and when the container engine cannot say whether one is. Exit every session of the project first, and launch one only after it has finished, since a launch that starts at the same moment can slip past that check.
  - The launch that left a move undone went on to create the new directory; while that is still empty, the retry moves the old one over it.
  - A move that works is never tried again; one that fails again keeps its notice and prints the warning above.
  - When both copies hold data it cannot merge them: it prints the `diff -rq <old> <new>` to compare them; delete one side (deleting the old one keeps the new one) and run it again. See the recovery steps below for reading the diff.
  - It prints `Nothing to migrate.` when nothing is pending, and exits 1 while any move is still stranded or it refused.
  - It moves whatever is in the old directory by then, which a running session could write to, so look at what it holds before you run it.
- For `opencode-config` (refreshed from your host at every launch that shares opencode's config), `pi-agent` once Pi has written to it, and `overlay` in overlay mode, the new directory is rarely empty by the time you retry, so a retry usually means resolving two copies with the `diff -rq` steps. That is expected, not a bug.
- RiotBox checks that the session directory is writable before it moves anything, so a session directory left owned by another user (`ERROR: … is not writable`, fixed with the `chown -R` it prints) stops the launch before any move is attempted.
- Until a session has been launched once, or had `riotbox overlays`, `overlay-diff`, `overlay-accept` or `overlay-reject` run for it (each runs the full move, not only `overlay`), `riotbox tokscale` and `riotbox git-ai` do not see its old opencode, Pi and git-ai data.

**When the two directories are on different filesystems** — for example because you replaced `~/.local/share/riotbox-state`, a session's directory in it, or `~/.local/share/riotbox` with a symlink to another disk — the move copies the whole tree and then deletes the old one, so it is not atomic. If it is interrupted, both copies exist and either may be incomplete: stopped while copying, the new copy is missing files (and may hold one cut short); stopped while deleting, the old one is. The next run warns that both exist and leaves them, and the session runs on the new copy, possibly incomplete. To recover, exit every session of that project and compare the two:

```sh
diff -rq <old> <new>
```

- Only `Only in <old>` lines (and perhaps one `differ` line): the new copy is incomplete. If no session has run on it since, replace it: `rm -rf <new> && mv -T <old> <new>`; otherwise merge as in the last case.
- No output, or only `Only in <new>` lines: the old copy is the incomplete one, or holds nothing the new one lacks. Delete it: `rm -rf <old>`.
- Both kinds, or `differ` lines you cannot explain (the session may have changed files in the new copy since): merge what the new copy lacks without overwriting anything, check the differing files by hand, then delete the old copy: `cp -a --update=none <old>/. <new>/` (with GNU coreutils older than 9.3, use `cp -a --no-clobber` instead).

### Upgrading to OpenCode 2

The first OpenCode 2 launch in an existing session imports that session's OpenCode 1 session database into V2's format. The import is one-way. To roll back, use an older image with a fresh session. Context Mode 1.x stores are left unread, and startup prints a notice naming them.

### Upgrading from a release without hashed session keys

Releases before this one keyed a session by its project paths alone, so projects whose paths differ only by `-` for `/` shared one session. Each session moves to its new key once, at the first launch, `riotbox overlay-diff`, `overlay-accept`, `overlay-reject`, `riotbox session-migrate`, or `riotbox session-remove`/`session-reset` by path for its project set, and prints `Notice: moved <old> to <new>`. Until then `riotbox session-list` shows it under its old key, and `riotbox session-remove <old key>` removes it.

- A session is looked up under the old key of the projects as you named them and, if you named one twice, also under the old key of each named once, so `riotbox /a /a` finds the session `riotbox /a` made.
- A session moves only to the project set it belongs to: the set this release recorded for it, or, for a session an older release left (which has no record), the set its `.projects` names. The notice then ends with `(matched by its .projects: an older RiotBox left no record)`.
- If an old session belongs to another project set that had the same old key, it stays where it is and the launch warns, naming that set; the launched set starts a fresh session, and later launches no longer warn. `overlay-diff`, `overlay-reject` and `session-remove` by path create nothing, so they warn each time until the set has been launched. Launching the other set moves the old session to it.
- Nothing moves, with a warning, when the old state directory's `projects` record exists but cannot be read, or when a session without a record has a name ending in `-` and 16 hex characters (a name a current session can have, so its `.projects` is not trusted). A session whose `.projects` cannot be read or names nothing stays where it is with a one-line notice. Move such a session by hand if it is yours.
- The move refuses while a container that mounts the old session's directories read-write is running, including one the older release started (it set no `riotbox.session` label), and when the container engine cannot say whether one is: exit that session and launch again.
  - Without the label, a container counts only when it mounts one of those directories or something inside them, so a toolbox or distrobox container that mounts `/` does not block it.
  - A mount is matched both with and without resolving symlinks, so a directory swapped for a link after the container started still counts.
- If a move fails, the command stops with the reason; fix it and run the command again, which finishes the move.
- If both the old and the new directory exist, RiotBox warns, naming both, and uses the new one; it never merges them. Move what you need out of the old one, then delete it.
- `riotbox ctx-stats --by-project` groups by session key, so a project's runs from before the upgrade are listed under its old key.

### Going back to an older release

Exit every RiotBox session, then move each session's state back where an older release looks for it, and give the session the key an older release computes for its projects:

```sh
data="${XDG_DATA_HOME:-$HOME/.local/share}"
unrenamed=""
old_key() { # $1: a state dir's projects file, one path per line
	n="$(grep -c . "$1")"
	if [ "$n" -eq 1 ]; then
		sed 's|/|-|g; s|^-||' "$1"
		return
	fi
	first="$(LC_ALL=C sort "$1" | head -n 1)"
	first="$(basename "$first" | sed 's/[^a-zA-Z0-9_.-]/-/g; s/--*/-/g; s/^-//; s/-$//')"
	hash="$(LC_ALL=C sort "$1" | sed 's|/|-|g; s|^-||' | paste -sd'+' - | tr -d '\n' | sha256sum | cut -c1-8)"
	echo "$first-$((n - 1))more-$hash"
}
for ST in "$data"/riotbox-state/*/; do
	[ -d "$ST" ] || continue
	ST="${ST%/}"
	S="$data/riotbox/${ST##*/}"
	if [ ! -d "$S" ]; then
		echo "NO SESSION DIR: $ST" >&2
		continue
	fi
	K=""
	if [ -f "$ST/projects" ]; then
		K="$(old_key "$ST/projects")"
	elif printf '%s\n' "${ST##*/}" | grep -qE -- '-[0-9a-f]{16}$'; then
		echo "NO RECORD: $ST" >&2
		continue
	fi
	for pair in opencode-config:.config-opencode opencode-data:.local-share-opencode \
	            pi-agent:.pi-agent headroom:headroom git-ai:git-ai overlay:overlay; do
		if [ -e "$ST/${pair%%:*}" ]; then
			mv -T "$ST/${pair%%:*}" "$S/${pair#*:}" || echo "NOT MOVED: $ST/${pair%%:*}" >&2
		fi
	done
	rm -f "$ST/.migrated" "$ST/.migrate.lock" "$ST/.sync.lock" "$ST/projects" "$ST/opencode-auth.json" "$ST"/.overlay-*.lock
	rmdir "$ST" || echo "NOT EMPTY: $ST" >&2
	if [ -n "$K" ] && [ "$S" != "$data/riotbox/$K" ]; then
		if ! mv -T "$S" "$data/riotbox/$K"; then
			echo "NOT RENAMED: $S -> $K" >&2
			unrenamed="$unrenamed|$S|"
		fi
	fi
done
for S in "$data"/riotbox/*/; do
	S="${S%/}"
	case "$unrenamed" in *"|$S|"*) continue ;; esac
	if [ -f "$S/.projects" ] && [ ! -e "$data/riotbox-state/${S##*/}" ] &&
		printf '%s\n' "${S##*/}" | grep -qE -- '-[0-9a-f]{16}$'; then
		echo "NO RECORD: $S" >&2
	fi
done
rm -f "$data/riotbox-state/.migrate.lock"
```

The script leaves the homes of agents whose host config was not shared (`local/`) where they are, so their state directories show as `NOT EMPTY`. An older release does not read them: it shares every agent's host config with every session.

Check the output:

- `NOT MOVED` means the older path already holds data, since `mv -T` refuses to replace a non-empty directory (an older release recreated it); compare the two and keep what you need.
- `NOT EMPTY` names a state directory with something left in it; empty it and remove it yourself, because an older release's `session-remove` does not know about `riotbox-state/`.
- `NO SESSION DIR` names a state directory whose session directory is already gone; nothing can move back into it, so look through it and delete it.
- `NO RECORD` names a session under a new key that no launch of this release has recorded its projects for (an overlay command moved it); launch it once with this release, exit, and run the script again.
- `NOT RENAMED` means a session directory already exists under the older key, which happens when two project sets shared it; the older release can only use one of them, so keep the one you want under that key.

The script leaves `riotbox-state/.pi-auth/`, the [shared copies of Pi's sign-ins](agents.md#pi-auth). An older release does not use it, so you can delete it.

Running this release again moves everything forward again.

opencode's data directory moves back as `.local-share-opencode`. The [Context Mode store](context-compression.md#context-mode-opt-in) is not part of it: it lives in the state directory's `context-mode/` and has no older location to move back to, so an older release does not read it. Headroom memory does the same: this release keeps it in the state directory's `headroom/`, while an older release looks for it in `.headroom/` in the working directory, so under an older release it starts empty.
