# GitHub and GitLab flavor

For someone who needs `gh` or `glab` inside the session.

Back to the [usage guide](README.md) · [project README](../../README.md)

## GitHub and GitLab (the riotbox-gh-glab flavor)

A second image, `riotbox-gh-glab`, adds the `gh` and `glab` CLIs (from EPEL).

```sh
# Build it. Tags riotbox-gh-glab; the base riotbox image is untouched.
RIOTBOX_GH_GLAB=1 riotbox build

# From a repo checkout, the same thing:
task build:gh-glab
```

The base image and the flavor share every layer but the last, so if you already have
`riotbox` built this takes about a minute rather than the usual 15–60.

Run it by pointing `IMAGE_NAME` at the flavor:

```sh
IMAGE_NAME=riotbox-gh-glab riotbox shell
```

Prefer the environment over `~/.config/riotbox/config` for this one. A forcing
`IMAGE_NAME=riotbox-gh-glab` in that file does reach the launch — but not the
check in front of it. `riotbox` verifies the tag exists before `launch.sh`
sources the config, so the check always runs against `riotbox` while the
container runs on the flavor. That splits two ways, both bad:

- The base image is missing but the flavor is built: `riotbox shell` stops
  with `ERROR: Image 'riotbox' not found. Run 'riotbox setup' (or 'riotbox
  build').` — a tag you never asked for, blocking a launch that did not need
  it. On a terminal, RiotBox first offers to build the missing image. That
  build uses the launch's image name, so with `RIOTBOX_GH_GLAB=1` set it builds
  the gh/glab tools into `riotbox`; set `IMAGE_NAME=riotbox-gh-glab` to keep
  the flavors apart.
- The flavor is missing but the base is built: the check passes, and the
  failure comes from podman or docker complaining about `riotbox-gh-glab`,
  without riotbox's build hint.

The `: "${IMAGE_NAME:=riotbox-gh-glab}"` default form the config file uses
elsewhere does nothing at all here — `riotbox` has already set `IMAGE_NAME` by
the time the file is read, so `:=` never assigns.

`riotbox doctor` is the exception: its preflight reads the config before it
reads the variable, so a forcing assignment there does probe the flavor. From
the environment it works the same way:

```sh
IMAGE_NAME=riotbox-gh-glab riotbox doctor
```

### Refreshing and removing the flavor

`riotbox rebuild`, `riotbox update` and `task container:clean` all default to the
base `riotbox` tag. The build verbs need `RIOTBOX_GH_GLAB=1`, the same knob the
first build took; `container:clean` needs the tag:

```sh
# Re-pull the LLM CLI tools in the flavor (same knob as the build)
RIOTBOX_GH_GLAB=1 riotbox update
RIOTBOX_GH_GLAB=1 task update       # from a repo checkout

# Rebuild it from scratch
RIOTBOX_GH_GLAB=1 riotbox rebuild

# Delete the flavor image, leaving the base one alone
IMAGE_NAME=riotbox-gh-glab task container:clean

# Without a checkout, go through your container runtime directly
podman rmi riotbox-gh-glab          # or: docker rmi riotbox-gh-glab
```

### Getting your tokens into the session

`gh` and `glab` authenticate with tokens from the environment, and those have to
reach the container. They are deliberately **not** forwarded by default — that would
push your forge credentials into every riotbox session, including ones with no forge
tooling and no reason to hold a token.

```sh
# ~/.config/riotbox/config
RIOTBOX_PASSTHROUGH_EXTRA_VARS="GITHUB_TOKEN GITLAB_TOKEN GITLAB_HOST"
```

| Variable | Used by | Notes |
|---|---|---|
| `GITHUB_TOKEN` | `gh` | `gh` prefers `GH_TOKEN` when both are set |
| `GITLAB_TOKEN` | `glab` | |
| `GITLAB_HOST` | `glab` | host or URL of a self-managed instance, e.g. `gitlab.example.com`; defaults to `gitlab.com` |

### `gh` and `glab` themselves

Both are on `PATH` and read their own environment variables (`GITHUB_TOKEN`,
`GITLAB_TOKEN`, `GITLAB_HOST`), so once those are passed through they work with no
further setup.

> **A word on prompt injection.** Pointing an autonomous agent at issues, pull
> requests and merge requests means feeding it text written by anyone who can open
> one. Treat what the CLIs print — issue bodies, PR comments — as untrusted input,
> and use a token scoped no wider than the work needs. See
> [Security model](safety.md#security-model).

Earlier images also offered `enable_github_mcp` and `enable_gitlab_mcp`. They were
removed in favor of the CLIs, which models already know and which cost context only
when used.

Any server entry they wrote into a session's Claude Code or opencode
config is removed automatically at the next session start, with a note on stderr.

A server you configured yourself is left alone unless it exactly matches what
riotbox wrote: an unmodified `github-mcp-server stdio` entry, or a GitLab
`/api/v4/mcp` entry whose only header is a bearer token variable reference
(`Bearer ${VAR}` for Claude Code, `Bearer {env:VAR}` for opencode). To keep such
a server, change what riotbox matches on: add an argument, an environment
variable or a header, or use a literal token. Other fields, such as a timeout,
do not count.
