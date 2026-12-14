package envoyconfig

import (
	"net/netip"
	"regexp"
	"strconv"
	"testing"

	"github.com/trevor-vaughan/claude-riotbox/internal/egress/policy"
)

func fullMatch(t *testing.T, re string) *regexp.Regexp {
	t.Helper()
	return regexp.MustCompile("^(?:" + re + ")$")
}

func TestNumRangeRE(t *testing.T) {
	for _, r := range [][2]int{{0, 0}, {0, 255}, {1, 1}, {22, 22}, {0, 3}, {4, 7}, {10, 99}, {1000, 2023}, {1, 65535}, {8000, 8100}, {65530, 65535}, {9, 11}, {99, 101}} {
		re := fullMatch(t, numRangeRE(r[0], r[1]))
		for n := 0; n <= 70000; n++ {
			want := n >= r[0] && n <= r[1]
			if got := re.MatchString(strconv.Itoa(n)); got != want {
				t.Fatalf("numRangeRE(%d,%d) on %d = %v, want %v", r[0], r[1], n, got, want)
			}
			if n > 0 && re.MatchString("0"+strconv.Itoa(n)) {
				t.Fatalf("numRangeRE(%d,%d) matched the zero-padded %d", r[0], r[1], n)
			}
		}
	}
}

func TestIPAllowRE(t *testing.T) {
	for _, tc := range []struct {
		cidr          string
		port, portEnd int
		in, out       []string
	}{
		{"10.1.2.3/32", 22, 0, []string{"10.1.2.3:22"}, []string{"10.1.2.4:22", "10.1.2.3:23", "10.1.2.3:022", "10.1.2.3.:22", "010.1.2.3:22", "10.1.2.3", "1.10.1.2.3:22", "10.1.2.3:22 ", "10.1.2.3:22\n", "[::ffff:10.1.2.3]:22", "user@10.1.2.3:22"}},
		{"10.1.0.0/24", 22, 0, []string{"10.1.0.0:22", "10.1.0.255:22", "10.1.0.77:22"}, []string{"10.1.1.0:22", "10.0.255.255:22", "10.1.0.256:22", "10.1.0.00:22", "10.1.0.0:2"}},
		{"10.1.4.0/22", 22, 0, []string{"10.1.4.0:22", "10.1.7.255:22"}, []string{"10.1.3.255:22", "10.1.8.0:22"}},
		{"192.168.0.0/31", 22, 0, []string{"192.168.0.0:22", "192.168.0.1:22"}, []string{"192.168.0.2:22", "192.167.255.255:22"}},
		{"10.0.0.0/8", 1, 65535, []string{"10.255.255.255:1", "10.0.0.0:65535", "10.9.9.9:443"}, []string{"11.0.0.0:443", "9.255.255.255:443", "10.0.0.1:0", "10.0.0.1:65536", "10.0.0.1:"}},
		{"10.1.0.0/16", 2000, 2010, []string{"10.1.9.9:2000", "10.1.9.9:2010"}, []string{"10.1.9.9:1999", "10.1.9.9:2011"}},
	} {
		p := netip.MustParsePrefix(tc.cidr)
		re := fullMatch(t, ipAllowRE(policy.Entry{Prefix: p, Port: tc.port, PortEnd: tc.portEnd}))
		for _, s := range tc.in {
			if !re.MatchString(s) {
				t.Errorf("%s: want %q allowed", tc.cidr, s)
			}
		}
		for _, s := range tc.out {
			if re.MatchString(s) {
				t.Errorf("%s: want %q refused", tc.cidr, s)
			}
		}
	}
}

// Every address of a /14 is checked against a /22 inside it, so an
// off-by-one at either end of an octet range shows up.
func TestIPAllowREExhaustive(t *testing.T) {
	p := netip.MustParsePrefix("10.1.4.0/22")
	re := fullMatch(t, ipAllowRE(policy.Entry{Prefix: p, Port: 22}))
	for a := netip.MustParseAddr("10.0.0.0"); a.Is4() && a.Compare(netip.MustParseAddr("10.3.255.255")) <= 0; a = a.Next() {
		if got := re.MatchString(a.String() + ":22"); got != p.Contains(a) {
			t.Fatalf("%s: got %v, want %v", a, got, p.Contains(a))
		}
	}
}

func TestIPDenyRELoosens(t *testing.T) {
	p := netip.MustParsePrefix("10.1.0.0/24")
	deny := regexp.MustCompile("^" + ipRE(p, true) + "\\.?:0*22$")
	for _, s := range []string{"10.1.0.5:22", "010.001.000.005:22", "10.1.0.5.:22", "10.1.0.5:0022"} {
		if !deny.MatchString(s) {
			t.Errorf("deny regex should match %q", s)
		}
	}
	for _, s := range []string{"10.2.0.5:22", "10.1.1.5:22", "10.1.0.5:23"} {
		if deny.MatchString(s) {
			t.Errorf("deny regex should not match %q", s)
		}
	}
	allow := fullMatch(t, ipAllowRE(policy.Entry{Prefix: p, Port: 22}))
	for _, s := range []string{"010.001.000.005:22", "10.1.0.5.:22", "10.1.0.5:0022"} {
		if allow.MatchString(s) {
			t.Errorf("allow regex must not match %q", s)
		}
	}
}

// Every emitted regex must be plain RE2, and the extra ranges cover digit
// count boundaries and octet ranges the table above does not reach.
func TestNumRangeREMoreRanges(t *testing.T) {
	for _, r := range [][2]int{{0, 9}, {0, 99}, {5, 5}, {9, 10}, {98, 1000}, {250, 255}, {128, 191}, {192, 223}, {1, 65534}, {2, 65535}, {10000, 65535}, {3, 70000}} {
		re := fullMatch(t, numRangeRE(r[0], r[1]))
		for n := 0; n <= 70001; n++ {
			if got, want := re.MatchString(strconv.Itoa(n)), n >= r[0] && n <= r[1]; got != want {
				t.Fatalf("numRangeRE(%d,%d) on %d = %v, want %v", r[0], r[1], n, got, want)
			}
			if n > 0 && re.MatchString("0"+strconv.Itoa(n)) {
				t.Fatalf("numRangeRE(%d,%d) matched the zero-padded %d", r[0], r[1], n)
			}
		}
	}
}

// For every prefix length the first and last address, and their outside
// neighbours, are classified as netip.Prefix.Contains does.
func TestIPAllowREPrefixBoundaries(t *testing.T) {
	for _, base := range []string{"10.1.4.0", "172.16.0.0", "192.168.100.37", "255.255.255.255", "0.0.0.1", "128.0.0.0", "99.100.101.102"} {
		for bits := 0; bits <= 32; bits++ {
			p := netip.PrefixFrom(netip.MustParseAddr(base), bits).Masked()
			re := fullMatch(t, ipAllowRE(policy.Entry{Prefix: p, Port: 22}))
			first := p.Addr()
			last := first.As4()
			for i := range last {
				if keep := min(max(bits-8*i, 0), 8); keep < 8 {
					last[i] |= byte(0xff) >> keep
				}
			}
			probes := []netip.Addr{first, netip.AddrFrom4(last), first.Prev(), netip.AddrFrom4(last).Next(), first.Next()}
			for _, a := range probes {
				if !a.Is4() {
					continue
				}
				if got := re.MatchString(a.String() + ":22"); got != p.Contains(a) {
					t.Fatalf("%s: %s got %v, want %v", p, a, got, p.Contains(a))
				}
			}
		}
	}
}

func TestIPAllowREAllPortsAndValidity(t *testing.T) {
	p := netip.MustParsePrefix("10.0.0.0/9")
	e := policy.Entry{Prefix: p, Port: 1, PortEnd: 65535}
	if !e.AllPorts() {
		t.Fatal("1-65535 must be AllPorts")
	}
	re := fullMatch(t, ipAllowRE(e))
	for _, s := range []string{"10.127.255.255:1", "10.0.0.0:65535", "10.5.5.5:8080"} {
		if !re.MatchString(s) {
			t.Errorf("want %q allowed", s)
		}
	}
	for _, s := range []string{"10.128.0.0:80", "10.5.5.5:0", "10.5.5.5:65536", "10.5.5.5:080", "10.5.5.5:"} {
		if re.MatchString(s) {
			t.Errorf("want %q refused", s)
		}
	}
	for _, p := range []string{"0.0.0.0/0", "10.0.0.0/1", "10.0.0.0/9", "10.1.2.3/31", "10.1.2.3/32"} {
		for _, e := range []policy.Entry{{Prefix: netip.MustParsePrefix(p), Port: 22}, {Prefix: netip.MustParsePrefix(p), Port: 20, PortEnd: 30}, {Prefix: netip.MustParsePrefix(p), Port: 1, PortEnd: 65535}} {
			for _, s := range []string{ipAllowRE(e), ipRE(e.Prefix, true)} {
				if _, err := regexp.Compile(s); err != nil {
					t.Errorf("%s: not valid RE2: %v", s, err)
				}
			}
		}
	}
}
