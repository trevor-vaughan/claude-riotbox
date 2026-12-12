package envoyconfig_test

import (
	"regexp"
	"slices"
	"strconv"
	"strings"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"

	"github.com/trevor-vaughan/claude-riotbox/internal/egress/envoyconfig"
	"github.com/trevor-vaughan/claude-riotbox/internal/egress/policy"
)

// routesOf returns every route of every virtual host of an RDS rendering,
// keyed by the virtual host's name.
func routesOf(rds []byte) map[string][]map[string]any {
	out := map[string][]map[string]any{}
	for _, v := range dig(decode(rds), "resources", 0, "virtual_hosts").([]any) {
		vh := v.(map[string]any)
		for _, r := range vh["routes"].([]any) {
			out[vh["name"].(string)] = append(out[vh["name"].(string)], r.(map[string]any))
		}
	}
	return out
}

// vhostOf returns the virtual host of an RDS rendering named name, or nil.
func vhostOf(rds []byte, name string) map[string]any {
	for _, v := range dig(decode(rds), "resources", 0, "virtual_hosts").([]any) {
		if v.(map[string]any)["name"] == name {
			return v.(map[string]any)
		}
	}
	return nil
}

var _ = Describe("verdicts", func() {
	// everyKind renders every kind of virtual host: allowed, plain,
	// ports-HOST, a *.s:* regex route in deny, an interception, and the
	// host-loopback hosts, with wildcards covering host loopback.
	everyKind := append([]policy.Entry{
		{Host: policy.HostLink, Port: 18000},
		{Host: "p.example", Port: 80, Plain: true},
		{Host: "h.example", Port: 1, PortEnd: 65535},
		{Host: "*.w.example", Port: 1, PortEnd: 65535},
		{Host: "*.internal", Port: 443},
		{Host: "*.internal", Port: 80, Plain: true},
	}, sample...)
	intercepts := []envoyconfig.Intercept{{Host: "api.example.com"}}

	It("names every route allow or deny when enforcing", func() {
		for vh, routes := range routesOf(envoyconfig.RenderRDS(everyKind, intercepts, envoyconfig.Permissiveness{})) {
			for _, r := range routes {
				_, refuses := r["direct_response"]
				want := envoyconfig.VerdictAllow
				if refuses {
					want = envoyconfig.VerdictDeny
				}
				Expect(r["name"]).To(Equal(want), "virtual host %s", vh)
			}
		}
	})

	It("forwards every internet refusal as would-deny when permissive, keeping its match", func() {
		enforcing := routesOf(envoyconfig.RenderRDS(everyKind, intercepts, envoyconfig.Permissiveness{}))
		permissive := routesOf(envoyconfig.RenderRDS(everyKind, intercepts, envoyconfig.Permissiveness{On: true}))
		Expect(enforcing).To(HaveKey("hostlink"))
		Expect(enforcing).To(HaveKey("hostlink-rest"))
		Expect(enforcing).To(HaveKey("plain"))
		Expect(enforcing).To(HaveKey("ports-h.example"))
		Expect(enforcing).To(HaveKey("intercept-api.example.com"))
		Expect(permissive).To(HaveLen(len(enforcing)))
		for vh, routes := range enforcing {
			Expect(permissive[vh]).To(HaveLen(len(routes)), "virtual host %s", vh)
			for i, r := range routes {
				p := permissive[vh][i]
				Expect(p["match"]).To(Equal(r["match"]), "virtual host %s route %d", vh, i)
				_, refuses := r["direct_response"]
				switch {
				case !refuses:
					Expect(p).To(Equal(r))
				case vh == "hostlink" || vh == "hostlink-rest":
					Expect(p).To(Equal(r), "host loopback stays enforced")
				default:
					Expect(p["name"]).To(Equal(envoyconfig.VerdictWouldDeny))
					Expect(p).NotTo(HaveKey("direct_response"))
					Expect(dig(p, "route", "cluster")).To(Equal("egress"))
				}
			}
		}
	})

	It("tunnels a would-deny CONNECT and forwards other would-deny requests as plain HTTP", func() {
		deny := routesOf(envoyconfig.RenderRDS(nil, nil, envoyconfig.Permissiveness{On: true}))["deny"]
		Expect(deny).To(HaveLen(2))
		Expect(dig(deny[0], "match", "connect_matcher")).To(Equal(map[string]any{}))
		Expect(dig(deny[0], "route", "upgrade_configs", 0, "connect_config")).To(Equal(map[string]any{}))
		Expect(dig(deny[0], "route", "timeout")).To(Equal("0s"))
		Expect(dig(deny[1], "match", "prefix")).To(Equal("/"))
		Expect(dig(deny[1], "route", "timeout")).To(Equal("0s"))
	})

	It("tunnels a plain host's CONNECT as would-deny when permissive", func() {
		plain := routesOf(envoyconfig.RenderRDS(everyKind, intercepts, envoyconfig.Permissiveness{On: true}))["plain"]
		Expect(plain).To(HaveLen(2))
		Expect(plain[0]["name"]).To(Equal(envoyconfig.VerdictWouldDeny))
		Expect(dig(plain[0], "match", "connect_matcher")).To(Equal(map[string]any{}))
		Expect(dig(plain[0], "route", "upgrade_configs", 0, "connect_config")).To(Equal(map[string]any{}))
		Expect(plain[1]["name"]).To(Equal(envoyconfig.VerdictAllow))
	})

	It("keeps the deny host's regex allows ahead of its would-deny routes when permissive", func() {
		deny := routesOf(envoyconfig.RenderRDS(everyKind, intercepts, envoyconfig.Permissiveness{On: true}))["deny"]
		var names []any
		for _, r := range deny {
			names = append(names, r["name"])
		}
		Expect(names).To(Equal([]any{envoyconfig.VerdictAllow, envoyconfig.VerdictWouldDeny, envoyconfig.VerdictWouldDeny}))
		Expect(dig(deny[0], "match", "headers", 0, "name")).To(Equal(":authority"))
	})

	It("captures a host-loopback port a wildcard covers in hostlink-rest, refused, when permissive", func() {
		rest := vhostOf(envoyconfig.RenderRDS(everyKind, intercepts, envoyconfig.Permissiveness{On: true}), "hostlink-rest")
		Expect(rest).NotTo(BeNil())
		Expect(rest["domains"]).To(ContainElements(policy.HostLink+":443", policy.HostLink))
		for _, r := range rest["routes"].([]any) {
			Expect(r).To(HaveKeyWithValue("name", envoyconfig.VerdictDeny))
			Expect(dig(r, "direct_response", "status")).To(Equal(float64(403)))
		}
	})

	It("refuses host loopback when permissive even without an entry naming it", func() {
		Expect(routesOf(envoyconfig.RenderRDS(nil, nil, envoyconfig.Permissiveness{}))).NotTo(HaveKey("hostlink-rest"))
		rds := envoyconfig.RenderRDS(nil, nil, envoyconfig.Permissiveness{On: true})
		Expect(routesOf(rds)).NotTo(HaveKey("hostlink"))
		rest := vhostOf(rds, "hostlink-rest")
		Expect(rest).NotTo(BeNil())
		Expect(rest["domains"]).To(ContainElements(policy.HostLink, policy.HostLink+":*"))
		routes := rest["routes"].([]any)
		Expect(routes).NotTo(BeEmpty())
		for _, r := range routes {
			Expect(r).To(HaveKeyWithValue("name", envoyconfig.VerdictDeny))
			Expect(dig(r, "direct_response", "status")).To(Equal(float64(403)))
		}
	})

	It("logs the verdict, and the listener does not depend on the mode", func() {
		enforcing := envoyconfig.Render("s", sample, nil, envoyconfig.Permissiveness{})
		permissive := envoyconfig.Render("s", sample, nil, envoyconfig.Permissiveness{On: true})
		Expect(permissive.LDS).To(Equal(enforcing.LDS))
		hcm := dig(decode(enforcing.LDS), "resources", 0, "filter_chains", 0, "filters", 0, "typed_config")
		Expect(dig(hcm, "access_log", 0, "typed_config", "log_format", "json_format", "verdict")).To(Equal("%ROUTE_NAME%"))
	})

	Describe("with permissive = deny", func() {
		on := envoyconfig.Permissiveness{On: true}
		deny := func(denied ...policy.Entry) envoyconfig.Permissiveness {
			return envoyconfig.Permissiveness{On: true, Denied: denied}
		}
		bad := policy.Entry{Host: "bad.example", Port: 443}
		badPlain := policy.Entry{Host: "pbad.example", Port: 80, Plain: true}

		// summary is each route as "name kind :authority-regex", kind
		// connect or rest.
		summary := func(routes []map[string]any) []string {
			var out []string
			for _, r := range routes {
				kind := "rest"
				if _, ok := r["match"].(map[string]any)["connect_matcher"]; ok {
					kind = "connect"
				}
				re := ""
				if h, ok := r["match"].(map[string]any)["headers"]; ok {
					re = dig(h, 0, "string_match", "safe_regex", "regex").(string)
				}
				out = append(out, r["name"].(string)+" "+kind+" "+re)
			}
			return out
		}
		// denyRegexes are the :authority regexes of the 403 deny routes in
		// the catch-all host of a rendering of nothing but denied.
		denyRegexes := func(denied ...policy.Entry) []string {
			var out []string
			for _, r := range routesOf(envoyconfig.RenderRDS(nil, nil, deny(denied...)))["deny"] {
				if r["name"] == envoyconfig.VerdictDeny {
					Expect(dig(r, "direct_response", "status")).To(Equal(float64(403)))
					out = append(out, dig(r, "match", "headers", 0, "string_match", "safe_regex", "regex").(string))
				}
			}
			return out
		}

		It("puts a 403 deny route for a denied entry ahead of the catch-all's would-deny routes", func() {
			routes := routesOf(envoyconfig.RenderRDS([]policy.Entry{{Host: "*.w.example", Port: 1, PortEnd: 65535}}, nil, deny(bad)))["deny"]
			Expect(summary(routes)).To(Equal([]string{
				envoyconfig.VerdictAllow + " connect " + `(?i)^([a-z0-9-]+\.)+w\.example:` + portRE + "$",
				envoyconfig.VerdictDeny + " connect " + `(?i)^bad\.example\.?:0*443$`,
				envoyconfig.VerdictWouldDeny + " connect ",
				envoyconfig.VerdictWouldDeny + " rest ",
			}))
			Expect(routes[1]).To(Equal(map[string]any{
				"name":            envoyconfig.VerdictDeny,
				"direct_response": map[string]any{"status": float64(403)},
				"match": map[string]any{
					"connect_matcher": map[string]any{},
					"headers": []any{map[string]any{
						"name":         ":authority",
						"string_match": map[string]any{"safe_regex": map[string]any{"regex": `(?i)^bad\.example\.?:0*443$`}},
					}},
				},
			}))
		})

		It("puts the deny routes of the matching kind before every would-deny route, leaving everything else as permissive has it", func() {
			wild := policy.Entry{Host: "*.bad.example", Port: 8443}
			permissive := envoyconfig.RenderRDS(everyKind, intercepts, on)
			denying := envoyconfig.RenderRDS(everyKind, intercepts, deny(bad, badPlain, wild))
			connects := []string{
				envoyconfig.VerdictDeny + " connect " + `(?i)^bad\.example\.?:0*443$`,
				envoyconfig.VerdictDeny + " connect " + `(?i)^(?:[^.:/]+\.)+bad\.example\.?:0*8443$`,
			}
			rests := []string{envoyconfig.VerdictDeny + " rest " + `(?i)^pbad\.example\.?(?::0*80)?$`}
			want := map[string][]string{}
			for vh, routes := range routesOf(permissive) {
				for _, s := range summary(routes) {
					switch s {
					case envoyconfig.VerdictWouldDeny + " connect ":
						want[vh] = append(want[vh], connects...)
					case envoyconfig.VerdictWouldDeny + " rest ":
						want[vh] = append(want[vh], rests...)
					}
					want[vh] = append(want[vh], s)
				}
			}
			got := map[string][]string{}
			for vh, routes := range routesOf(denying) {
				got[vh] = summary(routes)
			}
			Expect(got).To(Equal(want))
			for _, vh := range []string{"allowed", "plain", "ports-h.example", "intercept-api.example.com", "deny"} {
				Expect(got[vh]).To(ContainElement(HavePrefix(envoyconfig.VerdictDeny+" ")), "virtual host %s has a refusal site", vh)
			}
			Expect(got["allowed"]).NotTo(ContainElements(connects), "allowed refuses only non-CONNECT")
			Expect(got["plain"]).NotTo(ContainElements(rests), "plain refuses only CONNECT")
			for _, vh := range []string{"hostlink", "hostlink-rest"} {
				Expect(vhostOf(denying, vh)).To(Equal(vhostOf(permissive, vh)), "host loopback is untouched")
			}
			for _, v := range dig(decode(denying), "resources", 0, "virtual_hosts").([]any) {
				name := v.(map[string]any)["name"].(string)
				Expect(v.(map[string]any)["domains"]).To(Equal(vhostOf(permissive, name)["domains"]), "denies add no domains")
			}
		})

		DescribeTable("matches the denied entry's authority",
			func(e policy.Entry, want ...string) {
				Expect(denyRegexes(e)).To(Equal(want))
			},
			Entry("exact", bad, `(?i)^bad\.example\.?:0*443$`),
			Entry("wildcard", policy.Entry{Host: "*.w.example", Port: 443}, `(?i)^(?:[^.:/]+\.)+w\.example\.?:0*443$`),
			Entry("every port", policy.Entry{Host: "h.example", Port: 1, PortEnd: 65535}, `(?i)^h\.example\.?:0*`+portRE+`$`),
			Entry("a wildcard on every port", policy.Entry{Host: "*.w.example", Port: 1, PortEnd: 65535}, `(?i)^(?:[^.:/]+\.)+w\.example\.?:0*`+portRE+`$`),
			Entry("plain on port 80, with or without the port", policy.Entry{Host: "p.example", Port: 80, Plain: true}, `(?i)^p\.example\.?(?::0*80)?$`),
			Entry("plain on another port, only with it", policy.Entry{Host: "p.example", Port: 8080, Plain: true}, `(?i)^p\.example\.?:0*8080$`),
			Entry("plain wildcard on port 80", policy.Entry{Host: "*.p.example", Port: 80, Plain: true}, `(?i)^(?:[^.:/]+\.)+p\.example\.?(?::0*80)?$`),
			Entry("plain on every port", policy.Entry{Host: "p.example", Port: 1, PortEnd: 65535, Plain: true}, `(?i)^p\.example\.?(?::0*`+portRE+`)?$`),
		)

		It("splits a range into routes of at most 200 ports", func() {
			got := denyRegexes(policy.Entry{Host: "r.example", Port: 8000, PortEnd: 8450})
			Expect(got).To(Equal([]string{
				`(?i)^r\.example\.?:0*(?:` + portList(8000, 8199) + `)$`,
				`(?i)^r\.example\.?:0*(?:` + portList(8200, 8399) + `)$`,
				`(?i)^r\.example\.?:0*(?:` + portList(8400, 8450) + `)$`,
			}))
		})

		It("lets a plain range omit the port only in the chunk holding 80", func() {
			Expect(denyRegexes(policy.Entry{Host: "q.example", Port: 1, PortEnd: 300, Plain: true})).To(Equal([]string{
				`(?i)^q\.example\.?(?::0*(?:` + portList(1, 200) + `))?$`,
				`(?i)^q\.example\.?:0*(?:` + portList(201, 300) + `)$`,
			}))
		})

		DescribeTable("denies every spelling of a denied name a resolver still reaches, and no other name",
			func(e policy.Entry, match, miss []string) {
				var res []*regexp.Regexp
				for _, s := range denyRegexes(e) {
					res = append(res, regexp.MustCompile(s))
				}
				matches := func(a string) bool {
					return slices.ContainsFunc(res, func(re *regexp.Regexp) bool { return re.MatchString(a) })
				}
				for _, a := range match {
					Expect(matches(a)).To(BeTrue(), a)
				}
				for _, a := range miss {
					Expect(matches(a)).To(BeFalse(), a)
				}
			},
			Entry("exact", bad,
				[]string{"bad.example:443", "BAD.Example:443", "bad.example.:443", "bad.example:0443", "bad.example.:00443"},
				[]string{"bad.example:4430", "bad.example:44", "xbad.example:443", "a.bad.example:443", "bad.example.evil:443", "bad.example..:443", "bad.example:443:443", "bad.example", "bad.example:"}),
			Entry("wildcard", policy.Entry{Host: "*.w.example", Port: 443},
				[]string{"x.w.example:443", "a_b.w.example:443", "A.b_c.W.example.:0443", "x.w.example:000443"},
				[]string{"w.example:443", ".w.example:443", "x.w.example:8443", "x.w.example.evil:443", "x:y.w.example:443", "x/y.w.example:443", "xw.example:443"}),
			Entry("every port", policy.Entry{Host: "h.example", Port: 1, PortEnd: 65535},
				[]string{"h.example:1", "h.example:0443", "h.example.:65535"},
				[]string{"h.example:0", "h.example:65536", "h.example:000", "h.example", "h.example:x"}),
			Entry("a range, by chunk", policy.Entry{Host: "r.example", Port: 8000, PortEnd: 8450},
				[]string{"r.example:8000", "r.example:08199", "r.example.:8200", "r.example:8450"},
				[]string{"r.example:7999", "r.example:8451", "r.example:80000"}),
			Entry("plain on port 80", badPlain,
				[]string{"pbad.example", "pbad.example.", "PBAD.example:80", "pbad.example:080", "pbad.example.:80"},
				[]string{"pbad.example:8080", "pbad.example:", "pbad.example..", "xpbad.example", "pbad.example.evil"}),
		)

		It("routes an allowed authority to allow although a deny also matches it, and only its other spellings to deny", func() {
			allowed := []policy.Entry{
				{Host: "*.ok.bad.example", Port: 1, PortEnd: 65535},
				{Host: "*.ok.bad.example", Port: 1, PortEnd: 65535, Plain: true},
				{Host: "api.bad.example", Port: 1, PortEnd: 65535},
			}
			routes := routesOf(envoyconfig.RenderRDS(allowed, nil, deny(
				policy.Entry{Host: "*.bad.example", Port: 443}, policy.Entry{Host: "*.bad.example", Port: 80, Plain: true})))
			// first is the name of the first route of vhost Envoy would
			// take for the request: its kind, then its :authority regex.
			first := func(vhost string, connect bool, authority string) string {
				for _, r := range routes[vhost] {
					_, isConnect := r["match"].(map[string]any)["connect_matcher"]
					if isConnect != connect {
						continue
					}
					if h, ok := r["match"].(map[string]any)["headers"]; ok {
						if !regexp.MustCompile(dig(h, 0, "string_match", "safe_regex", "regex").(string)).MatchString(authority) {
							continue
						}
					}
					return r["name"].(string)
				}
				return ""
			}
			for _, c := range []struct {
				vhost     string
				connect   bool
				authority string
				want      string
			}{
				{"deny", true, "x.ok.bad.example:443", envoyconfig.VerdictAllow},
				{"deny", false, "x.ok.bad.example", envoyconfig.VerdictAllow},
				{"deny", false, "x.ok.bad.example:80", envoyconfig.VerdictAllow},
				{"ports-api.bad.example", true, "api.bad.example:443", envoyconfig.VerdictAllow},
				{"deny", true, "a_b.ok.bad.example:443", envoyconfig.VerdictDeny},
				{"deny", true, "x.ok.bad.example.:443", envoyconfig.VerdictDeny},
				{"deny", true, "x.ok.bad.example:0443", envoyconfig.VerdictDeny},
				{"deny", false, "x.ok.bad.example.", envoyconfig.VerdictDeny},
				{"ports-api.bad.example", true, "api.bad.example:0443", envoyconfig.VerdictDeny},
				{"deny", true, "other.example:443", envoyconfig.VerdictWouldDeny},
			} {
				Expect(first(c.vhost, c.connect, c.authority)).To(Equal(c.want), "%s %v %s", c.vhost, c.connect, c.authority)
			}
		})

		It("keeps every other route exactly as permissive = on renders it", func() {
			denying := decode(envoyconfig.RenderRDS(everyKind, intercepts, deny(bad, badPlain, policy.Entry{Host: "*.w.example", Port: 443})))
			for _, v := range dig(denying, "resources", 0, "virtual_hosts").([]any) {
				vh := v.(map[string]any)
				vh["routes"] = slices.DeleteFunc(vh["routes"].([]any), func(r any) bool {
					_, has := r.(map[string]any)["match"].(map[string]any)["headers"]
					return has && r.(map[string]any)["name"] == envoyconfig.VerdictDeny
				})
			}
			Expect(denying).To(Equal(decode(envoyconfig.RenderRDS(everyKind, intercepts, on))))
		})

		It("never lets a wildcard deny override a host:* allow under it", func() {
			allowed := []policy.Entry{{Host: "api.x.example", Port: 1, PortEnd: 65535}}
			routes := routesOf(envoyconfig.RenderRDS(allowed, nil, deny(policy.Entry{Host: "*.x.example", Port: 443})))
			Expect(summary(routes["ports-api.x.example"])).To(Equal([]string{
				envoyconfig.VerdictAllow + " connect " + `(?i)^api\.x\.example:` + portRE + "$",
				envoyconfig.VerdictDeny + " connect " + `(?i)^(?:[^.:/]+\.)+x\.example\.?:0*443$`,
				envoyconfig.VerdictWouldDeny + " connect ",
				envoyconfig.VerdictWouldDeny + " rest ",
			}))
		})

		It("never lets a wildcard deny override an exact allow", func() {
			allowed := []policy.Entry{{Host: "ok.example", Port: 443}, {Host: "pok.example", Port: 80, Plain: true}}
			denied := deny(policy.Entry{Host: "*.example", Port: 443}, policy.Entry{Host: "*.example", Port: 80, Plain: true})
			rds := envoyconfig.RenderRDS(allowed, nil, denied)
			Expect(vhostOf(rds, "allowed")["domains"]).To(Equal([]any{"ok.example:443"}))
			Expect(vhostOf(rds, "plain")["domains"]).To(Equal([]any{"pok.example:80", "pok.example"}))
			routes := routesOf(rds)
			Expect(summary(routes["allowed"])).To(Equal([]string{
				envoyconfig.VerdictAllow + " connect ",
				envoyconfig.VerdictDeny + " rest " + `(?i)^(?:[^.:/]+\.)+example\.?(?::0*80)?$`,
				envoyconfig.VerdictWouldDeny + " rest ",
			}), "only a plain request, which nothing allows here, meets the plain deny")
			Expect(summary(routes["plain"])).To(Equal([]string{
				envoyconfig.VerdictDeny + " connect " + `(?i)^(?:[^.:/]+\.)+example\.?:0*443$`,
				envoyconfig.VerdictWouldDeny + " connect ",
				envoyconfig.VerdictAllow + " rest ",
			}), "only a CONNECT, which nothing allows here, meets the tunnel deny")
			Expect(summary(routes["deny"])).To(Equal([]string{
				envoyconfig.VerdictDeny + " connect " + `(?i)^(?:[^.:/]+\.)+example\.?:0*443$`,
				envoyconfig.VerdictWouldDeny + " connect ",
				envoyconfig.VerdictDeny + " rest " + `(?i)^(?:[^.:/]+\.)+example\.?(?::0*80)?$`,
				envoyconfig.VerdictWouldDeny + " rest ",
			}))
		})

		It("adds no route for a denied host-loopback entry", func() {
			denied := deny(policy.Entry{Host: policy.HostLink, Port: 22}, policy.Entry{Host: policy.HostLink, Port: 80, Plain: true})
			Expect(envoyconfig.RenderRDS(everyKind, intercepts, denied)).To(Equal(envoyconfig.RenderRDS(everyKind, intercepts, on)))
		})

		It("ignores Denied unless On", func() {
			Expect(envoyconfig.RenderRDS(everyKind, intercepts, envoyconfig.Permissiveness{Denied: []policy.Entry{bad, badPlain}})).
				To(Equal(envoyconfig.RenderRDS(everyKind, intercepts, envoyconfig.Permissiveness{})))
			Expect(envoyconfig.RenderRDS(everyKind, intercepts, envoyconfig.Permissiveness{On: true, Denied: []policy.Entry{}})).
				To(Equal(envoyconfig.RenderRDS(everyKind, intercepts, on)))
		})

		It("leaves the listener byte-identical across enforcing, permissive and deny", func() {
			enforcing := envoyconfig.Render("s", sample, nil, envoyconfig.Permissiveness{})
			Expect(envoyconfig.Render("s", sample, nil, on).LDS).To(Equal(enforcing.LDS))
			denying := envoyconfig.Render("s", sample, nil, deny(bad, badPlain))
			Expect(denying.LDS).To(Equal(enforcing.LDS))
			Expect(denying.RDS).To(Equal(envoyconfig.RenderRDS(sample, nil, deny(bad, badPlain))))
		})
	})
})

// portRE is envoyconfig's exact-port regex, pinned here as text.
const portRE = "(?:[1-9][0-9]{0,3}|[1-5][0-9]{4}|6[0-4][0-9]{3}|65[0-4][0-9]{2}|655[0-2][0-9]|6553[0-5])"

// portList is the ports first to last joined by |.
func portList(first, last int) string {
	var ports []string
	for p := first; p <= last; p++ {
		ports = append(ports, strconv.Itoa(p))
	}
	return strings.Join(ports, "|")
}
