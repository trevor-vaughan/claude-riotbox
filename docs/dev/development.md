# Developing RiotBox

For contributors: prerequisites, tasks, tests and releases.

Back to the [docs index](../README.md) · [project README](../../README.md)

## Development

### Additional prerequisites

The following are only needed if you want to run the linters or tests locally (outside the container):

- [task](https://taskfile.dev) — drives the maintainer build/test/lint/release targets
- [Go](https://go.dev/dl/) 1.26.7 or newer (the `go` line of `go.mod`) — builds `riotbox-core` and runs its tests and linter. The Go dev tools (Ginkgo, ginkgoleaf, golangci-lint) are pinned in `go.mod` and run through `go tool`, so they need no separate install. GoReleaser is pinned in its own `tools/goreleaser/go.mod`, and `task release:package` needs the newer Go that file names
- [shellcheck](https://www.shellcheck.net/) — shell script linter (`dnf install ShellCheck` or `brew install shellcheck`)
- [hadolint](https://github.com/hadolint/hadolint) — Dockerfile linter (`brew install hadolint` or download from [releases](https://github.com/hadolint/hadolint/releases))
- [venom](https://github.com/ovh/venom) — integration test runner (downloaded automatically inside the test container)
- python3 — renders the errors-only Venom summary for `MODE=llm` (standard library only)
- `setpriv` (util-linux) — **only when running the suites as root.**
  - One case in `tests/doctor-context-mode.venom.yml` runs the `riotbox doctor` probe body (`scripts/lib/context-mode-probe.sh`), and one of its shapes is a 0555 `~/.context-mode` the probe must fail to write.
  - Root writes whatever the mode, so as uid 0 the case drops to uid 65534 with `setpriv` rather than skipping and reporting coverage it did not get.
  - It fails loudly if `setpriv` is missing.
  - Run the suites as an unprivileged user and this is not needed at all; `dnf install util-linux` (or `apk add util-linux` on Alpine) if you must run them as root.
  - CI covers that path rather than leaving it to whoever happens to be root: the `test` job re-runs this one suite as uid 0 (`task test:as-root`), and `tests/Containerfile.test` installs `util-linux` for it.

### Tasks

```sh
task check          # run all quality gates (lint + test + venom lint)
task lint           # shellcheck + hadolint + golangci-lint + env-docs
task lint:env-docs  # fail when a RIOTBOX_* name is in the code but not in docs/usage/environment-variables.md (or its .internal list), or the reverse
task test           # build riotbox-core, run the Go suites, then the venom suites in the test container; MODE=llm for errors-only output
task go:build       # build libexec/riotbox-core from the Go sources
task go:test        # Go (Ginkgo) suites only; MODE=llm for errors-only output
task go:lint        # golangci-lint only
task fmt            # format Go code (alias for go:fmt: golangci-lint's gofmt + goimports)
task test:direct    # run venom directly on host (skip container build)
task test:as-root   # re-run a suite as uid 0 in the container (see below)
task test:lint      # structural lint of .venom.yml test suites
task test:egress-e2e  # egress proxy suite against this host's real podman (pulls Envoy; needs the internet)
task test:gitbox-e2e  # git box and hostile-repository suites against this host's real podman (needs git-lfs, gpg, git-filter-repo)
task test:config-e2e  # what a session can do to the host's config, against this host's real podman
task test:list      # list available test suites
task clean          # remove build output: .test-output/, dist/, configs/, libexec/riotbox-core, .task/
```

The `check` target executes all three gates in parallel: `lint` (shellcheck and hadolint), `test` (venom integration suites in a container), and `test:lint` (structural validation of venom test files).

For quick iteration on a single suite — or when working in an agent sandbox without the test image built — use `task test:direct -- tests/<suite>.venom.yml` (or `scripts/venom-run.sh tests/<suite>.venom.yml` if you prefer to skip task). The wrapper runs venom directly on the host and routes all output (logs and result files) into `.test-output/`. Do **not** run `venom run` from the repo root
yourself: venom writes `venom.log` to CWD on every invocation (and rotates earlier runs to `venom.N.log`) with no flag to redirect it, so a bare invocation litters the working tree.

The wrapper also unsets every inherited `RIOTBOX_*` variable (`RIOTBOX_NESTED`, `RIOTBOX_AGENT`, ... from a riotbox session) except an allowlist of test opt-ins that suites read from the caller (`RIOTBOX_CONFIG_E2E`, `RIOTBOX_EGRESS_E2E`, `RIOTBOX_EGRESS_IMAGE`, `RIOTBOX_GITBOX_E2E`, `RIOTBOX_GITBOX_IMAGE`, `RIOTBOX_REQUIRE_ACL`, `RIOTBOX_REQUIRE_GIT_AI`, `RIOTBOX_REQUIRE_CM_NODE`, `RIOTBOX_TEST_NVAPIKEY`), and points `XDG_CONFIG_HOME` and `RIOTBOX_SYSCONF_DIR` at a directory that holds only a link to your podman configuration (`containers/`), so podman still finds its images. A run from inside a riotbox session or with host config therefore behaves like `task test`. A new caller opt-in must be added to the allowlist in `scripts/venom-run.sh`.

`MODE=llm` (on `task test`, `task test:run` and `task test:direct`) replaces the Venom console output with an errors-only summary: each failing test case with its suite file, case name and the failure text from the XML results, then one totals line. Passing cases print nothing. `MODE=human`, the default, prints Venom's own output. Both modes save the full console output to `.test-output/venom-output.log` and keep Venom's exit code.

The test tasks (`go:test`, `test:run`, `test:as-root`, `test:direct`) isolate git from your own configuration: they set `GIT_CONFIG_GLOBAL=/dev/null`, `GIT_CONFIG_SYSTEM=/dev/null` and a fixed `RiotBox Tests <riotbox-tests@invalid>` author and committer, and `run-tests.sh` passes the same variables into the test container. A case that needs its own global config or identity sets it explicitly.

`task test:as-root -- tests/<suite>.venom.yml` runs a suite as uid 0 inside the test container instead of as `testuser` (equivalently, `TEST_AS_ROOT=1 task test -- tests/<suite>.venom.yml`). It exists for the one case in `tests/doctor-context-mode.venom.yml` whose `setpriv` privilege drop is only reached when the runner is already root — see the `setpriv` prerequisite above. Pass a single suite; it is coverage for that branch, not a second full test pass. It reuses the same image, dropping `--userns=keep-id` so that container uid 0 maps to your own host uid: `.test-output/` artifacts stay yours and a later ordinary `task test` is unaffected. That mapping is a podman property — under docker the run would leave `.test-output/` owned by real root.

### Releasing

Releases are tag-driven. Bump the version, push the tag, and CI builds and publishes the packages:

```sh
task release:bump           # prompts for the version, writes VERSION and CHANGELOG.md, commits, tags
git push --follow-tags      # push the commit and the v<ver> tag together
```

`release:bump` reads the current version and offers the next one:

```console
$ task release:bump
Current version: 0.5.0
New version [0.5.1]:
✅ Released v0.5.1 — run 'git push --follow-tags' when ready
```

The default in brackets comes from [git-cliff](https://git-cliff.org) reading the [Conventional Commits](https://www.conventionalcommits.org) since the last `v*` tag. Press Enter to take it, or type any higher semantic version — `1.0.0` included — to override. While the major version is 0, a `BREAKING CHANGE` bumps the minor and a `feat` bumps the patch, so the prompt never proposes 1.0.0 on its own; reaching 1.0 is something you type. Those rules live in the `[bump]` block of [`cliff.toml`](../../cliff.toml).

`task release:bump -- 0.6.0` skips the prompt, which is what you want in a script.

Two cases make the suggestion fall back to a plain patch bump, each printing why: no `v*` tag exists yet (git-cliff has no baseline to measure against), or `VERSION` has drifted away from the last tag (its answer would be wrong rather than merely absent).

The task needs `git-cliff` on `PATH` and stops with install instructions when it is missing:

```sh
cargo install git-cliff --version 2.14.2
```

Each run regenerates `CHANGELOG.md` in full rather than prepending to it. The release commit itself is skipped by a `cliff.toml` commit parser, so regenerating later reproduces the same file.

Pushing a `v*` tag triggers [`.github/workflows/release.yml`](../../.github/workflows/release.yml). A `gate` job checks that the tag equals `VERSION` and runs `task go:lint` and `task go:test`; the venom suites need podman and have already run on `main` in `test.yml`. A `publish` job then runs [GoReleaser](https://goreleaser.com/) (v2.20.6, pinned in `tools/goreleaser/go.mod`) as configured in [`.goreleaser.yaml`](../../.goreleaser.yaml). The GitHub release for the tag gets the per-arch `riotbox-core` archives, the rpm and deb packages, an SBOM for each, and `checksums.txt` with its keyless cosign signature. [docs/dev/riotbox-core.md § Releasing](riotbox-core.md#releasing) lists every file name.

Every archive, package, SBOM and `checksums.txt` also gets a GitHub build-provenance attestation. The release notes are that version's section of the committed `CHANGELOG.md`, extracted by [`.taskfiles/scripts/changelog-section.sh`](../../.taskfiles/scripts/changelog-section.sh), so the published notes and the file in the repository cannot disagree.

`task release:package` runs the same GoReleaser configuration as a local snapshot into `dist/`, without signing or SBOMs, to check the packaging before you tag. How to verify a published release by hand is in [docs/dev/riotbox-core.md](riotbox-core.md#releasing).
