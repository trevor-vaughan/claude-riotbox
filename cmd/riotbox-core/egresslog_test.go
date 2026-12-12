package main

import (
	"os"
	"path/filepath"
	"strings"
	"time"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"
	"github.com/onsi/gomega/gbytes"

	"github.com/trevor-vaughan/claude-riotbox/internal/egress/state"
)

// These specs are internal, unlike the other egress verbs' specs, so that
// --follow can poll every few milliseconds (logPollInterval) instead of
// every second. They call run, so they still cover parsing and dispatch.

// The access-log fixture lines of internal/egress/state/accesslog_test.go.
const (
	allowLine = `{"time":"2026-12-11T10:00:00.000Z","method":"CONNECT","authority":"a.example:443","status":200,"flags":"-","verdict":"allow"}` + "\n"
	wouldLine = `{"time":"2026-12-11T10:00:01.000Z","method":"CONNECT","authority":"b.example:443","status":200,"flags":"-","verdict":"would-deny"}` + "\n"
	wouldGet  = `{"time":"2026-12-11T10:00:02.000Z","method":"GET","authority":"b.example:443","status":200,"flags":"-","verdict":"would-deny"}` + "\n"
	denyLine  = `{"time":"2026-12-11T10:00:03.000Z","method":"CONNECT","authority":"c.example:443","status":403,"flags":"-","verdict":"deny"}` + "\n"
	nullLine  = `{"time":"2026-12-11T10:00:04.000Z","method":null,"authority":null,"status":400,"flags":"-","verdict":null}` + "\n"
)

var _ = Describe("egress-log", func() {
	var tmp, engine, root, psFile, psHook, engineLog string

	// running makes the fake engine report the named sessions' gateways.
	running := func(names ...string) {
		var parts []string
		for _, n := range names {
			parts = append(parts, `{"Names":["`+n+`-egress"],"Labels":{"riotbox.egress":"`+n+`","riotbox.egress-role":"gateway"}}`)
		}
		Expect(os.WriteFile(psFile, []byte("["+strings.Join(parts, ",")+"]\n"), 0o600)).To(Succeed())
	}
	// seed creates the session's state dir with lines as its access log.
	seed := func(name string, lines ...string) state.Dir {
		d, err := state.Open(root, name)
		Expect(err).NotTo(HaveOccurred())
		Expect(d.Create()).To(Succeed())
		Expect(os.MkdirAll(d.LogDir(), 0o700)).To(Succeed())
		Expect(os.WriteFile(d.AccessLog(), []byte(strings.Join(lines, "")), 0o600)).To(Succeed())
		return d
	}
	appendLog := func(d state.Dir, line string) {
		f, err := os.OpenFile(d.AccessLog(), os.O_APPEND|os.O_WRONLY, 0)
		Expect(err).NotTo(HaveOccurred())
		_, err = f.WriteString(line)
		Expect(err).NotTo(HaveOccurred())
		Expect(f.Close()).To(Succeed())
	}
	egressLogRun := func(extra ...string) (code int, stdout, stderr string) {
		var out, errOut strings.Builder
		code = run(append([]string{"egress-log", "--engine", engine, "--state-root", root}, extra...), &out, &errOut)
		return code, out.String(), errOut.String()
	}

	BeforeEach(func() {
		tmp = GinkgoT().TempDir()
		root = filepath.Join(tmp, "riotbox-egress")
		psFile = filepath.Join(tmp, "ps.json")
		psHook = filepath.Join(tmp, "ps-hook.sh")
		engineLog = filepath.Join(tmp, "engine.log")
		engine = filepath.Join(tmp, "podman")
		// It answers ps with psFile, and fails it while psFile is missing;
		// first it runs psHook, when there is one.
		script := "#!/bin/sh\nprintf '%s\\n' \"$*\" >>'" + engineLog + "'\n" +
			"if [ \"$1\" = ps ]; then [ -f '" + psHook + "' ] && . '" + psHook + "'; exec cat '" + psFile + "'; fi\nexit 0\n"
		Expect(os.WriteFile(engine, []byte(script), 0o755)).To(Succeed())
		running()
	})

	It("summarises the running session's log by verdict and authority", func() {
		running("s1")
		seed("s1", allowLine, wouldLine, wouldGet, denyLine, nullLine)
		code, stdout, stderr := egressLogRun("--session", "s1")
		Expect(code).To(Equal(0), stderr)
		Expect(stdout).To(Equal(
			"VERDICT     COUNT  METHODS      LAST-SEEN                 AUTHORITY\n" +
				"would-deny  2      CONNECT,GET  2026-12-11T10:00:02.000Z  b.example:443\n" +
				"deny        1      CONNECT      2026-12-11T10:00:03.000Z  c.example:443\n" +
				"allow       1      CONNECT      2026-12-11T10:00:00.000Z  a.example:443\n" +
				"-           1      -            2026-12-11T10:00:04.000Z  -\n"))
		Expect(stderr).To(BeEmpty())
	})

	It("keeps only the refused and would-be refused rows with --would-deny", func() {
		running("s1")
		seed("s1", allowLine, wouldLine, wouldGet, denyLine, nullLine)
		code, stdout, _ := egressLogRun("--session", "s1", "--would-deny")
		Expect(code).To(Equal(0))
		Expect(stdout).To(Equal(
			"VERDICT     COUNT  METHODS      LAST-SEEN                 AUTHORITY\n" +
				"would-deny  2      CONNECT,GET  2026-12-11T10:00:02.000Z  b.example:443\n" +
				"deny        1      CONNECT      2026-12-11T10:00:03.000Z  c.example:443\n"))
	})

	It("reads the only running session's log without --session", func() {
		running("s1")
		seed("s1", denyLine)
		code, stdout, _ := egressLogRun()
		Expect(code).To(Equal(0))
		Expect(stdout).To(ContainSubstring("deny     1      CONNECT  2026-12-11T10:00:03.000Z  c.example:443\n"))
	})

	It("exits 1 without --session when no session is running", func() {
		code, stdout, stderr := egressLogRun()
		Expect(code).To(Equal(1))
		Expect(stdout).To(BeEmpty())
		Expect(stderr).To(ContainSubstring("no egress session is running"))
	})

	It("reads a stopped session's log when --session names it", func() {
		seed("gone", wouldLine)
		code, stdout, stderr := egressLogRun("--session", "gone")
		Expect(code).To(Equal(0), stderr)
		Expect(stdout).To(ContainSubstring("would-deny  1      CONNECT  2026-12-11T10:00:01.000Z  b.example:443\n"))
	})

	It("exits 1, naming the session, when --session names one with no state dir", func() {
		code, stdout, stderr := egressLogRun("--session", "nope")
		Expect(code).To(Equal(1))
		Expect(stdout).To(BeEmpty())
		Expect(stderr).To(ContainSubstring("no egress session named nope is running or has a log"))
	})

	It("is a usage error when --session is empty", func() {
		code, _, stderr := egressLogRun("--session", "")
		Expect(code).To(Equal(2))
		Expect(stderr).To(ContainSubstring("--session must not be empty"))
	})

	It("says so when nothing was logged", func() {
		running("s1")
		seed("s1")
		code, stdout, _ := egressLogRun("--session", "s1")
		Expect(code).To(Equal(0))
		Expect(stdout).To(Equal("No requests logged.\n"))
	})

	It("says so when --would-deny leaves nothing", func() {
		running("s1")
		seed("s1", allowLine)
		code, stdout, _ := egressLogRun("--session", "s1", "--would-deny")
		Expect(code).To(Equal(0))
		Expect(stdout).To(Equal("No requests logged.\n"))
	})

	It("reports lines that did not decode and still prints the rest", func() {
		running("s1")
		seed("s1", allowLine, "not json\n")
		code, stdout, stderr := egressLogRun("--session", "s1")
		Expect(code).To(Equal(0))
		Expect(stderr).To(Equal("riotbox-core: egress-log: skipped 1 line(s) that did not decode\n"))
		Expect(stdout).To(ContainSubstring("allow    1      CONNECT  2026-12-11T10:00:00.000Z  a.example:443\n"))
	})

	DescribeTable("exits 1 without touching the filesystem when --session is not one path component",
		func(name string) {
			code, stdout, stderr := egressLogRun("--session", name)
			Expect(code).To(Equal(1))
			Expect(stdout).To(BeEmpty())
			_, err := state.Open(root, name)
			Expect(err).To(HaveOccurred())
			Expect(stderr).To(Equal("riotbox-core: egress: " + err.Error() + "\n"))
			Expect(root).NotTo(BeAnExistingFile())
			Expect(engineLog).NotTo(BeAnExistingFile())
		},
		Entry("a name leading outside the root", "../x"),
		Entry("a name with a slash", "a/b"),
	)

	It("is a usage error when a positional follows -- after a flag", func() {
		code, stdout, stderr := egressLogRun("--follow", "--", "x")
		Expect(code).To(Equal(2))
		Expect(stdout).To(BeEmpty())
		Expect(stderr).To(ContainSubstring("usage: riotbox-core"))
	})

	It("is a usage error when a flag is given twice", func() {
		code, stdout, _ := egressLogRun("--follow", "--follow")
		Expect(code).To(Equal(2))
		Expect(stdout).To(BeEmpty())
	})

	Describe("--follow", func() {
		var saved time.Duration

		BeforeEach(func() {
			saved = logPollInterval
			logPollInterval = 10 * time.Millisecond
			DeferCleanup(func() { logPollInterval = saved })
		})

		// follow starts egress-log --follow on s1, whose log already holds an
		// allowLine it must not print, and returns once it has polled: each
		// round asks the engine before it polls, so after the second ps
		// what is appended is new.
		follow := func(extra ...string) (d state.Dir, stdout, stderr *gbytes.Buffer, done chan int) {
			running("s1")
			d = seed("s1", allowLine)
			stdout, stderr, done = gbytes.NewBuffer(), gbytes.NewBuffer(), make(chan int, 1)
			finished := make(chan struct{})
			args := append([]string{"egress-log", "--engine", engine, "--state-root", root, "--session", "s1", "--follow"}, extra...)
			go func() {
				defer GinkgoRecover()
				defer close(finished)
				done <- run(args, stdout, stderr)
			}()
			DeferCleanup(func() {
				running()
				Eventually(finished).Should(BeClosed())
			})
			Eventually(func() (int, error) {
				b, err := os.ReadFile(engineLog)
				return strings.Count(string(b), "ps "), err
			}).Should(BeNumerically(">=", 2))
			return d, stdout, stderr, done
		}

		It("prints each new request until the session ends", func() {
			d, stdout, stderr, done := follow()
			appendLog(d, wouldLine)
			Eventually(stdout).Should(gbytes.Say(`^2026-12-11T10:00:01\.000Z would-deny CONNECT b\.example:443 200\n`))
			running()
			var code int
			Eventually(done).Should(Receive(&code))
			Expect(code).To(Equal(0))
			Expect(string(stderr.Contents())).To(Equal("egress: s1: the session ended\n"))
			Expect(string(stdout.Contents())).NotTo(ContainSubstring("a.example"))
		})

		It("prints what was logged in the round the session ended", func() {
			d, stdout, stderr, done := follow()
			// The next ps appends a line and reports the session gone: Envoy
			// logged it and stopped between two rounds.
			hook := "printf '%s' '" + denyLine + "' >>'" + d.AccessLog() + "'\necho '[]' >'" + psFile + "'\n"
			Expect(os.WriteFile(psHook, []byte(hook), 0o600)).To(Succeed())
			var code int
			Eventually(done).Should(Receive(&code))
			Expect(code).To(Equal(0))
			Expect(string(stdout.Contents())).To(Equal("2026-12-11T10:00:03.000Z deny CONNECT c.example:443 403\n"))
			Expect(string(stderr.Contents())).To(Equal("egress: s1: the session ended\n"))
		})

		It("keeps only refused and would-be refused requests with --would-deny", func() {
			d, stdout, _, _ := follow("--would-deny")
			appendLog(d, wouldLine)
			appendLog(d, allowLine)
			appendLog(d, denyLine)
			Eventually(stdout).Should(gbytes.Say(`^2026-12-11T10:00:01\.000Z would-deny CONNECT b\.example:443 200\n`))
			Eventually(stdout).Should(gbytes.Say(`^2026-12-11T10:00:03\.000Z deny CONNECT c\.example:443 403\n`))
			Expect(string(stdout.Contents())).NotTo(ContainSubstring("allow"))
		})

		It("exits 1, saying why, when the engine cannot list sessions", func() {
			_, _, stderr, done := follow()
			Expect(os.Remove(psFile)).To(Succeed())
			var code int
			Eventually(done).Should(Receive(&code))
			Expect(code).To(Equal(1))
			Expect(string(stderr.Contents())).To(ContainSubstring("riotbox-core: egress: "))
		})
	})
})
