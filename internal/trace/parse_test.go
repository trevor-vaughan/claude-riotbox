package trace_test

import (
	"fmt"
	"time"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"

	"github.com/trevor-vaughan/claude-riotbox/internal/trace"
)

var _ = Describe("Parser.Feed", func() {
	var p *trace.Parser
	BeforeEach(func() { p = trace.NewParser() })

	It("parses a successful execve", func() {
		e, ok, err := p.Feed(`7     1797224114.872063 execve("/usr/bin/sh", ["sh", "-c", "/bin/true; /bin/echo hi"], 0x7ffd /* 7 vars */) = 0`)
		Expect(err).NotTo(HaveOccurred())
		Expect(ok).To(BeTrue())
		Expect(e.PID).To(Equal(7))
		Expect(e.Path).To(Equal("/usr/bin/sh"))
		Expect(e.Argv).To(Equal([]string{"sh", "-c", "/bin/true; /bin/echo hi"}))
		Expect(e.Errno).To(BeEmpty())
		Expect(e.Time).To(Equal(time.Unix(1797224114, 872063000).UTC()))
	})

	It("records the errno of a failed execve", func() {
		e, ok, err := p.Feed(`8 1797224115.000001 execve("/nope", ["/nope"], 0x1 /* 3 vars */) = -1 ENOENT (No such file or directory)`)
		Expect(err).NotTo(HaveOccurred())
		Expect(ok).To(BeTrue())
		Expect(e.Errno).To(Equal("ENOENT"))
	})

	It("accepts ordinary errno names", func() {
		for _, name := range []string{"EACCES", "ERESTARTNOINTR", "E2BIG"} {
			e, ok, err := p.Feed(`8 1797224115.000001 execve("/nope", ["/nope"], 0x1 /* 3 vars */) = -1 ` + name + ` (text)`)
			Expect(err).NotTo(HaveOccurred())
			Expect(ok).To(BeTrue())
			Expect(e.Errno).To(Equal(name))
		}
	})

	It("rejects an errno token that is not an upper-case name", func() {
		for _, tok := range []string{"\x1b]0;PWN\x07X", "enoent", "1ABC", "EN-OENT"} {
			_, ok, err := p.Feed(`8 1797224115.000001 execve("/nope", ["/nope"], 0x1 /* 3 vars */) = -1 ` + tok + ` (No such)`)
			Expect(err).To(HaveOccurred(), tok)
			Expect(ok).To(BeFalse())
		}
	})

	It("records ? for an exec cut off by the process dying", func() {
		e, ok, err := p.Feed(`8 1797224115.000001 execve("/bin/x", ["/bin/x"], 0x1 /* 3 vars */) = ?`)
		Expect(err).NotTo(HaveOccurred())
		Expect(ok).To(BeTrue())
		Expect(e.Errno).To(Equal("?"))
	})

	It("records ? for a cut-off exec whose result carries an errno tail", func() {
		e, ok, err := p.Feed(`8 1797224115.000001 execve("/bin/x", ["/bin/x"], 0x1 /* 3 vars */) = ? ERESTARTNOINTR (To be restarted if SA_RESTART is set)`)
		Expect(err).NotTo(HaveOccurred())
		Expect(ok).To(BeTrue())
		Expect(e.Errno).To(Equal("?"))

		_, ok, err = p.Feed(`9 1797224115.000002 execve("/bin/y", ["y"], 0x1 /* 1 var */ <unfinished ...>`)
		Expect(err).NotTo(HaveOccurred())
		Expect(ok).To(BeFalse())
		e, ok, err = p.Feed(`9 1797224115.000003 <... execve resumed>) = ? ERESTARTNOINTR (To be restarted if SA_RESTART is set)`)
		Expect(err).NotTo(HaveOccurred())
		Expect(ok).To(BeTrue())
		Expect(e.Errno).To(Equal("?"))
	})

	It("parses execveat, skipping the dirfd", func() {
		e, ok, err := p.Feed(`9 1797224115.000002 execveat(AT_FDCWD, "/bin/true", ["/bin/true"], 0x1 /* 3 vars */, 0) = 0`)
		Expect(err).NotTo(HaveOccurred())
		Expect(ok).To(BeTrue())
		Expect(e.Path).To(Equal("/bin/true"))
		Expect(e.Argv).To(Equal([]string{"/bin/true"}))
	})

	It("decodes escapes and octal bytes in strings", func() {
		e, ok, err := p.Feed(`7 1797224115.000003 execve("/bin/x", ["x", "a\"b", "c\\d", "e\nf", "\303\251"], 0x1 /* 1 var */) = 0`)
		Expect(err).NotTo(HaveOccurred())
		Expect(ok).To(BeTrue())
		Expect(e.Argv).To(Equal([]string{"x", `a"b`, `c\d`, "e\nf", "é"}))
	})

	It("marks a truncated string and a truncated argv", func() {
		e, ok, err := p.Feed(`7 1797224115.000004 execve("/bin/x", ["x", "abc"..., ...], 0x1 /* 1 var */) = 0`)
		Expect(err).NotTo(HaveOccurred())
		Expect(ok).To(BeTrue())
		Expect(e.Argv).To(Equal([]string{"x", "abc...", "..."}))
	})

	It("joins an unfinished call to its resumed half by pid", func() {
		_, ok, err := p.Feed(`8 1797224115.000010 execve("/bin/a", ["a"], 0x1 /* 1 var */ <unfinished ...>`)
		Expect(err).NotTo(HaveOccurred())
		Expect(ok).To(BeFalse())
		_, ok, err = p.Feed(`9 1797224115.000011 execve("/bin/b", ["b"], 0x1 /* 1 var */ <unfinished ...>`)
		Expect(err).NotTo(HaveOccurred())
		Expect(ok).To(BeFalse())
		e, ok, err := p.Feed(`9 1797224115.000012 <... execve resumed>) = 0`)
		Expect(err).NotTo(HaveOccurred())
		Expect(ok).To(BeTrue())
		Expect(e.Path).To(Equal("/bin/b"))
		Expect(e.PID).To(Equal(9))
		Expect(e.Time).To(Equal(time.Unix(1797224115, 11000).UTC()), "the time of the call, not of the resume")
		e, ok, err = p.Feed(`8 1797224115.000013 <... execve resumed>) = -1 EACCES (Permission denied)`)
		Expect(err).NotTo(HaveOccurred())
		Expect(ok).To(BeTrue())
		Expect(e.Path).To(Equal("/bin/a"))
		Expect(e.Errno).To(Equal("EACCES"))
	})

	It("skips blank lines, exits, signals and other syscalls without error", func() {
		for _, line := range []string{
			``,
			`7 1797224115.000020 +++ exited with 0 +++`,
			`7 1797224115.000021 --- SIGCHLD {si_signo=SIGCHLD} ---`,
			`7 1797224115.000022 openat(AT_FDCWD, "/etc/passwd", O_RDONLY) = 3`,
			`7 1797224115.000023 <... wait4 resumed>NULL, 0, NULL) = 8`,
		} {
			_, ok, err := p.Feed(line)
			Expect(err).NotTo(HaveOccurred(), line)
			Expect(ok).To(BeFalse(), line)
		}
	})

	It("reports a line it cannot parse", func() {
		for _, line := range []string{
			`garbage`,
			`7 1797224115.000030 execve("/bin/tr`, // log cut mid-line
			`7 1797224115.000031 execve("/bin/x", ["x", "unterminated], 0x1) = 0`,  // open quote
			`7 1797224115.000032 execve("/bin/x", ["x"], 0x1 /* 1 var */)`,         // no result
			`7 1797224115.000033 execve("/bin/x", ["x"], 0x1 /* 1 var */) = 5`,     // not an exec result
			`7 1797224115.000034 execve("/bin/x", ["a\9"], 0x1 /* 1 var */) = 0`,   // unknown escape
			`7 1797224115.000035 execve("/bin/x", ["a\777"], 0x1 /* 1 var */) = 0`, // octal above 255
			`77 1797224115.000036 <... execve resumed>) = 0`,                       // no unfinished half
		} {
			_, ok, err := p.Feed(line)
			Expect(err).To(HaveOccurred(), line)
			Expect(ok).To(BeFalse(), line)
		}
	})

	Describe("unfinished execs", func() {
		unfinished := func(pid int) string {
			return fmt.Sprintf(`%d 1797224114.000001 execve("/bin/x", ["x"], 0x1 /* 1 vars */ <unfinished ...>`, pid)
		}
		resumed := func(pid int) string {
			return fmt.Sprintf(`%d 1797224114.000002 <... execve resumed>) = 0`, pid)
		}

		It("stops storing at the cap, errors for the line, and still pairs the stored ones", func() {
			defer trace.SetMaxPending(2)()
			for pid := 1; pid <= 2; pid++ {
				_, ok, err := p.Feed(unfinished(pid))
				Expect(err).NotTo(HaveOccurred())
				Expect(ok).To(BeFalse())
			}
			_, ok, err := p.Feed(unfinished(3))
			Expect(err).To(HaveOccurred())
			Expect(ok).To(BeFalse())
			_, ok, err = p.Feed(resumed(3))
			Expect(err).To(HaveOccurred())
			Expect(ok).To(BeFalse())

			e, ok, err := p.Feed(resumed(1))
			Expect(err).NotTo(HaveOccurred())
			Expect(ok).To(BeTrue())
			Expect(e.Path).To(Equal("/bin/x"))

			// A slot was freed, so a new pair works again.
			_, _, err = p.Feed(unfinished(4))
			Expect(err).NotTo(HaveOccurred())
			_, ok, err = p.Feed(resumed(4))
			Expect(err).NotTo(HaveOccurred())
			Expect(ok).To(BeTrue())
		})

		It("lets a pid that is already pending replace its entry at the cap", func() {
			defer trace.SetMaxPending(1)()
			_, _, err := p.Feed(unfinished(1))
			Expect(err).NotTo(HaveOccurred())
			_, _, err = p.Feed(unfinished(1))
			Expect(err).NotTo(HaveOccurred())
		})
	})
})

var _ = Describe("Exec.String", func() {
	at := time.Unix(1797224114, 872063000).UTC()

	It("prints time, pid, path and arguments, quoting what a shell would split", func() {
		e := trace.Exec{Time: at, PID: 7, Path: "/usr/bin/sh", Argv: []string{"sh", "-c", "echo hi; true", ""}}
		Expect(e.String()).To(Equal(`2026-12-14T04:55:14.872Z pid=7 /usr/bin/sh -c "echo hi; true" ""`))
	})

	It("appends the errno of a failed exec", func() {
		e := trace.Exec{Time: at, PID: 8, Path: "/nope", Argv: []string{"/nope"}, Errno: "ENOENT"}
		Expect(e.String()).To(Equal(`2026-12-14T04:55:14.872Z pid=8 /nope [ENOENT]`))
	})
})
