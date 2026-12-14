package envoyconfig_test

import (
	"net/netip"
	"regexp"
	"slices"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"

	"github.com/trevor-vaughan/claude-riotbox/internal/egress/envoyconfig"
	"github.com/trevor-vaughan/claude-riotbox/internal/egress/policy"
)

func ipE(cidr string, port, end int) policy.Entry {
	return policy.Entry{Prefix: netip.MustParsePrefix(cidr), Port: port, PortEnd: end}
}

// authorityRegexes are the :authority regexes of the routes of the "deny"
// virtual host for which keep returns true, in order. Routes without a
// header match (the plain refusals) are left out.
func authorityRegexes(rds []byte, keep func(route map[string]any) bool) []string {
	var out []string
	for _, r := range vhostOf(rds, "deny")["routes"].([]any) {
		route := r.(map[string]any)
		headers, ok := route["match"].(map[string]any)["headers"].([]any)
		if ok && keep(route) {
			out = append(out, dig(headers, 0, "string_match", "safe_regex", "regex").(string))
		}
	}
	return out
}

// allowRegexes are those of the routes that tunnel to the forward proxy.
func allowRegexes(rds []byte) []string {
	return authorityRegexes(rds, func(r map[string]any) bool {
		route, ok := r["route"].(map[string]any)
		return ok && route["cluster"] == "egress"
	})
}

// firstRoute is the name of the first route of the "deny" virtual host that
// a request with this :authority reaches, a CONNECT or not.
func firstRoute(rds []byte, authority string, connect bool) string {
	for _, r := range vhostOf(rds, "deny")["routes"].([]any) {
		route := r.(map[string]any)
		match := route["match"].(map[string]any)
		if _, isConnect := match["connect_matcher"]; isConnect != connect {
			continue
		}
		if headers, ok := match["headers"].([]any); ok &&
			!regexp.MustCompile(dig(headers, 0, "string_match", "safe_regex", "regex").(string)).MatchString(authority) {
			continue
		}
		return route["name"].(string)
	}
	return ""
}

// routeIndex is the position in the "deny" virtual host of the first route
// for which is returns true, or -1.
func routeIndex(rds []byte, is func(route, match map[string]any) bool) int {
	for i, r := range vhostOf(rds, "deny")["routes"].([]any) {
		route := r.(map[string]any)
		if is(route, route["match"].(map[string]any)) {
			return i
		}
	}
	return -1
}

func routeMatching(authority string) func(route, match map[string]any) bool {
	return func(_, match map[string]any) bool {
		headers, ok := match["headers"].([]any)
		return ok && regexp.MustCompile(dig(headers, 0, "string_match", "safe_regex", "regex").(string)).MatchString(authority)
	}
}

func refusal(connect bool) func(route, match map[string]any) bool {
	return func(route, match map[string]any) bool {
		_, isConnect := match["connect_matcher"]
		_, hasHeaders := match["headers"]
		return route["name"] == envoyconfig.VerdictDeny && isConnect == connect && !hasHeaders
	}
}

var _ = Describe("IP entries", func() {
	It("renders an allowed CIDR as one CONNECT route in the catch-all host, never as a domain", func() {
		rds := envoyconfig.RenderRDS([]policy.Entry{{Host: "a.example", Port: 443}, ipE("10.1.0.0/24", 22, 0)}, nil, envoyconfig.Permissiveness{})
		res := allowRegexes(rds)
		Expect(res).To(HaveLen(1))
		re := regexp.MustCompile(res[0])
		Expect(re.MatchString("10.1.0.9:22")).To(BeTrue())
		Expect(re.MatchString("10.1.1.9:22")).To(BeFalse())
		Expect(re.MatchString("10.1.0.9:23")).To(BeFalse())
		for _, v := range dig(decode(rds), "resources", 0, "virtual_hosts").([]any) {
			vh := v.(map[string]any)
			for _, d := range vh["domains"].([]any) {
				Expect(d).NotTo(ContainSubstring("10.1"), "virtual host %v", vh["name"])
			}
			Expect(vh["name"]).NotTo(ContainSubstring("10.1"))
		}
	})

	It("keeps names, wildcards and IP routes apart", func() {
		rds := envoyconfig.RenderRDS([]policy.Entry{
			{Host: "*.example.org", Port: 1, PortEnd: 65535},
			{Host: "h.example", Port: 1, PortEnd: 65535},
			ipE("10.0.0.0/8", 22, 0),
		}, nil, envoyconfig.Permissiveness{})
		Expect(allowRegexes(rds)).To(HaveLen(2)) // the wildcard's and the IP's
		Expect(vhostOf(rds, "ports-h.example")).NotTo(BeNil())
	})

	// Policy sorts entries (merge), and the renderer keeps their order, as
	// it does for names.
	It("emits one route per IP entry, in the order of the entries", func() {
		a, b := ipE("10.1.0.0/24", 22, 0), ipE("10.2.0.0/24", 22, 0)
		one := allowRegexes(envoyconfig.RenderRDS([]policy.Entry{a, b}, nil, envoyconfig.Permissiveness{}))
		swapped := allowRegexes(envoyconfig.RenderRDS([]policy.Entry{b, a}, nil, envoyconfig.Permissiveness{}))
		Expect(one).To(HaveLen(2))
		Expect(swapped).To(Equal([]string{one[1], one[0]}))
		Expect(regexp.MustCompile(one[0]).MatchString("10.1.0.1:22")).To(BeTrue())
	})

	It("does not let a range covering the host's address reach host loopback", func() {
		hl := policy.Entry{Host: policy.HostLink, Port: 18000}
		wide := ipE("10.0.0.0/8", 1, 65535)
		rds := envoyconfig.RenderRDS([]policy.Entry{wide}, nil, envoyconfig.Permissiveness{})
		Expect(allowRegexes(rds)).To(HaveLen(1))
		Expect(regexp.MustCompile(allowRegexes(rds)[0]).MatchString(policy.HostLink + ":22")).To(BeFalse())
		Expect(vhostOf(rds, "hostlink")).To(BeNil())
		Expect(vhostOf(rds, "hostlink-rest")).To(BeNil())

		with := envoyconfig.RenderRDS([]policy.Entry{hl, wide}, nil, envoyconfig.Permissiveness{})
		without := envoyconfig.RenderRDS([]policy.Entry{hl}, nil, envoyconfig.Permissiveness{})
		Expect(vhostOf(with, "hostlink")).NotTo(BeNil())
		Expect(vhostOf(with, "hostlink")).To(Equal(vhostOf(without, "hostlink")))
		Expect(vhostOf(with, "hostlink-rest")).To(Equal(vhostOf(without, "hostlink-rest")))
	})

	Describe("in permissive = deny", func() {
		rds := func() []byte {
			return envoyconfig.RenderRDS(nil, nil, envoyconfig.Permissiveness{On: true, Denied: []policy.Entry{ipE("10.1.0.0/24", 22, 0)}})
		}

		It("refuses the canonical spelling and the looser ones a resolver reads", func() {
			res := authorityRegexes(rds(), func(r map[string]any) bool {
				return dig(r, "direct_response", "status") == float64(403)
			})
			Expect(res).NotTo(BeEmpty())
			matches := func(s string) bool {
				return slices.ContainsFunc(res, func(re string) bool { return regexp.MustCompile(re).MatchString(s) })
			}
			for _, s := range []string{"10.1.0.5:22", "010.001.000.005:22", "10.1.0.5.:22", "10.1.0.5:0022"} {
				Expect(matches(s)).To(BeTrue(), s)
			}
			for _, s := range []string{"10.2.0.5:22", "10.1.0.5:23", "10.1.0.5:222"} {
				Expect(matches(s)).To(BeFalse(), s)
			}
		})
	})

	It("orders the catch-all host: wildcards, then IP routes, then the 403 refusals", func() {
		rds := envoyconfig.RenderRDS([]policy.Entry{
			ipE("10.1.0.0/24", 22, 0),
			{Host: "*.s.example", Port: 1, PortEnd: 65535},
		}, nil, envoyconfig.Permissiveness{})
		wild := routeIndex(rds, routeMatching("x.s.example:22"))
		ip := routeIndex(rds, routeMatching("10.1.0.9:22"))
		refuseConnect := routeIndex(rds, refusal(true))
		refuseRest := routeIndex(rds, refusal(false))
		Expect(wild).To(BeNumerically(">=", 0))
		Expect(wild).To(BeNumerically("<", ip))
		Expect(ip).To(BeNumerically("<", refuseConnect))
		Expect(refuseConnect).To(BeNumerically("<", refuseRest))
	})

	It("tunnels to the allowed range and refuses everything else, plain HTTP included", func() {
		rds := envoyconfig.RenderRDS([]policy.Entry{ipE("10.1.0.0/24", 22, 0)}, nil, envoyconfig.Permissiveness{})
		Expect(firstRoute(rds, "10.1.0.5:22", true)).To(Equal(envoyconfig.VerdictAllow))
		Expect(firstRoute(rds, "10.2.0.5:22", true)).To(Equal(envoyconfig.VerdictDeny))
		// GET http://10.1.0.5:22/ must reach the 403 for the rest.
		Expect(firstRoute(rds, "10.1.0.5:22", false)).To(Equal(envoyconfig.VerdictDeny))
		Expect(routeIndex(rds, func(route, match map[string]any) bool {
			_, isConnect := match["connect_matcher"]
			return !isConnect && match["headers"] != nil
		})).To(Equal(-1))
	})

	Describe("in permissive mode", func() {
		It("allows a covered IP, and forwards an uncovered one as would-deny", func() {
			rds := envoyconfig.RenderRDS([]policy.Entry{ipE("10.1.0.0/24", 22, 0)}, nil, envoyconfig.Permissiveness{On: true})
			Expect(firstRoute(rds, "10.1.0.5:22", true)).To(Equal(envoyconfig.VerdictAllow))
			Expect(firstRoute(rds, "10.9.0.5:22", true)).To(Equal(envoyconfig.VerdictWouldDeny))
			ip := routeIndex(rds, routeMatching("10.1.0.5:22"))
			wouldDeny := routeIndex(rds, func(route, _ map[string]any) bool { return route["name"] == envoyconfig.VerdictWouldDeny })
			Expect(ip).To(BeNumerically(">=", 0))
			Expect(ip).To(BeNumerically("<", wouldDeny))
		})
	})

	It("leaves the name entries' virtual hosts as they are without the IP entry", func() {
		names := []policy.Entry{
			{Host: "a.example", Port: 443},
			{Host: "*.s.example", Port: 1, PortEnd: 65535},
			{Host: "h.example", Port: 1, PortEnd: 65535},
		}
		with := envoyconfig.RenderRDS(append(slices.Clone(names), ipE("10.1.0.0/24", 22, 0)), nil, envoyconfig.Permissiveness{})
		without := envoyconfig.RenderRDS(names, nil, envoyconfig.Permissiveness{})
		var vhosts []string
		for _, v := range dig(decode(with), "resources", 0, "virtual_hosts").([]any) {
			name := v.(map[string]any)["name"].(string)
			vhosts = append(vhosts, name)
			if name != "deny" {
				Expect(vhostOf(with, name)).To(Equal(vhostOf(without, name)), name)
			}
		}
		Expect(vhosts).To(Equal([]string{"allowed", "ports-h.example", "deny"}))
		Expect(allowRegexes(with)).To(HaveLen(len(allowRegexes(without)) + 1))
		Expect(vhostOf(with, "deny")["routes"]).To(HaveLen(len(vhostOf(without, "deny")["routes"].([]any)) + 1))
	})

	It("renders an IP entry beside an intercepted host", func() {
		entries := []policy.Entry{{Host: "api.example.com", Port: 443}, ipE("10.1.0.0/24", 22, 0)}
		intercepts := []envoyconfig.Intercept{{Host: "api.example.com", Header: "x-api-key"}}
		rds := envoyconfig.RenderRDS(entries, intercepts, envoyconfig.Permissiveness{})
		Expect(vhostOf(rds, "intercept-api.example.com")["domains"]).To(Equal([]any{"api.example.com:443"}))
		Expect(allowRegexes(rds)).To(HaveLen(1))
		Expect(envoyconfig.Check(entries, intercepts, envoyconfig.Permissiveness{})).To(Succeed())
	})

	Describe("Check with IP denies", func() {
		// Each denied /32 on a 1024-port range is six deny routes
		// (denyRangeChunk) per refusal site; the catch-all host is one site.
		denied := func(n int) []policy.Entry {
			var out []policy.Entry
			for i := 0; i < n; i++ {
				out = append(out, ipE(netip.PrefixFrom(netip.AddrFrom4([4]byte{10, 0, byte(i / 256), byte(i % 256)}), 32).String(), 1000, 2023))
			}
			return out
		}

		It("refuses a deny set over MaxDenyRoutes and accepts one under it", func() {
			perEntry := 6
			fits := envoyconfig.MaxDenyRoutes / perEntry
			Expect(envoyconfig.Check(nil, nil, envoyconfig.Permissiveness{On: true, Denied: denied(fits)})).To(Succeed())
			Expect(envoyconfig.Check(nil, nil, envoyconfig.Permissiveness{On: true, Denied: denied(fits + 1)})).To(MatchError(ContainSubstring("deny routes")))
		})
	})

	It("refuses more than MaxIPEntries IP entries", func() {
		var entries []policy.Entry
		for i := 0; i <= envoyconfig.MaxIPEntries; i++ {
			entries = append(entries, ipE(netip.PrefixFrom(netip.AddrFrom4([4]byte{10, byte(i / 256), byte(i % 256), 0}), 24).String(), 22, 0))
		}
		Expect(envoyconfig.Check(entries, nil, envoyconfig.Permissiveness{})).To(MatchError(ContainSubstring("IP entries")))
		Expect(envoyconfig.Check(entries[:envoyconfig.MaxIPEntries], nil, envoyconfig.Permissiveness{})).To(Succeed())
	})
})
