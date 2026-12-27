# Container runtime modes

For someone choosing how the container runs: nested containers, Docker socket, and related modes.

Back to the [usage guide](README.md) · [project README](../../README.md)

## Container runtime modes

RiotBox supports three modes for code that needs to run containers inside the session. Pick based on your trust posture and use case.

| Mode    | Flag               | Trust posture                   | Image cache             | Auth                       | Isolation                     |
|---------|--------------------|---------------------------------|-------------------------|----------------------------|-------------------------------|
| Default | (none)             | tight (single-uid keep-id)      | n/a                     | n/a                        | full                          |
| Nested  | `RIOTBOX_NESTED=1` | broad-trust inside outer userns | per-session vfs (large) | per-session `podman login` | inner namespace               |
| Socket  | `RIOTBOX_SOCKET=1` | **host root** (effective)       | shared with host        | host's podman login state  | none — containers run on host |

`RIOTBOX_NESTED=1` and `RIOTBOX_SOCKET=1` are mutually exclusive. The launcher refuses to start if both are set.

**Which to pick:**

- **Need authenticated registry pulls across many sessions with minimum fuss** → socket mode. Bind-mounts the host's `podman.sock`, so `podman pull ghcr.io/private/img` uses your host's `podman login` state automatically. The container has effective root on the host; use only with trusted code.
- **Need actually-isolated nested containers, accept the per-session vfs storage cost, willing to `podman login` inside the container** → nested mode.
- **Don't need a container engine inside the session** → default mode.

### Socket mode (shared host podman engine)

Enable the user-level podman socket on the host (once per machine):

```sh
systemctl --user enable --now podman.socket
```

Verify the socket is alive:

```sh
podman --url unix://${XDG_RUNTIME_DIR}/podman/podman.sock info
```

Then run a session with the shared socket:

```sh
RIOTBOX_SOCKET=1 riotbox shell
# or
riotbox socket-shell
```

The launcher only uses your **rootless** socket. It checks `$XDG_RUNTIME_DIR/podman/podman.sock` first, then falls back to `/run/user/$(id -u)/podman/podman.sock`. The rootful socket at `/run/podman/podman.sock` is intentionally NOT used: with `--userns=keep-id`, a root-owned bind mount is unreachable from the in-container user (it appears as `nobody:nobody` and every `podman` call fails with
permission denied).

If neither candidate is alive, the launcher exits with an actionable error rather than mounting the wrong one. The bind mount uses podman's `:z` shared-label option so SELinux relabels the host socket to `container_file_t:s0` — without this, the in-container `container_t` process is denied `connect(2)` on the host socket's `user_runtime_t` label even when Unix permissions
match (a no-op on hosts without SELinux).

The nested-podman setup (vfs storage override, subuid plumbing, v3 file caps) is skipped — there is no inner engine.

**Trust caveat:** the host podman socket is roughly equivalent to root on the host. Any process inside the container that can reach the socket can `podman run --privileged --pid=host -v /:/host alpine chroot /host` and own the machine. This is the same delegation Docker Desktop ships by default and the same pattern CI runners use with `-v /var/run/docker.sock` — well-trodden, but a well-known
attack vector. Use only with code you trust.

### Nested mode (podman-in-podman)

If the agent needs to build or run containers (e.g., testing Dockerfiles, running docker-compose stacks), use the nested variants:

```sh
riotbox nested-run "build and test the Dockerfile"
riotbox nested-shell
```

This passes `--device /dev/fuse` and `--security-opt label=disable` to the outer container, enabling rootless podman inside RiotBox. The image includes podman, fuse-overlayfs, and slirp4netns pre-installed with proper subuid and subgid mappings.

> **WARNING:** Nested mode disables SELinux confinement on the outer container. This is a meaningful reduction in host isolation — the container processes are no longer confined by SELinux policy. Only use this when the agent actually needs container capabilities.

You can also enable nested mode on any command via the environment variable:

```sh
RIOTBOX_NESTED=1 riotbox shell
```

### Extra engine arguments (`RIOTBOX_EXTRA_ARGS`)

`RIOTBOX_EXTRA_ARGS` is a catch-all for run-time container-engine flags that have no dedicated RiotBox setting. Its value is appended to the `podman run` (or `docker run`) command after every other managed flag, just before `-w` and the image, so whatever you put here is the last thing the engine sees.

> **WARNING:** These flags bypass RiotBox's safety defaults and can weaken container isolation. When `RIOTBOX_EXTRA_ARGS` is set, the launcher prints a warning and asks `[y/N]` (default No) on every interactive launch. Set `RIOTBOX_EXTRA_ARGS_ACK=1` to acknowledge the risk and skip the prompt for routine use. Without a TTY and without that acknowledgment, the launch aborts rather than applying the flags silently.

The canonical use is GPU access:

```sh
# ~/.config/riotbox/config
: "${RIOTBOX_EXTRA_ARGS:=--device nvidia.com/gpu=all --security-opt=label=disable}"
: "${RIOTBOX_EXTRA_ARGS_ACK:=1}"
```

The value is whitespace-split, so a single flag value cannot contain spaces, and a bare `--` is rejected (it would let the launcher's own trailing options be reinterpreted as positionals). `--entrypoint` is rejected too: RiotBox sets it to check the session's mounts, and then runs the image's own entrypoint.

For narrowly scoped needs, prefer the dedicated settings (`RIOTBOX_NETWORK`, project mounts, `RIOTBOX_CREDFILE_VARS`) over this catch-all.
