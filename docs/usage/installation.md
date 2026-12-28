# Installing and setting up RiotBox

For someone installing RiotBox: the rpm or deb and rootless paths, `riotbox setup`, the checkout's `./setup.sh`, and manual setup.

Back to the [usage guide](README.md) · [project README](../../README.md)

## Install

RiotBox installs as a normal application that puts a `riotbox` command on your PATH. Pick one of three paths: Download the rpm or deb from the [Releases page](https://github.com/trevor-vaughan/claude-riotbox/releases), or for the rootless path clone the repository (`git clone https://github.com/trevor-vaughan/claude-riotbox.git`) and run the commands from the checkout.

```sh
# System package (rpm — Fedora/RHEL/CentOS)
sudo dnf install ./riotbox-<ver>-1.<arch>.rpm      # arch: x86_64 or aarch64

# System package (deb — Debian/Ubuntu)
sudo apt install ./riotbox_<ver>_<arch>.deb        # arch: amd64 or arm64

# Rootless (no sudo) — ./setup.sh below runs this, then riotbox setup
./install.sh --build     # compile riotbox-core with your Go toolchain
./install.sh --binary    # or download the signed release binary
```

**Layouts.** The two install models differ only in where files land:

|                               | App tree                                                    | CLI symlink            | Config dir                                               |
|-------------------------------|-------------------------------------------------------------|------------------------|----------------------------------------------------------|
| **rpm / deb** (system)        | `/opt/riotbox`                                              | `/usr/bin/riotbox`     | `/etc/riotbox/{config,mounts.conf,egress.conf}`          |
| **rootless** (`./install.sh`) | `$XDG_DATA_HOME/riotbox` (default `~/.local/share/riotbox`) | `~/.local/bin/riotbox` | `$XDG_CONFIG_HOME/riotbox` (default `~/.config/riotbox`) |

The `riotbox` dispatcher is self-locating, so it works from either tree without extra configuration.

**Rootless: `--build` or `--binary`.** `riotbox-core`, a small compiled helper the launcher calls, computes session keys, moves data an older release left behind, and checks for running containers. The rpm and deb ship it prebuilt; a checkout does not have it, so `install.sh` has to be told how to get it. It will not pick for you, because one way needs a Go toolchain and the other downloads code from the network.

- `--build` compiles it with the `go` on your PATH, which must be at least the version on the `go` line of `go.mod`. The build runs with `GOTOOLCHAIN=local`, so an older Go fails and names the version it needs instead of downloading a newer toolchain. It does not download Go itself, but `go.mod` has external modules and there is no `vendor/`, so a cold Go module cache downloads them: the first `--build` needs network access (or a populated `GOMODCACHE`).
- `--binary` downloads `riotbox-core_<ver>_linux_<arch>.tar.gz`, `checksums.txt` and `checksums.txt.sigstore.json` from the GitHub release that `VERSION` names (x86_64 and aarch64 only).
  - cosign verifies that `checksums.txt` was signed by this repository's release workflow at tag `v<ver>`; then `sha256sum` checks the archive against its line in that file.
  - The app tree is touched only after both checks pass.
  - `VERSION` only changes in release commits, so a branch ahead of `v<ver>` still says `<ver>`, and the `v<ver>` binary would compute keys by that release's rules. A git checkout therefore must be exactly the commit tagged `v<ver>`, with no changes to tracked files that are installed or that riotbox-core is built from; otherwise `--binary` refuses before downloading anything.
  - A tree that is not a git checkout (an unpacked source tarball) is accepted as is.
  - Use `--build` everywhere else.

Either way, launches and the session and overlay commands refuse a `riotbox-core` that is missing or whose version is not the install's `VERSION`, saying how to fix it, and `riotbox doctor` reports that as `riotbox-core matches this install` (exit code 25).

**Upgrading a rootless install.** Update the checkout, then run `./install.sh --build` or `./install.sh --binary` again. It replaces the app tree and `riotbox-core` and leaves your config, sessions and backups alone. `./setup.sh` also works: it notices when the installed version differs from the checkout's, when any installed file differs in content from the checkout (`install.sh` records a content stamp in `.riotbox-stamp`, so this works for a checkout tracking main between releases, and without git), or when the installed `riotbox-core` does not match, prints `riotbox installed but out of date: <reason>`, and offers to reinstall.

**Checking a downloaded package.** The rpm and deb are not GPG-signed, so `dnf`/`apt` check no signature when you install the file. To confirm a package came from this repository's release workflow, verify `checksums.txt` with cosign and then the package against it, as described in [Verifying a release by hand](../dev/riotbox-core.md#verifying-a-release-by-hand).

**Config precedence** (highest to lowest):

```
env  >  $XDG_CONFIG_HOME/riotbox  >  /etc/riotbox  >  built-in defaults
```

This applies to the host-side settings the launcher reads: `config` (sourced by the launcher) and `mounts.conf` (read by mount detection). A value in your user config overrides the system `/etc/riotbox` default, and an explicit environment variable overrides both. Plugins are configured per-user only (`$XDG_CONFIG_HOME/riotbox/plugins.conf` or the `RIOTBOX_PLUGINS` env var) — they are applied
inside the container, where host `/etc/riotbox` is not visible, so there is no system-wide plugin layer. `egress.conf` is read from both places and combined; see [Egress proxy](egress.md#egress-proxy).

**After installing**, get the host ready:

```sh
riotbox setup     # configure podman, check credentials, build the image, run doctor
```

`riotbox setup` works the same for every install method. From a checkout, `./setup.sh` installs rootless and then runs it for you.

## Setup

```sh
riotbox setup              # asks before each change
riotbox setup --yes        # answers yes, except for the two steps named below
riotbox setup --no-image   # skips the image build
```

`riotbox setup` gets this host ready to run RiotBox. Re-run it any time; it skips what is already done. In order it:

1. **Container runtime.** Finds podman (preferred) or docker. If neither is there, offers to install podman with `sudo dnf` or `sudo apt-get`.
2. **Podman configuration** (podman only). Offers to install fuse-overlayfs (`sudo dnf` or `sudo apt-get`); to create `~/.config/containers/storage.conf` (fuse-overlayfs), or overwrite it if it does not mention fuse-overlayfs (keeping the old file as `storage.conf.bak.<YYYYmmdd-HHMMSS>` and printing that name; earlier backups are never overwritten); to create `~/.config/containers/containers.conf` or append `init = false` to it; and, if the storage driver in use is not `overlay`, to run `podman system reset --force`, which **deletes all local podman images, containers and volumes**. Last, it offers to enable kernel overlay metacopy (sudo, optional, for performance), then to persist it in `/etc/modprobe.d/overlay.conf`.
3. **Claude credentials.** Warns when neither `ANTHROPIC_API_KEY` nor `~/.claude.json` is present, unless [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in) leaves Claude out. While that is unset, it shows the line that shares them with sessions.
4. **Image.** Offers to build the image (`Build now?`), or to rebuild it when it exists (`Rebuild anyway?`). Skipped when an earlier step left an error.
5. **Verification.** Runs the `riotbox doctor` checks, unless the steps above left errors or warnings.

`riotbox setup` exits 1 and prints `Setup incomplete` when a required step was declined or failed (for example storage.conf or the image), so scripts and `./setup.sh` can tell. `--no-image` alone is not incomplete and exits 0.

Every change to your system asks first. Ctrl-D at a prompt, or a closed or non-terminal stdin with no input left, answers no; an empty line takes the default shown in brackets. `--yes` answers yes to every prompt except `podman system reset` and the metacopy change, which it never runs. `RIOTBOX_SETUP_YES=1` does the same as `--yes` and `RIOTBOX_SETUP_NO_IMAGE=1` the same as `--no-image`; `0` or unset leaves the option off and any other value is an error. An unknown option is an error.

### From a checkout: `./setup.sh`

`./setup.sh` installs the `riotbox` command rootless (as `./install.sh` does), then runs the installed `riotbox setup`. At the install step it asks whether to build `riotbox-core` here or download the signed release binary (`[b/r]`). Pass the answer up front to skip that question:

```sh
./setup.sh --build              # compile riotbox-core (needs Go)
./setup.sh --binary             # download the signed release binary
./setup.sh --yes --build        # accept every default, no prompts
./setup.sh --build --no-image   # skip building the container image
```

`--yes` needs `--build` or `--binary`; `--yes` and `--no-image` are passed on to `riotbox setup`. If you decline the install, or it fails, `riotbox setup` does not run.

### Manual setup

If you prefer to set things up yourself:

1. Install the `riotbox` command:

   ```sh
   ./install.sh --build         # symlink → ~/.local/bin/riotbox (default)
   ./install.sh --build ~/bin   # pick a different directory for the symlink
   ```

   Use `--binary` instead of `--build` to download the signed release
   binary; exactly one of the two is required (see
   [Rootless: `--build` or `--binary`](#install)).

   The app tree always lands in `$XDG_DATA_HOME/riotbox` (default
   `~/.local/share/riotbox`); only the entrypoint symlink's directory is
   configurable.

   Re-running `./install.sh` never overwrites your files in
   `$XDG_CONFIG_HOME/riotbox`. When a newer version of `config`,
   `mounts.conf`, `plugins.conf`, or `egress.conf` ships, the installer writes it beside
   yours as `<name>.new` (for example `config.new`) and prints the `diff`
   command to review it. Merge what you want, then delete the `.new` file.

1. Configure podman (see [Podman setup](troubleshooting.md#podman-setup))

1. Build the image:

   ```sh
   riotbox build
   ```

## Uninstalling

Nothing here is removed for you. On a rootless install the app tree shares `$XDG_DATA_HOME/riotbox` (default `~/.local/share/riotbox`) with your checkpoint backups and session directories, so do not `rm -rf` that directory unless you mean to lose them.

**Rootless install: the app** (everything `install.sh` writes):

```sh
D="${XDG_DATA_HOME:-$HOME/.local/share}/riotbox"
rm -f  ~/.local/bin/riotbox                       # the symlink (or the BIN_DIR you gave install.sh)
rm -rf "$D"/{bin,libexec,scripts,agents,os,container,hooks,Containerfile,.dockerignore,VERSION}
rm -f  "$D"/.riotbox-app "$D"/.riotbox-stamp
```

**Your data** (all under `$XDG_DATA_HOME`, default `~/.local/share`; remove only what you want gone):

| Path | Holds |
|------|-------|
| `riotbox/configs/` | Tool configs `riotbox build` copies from your home to build the image (credentials stripped). Safe to delete; the next build regenerates it. |
| `riotbox/backups/` | Checkpoint backups (bare git repos). **Deleting these loses every checkpoint, so `riotbox checkpoints` has nothing left to restore from.** |
| `riotbox/<session>/` | One directory per session, mounted at `~/.claude` in the container (login, history, settings) when [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in) shares Claude's config. The `<session>` name is the one `riotbox session-list` shows. |
| `riotbox-state/` | Per-session state that is never mounted whole: overlays, config copies, and opencode's and Pi's data. **Holds sign-ins and history too:** `<session>/local/` has those of every agent whose host config is not shared (the default), and `.pi-auth/` has copies of Pi's sign-in. |
| `riotbox-context-mode/` | Context Mode ledger shared by all sessions (or `$RIOTBOX_CONTEXT_LEDGER`). |
| `riotbox-egress/`, `riotbox-trace/` | Per-launch egress-proxy and exec-trace logs; created only if you used those features. |
| `riotbox-hub/` | Yep Anywhere hub token and certificate; created only by `riotbox hub`. Run `riotbox hub uninstall` first to remove its systemd user service (`~/.config/systemd/user/riotbox-hub.service`). |

Once nothing is left under `~/.local/share/riotbox` that you want, `rmdir` it (or `rm -rf` it, accepting the loss of the rows above).

Also outside the data directory:

- `$XDG_CONFIG_HOME/riotbox/` (default `~/.config/riotbox/`): your `config`, `mounts.conf`, `plugins.conf` and `egress.conf`, which may hold credentials.
- `$XDG_CACHE_HOME/riotbox/` (default `~/.cache/riotbox/`): downloaded git-ai binaries.
- The container image: `podman rmi riotbox` (`riotbox-gh-glab` for the `RIOTBOX_GH_GLAB=1` flavor).
- The egress proxy's Envoy image, if you used `RIOTBOX_EGRESS=1`: `podman rmi $(podman images -q --filter reference=docker.io/envoyproxy/envoy)` (or that filter with the image `RIOTBOX_EGRESS_IMAGE` names). It is pulled by digest, so podman stores it untagged and `podman rmi docker.io/envoyproxy/envoy` alone reports "image not known".
- The package-cache volumes (npm, cargo, go, pip and so on, shared by all sessions): `podman volume rm $(podman volume ls -q --filter name=riotbox-cache-)`.
- `notes.rewriteRef`, if `riotbox install-hooks` set it: it adds `refs/notes/*` (or `refs/notes/ai` to a list you already had) so attribution notes survive a rebase. Check with `git config --show-origin --get-all notes.rewriteRef` in each repo you ran it on (and with `--global` for `install-hooks global`), and unset what RiotBox added.
- `~/.config/containers/storage.conf` and `containers.conf`, written by `riotbox setup`: these are podman's own config, and podman keeps working with them. Delete them (or restore the `storage.conf.bak.<date>` setup saved) only if you want podman's defaults back.
- The pre-push hook, if you ran `riotbox install-hooks`: delete `pre-push` from the repo's `.git/hooks/`, or, for `install-hooks global`, from `~/.config/git/hooks/` (or wherever `git config --global core.hooksPath` points) and unset `core.hooksPath` if RiotBox set it.
- In each project you launched on, the block between the `>>> riotbox managed excludes <<<` markers in `.git/info/exclude`.

**rpm / deb**: `sudo dnf remove riotbox` or `sudo apt remove riotbox` removes `/opt/riotbox` and `/usr/bin/riotbox`. Edited files under `/etc/riotbox/` are kept (`.rpmsave`, or until `apt purge riotbox`). The data and per-user paths above are in each user's home and are never touched by the package manager.
