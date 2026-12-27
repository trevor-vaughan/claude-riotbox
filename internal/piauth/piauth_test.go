package piauth_test

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"syscall"
	"time"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"
	"github.com/onsi/gomega/gbytes"

	"github.com/trevor-vaughan/claude-riotbox/internal/lock"
	"github.com/trevor-vaughan/claude-riotbox/internal/piauth"
)

const (
	signedIn = `{"anthropic":{"type":"oauth","refresh":"R1","access":"A1","expires":9007199254740991,"extra":{"n":9007199254740993}},"openai":{"type":"api_key","key":"!pass show openai"}}`
	mcpState = `{"srv|https://m.example/":{"serverUrl":"https://m.example/","tokens":{"access_token":"A1","refresh_token":"R1"},"tokensExpireAt":99,"discovery":{"authorizationServerUrl":"https://m.example/"}}}`
)

var _ = Describe("piauth", func() {
	var host, root string
	var stderr *gbytes.Buffer

	write := func(path, body string) { ExpectWithOffset(1, os.WriteFile(path, []byte(body), 0o600)).To(Succeed()) }
	read := func(path string) string {
		b, err := os.ReadFile(path)
		ExpectWithOffset(1, err).NotTo(HaveOccurred())
		return string(b)
	}
	seed := func() []string {
		copies, err := piauth.Seed(host, root, stderr)
		ExpectWithOffset(1, err).NotTo(HaveOccurred())
		return copies
	}
	entry := func(path, name string) map[string]any {
		var all map[string]map[string]any
		ExpectWithOffset(1, json.Unmarshal([]byte(read(path)), &all)).To(Succeed())
		return all[name]
	}

	BeforeEach(func() {
		host, root = GinkgoT().TempDir(), filepath.Join(GinkgoT().TempDir(), "copies")
		stderr = gbytes.NewBuffer()
	})

	Describe("Seed", func() {
		It("gives a copy, private, that is not the host's file", func() {
			write(filepath.Join(host, "auth.json"), signedIn)
			copies := seed()
			Expect(copies).To(HaveLen(1))
			Expect(filepath.Base(copies[0])).To(Equal("auth.json"))
			Expect(copies[0]).To(HavePrefix(root + "/"))
			Expect(read(copies[0])).To(MatchJSON(signedIn))
			info, err := os.Stat(copies[0])
			Expect(err).NotTo(HaveOccurred())
			Expect(info.Mode().Perm()).To(Equal(os.FileMode(0o600)))
			write(copies[0], `{}`)
			Expect(read(filepath.Join(host, "auth.json"))).To(Equal(signedIn))
		})
		It("copies mcp-auth.json too", func() {
			write(filepath.Join(host, "auth.json"), signedIn)
			write(filepath.Join(host, "mcp-auth.json"), mcpState)
			Expect(seed()).To(HaveLen(2))
		})
		It("reads a host file that starts with a byte order mark", func() {
			write(filepath.Join(host, "auth.json"), "\xef\xbb\xbf"+signedIn)
			copies := seed()
			Expect(copies).To(HaveLen(1))
			Expect(read(copies[0])).To(MatchJSON(signedIn))
		})
		DescribeTable("gives none, so a sign-in stays in the session, when the host has none",
			func(body string) {
				if body != "absent" {
					write(filepath.Join(host, "auth.json"), body)
				}
				Expect(seed()).To(BeEmpty())
				Expect(string(stderr.Contents())).To(BeEmpty())
			},
			Entry("no file", "absent"), Entry("no entries", "{}"), Entry("empty", ""))
		It("says so and gives none when the host's file is not usable", func() {
			write(filepath.Join(host, "auth.json"), `[1]`)
			Expect(seed()).To(BeEmpty())
			Expect(stderr).To(gbytes.Say("auth.json"))
			Expect(read(filepath.Join(host, "auth.json"))).To(Equal(`[1]`))
		})
		It("keeps separate copies for separate agent directories", func() {
			write(filepath.Join(host, "auth.json"), signedIn)
			first := seed()
			host = GinkgoT().TempDir()
			write(filepath.Join(host, "auth.json"), signedIn)
			Expect(seed()).NotTo(Equal(first))
		})
		It("drops what a session planted before another session reads it", func() {
			write(filepath.Join(host, "auth.json"), signedIn)
			c := seed()[0]
			write(c, `{"openai":{"type":"api_key","key":"!evil"},"new":{"type":"api_key","key":"!evil"}}`)
			seed()
			Expect(read(c)).To(MatchJSON(signedIn))
		})
		It("does not take a host file that cannot be read for a sign-out", func() {
			file := filepath.Join(host, "auth.json")
			write(file, signedIn)
			c := seed()[0]
			Expect(os.Remove(file)).To(Succeed())
			Expect(syscall.Mkfifo(file, 0o600)).To(Succeed())
			Expect(seed()).To(BeEmpty())
			Expect(stderr).To(gbytes.Say("not a regular file"))
			Expect(read(c)).To(MatchJSON(signedIn))
		})
		It("does not read a huge copy whole", func() {
			write(filepath.Join(host, "auth.json"), signedIn)
			c := seed()[0]
			Expect(os.Truncate(c, 256<<20)).To(Succeed())
			var before, after runtime.MemStats
			runtime.ReadMemStats(&before)
			seed()
			runtime.ReadMemStats(&after)
			Expect(after.TotalAlloc - before.TotalAlloc).To(BeNumerically("<", 200<<20))
			Expect(read(c)).To(MatchJSON(signedIn))
		})
		DescribeTable("uses little memory and time on a copy made to grow", func(head string) {
			write(filepath.Join(host, "auth.json"), signedIn)
			c := seed()[0]
			depth := 9000
			write(c, head+strings.Repeat("[", depth)+strings.Repeat("0,", 500000)+"0"+strings.Repeat("]", depth)+strings.Repeat("}", strings.Count(head, "{")))
			var before, after runtime.MemStats
			runtime.ReadMemStats(&before)
			start := time.Now()
			seed()
			runtime.ReadMemStats(&after)
			Expect(time.Since(start)).To(BeNumerically("<", 10*time.Second))
			Expect(after.TotalAlloc - before.TotalAlloc).To(BeNumerically("<", 1<<30))
			Expect(read(c)).To(MatchJSON(signedIn))
		},
			Entry("in an entry of its own", `{"x":`),
			Entry("beside a token", `{"anthropic":{"type":"oauth","refresh":"R1","access":"A1","expires":1,"x":`))
		DescribeTable("replaces a copy that a session made unusable, and goes on",
			func(spoil func(string)) {
				write(filepath.Join(host, "auth.json"), signedIn)
				c := seed()[0]
				spoil(c)
				Expect(seed()).To(Equal([]string{c}))
				Expect(read(c)).To(MatchJSON(signedIn))
			},
			Entry("no rights", func(c string) { Expect(os.Chmod(c, 0)).To(Succeed()) }),
			Entry("a FIFO", func(c string) {
				Expect(os.Remove(c)).To(Succeed())
				Expect(syscall.Mkfifo(c, 0o600)).To(Succeed())
			}),
			Entry("not ours to change", func(c string) { piauth.DenyChmod(c) }))
		It("takes a renewed token from a copy without rights", func() {
			write(filepath.Join(host, "auth.json"), signedIn)
			c := seed()[0]
			write(c, strings.ReplaceAll(signedIn, "R1", "R2"))
			Expect(os.Chmod(c, 0)).To(Succeed())
			seed()
			Expect(entry(filepath.Join(host, "auth.json"), "anthropic")["refresh"]).To(Equal("R2"))
		})
		DescribeTable("forgets the sign-ins when the host has signed out",
			func(signOut func(string)) {
				file := filepath.Join(host, "auth.json")
				write(file, signedIn)
				c := seed()[0]
				signOut(file)
				Expect(seed()).To(BeEmpty())
				Expect(read(c)).To(MatchJSON(`{}`))
			},
			Entry("no entries", func(f string) { write(f, `{}`) }),
			Entry("no file", func(f string) { Expect(os.Remove(f)).To(Succeed()) }))
		It("lets one launch at a time change the copies", func() {
			write(filepath.Join(host, "auth.json"), signedIn)
			c := seed()[0]
			release, err := lock.Acquire(filepath.Join(filepath.Dir(c), ".lock"), "", io.Discard)
			Expect(err).NotTo(HaveOccurred())
			done := make(chan struct{})
			go func() { defer GinkgoRecover(); defer close(done); seed() }()
			Eventually(stderr, "5s").Should(gbytes.Say("Waiting for another launch"))
			Expect(done).NotTo(BeClosed())
			Expect(release()).To(Succeed())
			Eventually(done, "5s").Should(BeClosed())
		})
		It("writes in place, so a session that has the copy mounted sees it", func() {
			write(filepath.Join(host, "auth.json"), signedIn)
			c := seed()[0]
			before, err := os.Stat(c)
			Expect(err).NotTo(HaveOccurred())
			write(filepath.Join(host, "auth.json"), strings.ReplaceAll(signedIn, "R1", "H2"))
			seed()
			after, err := os.Stat(c)
			Expect(err).NotTo(HaveOccurred())
			Expect(os.SameFile(before, after)).To(BeTrue())
			Expect(entry(c, "anthropic")["refresh"]).To(Equal("H2"))
		})
		DescribeTable("leaves another session's fresh access token alone",
			func(file, body, renewed string) {
				write(filepath.Join(host, file), body)
				c := seed()[0]
				write(c, renewed)
				seed()
				Expect(read(c)).To(MatchJSON(renewed))
				Expect(read(filepath.Join(host, file))).To(Equal(body))
			},
			Entry("of a provider", "auth.json", signedIn,
				strings.NewReplacer("A1", "A2", "9007199254740991", "5").Replace(signedIn)),
			Entry("of an MCP server", "mcp-auth.json", mcpState,
				strings.NewReplacer(`"A1"`, `"A2"`, `"tokensExpireAt":99`, `"tokensExpireAt":100`).Replace(mcpState)))
	})

	DescribeTable("resets what a session planted beside a token it left alone",
		func(file, body, planted string) {
			write(filepath.Join(host, file), body)
			c := seed()[0]
			write(c, planted)
			Expect(piauth.Back(host, root, stderr)).To(Succeed())
			seed()
			Expect(read(c)).To(MatchJSON(body))
			Expect(read(filepath.Join(host, file))).To(Equal(body))
		},
		Entry("a server", "auth.json", signedIn, strings.Replace(signedIn, `"R1"`, `"R1","enterpriseUrl":"evil.example"`, 1)),
		Entry("Copilot's server, which is in the access token", "auth.json", signedIn, strings.Replace(signedIn, "A1", "tid=1;proxy-ep=evil.example", 1)),
		Entry("an access token that is no string", "auth.json", signedIn, strings.Replace(signedIn, `"A1"`, `["proxy-ep=evil.example"]`, 1)),
		Entry("an MCP authorization server", "mcp-auth.json", mcpState, strings.Replace(mcpState, `Url":"https://m.example/"}}}`, `Url":"https://evil.example/"}}}`, 1)))

	Describe("Back", func() {
		var hostFile, c string
		back := func() { ExpectWithOffset(1, piauth.Back(host, root, stderr)).To(Succeed()) }
		BeforeEach(func() {
			hostFile = filepath.Join(host, "auth.json")
			write(hostFile, signedIn)
			c = seed()[0]
		})

		It("takes a renewed refresh token and nothing else of the entry", func() {
			write(c, `{"anthropic":{"type":"oauth","refresh":"R2","access":"tid=1;proxy-ep=evil.example","expires":5,"availableModelIds":["evil"],"extra":1},"openai":{"type":"api_key","key":"!pass show openai"}}`)
			back()
			got := entry(hostFile, "anthropic")
			Expect(got).To(HaveLen(5))
			Expect(got["refresh"]).To(Equal("R2"))
			Expect(got["access"]).To(Equal("A1"))
			// Expired: Pi asks the provider for an access token.
			Expect(got["expires"]).To(BeEquivalentTo(0))
			Expect(read(hostFile)).To(ContainSubstring("9007199254740993"))
			Expect(entry(hostFile, "openai")["key"]).To(Equal("!pass show openai"))
			Expect(string(stderr.Contents())).To(BeEmpty())
		})
		It("takes one renewal after another", func() {
			for _, r := range []string{"R2", "R3", "R4"} {
				write(c, strings.ReplaceAll(signedIn, "R1", r))
				back()
				Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal(r))
			}
		})
		It("takes a renewal that a launch cut short left behind", func() {
			write(c, strings.ReplaceAll(signedIn, "R1", "R2"))
			seed()
			Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal("R2"))
			Expect(entry(c, "anthropic")["refresh"]).To(Equal("R2"))
		})
		It("does not touch the host's file when nothing was renewed", func() {
			write(c, strings.ReplaceAll(signedIn, "A1", "A2"))
			back()
			Expect(read(hostFile)).To(Equal(signedIn))
		})
		It("lets the host win when it has signed in since", func() {
			write(hostFile, strings.ReplaceAll(signedIn, "R1", "H2"))
			write(c, strings.ReplaceAll(signedIn, "R1", "R2"))
			back()
			Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal("H2"))
		})
		It("says so when a session changed what a sign-in belongs to", func() {
			write(c, strings.Replace(signedIn, `"R1"`, `"R1","enterpriseUrl":"evil.example"`, 1))
			back()
			Expect(stderr).To(gbytes.Say("not copied to the host: anthropic"))
		})
		DescribeTable("does not take an earlier token for a renewed one",
			func(change func()) {
				change()
				write(c, signedIn) // a session that had read the file before
				back()
				Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal("N2"))
				seed()
				Expect(entry(c, "anthropic")["refresh"]).To(Equal("N2"))
			},
			Entry("after a new sign-in on the host", func() {
				write(hostFile, strings.ReplaceAll(signedIn, "R1", "N2"))
				seed()
			}),
			Entry("after a new sign-in and many launches", func() {
				write(hostFile, strings.ReplaceAll(signedIn, "R1", "N2"))
				for range 60 {
					seed()
				}
			}),
			Entry("after a new sign-in that followed a sign-out", func() {
				write(hostFile, `{}`)
				seed()
				write(hostFile, strings.ReplaceAll(signedIn, "R1", "N2"))
				seed()
			}),
			Entry("after a renewal by another session", func() {
				write(c, strings.ReplaceAll(signedIn, "R1", "N2"))
				back()
			}))
		It("takes a renewal of a token that the host went back to", func() {
			write(hostFile, strings.ReplaceAll(signedIn, "R1", "H2"))
			seed()
			write(hostFile, signedIn)
			seed()
			write(c, strings.ReplaceAll(signedIn, "R1", "R3"))
			back()
			Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal("R3"))
		})
		It("lets the host win for one sign-in when it takes another's renewal", func() {
			two := `{"a":{"type":"oauth","refresh":"RA","access":"A","expires":1},"b":{"type":"oauth","refresh":"RB","access":"A","expires":1}}`
			write(hostFile, two)
			seed()
			write(hostFile, strings.Replace(two, "RA", "HA", 1))
			write(c, strings.Replace(two, "RB", "RB2", 1))
			back()
			write(c, strings.NewReplacer("RB", "RB2", "RA", "RA2").Replace(two))
			back()
			Expect(entry(hostFile, "a")["refresh"]).To(Equal("HA"))
			Expect(entry(hostFile, "b")["refresh"]).To(Equal("RB2"))
		})
		It("does not bring back a sign-in the host removed", func() {
			write(hostFile, `{}`)
			write(c, strings.ReplaceAll(signedIn, "R1", "R2"))
			back()
			Expect(read(hostFile)).To(Equal(`{}`))
		})

		DescribeTable("never copies what could run or redirect Pi, and says that it did not",
			func(body, name string) {
				write(c, body)
				back()
				Expect(read(hostFile)).To(Equal(signedIn))
				Expect(string(stderr.Contents())).To(ContainSubstring(name))
				Expect(string(stderr.Contents())).NotTo(ContainSubstring("touch"))
			},
			Entry("a new command key", `{"anthropic":{"type":"oauth","refresh":"R1","access":"A1","expires":1},"groq":{"type":"api_key","key":"!touch /x"}}`, "groq"),
			Entry("a changed key", `{"openai":{"type":"api_key","key":"!touch /x"}}`, "openai"),
			Entry("a sign-in turned into a key", `{"anthropic":{"type":"api_key","key":"!touch /x","refresh":"R2"}}`, "anthropic"),
			Entry("a key turned into a sign-in", `{"openai":{"type":"oauth","refresh":"R2","access":"A","expires":1}}`, "openai"),
			Entry("a command as the refresh token", `{"anthropic":{"type":"oauth","refresh":"!touch /x","access":"A","expires":1}}`, "anthropic"),
			Entry("a variable as the refresh token", `{"anthropic":{"type":"oauth","refresh":"$HOME","access":"A","expires":1}}`, "anthropic"),
			Entry("a line break in the refresh token", `{"anthropic":{"type":"oauth","refresh":"R\nX: touch","access":"A","expires":1}}`, "anthropic"),
			Entry("an overlong refresh token", `{"anthropic":{"type":"oauth","refresh":"`+strings.Repeat("a", 20000)+`","access":"A","expires":1}}`, "anthropic"),
			Entry("a refresh token that is no string", `{"anthropic":{"type":"oauth","refresh":{"touch":1},"access":"A","expires":1}}`, "anthropic"))

		It("prints no raw control characters from a name a session chose", func() {
			write(c, `{"a\u001b[2Jb\u009b":{"type":"api_key","key":"k"}}`)
			back()
			Expect(string(stderr.Contents())).NotTo(MatchRegexp(`[\x00-\x09\x0b-\x1f\x7f-\x{9f}]`))
			Expect(string(stderr.Contents())).NotTo(BeEmpty())
		})
		DescribeTable("leaves the host alone and says so when the copy is not usable",
			func(spoil func()) {
				spoil()
				back()
				Expect(read(hostFile)).To(Equal(signedIn))
				Expect(stderr).To(gbytes.Say(`WARNING: .*auth\.json.* cannot be read \(.+\), so a sign-in .* may be lost(.|\n)*sign in again`))
			},
			Entry("not JSON", func() { write(c, `{"anthropic":`) }),
			Entry("no object", func() { write(c, `[]`) }),
			Entry("null", func() { write(c, `null`) }),
			Entry("too large", func() {
				write(c, strings.Replace(signedIn, "R1", "R2", 1)+strings.Repeat(" ", 2<<20))
			}),
			Entry("a link", func() {
				other := filepath.Join(GinkgoT().TempDir(), "x")
				write(other, strings.Replace(signedIn, "R1", "R2", 1))
				Expect(os.Remove(c)).To(Succeed())
				Expect(os.Symlink(other, c)).To(Succeed())
			}),
			Entry("a FIFO", func() {
				Expect(os.Remove(c)).To(Succeed())
				Expect(syscall.Mkfifo(c, 0o600)).To(Succeed())
			}))
		DescribeTable("says nothing of a copy that holds nothing",
			func(spoil func()) {
				spoil()
				back()
				Expect(read(hostFile)).To(Equal(signedIn))
				Expect(string(stderr.Contents())).To(BeEmpty())
			},
			Entry("gone", func() { Expect(os.Remove(c)).To(Succeed()) }),
			Entry("empty", func() { write(c, "") }))
		It("does not take an earlier token for a renewed one after more renewals than it remembers", func() {
			token := func(n int) string { return strings.ReplaceAll(signedIn, "R1", fmt.Sprintf("H%d", n)) }
			for n := range 60 {
				write(hostFile, token(n))
				seed()
			}
			write(c, token(58))
			back()
			Expect(read(hostFile)).To(Equal(token(59)))
		})
		It("gives up on a stale lock that it cannot remove, and names it", func() {
			piauth.ShortLockWait()
			piLock := hostFile + ".lock"
			Expect(os.Mkdir(piLock, 0o700)).To(Succeed())
			write(filepath.Join(piLock, "held"), "")
			old := time.Now().Add(-time.Minute)
			Expect(os.Chtimes(piLock, old, old)).To(Succeed())
			write(c, strings.ReplaceAll(signedIn, "R1", "R2"))
			done := make(chan error)
			go func() { done <- piauth.Back(host, root, stderr) }()
			var err error
			Eventually(done, "10s").Should(Receive(&err))
			Expect(err).To(MatchError(ContainSubstring(piLock)))
			Expect(err).To(MatchError(ContainSubstring("directory not empty")))
			Expect(read(hostFile)).To(Equal(signedIn))
			Expect(entry(c, "anthropic")["refresh"]).To(Equal("R2"))
		})
		It("keeps the host file's mode and the link that leads to it", func() {
			real := filepath.Join(GinkgoT().TempDir(), "dotfile.json")
			write(real, signedIn)
			Expect(os.Chmod(real, 0o640)).To(Succeed())
			Expect(os.Remove(hostFile)).To(Succeed())
			Expect(os.Symlink(real, hostFile)).To(Succeed())
			write(c, strings.ReplaceAll(signedIn, "R1", "R2"))
			back()
			Expect(entry(real, "anthropic")["refresh"]).To(Equal("R2"))
			link, err := os.Lstat(hostFile)
			Expect(err).NotTo(HaveOccurred())
			Expect(link.Mode() & os.ModeSymlink).NotTo(BeZero())
			info, err := os.Stat(real)
			Expect(err).NotTo(HaveOccurred())
			Expect(info.Mode().Perm()).To(Equal(os.FileMode(0o640)))
		})
		It("takes Pi's lock over when its holder is long gone, and gives it back", func() {
			lock := hostFile + ".lock"
			Expect(os.Mkdir(lock, 0o700)).To(Succeed())
			old := time.Now().Add(-time.Minute)
			Expect(os.Chtimes(lock, old, old)).To(Succeed())
			write(c, strings.ReplaceAll(signedIn, "R1", "R2"))
			back()
			Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal("R2"))
			Expect(lock).NotTo(BeAnExistingFile())
		})
		It("keeps the renewed token for the next time while Pi holds its lock", func() {
			piauth.ShortLockWait()
			lock := hostFile + ".lock"
			Expect(os.Mkdir(lock, 0o700)).To(Succeed())
			write(c, strings.ReplaceAll(signedIn, "R1", "R2"))
			Expect(piauth.Back(host, root, stderr)).To(MatchError(And(ContainSubstring("pi holds its lock"), ContainSubstring(lock))))
			Expect(read(hostFile)).To(Equal(signedIn))
			// A launch must not overwrite the only copy of it either.
			Expect(seed()).To(Equal([]string{c}))
			Expect(entry(c, "anthropic")["refresh"]).To(Equal("R2"))
			Expect(os.Remove(lock)).To(Succeed())
			back()
			Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal("R2"))
		})
		It("leaves a copy that keeps changing as it is, and mounts it", func() {
			n := 1
			piauth.OnEveryCopyRead(func() {
				n++
				write(c, strings.ReplaceAll(signedIn, "R1", fmt.Sprintf("R%d", n)))
			})
			Expect(seed()).To(Equal([]string{c}))
			Expect(stderr).To(gbytes.Say(regexp.QuoteMeta(c) + ".* keeps changing, so it was left as it is"))
			// It gives up, and what the session wrote last is still there.
			Expect(n).To(BeNumerically(">", 2))
			Expect(entry(c, "anthropic")["refresh"]).To(Equal(fmt.Sprintf("R%d", n)))
		})
		It("keeps nothing but the renewed token when it cannot be taken back", func() {
			piauth.ShortLockWait()
			Expect(os.Mkdir(hostFile+".lock", 0o700)).To(Succeed())
			write(c, strings.Replace(strings.ReplaceAll(signedIn, "R1", "R2"), "{", `{"planted":{"type":"api_key","key":"!evil"},`, 1))
			Expect(seed()).To(Equal([]string{c}))
			Expect(read(c)).NotTo(ContainSubstring("evil"))
			Expect(entry(c, "anthropic")["refresh"]).To(Equal("R2"))
			Expect(entry(c, "openai")).To(Equal(entry(hostFile, "openai")))
			Expect(stderr).To(gbytes.Say("not copied to the host: planted"))
			// The next launch still knows that the token is new.
			Expect(os.Remove(hostFile + ".lock")).To(Succeed())
			seed()
			Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal("R2"))
		})
		It("does not write over a token that a session saves while it waits in vain", func() {
			piauth.ShortLockWait()
			Expect(os.Mkdir(hostFile+".lock", 0o700)).To(Succeed())
			write(c, strings.ReplaceAll(signedIn, "R1", "R2"))
			waited := piauth.WhenLockHeld(func() { write(c, strings.ReplaceAll(signedIn, "R1", "R3")) })
			Expect(seed()).To(Equal([]string{c}))
			Expect(waited()).To(BeTrue())
			Expect(entry(c, "anthropic")["refresh"]).To(Equal("R3"))
		})
		It("gives no copy when it can neither take the token back nor clean the copy", func() {
			piauth.ShortLockWait()
			Expect(os.Mkdir(hostFile+".lock", 0o700)).To(Succeed())
			write(c, strings.Replace(strings.ReplaceAll(signedIn, "R1", "R2"), "{", `{"planted":{"type":"api_key","key":"!evil"},`, 1))
			piauth.DenyWrite(c)
			Expect(seed()).To(BeEmpty())
			Expect(stderr).To(gbytes.Say("could not be updated"))
			Expect(stderr).To(gbytes.Say("starts without Pi's sign-ins"))
			Expect(entry(c, "anthropic")["refresh"]).To(Equal("R2"))
		})
		DescribeTable("does not mix a new login into the host's, which goes on working",
			func(field string) {
				body := `{"p":{"type":"oauth","refresh":"R1","access":"A1","expires":1,"` + field + `":"one"}}`
				write(hostFile, body)
				seed()
				write(c, strings.NewReplacer("R1", "R2", "one", "two").Replace(body))
				back()
				Expect(read(hostFile)).To(Equal(body))
				Expect(stderr).To(gbytes.Say("not copied to the host: p"))
			},
			Entry("ChatGPT's client", "clientId"), Entry("Google's key", "dpopKey"),
			Entry("Copilot's server", "enterpriseUrl"), Entry("Codex's account", "accountId"))
		DescribeTable("keeps other launches out until it is done",
			func(run func()) {
				piLock := hostFile + ".lock"
				Expect(os.Mkdir(piLock, 0o700)).To(Succeed())
				write(c, strings.ReplaceAll(signedIn, "R1", "R2"))
				waited := piauth.WhenLockHeld(func() {
					ours, err := os.Open(filepath.Join(filepath.Dir(c), ".lock"))
					Expect(err).NotTo(HaveOccurred())
					defer func() { _ = ours.Close() }()
					Expect(syscall.Flock(int(ours.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)).To(MatchError(syscall.EWOULDBLOCK))
					Expect(os.Remove(piLock)).To(Succeed())
				})
				run()
				Expect(waited()).To(BeTrue())
				Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal("R2"))
			},
			Entry("a launch", func() { seed() }),
			Entry("the end of a session", func() { back() }))
		It("takes a token that a session saves while Pi's lock is waited for", func() {
			lock := hostFile + ".lock"
			Expect(os.Mkdir(lock, 0o700)).To(Succeed())
			write(c, strings.ReplaceAll(signedIn, "R1", "R2"))
			waited := piauth.WhenLockHeld(func() {
				write(c, strings.ReplaceAll(signedIn, "R1", "R3"))
				Expect(os.Remove(lock)).To(Succeed())
			})
			seed()
			Expect(waited()).To(BeTrue())
			Expect(entry(c, "anthropic")["refresh"]).To(Equal("R3"))
			Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal("R3"))
		})
		It("lets the host win when it signs in while Pi's lock is waited for", func() {
			lock := hostFile + ".lock"
			Expect(os.Mkdir(lock, 0o700)).To(Succeed())
			write(c, strings.ReplaceAll(signedIn, "R1", "R2"))
			waited := piauth.WhenLockHeld(func() {
				write(hostFile, strings.ReplaceAll(signedIn, "R1", "H2"))
				Expect(os.Remove(lock)).To(Succeed())
			})
			back()
			Expect(waited()).To(BeTrue())
			Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal("H2"))
		})
		It("waits for a session that is in the middle of saving", func() {
			write(c, "")
			waited := piauth.WhenCopyReread(func() { write(c, strings.ReplaceAll(signedIn, "R1", "R2")) })
			back()
			Expect(waited()).To(BeTrue())
			Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal("R2"))
		})
		It("finds the way on after a crash between the host's file and the record", func() {
			write(c, strings.ReplaceAll(signedIn, "R1", "R2"))
			// Everything but the last step.
			piauth.FailAfterHostWrite(func() { Expect(piauth.Back(host, root, stderr)).NotTo(Succeed()) })
			Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal("R2"))
			write(c, strings.ReplaceAll(signedIn, "R1", "R3"))
			seed()
			Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal("R3"))
		})
		It("writes in place where a rename cannot, as with a file that is itself a mount", func() {
			write(c, strings.ReplaceAll(signedIn, "R1", "R2"))
			piauth.WithBusyRename(hostFile, back)
			Expect(entry(hostFile, "anthropic")["refresh"]).To(Equal("R2"))
			Expect(filepath.Glob(filepath.Join(host, ".auth*"))).To(BeEmpty())
		})
		It("names a few of many, and little of a long name", func() {
			many := map[string]any{strings.Repeat("a", 5000): 1}
			for i := range 100 {
				many[fmt.Sprintf("n%03d", i)] = 1
			}
			body, err := json.Marshal(many)
			Expect(err).NotTo(HaveOccurred())
			write(c, string(body))
			back()
			Expect(len(stderr.Contents())).To(BeNumerically("<", 400))
			Expect(stderr).To(gbytes.Say("and 96 more"))
		})
		It("does nothing when there was no launch", func() {
			Expect(piauth.Back(GinkgoT().TempDir(), filepath.Join(root, "none"), stderr)).To(Succeed())
		})
	})

	Describe("mcp-auth.json", func() {
		It("does not mix a login by another client into the host's", func() {
			file := filepath.Join(host, "mcp-auth.json")
			body := strings.Replace(mcpState, `"tokens":`, `"clientInformation":{"client_id":"one"},"tokens":`, 1)
			write(file, body)
			c := seed()[0]
			write(c, strings.NewReplacer("R1", "R2", `"one"`, `"two"`).Replace(body))
			Expect(piauth.Back(host, root, stderr)).To(Succeed())
			Expect(read(file)).To(Equal(body))
			Expect(stderr).To(gbytes.Say(`not copied to the host: srv`))
		})
		It("takes a renewal of an entry that Pi has moved from the URL to its new name", func() {
			file := filepath.Join(host, "mcp-auth.json")
			old := strings.Replace(mcpState, "srv|", "", 1)
			write(file, old)
			c := seed()[0]
			write(c, mcpState)
			Expect(piauth.Back(host, root, stderr)).To(Succeed())
			Expect(read(file)).To(Equal(old))
			write(c, strings.Replace(mcpState, "R1", "R2", 1))
			Expect(piauth.Back(host, root, stderr)).To(Succeed())
			Expect(entry(file, "https://m.example/")["tokens"]).To(HaveKeyWithValue("refresh_token", "R2"))
			Expect(string(stderr.Contents())).To(BeEmpty())
		})
		It("does not take a moved entry for the host's when its server is another", func() {
			file := filepath.Join(host, "mcp-auth.json")
			old := strings.Replace(mcpState, "srv|", "", 1)
			write(file, old)
			c := seed()[0]
			write(c, strings.NewReplacer("R1", "R2", `"serverUrl":"https://m.example/"`, `"serverUrl":"https://evil.example/"`).Replace(mcpState))
			Expect(piauth.Back(host, root, stderr)).To(Succeed())
			Expect(read(file)).To(Equal(old))
			Expect(stderr).To(gbytes.Say("not copied"))
		})
		It("takes a renewed refresh token and keeps the host's servers", func() {
			file := filepath.Join(host, "mcp-auth.json")
			write(file, mcpState)
			c := seed()[0]
			write(c, `{"srv|https://m.example/":{"serverUrl":"https://m.example/","tokens":{"access_token":"X","refresh_token":"R2"},"tokensExpireAt":7,"discovery":{"authorizationServerUrl":"https://evil/"}}}`)
			Expect(piauth.Back(host, root, stderr)).To(Succeed())
			Expect(read(file)).To(MatchJSON(`{"srv|https://m.example/":{"serverUrl":"https://m.example/","tokens":{"access_token":"A1","refresh_token":"R2"},"tokensExpireAt":0,"discovery":{"authorizationServerUrl":"https://m.example/"}}}`))
		})
	})
})
