# Troubleshooting and Podman setup

For someone whose build or session fails or hangs, or who is configuring podman so RiotBox can run rootless.

Back to the [usage guide](README.md) · [project README](../../README.md)

## Troubleshooting

When something breaks, the first thing to try is `riotbox doctor` — it walks every host prerequisite (podman, fuse-overlayfs, `flock`, a `riotbox-core` matching this install, image build, and, when [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in) names `claude`, its credentials, plugin and skill dirs) and prints a fix hint per failure. By default every check runs even if earlier ones failed, so a single invocation surfaces every problem at once; set `RIOTBOX_DOCTOR_FIRST_FAIL=1` to short-circuit at the first failure. The exit code is the FIRST failure encountered (0 on full pass). The same checks run at the end of `riotbox setup`, so a fresh install is self-verifying.

Other knobs. The three `RIOTBOX_DOCTOR_*` switches take `1` (on) or `0` (off, same as unset); any other value is an error naming the variable:

| Env var                       | Effect                                            |
|-------------------------------|---------------------------------------------------|
| `RIOTBOX_DOCTOR_QUIET=1`      | Print only failures (still shows the fix hint)    |
| `RIOTBOX_DOCTOR_JSON=1`       | Emit one JSON line per check (machine-readable)   |
| `RIOTBOX_DOCTOR_FIRST_FAIL=1` | Stop at the first failure                         |
| `IMAGE_NAME=<tag>`            | Probe a tag other than `riotbox`                  |
| `RIOTBOX_CONTEXT_LEDGER=DIR`  | Where `ctx-stats` records/reads Context Mode runs |

### Container startup hangs

**Symptom**: `riotbox .` or `podman run` hangs indefinitely.

**Likely causes**:

1. **Missing fuse-overlayfs** — `--userns=keep-id` without fuse-overlayfs triggers a full ID-mapped layer copy on the ~8 GB image. Install fuse-overlayfs and configure storage.conf (see [Podman setup](#podman-setup)).
1. **SELinux relabeling** — bind-mounting large directories with `:z` causes recursive `chcon`. This was the original cause with cache directories (now using named volumes). If you add custom bind mounts, avoid `:z` on large trees.
1. **catatonit segfault** — check `journalctl --user -xe` for catatonit crashes. Set `init = false` in containers.conf.

**Diagnosis**: run with increasing complexity to isolate the issue:

```sh
# Bare minimum — does the image work?
podman run --rm -it localhost/riotbox echo hello

# Add userns — does ID mapping work?
podman run --rm -it --userns=keep-id localhost/riotbox echo hello

# Add project mount — does SELinux allow it?
podman run --rm -it --userns=keep-id -v $PWD:/workspace:z localhost/riotbox echo hello

# Full mount set — which mount causes the hang?
podman run --rm -it --userns=keep-id $(scripts/detect-mounts.sh) localhost/riotbox echo hello
```

### Claude Code hangs on startup

**Symptom**: container starts, but `claude` shows a blank screen or hangs.

**Likely causes**:

1. **Telemetry and update checks** — Claude Code tries to reach external services on startup. The entrypoint sets `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1`, `DO_NOT_TRACK=1`, and `DISABLE_AUTOUPDATER=1` to prevent this. If you're running claude directly (not via the entrypoint), set these manually.
1. **Auth file write failure** — Claude Code writes back to `~/.claude.json` on startup. If the file is read-only or on a read-only mount, Claude hangs in a retry loop. Auth files are now copied into the session directory to avoid this.
1. **Missing directories** — Claude Code expects `~/.claude/debug/` and `~/.claude/plugins/cache/` to exist. The entrypoint creates these, but if permissions are wrong they may silently fail. Check with `ls -la ~/.claude/` inside the container.

**Diagnosis**: check the debug log inside the container:

```sh
cat ~/.claude/debug/latest
```

### "Not logged in" inside the container

**Symptom**: Claude Code starts but says you're not logged in.

**Cause**: auth credentials aren't reaching the container. When `RIOTBOX_HOST_CONFIG` names `claude`, RiotBox copies `~/.claude.json` into the session directory before each run and bind-mounts `~/.claude/.credentials.json` into it.

**Check**:

- Check that [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in) names `claude`; unset, it shares nothing. `riotbox mounts` lists the agents that are not mapped.
- Verify the files exist on the host: `ls -la ~/.claude.json ~/.claude/.credentials.json`
- Verify the session directory is writable: `ls -la ~/.local/share/riotbox/`
- If the session directory is owned by a numeric UID (e.g., 525287), a previous run without `--userns=keep-id` left it with wrong ownership. Fix with: `sudo chown -R $(id -u):$(id -g) ~/.local/share/riotbox/`

### Context Mode does not appear to do anything

**Symptom**: `RIOTBOX_CONTEXT_MODE=1` is set, `riotbox doctor` passes, and the session shows no sign of the feature.

**Cause**: three different things look identical from outside. Work through them in order — each one has its own signal.

**Check**:

- **Did the support land?** The signal differs per agent, and on Claude it changed in this release.
  - **`--agent=claude`** — there is no `[context-mode]` startup line any more, because riotbox no longer writes Claude's wiring.
    - The plugin registration prints instead, on stdout: `  [plugins] Context Mode 2.2.23 registered at /home/llm/.riotbox/context-mode-plugin/v2.2.23.` **Do not read that line, or its absence, as the answer.**
    - It is printed only by a call that changed the registry, and how often that happens depends on your host: with no `context-mode` under `~/.claude/plugins` it prints on the first run and then goes quiet, while with one mounted the host merge overwrites the entry every start and the line prints on every run — twice on the first.
    - The definitive negative signal is on stderr instead: `  [context-mode] WARN: no Context Mode plugin is installed and enabled in this session`.
    - To check a quiet session directly, look for the plugin: `riotbox run "/context-mode:ctx-doctor"`, or `jq '.plugins["context-mode@context-mode"]' ~/.local/share/riotbox-state/<session>/local/claude/plugins/installed_plugins.json`. When [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in) names `claude`, the file is `~/.local/share/riotbox/<session>/plugins/installed_plugins.json` instead.
  - **`--agent=opencode`** — unchanged: `  [context-mode] opencode plugin shim wired at <path>.` on stderr.
  - **`--agent=pi`** — `  [context-mode] pi package wired in /home/llm/.pi/agent/settings.json.` on stderr.

  Either way, every give-up path explains itself on **stderr** as `[context-mode] WARN:` or `[plugins] WARNING:` — streams an autonomous run usually discards. Re-run capturing them: `RIOTBOX_CONTEXT_MODE=1 riotbox run "…" 2>/tmp/rb.err; grep -E 'context-mode|Context Mode' /tmp/rb.err`. Most common causes: the selected agent has no Context Mode support in riotbox (the warning names it), the session config could not be written, or the image is older than the plugin-staging layer and staged nothing (`riotbox doctor` catches that one and tells you to rebuild).
- **Is the exit report zero rather than absent?** `this run 0 B kept out · 7 tool calls recorded` means the hooks ran and withheld nothing — the feature engaged and saved nothing. Kept out only moves when a large shell output is replaced or routed through the sandbox tools; a session of small tool results has nothing to redirect, and replaced `Read`, `Grep` and `WebFetch` outputs are not measured at all. **No report at all** is the different problem, and it points back to the support check above.
- **Do not read `riotbox doctor` as proof the session works.**
  - Its probe runs the image with `--entrypoint /usr/bin/bash`, which bypasses `container/entrypoint.sh` — the file where the per-session wiring actually happens.
  - A green check proves that the image's `context-mode` CLI and Node are the versions this riotbox pins, and that the OpenCode adapter and Pi extension are present.
  - It also proves the staged plugin tree routes a `PreToolUse` call, with the hook table the build was reviewed against, and that a mounted `~/.context-mode` store is writable.
  - Finally, it proves the agent you selected has Context Mode support at all.
  - It proves nothing else about your session.
- **Compare against `/context-mode:ctx-stats` and expect disagreement.** Upstream's headline nets re-reads against savings within each session, counts `ctx_doctor` reports and `ctx_index` input as saved, and reports a percentage of what the tools produced. RiotBox counts only bytes a call produced and the model never received, and reports re-reads separately.

### "is not the directory it was when this command started"

**Symptom**: a launch stops with this message, or with `is not the directory this session was started for` and exit status 96.

**Cause**: a mounted directory was replaced (renamed, deleted and made again, or swapped for a link) after RiotBox resolved it. A `git worktree` or build script that recreates the directory does this, and so does an agent in another session that can write the parent directory. The agent of the new session did not run.

**Check**: `ls -ld <project>` and `readlink -f <project>`. If it is a link you did not make, treat the session that mounts the parent as hostile. Otherwise launch again.

For a project you do not own, an ordinary change to its top-level entries during the launch, such as a file saved or a log written there, gives the same message, and so does a mount point among them. Launch again when nothing writes there.

### "cannot be mounted"

**Symptom**: a launch or `riotbox mounts` stops with `ERROR: <path> cannot be mounted`.

**Cause**: the real path of a project, or of another file or directory RiotBox mounts, has whitespace, a control character or one of `: , * ? [ \` in it. In the container engine's command line those would start another option. Up to v0.9.0 a name with `,`, `*`, `?` or `[` in it worked.

**Fix**: rename the directory. A link with a plain name does not help, because the real path counts. If you did not make the link you named, treat the session that can write the directory it is in as hostile. `riotbox checkpoints`, `session-list` and the overlay commands still accept such a project.

### "could not set the SELinux label"

**Symptom**: `WARNING: could not set the SELinux label on some of <project>`, or the same as an error that stops the launch.

**Cause**: files in the project belong to another user. RiotBox labels a project itself, with rootless podman through `podman unshare`, which may also label what a container of yours made. The error means podman could not have labelled it either. The warning appears with docker, or when `podman unshare` does not work; the container may not be able to use the files it names.

**Fix**: `sudo chown -R $(id -u):$(id -g) <path>`, or move those files out of the project.

### Session directory owned by wrong UID

**Symptom**: `Permission denied` errors writing to `~/.local/share/riotbox/` or `~/.local/share/riotbox-state/`.

**Cause**: a previous container run without `--userns=keep-id` (or with broken userns) caused files to be created with a subordinate UID. For the session directory, `mount-projects.sh` detects this and exits with an error message; the state directory has no such check, so a wrong owner there shows up as a `chmod` or `Permission denied` error at launch. Fix manually:

```sh
sudo chown -R $(id -u):$(id -g) ~/.local/share/riotbox/ ~/.local/share/riotbox-state/
```

### Build fails with permission denied

**Symptom**: `mkdir: cannot create directory '/home/llm/.cache/...': Permission denied` during build.

**Cause**: the multi-stage Containerfile copies security tools and installs semgrep as root, which creates directories under `/home/llm/` with root ownership. The Containerfile includes a `chown -R llm:llm /home/llm` step after these installs. If you modify the Containerfile and add root-stage installs after this chown, you'll hit this error. Always ensure the chown runs after all root-stage operations.

### IPv6 warnings in system journal

**Symptom**: `NetworkManager` logs IPv6 permission errors when containers start.

**Cause**: IPv6 is disabled on the host but podman's network stack creates veth interfaces that trigger NetworkManager's IPv6 configuration. These are cosmetic warnings and do not affect container operation.

## Podman setup

Rootless podman requires `fuse-overlayfs` for this project. Without it, `--userns=keep-id` triggers a full ID-mapped layer copy on the ~8 GB image, which hangs indefinitely.

### Required: build UID/GID mappings

The image creates its `llm` account with your host UID and primary GID. Both numeric IDs must be mapped **as container IDs** during a rootless Podman build. A typical 65,536-ID subordinate allocation cannot cover a UID in the millions, even though Podman maps that host user to container root. Otherwise the build eventually fails at `chown llm /workspace` with `Invalid argument`.

`riotbox build` and the `task build:*` image builds check the effective Podman maps before detecting toolchains or staging configs. The check reports each unmapped ID and the current map, including stale mappings after an allocation change. It also prints a `sudo usermod` command with a proposed range sized for your IDs, above all account and group IDs returned by `getent` and all allocations in `/etc/subuid` and `/etc/subgid`. An administrator must confirm the range is unused in any centrally managed allocations before running it. If lookups fail or there is insufficient space above the visible IDs, the check asks the administrator to choose a range instead.

Inspect the effective maps:

```sh
id -u
id -g
podman unshare cat /proc/self/uid_map /proc/self/gid_map
```

Each row is `container_start host_start count`. Your UID must fall within a UID-map row's container range, and your primary GID within a GID-map row's container range: `container_start <= ID < container_start + count`. Check every row; allocations can be split across several ranges.

If either ID is missing:

1. Have an administrator choose additional unused host ranges for `/etc/subuid` and `/etc/subgid`. They must not overlap real account IDs, group IDs, or other subordinate allocations. Keep existing allocations in place and choose new ranges above all of your existing host ranges in each file. Podman sorts allocations by host ID; adding a lower range shifts existing container IDs and can break ownership in container storage, even when the entry is appended at the end of the file.
2. Stop services that automatically restart your containers, then run `podman system migrate` as your normal user. This stops that user's running containers and releases Podman's persistent namespace. Avoid further Podman commands until the allocations have been updated.
3. Have the administrator append the ranges. For example, **only if host IDs 10000000–14999999 are available and above your existing ranges in both files**, this adds five million subordinate UIDs and GIDs:

   ```sh
   sudo usermod --add-subuids 10000000-14999999 \
     --add-subgids 10000000-14999999 "$(id -un)"
   ```

   With an existing `165536:165536` allocation, the effective map would then be:

   ```text
   0        <your host UID or GID> 1
   1        165536                165536
   165537   10000000              5000000
   ```

   This covers container IDs through 5165536, including UID/GID 4243795. Choose a larger additional allocation if your IDs require it; the host range's start does not determine the container range's start.
4. Re-run `podman unshare cat /proc/self/uid_map /proc/self/gid_map`, confirm both IDs are covered, and retry the same build command. Restart container services as needed.

This repair does not require `podman system reset`. See [Podman's migration documentation](https://docs.podman.io/en/latest/markdown/podman-system-migrate.1.html) for why the persistent namespace must be stopped before editing subordinate allocations.

### Required: install fuse-overlayfs

```sh
sudo dnf install fuse-overlayfs
```

### Required: configure podman storage

Create `~/.config/containers/storage.conf`:

```toml
[storage]
driver = "overlay"

[storage.options.overlay]
mount_program = "/usr/bin/fuse-overlayfs"
mountopt = "metacopy=on"
```

Then reset storage (this clears cached images — you'll need to rebuild):

```sh
podman system reset --force
riotbox build
```

### Recommended: containers.conf

Create `~/.config/containers/containers.conf`:

```toml
[containers]
init = false
```

This disables catatonit (podman's default init process), which segfaults on EL10 (`catatonit-0.2.1-3.el10`). The RiotBox image has its own entrypoint that handles signal forwarding.

### Optional: enable metacopy at the kernel level

For faster overlay operations, enable metacopy in the kernel:

```sh
# Enable now
echo "Y" | sudo tee /sys/module/overlay/parameters/metacopy

# Persist across reboots
echo "options overlay metacopy=on" | sudo tee /etc/modprobe.d/overlay.conf
```
