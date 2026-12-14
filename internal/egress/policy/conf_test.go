package policy_test

import (
	"strings"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"

	"github.com/trevor-vaughan/claude-riotbox/internal/egress/policy"
)

// item parses raw as a conf line read from line.
func item(raw string, line int) policy.Item {
	it, err := policy.ParseItem(raw)
	ExpectWithOffset(1, err).NotTo(HaveOccurred())
	it.Line = line
	return it
}

var _ = Describe("ParseItem", func() {
	DescribeTable("accepts",
		func(raw string, want policy.Item) {
			Expect(policy.ParseItem(raw)).To(Equal(want))
		},
		Entry("a host, folded to lowercase", "API.example.com", policy.Item{Entry: entry("api.example.com", 443)}),
		Entry("a removal with a port", "-a.example:8443", policy.Item{Entry: entry("a.example", 8443), Remove: true}),
		Entry("a group", "@pypi", policy.Item{Group: "pypi"}),
		Entry("a group removal", "-@npm", policy.Item{Group: "npm", Remove: true}),
		Entry("a group name with digits and dashes", "@corp-2", policy.Item{Group: "corp-2"}),
	)

	DescribeTable("rejects",
		func(raw, reason string) {
			_, err := policy.ParseItem(raw)
			Expect(err).To(MatchError(ContainSubstring(reason)))
		},
		Entry("an uppercase group name", "@PyPI", `invalid group name "PyPI"`),
		Entry("an empty group name", "@", `invalid group name ""`),
		Entry("a group name with a dot", "@a.b", "invalid group name"),
		Entry("a group name that starts with a dash", "@-a", "invalid group name"),
		Entry("a group name over 63 characters", "@"+strings.Repeat("a", 64), "invalid group name"),
		Entry("a double @", "@@x", "invalid group name"),
		Entry("an invalid entry, naming it", "0x0a.0.0.1", `invalid egress entry "0x0a.0.0.1": host looks like an IP address`),
	)

	It("spells an item as a conf file does", func() {
		Expect(policy.Item{Group: "npm", Remove: true}.String()).To(Equal("-@npm"))
		Expect(policy.Item{Entry: entry("a.example", 8443)}.String()).To(Equal("a.example:8443"))
		Expect(policy.Item{Entry: entry("a.example", 443), Remove: true}.String()).To(Equal("-a.example"))
	})

	It("says two items name the same thing whatever their signs, and an entry never names a group", func() {
		Expect(item("a.example", 0).Names(item("-a.example", 3))).To(BeTrue())
		Expect(item("@npm", 0).Names(item("-@npm", 0))).To(BeTrue())
		Expect(item("@npm", 0).Names(item("@pypi", 0))).To(BeFalse())
		Expect(item("a.example", 0).Names(item("a.example:8443", 0))).To(BeFalse())
		Expect(item("a.example", 0).Names(item("@npm", 0))).To(BeFalse())
	})
})

var _ = Describe("ParseFile", func() {
	It("reads a flat file, as every egress.conf before sections was, as allow items in order", func() {
		c, err := policy.ParseFile("egress.conf", []byte("# hosts\n\napi.example.com  # why\r\n-b.example\n  c.example:8443\n"))
		Expect(err).NotTo(HaveOccurred())
		Expect(c).To(Equal(policy.Conf{
			Name:  "egress.conf",
			Items: []policy.Item{item("api.example.com", 3), item("-b.example", 4), item("c.example:8443", 5)},
		}))
	})

	It("reads the preamble's setting, groups, and several allow sections", func() {
		text := "strict  # nothing implicit\n" + // 1
			"[group mirrors]\n" + // 2
			"mirror.corp.example:8443\n" + // 3
			"*.pkg.corp.example\n" + // 4
			"\n" + // 5
			"[allow]\n" + // 6
			"@agent\n" + // 7
			"@mirrors\n" + // 8
			"-@npm\n" + // 9
			"api.internal.example\n" + // 10
			"[group  b ]\n" + // 11
			"b.example\n" + // 12
			"[allow]\n" + // 13
			"-pypi.org\n" // 14
		c, err := policy.ParseFile("x", []byte(text))
		Expect(err).NotTo(HaveOccurred())
		Expect(c.Strict).To(Equal(policy.StrictOn))
		Expect(c.StrictLine).To(Equal(1))
		Expect(c.Groups).To(Equal([]policy.GroupDef{
			{Name: "mirrors", Members: []policy.Entry{entry("mirror.corp.example", 8443), entry("*.pkg.corp.example", 443)}, Line: 2},
			{Name: "b", Members: []policy.Entry{entry("b.example", 443)}, Line: 11},
		}))
		Expect(c.Items).To(Equal([]policy.Item{
			item("@agent", 7), item("@mirrors", 8), item("-@npm", 9), item("api.internal.example", 10), item("-pypi.org", 14),
		}))
	})

	DescribeTable("reads the strict setting",
		func(text string, want policy.StrictSetting, line int) {
			c, err := policy.ParseFile("x", []byte(text))
			Expect(err).NotTo(HaveOccurred())
			Expect(c.Strict).To(Equal(want))
			Expect(c.StrictLine).To(Equal(line))
		},
		Entry("bare", "strict\n", policy.StrictOn, 1),
		Entry("on", "strict = on\n", policy.StrictOn, 1),
		Entry("off, without spaces", "strict=off\n", policy.StrictOff, 1),
		Entry("with spaces and a comment", "  strict   =   on  # yes\n", policy.StrictOn, 1),
		Entry("twice: the last one counts", "a.example\nstrict = on\nstrict = off\n", policy.StrictOff, 3),
		Entry("absent", "a.example\n", policy.StrictUnset, 0),
	)

	DescribeTable("reads the permissive setting",
		func(text string, want policy.PermissiveSetting, line int) {
			c, err := policy.ParseFile("x", []byte(text))
			Expect(err).NotTo(HaveOccurred())
			Expect(c.Permissive).To(Equal(want))
			Expect(c.PermissiveLine).To(Equal(line))
		},
		Entry("unset", "a.example\n", policy.PermissiveUnset, 0),
		Entry("on", "permissive = on\n", policy.PermissiveOn, 1),
		Entry("off, without spaces", "permissive=off\n", policy.PermissiveOff, 1),
		Entry("deny", "permissive = deny\n", policy.PermissiveDeny, 1),
		Entry("beside strict and allow_plain", "strict\nallow_plain = on\npermissive = on\n", policy.PermissiveOn, 3),
		Entry("twice: the last one counts", "permissive = on\npermissive = off\n", policy.PermissiveOff, 2),
	)

	DescribeTable("spells the permissive setting as a conf file does",
		func(s policy.PermissiveSetting, want string) {
			Expect(s.String()).To(Equal(want))
		},
		Entry("unset", policy.PermissiveUnset, ""),
		Entry("on", policy.PermissiveOn, "permissive = on"),
		Entry("off", policy.PermissiveOff, "permissive = off"),
		Entry("deny", policy.PermissiveDeny, "permissive = deny"),
	)

	DescribeTable("reads the allow_plain setting",
		func(text string, want policy.PlainSetting, line int) {
			c, err := policy.ParseFile("x", []byte(text))
			Expect(err).NotTo(HaveOccurred())
			Expect(c.AllowPlain).To(Equal(want))
			Expect(c.AllowPlainLine).To(Equal(line))
		},
		Entry("on", "allow_plain = on\n", policy.PlainOn, 1),
		Entry("off, without spaces", "allow_plain=off\n", policy.PlainOff, 1),
		Entry("beside strict", "strict\nallow_plain = on\n", policy.PlainOn, 2),
		Entry("twice: the last one counts", "allow_plain = on\nallow_plain = off\n", policy.PlainOff, 2),
		Entry("absent", "a.example\n", policy.PlainUnset, 0),
	)

	It("reads http:// entries in [allow] and in a group", func() {
		c, err := policy.ParseFile("x", []byte("http://a.example\n[group m]\nhttp://m.example:8080\n[allow]\n-http://b.example\n"))
		Expect(err).NotTo(HaveOccurred())
		Expect(c.Items).To(Equal([]policy.Item{
			{Entry: plain("a.example", 80), Line: 1},
			{Entry: plain("b.example", 80), Remove: true, Line: 5},
		}))
		Expect(c.Groups[0].Members).To(Equal([]policy.Entry{plain("m.example", 8080)}))
	})

	It("reads a section header with a trailing comment", func() {
		c, err := policy.ParseFile("x", []byte("[group m] # c\nm.example\n"))
		Expect(err).NotTo(HaveOccurred())
		Expect(c.Groups).To(Equal([]policy.GroupDef{{Name: "m", Members: []policy.Entry{entry("m.example", 443)}, Line: 1}}))
	})

	It("lists a group member given twice once", func() {
		c, err := policy.ParseFile("x", []byte("[group m]\nm.example\nM.example:443\nn.example\nm.example\n"))
		Expect(err).NotTo(HaveOccurred())
		Expect(c.Groups).To(Equal([]policy.GroupDef{{Name: "m", Members: []policy.Entry{entry("m.example", 443), entry("n.example", 443)}, Line: 1}}))
	})

	It("returns an empty Conf, named, for an empty file", func() {
		Expect(policy.ParseFile("x", nil)).To(Equal(policy.Conf{Name: "x"}))
	})

	DescribeTable("rejects, naming the file and line",
		func(text, want string) {
			_, err := policy.ParseFile("x", []byte(text))
			Expect(err).To(MatchError(HavePrefix(want)))
		},
		Entry("an unknown section", "[allowed]\n", `x:1: unknown section "[allowed]"`),
		Entry("a group header without a name", "a.example\n[group]\n", `x:2: unknown section "[group]"`),
		Entry("a group name that is not lowercase", "[group Mirrors]\nm.example\n", `x:1: invalid group name "Mirrors"`),
		Entry("defining the reserved agent group", "[group agent]\na.example\n", "x:1: @agent is reserved"),
		Entry("a group defined twice", "[group a]\na.example\n[group a]\nb.example\n", "x:3: group a is already defined on line 1"),
		Entry("a removal in a group", "[group a]\n-a.example\n", `x:2: a group lists hosts only: "-a.example"`),
		Entry("a reference in a group", "[group a]\n@b\n", `x:2: a group lists hosts only: "@b"`),
		Entry("an empty group before another section", "[group a]\n\n# none\n[allow]\n", "x:1: group a has no members"),
		Entry("an empty group at the end", "a.example\n[group a]\n", "x:2: group a has no members"),
		Entry("an unknown setting", "mode = fast\n", `x:1: unknown setting "mode"`),
		Entry("a strict value that is not on or off", "strict = yes\n", `x:1: strict must be on or off, not "yes"`),
		Entry("an uppercase strict value", "strict = ON\n", `x:1: strict must be on or off, not "ON"`),
		Entry("an empty strict value", "strict =\n", `x:1: strict must be on or off, not ""`),
		Entry("strict in an allow section", "[allow]\nstrict\n", "x:2: the strict setting must come before the first [section]"),
		Entry("strict in a group", "[group a]\na.example\nstrict = off\n", "x:3: the strict setting must come before the first [section]"),
		Entry("an allow_plain value that is not on or off", "allow_plain = yes\n", `x:1: allow_plain must be on or off, not "yes"`),
		Entry("allow_plain as a bare word", "allow_plain\n", `x:1: invalid egress entry "allow_plain"`),
		Entry("allow_plain in an allow section", "[allow]\nallow_plain = on\n", "x:2: the allow_plain setting must come before the first [section]"),
		Entry("a permissive value that is not on, off or deny", "permissive = maybe\n", `x:1: permissive must be on, off or deny, not "maybe"`),
		Entry("an uppercase permissive deny", "permissive = DENY\n", `x:1: permissive must be on, off or deny, not "DENY"`),
		Entry("strict = deny", "strict = deny\n", `x:1: strict must be on or off, not "deny"`),
		Entry("allow_plain = deny", "allow_plain = deny\n", `x:1: allow_plain must be on or off, not "deny"`),
		Entry("permissive as a bare word", "permissive\n", `x:1: invalid egress entry "permissive"`),
		Entry("permissive in an allow section", "[allow]\npermissive = on\n", "x:2: the permissive setting must come before the first [section]"),
		Entry("an invalid entry", "a.example\n0x0a.0.0.1\n", `x:2: invalid egress entry "0x0a.0.0.1": `),
		Entry("an invalid group reference", "@Bad\n", `x:1: invalid group name "Bad"`),
		Entry("an invalid group member", "[group a]\n0x0a.0.0.1\n", `x:2: invalid egress entry "0x0a.0.0.1": `),
		Entry("a control character in a header, quoted", "[\x1b]\n", `x:1: unknown section "[\x1b]"`),
		Entry("a non-ASCII section name", "[allöw]\n", `x:1: unknown section "[allöw]"`),
		Entry("a non-ASCII setting name", "stríct = on\n", `x:1: unknown setting "stríct"`),
		Entry("a non-ASCII group name", "[group mïrrors]\nm.example\n", `x:1: invalid group name "mïrrors"`),
	)
})

var _ = Describe("ParseList", func() {
	It("reads bare entries", func() {
		Expect(policy.ParseList("agent.conf", []byte("a.example\n*.b.example:8443\n"))).To(Equal([]policy.Entry{entry("a.example", 443), entry("*.b.example", 8443)}))
	})

	It("reads http:// entries, as applied.conf holds them", func() {
		Expect(policy.ParseList("applied.conf", []byte("a.example\nhttp://a.example\n"))).To(Equal([]policy.Entry{entry("a.example", 443), plain("a.example", 80)}))
	})

	It("tolerates an [allow] header", func() {
		Expect(policy.ParseList("agent.conf", []byte("a.example\n[allow]\nb.example\n"))).To(Equal([]policy.Entry{entry("a.example", 443), entry("b.example", 443)}))
	})

	It("is empty for an empty file", func() {
		Expect(policy.ParseList("agent.conf", nil)).To(BeEmpty())
	})

	DescribeTable("rejects anything but bare entries, naming the file and line",
		func(text, want string) {
			_, err := policy.ParseList("agent.conf", []byte(text))
			Expect(err).To(MatchError(HavePrefix(want)))
		},
		Entry("a removal", "a.example\n-b.example\n", "agent.conf:2: only host entries are allowed here, not -b.example"),
		Entry("a group reference", "@npm\n", "agent.conf:1: only host entries are allowed here, not @npm"),
		Entry("a setting", "strict\n", "agent.conf:1: a setting is not allowed here"),
		Entry("allow_plain", "allow_plain = on\n", "agent.conf:1: a setting is not allowed here"),
		Entry("permissive", "permissive = on\n", "agent.conf:1: a setting is not allowed here"),
		Entry("a group", "[group a]\na.example\n", "agent.conf:1: a section is not allowed here"),
		Entry("an [inject] row", "[inject]\nK a.k.example x-api-key\n", "agent.conf:2: a section is not allowed here"),
		Entry("an invalid entry", "0x0a.0.0.1\n", `agent.conf:1: invalid egress entry "0x0a.0.0.1"`),
	)
})

var _ = Describe("IsSettingLine", func() {
	DescribeTable("tells a setting line for a key",
		func(line, key string, want bool) { Expect(policy.IsSettingLine(line, key)).To(Equal(want)) },
		Entry("strict, bare", "strict", "strict", true),
		Entry("strict = off", "strict = off", "strict", true),
		Entry("a bad value is still a strict line", "strict=bogus", "strict", true),
		Entry("permissive = on", "permissive = on", "permissive", true),
		Entry("permissive is not strict", "permissive = on", "strict", false),
		Entry("an entry", "a.example", "permissive", false),
		Entry("a host that starts with strict", "strict.example.com", "strict", false),
		Entry("another setting", "mode = on", "strict", false),
		Entry("an empty line", "", "strict", false),
	)
})
