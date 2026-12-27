// Command riotbox-core is the compiled half of RiotBox's host-side core. The
// bash CLI calls it as a subprocess, one verb per call; see
// docs/dev/riotbox-core.md for the contract.
package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"slices"
	"strings"

	"github.com/trevor-vaughan/claude-riotbox/internal/display"
	"github.com/trevor-vaughan/claude-riotbox/internal/engine"
	"github.com/trevor-vaughan/claude-riotbox/internal/migrate"
	"github.com/trevor-vaughan/claude-riotbox/internal/records"
	"github.com/trevor-vaughan/claude-riotbox/internal/sessionkey"
)

// version is set at build time with -ldflags "-X main.version=<VERSION>".
var version = "dev"

const usage = `usage: riotbox-core <verb> [--option <value>]... [--] [arg]...

Each option takes the next argument as its value, whatever it starts with. Options in [brackets] may be left out.
Positional arguments follow the options; put -- before them when the first
may start with a dash.

verbs:
  version                print the build version
  session-key <dir>...   print the session key of a resolved project set
  set-identity <dir>...  print a set's first_seg, n_more and hash, one per line
  recorded-projects <state-dir>
                         print the launch's project record; exit 1 if none
  session-projects <session-dir>
                         print the session's .projects list; exit 1 if none
  is-session <session-dir> <state-dir>
                         exit 0 if the dir is a RiotBox session, 1 if not
  same-project-set <list> <list>
                         exit 0 if two newline-separated path lists name
                         the same set, 1 if not
  overlay-scan --lib-dir <dir> --engine <engine> <overlay-dir> <project-dir>
                         print the overlay's holders and the project's
                         sharers as NUL-terminated records; exit 1 if the
                         engine cannot answer
  migrate-state --lib-dir <dir> <session-dir> <state-dir>
                         move the state an older RiotBox left in the session
                         dir to the state dir, once per pair; exit 1 on failure
  migrate-failed --lib-dir <dir> --engine <engine> <session-dir> <state-dir>
                         retry the pairs recorded as failed (session-migrate);
                         exit 1 if any is still stranded or a step failed
  migrate-all --lib-dir <dir> <data-dir> <state-root>
                         under the state root's lock, migrate-state every
                         session under the data dir; exit 1 if one fails
  headroom-notice --lib-dir <dir> <project-dir> <state-dir>
                         once per session, tell about headroom memory an older
                         RiotBox left; exit 1 if the check cannot be recorded
  migrate-key --lib-dir <dir> --engine <engine> --data-dir <dir>
              --state-root <dir> [--legacy-key <key>]... <dir>...
                         move the set's session from an old key to its own;
                         exit 1 if a move or the running check fails
  session-busy --engine <engine> --lib-dir <dir> <session-dir> <state-dir>
                         exit 0 if no live container can write the session,
                         1 if one can, 3 if it could not tell (the engine did
                         not answer or the session could not be resolved);
                         says why on stderr
  egress-up --engine <engine> --state-root <dir> --system-conf <file>
            --user-conf <file> --image <ref> --session-key <key>
            --owner-pid <pid> [--os-dir <dir>] [--own-conf <file>]
            [--permissive on|off|deny] [--project <dir>]... <name>
                         start the session's egress proxy, reading the
                         agent's hosts on stdin, then optionally a NUL and
                         the agent's variables as NUL-terminated NAME=VALUE
                         records (1 MiB in all), whose provider keys the
                         proxy injects, keeping them in
                         $XDG_RUNTIME_DIR/riotbox-egress (else
                         /run/user/<uid>/riotbox-egress), which must be a
                         private tmpfs when there are any; record the
                         project dirs for egress-list; print the agent's
                         engine flags, one per line; exit 1 on
                         failure; --user-conf (absolute) is recorded and
                         replaces the --user-conf of every later verb for
                         this session; --own-conf (absolute, must exist)
                         replaces both, now and in every later verb;
                         --permissive sets the session's permissive
                         setting (the session overlay); without it the
                         conf files decide
  egress-down --engine <engine> --state-root <dir> <name>
                         remove the session's egress proxy, networks and
                         secrets and report denied requests; exit 1 if a
                         step failed
  egress-sweep --engine <engine> --state-root <dir>
                         remove egress sessions whose launch is gone, their
                         secrets after an hour unused, and state dirs
                         unused for 7 days
  egress-list --engine <engine> --state-root <dir> [--all]
                         print each running egress session's start, owner
                         PID, projects, log, own conf (else the user
                         conf it was launched with), strict setting,
                         permissive setting, injected keys
                         and allowlist; --all adds the stopped sessions
                         whose state dir is not yet swept, with when each
                         was last active
  egress-allow --engine <engine> --state-root <dir> --system-conf <file>
               --user-conf <file> [--session <name>] [--save-to <file>]
               <entry | @group>
  egress-deny  (same options)
                         allow or deny an entry or a group in a running
                         session, live; --save-to (the --system-conf or
                         --user-conf file) also records it there,
                         replacing any line for it; --user-conf means the
                         session's own conf (--own-conf) when it has one,
                         else the --user-conf it was started with
  egress-strict --engine <engine> --state-root <dir> --system-conf <file>
                --user-conf <file> [--session <name>] [--save-to <file>]
                <on | off | clear>
                         set or clear a running session's strict setting,
                         live; --save-to (the --system-conf or --user-conf
                         file) also sets or removes it there; --user-conf
                         means the session's user conf, as for egress-allow
  egress-permissive --engine <engine> --state-root <dir> --system-conf <file>
                    --user-conf <file> [--session <name>] [--save-to <file>]
                    <on | off | deny | clear>
                         set or clear a running session's permissive
                         setting, live: on forwards what the allowlist
                         does not allow and logs it as would-deny; deny
                         does too, except what an explicit deny refuses;
                         --save-to as for egress-strict
  egress-groups --engine <engine> --state-root <dir> --system-conf <file>
                --user-conf <file>
                         print every group, where it is defined and its
                         hosts; @agent once per running session
  egress-reload --engine <engine> --state-root <dir> --system-conf <file>
                --user-conf <file> [--session <name>]
                         re-read the conf files into the named session, or
                         every running one
  egress-log --engine <engine> --state-root <dir> [--session <name>]
             [--would-deny] [--follow]
                         summarise a session's access log by verdict and
                         authority (allow, would-deny, deny); --follow
                         prints each new request until the session ends;
                         --would-deny keeps only refused and would-be
                         refused requests; --session also reads a stopped
                         session's log
  trace-list --state-root <dir>
                         list the sessions that have an exec trace log
                         (RIOTBOX_EXEC_TRACE), newest first
  trace-log --state-root <dir> [--session <name>] [--execs] [--follow]
                         print a session's trace log; --execs prints one
                         line per execve; --follow keeps printing until
                         interrupted; without --session, the session
                         written last; raw output has control
                         and other non-printable characters escaped
                         (\xNN, \uNNNN)
  trace-sweep --state-root <dir>
                         remove trace sessions unused for 7 days
  hostlink-relay --socket <path> --ports <file> --target <ip>
                         serve the egress hostlink relay on a Unix socket:
                         tunnel CONNECTs to host.containers.internal:<port>
                         to <ip>:<port> for each port the file lists
  hostlink-listen --ports <file> --proxy http://<host>:<port>
                         listen on 127.0.0.1 for each port the file lists
                         and tunnel each connection through the proxy
  connect-tunnel --proxy http://<host>:<port> <host> <port>
                         ssh ProxyCommand: tunnel stdin and stdout through
                         the proxy as a CONNECT to <host>:<port>
  pi-auth-seed --copy-root <dir> <pi-agent-dir>
                         prepare the copies of Pi's sign-in files that
                         sessions mount; print the name and path of each
  pi-auth-back --copy-root <dir> <pi-agent-dir>
                         copy the refresh tokens a session renewed, and
                         nothing else, back to the host's files; exit 1
                         when one could not be
  hub --engine <engine> --state-root <dir> --data-dir <dir> --listen <addr:port>
                         serve the page that lists running riotbox anywhere
                         sessions; prints its link, runs until killed
  hub-link --data-dir <dir> --listen <addr:port>
                         print the hub's link, creating its token if missing
  hub-new-token --data-dir <dir> --listen <addr:port>
                         replace the hub's token and print the new link; a
                         running hub takes it from its next request
`

// unbounded is a verb's maxArgs when it takes any number of positionals.
const unbounded = -1

// verb is one entry of the dispatch table: the options it takes, how many
// positionals, and what it runs once parseArgs has checked both.
type verb struct {
	options  []string // each must be given exactly once
	optional []string // each may be given at most once
	repeated []string // each may be given any number of times
	flags    []string // each may be given at most once, with no value
	minArgs  int
	maxArgs  int // or unbounded
	run      func(a parsedArgs, stdout, stderr io.Writer) int
}

// parsedArgs is a verb's command line once parseArgs has checked it.
type parsedArgs struct {
	opts  map[string]string   // the value of each of verb.options and of each verb.optional given
	multi map[string][]string // the values of each of verb.repeated, in order
	flags map[string]bool     // each of verb.flags given
	args  []string            // the positionals
}

var verbs = map[string]verb{
	"version": {run: func(_ parsedArgs, stdout, stderr io.Writer) int {
		_, err := fmt.Fprintln(stdout, version)
		return written(err, stderr)
	}},
	"session-key": {minArgs: 1, maxArgs: unbounded, run: func(a parsedArgs, stdout, stderr io.Writer) int {
		_, err := fmt.Fprintln(stdout, sessionkey.Key(a.args))
		return written(err, stderr)
	}},
	"set-identity": {minArgs: 1, maxArgs: unbounded, run: func(a parsedArgs, stdout, stderr io.Writer) int {
		first, nMore, hash := sessionkey.Identity(a.args)
		_, err := fmt.Fprintf(stdout, "%s\n%d\n%s\n", first, nMore, hash)
		return written(err, stderr)
	}},
	"recorded-projects": {minArgs: 1, maxArgs: 1, run: func(a parsedArgs, stdout, stderr io.Writer) int {
		lines, err := records.Recorded(a.args[0])
		if err != nil {
			_, _ = fmt.Fprintf(stderr, "riotbox-core: %v\n", err)
			return 1
		}
		return printLines(lines, stdout, stderr)
	}},
	"session-projects": {minArgs: 1, maxArgs: 1, run: func(a parsedArgs, stdout, stderr io.Writer) int {
		// The bash ran dd with 2>/dev/null: a .projects the container made
		// unreadable is reported only as "no list".
		lines, _ := records.SessionProjects(a.args[0])
		return printLines(lines, stdout, stderr)
	}},
	"is-session": {minArgs: 2, maxArgs: 2, run: func(a parsedArgs, _, _ io.Writer) int {
		return exitCode(records.IsSession(a.args[0], a.args[1]))
	}},
	"same-project-set": {minArgs: 2, maxArgs: 2, run: func(a parsedArgs, _, _ io.Writer) int {
		return exitCode(records.SameSet(a.args[0], a.args[1]))
	}},
	"overlay-scan": {options: []string{"--lib-dir", "--engine"}, minArgs: 2, maxArgs: 2, run: overlayScan},
	"migrate-state": {options: []string{"--lib-dir"}, minArgs: 2, maxArgs: 2, run: func(a parsedArgs, _, stderr io.Writer) int {
		return failed(migrate.SessionState(stderr, a.opts["--lib-dir"], a.args[0], a.args[1]))
	}},
	"migrate-failed": {options: []string{"--lib-dir", "--engine"}, minArgs: 2, maxArgs: 2, run: func(a parsedArgs, stdout, stderr io.Writer) int {
		return failed(migrate.FailedState(stdout, stderr, a.opts["--engine"], a.opts["--lib-dir"], a.args[0], a.args[1]))
	}},
	"migrate-all": {options: []string{"--lib-dir"}, minArgs: 2, maxArgs: 2, run: func(a parsedArgs, _, stderr io.Writer) int {
		return failed(migrate.AllSessions(stderr, a.opts["--lib-dir"], a.args[0], a.args[1]))
	}},
	"headroom-notice": {options: []string{"--lib-dir"}, minArgs: 2, maxArgs: 2, run: func(a parsedArgs, _, stderr io.Writer) int {
		return failed(migrate.HeadroomNotice(stderr, a.opts["--lib-dir"], a.args[0], a.args[1]))
	}},
	"migrate-key": {
		options:  []string{"--lib-dir", "--engine", "--data-dir", "--state-root"},
		repeated: []string{"--legacy-key"},
		minArgs:  1, maxArgs: unbounded,
		run: migrateKey,
	},
	"session-busy": {options: []string{"--engine", "--lib-dir"}, minArgs: 2, maxArgs: 2, run: sessionBusy},
	"egress-up": {
		options:  []string{"--engine", "--state-root", "--system-conf", "--user-conf", "--image", "--session-key", "--owner-pid"},
		optional: []string{"--os-dir", "--own-conf", "--permissive"},
		repeated: []string{"--project"},
		minArgs:  1, maxArgs: 1,
		run: egressUp,
	},
	"egress-down":       {options: []string{"--engine", "--state-root"}, minArgs: 1, maxArgs: 1, run: egressDown},
	"egress-sweep":      {options: []string{"--engine", "--state-root"}, run: egressSweep},
	"egress-list":       {options: []string{"--engine", "--state-root"}, flags: []string{"--all"}, run: egressList},
	"egress-allow":      {options: egressConfOptions, optional: []string{"--session", "--save-to"}, minArgs: 1, maxArgs: 1, run: egressEdit("egress-allow", false)},
	"egress-deny":       {options: egressConfOptions, optional: []string{"--session", "--save-to"}, minArgs: 1, maxArgs: 1, run: egressEdit("egress-deny", true)},
	"egress-strict":     {options: egressConfOptions, optional: []string{"--session", "--save-to"}, minArgs: 1, maxArgs: 1, run: egressStrict},
	"egress-permissive": {options: egressConfOptions, optional: []string{"--session", "--save-to"}, minArgs: 1, maxArgs: 1, run: egressPermissive},
	"egress-groups":     {options: egressConfOptions, optional: []string{"--os-dir"}, run: egressGroups},
	"egress-reload":     {options: egressConfOptions, optional: []string{"--session"}, run: egressReload},
	"egress-log":        {options: []string{"--engine", "--state-root"}, optional: []string{"--session"}, flags: []string{"--would-deny", "--follow"}, run: egressLog},
	"trace-list":        {options: []string{"--state-root"}, run: traceList},
	"trace-log":         {options: []string{"--state-root"}, optional: []string{"--session"}, flags: []string{"--execs", "--follow"}, run: traceLog},
	"trace-sweep":       {options: []string{"--state-root"}, run: traceSweep},
	"hostlink-relay":    {options: []string{"--socket", "--ports", "--target"}, run: hostlinkRelay},
	"hostlink-listen":   {options: []string{"--ports", "--proxy"}, run: hostlinkListen},
	"connect-tunnel":    {options: []string{"--proxy"}, minArgs: 2, maxArgs: 2, run: connectTunnel},
	"pi-auth-seed":      {options: []string{"--copy-root"}, minArgs: 1, maxArgs: 1, run: piAuthSeed},
	"pi-auth-back":      {options: []string{"--copy-root"}, minArgs: 1, maxArgs: 1, run: piAuthBack},
	"hub":               {options: []string{"--engine", "--state-root", "--data-dir", "--listen"}, run: hubServe},
	"hub-link":          {options: []string{"--data-dir", "--listen"}, run: hubLink},
	"hub-new-token":     {options: []string{"--data-dir", "--listen"}, run: hubNewToken},
}

func main() {
	os.Exit(run(os.Args[1:], os.Stdout, os.Stderr))
}

// run dispatches one verb and returns the exit code: 0 on success, 1 on
// failure (including a failed write to stdout, e.g. ENOSPC), 2 on bad usage.
// The list verbs also exit 1 when there is no list, as their bash functions
// return 1.
func run(args []string, stdout, stderr io.Writer) int {
	if len(args) == 0 {
		return badUsage(stderr)
	}
	v, ok := verbs[args[0]]
	if !ok {
		return badUsage(stderr)
	}
	parsed, ok := parseArgs(v, args[1:])
	if !ok {
		return badUsage(stderr)
	}
	return v.run(parsed, stdout, stderr)
}

// parseArgs is the one argument parser every verb shares. Options and flags
// come first; each option takes the next argument as its value verbatim, so
// a value that starts with a dash is never read as an option, and a flag
// takes none. The positionals start at the first argument that does not
// start with a dash, or after a "--", which lets a positional start with a
// dash. It reports false for an unknown option, an option the verb does not
// take, one of v.options, v.optional or v.flags repeated, one of v.options
// missing, an option without a value, or a positional count outside v's
// bounds. A flag given a value ("--flag=value") is an unknown option.
func parseArgs(v verb, args []string) (parsedArgs, bool) {
	p := parsedArgs{opts: map[string]string{}, multi: map[string][]string{}, flags: map[string]bool{}}
	for len(args) > 0 && strings.HasPrefix(args[0], "-") {
		name := args[0]
		if name == "--" {
			args = args[1:]
			break
		}
		if slices.Contains(v.flags, name) {
			if p.flags[name] {
				return parsedArgs{}, false
			}
			p.flags[name] = true
			args = args[1:]
			continue
		}
		if len(args) < 2 {
			return parsedArgs{}, false
		}
		value := args[1]
		args = args[2:]
		switch {
		case slices.Contains(v.repeated, name):
			p.multi[name] = append(p.multi[name], value)
		case slices.Contains(v.options, name) || slices.Contains(v.optional, name):
			if _, seen := p.opts[name]; seen {
				return parsedArgs{}, false
			}
			p.opts[name] = value
		default:
			return parsedArgs{}, false
		}
	}
	required := 0
	for _, name := range v.options {
		if _, ok := p.opts[name]; ok {
			required++
		}
	}
	if required != len(v.options) || len(args) < v.minArgs || (v.maxArgs != unbounded && len(args) > v.maxArgs) {
		return parsedArgs{}, false
	}
	p.args = args
	return p, true
}

// written maps the error of writing a verb's output to its exit code,
// saying why on stderr when the write failed.
func written(err error, stderr io.Writer) int {
	if err != nil {
		_, _ = fmt.Fprintf(stderr, "riotbox-core: writing output: %v\n", err)
		return 1
	}
	return 0
}

// printLines writes each line and a newline, and returns 1 when there are
// none or the write fails, 0 otherwise.
func printLines(lines []string, stdout, stderr io.Writer) int {
	if len(lines) == 0 {
		return 1
	}
	for _, line := range lines {
		if _, err := fmt.Fprintln(stdout, line); err != nil {
			return written(err, stderr)
		}
	}
	return 0
}

// overlayScan prints engine.OverlayUsers as records of two NUL-terminated
// fields: "holder" and a container's label, or "sharer" and "<label>
// <source>". It prints nothing and returns 1 when the engine cannot answer.
func overlayScan(a parsedArgs, stdout, stderr io.Writer) int {
	holders, sharers, err := engine.OverlayUsers(a.opts["--engine"], a.opts["--lib-dir"], a.args[0], a.args[1], stderr)
	if err != nil {
		return 1
	}
	var out []byte
	for _, h := range holders {
		out = append(out, "holder\x00"+h+"\x00"...)
	}
	for _, s := range sharers {
		out = append(out, "sharer\x00"+s+"\x00"...)
	}
	_, err = stdout.Write(out)
	return written(err, stderr)
}

// migrateKey checks migrate-key's legacy keys and runs migrate.SessionKey.
func migrateKey(a parsedArgs, _, stderr io.Writer) int {
	legacyKeys := a.multi["--legacy-key"]
	for _, key := range legacyKeys {
		// A key names one entry under the data dir and the state root;
		// anything else would point at either root itself or outside it.
		// The same rule as valid_session_key in
		// scripts/lib/session-state.sh; change both together.
		if key == "" || key == "." || key == ".." || strings.Contains(key, "/") {
			_, _ = fmt.Fprintf(stderr, "riotbox-core: migrate-key: --legacy-key %s is not a session key: it must be one path component, not empty, . or ..\n", display.Quote(key))
			return badUsage(stderr)
		}
	}
	return failed(migrate.SessionKey(stderr, a.opts["--engine"], a.opts["--lib-dir"], a.opts["--data-dir"], a.opts["--state-root"], legacyKeys, a.args))
}

// exitCode maps a yes/no answer to exit 0 or 1.
func exitCode(yes bool) int {
	if yes {
		return 0
	}
	return 1
}

// failed maps the result of a verb that has already said why it failed.
func failed(err error) int {
	if err != nil {
		return 1
	}
	return 0
}

func badUsage(stderr io.Writer) int {
	_, _ = fmt.Fprint(stderr, usage)
	return 2
}

// exitNoAnswer is session-busy's exit code when it could not tell: the engine
// did not answer or the session could not be resolved. The caller can tell
// that from a running container (exit 1).
const exitNoAnswer = 3

// sessionBusy asks engine.RefuseIfRunning whether a live container can write
// the session, for riotbox session-reset.
func sessionBusy(a parsedArgs, _, stderr io.Writer) int {
	err := engine.RefuseIfRunning(stderr, a.opts["--engine"], a.opts["--lib-dir"], a.args[0], a.args[1], "riotbox session-reset", "run riotbox session-reset again")
	switch {
	case err == nil:
		return 0
	case errors.Is(err, engine.ErrRunning):
		return 1
	default:
		return exitNoAnswer // ErrNoAnswer, a path that cannot be resolved, anything new
	}
}
