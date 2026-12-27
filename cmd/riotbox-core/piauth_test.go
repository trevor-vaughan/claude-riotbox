package main

import (
	"os"
	"path/filepath"
	"strings"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"
	"github.com/onsi/gomega/gbytes"
)

var _ = Describe("pi-auth verbs", func() {
	It("prints each copy to mount, and takes a renewed token back", func() {
		host, root := GinkgoT().TempDir(), filepath.Join(GinkgoT().TempDir(), "c")
		file := filepath.Join(host, "auth.json")
		Expect(os.WriteFile(file, []byte(`{"p":{"type":"oauth","refresh":"R1","access":"A","expires":1}}`), 0o600)).To(Succeed())
		stdout, stderr := gbytes.NewBuffer(), gbytes.NewBuffer()
		Expect(run([]string{"pi-auth-seed", "--copy-root", root, host}, stdout, stderr)).To(Equal(0))
		name, path, found := strings.Cut(strings.TrimSuffix(string(stdout.Contents()), "\n"), " ")
		Expect(found).To(BeTrue())
		Expect(name).To(Equal("auth.json"))
		Expect(os.WriteFile(path, []byte(`{"p":{"type":"oauth","refresh":"R2","access":"A","expires":1}}`), 0o600)).To(Succeed())
		Expect(run([]string{"pi-auth-back", "--copy-root", root, host}, stdout, stderr)).To(Equal(0))
		Expect(os.ReadFile(file)).To(ContainSubstring("R2"))
		Expect(string(stderr.Contents())).To(BeEmpty())
	})
	It("fails, saying why, when the copies cannot be made", func() {
		stdout, stderr := gbytes.NewBuffer(), gbytes.NewBuffer()
		Expect(run([]string{"pi-auth-seed", "--copy-root", "/proc/none", GinkgoT().TempDir()}, stdout, stderr)).To(Equal(1))
		Expect(stderr).To(gbytes.Say("riotbox-core: pi-auth: "))
	})
})
