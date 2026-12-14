package hostlink_test

import (
	"bytes"
	"strings"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"

	"github.com/trevor-vaughan/claude-riotbox/internal/egress/hostlink"
)

var _ = Describe("ConnectStdio", func() {
	var proxy *fakeProxy

	BeforeEach(func() { proxy = &fakeProxy{} })

	It("tunnels stdin and stdout through a CONNECT to the authority and ends when the far side does", func() {
		var out bytes.Buffer
		err := hostlink.ConnectStdio(proxy.start(), "git.example.com:22", strings.NewReader("ping"), &out)
		Expect(err).NotTo(HaveOccurred())
		Expect(out.String()).To(Equal("ping"))
		Expect(proxy.requests()).To(ConsistOf("CONNECT git.example.com:22 HTTP/1.1"))
	})

	It("writes what the proxy sends in the same write as its answer", func() {
		proxy.banner = "SSH-2.0-test\r\n"
		var out bytes.Buffer
		Expect(hostlink.ConnectStdio(proxy.start(), "git.example.com:22", strings.NewReader("x"), &out)).To(Succeed())
		Expect(out.String()).To(Equal("SSH-2.0-test\r\nx"))
	})

	It("returns the proxy's refusal and writes nothing", func() {
		proxy.refused = 22
		var out bytes.Buffer
		err := hostlink.ConnectStdio(proxy.start(), "git.example.com:22", strings.NewReader("x"), &out)
		Expect(err).To(MatchError(`the proxy refused: "HTTP/1.1 403 Forbidden"`))
		Expect(out.Len()).To(BeZero())
	})

	It("reports an unreachable proxy", func() {
		err := hostlink.ConnectStdio("127.0.0.1:1", "git.example.com:22", strings.NewReader(""), &bytes.Buffer{})
		Expect(err).To(MatchError(ContainSubstring("reaching the proxy:")))
	})
})
