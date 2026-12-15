# Installing and setting up RiotBox

For someone installing RiotBox: the rpm or deb and rootless paths, the guided `setup.sh`, and manual setup.

Back to the [usage guide](README.md) · [project README](../../README.md)

## Install

RiotBox installs as a normal application that puts a `riotbox` command on your PATH. Pick one of three paths:

```sh
# System package (rpm — Fedora/RHEL/CentOS)
sudo dnf install ./riotbox-<ver>-1.<arch>.rpm      # arch: x86_64 or aarch64

# System package (deb — Debian/Ubuntu)
sudo apt install ./riotbox_<ver>_<arch>.deb        # arch: amd64 or arm64

# Rootless (no sudo) — see ./setup.sh below for the guided variant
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

- `--build` compiles it with the `go` on your PATH, which must be at least the version on the `go` line of `go.mod`. The build runs with `GOTOOLCHAIN=local`, so an older Go fails and names the version it needs instead of downloading a newer toolchain. No network access is needed.
- `--binary` downloads `riotbox-core_<ver>_linux_<arch>.tar.gz`, `checksums.txt` and `checksums.txt.sigstore.json` from the GitHub release that `VERSION` names (x86_64 and aarch64 only).
  - cosign verifies that `checksums.txt` was signed by this repository's release workflow at tag `v<ver>`; then `sha256sum` checks the archive against its line in that file.
  - The app tree is touched only after both checks pass.
  - `VERSION` only changes in release commits, so a branch ahead of `v<ver>` still says `<ver>`, and the `v<ver>` binary would compute keys by that release's rules. A git checkout therefore must be exactly the commit tagged `v<ver>`, with no changes to tracked files that are installed or that riotbox-core is built from; otherwise `--binary` refuses before downloading anything.
  - A tree that is not a git checkout (an unpacked source tarball) is accepted as is.
  - Use `--build` everywhere else.

Either way, launches and the session and overlay commands refuse a `riotbox-core` that is missing or whose version is not the install's `VERSION`, saying how to fix it, and `riotbox doctor` reports that as `riotbox-core matches this install` (exit code 25).

**Upgrading a rootless install.** Update the checkout, then run `./install.sh --build` or `./install.sh --binary` again. It replaces the app tree and `riotbox-core` and leaves your config, sessions and backups alone. `./setup.sh` also works: it notices when the installed version differs from the checkout's, or the installed `riotbox-core` does not match, prints `riotbox installed but out of date: <reason>`, and offers to reinstall.

**Checking a downloaded package.** The rpm and deb are not GPG-signed, so `dnf`/`apt` check no signature when you install the file. To confirm a package came from this repository's release workflow, verify `checksums.txt` with cosign and then the package against it, as described in [Verifying a release by hand](../dev/riotbox-core.md#verifying-a-release-by-hand).

**Config precedence** (highest to lowest):

```
env  >  $XDG_CONFIG_HOME/riotbox  >  /etc/riotbox  >  built-in defaults
```

This applies to the host-side settings the launcher reads: `config` (sourced by the launcher) and `mounts.conf` (read by mount detection). A value in your user config overrides the system `/etc/riotbox` default, and an explicit environment variable overrides both. Plugins are configured per-user only (`$XDG_CONFIG_HOME/riotbox/plugins.conf` or the `RIOTBOX_PLUGINS` env var) — they are applied
inside the container, where host `/etc/riotbox` is not visible, so there is no system-wide plugin layer. `egress.conf` is read from both places and combined; see [Egress proxy](egress.md#egress-proxy).

**After installing**, build the image and verify your host:

```sh
riotbox build     # introspect the host and build the container image
riotbox doctor    # run host preflight checks
```

`./setup.sh` is the guided rootless path (prerequisite checks + podman config + `install.sh` + `riotbox build` in one idempotent run). The rpm or deb packages are the system-wide path. Both leave you with the same `riotbox` command.

## Setup

The quickest way to get started is the guided setup script:

```sh
./setup.sh
```

This checks prerequisites, configures podman, installs the CLI, and builds the image. It's idempotent — safe to re-run if you need to fix something.

At the install step it asks whether to build `riotbox-core` here or download the signed release binary (`[b/r]`). Pass the answer up front to skip that question:

```sh
./setup.sh --build              # compile riotbox-core (needs Go)
./setup.sh --binary             # download the signed release binary
./setup.sh --yes --build        # accept every default, no prompts
./setup.sh --build --no-image   # skip building the container image
```

`--yes` needs `--build` or `--binary`, and an unknown option is an error. `--no-image` was called `--no-build`, which still works but is deprecated. `RIOTBOX_SETUP_YES=1` in the environment does the same as `--yes`, and `RIOTBOX_SETUP_NO_IMAGE=1` the same as `--no-image`. The old `RIOTBOX_SETUP_NO_BUILD` is still read.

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
