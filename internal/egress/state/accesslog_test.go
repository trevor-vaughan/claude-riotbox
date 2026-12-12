package state_test

import (
	"os"
	"path/filepath"
	"strings"
	"syscall"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"

	"github.com/trevor-vaughan/claude-riotbox/internal/egress/state"
)

// writeLog writes lines, each already ending in a newline or not, to a new
// access log and returns its path.
func writeLog(lines ...string) string {
	path := filepath.Join(GinkgoT().TempDir(), "access.log")
	ExpectWithOffset(1, os.WriteFile(path, []byte(strings.Join(lines, "")), 0o600)).To(Succeed())
	return path
}

const (
	allowLine = `{"time":"2026-12-11T10:00:00.000Z","method":"CONNECT","authority":"a.example:443","status":200,"flags":"-","verdict":"allow"}` + "\n"
	wouldLine = `{"time":"2026-12-11T10:00:01.000Z","method":"CONNECT","authority":"b.example:443","status":200,"flags":"-","verdict":"would-deny"}` + "\n"
	wouldGet  = `{"time":"2026-12-11T10:00:02.000Z","method":"GET","authority":"b.example:443","status":200,"flags":"-","verdict":"would-deny"}` + "\n"
	denyLine  = `{"time":"2026-12-11T10:00:03.000Z","method":"CONNECT","authority":"c.example:443","status":403,"flags":"-","verdict":"deny"}` + "\n"
	nullLine  = `{"time":"2026-12-11T10:00:04.000Z","method":null,"authority":null,"status":400,"flags":"-","verdict":null}` + "\n"
)

var _ = Describe("CountDenied with verdicts", func() {
	It("counts 403s and would-deny requests", func() {
		denied, would, err := state.CountDenied(writeLog(allowLine, wouldLine, wouldGet, denyLine))
		Expect(err).NotTo(HaveOccurred())
		Expect(denied).To(Equal(1))
		Expect(would).To(Equal(2))
	})
	It("counts an upstream 403 on a would-deny request as would-deny, not denied", func() {
		line := strings.Replace(wouldGet, `"status":200`, `"status":403`, 1)
		denied, would, err := state.CountDenied(writeLog(line))
		Expect(err).NotTo(HaveOccurred())
		Expect(denied).To(BeZero())
		Expect(would).To(Equal(1))
	})
	It("counts an upstream 403 on an allowed request as neither", func() {
		line := strings.Replace(allowLine, `"status":200`, `"status":403`, 1)
		denied, would, err := state.CountDenied(writeLog(line))
		Expect(err).NotTo(HaveOccurred())
		Expect(denied + would).To(BeZero())
	})
	It("counts a 403 with no verdict field as denied", func() {
		line := `{"time":"2026-12-11T10:00:05.000Z","method":"CONNECT","authority":"d.example:443","status":403,"flags":"-"}` + "\n"
		denied, would, err := state.CountDenied(writeLog(line))
		Expect(err).NotTo(HaveOccurred())
		Expect(denied).To(Equal(1))
		Expect(would).To(BeZero())
	})
	It("counts a 403 with a null verdict as denied and a null-verdict 400 as neither", func() {
		null403 := strings.Replace(nullLine, `"status":400`, `"status":403`, 1)
		denied, would, err := state.CountDenied(writeLog(null403, nullLine))
		Expect(err).NotTo(HaveOccurred())
		Expect(denied).To(Equal(1))
		Expect(would).To(BeZero())
	})
	It("counts none in a missing log", func() {
		denied, would, err := state.CountDenied(filepath.Join(GinkgoT().TempDir(), "absent"))
		Expect(err).NotTo(HaveOccurred())
		Expect(denied + would).To(BeZero())
	})
})

var _ = Describe("ReadAccessLog and Summarize", func() {
	It("groups by verdict and authority, would-deny first, then by count", func() {
		recs, skipped, err := state.ReadAccessLog(writeLog(allowLine, wouldLine, wouldGet, denyLine, nullLine, allowLine))
		Expect(err).NotTo(HaveOccurred())
		Expect(skipped).To(BeZero())
		rows := state.Summarize(recs)
		Expect(rows).To(HaveLen(4))
		Expect(rows[0]).To(Equal(state.SummaryRow{Verdict: "would-deny", Authority: "b.example:443", Count: 2, Methods: []string{"CONNECT", "GET"}, Last: "2026-12-11T10:00:02.000Z"}))
		Expect(rows[1].Verdict).To(Equal("deny"))
		Expect(rows[2]).To(Equal(state.SummaryRow{Verdict: "allow", Authority: "a.example:443", Count: 2, Methods: []string{"CONNECT"}, Last: "2026-12-11T10:00:00.000Z"}))
		Expect(rows[3]).To(Equal(state.SummaryRow{Verdict: "-", Authority: "-", Count: 1, Methods: []string{"-"}, Last: "2026-12-11T10:00:04.000Z"}))
	})

	It("reduces untrusted text to printable ASCII and unknown verdicts to ?", func() {
		evil := `{"time":"t","method":"CONNECT","authority":"x\u001b[31m.example:443","status":200,"verdict":"maybe"}` + "\n"
		recs, _, err := state.ReadAccessLog(writeLog(evil))
		Expect(err).NotTo(HaveOccurred())
		Expect(recs[0].Authority).To(Equal("x?[31m.example:443"))
		Expect(recs[0].Verdict).To(Equal("?"))
	})

	It("skips lines that do not decode, counting them, and a torn last line", func() {
		recs, skipped, err := state.ReadAccessLog(writeLog(allowLine, "not json\n", `{"time":`))
		Expect(err).NotTo(HaveOccurred())
		Expect(recs).To(HaveLen(1))
		Expect(skipped).To(Equal(1))
	})

	It("fails on a line over 1 MiB", func() {
		_, _, err := state.ReadAccessLog(writeLog(strings.Repeat("a", 1<<20+1) + "\n"))
		Expect(err).To(MatchError(ContainSubstring("longer than 1 MiB")))
	})

	It("refuses a link", func() {
		target := writeLog(allowLine)
		link := filepath.Join(GinkgoT().TempDir(), "access.log")
		Expect(os.Symlink(target, link)).To(Succeed())
		_, _, err := state.ReadAccessLog(link)
		Expect(err).To(HaveOccurred())
	})

	It("reads a missing log as empty", func() {
		recs, skipped, err := state.ReadAccessLog(filepath.Join(GinkgoT().TempDir(), "absent"))
		Expect(err).NotTo(HaveOccurred())
		Expect(recs).To(BeEmpty())
		Expect(skipped).To(BeZero())
	})
})

var _ = Describe("Follower", func() {
	It("starts at the end, returns only complete new lines, and restarts on truncation", func() {
		path := writeLog(allowLine)
		f := state.NewFollower(path)
		recs, err := f.Poll()
		Expect(err).NotTo(HaveOccurred())
		Expect(recs).To(BeEmpty(), "existing lines are not replayed")

		fh, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0)
		Expect(err).NotTo(HaveOccurred())
		_, err = fh.WriteString("\n" + wouldLine + `{"time":"2026`)
		Expect(err).NotTo(HaveOccurred())
		Expect(fh.Close()).To(Succeed())
		recs, err = f.Poll()
		Expect(err).NotTo(HaveOccurred())
		Expect(recs).To(HaveLen(1))
		Expect(recs[0].Verdict).To(Equal("would-deny"))

		Expect(os.WriteFile(path, []byte(denyLine), 0o600)).To(Succeed()) // truncated and rewritten
		recs, err = f.Poll()
		Expect(err).NotTo(HaveOccurred())
		Expect(recs).To(HaveLen(1))
		Expect(recs[0].Verdict).To(Equal("deny"))
	})

	It("reads a replaced log from its start, even when it is not smaller", func() {
		path := writeLog(allowLine)
		f := state.NewFollower(path)
		_, err := f.Poll()
		Expect(err).NotTo(HaveOccurred())

		next := filepath.Join(filepath.Dir(path), "access.log.new")
		Expect(os.WriteFile(next, []byte(wouldLine+denyLine), 0o600)).To(Succeed())
		Expect(os.Rename(next, path)).To(Succeed())
		recs, err := f.Poll()
		Expect(err).NotTo(HaveOccurred())
		Expect(recs).To(HaveLen(2))
		Expect(recs[0].Verdict).To(Equal("would-deny"))
	})

	It("waits for a log that does not exist yet", func() {
		path := filepath.Join(GinkgoT().TempDir(), "access.log")
		f := state.NewFollower(path)
		recs, err := f.Poll()
		Expect(err).NotTo(HaveOccurred())
		Expect(recs).To(BeEmpty())
		Expect(os.WriteFile(path, []byte(wouldLine), 0o600)).To(Succeed())
		recs, err = f.Poll()
		Expect(err).NotTo(HaveOccurred())
		Expect(recs).To(HaveLen(1))
	})

	It("refuses a link", func() {
		target := writeLog(allowLine)
		link := filepath.Join(GinkgoT().TempDir(), "access.log")
		Expect(os.Symlink(target, link)).To(Succeed())
		_, err := state.NewFollower(link).Poll()
		Expect(err).To(HaveOccurred())
	})
})

// padLine returns a complete access-log line, newline excluded, of exactly
// size bytes: a 403 whose pad field fills the rest.
func padLine(size int) string {
	head, tail := `{"status":403,"pad":"`, `"}`
	return head + strings.Repeat("a", size-len(head)-len(tail)) + tail
}

var _ = Describe("CountDenied on a hostile log", func() {
	It("names a terminated line that does not decode", func() {
		path := writeLog(denyLine, "not json\n")
		_, _, err := state.CountDenied(path)
		Expect(err).To(MatchError(HavePrefix(path + ":2: ")))
	})
	It("skips a torn last line", func() {
		denied, would, err := state.CountDenied(writeLog(denyLine, wouldLine, `{"status":40`))
		Expect(err).NotTo(HaveOccurred())
		Expect(denied).To(Equal(1))
		Expect(would).To(Equal(1))
	})
	It("counts a torn last line that decodes", func() {
		denied, would, err := state.CountDenied(writeLog(denyLine, strings.TrimSuffix(wouldLine, "\n")))
		Expect(err).NotTo(HaveOccurred())
		Expect(denied).To(Equal(1))
		Expect(would).To(Equal(1))
	})
	It("accepts a line of exactly 1 MiB, newline excluded", func() {
		Expect(state.CountDenied(writeLog(padLine(1<<20) + "\n"))).To(Equal(1))
	})
	It("names a line one byte over 1 MiB", func() {
		path := writeLog(denyLine, padLine(1<<20+1)+"\n")
		_, _, err := state.CountDenied(path)
		Expect(err).To(MatchError(path + ":2: line longer than 1 MiB"))
	})
})

var _ = Describe("ReadAccessLog on a hostile log", func() {
	It("refuses a FIFO", func() {
		path := filepath.Join(GinkgoT().TempDir(), "access.log")
		Expect(syscall.Mkfifo(path, 0o600)).To(Succeed())
		_, _, err := state.ReadAccessLog(path)
		Expect(err).To(MatchError(ContainSubstring("not a regular file")))
	})
	It("refuses a directory", func() {
		_, _, err := state.ReadAccessLog(GinkgoT().TempDir())
		Expect(err).To(MatchError(ContainSubstring("not a regular file")))
	})
	It("reduces DEL and non-ASCII bytes to ?", func() {
		recs, _, err := state.ReadAccessLog(writeLog(`{"authority":"a\u007fbéc","status":200,"verdict":"allow"}` + "\n"))
		Expect(err).NotTo(HaveOccurred())
		Expect(recs[0].Authority).To(Equal("a?b??c"))
	})
	It("truncates a text field to 256 bytes, marking it", func() {
		long := strings.Repeat("h", 300)
		exact := strings.Repeat("e", 256)
		recs, _, err := state.ReadAccessLog(writeLog(
			`{"method":"` + exact + `","authority":"` + long + `","time":"` + long + `","status":200,"verdict":"allow"}` + "\n"))
		Expect(err).NotTo(HaveOccurred())
		Expect(recs[0].Method).To(Equal(exact))
		Expect(recs[0].Authority).To(Equal(strings.Repeat("h", 253) + "..."))
		Expect(recs[0].Time).To(HaveLen(256))
	})
})

var _ = Describe("Summarize ordering", func() {
	rec := func(verdict, authority, time string) state.LogRecord {
		return state.LogRecord{Time: time, Method: "GET", Authority: authority, Verdict: verdict, Status: 200}
	}
	It("orders a tie on count by authority", func() {
		rows := state.Summarize([]state.LogRecord{rec("allow", "z.example", "1"), rec("allow", "a.example", "2")})
		Expect(rows[0].Authority).To(Equal("a.example"))
		Expect(rows[1].Authority).To(Equal("z.example"))
	})
	It("ranks an unknown verdict last", func() {
		rows := state.Summarize([]state.LogRecord{rec("?", "a", "1"), rec("-", "a", "2"), rec("allow", "a", "3"), rec("deny", "a", "4"), rec("would-deny", "a", "5")})
		Expect(rows).To(HaveLen(5))
		var verdicts []string
		for _, r := range rows {
			verdicts = append(verdicts, r.Verdict)
		}
		Expect(verdicts).To(Equal([]string{"would-deny", "deny", "allow", "-", "?"}))
	})
	It("takes Last from the last record in file order, not the greatest time", func() {
		rows := state.Summarize([]state.LogRecord{rec("allow", "a", "2026-12-11T10:00:09Z"), rec("allow", "a", "2026-12-11T10:00:01Z")})
		Expect(rows[0].Last).To(Equal("2026-12-11T10:00:01Z"))
	})
})

var _ = Describe("Follower on a hostile log", func() {
	var path string
	var f *state.Follower

	appendLog := func(s string) {
		fh, err := os.OpenFile(path, os.O_APPEND|os.O_WRONLY, 0)
		ExpectWithOffset(1, err).NotTo(HaveOccurred())
		_, err = fh.WriteString(s)
		ExpectWithOffset(1, err).NotTo(HaveOccurred())
		ExpectWithOffset(1, fh.Close()).To(Succeed())
	}
	verdicts := func() []string {
		recs, err := f.Poll()
		ExpectWithOffset(1, err).NotTo(HaveOccurred())
		out := []string{}
		for _, r := range recs {
			out = append(out, r.Verdict)
		}
		return out
	}

	BeforeEach(func() {
		path = writeLog(allowLine)
		f = state.NewFollower(path)
		Expect(verdicts()).To(BeEmpty())
	})

	It("delivers a torn line once, after it is completed", func() {
		appendLog(wouldLine[:20])
		Expect(verdicts()).To(BeEmpty())
		appendLog(wouldLine[20:])
		Expect(verdicts()).To(Equal([]string{"would-deny"}))
		Expect(verdicts()).To(BeEmpty())
	})

	It("neither stalls nor repeats on blank lines", func() {
		appendLog("\n\n" + wouldLine + "\n")
		Expect(verdicts()).To(Equal([]string{"would-deny"}))
		appendLog(denyLine)
		Expect(verdicts()).To(Equal([]string{"deny"}))
	})

	It("drops a line that does not decode", func() {
		appendLog("not json\n" + denyLine)
		Expect(verdicts()).To(Equal([]string{"deny"}))
	})

	It("accepts a line of exactly 1 MiB, newline excluded", func() {
		appendLog(padLine(1<<20) + "\n")
		Expect(verdicts()).To(Equal([]string{"-"}))
	})

	It("skips a line over 1 MiB and keeps following", func() {
		appendLog(padLine(1<<20+1) + "\n" + wouldLine)
		Expect(verdicts()).To(Equal([]string{"would-deny"}))
		appendLog(denyLine)
		Expect(verdicts()).To(Equal([]string{"deny"}))
	})

	It("skips a torn line over 1 MiB through the newline that ends it", func() {
		appendLog(strings.Repeat("a", 1<<20+1))
		Expect(verdicts()).To(BeEmpty())
		appendLog("aaaa")
		Expect(verdicts()).To(BeEmpty())
		appendLog(`{"verdict":"deny"}` + "\n" + wouldLine)
		Expect(verdicts()).To(Equal([]string{"would-deny"}), "the over-long line's rest is not a record")
		appendLog(denyLine)
		Expect(verdicts()).To(Equal([]string{"deny"}))
	})
})
