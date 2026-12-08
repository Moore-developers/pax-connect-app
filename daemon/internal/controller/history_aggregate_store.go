package controller

import (
	"crypto/sha256"
	"encoding/hex"
	"hash/fnv"
	"strconv"
	"strings"
	"time"

	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/stats"
)

// Aggregate data stays in the existing history database and observation transaction.
// Counts are new connections, not summed per-bucket active-connection cardinality.
type aggregateIdentity struct {
	Dimension, Object, Name, Kind, Route, RouteName, Direction string
	Search                                                     string
	RulePackage                                                string
}

type aggregateBucket struct {
	LegacyGap                             bool `json:",omitempty"`
	Bases                                 map[string]aggregateBasis
	MutationAt                            time.Time
	Identity                              aggregateIdentity
	At                                    time.Time
	LastBucketMs                          int64 `json:"-"`
	Upload, Download, Connections, Failed uint64
	Latency                               stats.LogHistogram32
	Latest, Maximum                       uint64
	LatestAt                              time.Time
}

func aggregateIdentities(f config.FlowFact) []aggregateIdentity {
	source := config.ClassifyTrafficSource(f)
	base := aggregateIdentity{Route: f.RouteID, RouteName: f.RouteName, Direction: f.Direction, Kind: source.Kind, Search: strings.Join([]string{f.Domain, f.IP, f.Process, f.Application, f.Rule}, " ")}
	result := []aggregateIdentity{}
	add := func(dimension, object, name string) {
		v := base
		v.Dimension = dimension
		v.Object = object
		v.Name = name
		result = append(result, v)
	}
	if source.Kind == "app" {
		add("application", source.ID, source.Name)
	}
	if source.Kind == "system" || source.Kind == "tool" {
		add("system", source.ID, source.Name)
	}
	if source.Kind == "unknown" {
		add("unknown", "unknown", source.Name)
	}
	if source.Kind == "dns" {
		add("dns", "dns", "域名解析")
		return result
	}
	id, name := config.TrafficTarget(f)
	add("domain", id, name)
	if f.IP != "" {
		add("ip", f.IP, f.IP)
	}
	add("route", f.RouteID, f.RouteName)
	return result
}
func aggregateID(v aggregateIdentity) string {
	// Name is presentation metadata; renaming an object must not split its totals.
	raw := strings.Join([]string{v.Dimension, v.Object, v.Kind, v.Route, v.Direction}, "\x00")
	sum := sha256.Sum256([]byte(raw))
	return hex.EncodeToString(sum[:16])
}

// fastAggregateRowID produces a deterministic non-cryptographic uint64 hex row ID
// for in-memory TrafficRow aggregation without SHA-256 or string-join allocations.
func fastAggregateRowID(v aggregateIdentity) string {
	h := fnv.New64a()
	var sep = [1]byte{0}
	_, _ = h.Write([]byte(v.Dimension))
	_, _ = h.Write(sep[:])
	_, _ = h.Write([]byte(v.Object))
	_, _ = h.Write(sep[:])
	_, _ = h.Write([]byte(v.Kind))
	_, _ = h.Write(sep[:])
	_, _ = h.Write([]byte(v.Route))
	_, _ = h.Write(sep[:])
	_, _ = h.Write([]byte(v.Direction))
	return strconv.FormatUint(h.Sum64(), 16)
}
