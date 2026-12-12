package main

import (
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"slices"
	"strings"
	"text/tabwriter"
	"time"

	"github.com/trevor-vaughan/claude-riotbox/internal/display"
	"github.com/trevor-vaughan/claude-riotbox/internal/egress/envoyconfig"
	"github.com/trevor-vaughan/claude-riotbox/internal/egress/pod"
	"github.com/trevor-vaughan/claude-riotbox/internal/egress/state"
)

// logPollInterval is how often egress-log --follow reads the log and
// checks that the session still runs.
var logPollInterval = time.Second

// egressLog prints a session's access log by verdict: a summary per
// authority, or with --follow each new request as Envoy logs it, until the
// session ends. --would-deny keeps only what the allowlist refuses. With
// --session it also reads a stopped session's log, kept until the sweep
// removes its state dir; without, it reads the only running session's.
func egressLog(a parsedArgs, stdout, stderr io.Writer) int {
	sessionName, ok := sessionOption(a, "egress-log", stderr)
	if !ok {
		return 2
	}
	refusedOnly, follow := a.flags["--would-deny"], a.flags["--follow"]
	m := pod.NewManager(a.opts["--engine"], stderr)
	dir, err := logTarget(m, a.opts["--state-root"], sessionName)
	if err != nil {
		return egressFailed(stderr, err)
	}
	keep := func(r state.LogRecord) bool {
		return !refusedOnly || r.Verdict == envoyconfig.VerdictWouldDeny || r.Verdict == envoyconfig.VerdictDeny
	}
	if follow {
		return followLog(m, dir, keep, stdout, stderr)
	}
	recs, skipped, err := state.ReadAccessLog(dir.AccessLog())
	if err != nil {
		return egressFailed(stderr, err)
	}
	if skipped > 0 {
		_, _ = fmt.Fprintf(stderr, "riotbox-core: egress-log: skipped %d line(s) that did not decode\n", skipped)
	}
	recs = slices.DeleteFunc(recs, func(r state.LogRecord) bool { return !keep(r) })
	if len(recs) == 0 {
		_, err := fmt.Fprintln(stdout, "No requests logged.")
		return written(err, stderr)
	}
	tw := tabwriter.NewWriter(stdout, 0, 0, 2, ' ', 0)
	_, _ = fmt.Fprintln(tw, "VERDICT\tCOUNT\tMETHODS\tLAST-SEEN\tAUTHORITY")
	for _, row := range state.Summarize(recs) {
		_, _ = fmt.Fprintf(tw, "%s\t%d\t%s\t%s\t%s\n", row.Verdict, row.Count, strings.Join(row.Methods, ","), row.Last, row.Authority)
	}
	return written(tw.Flush(), stderr)
}

// logTarget is the session egress-log reads: a named one whose state dir
// exists, running or not, else the only running one (pod.Manager.Target).
func logTarget(m pod.Manager, root, name string) (state.Dir, error) {
	if name == "" {
		return m.Target(root, "")
	}
	dir, err := state.Open(root, name)
	if err != nil {
		return state.Dir{}, err
	}
	if _, err := os.Lstat(dir.Path()); errors.Is(err, fs.ErrNotExist) {
		return state.Dir{}, fmt.Errorf("no egress session named %s is running or has a log", display.Quote(name))
	} else if err != nil {
		return state.Dir{}, err
	}
	return dir, nil
}

// followLog prints each new record keep accepts, one line each, until
// dir's session no longer runs or the log cannot be read. Each round asks
// the engine before it polls the log, so the round that finds the session
// gone still polls once after it stopped: what Envoy wrote just before
// stopping is printed before "the session ended".
func followLog(m pod.Manager, dir state.Dir, keep func(state.LogRecord) bool, stdout, stderr io.Writer) int {
	f := state.NewFollower(dir.AccessLog())
	for {
		running, err := m.Running()
		if err != nil {
			return egressFailed(stderr, err)
		}
		recs, err := f.Poll()
		if err != nil {
			return egressFailed(stderr, err)
		}
		for _, r := range recs {
			if !keep(r) {
				continue
			}
			if _, err := fmt.Fprintf(stdout, "%s %s %s %s %d\n", r.Time, r.Verdict, r.Method, r.Authority, r.Status); err != nil {
				return written(err, stderr)
			}
		}
		if !slices.Contains(running, dir.Name()) {
			_, err := fmt.Fprintf(stderr, "egress: %s: the session ended\n", dir.Name())
			return written(err, stderr)
		}
		time.Sleep(logPollInterval)
	}
}
