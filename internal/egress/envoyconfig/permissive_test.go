package envoyconfig_test

import (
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
		for vh, routes := range routesOf(envoyconfig.RenderRDS(everyKind, intercepts, false)) {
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
		enforcing := routesOf(envoyconfig.RenderRDS(everyKind, intercepts, false))
		permissive := routesOf(envoyconfig.RenderRDS(everyKind, intercepts, true))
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
		deny := routesOf(envoyconfig.RenderRDS(nil, nil, true))["deny"]
		Expect(deny).To(HaveLen(2))
		Expect(dig(deny[0], "match", "connect_matcher")).To(Equal(map[string]any{}))
		Expect(dig(deny[0], "route", "upgrade_configs", 0, "connect_config")).To(Equal(map[string]any{}))
		Expect(dig(deny[0], "route", "timeout")).To(Equal("0s"))
		Expect(dig(deny[1], "match", "prefix")).To(Equal("/"))
		Expect(dig(deny[1], "route", "timeout")).To(Equal("0s"))
	})

	It("tunnels a plain host's CONNECT as would-deny when permissive", func() {
		plain := routesOf(envoyconfig.RenderRDS(everyKind, intercepts, true))["plain"]
		Expect(plain).To(HaveLen(2))
		Expect(plain[0]["name"]).To(Equal(envoyconfig.VerdictWouldDeny))
		Expect(dig(plain[0], "match", "connect_matcher")).To(Equal(map[string]any{}))
		Expect(dig(plain[0], "route", "upgrade_configs", 0, "connect_config")).To(Equal(map[string]any{}))
		Expect(plain[1]["name"]).To(Equal(envoyconfig.VerdictAllow))
	})

	It("keeps the deny host's regex allows ahead of its would-deny routes when permissive", func() {
		deny := routesOf(envoyconfig.RenderRDS(everyKind, intercepts, true))["deny"]
		var names []any
		for _, r := range deny {
			names = append(names, r["name"])
		}
		Expect(names).To(Equal([]any{envoyconfig.VerdictAllow, envoyconfig.VerdictWouldDeny, envoyconfig.VerdictWouldDeny}))
		Expect(dig(deny[0], "match", "headers", 0, "name")).To(Equal(":authority"))
	})

	It("captures a host-loopback port a wildcard covers in hostlink-rest, refused, when permissive", func() {
		rest := vhostOf(envoyconfig.RenderRDS(everyKind, intercepts, true), "hostlink-rest")
		Expect(rest).NotTo(BeNil())
		Expect(rest["domains"]).To(ContainElements(policy.HostLink+":443", policy.HostLink))
		for _, r := range rest["routes"].([]any) {
			Expect(r).To(HaveKeyWithValue("name", envoyconfig.VerdictDeny))
			Expect(dig(r, "direct_response", "status")).To(Equal(float64(403)))
		}
	})

	It("refuses host loopback when permissive even without an entry naming it", func() {
		Expect(routesOf(envoyconfig.RenderRDS(nil, nil, false))).NotTo(HaveKey("hostlink-rest"))
		rds := envoyconfig.RenderRDS(nil, nil, true)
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
		enforcing := envoyconfig.Render("s", sample, nil, false)
		permissive := envoyconfig.Render("s", sample, nil, true)
		Expect(permissive.LDS).To(Equal(enforcing.LDS))
		hcm := dig(decode(enforcing.LDS), "resources", 0, "filter_chains", 0, "filters", 0, "typed_config")
		Expect(dig(hcm, "access_log", 0, "typed_config", "log_format", "json_format", "verdict")).To(Equal("%ROUTE_NAME%"))
	})
})
