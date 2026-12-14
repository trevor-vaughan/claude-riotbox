package main

import (
	"bufio"
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"os/signal"
	"syscall"
	"text/tabwriter"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/trevor-vaughan/claude-riotbox/internal/trace"
)

// traceFollowInterval is how often trace-log --follow looks for new lines.
const traceFollowInterval = time.Second

// maxTraceLine caps the bytes held for one log line; a package var so specs can lower it.
var maxTraceLine = 4 << 20

// traceFailed reports err the way the egress verbs do, under trace's name.
func traceFailed(stderr io.Writer, err error) int {
	_, _ = fmt.Fprintf(stderr, "riotbox-core: trace: %v\n", err)
	return 1
}

// traceList prints each session that has a trace log, newest first.
func traceList(a parsedArgs, stdout, stderr io.Writer) int {
	sessions, err := trace.List(a.opts["--state-root"])
	if err != nil && len(sessions) == 0 {
		return traceFailed(stderr, err)
	}
	if err != nil {
		_, _ = fmt.Fprintf(stderr, "riotbox-core: trace: some sessions could not be read: %v\n", err)
	}
	if len(sessions) == 0 {
		_, err := fmt.Fprintln(stdout, "No traced sessions.")
		return written(err, stderr)
	}
	tw := tabwriter.NewWriter(stdout, 0, 0, 2, ' ', 0)
	_, _ = fmt.Fprintln(tw, "SESSION\tSTARTED\tLAST-WRITE\tSIZE")
	for _, s := range sessions {
		_, _ = fmt.Fprintf(tw, "%s\t%s\t%s\t%d\n", s.Name, s.Start.UTC().Format("2006-01-02T15:04:05Z"), s.Last.UTC().Format("2006-01-02T15:04:05Z"), s.Size)
	}
	return written(tw.Flush(), stderr)
}

// traceLog prints a session's trace log: raw, or with --execs one line per
// execve. With --follow it keeps printing new lines until interrupted.
// Without --session it reads the session written last and names it on
// stderr.
func traceLog(a parsedArgs, stdout, stderr io.Writer) int {
	root := a.opts["--state-root"]
	var name string
	if given, ok := a.opts["--session"]; ok {
		if given == "" {
			_, _ = fmt.Fprintln(stderr, "riotbox-core: trace-log: --session must not be empty")
			return badUsage(stderr)
		}
		name = given
	} else {
		latest, err := trace.Latest(root)
		if err != nil && latest.Name == "" {
			return traceFailed(stderr, err)
		}
		name = latest.Name
		_, _ = fmt.Fprintf(stderr, "trace: %s\n", name)
	}
	d, err := trace.Open(root, name)
	if err != nil {
		return traceFailed(stderr, err)
	}
	// The agent can replace its session dir with a symlink to another one.
	if info, err := os.Lstat(d.Path()); err != nil {
		return traceFailed(stderr, err)
	} else if !info.IsDir() {
		return traceFailed(stderr, fmt.Errorf("session %q is not a directory", name))
	}
	// The agent writes this file: O_NOFOLLOW and O_NONBLOCK keep a symlink
	// from redirecting the read and a FIFO from blocking the open.
	f, err := os.OpenFile(d.Log(), os.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_NONBLOCK, 0)
	switch {
	case errors.Is(err, fs.ErrNotExist):
		return traceFailed(stderr, fmt.Errorf("session %q has no trace log", name))
	case errors.Is(err, syscall.ELOOP):
		return traceFailed(stderr, fmt.Errorf("session %q: trace log is not a regular file", name))
	case err != nil:
		return traceFailed(stderr, err)
	}
	defer func() { _ = f.Close() }()
	info, err := f.Stat()
	if err != nil {
		return traceFailed(stderr, err)
	}
	if !info.Mode().IsRegular() {
		return traceFailed(stderr, fmt.Errorf("session %q: trace log is not a regular file", name))
	}

	ctx := context.Background()
	interval := time.Duration(0)
	if a.flags["--follow"] {
		interval = traceFollowInterval
		var stop context.CancelFunc
		ctx, stop = signal.NotifyContext(ctx, os.Interrupt, syscall.SIGTERM)
		defer stop()
	}
	return followTrace(ctx, f, a.flags["--execs"], interval, stdout, stderr)
}

// followTrace copies r to stdout, as raw lines (control characters escaped)
// or, with execs, as exec lines. With a zero interval it stops at the end of
// r. Otherwise it waits interval at each end and carries on until ctx is
// cancelled. The log is hostile: raw mode streams without holding a line,
// and execs mode holds at most maxTraceLine bytes of one, skipping the rest.
// It reports the lines it could not read on stderr, once, at the end.
func followTrace(ctx context.Context, r io.Reader, execs bool, interval time.Duration, stdout, stderr io.Writer) int {
	br := bufio.NewReader(r)
	parser := trace.NewParser()
	skipped := 0
	var line []byte     // execs: the line so far
	discarding := false // execs: the current line passed the cap
	var carry []byte    // raw: the start of a rune cut by the chunk end
	for ctx.Err() == nil {
		chunk, err := br.ReadSlice('\n')
		if err != nil && !errors.Is(err, bufio.ErrBufferFull) && !errors.Is(err, io.EOF) {
			return traceFailed(stderr, err)
		}
		whole := err == nil // the chunk ends the line
		if execs {
			switch {
			case discarding:
			case len(line)+len(chunk) > maxTraceLine+1: // +1: the newline
				discarding, line = true, nil
			default:
				line = append(line, chunk...)
			}
			if whole {
				switch {
				case discarding:
					skipped++
				default:
					e, ok, perr := parser.Feed(string(line))
					if perr != nil {
						skipped++
					} else if ok {
						if _, werr := fmt.Fprintln(stdout, e.String()); werr != nil {
							return written(werr, stderr)
						}
					}
				}
				line, discarding = line[:0], false
			}
		} else {
			data := append(carry, chunk...)
			carry = nil
			if !whole {
				data, carry = splitPartialRune(data)
			}
			if _, werr := stdout.Write(escapeControl(data)); werr != nil {
				return written(werr, stderr)
			}
		}
		if !errors.Is(err, io.EOF) {
			continue
		}
		if interval == 0 {
			break
		}
		select {
		case <-ctx.Done():
		case <-time.After(interval):
		}
	}
	cancelled := ctx.Err() != nil
	// A log that ends without a newline was cut off mid-line (strace died);
	// a cancelled follow may stop mid-line, which is not a damaged line.
	if execs {
		if !cancelled && (discarding || len(line) > 0) {
			skipped++
		}
	} else if len(carry) > 0 {
		if _, err := stdout.Write(escapeControl(carry)); err != nil {
			return written(err, stderr)
		}
	}
	return reportSkipped(stderr, skipped)
}

// splitPartialRune splits off a trailing incomplete UTF-8 sequence, so a
// rune cut by a read boundary is judged whole once its rest arrives.
func splitPartialRune(b []byte) (head, tail []byte) {
	for i := len(b) - 1; i >= 0 && i >= len(b)-utf8.UTFMax; i-- {
		if utf8.RuneStart(b[i]) {
			if !utf8.FullRune(b[i:]) {
				return b[:i], append([]byte(nil), b[i:]...)
			}
			break
		}
	}
	return b, nil
}

// escapeControl returns b with every rune that is not printable, except
// newline and tab, and every invalid UTF-8 byte, escaped, so a log cannot
// drive the reader's terminal: \xNN below U+0100, then \uNNNN, \UNNNNNNNN.
// Printable text comes back unchanged.
func escapeControl(b []byte) []byte {
	out := make([]byte, 0, len(b))
	for len(b) > 0 {
		r, size := utf8.DecodeRune(b)
		switch {
		case r == utf8.RuneError && size == 1:
			out = fmt.Appendf(out, "\\x%02x", b[0])
		case r != '\n' && r != '\t' && !unicode.IsPrint(r):
			// Controls, bidi overrides and other format characters.
			if r < 0x100 {
				out = fmt.Appendf(out, "\\x%02x", r)
			} else if r < 0x10000 {
				out = fmt.Appendf(out, "\\u%04x", r)
			} else {
				out = fmt.Appendf(out, "\\U%08x", r)
			}
		default:
			out = append(out, b[:size]...)
		}
		b = b[size:]
	}
	return out
}

// reportSkipped says how many lines --execs could not read; it is not a
// failure, since a log cut off by a full disk is the expected cause.
func reportSkipped(stderr io.Writer, n int) int {
	if n > 0 {
		_, _ = fmt.Fprintf(stderr, "riotbox-core: trace-log: skipped %d line(s) that could not be read\n", n)
	}
	return 0
}

// traceSweep removes the session dirs unused for trace.MaxAge.
func traceSweep(a parsedArgs, _, stderr io.Writer) int {
	removed, err := trace.Sweep(a.opts["--state-root"], trace.MaxAge, time.Now())
	for _, name := range removed {
		_, _ = fmt.Fprintf(stderr, "trace: removed %s (unused for 7 days)\n", name)
	}
	if err != nil {
		return traceFailed(stderr, err)
	}
	return 0
}
