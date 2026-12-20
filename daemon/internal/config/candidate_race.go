package config

import "time"

// CandidateRaceResult summarizes a bounded in-kernel concurrent pre-flight
// probe across candidate proxy outbound tags (Make-Before-Break failover).
type CandidateRaceResult struct {
	WinningTag    string
	Latency       time.Duration
	Probed        int
	FailedTags    []string
	PerTagLatency map[string]time.Duration
	PerTagError   map[string]string
}
