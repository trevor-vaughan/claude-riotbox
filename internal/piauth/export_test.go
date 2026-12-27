package piauth

import (
	"errors"
	"os"
	"path/filepath"
	"syscall"
	"time"

	. "github.com/onsi/ginkgo/v2"
)

// Specs release Pi's lock themselves, so a slow machine must not end the wait.
func init() { piLockWait = time.Minute }

// ShortLockWait is for a spec whose lock is never released.
func ShortLockWait() {
	old := piLockWait
	piLockWait = 100 * time.Millisecond
	DeferCleanup(func() { piLockWait = old })
}

// WhenLockHeld runs f the first time Pi's lock is found held, and returns
// whether it has run.
func WhenLockHeld(f func()) func() bool { return once(&onLockHeld, f) }

// WhenCopyReread runs f the first time a copy is about to be read again, and
// returns whether it has run.
func WhenCopyReread(f func()) func() bool { return once(&onReread, f) }

// OnEveryCopyRead runs f each time a copy was read before a launch writes over
// it, which is when a session can still change it.
func OnEveryCopyRead(f func()) {
	onCopyRead = f
	DeferCleanup(func() { onCopyRead = func() {} })
}

func once(hook *func(), f func()) func() bool {
	ran := false
	*hook = func() {
		if !ran {
			ran = true
			f()
		}
	}
	DeferCleanup(func() { *hook = func() {} })
	return func() bool { return ran }
}

// FailAfterHostWrite runs f with a failure right after the host's file is written.
func FailAfterHostWrite(f func()) {
	afterHostWrite = func() error { return errors.New("crash") }
	defer func() { afterHostWrite = func() error { return nil } }()
	f()
}

// WithBusyRename runs f with path refusing to be renamed over, as a mount does.
func WithBusyRename(path string, f func()) {
	rename = func(from, to string) error {
		if to == path {
			return &os.LinkError{Op: "rename", Old: from, New: to, Err: syscall.EBUSY}
		}
		return os.Rename(from, to)
	}
	defer func() { rename = os.Rename }()
	f()
}

// DenyWrite makes path, and the directory it is in, read-only for good. Root
// can write there all the same, so it skips the spec.
func DenyWrite(path string) {
	if os.Geteuid() == 0 {
		Skip("root can write to a read-only directory")
	}
	dir := filepath.Dir(path)
	if err := errors.Join(os.Chmod(path, 0o400), os.Chmod(dir, 0o500)); err != nil {
		panic(err)
	}
	chmod = func(string, os.FileMode) error { return syscall.EPERM }
	DeferCleanup(func() error { chmod = os.Chmod; return os.Chmod(dir, 0o700) })
}

// DenyChmod takes all rights from path for good, as a container's root does
// by giving the file to another user.
func DenyChmod(path string) {
	if err := os.Chmod(path, 0); err != nil {
		panic(err)
	}
	chmod = func(string, os.FileMode) error { return syscall.EPERM }
	DeferCleanup(func() { chmod = os.Chmod })
}
