package trace_test

import (
	"os"
	"os/exec"
	"path/filepath"
	"time"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"

	"github.com/trevor-vaughan/claude-riotbox/internal/trace"
)

// seed writes <root>/<name>/trace.log with body and sets its mtime.
func seed(root, name, body string, mtime time.Time) {
	GinkgoHelper()
	dir := filepath.Join(root, name)
	Expect(os.MkdirAll(dir, 0o700)).To(Succeed())
	log := filepath.Join(dir, trace.LogName)
	Expect(os.WriteFile(log, []byte(body), 0o600)).To(Succeed())
	Expect(os.Chtimes(log, mtime, mtime)).To(Succeed())
	Expect(os.Chtimes(dir, mtime, mtime)).To(Succeed())
}

var _ = Describe("Open", func() {
	It("accepts a container name", func() {
		d, err := trace.Open("/r", "riotbox-proj-1a2b")
		Expect(err).NotTo(HaveOccurred())
		Expect(d.Path()).To(Equal("/r/riotbox-proj-1a2b"))
		Expect(d.Log()).To(Equal("/r/riotbox-proj-1a2b/trace.log"))
	})
	It("refuses names that are not one path component", func() {
		for _, name := range []string{"", ".", "..", "a/b", "../x", "-x"} {
			_, err := trace.Open("/r", name)
			Expect(err).To(HaveOccurred(), name)
		}
	})
})

var _ = Describe("List and Latest", func() {
	var root string
	now := time.Date(2026, 12, 14, 12, 0, 0, 0, time.UTC)
	BeforeEach(func() { root = GinkgoT().TempDir() })

	It("lists sessions with a log, newest write first, with their size", func() {
		seed(root, "riotbox-old", "aaaa", now.Add(-48*time.Hour))
		seed(root, "riotbox-new", "bb", now.Add(-time.Hour))
		Expect(os.MkdirAll(filepath.Join(root, "riotbox-empty"), 0o700)).To(Succeed())
		Expect(os.WriteFile(filepath.Join(root, "stray-file"), nil, 0o600)).To(Succeed())

		got, err := trace.List(root)
		Expect(err).NotTo(HaveOccurred())
		Expect(got).To(HaveLen(2))
		Expect(got[0].Name).To(Equal("riotbox-new"))
		Expect(got[0].Size).To(Equal(int64(2)))
		Expect(got[0].Last).To(BeTemporally("==", now.Add(-time.Hour)))
		Expect(got[1].Name).To(Equal("riotbox-old"))
	})

	It("lists nothing when the root does not exist", func() {
		got, err := trace.List(filepath.Join(root, "missing"))
		Expect(err).NotTo(HaveOccurred())
		Expect(got).To(BeEmpty())
	})

	It("does not follow a trace.log that is a symlink", func() {
		Expect(os.MkdirAll(filepath.Join(root, "riotbox-link"), 0o700)).To(Succeed())
		Expect(os.Symlink("/etc/passwd", filepath.Join(root, "riotbox-link", trace.LogName))).To(Succeed())
		got, err := trace.List(root)
		Expect(err).NotTo(HaveOccurred())
		Expect(got).To(BeEmpty())
	})

	It("orders equal write times by name and does not wrap on far-future times", func() {
		seed(root, "riotbox-b", "x", now)
		seed(root, "riotbox-a", "x", now)
		seed(root, "riotbox-future", "x", now)
		// os.Chtimes goes through UnixNano and wraps for years past 2262, so
		// set this mtime with touch(1).
		touch := exec.Command("touch", "-d", "2400-01-01", filepath.Join(root, "riotbox-future", trace.LogName))
		Expect(touch.Run()).To(Succeed())
		got, err := trace.List(root)
		Expect(err).NotTo(HaveOccurred())
		Expect(got).To(HaveLen(3))
		Expect(got[0].Name).To(Equal("riotbox-future"))
		Expect(got[1].Name).To(Equal("riotbox-a"))
		Expect(got[2].Name).To(Equal("riotbox-b"))
	})

	It("Latest returns the newest session, or ErrNoSessions", func() {
		_, err := trace.Latest(root)
		Expect(err).To(MatchError(trace.ErrNoSessions))
		seed(root, "riotbox-a", "x", now.Add(-time.Hour))
		seed(root, "riotbox-b", "x", now)
		s, err := trace.Latest(root)
		Expect(err).NotTo(HaveOccurred())
		Expect(s.Name).To(Equal("riotbox-b"))
	})
})

var _ = Describe("Sweep", func() {
	now := time.Date(2026, 12, 14, 12, 0, 0, 0, time.UTC)

	It("removes sessions whose log is older than the age and keeps the rest", func() {
		root := GinkgoT().TempDir()
		seed(root, "riotbox-stale", "x", now.Add(-8*24*time.Hour))
		seed(root, "riotbox-fresh", "x", now.Add(-6*24*time.Hour))
		removed, err := trace.Sweep(root, trace.MaxAge, now)
		Expect(err).NotTo(HaveOccurred())
		Expect(removed).To(ConsistOf("riotbox-stale"))
		Expect(filepath.Join(root, "riotbox-stale")).NotTo(BeADirectory())
		Expect(filepath.Join(root, "riotbox-fresh")).To(BeADirectory())
	})

	It("uses the dir's own time when a session has no log", func() {
		root := GinkgoT().TempDir()
		dir := filepath.Join(root, "riotbox-nolog")
		Expect(os.MkdirAll(dir, 0o700)).To(Succeed())
		old := now.Add(-9 * 24 * time.Hour)
		Expect(os.Chtimes(dir, old, old)).To(Succeed())
		removed, err := trace.Sweep(root, trace.MaxAge, now)
		Expect(err).NotTo(HaveOccurred())
		Expect(removed).To(ConsistOf("riotbox-nolog"))
	})

	It("leaves what is not a valid session dir alone, including a link out of the root", func() {
		root, outside := GinkgoT().TempDir(), GinkgoT().TempDir()
		Expect(os.WriteFile(filepath.Join(outside, "keep"), []byte("x"), 0o600)).To(Succeed())
		Expect(os.Symlink(outside, filepath.Join(root, "riotbox-link"))).To(Succeed())
		Expect(os.MkdirAll(filepath.Join(root, ".hidden"), 0o700)).To(Succeed())
		old := now.Add(-30 * 24 * time.Hour)
		Expect(os.Chtimes(filepath.Join(root, ".hidden"), old, old)).To(Succeed())
		removed, err := trace.Sweep(root, trace.MaxAge, now)
		Expect(err).NotTo(HaveOccurred())
		Expect(removed).To(BeEmpty())
		Expect(filepath.Join(outside, "keep")).To(BeARegularFile())
		Expect(filepath.Join(root, ".hidden")).To(BeADirectory())
	})

	It("falls back to the dir's time when the log's is far in the future", func() {
		root := GinkgoT().TempDir()
		seed(root, "riotbox-touched", "x", now.Add(-8*24*time.Hour))
		future := now.Add(1000 * 24 * time.Hour)
		Expect(os.Chtimes(filepath.Join(root, "riotbox-touched", trace.LogName), future, future)).To(Succeed())
		removed, err := trace.Sweep(root, trace.MaxAge, now)
		Expect(err).NotTo(HaveOccurred())
		Expect(removed).To(ConsistOf("riotbox-touched"))
	})

	It("removes a session whose log and dir times are both far in the future", func() {
		root := GinkgoT().TempDir()
		seed(root, "riotbox-forever", "x", now.Add(1000*24*time.Hour))
		removed, err := trace.Sweep(root, trace.MaxAge, now)
		Expect(err).NotTo(HaveOccurred())
		Expect(removed).To(ConsistOf("riotbox-forever"))
	})

	It("keeps a session whose log is slightly ahead of now (clock skew)", func() {
		root := GinkgoT().TempDir()
		seed(root, "riotbox-skew", "x", now.Add(30*time.Minute))
		removed, err := trace.Sweep(root, trace.MaxAge, now)
		Expect(err).NotTo(HaveOccurred())
		Expect(removed).To(BeEmpty())
		Expect(filepath.Join(root, "riotbox-skew")).To(BeADirectory())
	})

	It("does nothing when the root does not exist", func() {
		removed, err := trace.Sweep(filepath.Join(GinkgoT().TempDir(), "missing"), trace.MaxAge, now)
		Expect(err).NotTo(HaveOccurred())
		Expect(removed).To(BeEmpty())
	})
})
