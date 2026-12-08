package controller

import (
	"context"
	"slices"
	"testing"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/aiusage"
)

func TestSessionLimitsMapsCacheBandsClientsAndTrendFlags(t *testing.T) {
	t.Parallel()
	readMult := 4.8
	readBase := 0.015
	limits := &aiusage.SessionLimits{
		Summary: aiusage.LimitSummary{
			Input:           aiusage.LimitMoney{Official: 1.5, Channel: 0.3},
			Sessions:        3,
			ProblemSessions: 2,
			CacheBands: [3]aiusage.LimitBand{
				{Requests: 4, PricedRequests: 4, Money: aiusage.LimitMoney{Official: 0.6}},
				{Requests: 2, PricedRequests: 2, Money: aiusage.LimitMoney{Official: 0.4}},
				{Requests: 1, PricedRequests: 1, Money: aiusage.LimitMoney{Official: 0.5}},
			},
			Clients: []aiusage.LimitClientSummary{
				{
					CLI:      "codex",
					Sessions: 2,
					Input:    aiusage.LimitMoney{Official: 1.2},
					CacheBands: [3]aiusage.LimitBand{
						{Requests: 3, PricedRequests: 3, Money: aiusage.LimitMoney{Official: 0.5}},
						{Requests: 1, PricedRequests: 1, Money: aiusage.LimitMoney{Official: 0.2}},
						{Requests: 1, PricedRequests: 1, Money: aiusage.LimitMoney{Official: 0.5}},
					},
				},
			},
		},
		Primary: []aiusage.LimitRow{
			{
				ID:           "s:codex:root",
				CLI:          "codex",
				Session:      "root",
				Subagents:    2,
				ReadMultiple: &readMult,
				Lines:        &aiusage.ModelLimit{Model: "gemini-4-neon", Limit: 350000, Warn: 300000, ReadBaseline: &readBase},
				CacheBands: [3]aiusage.LimitBand{
					{Requests: 2, PricedRequests: 2, Money: aiusage.LimitMoney{Official: 0.3}},
					{Requests: 1, PricedRequests: 1, Money: aiusage.LimitMoney{Official: 0.2}},
					{Requests: 1, PricedRequests: 1, Money: aiusage.LimitMoney{Official: 0.5}},
				},
			},
		},
		Trend: &aiusage.LimitTrend{
			Requests: []aiusage.LimitRequest{
				{Request: aiusage.AnalysisRow{CLI: "codex", Session: "root", RequestID: "r1"}, CacheBand: 1, Compressed: true},
			},
		},
	}

	pbLimits := sessionLimits(limits)
	if pbLimits.GetSummary().GetProblemSessions() != 2 || len(pbLimits.GetSummary().GetCacheBands()) != 3 || len(pbLimits.GetSummary().GetClients()) != 1 {
		t.Fatalf("summary mapping %+v", pbLimits.GetSummary())
	}
	if got := pbLimits.GetSummary().GetClients()[0]; got.GetCli() != "codex" || got.GetSessions() != 2 || len(got.GetCacheBands()) != 3 {
		t.Fatalf("client mapping %+v", got)
	}
	if row := pbLimits.GetPrimary()[0]; row.GetSubagents() != 2 || len(row.GetCacheBands()) != 3 || row.GetReadMultiple() != 4.8 || row.GetLines().GetReadBaseline() != 0.015 {
		t.Fatalf("row mapping %+v", row)
	}
	if pt := pbLimits.GetTrend().GetRequests()[0]; pt.GetCacheBand() != 1 || !pt.GetCompressed() {
		t.Fatalf("trend point mapping %+v", pt)
	}

	c := &Controller{userMode: true, aiUsage: true}
	resp, err := c.Hello(context.Background(), &pb.HelloRequest{ProtocolVersion: ProtocolVersion})
	if err != nil {
		t.Fatal(err)
	}
	if !slices.Contains(resp.GetCapabilities(), "ai.usage.limits.cache_bands.v1") {
		t.Fatalf("missing cache_bands capability in %+v", resp.GetCapabilities())
	}
}
