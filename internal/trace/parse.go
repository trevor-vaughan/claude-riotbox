// Package trace reads the logs RIOTBOX_EXEC_TRACE makes: strace output of
// the agent's process tree, one session per directory under the trace root.
// See docs/dev/exec-trace.md.
package trace

import (
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// timeFormat is how Exec.String prints a time: UTC, to the millisecond, so
// lines compare with the egress access log.
const timeFormat = "2006-01-02T15:04:05.000Z"

// Exec is one execve or execveat call from the log.
type Exec struct {
	Time time.Time
	PID  int
	Path string   // the program the call named
	Argv []string // argv[0] first; "..." marks what strace cut short
	// "" when the call succeeded, "?" when the process died in it. Otherwise
	// the parser guarantees an upper-case token (see errnoName), so String
	// can print it as is: the log is written by the agent and is hostile.
	Errno string
}

// String prints the call as one line: UTC time, pid, path and the arguments
// after argv[0], with the errno of a failed call in brackets.
func (e Exec) String() string {
	words := []string{shellWord(e.Path)}
	if len(e.Argv) > 1 {
		for _, a := range e.Argv[1:] {
			words = append(words, shellWord(a))
		}
	}
	line := fmt.Sprintf("%s pid=%d %s", e.Time.Format(timeFormat), e.PID, strings.Join(words, " "))
	if e.Errno != "" {
		line += " [" + e.Errno + "]"
	}
	return line
}

// shellWord quotes s with strconv.Quote unless it is non-empty and made only
// of characters a shell would not split or expand.
func shellWord(s string) string {
	if s == "" || strings.Trim(s, "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@%+=:,./-") != "" {
		return strconv.Quote(s)
	}
	return s
}

// pending is the first half of an execve strace split in two (`<unfinished
// ...>` then `<... execve resumed>`), kept until its second half arrives.
type pending struct {
	time time.Time
	path string
	argv []string
}

// maxPending caps the unfinished execs a Parser holds. The log is written by
// the agent, so without a cap a log of `<unfinished ...>` lines at distinct
// pids would grow the map without limit. A var so specs can lower it.
var maxPending = 65536

// Parser turns the lines of a trace log into Exec values. It keeps the
// first halves of split calls, so feed it the lines in order.
type Parser struct {
	pending map[int]pending
}

// NewParser returns a Parser with nothing pending.
func NewParser() *Parser {
	return &Parser{pending: map[int]pending{}}
}

var (
	// headRE splits `<pid> <epoch>.<microseconds> <rest>`, what `strace -f
	// -ttt -o file` writes at the start of every line.
	headRE    = regexp.MustCompile(`^(\d+)\s+(\d+)\.(\d{6})\s+(.*)$`)
	resumedRE = regexp.MustCompile(`^<\.\.\. (\w+) resumed>(.*)$`)
)

const unfinishedSuffix = " <unfinished ...>"

// Feed parses one log line. It returns the call and true when the line
// completes an execve or execveat. It returns false and no error for a line
// that is not one: blank, another syscall, a signal, an exit, or the first
// half of a split call. It returns an error for a line that is not valid
// strace output or that is an exec call it cannot read.
func (p *Parser) Feed(line string) (Exec, bool, error) {
	line = strings.TrimRight(line, "\r\n")
	if strings.TrimSpace(line) == "" {
		return Exec{}, false, nil
	}
	m := headRE.FindStringSubmatch(line)
	if m == nil {
		return Exec{}, false, fmt.Errorf("no pid and timestamp: %q", line)
	}
	pid, err := strconv.Atoi(m[1])
	if err != nil {
		return Exec{}, false, fmt.Errorf("pid: %w", err)
	}
	sec, err := strconv.ParseInt(m[2], 10, 64)
	if err != nil {
		return Exec{}, false, fmt.Errorf("timestamp: %w", err)
	}
	usec, err := strconv.ParseInt(m[3], 10, 64)
	if err != nil {
		return Exec{}, false, fmt.Errorf("timestamp: %w", err)
	}
	at := time.Unix(sec, usec*1000).UTC()
	rest := m[4]

	switch {
	case strings.HasPrefix(rest, "execve(") || strings.HasPrefix(rest, "execveat("):
		return p.call(pid, at, rest)
	case strings.HasPrefix(rest, "<... "):
		return p.resumed(pid, rest)
	}
	return Exec{}, false, nil
}

// call handles a line that starts an execve or execveat.
func (p *Parser) call(pid int, at time.Time, rest string) (Exec, bool, error) {
	if strings.HasSuffix(rest, unfinishedSuffix) {
		path, argv, err := parseArgs(strings.TrimSuffix(rest, unfinishedSuffix))
		if err != nil {
			return Exec{}, false, err
		}
		if _, held := p.pending[pid]; !held && len(p.pending) >= maxPending {
			return Exec{}, false, fmt.Errorf("pid %d: more than %d unfinished execs held", pid, maxPending)
		}
		p.pending[pid] = pending{time: at, path: path, argv: argv}
		return Exec{}, false, nil
	}
	path, argv, err := parseArgs(rest)
	if err != nil {
		return Exec{}, false, err
	}
	i := strings.LastIndex(rest, ") = ")
	if i < 0 {
		return Exec{}, false, fmt.Errorf("no result: %q", rest)
	}
	errno, err := parseResult(rest[i+len(") = "):])
	if err != nil {
		return Exec{}, false, err
	}
	return Exec{Time: at, PID: pid, Path: path, Argv: argv, Errno: errno}, true, nil
}

// resumed handles a `<... NAME resumed>` line: the second half of a split
// exec, or another syscall's, which is skipped.
func (p *Parser) resumed(pid int, rest string) (Exec, bool, error) {
	m := resumedRE.FindStringSubmatch(rest)
	if m == nil {
		return Exec{}, false, fmt.Errorf("unreadable resumed line: %q", rest)
	}
	if m[1] != "execve" && m[1] != "execveat" {
		return Exec{}, false, nil
	}
	first, ok := p.pending[pid]
	if !ok {
		return Exec{}, false, fmt.Errorf("pid %d: exec resumed with no unfinished call", pid)
	}
	delete(p.pending, pid)
	i := strings.LastIndex(m[2], ") = ")
	if i < 0 {
		return Exec{}, false, fmt.Errorf("no result: %q", rest)
	}
	errno, err := parseResult(m[2][i+len(") = "):])
	if err != nil {
		return Exec{}, false, err
	}
	return Exec{Time: first.time, PID: pid, Path: first.path, Argv: first.argv, Errno: errno}, true, nil
}

// errnoName is the shape of an errno name; nothing else is printed as one.
var errnoName = regexp.MustCompile(`^[A-Z][A-Z0-9_]*$`)

// parseResult reads what follows `) = `: 0, `-1 ERRNO (text)` or ?.
func parseResult(s string) (string, error) {
	s = strings.TrimSpace(s)
	switch {
	case s == "0":
		return "", nil
	case s == "?" || strings.HasPrefix(s, "? "):
		return "?", nil
	case strings.HasPrefix(s, "-1 "):
		if f := strings.Fields(s); len(f) >= 2 && errnoName.MatchString(f[1]) {
			return f[1], nil
		}
	}
	return "", fmt.Errorf("not an exec result: %q", s)
}

// parseArgs reads the program path and argv out of an execve or execveat
// call, up to the closing bracket of argv. execveat's leading dirfd is never
// quoted, so the path is the first quoted string either way.
func parseArgs(call string) (path string, argv []string, err error) {
	i := strings.IndexByte(call, '"')
	if i < 0 {
		return "", nil, fmt.Errorf("no program path: %q", call)
	}
	path, i, err = readString(call, i)
	if err != nil {
		return "", nil, err
	}
	if !strings.HasPrefix(call[i:], ", [") {
		return "", nil, fmt.Errorf("no argv after %q: %q", path, call)
	}
	i += len(", [")
	for {
		switch {
		case i >= len(call):
			return "", nil, fmt.Errorf("argv not closed: %q", call)
		case call[i] == ']':
			return path, argv, nil
		case strings.HasPrefix(call[i:], "..."):
			argv = append(argv, "...")
			i += len("...")
		case call[i] == '"':
			var s string
			s, i, err = readString(call, i)
			if err != nil {
				return "", nil, err
			}
			argv = append(argv, s)
		default:
			return "", nil, fmt.Errorf("unexpected %q in argv: %q", call[i], call)
		}
		if strings.HasPrefix(call[i:], ", ") {
			i += len(", ")
		}
	}
}

// escapes are the single-character escapes strace writes inside a string.
var escapes = map[byte]byte{'"': '"', '\\': '\\', 'n': '\n', 't': '\t', 'r': '\r', 'a': '\a', 'b': '\b', 'f': '\f', 'v': '\v'}

// readString reads the quoted string that starts at s[i] and returns it
// decoded, with the index after it. strace cuts a long string at -s bytes and
// writes ... after the closing quote; that is kept as a trailing "...".
func readString(s string, i int) (string, int, error) {
	var b strings.Builder
	i++ // the opening quote
	for i < len(s) {
		c := s[i]
		switch {
		case c == '"':
			i++
			if strings.HasPrefix(s[i:], "...") {
				b.WriteString("...")
				i += len("...")
			}
			return b.String(), i, nil
		case c != '\\':
			b.WriteByte(c)
			i++
		case i+1 >= len(s):
			return "", 0, fmt.Errorf("string ends in a backslash: %q", s)
		case s[i+1] >= '0' && s[i+1] <= '7':
			v, n := 0, 0
			i++
			for n < 3 && i < len(s) && s[i] >= '0' && s[i] <= '7' {
				v = v*8 + int(s[i]-'0')
				i++
				n++
			}
			if v > 0xff {
				return "", 0, fmt.Errorf("octal escape above \\377: %q", s)
			}
			b.WriteByte(byte(v))
		default:
			e, ok := escapes[s[i+1]]
			if !ok {
				return "", 0, fmt.Errorf("unknown escape \\%c: %q", s[i+1], s)
			}
			b.WriteByte(e)
			i += 2
		}
	}
	return "", 0, fmt.Errorf("string not closed: %q", s)
}
