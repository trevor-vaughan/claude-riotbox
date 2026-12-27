package piauth_test

import (
	"testing"

	. "github.com/onsi/ginkgo/v2"
	. "github.com/onsi/gomega"
)

func TestPiauth(t *testing.T) {
	RegisterFailHandler(Fail)
	RunSpecs(t, "piauth")
}
