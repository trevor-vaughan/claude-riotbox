package main_test

import (
	"bufio"
	"io"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"
	"github.com/onsi/gomega/gbytes"
	"github.com/onsi/gomega/gexec"
)

var _ = Describe("hostlink verbs", func() {
	start := func(args ...string) *gexec.Session {
		s, err := gexec.Start(exec.Command(binary, args...), GinkgoWriter, GinkgoWriter)
		Expect(err).NotTo(HaveOccurred())
		DeferCleanup(func() { s.Kill().Wait(5 * time.Second) })
		return s
	}

	It("refuses a relay target that is not an IP address", func() {
		s := start("hostlink-relay", "--socket", "/nonexistent/s", "--ports", "/nonexistent/p", "--target", "host.example")
		Eventually(s).Should(gexec.Exit(2))
		Expect(s.Err).To(gbytes.Say(`--target host.example is not an IP address`))
	})

	DescribeTable("refuses a proxy that is not http://host:port",
		func(proxy string) {
			s := start("hostlink-listen", "--ports", "/nonexistent/p", "--proxy", proxy)
			Eventually(s).Should(gexec.Exit(2))
			Expect(s.Err).To(gbytes.Say("is not http://host:port"))
		},
		Entry("no port", "http://s1-egress"),
		Entry("https", "https://s1-egress:3128"),
		Entry("not a URL", "s1-egress:3128"),
	)

	It("serves the relay on a fresh 0600 socket, replacing a stale file, and refuses an unlisted port", func() {
		dir, err := os.MkdirTemp("", "hl")
		Expect(err).NotTo(HaveOccurred())
		DeferCleanup(os.RemoveAll, dir)
		sock := filepath.Join(dir, "relay.sock")
		Expect(os.WriteFile(sock, nil, 0o600)).To(Succeed())
		start("hostlink-relay", "--socket", sock, "--ports", filepath.Join(dir, "none"), "--target", "127.0.0.1")
		var c net.Conn
		Eventually(func() (err error) { c, err = net.Dial("unix", sock); return err }, 5*time.Second).Should(Succeed())
		DeferCleanup(c.Close)
		info, err := os.Stat(sock)
		Expect(err).NotTo(HaveOccurred())
		Expect(info.Mode().Perm()).To(Equal(os.FileMode(0o600)))
		_, err = c.Write([]byte("CONNECT host.containers.internal:22 HTTP/1.1\r\n\r\n"))
		Expect(err).NotTo(HaveOccurred())
		line, err := bufio.NewReader(c).ReadString('\n')
		Expect(err).NotTo(HaveOccurred())
		Expect(line).To(Equal("HTTP/1.1 403 Forbidden\r\n"))
	})

	Describe("connect-tunnel", func() {
		// fakeProxy answers the first CONNECT with status and, on 200,
		// echoes the tunnel until its client half-closes. It sends the
		// request line it read on lines.
		fakeProxy := func(status string) (addr string, lines chan string) {
			l, err := net.Listen("tcp", "127.0.0.1:0")
			Expect(err).NotTo(HaveOccurred())
			DeferCleanup(l.Close)
			lines = make(chan string, 1)
			go func() {
				c, err := l.Accept()
				if err != nil {
					return
				}
				defer func() { _ = c.Close() }() // the exchange is over
				r := bufio.NewReader(c)
				first, _ := r.ReadString('\n')
				lines <- strings.TrimRight(first, "\r\n")
				for {
					line, err := r.ReadString('\n')
					if err != nil || line == "\r\n" {
						break
					}
				}
				_, _ = io.WriteString(c, "HTTP/1.1 "+status+"\r\n\r\n")
				if status == "200 OK" {
					_, _ = io.Copy(c, r)
				}
			}()
			return "http://" + l.Addr().String(), lines
		}

		It("tunnels stdin and stdout through the proxy to the host and port", func() {
			proxy, lines := fakeProxy("200 OK")
			cmd := exec.Command(binary, "connect-tunnel", "--proxy", proxy, "git.example.com", "22")
			cmd.Stdin = strings.NewReader("ping")
			s, err := gexec.Start(cmd, nil, GinkgoWriter)
			Expect(err).NotTo(HaveOccurred())
			DeferCleanup(func() { s.Kill().Wait(5 * time.Second) })
			Eventually(s, 5*time.Second).Should(gexec.Exit(0))
			Expect(s.Out.Contents()).To(Equal([]byte("ping")))
			Expect(<-lines).To(Equal("CONNECT git.example.com:22 HTTP/1.1"))
		})

		It("brackets an IPv6 literal in the authority", func() {
			proxy, lines := fakeProxy("200 OK")
			cmd := exec.Command(binary, "connect-tunnel", "--proxy", proxy, "2001:db8::1", "22")
			cmd.Stdin = strings.NewReader("")
			s, err := gexec.Start(cmd, nil, GinkgoWriter)
			Expect(err).NotTo(HaveOccurred())
			DeferCleanup(func() { s.Kill().Wait(5 * time.Second) })
			Eventually(s, 5*time.Second).Should(gexec.Exit(0))
			Expect(<-lines).To(Equal("CONNECT [2001:db8::1]:22 HTTP/1.1"))
		})

		It("exits 1 naming the refusal when the proxy answers 403", func() {
			proxy, _ := fakeProxy("403 Forbidden")
			cmd := exec.Command(binary, "connect-tunnel", "--proxy", proxy, "git.example.com", "22")
			cmd.Stdin = strings.NewReader("")
			s, err := gexec.Start(cmd, GinkgoWriter, GinkgoWriter)
			Expect(err).NotTo(HaveOccurred())
			DeferCleanup(func() { s.Kill().Wait(5 * time.Second) })
			Eventually(s, 5*time.Second).Should(gexec.Exit(1))
			Expect(s.Err).To(gbytes.Say(`connect-tunnel: the proxy refused: "HTTP/1.1 403 Forbidden"`))
		})

		DescribeTable("refuses what is not a proxy URL, a host or a port",
			func(proxy, host, port string) {
				cmd := exec.Command(binary, "connect-tunnel", "--proxy", proxy, host, port)
				cmd.Stdin = strings.NewReader("")
				s, err := gexec.Start(cmd, GinkgoWriter, GinkgoWriter)
				Expect(err).NotTo(HaveOccurred())
				DeferCleanup(func() { s.Kill().Wait(5 * time.Second) })
				Eventually(s).Should(gexec.Exit(2))
			},
			Entry("proxy without a port", "http://s1-egress", "git.example.com", "22"),
			Entry("https proxy", "https://s1-egress:3128", "git.example.com", "22"),
			Entry("empty host", "http://127.0.0.1:1", "", "22"),
			Entry("host with a space", "http://127.0.0.1:1", "a b", "22"),
			Entry("host that injects a header", "http://127.0.0.1:1", "a.example\r\nX: y", "22"),
			Entry("port zero", "http://127.0.0.1:1", "git.example.com", "0"),
			Entry("port too large", "http://127.0.0.1:1", "git.example.com", "65536"),
			Entry("port not a number", "http://127.0.0.1:1", "git.example.com", "ssh"),
		)
	})
})
