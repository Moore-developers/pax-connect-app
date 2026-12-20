package controller

import (
	"testing"
	"time"
)

// queryGoldenTimezone keeps local-day cutoffs independent of the test host.
func queryGoldenTimezone(t *testing.T) {
	t.Helper()
	previous := time.Local
	time.Local = time.FixedZone("UTC+8", 8*60*60)
	t.Cleanup(func() { time.Local = previous })
}
