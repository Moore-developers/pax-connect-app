package aiusage

import (
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
)

// EncodeState converts aiusage.State to its protobuf representation.
func EncodeState(v State) *pb.AIUsageState {
	return &pb.AIUsageState{
		Revision:        v.Revision,
		Generation:      v.Generation,
		Backfilling:     v.Backfilling,
		Skipped:         v.Skipped,
		ErrorCode:       v.Error,
		CatalogRevision: v.CatalogRevision,
		CatalogReady:    v.CatalogReady,
		CatalogError:    v.CatalogError,
	}
}

// EncodeTotals converts aiusage.Summary to its protobuf representation.
func EncodeTotals(v Summary) *pb.AIUsageTotals {
	return &pb.AIUsageTotals{
		Count:              v.Count,
		Success:            v.Success,
		Input:              v.Input,
		Read:               v.Read,
		Write:              v.Write,
		Output:             v.Output,
		CostsMicro:         v.Costs[:],
		CostMicro:          v.Cost,
		TpsSum:             v.TPSSum,
		ElapsedSum:         v.ElapsedSum,
		TpsCount:           v.TPSCount,
		ElapsedCount:       v.ElapsedCount,
		BilledCostsMicro:   v.BilledCosts[:],
		UnconfirmedChannel: v.UnconfirmedChannel,
	}
}

func encodeLimitMoney(v LimitMoney) *pb.AIUsageLimitMoney {
	return &pb.AIUsageLimitMoney{Official: v.Official, Channel: v.Channel, ChannelUnknown: v.ChannelUnknown}
}

func encodeOptionalLimitMoney(v *LimitMoney) *pb.AIUsageLimitMoney {
	if v == nil {
		return nil
	}
	return encodeLimitMoney(*v)
}

func encodeModelLimit(v *ModelLimit) *pb.AIUsageModelLimit {
	if v == nil {
		return nil
	}
	return &pb.AIUsageModelLimit{
		Model:        v.Model,
		Limit:        v.Limit,
		Warn:         v.Warn,
		FlatLimit:    v.FlatLimit,
		FlatWarn:     v.FlatWarn,
		Baseline:     v.Baseline,
		ReadBaseline: v.ReadBaseline,
	}
}

func encodeLimitBands(bands [3]LimitBand) []*pb.AIUsageLimitBand {
	out := make([]*pb.AIUsageLimitBand, 0, len(bands))
	for _, band := range bands {
		out = append(out, &pb.AIUsageLimitBand{
			Requests:       band.Requests,
			PricedRequests: band.PricedRequests,
			Money:          encodeLimitMoney(band.Money),
		})
	}
	return out
}

func encodeLimitRows(rows []LimitRow) []*pb.AIUsageLimitRow {
	var out []*pb.AIUsageLimitRow
	for _, r := range rows {
		v := &pb.AIUsageLimitRow{
			Id:               r.ID,
			Cli:              r.CLI,
			SessionId:        r.Session,
			Title:            r.Title,
			TitleSource:      r.TitleSource,
			RawTitle:         r.RawTitle,
			ProjectName:      r.ProjectName,
			Model:            r.Model,
			Effort:           r.Effort,
			Emphasized:       r.Emphasized,
			Note:             r.Note,
			SessionCount:     r.SessionCount,
			Lines:            encodeModelLimit(r.Lines),
			Multiple:         r.Multiple,
			ReadMultiple:     r.ReadMultiple,
			LatestContext:    r.LatestContext,
			LatestStepCost:   r.LatestStepCost,
			BaselineStepCost: r.BaselineStepCost,
			LatestAtMs:       r.LatestAt,
			TotalSpend:       r.TotalSpend,
			SavedCompactUsd:  r.SavedCompactUSD,
			SavedCompactOps:  r.SavedCompactOps,
			CompactCount:     r.CompactCount,
			CompactCostUsd:   r.CompactCostUSD,
			SavedSwitchUsd:   r.SavedSwitchUSD,
			SavedSwitchOps:   r.SavedSwitchOps,
			ClaudePauseMin:   r.ClaudePauseMin,
			OverSpend:        encodeOptionalLimitMoney(r.OverSpend),
			Unpriced:         r.Unpriced,
			Subagents:        r.Subagents,
		}
		v.Bands = encodeLimitBands(r.Bands)
		v.CacheBands = encodeLimitBands(r.CacheBands)
		for _, l := range r.ModelLines {
			v.ModelLines = append(v.ModelLines, &pb.AIUsageLimitModelLine{
				Model:    l.Model,
				Lines:    encodeModelLimit(l.Lines),
				Requests: l.Requests,
			})
		}
		if f := r.Flat; f != nil {
			v.Flat = &pb.AIUsageLimitFlat{
				Limit:     f.Limit,
				Requests:  f.Requests,
				Cost:      encodeLimitMoney(f.Cost),
				OverSpend: encodeOptionalLimitMoney(f.OverSpend),
			}
		}
		out = append(out, v)
	}
	return out
}

// EncodeSessionLimits converts aiusage.SessionLimits to protobuf.
func EncodeSessionLimits(v *SessionLimits) *pb.AIUsageSessionLimits {
	if v == nil {
		return nil
	}
	s := v.Summary
	out := &pb.AIUsageSessionLimits{
		Primary:          encodeLimitRows(v.Primary),
		Secondary:        encodeLimitRows(v.Secondary),
		AgentsIncomplete: v.AgentsIncomplete,
		Summary: &pb.AIUsageLimitSummary{
			Input:         encodeLimitMoney(s.Input),
			OverSpend:     encodeLimitMoney(s.OverSpend),
			Sessions:      s.Sessions,
			OverSessions:  s.OverSessions,
			Requests:      s.Requests,
			Turns:         s.Turns,
			TurnsComplete: s.TurnsComplete,
			Subagents:     s.Subagents,
			Curve:         s.Curve,
		},
	}
	out.Summary.InputTokens = &s.InputTokens
	out.Summary.Bands = encodeLimitBands(s.Bands)
	out.Summary.CacheBands = encodeLimitBands(s.CacheBands)
	out.Summary.ProblemSessions = s.ProblemSessions
	for _, c := range s.Clients {
		out.Summary.Clients = append(out.Summary.Clients, &pb.AIUsageLimitClientSummary{
			Cli:        c.CLI,
			CacheBands: encodeLimitBands(c.CacheBands),
			Sessions:   c.Sessions,
			Input:      encodeLimitMoney(c.Input),
		})
	}
	out.Summary.Multiple = s.Multiple
	out.Summary.ObservedThroughMs = s.ObservedThrough
	for _, day := range s.Days {
		out.Summary.Days = append(out.Summary.Days, &pb.AIUsageLimitDay{
			AtMs:           day.At,
			Sessions:       day.Sessions,
			Input:          encodeLimitMoney(day.Input),
			Requests:       day.Requests,
			PricedRequests: day.PricedRequests,
			Available:      day.Available,
			InputTokens:    &day.InputTokens,
		})
	}
	if c := s.Comparison; c != nil {
		out.Summary.Comparison = &pb.AIUsageLimitComparison{
			Input:       encodeLimitMoney(c.Input),
			Sessions:    c.Sessions,
			FromMs:      c.From,
			ToMs:        c.To,
			InputTokens: &c.InputTokens,
		}
	}
	if c := s.Current; c != nil {
		out.Summary.Current = &pb.AIUsageLimitCurrent{
			Context:            c.Context,
			Limit:              c.Limit,
			Band:               c.Band,
			NativeContextLimit: c.NativeContextLimit,
		}
	}
	if t := v.Trend; t != nil {
		out.Trend = &pb.AIUsageLimitTrend{
			Lines:         encodeModelLimit(t.Lines),
			OverStart:     t.OverStart,
			FlatStart:     t.FlatStart,
			HasWriteLayer: t.HasWriteLayer,
		}
		for _, r := range t.Requests {
			a := r.Request
			out.Trend.Requests = append(out.Trend.Requests, &pb.AIUsageLimitRequest{
				Request: &pb.AIUsageAnalysisRow{
					Cli:               a.CLI,
					SessionId:         a.Session,
					SessionTitle:      a.SessionTitle,
					RequestId:         a.RequestID,
					TurnId:            a.Turn,
					ModelId:           a.Model,
					ReasoningEffort:   a.Effort,
					AtMs:              a.At,
					Totals:            EncodeTotals(a.Summary),
					MaxInput:          a.MaxInput,
					KnownTurnRequests: a.KnownTurnRequests,
					PricedRequests:    a.PricedRequests,
				},
				Lines:      encodeModelLimit(r.Lines),
				Band:       r.Band,
				TurnNumber: r.TurnNumber,
				CacheBand:  r.CacheBand,
				Compressed: r.Compressed,
			})
		}
		for _, m := range t.Switches {
			out.Trend.Switches = append(out.Trend.Switches, &pb.AIUsageLimitSwitch{
				Index:             m.Index,
				Kind:              m.Kind,
				From:              m.From,
				To:                m.To,
				TurnMultiple:      m.TurnMultiple,
				AfterReadMultiple: m.AfterReadMultiple,
			})
		}
	}
	return out
}

// EncodeAnalysis converts aiusage.Analysis to its protobuf representation.
func EncodeAnalysis(a Analysis) *pb.AIUsageAnalysis {
	out := &pb.AIUsageAnalysis{
		State:          EncodeState(a.State),
		Truncated:      a.Truncated,
		RetainedFromMs: a.RetainedFrom,
		Limits:         EncodeSessionLimits(a.Limits),
	}
	for _, r := range a.Rows {
		out.Rows = append(out.Rows, &pb.AIUsageAnalysisRow{
			Cli:               r.CLI,
			SessionId:         r.Session,
			SessionTitle:      r.SessionTitle,
			TurnId:            r.Turn,
			ModelId:           r.Model,
			ReasoningEffort:   r.Effort,
			AtMs:              r.At,
			EndMs:             r.Ended,
			Complete:          r.Complete,
			Compressed:        r.Compressed,
			Totals:            EncodeTotals(r.Summary),
			MaxInput:          r.MaxInput,
			Turns:             r.Turns,
			KnownTurnRequests: r.KnownTurnRequests,
			CompletedTurnIds:  r.CompletedTurnIDs,
			PricedRequests:    r.PricedRequests,
		})
	}
	for _, r := range a.Requests {
		out.Requests = append(out.Requests, &pb.AIUsageAnalysisRow{
			Cli:               r.CLI,
			RequestId:         r.RequestID,
			SessionId:         r.Session,
			SessionTitle:      r.SessionTitle,
			TurnId:            r.Turn,
			ModelId:           r.Model,
			ReasoningEffort:   r.Effort,
			AtMs:              r.At,
			EndMs:             r.Ended,
			Complete:          r.Complete,
			Compressed:        r.Compressed,
			Totals:            EncodeTotals(r.Summary),
			MaxInput:          r.MaxInput,
			Turns:             r.Turns,
			KnownTurnRequests: r.KnownTurnRequests,
			CompletedTurnIds:  r.CompletedTurnIDs,
			PricedRequests:    r.PricedRequests,
		})
	}
	for _, r := range a.ContextUsage {
		v := &pb.AIUsageContextUsage{
			Cli:                 r.CLI,
			SessionId:           r.Session,
			ModelId:             r.Model,
			ReasoningEffort:     r.Effort,
			Requests:            r.Requests,
			Turns:               r.Turns,
			KnownTurnRequests:   r.KnownTurnRequests,
			Subagents:           r.Subagents,
			SubagentsIncomplete: r.SubagentsIncomplete,
		}
		for _, b := range r.Bands {
			v.Bands = append(v.Bands, &pb.AIUsageContextBand{
				Input:              b.Input,
				OfficialCostMicro:  b.OfficialCost,
				ChannelCostMicro:   b.ChannelCost,
				Requests:           b.Requests,
				PricedRequests:     b.PricedRequests,
				UnconfirmedChannel: b.UnconfirmedChannel,
			})
		}
		for _, b := range r.SubagentBands {
			v.SubagentBands = append(v.SubagentBands, &pb.AIUsageContextBand{
				Input:              b.Input,
				OfficialCostMicro:  b.OfficialCost,
				ChannelCostMicro:   b.ChannelCost,
				Requests:           b.Requests,
				PricedRequests:     b.PricedRequests,
				UnconfirmedChannel: b.UnconfirmedChannel,
			})
		}
		out.ContextUsage = append(out.ContextUsage, v)
	}
	return out
}

// EncodeAntigravityModels returns the dated Antigravity model catalog and reference rates.
func EncodeAntigravityModels(now time.Time) *pb.AntigravityModels {
	catalog := &pb.AntigravityModels{}
	all := []string{"free_plus", "pro", "ultra", "enterprise"}
	pro := []string{"pro", "ultra", "enterprise"}
	ultra := []string{"ultra", "enterprise"}
	enterprise := []string{"enterprise"}
	const end = "2026-11-30"
	catalog.Models = []*pb.AntigravityModel{
		{Id: "gemini-4-neon", Name: "Gemini 4 Neon", Plans: pro},
		{Id: "gemini-4-carbon", Name: "Gemini 4 Carbon", Plans: ultra},
		{Id: "gemini-4-argon", Name: "Gemini 4 Argon", Plans: pro},
		{Id: "gemini-4-hydrogen", Name: "Gemini 4 Hydrogen", Plans: pro},
		{Id: "gemini-4-helium", Name: "Gemini 4 Helium", Plans: all},
		{Id: "gemini-3.8-flash", Name: "Gemini 3.8 Flash", Plans: all},
		{Id: "gemini-3.7-flash", Name: "Gemini 3.7 Flash", Plans: enterprise},
		{Id: "gemini-3.6-flash", Name: "Gemini 3.6 Flash", Plans: enterprise},
		{Id: "gemini-3.1-pro", Name: "Gemini 3.1 Pro", Plans: enterprise},
		{Id: "claude-sonnet-5-5", Name: "Claude Sonnet 5.5 (Thinking)", Plans: pro},
		{Id: "claude-opus-5-5", Name: "Claude Opus 5.5 (Thinking)", Plans: pro},
		{Id: "claude-sonnet-4-6", Name: "Claude Sonnet 4.6 (Thinking)", Plans: all[:2], RetiredOn: end},
		{Id: "claude-opus-4-6", Name: "Claude Opus 4.6 (Thinking)", Plans: all[:2], RetiredOn: end},
		{Id: "gpt-oss-120b", Name: "GPT-OSS 120B", Plans: all[:3], RetiredOn: end},
		{Id: "orchestrator", Name: "Orchestrator", Plans: pro, Kind: "orchestrator"},
		{Id: "nano-banana-2", Name: "Nano Banana 2", Kind: "tool"},
	}
	for _, p := range AntigravityPriceSchedule(now) {
		row := &pb.AntigravityRate{
			ModelId:    p.Model,
			Input:      p.Input,
			CacheRead:  p.CacheRead,
			CacheWrite: p.CacheWrite,
			Output:     p.Output,
		}
		if !p.From.IsZero() {
			row.EffectiveOn = p.From.Format(time.DateOnly)
		}
		catalog.Rates = append(catalog.Rates, row)
	}
	return catalog
}
