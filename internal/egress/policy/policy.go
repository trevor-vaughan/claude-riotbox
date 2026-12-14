// Package policy parses and merges the allowlist a RIOTBOX_EGRESS=1
// session's Envoy proxy enforces: the host:port pairs the agent may open a
// CONNECT tunnel to. See docs/dev/egress.md.
//
// Every entry is validated here, before any value reaches Envoy's
// configuration, so a conf file cannot inject configuration.
package policy

import (
	"errors"
	"fmt"
	"net/netip"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

// DefaultPort is the port of an entry that names none; PlainPort is the
// port of a plain-HTTP entry that names none.
const (
	DefaultPort = 443
	PlainPort   = 80
)

// MaxPortRange is the most ports one host:low-high entry may cover;
// host:* is how an entry allows every port.
const MaxPortRange = 1024

// HostLink is the name an egress session reaches the host's loopback by:
// the proxy routes its CONNECTs to the session's hostlink relay
// (internal/egress/hostlink), never to the forward-proxy cluster, so it
// never means the host's network address. It only tunnels.
const HostLink = "host.containers.internal"

// plainScheme is the prefix of a plain-HTTP entry.
const plainScheme = "http://"

var (
	dnsLabel = regexp.MustCompile(`^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$`)
	// numericLabel is a label inet_aton and the WHATWG URL parser read as a
	// number (decimal or 0x hex); a name ending in one is an IPv4 literal.
	// The input is already lowercase.
	numericLabel = regexp.MustCompile(`^([0-9]+|0x[0-9a-f]*)$`)
	portDigits   = regexp.MustCompile(`^[0-9]{1,5}$`)
	// prefixDigits is a CIDR prefix length, without leading zeros.
	prefixDigits = regexp.MustCompile(`^(0|[1-9][0-9]?)$`)
	// leadingZeroOctet finds an octet like 010, which inet_aton reads as octal.
	leadingZeroOctet = regexp.MustCompile(`(^|\.)0[0-9]`)
	// ipv4Shape is a host with the shape of an IPv4 address or CIDR, whether
	// or not it is canonical; parseIPEntry decides.
	ipv4Shape = regexp.MustCompile(`^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+(/[0-9]+)?$`)
)

var errIPLiteral = errors.New("host looks like an IP address; only names are allowed")

var (
	errNotCanonicalIP = errors.New("host looks like an IP address; write IPv4 as a.b.c.d or a.b.c.d/n (no leading zeros, hex or short forms), or use a name")
	errIPv6           = errors.New("IPv6 addresses are not supported; use an IPv4 address or a name")
)

// guarded are the ranges an allow entry may not overlap: they reach the
// agent's own loopback, cloud metadata or no host at all. Multicast is
// allowed on purpose (troubleshooting); the proxy tunnels TCP only.
var guarded = []struct {
	prefix netip.Prefix
	name   string
}{
	{netip.MustParsePrefix("0.0.0.0/8"), "unspecified (0.0.0.0/8)"},
	{netip.MustParsePrefix("127.0.0.0/8"), "loopback (127.0.0.0/8)"},
	{netip.MustParsePrefix("169.254.0.0/16"), "link-local, cloud metadata (169.254.0.0/16)"},
}

// Entry is one allowed destination.
type Entry struct {
	// Host is a lowercase DNS name, or "*." and one: a wildcard matching
	// any name that ends in "." and the rest, at any depth, but not the
	// rest itself. It is empty for an IP entry (see Prefix).
	Host string
	Port int
	// PortEnd is the last port of a range host:Port-PortEnd, or 0 for the
	// single port Port. Every port is Port 1, PortEnd 65535: host:*.
	PortEnd int
	// Plain is true for plain (non-CONNECT) HTTP to Host:Port, which a
	// conf file spells http://host[:port]; false for a CONNECT tunnel.
	Plain bool
	// Prefix is the IPv4 range of an IP entry, whose Host is empty; the
	// zero Prefix for a name entry.
	Prefix netip.Prefix
}

// IsIP reports whether e is an IP entry: an IPv4 address or CIDR, not a name.
func (e Entry) IsIP() bool { return e.Prefix.IsValid() }

// hostText is e's host as a conf file spells it: the name, or the address
// (with /n unless it is a single address).
func (e Entry) hostText() string {
	switch {
	case !e.IsIP():
		return e.Host
	case e.Prefix.Bits() == 32:
		return e.Prefix.Addr().String()
	default:
		return e.Prefix.String()
	}
}

// AllPorts reports whether e allows every port (host:*).
func (e Entry) AllPorts() bool { return e.Port == 1 && e.PortEnd == 65535 }

// Last is e's last port: PortEnd for a range, else Port.
func (e Entry) Last() int {
	if e.PortEnd == 0 {
		return e.Port
	}
	return e.PortEnd
}

// String is the entry as a conf file spells it: http:// for a plain
// entry, and the port only when it is not that kind's default; host:* for
// every port, host:low-high for a range.
func (e Entry) String() string {
	scheme, port := "", DefaultPort
	if e.Plain {
		scheme, port = plainScheme, PlainPort
	}
	switch {
	case e.AllPorts():
		return scheme + e.hostText() + ":*"
	case e.PortEnd != 0:
		return scheme + e.hostText() + ":" + strconv.Itoa(e.Port) + "-" + strconv.Itoa(e.PortEnd)
	case e.Port == port:
		return scheme + e.hostText()
	default:
		return scheme + e.hostText() + ":" + strconv.Itoa(e.Port)
	}
}

// Authority is a single-port entry as Envoy matches a request's authority:
// always host:port.
func (e Entry) Authority() string {
	return e.hostText() + ":" + strconv.Itoa(e.Port)
}

// Parse reads one entry:
// ["-"] ["http://"] host [":" (port | low "-" high | "*")], where host is a
// DNS name of at least two labels or "*." and one, or an IPv4 address or
// CIDR. "http://" makes it a plain-HTTP entry, port 80 unless one is given;
// without it the entry is a CONNECT tunnel, port 443 unless one is given. A
// range covers at most MaxPortRange ports and low-low is the single port
// low; "*" is every port. remove reports the leading "-".
//
// An IP entry tunnels only (http:// is refused) and is canonical dotted
// decimal: a /0 is refused, host bits below the prefix are masked off
// (10.1.0.5/24 is 10.1.0.0/24), and a range overlapping loopback,
// link-local or unspecified is refused, except on removal so a stale entry
// can go. The guard sees the masked range.
//
// Only printable ASCII is accepted, and it is checked before lowercasing:
// Unicode case folding maps some non-ASCII letters (U+212A KELVIN SIGN) to
// ASCII ones, which would let a look-alike pass validation.
func Parse(raw string) (e Entry, remove bool, err error) {
	for i := 0; i < len(raw); i++ {
		if raw[i] < 0x21 || raw[i] > 0x7e {
			return Entry{}, false, errors.New("only printable ASCII without spaces is allowed")
		}
	}
	s := strings.ToLower(raw)
	s, remove = strings.CutPrefix(s, "-")
	s, plain := strings.CutPrefix(s, plainScheme)
	if plain && strings.ContainsAny(s, "/?@") {
		if strings.Contains(s, "://") {
			return Entry{}, false, errors.New("a URL is not an entry; give host or host:port")
		}
		return Entry{}, false, errors.New("give http://host or http://host:port, without a path, query or user")
	}
	if strings.Contains(s, "@") {
		return Entry{}, false, errors.New("a user@ part is not allowed; give just the host")
	}
	host, port := s, DefaultPort
	if plain {
		port = PlainPort
	}
	end := 0
	if i := strings.LastIndexByte(s, ':'); i >= 0 {
		host = s[:i]
		spec := s[i+1:]
		if strings.HasPrefix(spec, "//") {
			return Entry{}, false, errors.New("a URL is not an entry; give host or host:port")
		}
		if spec == "*" {
			port, end = 1, 65535
		} else {
			lo, hi, isRange := strings.Cut(spec, "-")
			var perr error
			if port, perr = parsePort(lo); perr != nil {
				return Entry{}, false, perr
			}
			if isRange {
				last, herr := parsePort(hi)
				if herr != nil {
					return Entry{}, false, herr
				}
				if last < port {
					return Entry{}, false, errors.New("a port range runs low-high")
				}
				if last-port+1 > MaxPortRange {
					return Entry{}, false, fmt.Errorf("a port range covers at most %d ports; use host:* for every port", MaxPortRange)
				}
				if last > port {
					end = last
				}
			}
		}
	}
	if strings.ContainsAny(host, ":[]") {
		return Entry{}, false, errIPv6
	}
	if ipv4Shape.MatchString(host) {
		e, err := parseIPEntry(host, port, end, plain, remove)
		return e, remove, err
	}
	if cerr := checkHost(strings.TrimPrefix(host, "*.")); cerr != nil {
		// checkHost sees hex and short forms as IP literals; tell the user
		// how to write IPv4 now that it is allowed.
		if errors.Is(cerr, errIPLiteral) {
			return Entry{}, false, errNotCanonicalIP
		}
		return Entry{}, false, cerr
	}
	if plain && host == HostLink {
		return Entry{}, false, hostLinkPlainError(remove, port, end)
	}
	return Entry{Host: host, Port: port, PortEnd: end, Plain: plain}, remove, nil
}

// parseIPEntry builds the entry for host, which has the shape of an IPv4
// address or CIDR. An entry to allow (not remove) may not overlap a
// guarded range.
func parseIPEntry(host string, port, end int, plain, remove bool) (Entry, error) {
	if plain {
		return Entry{}, errors.New("plain HTTP to an IP address is not supported; the proxy tunnels IP entries only")
	}
	addr, bits, hasBits := strings.Cut(host, "/")
	if leadingZeroOctet.MatchString(addr) {
		return Entry{}, fmt.Errorf("%q has leading zeros; write each octet without them (10.1.2.3, not 010.1.2.3)", host)
	}
	a, err := netip.ParseAddr(addr)
	if err != nil {
		return Entry{}, fmt.Errorf("%q is not an IPv4 address; write a.b.c.d or a.b.c.d/n", host)
	}
	n := 32
	if hasBits {
		if n, err = strconv.Atoi(bits); !prefixDigits.MatchString(bits) || err != nil || n > 32 {
			return Entry{}, fmt.Errorf("%q: the prefix length must be 1 to 32", host)
		}
	}
	if n == 0 {
		return Entry{}, errors.New("a /0 would allow every address")
	}
	prefix := netip.PrefixFrom(a, n).Masked()
	if !remove {
		for _, g := range guarded {
			if prefix.Overlaps(g.prefix) {
				return Entry{}, fmt.Errorf("%s overlaps %s, which is never allowed", host, g.name)
			}
		}
	}
	return Entry{Prefix: prefix, Port: port, PortEnd: end}, nil
}

// hostLinkPlainError refuses an http:// entry for HostLink and names the
// entry to write instead. The relay carries only tunnels, but a tunnel
// carries plain HTTP too: the agent's localhost listener for the port
// tunnels it, except below 1024, where the unprivileged agent gets none.
func hostLinkPlainError(remove bool, port, end int) error {
	const refused = "plain HTTP to " + HostLink + " is not supported, as the host relay only tunnels; "
	every := port == 1 && end == 65535
	ports := strconv.Itoa(port)
	switch {
	case every:
		ports = "*"
	case end > port:
		ports += "-" + strconv.Itoa(end)
	}
	switch {
	case remove:
		return fmt.Errorf(refused+"write -%s:%s (no http://)", HostLink, ports)
	case every:
		return errors.New(refused + "allow " + HostLink + ":PORT (no http://) for each port, then use http://localhost:PORT in the session")
	case end > port:
		return fmt.Errorf(refused+"allow %s:%s (no http://), then use http://localhost:PORT in the session", HostLink, ports)
	case port < 1024:
		return fmt.Errorf(refused+"allow %s:%d (no http://) and tunnel to it through the proxy, as ports below 1024 get no localhost listener", HostLink, port)
	default:
		return fmt.Errorf(refused+"allow %s:%d (no http://), then use http://localhost:%d in the session", HostLink, port, port)
	}
}

// parsePort reads one port number, 1 to 65535.
func parsePort(digits string) (int, error) {
	n, err := strconv.Atoi(digits)
	if !portDigits.MatchString(digits) || err != nil || n < 1 || n > 65535 {
		return 0, errors.New("port must be a number from 1 to 65535")
	}
	return n, nil
}

// checkHost validates a DNS name (a wildcard's part after "*.").
func checkHost(name string) error {
	if name == "" {
		return errors.New("host is empty")
	}
	if len(name) > 253 {
		return errors.New("host is longer than 253 characters")
	}
	labels := strings.Split(name, ".")
	if len(labels) < 2 {
		return errors.New("host must have at least two labels (a bare name, * or *.tld is not allowed)")
	}
	for _, l := range labels {
		if !dnsLabel.MatchString(l) {
			return fmt.Errorf("label %q is not a valid DNS label", l)
		}
	}
	if numericLabel.MatchString(labels[len(labels)-1]) {
		return errIPLiteral
	}
	return nil
}

// HostCovers reports whether pattern matches host: the same name, or a
// wildcard "*.s" and a host (a name, or a narrower wildcard) ending in
// ".s".
func HostCovers(pattern, host string) bool {
	if pattern == host {
		return true
	}
	suffix, wild := strings.CutPrefix(pattern, "*")
	return wild && strings.HasSuffix(host, suffix)
}

// Covers reports whether w allows every host and port e names, whatever
// either one's kind.
func Covers(w, e Entry) bool {
	if w.IsIP() != e.IsIP() {
		return false
	}
	if w.IsIP() {
		return w.Prefix.Bits() <= e.Prefix.Bits() && w.Prefix.Contains(e.Prefix.Addr()) &&
			w.Port <= e.Port && e.Last() <= w.Last()
	}
	return HostCovers(w.Host, e.Host) && w.Port <= e.Port && e.Last() <= w.Last()
}

// Covering returns the other entries of e's kind that cover e (a wildcard
// matching its host, a range or every port holding its ports), so a deny
// can say why a host stays allowed.
func Covering(entries []Entry, e Entry) []Entry {
	var out []Entry
	for _, w := range entries {
		if w != e && w.Plain == e.Plain && Covers(w, e) {
			out = append(out, w)
		}
	}
	return out
}

// Overlapping returns the other entries of e's kind that allow some of e's
// hosts and ports but do not cover e: a narrower or partly overlapping
// range, or a name under a wildcard, so a deny can say what stays allowed.
func Overlapping(entries []Entry, e Entry) []Entry {
	var out []Entry
	for _, w := range entries {
		if w != e && w.Plain == e.Plain && !Covers(w, e) &&
			sameKindOverlap(w, e) &&
			w.Port <= e.Last() && e.Port <= w.Last() {
			out = append(out, w)
		}
	}
	return out
}

// sameKindOverlap reports whether a and b are both IP entries whose
// ranges intersect, or both name entries one of whose hosts covers the other.
func sameKindOverlap(a, b Entry) bool {
	if a.IsIP() != b.IsIP() {
		return false
	}
	if a.IsIP() {
		return a.Prefix.Overlaps(b.Prefix)
	}
	return HostCovers(a.Host, b.Host) || HostCovers(b.Host, a.Host)
}

// merge returns add minus remove, each entry once, sorted name entries
// first (by host), then IP entries (by address, then prefix length), then by
// port, port end, and tunnel before plain.
func merge(add, remove []Entry) []Entry {
	removed := map[Entry]bool{}
	for _, e := range remove {
		removed[e] = true
	}
	seen := map[Entry]bool{}
	var out []Entry
	for _, e := range add {
		if removed[e] || seen[e] {
			continue
		}
		seen[e] = true
		out = append(out, e)
	}
	slices.SortFunc(out, func(a, b Entry) int {
		if a.IsIP() != b.IsIP() {
			if a.IsIP() {
				return 1
			}
			return -1
		}
		if a.IsIP() {
			if c := a.Prefix.Addr().Compare(b.Prefix.Addr()); c != 0 {
				return c
			}
			if c := a.Prefix.Bits() - b.Prefix.Bits(); c != 0 {
				return c
			}
		} else {
			if c := strings.Compare(a.Host, b.Host); c != 0 {
				return c
			}
		}
		if a.Port != b.Port {
			return a.Port - b.Port
		}
		if a.PortEnd != b.PortEnd {
			return a.PortEnd - b.PortEnd
		}
		switch {
		case a.Plain == b.Plain:
			return 0
		case a.Plain:
			return 1
		default:
			return -1
		}
	})
	return out
}
