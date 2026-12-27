# Overlay mode

For someone who wants the agent to work on a copy-on-write view of the project (podman only).

Back to the [usage guide](README.md) · [project README](../../README.md)

## Overlay mode (podman-only)

Overlay mode mounts your project read-only and uses fuse-overlayfs to capture all changes in a separate layer. The host project is never modified directly.

```sh
# Enable for a single session
RIOTBOX_OVERLAY=1 riotbox shell .

# Enable permanently
echo 'RIOTBOX_OVERLAY=1' >> ~/.config/riotbox/config
```

After the session exits, review and apply or discard:

```sh
riotbox overlays          # List pending overlays
riotbox overlay-diff      # See what changed
riotbox overlay-accept    # Apply changes to your project
riotbox overlay-reject    # Discard all changes
```

`overlay-diff`, `overlay-accept` and `overlay-reject` take the projects the session was
launched with: none when you launched from the project directory, the path you gave, or,
for a multi-project session (`riotbox ~/src/app ~/src/lib`), every path of the set in any
order. Each project of a set keeps its own overlay.

`overlay-diff` shows them one after
another under an `Overlay diff for: <project>` header. `overlay-accept` and `overlay-reject`
handle each project in turn, each with its own checks and prompt, then print one result line
per project (`applied`/`discarded`, `unchanged` when it had nothing to apply, `declined`,
`failed`, or `interrupted` when Ctrl-C stopped it). If you decline a project or its accept fails, that project's changes stay
pending, untouched, and the other projects still go ahead. Declining is not a failure.

The exit status is 0 when every project was handled (declined included), 1 when a project
failed or the projects could not be resolved, and 130 on Ctrl-C, which stops the remaining
projects after printing the results so far (the interrupted one keeps its changes).

The launch that refuses to start while changes are pending prints these three commands with
every path of the session, and so does `riotbox overlays` (shell-quoted, so you can paste
them). One project of a set on its own is refused with the command for the whole set. Two
projects with the same directory name (`a/app` and `b/app`) cannot be mounted together, and
the overlay commands refuse that set.

Each launch records its project set in the session's state directory
(`~/.local/share/riotbox-state/<session>/projects`), which no container can reach. The overlay
commands, `riotbox overlays` and the launch's hints take project paths only from that
record, never from the session directory's `.projects` (which the session can rewrite), and
the overlay commands refuse a project list that differs from it, since a session's changes
must only reach the projects it was launched with. A session last launched by an older RiotBox has no record.

`riotbox overlays`
shows its project as unknown, without commands, and `overlay-accept` refuses until you
launch the set once with `RIOTBOX_OVERLAY=1`. That launch records the set and, since changes
are pending, stops before starting a session. `overlay-diff` and `overlay-reject` work
without the record. A launch that replaces a record naming a different set warns.

If a launch finds pending changes but no record, and the session's `.projects` names a different
set, it warns that the changes may belong to that set, which it shows but never offers as a
command. It still records the set you launched, and keeps that record while the changes are
pending. If the changes came from the other set, reject them as the recorded set (or accept
them as it, if they suit those projects), or delete
`~/.local/share/riotbox-state/<session>/projects` and launch the right set to record it.

The overlay is written by the session, so `overlay-accept` treats it as untrusted:

- `overlay-accept` and `overlay-reject` refuse while a RiotBox container that has this
  overlay mounted read-write is still running, or when the container engine cannot say whether one
  is. Exit that session first.
  - Other sessions on the same project (normal mode, or a directory inside it) do not block; `overlay-accept` names the ones that have the project
    mounted read-write, because they can change it while you review.
  - `overlay-diff` still runs, with a note that the overlay can change while you read it.
  - Every running container is checked by what it mounts, so a session an older RiotBox started, which has no
    `riotbox.session` label, blocks too.
  - Without the label, a container blocks only when it
    mounts the overlay itself or something inside it, so a toolbox or distrobox container that
    mounts `/` does not block; `overlay-accept` still names it in its warning, since it can
    change the project while the apply runs.
- A symlink in the overlay is listed as `LINK  path -> target` and applied as a symlink,
  never followed. Applying a file over a symlink in your project replaces the link.
  Applied files lose any setuid or setgid bit.
- The accept stops before changing anything if an entry would be written through a
  symlinked directory in your project, if an entry's type differs from what is in the
  project in a way it cannot apply safely (a file over a directory, a directory over a
  file or a symlink), if a name contains a control character (the review shows it
  escaped), if a whiteout is malformed, or if the overlay holds a FIFO, socket or device.
- Everything is checked again after you confirm. If the overlay or the project changed
  since the review, nothing is applied; run `overlay-accept` again to see the current
  changes. Validating every entry twice is deliberate; with the apply it costs roughly
  25 ms per entry. A change another session makes inside the project while the apply itself runs is
  not detected, but nothing is written outside the project: if a directory was replaced by
  a link, the apply stops partway and keeps the changes. Look at that directory, then run
  `overlay-accept` again.
- If an accept is killed before it finishes, its changes stay in
  `overlay/<name>.accepting.<pid>` in the session's state dir. `riotbox overlays` lists
  it with the command that puts it back, and a new overlay session refuses to start until
  you do.
- If a session replaces the overlay's `upper` or `work` directory with a symlink or a file,
  the next overlay launch refuses and prints the `riotbox overlay-reject` command for the
  session's projects. That command removes the link or file itself, never what it points
  at, puts an empty directory back, and discards any changes as usual; after it the launch
  works again.

`riotbox overlays` exits 0 whether or not it lists pending overlays, and 2
when it could not adopt overlay data left by an older RiotBox.

A [CodeGraph](context-compression.md#codegraph-code-intelligence) index (`.codegraph/`) is rebuildable derived
data, not a change to review, so it is excluded from `overlay-diff`, from the file counts
in `riotbox overlays`, from the session exit summary, and from the check that refuses to
start a new session while changes are pending. Rebuilding an index therefore never locks
you out.

`overlay-accept` still copies it through to your project alongside the changes
you accepted; an overlay containing *only* an index counts as no changes at all, so both
`overlay-accept` and `overlay-reject` report nothing to do and the index simply stays in
the overlay for the next session.

One consequence: such an overlay is invisible to
`riotbox overlays`, including its disk usage, so a large index can sit in the session's
state directory unreported — `riotbox session-remove` clears it.

A `.headroom/` at the top of the overlay is headroom memory that an older RiotBox let
headroom write into the overlay (see [Headroom](context-compression.md#headroom-context-compression-opt-in)).
It is hidden from the same places as an index. Unlike an index, it never reaches your
project: `overlay-accept` neither copies it nor deletes a `.headroom/` of yours, and both
`overlay-accept` and `overlay-reject` leave it in the overlay. `overlay-diff` counts the
hidden files in a closing note. The one-time headroom notice prints the commands to
delete it or move it to where headroom memory is kept now.

> Overlay mode requires podman. Docker is not supported due to differences in how it handles bind-mounted overlays.

### Unowned project directories

When `riotbox` is pointed at a directory you do not own (e.g. a tree under `/usr/src`, a coworker's checkout, a shared-storage clone), the launcher automatically substitutes podman's `:O` overlay mount for that path. This bypasses the SELinux relabel that ordinary bind mounts require — the host source is never modified.

Two consequences:

- **Writes are ephemeral.** Anything the container writes to an unowned path lands in an in-memory overlay layer that is discarded when the container exits. To persist changes, copy or clone the source to a location you own first.
- **Podman only.** Docker has no per-mount overlay equivalent. If you run under Docker and any project path is unowned, the launcher refuses to start with an error naming the offending path.

The check is per-mount: a multi-project set with a mix of owned and unowned directories works — owned paths use the normal `:z` mount and keep persistent writes, only the unowned ones go ephemeral. When `RIOTBOX_OVERLAY=1` is set alongside an unowned path, the launcher emits a short warning naming the affected paths so the persistence delta is visible.
