package main

import (
	"fmt"
	"io"
	"path/filepath"

	"github.com/trevor-vaughan/claude-riotbox/internal/piauth"
)

// piAuthSeed prepares the session copies of Pi's sign-in files and prints the
// path of each one to mount.
func piAuthSeed(a parsedArgs, stdout, stderr io.Writer) int {
	copies, err := piauth.Seed(a.args[0], a.opts["--copy-root"], stderr)
	if err != nil {
		return piAuthFailed(stderr, err)
	}
	for _, path := range copies {
		if _, err := fmt.Fprintf(stdout, "%s %s\n", filepath.Base(path), path); err != nil {
			return written(err, stderr)
		}
	}
	return 0
}

// piAuthBack takes the refresh tokens a session renewed back to the host.
func piAuthBack(a parsedArgs, _, stderr io.Writer) int {
	if err := piauth.Back(a.args[0], a.opts["--copy-root"], stderr); err != nil {
		return piAuthFailed(stderr, err)
	}
	return 0
}

func piAuthFailed(stderr io.Writer, err error) int {
	_, _ = fmt.Fprintf(stderr, "riotbox-core: pi-auth: %v\n", err)
	return 1
}
