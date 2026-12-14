package envoyconfig

import (
	"net/netip"
	"strconv"
	"strings"

	"github.com/trevor-vaughan/claude-riotbox/internal/egress/policy"
)

// numRangeRE returns an RE2 fragment matching exactly the decimal numbers
// lo to hi (0 <= lo <= hi), written without leading zeros, so "010" and
// "0022" never match. It splits the range by digit count and each of those
// by leading digit, which keeps it short where an alternation of every
// number would exceed RE2's program size limit.
func numRangeRE(lo, hi int) string {
	var alts []string
	for digits := len(strconv.Itoa(lo)); digits <= len(strconv.Itoa(hi)); digits++ {
		first, last := 0, pow10(digits)-1
		if digits > 1 {
			first = pow10(digits - 1)
		}
		if a, b := max(lo, first), min(hi, last); a <= b {
			alts = append(alts, sameLenRE(strconv.Itoa(a), strconv.Itoa(b)))
		}
	}
	return "(?:" + strings.Join(alts, "|") + ")"
}

func pow10(n int) int {
	p := 1
	for ; n > 0; n-- {
		p *= 10
	}
	return p
}

// sameLenRE matches the digit strings of len(lo) digits from lo to hi.
func sameLenRE(lo, hi string) string {
	if lo == hi {
		return lo
	}
	if lo[0] == hi[0] {
		return lo[:1] + sameLenRE(lo[1:], hi[1:])
	}
	rest := len(lo) - 1
	a, b := lo[0], hi[0]
	if rest == 0 {
		return "[" + string(a) + "-" + string(b) + "]"
	}
	zeros, nines := strings.Repeat("0", rest), strings.Repeat("9", rest)
	var alts []string
	if lo[1:] != zeros {
		alts = append(alts, string(a)+sameLenRE(lo[1:], nines))
		a++
	}
	var tail string
	if hi[1:] != nines {
		tail = string(b) + sameLenRE(zeros, hi[1:])
		b--
	}
	if a <= b {
		mid := string(a)
		if a < b {
			mid = "[" + string(a) + "-" + string(b) + "]"
		}
		alts = append(alts, mid+"[0-9]{"+strconv.Itoa(rest)+"}")
	}
	if tail != "" {
		alts = append(alts, tail)
	}
	return "(?:" + strings.Join(alts, "|") + ")"
}

// ipRE returns an RE2 fragment matching the dotted-decimal addresses of p.
// With loose it also takes leading zeros on each octet, the spellings a
// resolver may still read: only a deny route, which sits after every allow
// of its virtual host, may be that loose.
func ipRE(p netip.Prefix, loose bool) string {
	base := p.Masked().Addr().As4()
	octets := make([]string, 4)
	for i := range octets {
		lo, hi := 0, 255
		switch bits := min(max(p.Bits()-8*i, 0), 8); bits {
		case 8:
			lo, hi = int(base[i]), int(base[i])
		case 0:
		default:
			lo = int(base[i])
			hi = lo + (1 << (8 - bits)) - 1
		}
		octets[i] = numRangeRE(lo, hi)
		if loose {
			octets[i] = "0*" + octets[i]
		}
	}
	return strings.Join(octets, `\.`)
}

// ipAllowRE is the :authority regex of an allowed IP entry: the canonical
// address text, a colon and the port, nothing else. Any other spelling
// falls through to the 403.
func ipAllowRE(e policy.Entry) string {
	var port string
	switch {
	case e.AllPorts():
		port = portRE
	case e.PortEnd != 0:
		port = numRangeRE(e.Port, e.PortEnd)
	default:
		port = strconv.Itoa(e.Port)
	}
	return "^" + ipRE(e.Prefix, false) + ":" + port + "$"
}
