package trace

import (
	"cmp"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"time"

	"github.com/trevor-vaughan/claude-riotbox/internal/egress/state"
)

// LogName is the strace output inside a session dir.
const LogName = "trace.log"

// MaxAge is how long a session dir is kept after its log was last written.
const MaxAge = 7 * 24 * time.Hour

// maxFutureSkew is how far ahead of now a modification time may be before
// Sweep stops believing it.
const maxFutureSkew = time.Hour

// ErrNoSessions is returned by Latest when no session has a log.
var ErrNoSessions = errors.New("no traced session found")

// Dir is one session's directory, <root>/<name>, where name is the agent
// container's name. The agent mounts it read-write, so nothing in it can be
// trusted beyond being a log.
type Dir struct {
	root, name string
}

// Open returns the session dir for name under root. name must be one path
// component of the characters a container name has (the same rule as an
// egress session's, state.ValidName).
func Open(root, name string) (Dir, error) {
	if err := state.ValidName(name); err != nil {
		return Dir{}, err
	}
	return Dir{root: root, name: name}, nil
}

// Name is the session's name.
func (d Dir) Name() string { return d.name }

// Path is the session's directory.
func (d Dir) Path() string { return filepath.Join(d.root, d.name) }

// Log is the session's trace log.
func (d Dir) Log() string { return filepath.Join(d.Path(), LogName) }

// Session describes one session that has a log.
type Session struct {
	Name  string
	Start time.Time // the dir's mtime; advisory, the agent can alter it
	Last  time.Time // the log's last write
	Size  int64
}

// List returns the sessions under root that have a regular trace.log,
// newest write first. A root that does not exist has none. A session that
// cannot be examined does not stop the scan: the error returned joins one
// error per such session, and the sessions returned are valid whether or not
// it is non-nil.
func List(root string) ([]Session, error) {
	entries, err := os.ReadDir(root)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var found []Session
	var errs []error
	for _, e := range entries {
		if !e.IsDir() || state.ValidName(e.Name()) != nil {
			continue
		}
		d := Dir{root: root, name: e.Name()}
		log, err := os.Lstat(d.Log())
		if errors.Is(err, fs.ErrNotExist) || (err == nil && !log.Mode().IsRegular()) {
			continue
		}
		if err != nil {
			errs = append(errs, err)
			continue
		}
		dir, err := os.Lstat(d.Path())
		if err != nil {
			errs = append(errs, err)
			continue
		}
		found = append(found, Session{Name: e.Name(), Start: dir.ModTime(), Last: log.ModTime(), Size: log.Size()})
	}
	slices.SortFunc(found, func(a, b Session) int { return cmp.Or(b.Last.Compare(a.Last), cmp.Compare(a.Name, b.Name)) })
	return found, errors.Join(errs...)
}

// Latest returns the session whose log was written last, or ErrNoSessions.
func Latest(root string) (Session, error) {
	found, err := List(root)
	if len(found) == 0 {
		return Session{}, errors.Join(ErrNoSessions, err)
	}
	return found[0], err
}

// Sweep removes each session dir under root whose last sign of use is older
// than maxAge at now, and returns their names. The sign of use is the log's
// mtime, else the dir's. The agent can set mtimes freely, so a sign of use
// more than maxFutureSkew after now is not trusted: the dir's mtime is used
// instead, and if that is also too far ahead the session is removed. A session that is still running but has written
// nothing for maxAge is removed too; it is a trace, not a record. Anything
// that is not a real dir with a valid name, a link included, is left alone.
// A dir that cannot be removed does not stop the sweep: the error returned
// joins one error per such dir, and the names returned were removed.
func Sweep(root string, maxAge time.Duration, now time.Time) ([]string, error) {
	entries, err := os.ReadDir(root)
	if errors.Is(err, fs.ErrNotExist) {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var removed []string
	var errs []error
	for _, e := range entries {
		if !e.IsDir() || state.ValidName(e.Name()) != nil {
			continue
		}
		d := Dir{root: root, name: e.Name()}
		info, err := os.Lstat(d.Log())
		if err != nil || !info.Mode().IsRegular() {
			info, err = os.Lstat(d.Path())
		}
		if errors.Is(err, fs.ErrNotExist) {
			continue
		}
		if err != nil {
			errs = append(errs, err)
			continue
		}
		if info.ModTime().After(now.Add(maxFutureSkew)) {
			info, err = os.Lstat(d.Path())
			if errors.Is(err, fs.ErrNotExist) {
				continue
			}
			if err != nil {
				errs = append(errs, err)
				continue
			}
		}
		if !info.ModTime().After(now.Add(maxFutureSkew)) && now.Sub(info.ModTime()) <= maxAge {
			continue
		}
		if err := os.RemoveAll(d.Path()); err != nil {
			errs = append(errs, err)
			continue
		}
		removed = append(removed, e.Name())
	}
	slices.Sort(removed)
	return removed, errors.Join(errs...)
}
