package envoyconfig_test

import (
	"fmt"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"

	"github.com/trevor-vaughan/claude-riotbox/internal/egress/envoyconfig"
	"github.com/trevor-vaughan/claude-riotbox/internal/egress/policy"
)

var _ = Describe("Check", func() {
	// ranges is n entries of 1024 ports each, n*1024 domains in all.
	ranges := func(n int) []policy.Entry {
		var out []policy.Entry
		for i := 0; i < n; i++ {
			out = append(out, policy.Entry{Host: fmt.Sprintf("h%d.example.com", i), Port: 1, PortEnd: policy.MaxPortRange})
		}
		return out
	}

	It("accepts an allowlist of exactly MaxDomains single-port domains", func() {
		Expect(envoyconfig.MaxDomains).To(Equal(65536))
		Expect(envoyconfig.Check(ranges(64), nil, envoyconfig.Permissiveness{})).To(Succeed())
	})

	It("refuses one domain more, naming the count and the cap", func() {
		err := envoyconfig.Check(append(ranges(64), policy.Entry{Host: "extra.example.com", Port: 443}), nil, envoyconfig.Permissiveness{})
		Expect(err).To(MatchError(ContainSubstring("65537 single-port domains, more than the 65536 allowed")))
		Expect(err).To(MatchError(ContainSubstring("fewer or narrower port ranges, or host:*")))
	})

	It("counts the intersection of a wildcard range with each host:* under it", func() {
		entries := []policy.Entry{{Host: "*.example.com", Port: 1, PortEnd: policy.MaxPortRange}}
		for i := 0; i < 64; i++ {
			entries = append(entries, policy.Entry{Host: fmt.Sprintf("h%d.example.com", i), Port: 1, PortEnd: 65535})
		}
		// 1024 wildcard domains alone; the 64 hosts add 64*1024 more.
		Expect(envoyconfig.Check(entries[:1], nil, envoyconfig.Permissiveness{})).To(Succeed())
		Expect(envoyconfig.Check(entries, nil, envoyconfig.Permissiveness{})).To(MatchError(ContainSubstring("66560 single-port domains")))
		Expect(envoyconfig.Check(entries[:63], nil, envoyconfig.Permissiveness{})).To(Succeed())
	})

	It("does not count a host's every-port entry", func() {
		Expect(envoyconfig.Check([]policy.Entry{{Host: "a.example.com", Port: 1, PortEnd: 65535}}, nil, envoyconfig.Permissiveness{})).To(Succeed())
	})
})

var _ = Describe("Check with permissive = deny", func() {
	// denied is n entries of kind plain, each of ports first-last.
	denied := func(n int, plain bool, first, last int) []policy.Entry {
		var out []policy.Entry
		for i := 0; i < n; i++ {
			e := policy.Entry{Host: fmt.Sprintf("d%d.example.com", i), Port: first, Plain: plain}
			if last != first {
				e.PortEnd = last
			}
			out = append(out, e)
		}
		return out
	}
	deny := func(d []policy.Entry) envoyconfig.Permissiveness {
		return envoyconfig.Permissiveness{On: true, Denied: d}
	}

	It("accepts exactly MaxDenyRoutes deny routes and refuses one more, naming the cause", func() {
		Expect(envoyconfig.MaxDenyRoutes).To(Equal(4096))
		Expect(envoyconfig.Check(nil, nil, deny(denied(4096, false, 443, 443)))).To(Succeed())
		err := envoyconfig.Check(nil, nil, deny(denied(4097, false, 443, 443)))
		Expect(err).To(MatchError(ContainSubstring("4097 deny routes, more than the 4096 allowed")))
	})

	It("counts each denied entry's routes once per refusal site of its kind", func() {
		// h.example:* adds a ports host: a second CONNECT refusal site.
		hostAll := []policy.Entry{{Host: "h.example", Port: 1, PortEnd: 65535}}
		Expect(envoyconfig.Check(hostAll, nil, deny(denied(2048, false, 443, 443)))).To(Succeed())
		Expect(envoyconfig.Check(hostAll, nil, deny(denied(2049, false, 443, 443)))).To(MatchError(ContainSubstring("4098 deny routes")))
		// a.example:443 adds the "allowed" host: a second non-CONNECT site.
		exact := []policy.Entry{{Host: "a.example", Port: 443}}
		Expect(envoyconfig.Check(exact, nil, deny(denied(2048, true, 80, 80)))).To(Succeed())
		Expect(envoyconfig.Check(exact, nil, deny(denied(2049, true, 80, 80)))).To(MatchError(ContainSubstring("4098 deny routes")))
		Expect(envoyconfig.Check(exact, nil, deny(denied(4096, false, 443, 443)))).To(Succeed(), "allowed has no CONNECT refusal")
	})

	It("counts a range as one route per 200 ports", func() {
		Expect(envoyconfig.Check(nil, nil, deny(denied(682, false, 1, policy.MaxPortRange)))).To(Succeed())
		Expect(envoyconfig.Check(nil, nil, deny(denied(683, false, 1, policy.MaxPortRange)))).To(MatchError(ContainSubstring("4098 deny routes")))
	})

	It("ignores Denied unless On, and denied host-loopback entries", func() {
		Expect(envoyconfig.Check(nil, nil, envoyconfig.Permissiveness{Denied: denied(5000, false, 443, 443)})).To(Succeed())
		var hl []policy.Entry
		for p := 1; p <= 5000; p++ {
			hl = append(hl, policy.Entry{Host: policy.HostLink, Port: p})
		}
		Expect(envoyconfig.Check(nil, nil, deny(hl))).To(Succeed())
	})
})
