# Egress proxy

For someone restricting or inspecting the network a session can reach.

Back to the [usage guide](README.md) · [project README](../../README.md)

## Egress proxy

Opt-in. By default a session has the same network access as any rootless
podman container. With `RIOTBOX_EGRESS=1` it gets its own
[Envoy](https://www.envoyproxy.io/) proxy, and that proxy is its **only** way
out: the agent can open HTTPS connections to the hosts on an allowlist and to
nothing else.

```bash
RIOTBOX_EGRESS=1 riotbox run "<task>"
# or persist it in ~/.config/riotbox/config:
: "${RIOTBOX_EGRESS:=1}"
```

`RIOTBOX_EGRESS` must be unset, empty, `0` or `1`; any other value (such as
`true`) stops the launch with an error rather than running without the proxy.

#### A session's own egress.conf

A tool that launches riotbox for one job can give that session its own
allowlist file:

```bash
RIOTBOX_EGRESS_CONF=/path/to/job/egress.conf riotbox run "<task>" /path/to/job
```

- The file takes the place of `~/.config/riotbox/egress.conf` for that
  session, with the same syntax. `/etc/riotbox/egress.conf`, the agent's
  own hosts and the package registries still apply; put `strict` in the
  file to allow only what it lists.
- It turns egress mode on. `RIOTBOX_EGRESS=0` with it stops the launch, as
  does a file that is missing or unreadable.
- The session keeps using it: `riotbox egress reload` re-reads it, and
  `riotbox egress allow|deny|strict --save` writes to it, not to your
  `egress.conf`. `riotbox egress list` shows it as `conf:`.
- The agent must not be able to change it. The launch refuses when any read-write mount (the project, `mounts.conf`, credential files, `RIOTBOX_EXTRA_ARGS`) would show it.
  - Keep it outside the project, or mount what holds it read-only (`:ro`) or as an overlay (`:O`) so the agent can still read what it may reach.
  - An overlay `upperdir` or `workdir` that holds it is refused too.
  - With `RIOTBOX_NESTED=1` any mount that shows it is refused, as nested mode could remount it.
  - This protects the file from this session's agent only; do not put it where another session's agent can write.

The first egress launch pulls the Envoy image (pinned by digest;
`RIOTBOX_EGRESS_IMAGE` overrides it). Inside the session, `HTTPS_PROXY` and
`HTTP_PROXY` (and their lowercase forms) point at the proxy. If you forward
your own `HTTP_PROXY`, `HTTPS_PROXY` or `NO_PROXY` by name, the session gets
egress's value instead. When the proxy injects keys (see
[API keys](#api-keys)), the same goes for `NODE_EXTRA_CA_CERTS`,
`SSL_CERT_FILE`, `CURL_CA_BUNDLE` and `REQUESTS_CA_BUNDLE` (see
[Known limits](#known-limits)).

### What the launch refuses

Egress mode needs podman: the agent and its proxy run on podman networks. The
launch stops, before creating anything, with a message naming the conflict
when egress mode is combined with:

- docker;
- `RIOTBOX_SOCKET=1` (with the host's podman socket the agent could start a
  container that bypasses the proxy);
- `RIOTBOX_NETWORK=none`;
- `RIOTBOX_EXTRA_ARGS` containing `--privileged`, `--cap-add`, `--network`,
  `--net`, `--pod`, `--userns`, `--rootfs`, `--volumes-from` or
  `--init-path`, in any
  spelling (`--flag value` or `--flag=value`);
- `RIOTBOX_EXTRA_ARGS` mounts (`-v`, `--volume`, `--mount`) whose host source
  is a Unix socket, or a directory (or a path that does not exist yet) that
  is, lies under, or contains your runtime directory (`/run/user/<uid>`, and
  `$XDG_RUNTIME_DIR` when set to an absolute path), where the rootless podman
  socket lives. A regular file there, such as a credential file a secret
  manager keeps under `$XDG_RUNTIME_DIR`, is allowed. A `--mount` with `volume-opt=`,
  `type=glob` or a quoted value is refused because it cannot be checked;
- the same mount check for the mounts RiotBox builds itself: `mounts.conf`
  entries, project directories and credential files (`RIOTBOX_CREDFILE_VARS`).
  The error names which one. A `mounts.conf` entry such as
  `/run/user/1000/podman/podman.sock` or `/run/user/1000/bus` stops the launch
  rather than being dropped; remove it, or run without `RIOTBOX_EGRESS=1`.

It also stops when any of those mounts is a file inside the proxy's state
directory, `${XDG_DATA_HOME:-~/.local/share}/riotbox-egress/`, or a `:O`
mount whose `upperdir=` or `workdir=` is in or above it.

Every session's allowlist lives in that directory, and the agent runs as
you, so a mount that reaches it (`riotbox ~`, a `mounts.conf` entry for
`~/.local/share`) would let the agent rewrite its own allowlist. The launch
mounts an empty directory over it wherever such a mount puts it in the
container (`/workspace/.local/share/riotbox-egress` for `riotbox ~`), so the
agent sees nothing there and cannot write to it. `riotbox ~` keeps working.
With `RIOTBOX_NESTED=1`, a project or mount that contains the egress state
is refused: nested mode lets the agent remove that mask. Mount a narrower
directory, or drop nested or egress mode.

It also stops when the agent's manifest has no `egress_hosts` verb (see
[docs/dev/agent-contract.md](../dev/agent-contract.md#agent_name_egress_hosts)):
a proxy that blocks the agent's own API is no use. Nested mode
(`RIOTBOX_NESTED=1`) is allowed.

When the proxy injects API keys (see [API keys](#api-keys)), the launch also
stops, once the proxy is up (it then removes it), when `RIOTBOX_EXTRA_ARGS`
would put a value of its own in an injected variable: `-e`/`--env` setting
one with `NAME=…`, any `--env-file`, or any `--secret` with `type=env`. So it
does for a `--pid` other than `private` (`--pid=host`, `--pid container:…`,
`--pid ns:…`, either spelling): the launcher keeps the real keys in its own
environment for the session, and an agent sharing the host's PID namespace
could read them there.

### What is allowed

Unless strict mode is on, the allowlist is the union of:

- `@registries`, the package registries: the groups `@npm`, `@pypi`, `@go`,
  `@crates` and `@github` (see [Groups](#groups)).
- `@agent`: the running agent's own API hosts, and only that agent's.
  Claude: `api.anthropic.com`, `claude.ai`, `platform.claude.com`,
  `console.anthropic.com`, and `mcp-proxy.anthropic.com`, which carries the
  connectors you added on claude.ai (Gmail, Drive and the like) and so lets
  the agent use those accounts; put `-mcp-proxy.anthropic.com` in your
  `egress.conf` to keep them out. opencode and Pi: the API host of each provider
  whose key they pass through (opencode also `models.opencode.ai`). Vertex and
  Bedrock hosts are not included; add them yourself if you use them.
- What `/etc/riotbox/egress.conf` (system) and
  `${XDG_CONFIG_HOME:-~/.config}/riotbox/egress.conf` (yours) allow. Both
  are read, not one instead of the other. `./install.sh` seeds yours, and
  the rpm and deb install the system one, from a commented template that
  explains the format; in short:

  ```ini
  strict                    # optional, before any section: only what the files list
  allow_plain = on          # optional: plain HTTP, port 80, to every allowed host
  permissive = on           # optional: on|deny|off; on forwards everything and logs what would be refused, deny also keeps explicit denies as 403 (Permissive mode)
  [group mirrors]           # your own group: host, host:port or *.domain lines
  mirror.corp.example:8443
  [allow]                   # lines before any section are [allow] lines too
  example.com               # port 443
  example.com:8443          # that port only
  example.com:8000-8100     # a range (at most 1024 ports)
  example.com:*             # every port
  *.example.com             # any subdomain at any depth, not example.com itself
  10.1.0.0/24:22            # an IPv4 address or CIDR: tunnels to that range, e.g. SSH
  http://mirror.example.org # plain HTTP to one host, port 80 (http://host:port for another)
  @agent                    # the agent's own API hosts (needed under strict)
  @containers               # every host of a group
  @mirrors
  -pypi.org                 # remove an entry another line, file or group allows
  -@npm                     # remove every host of a group
  ```

A removal (`-entry`, `-@group`) in either file wins over every addition,
including the hosts a group adds, and it must match the entry exactly:
`-*.example.com` does not remove `a.example.com`. Everything not on the list
is refused with `403`. Plain HTTP is refused too, unless an `http://` entry or
`allow_plain = on` allows it. Plain HTTP has no encryption: anyone on the
path can read or change it, so prefer one `http://` entry over
`allow_plain`. `allow_plain` is read from the files only; under it, a
live `riotbox egress allow`/`deny` of a host covers its plain HTTP
too.

Entries are names, or IPv4 addresses and CIDRs (`10.1.2.3`,
`10.1.0.0/24:22`, with the port forms above). An IP entry matches only a
request that spells the address in canonical dotted-decimal; a name that
resolves into the range still needs its own entry. A CIDR with host bits set
(`10.1.0.5/24`) is read as the network it names (`10.1.0.0/24`).

Refused: IPv6, `/0`, leading zeros, hex, short and
integer forms, `http://` with an IP (the proxy tunnels IP entries only), and
an allowed range that overlaps loopback (127.0.0.0/8), link-local
(169.254.0.0/16) or 0.0.0.0/8; a removal (`-10.0.0.0/8`) is never refused for
that.

Multicast is accepted, but the proxy carries TCP only, so it cannot
carry multicast traffic. IP entries are read from the two `egress.conf`
files (including their `[group]` sections), the session conf and
`riotbox egress allow`/`deny`, never from an OS plugin or an agent's own
list. A rendering holds at most 256 IP entries. A bad line stops the launch, and every
`riotbox egress` command that reads the file, with
`<file>:<line>: <reason>`, for example: an invalid entry or group name, an
unknown section or setting, a `strict` after the first section, an `@name`
that no file or built-in defines, an empty group, a group defined twice in
one file, a `-` or `@` line in a group, or `[group agent]`.

#### Strict mode

`strict` (or `strict = on`) before the first section of an `egress.conf`
drops the implicit `@registries` and `@agent`: the session reaches only
what the files list. List `@agent` yourself, or the agent cannot reach its
own API. When strict mode leaves out any of the agent's hosts, the launch
warns, without refusing, after the proxy is up:

```text
WARNING: strict mode does not allow the agent's own API hosts (api.anthropic.com, claude.ai, console.anthropic.com, mcp-proxy.anthropic.com, platform.claude.com); add @agent
```

`strict = off` in your file turns off a `strict` in the system file. A
session's own setting (`riotbox egress strict`, below) beats yours, which
beats the system file's; with none of them, strict mode is off.

#### Groups

`riotbox egress groups` lists every group, its hosts, and where its
definition comes from. A `[group NAME]` in either file replaces the
built-in group of that name (yours beats the system file's), and every
`@NAME` in either file uses the result. `@registries` follows too, so a
`[group pypi]` pointing at your mirror replaces pypi in the default
allowlist. A group you define lists hosts, not other groups. `@agent` is
reserved. The built-in groups, and the OS groups (from `os/<ID>/`, source
`os` in `riotbox egress groups`):

| Group | Hosts |
|---|---|
| `@npm` | registry.npmjs.org |
| `@pypi` | pypi.org, files.pythonhosted.org |
| `@go` | proxy.golang.org, sum.golang.org, vuln.go.dev |
| `@crates` | index.crates.io, static.crates.io |
| `@github` | github.com, api.github.com, codeload.github.com, `*.githubusercontent.com` |
| `@registries` | `@npm`, `@pypi`, `@go`, `@crates`, `@github` |
| `@agent` | the running agent's API hosts (above) |
| `@search` | www.google.com, www.bing.com, duckduckgo.com, search.brave.com, api.search.brave.com |
| `@docs` | developer.mozilla.org, docs.python.org, go.dev, pkg.go.dev, docs.github.com, docs.rs, stackoverflow.com, `*.stackexchange.com`, `*.readthedocs.io` |
| `@wikipedia` | `*.wikipedia.org`, `*.wikimedia.org` |
| `@rubygems` | rubygems.org |
| `@maven` | repo.maven.apache.org, repo1.maven.org |
| `@gitlab` | gitlab.com, registry.gitlab.com |
| `@containers` | registry-1.docker.io, auth.docker.io, production.cloudfront.docker.com, quay.io, `*.quay.io`, ghcr.io, pkg-containers.githubusercontent.com |
| `@forges` | `@github`, `@gitlab`, bitbucket.org, api.bitbucket.org, codeberg.org, gitea.com, git.sr.ht, hg.sr.ht, dev.azure.com, git.launchpad.net, code.launchpad.net |
| `@centos` (os) | mirror.stream.centos.org, dl.fedoraproject.org (EPEL) |
| `@fedora` (os) | dl.fedoraproject.org |
| `@rhel` (os) | cdn-ubi.redhat.com, cdn.redhat.com |
| `@debian` (os) | deb.debian.org, security.debian.org |
| `@ubuntu` (os) | archive.ubuntu.com, security.ubuntu.com, ports.ubuntu.com |
| `@arch` (os) | geo.mirror.pkgbuild.com, fastly.mirror.pkgbuild.com |
| `@os` | every OS group above in one name (opt-in; empty when no OS plugin is installed) |
| `@huggingface` | huggingface.co, `*.hf.co` |

Built-in groups can change between releases as vendors move their hosts;
if you need a fixed set, define your own group. `@search` and `@docs` let
the agent send data out through search queries and Q&A sites: allow them
only when you accept that. `@forges` is not part of `@registries`: allow it
to clone from or push to those forges over HTTPS.

#### Package managers in a session

Stock package-manager configs do not work behind the proxy: dnf's mirror
lists hand out third-party mirrors, many over plain HTTP, and Debian and
Ubuntu fetch over plain HTTP. So when an egress session starts, RiotBox
points the distro's package manager at that distro's own HTTPS mirrors, the
hosts of its OS group. Allow the group, and `sudo dnf install` works:

```bash
riotbox egress allow @centos     # the RiotBox image: CentOS Stream 10, with CRB and EPEL
```

(or uncomment `@centos` in your `egress.conf`). `@fedora`, `@rhel`,
`@debian`, `@ubuntu` and `@arch` do the same for those distros, and `@os`
allows every distro's mirrors at once (the union of the OS groups; opt-in,
like each of them, and not part of `@registries`; with no OS plugin installed
it is empty and allows nothing).

Debian and Ubuntu also need
`ca-certificates` in the image, or the rewrite is refused and apt keeps its
plain-HTTP sources. If a rewrite fails, the session still
starts and prints a `WARNING: egress:` line. A distro with no plugin
(Rocky, Alma, Mint) keeps its stock mirrors, which the proxy may refuse.
Outside egress mode nothing is changed. How plugins work and how to add one:
[docs/dev/os-contract.md](../dev/os-contract.md).
`@centos` is no longer built in: a session saves the OS groups when it
starts, so restart any egress session started before this release, or
`riotbox egress reload` fails for it while its own allowlist or your
`egress.conf` names `@centos`.

#### Reaching services on your host (ssh -L)

An `ssh -L 18000:db.internal:5432 bastion` forward binds the host's
`127.0.0.1:18000`. Allow that port, in `egress.conf` or live, and the agent
reaches it:

```ini
host.containers.internal:18000          # one port
host.containers.internal:18000-18099    # a range (at most 1024 ports)
```

```bash
riotbox egress allow host.containers.internal:18000
```

The agent then uses `localhost:18000` or `host.containers.internal:18000`.
Allowing a port exposes whatever listens on it: an `ssh -L` forward reaches
its far end, so allow only the ports you mean. This needs rootless podman on
pasta (the default since podman 5); otherwise the launch warns and those
connections fail with `503`. Notes:

- The relay starts only when the allowlist names `host.containers.internal`
  itself at launch (a wildcard does not count). It costs a session about two
  of the user's `fs.inotify.max_user_instances` (default 128), so sessions
  without one do not start it. If you allow the host live in a session that
  started without it, `riotbox egress allow` warns: restart the session.
  Ports you then add or remove apply live.
- `localhost` listeners come one per port, within about 2 s of a change. A range wider
  than 1024 ports, such as `host.containers.internal:*`, gets none: use
  `host.containers.internal:PORT` through the proxy.
- Ports below 1024 get no `localhost` listener either: the agent runs
  unprivileged and cannot bind them (the listener logs a warning to
  `~/.riotbox/hostlink.log`). Use `host.containers.internal:PORT` for them.
- Tunnels only: a plain `http://host.containers.internal` entry and an
  `[inject]` row for it are refused. Plain HTTP still works over a tunnel:
  allow `host.containers.internal:18080` and use `http://localhost:18080`
  in the session.
- `host.docker.internal` is not covered. It is podman's alias for the
  host's network address, and is allowed or refused by name like any other
  host. See [THREAT_MODEL.md](../../THREAT_MODEL.md).

#### Git and SSH through the proxy

SSH to a host is a CONNECT tunnel like any other, so allow the host and
port, then give `ssh` the session's `connect-tunnel` helper as its
ProxyCommand. For a git server without HTTP:

```ini
git.example.com:22
```

```sshconfig
# ~/.ssh/config in the session
Host git.example.com
  ProxyCommand /run/riotbox-egress-share/riotbox-core connect-tunnel --proxy "$HTTPS_PROXY" %h %p
```

Or per command, without a config file:
`GIT_SSH_COMMAND='ssh -o "ProxyCommand=/run/riotbox-egress-share/riotbox-core connect-tunnel --proxy $HTTPS_PROXY %h %p"' git clone ...`.

- A CIDR entry allows a network: `10.1.0.0/24:22` opens SSH to every address in that range.
  - **A range exposes everything in it**, including the container network's gateway and the host's LAN address, which can reach host services bound to 0.0.0.0 on any port.
  - Allow the narrowest range, or single addresses.
  - `riotbox egress allow` warns when a range spans more than a /16 or allows every port.
  - A wildcard such as `*.corp.example.com:22` likewise opens SSH to every host under it.
  - For restricted management access prefer an `ssh -L` forward on the host (see above), which names the exact target.
- The session has no SSH key (`~/.ssh` is never mounted). A key you put in
  the session is readable by the agent: use a read-only deploy key scoped
  to the repositories it needs.
- A refused host prints the proxy's refusal (`the proxy refused: "HTTP/1.1
  403 Forbidden"`) and `ssh` exits with `Connection closed`.

### Changing a running session

`egress.conf` is read when a session starts. To change a session without
restarting it:

```bash
riotbox egress list                     # running sessions: start, owner, projects, log, strict, permissive, injected keys, allowlist
riotbox egress list --all               # also the stopped sessions whose state is not yet swept (7 days unused), with when each was last active
riotbox egress groups                   # every group, its hosts and where it is defined
riotbox egress allow api.example.com    # allowed now
riotbox egress allow @pypi              # every host of a group
riotbox egress deny api.example.com     # new connections refused; open ones stay up
riotbox egress allow --save x.example   # ...and record it in your egress.conf
riotbox egress strict --enable          # only what egress.conf lists, from now on
riotbox egress strict --disable         # off for this session, whatever egress.conf says
riotbox egress strict --clear           # back to what egress.conf says
riotbox egress permissive --enable      # forward everything, log what would be refused (see Permissive mode)
riotbox egress permissive --deny        # the same, but explicit denies still get 403
riotbox egress log                      # what the proxy allowed, refused or would refuse, by host
riotbox egress reload                   # re-read egress.conf into every running session
```

An `allow` or `deny` lasts until the session ends and wins over the conf
files, so it can re-allow something a conf file removes. Within a session
the latest `allow` or `deny` of a host wins: `allow @pypi` then
`deny pypi.org` leaves `files.pythonhosted.org` allowed and `pypi.org`
refused. A group is kept as its name, so `reload` picks up a changed group.

If you delete a `[group NAME]` the session allowed or denied, every
`reload`, `allow`, `deny` and `strict` for that session fails until you
drop it: `riotbox egress deny --session <name> @NAME` removes the session's
line for it and applies the rest (the error says so; `--save` refuses).

`--save` also writes the entry or `@group` to your `egress.conf`, at the
end of its last `[allow]` section (a new `[allow]` section at the end of a
file that has sections but none of them `[allow]`; a bare last line in a
file without sections), replacing any earlier line for it, so a saved allow undoes a
saved deny in your `egress.conf` (a removal in the system `egress.conf`
still wins).

`strict --save` writes `strict = on` or `strict = off` near the
top of your `egress.conf`, replacing one already there, and
`strict --clear --save` removes it. A session started with
`RIOTBOX_EGRESS_CONF` saves to that file instead, and in it the `(user conf)`
label of `riotbox egress list`'s `strict:` line refers to that file;
`riotbox egress groups` is not per session and lists the groups of your
`egress.conf`.

`strict --enable`, and `strict --clear`
when a conf file is strict, print the warning above when the agent's hosts
are left out. `deny` of a host that a wildcard still matches says which
wildcard. Connections already open are never cut by `allow`, `deny`,
`strict` or `reload`.

With more than one session running, `allow` and `deny` refuse and list
them; name one with `--session <name>`. The launch prints the name:

```text
egress: session riotbox-proj-1a2b3c4d; change what it may reach with: riotbox egress allow --session riotbox-proj-1a2b3c4d <entry>
```

`riotbox egress list` shows it too, with what tells sessions of one project
apart: when each started, the PID of the launch that owns it, and its
project dirs (`unknown` for what was not recorded, such as the projects of
a session an older release started):

```text
riotbox-proj-1a2b3c4d
  started:    2026-10-24 14:03:11 CEST
  owner:      PID 41235
  project:    /home/me/proj
  log:        /home/me/.local/share/riotbox-egress/riotbox-proj-1a2b3c4d/log/access.log
  strict:     off (default)
  permissive: off (default)
  inject:     ANTHROPIC_API_KEY → api.anthropic.com
  allow:      api.anthropic.com
```

`strict:` says whether strict mode is on and where that comes from:
`session`, `user conf`, `system conf` or `default` (`unknown` for a session
an older release started). `permissive:` says the same of
[permissive mode](#permissive-mode). `inject:` names each key the proxy injects and
its host, never its value (see [API keys](#api-keys)). `conf:` names the
session's own `RIOTBOX_EGRESS_CONF` file; a session without one shows
`user conf:`, the `egress.conf` it was launched with (none for a session
an older release started). A project, conf or injection record that cannot
be read shows as `project:    unreadable`, `conf:       unreadable`,
`user conf:  unreadable` or `inject:     unreadable`, with the reason on
stderr.

`riotbox egress list --all` also lists the sessions that have stopped, after
the running ones, until a sweep removes their state, 7 days after last use.
Each shows `stopped:    last active <time>` in place of `started:` and
`owner:`; use its name with `riotbox egress log --session <name>` to read its
log.

`reload` without `--session` reloads every running session.
`reload`, `allow`, `deny`, `strict`, `permissive` and their `--save` use
the `egress.conf` of the `RIOTBOX_CONFIG_DIR` each session was launched
with (or its own `RIOTBOX_EGRESS_CONF` file, when it has one), whichever
one is set where you run them (see [Another config
directory](mounts.md#config-file-security)); a session an older release
started uses the one set where you run them. `riotbox egress groups` lists
the groups of the `egress.conf` set where you run it.

If that `egress.conf` existed when the session was launched, or has since
been applied to it (by `reload`, `allow`, `deny`, `strict`, `permissive`,
or a `--save` that created it), it is required for that session until it is
relaunched. Once deleted, `reload`, `allow`, `deny`,
`strict` and `permissive` fail for that session, as reading it as empty
would silently drop its denials and `strict = on`:

```text
riotbox-core: egress: the session's user egress conf <path> was removed; restore it (an empty file allows nothing extra) or relaunch the session
```

`reload` puts the session's name before the message, and without
`--session` still reloads the other sessions. An
`egress.conf` the session has never found stays optional.
`riotbox egress --help` has the details; a command with wrong arguments
prints an `ERROR:` line saying what is wrong, usually followed by the
usage, and exits 2.

### Finding what was blocked

Each request is logged as a line of JSON in
`${XDG_DATA_HOME:-~/.local/share}/riotbox-egress/<session>/log/access.log`.
When a session ends, RiotBox removes its proxy and prints
`egress: N denied request(s), see <log>` if anything was refused. A later
egress launch deletes a session's logs once they have gone 7 days unused.
`riotbox egress log` reads the log for you (see
[Permissive mode](#permissive-mode)).

If RiotBox itself is killed, its proxy is left behind until the next
egress launch removes it; that cleanup never touches a session that is
still running. Pressing Ctrl-C while the proxy is being removed does not
interrupt the removal.

A refused request's `403` carries an `x-riotbox-egress: denied <host[:port]>`
header and a short text body. For HTTPS it names the session and the
`riotbox egress allow` command to run, and asks the agent to stop and ask
you; for plain HTTP it says to use HTTPS, or how to allow `http://<host>`.

The host in that text is whatever the agent asked for: check it
before you allow it.

Most clients drop the body for HTTPS (curl prints only
`CONNECT tunnel failed, response 403`), so the agent's system prompt
(Claude, opencode and Pi) also says that such a failure is the allowlist,
not the network, and to ask you to allow the host instead of looking for a
way around it.

### Permissive mode

To find out what a task needs before you write its allowlist, run it in
permissive mode: the proxy forwards every request the allowlist would
refuse, and logs it as `would-deny`.

> **Permissive mode does not stop exfiltration.** Everything the agent asks
> for is forwarded: any internet host, your LAN, and your host's own network
> addresses (`host.docker.internal`, for instance). Only host loopback stays
> enforced: a `host.containers.internal` port the allowlist does not name is
> still refused with `403`. Use it only for a task you would run without
> `RIOTBOX_EGRESS` at all.

Three ways to turn it on, the first that is set wins:

1. The session itself: `RIOTBOX_EGRESS_PERMISSIVE` at launch, or
   `riotbox egress permissive` while it runs.

   ```bash
   RIOTBOX_EGRESS=1 RIOTBOX_EGRESS_PERMISSIVE=1 riotbox run "<task>"
   riotbox egress permissive --enable      # live: forward and log, from now on
   riotbox egress permissive --deny        # live: the same, but explicit denies still get 403
   riotbox egress permissive --disable     # live: enforce the allowlist again
   riotbox egress permissive --clear       # back to what egress.conf says
   ```

   `RIOTBOX_EGRESS_PERMISSIVE` must be unset, empty, `1`, `0` or `deny`;
   `0` enforces the allowlist whatever `egress.conf` says, `deny` is
   [deny mode](#keeping-explicit-denies-permissive--deny), and any other
   value stops the launch. A live `--enable` lasts until the session ends; the
   next launch does not inherit it.
2. `permissive = on`, `permissive = deny` or `permissive = off` before the first section of your
   `egress.conf` (or of the session's own, `RIOTBOX_EGRESS_CONF`). There is
   no bare `permissive`. `riotbox egress permissive --save` writes it there,
   and `--clear --save` removes it.
3. The same line in `/etc/riotbox/egress.conf`.

With none of them, permissive mode is off. Turning it on or off changes
only new requests: connections already open stay open. Whenever a session
is left permissive (at launch, and after `permissive`, `strict` or
`reload`), RiotBox warns:

```text
WARNING: egress is permissive: the proxy forwards every internet request and only logs what the allowlist would deny; it does not stop exfiltration
```

In deny mode it reads `forwards every internet request except explicit
denies, and only logs…`.

Permissive and strict mode are independent: with both on, `would-deny`
shows what strict mode would block. A provider host the allowlist does not
cover gets no injected key (see [API keys](#api-keys)): its connection is
forwarded as `would-deny` and the agent sends the placeholder. The agent is
not told that the session is permissive.

`riotbox egress log` sums up a session's requests by verdict and host,
what was or would be refused first:

```text
VERDICT     COUNT  METHODS  LAST-SEEN                 AUTHORITY
would-deny  2      CONNECT  2026-12-11T10:01:02.000Z  registry.example.org:443
would-deny  1      GET      2026-12-11T10:00:02.000Z  mirror.example.org
deny        1      CONNECT  2026-12-11T10:00:03.000Z  host.containers.internal:5432
allow       2      CONNECT  2026-12-11T10:02:00.000Z  api.anthropic.com:443
```

- `allow`: an allowlist entry let it through; `deny`: refused with `403`;
  `would-deny`: not allowed, forwarded because the session is permissive;
  `-`: refused before routing (a malformed request).
- `--would-deny` keeps only the `would-deny` and `deny` rows.
- `--follow` prints one line per new request
  (`TIME VERDICT METHOD AUTHORITY STATUS`) until you stop it or the session
  ends.
- `--session NAME` picks a session, and also reads a stopped one's log
  while it is kept (7 days unused).

When a permissive session ends, its teardown says how many requests would
have been refused:

```text
egress: 3 request(s) would have been denied; see riotbox egress log --session riotbox-proj-1a2b3c4d
```

Turn what you see into `egress.conf` lines (or `riotbox egress allow
--save`), then run the task again without permissive mode. Check each host
before you allow it: the agent chose it.

#### Keeping explicit denies: permissive = deny

`deny` is permissive mode that still refuses what you explicitly denied:
a removal (`-entry`, `-@group`) in either `egress.conf` that leaves the
entry off the allowlist, and every `riotbox egress deny` of the session.
There is no new syntax. Each request gets the first of:

1. the allowlist allows it: forwarded, `allow`;
2. an explicit deny covers it: refused with `403`, `deny`;
3. anything else: forwarded, `would-deny`.

So an allow always beats a deny (a live `riotbox egress allow` of a denied
host lets it through), and a deny beats the forwarding. For example, to
learn what a task needs while keeping one host out:

```ini
permissive = deny
-www.wikipedia.org
```

or, for one launch, `-www.wikipedia.org` in `egress.conf` and
`RIOTBOX_EGRESS=1 RIOTBOX_EGRESS_PERMISSIVE=deny riotbox run "<task>"`.
`riotbox egress list` shows `permissive: deny (<source>)`.

A deny matches an entry as the allowlist does, so `-bad.example` refuses
only HTTPS tunnels to `bad.example:443`: plain `http://bad.example` and
`bad.example:8443` are still forwarded, as `would-deny`, unless you remove
them too (`-http://bad.example`, `-bad.example:8443`, or
`-bad.example:*` for tunnels on every port). Other spellings of a denied entry
that an upstream may still accept are refused too: a trailing dot
(`bad.example.:443`), a port with leading zeros (`bad.example:0443`), and,
under a denied `*.domain`, labels with any characters (`a_b.domain`).

A denied IP entry (`-10.1.0.0/24`, `riotbox egress deny 10.1.0.5`) also
refuses leading zeros, a trailing dot and a zero-padded port, but not hex or
integer spellings of the address (`0x0a010005`). It refuses tunnels only:
plain HTTP to a denied IP is forwarded, as `would-deny`.

> **Deny mode is a convenience, not a boundary.** It matches names, not
> servers: another name for the same server (a CNAME, a CDN name) or its
> IP address is forwarded like any other unlisted host. To keep the agent
> away from a server, enforce the allowlist.

### API keys

In egress mode an API key RiotBox knows does not enter the container. Export the
key on the host, and have it forwarded as in any session: name an agent that
reads it in [`RIOTBOX_HOST_CONFIG`](mounts.md#host-agent-config-opt-in), or list
the variable in `RIOTBOX_PASSTHROUGH_EXTRA_VARS`. A key that is not forwarded is
not injected either. The agent sees the placeholder `riotbox-egress-placeholder`
in its variable, and the session's proxy puts the real key on each request to
that provider's API host, replacing whatever the agent sent:

| Variable | Host |
|---|---|
| `ANTHROPIC_API_KEY` | `api.anthropic.com` |
| `OPENAI_API_KEY` | `api.openai.com` |
| `OPENROUTER_API_KEY` | `openrouter.ai` |
| `GEMINI_API_KEY` | `generativelanguage.googleapis.com` |
| `GROQ_API_KEY` | `api.groq.com` |
| `MISTRAL_API_KEY` | `api.mistral.ai` |
| `DEEPSEEK_API_KEY` | `api.deepseek.com` |
| `XAI_API_KEY` | `api.x.ai` |

The agent can still *use* a key through the proxy (and spend its quota), but
it cannot read it or copy it out. A host must still be allowed: denying it
refuses it, key or not. `riotbox egress list` names each injected variable
and its host.

To do this the proxy terminates TLS for those hosts, and only those, with
certificates from a CA made for the session: valid for 30 days, able to
vouch for nothing but those hosts, and whose private key is never written
anywhere. The CA's certificate is at `/run/riotbox-egress/ca.crt` in the
session. `NODE_EXTRA_CA_CERTS` makes Claude Code, opencode and Pi trust
it, and `SSL_CERT_FILE`, `CURL_CA_BUNDLE` and `REQUESTS_CA_BUNDLE` point
curl and Python, headroom included, at the image's CA bundle plus the
session CA. git is
not pointed at it; it does not need it. Every other host stays a tunnel the
proxy cannot read.

A key still enters the container, and the launch names it, when no row
above, and no `[inject]` row, knows it (any other forwarded variable
whose name ends in `KEY`, `TOKEN`, `SECRET` or `PASSWORD`), when its
base URL (`ANTHROPIC_BASE_URL`, `OPENAI_BASE_URL`) is set to anything but `https://<the provider's host>`,
or when it is not visible ASCII:

```text
egress: these keys still enter the container: ANTHROPIC_AUTH_TOKEN (not injectable: not in the provider table)
```

That line covers the variables RiotBox forwards. One you add yourself
with a bare `-e NAME` in `RIOTBOX_EXTRA_ARGS` also enters the container, but
is not named.

#### Adding a provider

For a provider the table above does not know, add a row to an `[inject]`
section of `~/.config/riotbox/egress.conf` (or `/etc/riotbox/egress.conf`),
and forward the variable as usual:

```ini
[inject]
# VARIABLE        host                      header         [prefix=WORD] [base-url=VARIABLE]
NVIDIA_API_KEY    integrate.api.nvidia.com  authorization  prefix=Bearer  base-url=NVIDIA_BASE_URL
```

```bash
# ~/.config/riotbox/config
RIOTBOX_PASSTHROUGH_EXTRA_VARS="NVIDIA_API_KEY"
```

Both edits are needed: the row says where the proxy sends the key, and the
passthrough list decides what the launch reads from your environment.

- `prefix=Bearer` sends `Bearer <key>` (one space is added). With no
  prefix, the header holds the key alone.
- `base-url=VARIABLE` names the variable that points the agent elsewhere.
  When it is set to anything but `https://<host>`, the key passes through
  instead, as for `OPENAI_BASE_URL`.
- The row's host is allowed, even in strict mode. A `-host` removal of it
  in either `egress.conf` stops the launch and every `riotbox egress`
  command until you remove it. `riotbox egress deny --save-to` refuses to
  save one; a live `riotbox egress deny` (no `--save-to`) blocks the host
  for that session only.
- A row with the same variable as a built-in row, or as a row in
  `/etc/riotbox/egress.conf`, replaces it. Two rows for one host are an
  error. A row replacing `ANTHROPIC_API_KEY` turns off the
  `RIOTBOX_HEADROOM=1` loopback exception below, so with headroom that key
  then passes through.
- Rows are read when a session starts. `riotbox egress reload` updates the
  allowlist only.

A row cannot express a key in the query string, a signed request (AWS
SigV4, Bedrock) or an OAuth token (Vertex), and can remove a built-in
row only by replacing it.

With `RIOTBOX_HEADROOM=1`, an `ANTHROPIC_BASE_URL` on `localhost` or a
loopback address does not count as elsewhere: headroom replaces it in the
session and sends requests on to Anthropic through the proxy. A base URL set
in an agent's own config file, or with `-e` in `RIOTBOX_EXTRA_ARGS` (not in
the environment RiotBox forwards), is not seen at launch: the key is still
injected for the provider's host, and the agent sends the placeholder to the
other URL and fails to authenticate there.
OAuth logins (Claude Code's `/login`, opencode's and Pi's `auth.json`) are
not injected: those a session has still live in the container.

Keys are read once, when the session starts: `riotbox egress reload` does
not re-read them, so to rotate a key, start a new session. The session's
certificates expire after 30 days, so a session running longer loses its
provider APIs until it is restarted. Claude Code asks once, in an
interactive session, whether to use the API key it finds in its
environment: that is the placeholder; approve it.

The keys are kept, for the proxy alone, in
`<runtime>/riotbox-egress/<session>/secrets/` (mode 0700, files 0600), where
`<runtime>` is `$XDG_RUNTIME_DIR`, or else `/run/user/<uid>`: whichever is
first a directory you own, mode 0700, on tmpfs.

So they are kept on tmpfs and are written to persistent disk only if the
system swaps them out (use encrypted swap). The egress launch refuses any agent
mount of that directory or of one holding it, so a broad project such as
`riotbox ~` cannot expose them.

It is deleted when the session ends; if RiotBox is killed, the next egress launch deletes
it once the session has been idle for an hour, and tmpfs empties at logout
or reboot anyway. The proxy runs with core dumps off, so a crash does not
write them out either.

A login session provides that directory. Without one (for example under
`su`, `sudo -i` or a cron job), a launch with a key to inject stops before
creating anything:

```text
riotbox-core: egress: credential injection needs a private tmpfs runtime dir ($XDG_RUNTIME_DIR or /run/user/<uid>) so keys never reach disk; none found — unset the keys to run without injection, or start the session from a login session (…why each was refused…)
```

With no key to inject, egress mode needs no runtime directory.

The launcher itself keeps the real keys in its environment for the session:
it is a host process, and the agent cannot see it (see the `--pid` refusal
above).

### Known limits

- Tools that ignore `HTTPS_PROXY` get no network at all.
- The session has no DNS: only the proxy's name resolves inside it,
  so `nslookup`, `dig` and anything else that resolves a name itself fail.
  The proxy resolves the hosts it allows. Containers that nested podman
  (`RIOTBOX_NESTED=1`) starts inherit no working resolver either: they can
  use the proxy, but cannot resolve names themselves.
- `sudo dnf install` works once `@centos` is allowed (the template has it,
  commented out; see [Package managers in a session](#package-managers-in-a-session)):
  the image's sudoers keeps the proxy variables across `sudo`. An image
  built before this release has neither that nor the OS rewrite, so dnf
  keeps its stock mirrors, which the proxy refuses, and nothing warns:
  rebuild it.
- dnf in a session no longer checks repository metadata against its mirror
  list's checksum; packages are still GPG-checked, and fetched over TLS from
  the distro's own mirror.
- Git over SSH works only in an egress session, through the proxy (see
  [Git and SSH through the proxy](#git-and-ssh-through-the-proxy)); elsewhere
  use HTTPS remotes.
- Nested podman (`RIOTBOX_NESTED=1`) needs `@containers` (or your
  registries) allowed; the template has it, commented out.
- An allowed name can resolve to a private or loopback address; the proxy
  checks names, not addresses. The agent can then reach whatever the proxy's
  network can: your LAN, the host itself, link-local metadata addresses.
  Keep wildcards narrow.
- The proxy looks inside HTTPS only for the injected keys' hosts, so data can
  still be sent to any allowed host.
- Credentials other than the injected API keys (see [API keys](#api-keys))
  still enter the agent container as they do without egress mode.
- When the proxy injects keys, a CA of your own forwarded through
  `NODE_EXTRA_CA_CERTS`, `SSL_CERT_FILE`, `CURL_CA_BUNDLE` or
  `REQUESTS_CA_BUNDLE` (a corporate or TLS-inspection CA) is replaced by the
  session's, so it is not trusted: networks that inspect TLS are not
  supported in that mode. Without injected keys those variables reach the
  session unchanged.
- A project that holds the egress state root
  (`${XDG_DATA_HOME:-~/.local/share}/riotbox-egress`, for example
  `riotbox ~`) gets an empty mask over that root (see
  [Egress proxy](#egress-proxy)), so the agent cannot rewrite a session's
  allowlist through it. The injected keys are not under that root in any
  case: they are on the runtime tmpfs.
- `RIOTBOX_EXTRA_ARGS` is your own configuration and is trusted. The checks
  above catch mistakes; they are not a sandbox for it. Two gaps are known: a
  mounted directory that happens to contain a Unix socket elsewhere than
  your runtime directory, and a named volume you created earlier with a bind
  option.

How it works: [docs/dev/egress.md](../dev/egress.md).
