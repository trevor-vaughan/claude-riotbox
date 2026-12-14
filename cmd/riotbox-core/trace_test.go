package main

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"
	"github.com/onsi/gomega/gbytes"
)

const (
	execLine = `7 1797224114.872063 execve("/bin/true", ["/bin/true"], 0x1 /* 1 var */) = 0` + "\n"
	openLine = `7 1797224114.872100 openat(AT_FDCWD, "/etc/passwd", O_RDONLY) = 3` + "\n"
	failLine = `8 1797224114.872200 execve("/nope", ["/nope"], 0x1 /* 1 var */) = -1 ENOENT (No such file or directory)` + "\n"
)

var _ = Describe("trace verbs", func() {
	var root string
	var stdout, stderr *gbytes.Buffer

	seed := func(name, body string, mtime time.Time) {
		dir := filepath.Join(root, name)
		Expect(os.MkdirAll(dir, 0o700)).To(Succeed())
		log := filepath.Join(dir, "trace.log")
		Expect(os.WriteFile(log, []byte(body), 0o600)).To(Succeed())
		Expect(os.Chtimes(log, mtime, mtime)).To(Succeed())
	}
	BeforeEach(func() {
		root = GinkgoT().TempDir()
		stdout, stderr = gbytes.NewBuffer(), gbytes.NewBuffer()
	})

	Describe("trace-list", func() {
		It("says so when there are none", func() {
			Expect(run([]string{"trace-list", "--state-root", root}, stdout, stderr)).To(Equal(0))
			Expect(stdout).To(gbytes.Say("No traced sessions."))
		})
		It("lists each session with its size, newest first", func() {
			seed("riotbox-old", "aaaa", time.Now().Add(-time.Hour))
			seed("riotbox-new", "bb", time.Now())
			Expect(run([]string{"trace-list", "--state-root", root}, stdout, stderr)).To(Equal(0))
			out := string(stdout.Contents())
			Expect(out).To(MatchRegexp(`SESSION\s+STARTED\s+LAST-WRITE\s+SIZE`))
			Expect(strings.Index(out, "riotbox-new")).To(BeNumerically("<", strings.Index(out, "riotbox-old")))
		})
	})

	Describe("trace-log", func() {
		It("prints the raw log of the named session", func() {
			seed("riotbox-a", execLine+openLine, time.Now())
			Expect(run([]string{"trace-log", "--state-root", root, "--session", "riotbox-a"}, stdout, stderr)).To(Equal(0))
			Expect(string(stdout.Contents())).To(Equal(execLine + openLine))
		})
		It("reads the newest session without --session and says which on stderr", func() {
			seed("riotbox-old", openLine, time.Now().Add(-time.Hour))
			seed("riotbox-new", execLine, time.Now())
			Expect(run([]string{"trace-log", "--state-root", root}, stdout, stderr)).To(Equal(0))
			Expect(string(stdout.Contents())).To(Equal(execLine))
			Expect(stderr).To(gbytes.Say("riotbox-new"))
		})
		It("--execs prints one line per exec, failures marked, other syscalls dropped", func() {
			seed("riotbox-a", execLine+openLine+failLine, time.Now())
			Expect(run([]string{"trace-log", "--state-root", root, "--session", "riotbox-a", "--execs"}, stdout, stderr)).To(Equal(0))
			Expect(string(stdout.Contents())).To(Equal(
				"2026-12-14T04:55:14.872Z pid=7 /bin/true\n" +
					"2026-12-14T04:55:14.872Z pid=8 /nope [ENOENT]\n"))
		})
		It("--execs counts the lines it could not read on stderr and still succeeds", func() {
			seed("riotbox-a", "garbage\n"+execLine+"also garbage\n", time.Now())
			Expect(run([]string{"trace-log", "--state-root", root, "--session", "riotbox-a", "--execs"}, stdout, stderr)).To(Equal(0))
			Expect(string(stdout.Contents())).To(ContainSubstring("pid=7 /bin/true"))
			Expect(stderr).To(gbytes.Say("skipped 2 line"))
		})
		It("fails when there is no session, or the named one has no log", func() {
			Expect(run([]string{"trace-log", "--state-root", root}, stdout, stderr)).To(Equal(1))
			Expect(stderr).To(gbytes.Say("no traced session"))
			Expect(run([]string{"trace-log", "--state-root", root, "--session", "riotbox-none"}, stdout, stderr)).To(Equal(1))
		})
		It("refuses a session name that is not one path component", func() {
			Expect(run([]string{"trace-log", "--state-root", root, "--session", "../x"}, stdout, stderr)).To(Equal(1))
		})
		It("rejects an empty --session as bad usage", func() {
			Expect(run([]string{"trace-log", "--state-root", root, "--session", ""}, stdout, stderr)).To(Equal(2))
		})
	})

	Describe("followTrace", func() {
		It("prints lines added after it started, joins a line written in two parts, and stops on cancel", func() {
			seed("riotbox-a", execLine, time.Now())
			log := filepath.Join(root, "riotbox-a", "trace.log")
			ctx, cancel := context.WithCancel(context.Background())
			done := make(chan int)
			f, err := os.Open(log)
			Expect(err).NotTo(HaveOccurred())
			defer func() { _ = f.Close() }()
			go func() { done <- followTrace(ctx, f, true, 5*time.Millisecond, stdout, stderr) }()

			Eventually(stdout).Should(gbytes.Say(`pid=7 /bin/true`))
			w, err := os.OpenFile(log, os.O_APPEND|os.O_WRONLY, 0)
			Expect(err).NotTo(HaveOccurred())
			defer func() { _ = w.Close() }()
			_, err = w.WriteString(failLine[:20])
			Expect(err).NotTo(HaveOccurred())
			Consistently(stdout, 50*time.Millisecond).ShouldNot(gbytes.Say(`ENOENT`))
			_, err = w.WriteString(failLine[20:])
			Expect(err).NotTo(HaveOccurred())
			Eventually(stdout).Should(gbytes.Say(`pid=8 /nope \[ENOENT\]`))

			cancel()
			Eventually(done).Should(Receive(Equal(0)))
		})
	})

	Describe("hostile logs", func() {
		// exits1 runs trace-log in a goroutine so a hang fails the spec
		// instead of hanging the suite.
		exits1 := func(extra ...string) {
			done := make(chan int, 1)
			go func() {
				done <- run(append([]string{"trace-log", "--state-root", root, "--session", "riotbox-h"}, extra...), stdout, stderr)
			}()
			Eventually(done, 2*time.Second).Should(Receive(Equal(1)))
			Expect(stderr).To(gbytes.Say("is not a regular file"))
		}
		mkdir := func() string {
			dir := filepath.Join(root, "riotbox-h")
			Expect(os.MkdirAll(dir, 0o700)).To(Succeed())
			return filepath.Join(dir, "trace.log")
		}
		It("refuses a FIFO as trace.log without blocking", func() {
			Expect(syscall.Mkfifo(mkdir(), 0o600)).To(Succeed())
			exits1()
		})
		It("refuses a symlink as trace.log and does not print its target", func() {
			target := filepath.Join(GinkgoT().TempDir(), "secret")
			Expect(os.WriteFile(target, []byte("secret\n"), 0o600)).To(Succeed())
			Expect(os.Symlink(target, mkdir())).To(Succeed())
			exits1()
			Expect(stdout.Contents()).To(BeEmpty())
		})
		It("refuses a directory as trace.log", func() {
			Expect(os.Mkdir(mkdir(), 0o700)).To(Succeed())
			exits1()
		})
		It("escapes control characters and invalid bytes in raw output", func() {
			seed("riotbox-h", "ok\ttab \x1b]0;pwned\x07 bad\xff c1\u0085 del\x7f é\n", time.Now())
			Expect(run([]string{"trace-log", "--state-root", root, "--session", "riotbox-h"}, stdout, stderr)).To(Equal(0))
			Expect(string(stdout.Contents())).To(Equal("ok\ttab \\x1b]0;pwned\\x07 bad\\xff c1\\x85 del\\x7f é\n"))
		})
		It("does not escape a multi-byte rune split across read chunks", func() {
			line := strings.Repeat("a", 4095) + "é\n"
			seed("riotbox-h", line, time.Now())
			Expect(run([]string{"trace-log", "--state-root", root, "--session", "riotbox-h"}, stdout, stderr)).To(Equal(0))
			Expect(string(stdout.Contents())).To(Equal(line))
		})
		It("skips and counts an over-long line in --execs mode, then parses the next", func() {
			old := maxTraceLine
			maxTraceLine = 1024
			DeferCleanup(func() { maxTraceLine = old })
			seed("riotbox-h", strings.Repeat("x", 10000)+"\n"+execLine, time.Now())
			Expect(run([]string{"trace-log", "--state-root", root, "--session", "riotbox-h", "--execs"}, stdout, stderr)).To(Equal(0))
			Expect(string(stdout.Contents())).To(ContainSubstring("pid=7 /bin/true"))
			Expect(stderr).To(gbytes.Say("skipped 1 line"))
		})
		It("escapes non-printable runes such as a bidi override but keeps printable text", func() {
			seed("riotbox-h", "a\u202eb \u200b é 日本 😀\n", time.Now())
			Expect(run([]string{"trace-log", "--state-root", root, "--session", "riotbox-h"}, stdout, stderr)).To(Equal(0))
			Expect(string(stdout.Contents())).To(Equal("a\\u202eb \\u200b é 日本 😀\n"))
		})
		It("flushes a held-back partial rune, escaped, when cancelled", func() {
			ctx, cancel := context.WithCancel(context.Background())
			done := make(chan int, 1)
			go func() {
				done <- followTrace(ctx, strings.NewReader("ab\xc3"), false, 5*time.Millisecond, stdout, stderr)
			}()
			Eventually(stdout).Should(gbytes.Say("ab"))
			cancel()
			Eventually(done).Should(Receive(Equal(0)))
			Expect(stdout).To(gbytes.Say(`\\xc3`))
		})
		It("refuses a symlinked session directory", func() {
			other := filepath.Join(GinkgoT().TempDir(), "other")
			Expect(os.Mkdir(other, 0o700)).To(Succeed())
			Expect(os.WriteFile(filepath.Join(other, "trace.log"), []byte("secret\n"), 0o600)).To(Succeed())
			Expect(os.Symlink(other, filepath.Join(root, "riotbox-h"))).To(Succeed())
			done := make(chan int, 1)
			go func() {
				done <- run([]string{"trace-log", "--state-root", root, "--session", "riotbox-h"}, stdout, stderr)
			}()
			Eventually(done, 2*time.Second).Should(Receive(Equal(1)))
			Expect(stderr).To(gbytes.Say("is not a directory"))
			Expect(stdout.Contents()).To(BeEmpty())
		})
		It("followTrace returns once the context is cancelled even with data pending", func() {
			ctx, cancel := context.WithCancel(context.Background())
			cancel()
			Expect(followTrace(ctx, strings.NewReader(execLine), false, time.Millisecond, stdout, stderr)).To(Equal(0))
			Expect(stdout.Contents()).To(BeEmpty())
		})
	})

	Describe("trace-sweep", func() {
		It("removes sessions older than seven days and says which", func() {
			seed("riotbox-stale", "x", time.Now().Add(-8*24*time.Hour))
			seed("riotbox-fresh", "x", time.Now())
			Expect(run([]string{"trace-sweep", "--state-root", root}, stdout, stderr)).To(Equal(0))
			Expect(filepath.Join(root, "riotbox-stale")).NotTo(BeADirectory())
			Expect(filepath.Join(root, "riotbox-fresh")).To(BeADirectory())
		})
	})

	It("rejects a verb without --state-root as bad usage", func() {
		Expect(run([]string{"trace-list"}, stdout, stderr)).To(Equal(2))
	})
})
