package controller

import (
	"testing"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/historystore"
)

func TestDirectActivityAndHotCacheAcceptEmptyDefaultCriteria(t *testing.T) {
	t.Parallel()
	now := time.Unix(1796700000, 0).UTC()
	rollup := &historystore.ColumnRollup{MaxNS: now.UnixNano()}
	read := &historyRead{
		until:         now,
		columnLogRead: &columnLogReadState{},
	}

	eligibleCases := []struct {
		name     string
		criteria *pb.LogCriteria
	}{
		{name: "nil criteria", criteria: nil},
		{name: "empty criteria", criteria: &pb.LogCriteria{}},
		{name: "swift default domainMode only", criteria: &pb.LogCriteria{DomainMode: "contains"}},
	}
	for _, tc := range eligibleCases {
		q := &pb.LogQuery{View: "activity", Scope: "access", Dimension: "application", Criteria: tc.criteria}
		if !directActivityEligible(q, read, rollup) || !directActivityUseRollup(q, read, rollup) {
			t.Fatalf("%s: expected directActivityEligible=true and directActivityUseRollup=true", tc.name)
		}
		if got := logHotQueryKey(q, now); got == "" {
			t.Fatalf("%s: expected non-empty logHotQueryKey", tc.name)
		}
	}

	filtered := &pb.LogQuery{
		View:      "activity",
		Scope:     "access",
		Dimension: "application",
		Criteria:  &pb.LogCriteria{Domain: "qq.com", DomainMode: "contains"},
	}
	if !directActivityEligible(filtered, read, rollup) {
		t.Fatalf("filtered query: expected directActivityEligible=true (0-TEMP streaming path)")
	}
	if directActivityUseRollup(filtered, read, rollup) {
		t.Fatalf("filtered query: expected directActivityUseRollup=false")
	}
	if got := logHotQueryKey(filtered, now); got != "" {
		t.Fatalf("filtered query: expected empty logHotQueryKey, got %q", got)
	}
}
