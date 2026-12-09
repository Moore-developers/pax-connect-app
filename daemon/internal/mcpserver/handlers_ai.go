package mcpserver

import (
	"context"
	"errors"
	"strings"
	"sync"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
)

func (s *Server) handleAIUsage(ctx context.Context, b *backend, args map[string]any) (map[string]any, error) {
	if !slicesContain(b.hello.Capabilities, "ai.usage.v1") {
		return nil, errors.New("capability_unavailable")
	}
	includeBuckets := boolArg(args, "include_buckets")
	analysis := stringArg(args, "analysis", "")
	if analysis != "" && analysis != "context" && analysis != "limits" {
		return nil, errors.New("invalid_argument")
	}

	from, until, err := parseTimeRange(args, 7*24*time.Hour, 93*24*time.Hour)
	if err != nil {
		return nil, err
	}

	out := map[string]any{"timezone": b.hello.Timezone}
	var mu sync.Mutex
	var wg sync.WaitGroup
	var firstErr error

	// 1. Always fetch fast summary.
	wg.Add(1)
	go func() {
		defer wg.Done()
		resp, err := b.ai.SummarizeAIUsage(ctx, &pb.AIUsageSummaryQuery{})
		if err != nil {
			mu.Lock()
			if firstErr == nil {
				firstErr = err
			}
			mu.Unlock()
			return
		}
		if p, err := projection(resp); err == nil {
			mu.Lock()
			out["summary"] = p
			mu.Unlock()
		}
	}()

	// 2. Optional time-series buckets.
	if includeBuckets && slicesContain(b.hello.Capabilities, "ai.usage.buckets.timezone.v1") {
		wg.Add(1)
		go func() {
			defer wg.Done()
			resp, err := b.ai.QueryAIUsageBuckets(ctx, &pb.AIUsageQuery{
				FromMs:      from.UnixMilli(),
				ToMs:        until.UnixMilli(),
				Granularity: stringArg(args, "granularity", "day"),
				Timezone:    b.hello.Timezone,
			})
			if err != nil {
				return
			}
			if p, err := projection(resp); err == nil {
				if list, ok := p["buckets"].([]any); ok {
					p["buckets"], _ = trimSliceToBudget(list, 100, arrayByteBudget/2)
				}
				mu.Lock()
				out["buckets"] = p
				mu.Unlock()
			}
		}()
	}

	// 3. Optional context/limits analysis.
	if analysis != "" {
		wg.Add(1)
		go func() {
			defer wg.Done()
			resp, err := b.ai.QueryAIUsageAnalysis(ctx, &pb.AIUsageAnalysisQuery{
				FromMs:     from.UnixMilli(),
				ToMs:       until.UnixMilli(),
				LimitsOnly: analysis == "limits",
			})
			if err != nil {
				return
			}
			if analysis == "context" {
				resp.Rows, resp.Requests, resp.Limits = nil, nil, nil
			} else {
				resp.ContextUsage, resp.Rows, resp.Requests = nil, nil, nil
			}
			if p, err := projection(resp); err == nil {
				redactAITitles(p, false)
				mu.Lock()
				out["analysis"] = p
				mu.Unlock()
			}
		}()
	}

	wg.Wait()
	if firstErr != nil {
		return nil, firstErr
	}
	return out, nil
}

func (s *Server) handleAISessions(ctx context.Context, b *backend, args map[string]any) (map[string]any, error) {
	if !slicesContain(b.hello.Capabilities, "ai.usage.v1") {
		return nil, errors.New("capability_unavailable")
	}
	mode := stringArg(args, "mode", "sessions")
	if mode != "sessions" && mode != "logs" {
		return nil, errors.New("invalid_argument")
	}
	limit := intArg(args, "limit", 20, 1, 50)
	defaultSpan := 7 * 24 * time.Hour
	if mode == "logs" {
		defaultSpan = 24 * time.Hour
	}
	from, until, err := parseTimeRange(args, defaultSpan, 93*24*time.Hour)
	if err != nil {
		return nil, err
	}

	if mode == "logs" {
		resp, err := b.ai.ListAIUsageLogs(ctx, &pb.AIUsageLogQuery{
			FromMs:  from.UnixMilli(),
			ToMs:    until.UnixMilli(),
			Cli:     stringArg(args, "cli", ""),
			ModelId: stringArg(args, "model_id", ""),
			Query:   stringArg(args, "search", ""),
		})
		if err != nil {
			return nil, err
		}
		out, err := projection(resp)
		if err != nil {
			return nil, err
		}
		redactAITitles(out, false)
		if reqs, ok := out["requests"].([]any); ok {
			trimmed, truncated := trimSliceToBudget(reqs, limit, arrayByteBudget)
			out["requests"] = trimmed
			out["truncated"] = truncated
		}
		return out, nil
	}

	resp, err := b.ai.ListAISessions(ctx, &pb.AISessionCatalogQuery{
		FromMs:   from.UnixMilli(),
		ToMs:     until.UnixMilli(),
		Cli:      stringArg(args, "cli", ""),
		Query:    stringArg(args, "search", ""),
		PageSize: uint32(limit),
	})
	if err != nil {
		return nil, err
	}
	out, err := projection(resp)
	if err != nil {
		return nil, err
	}
	delete(out, "nextPageToken")
	redactAITitles(out, true)
	if items, ok := out["items"].([]any); ok {
		trimmed, truncated := trimSliceToBudget(items, limit, arrayByteBudget)
		out["items"] = trimmed
		out["truncated"] = truncated
	}
	return out, nil
}

// redactAITitles prevents prompt-derived titles from leaking raw user prompts.
func redactAITitles(value any, catalog bool) {
	switch v := value.(type) {
	case map[string]any:
		if catalog {
			source, _ := v["titleSource"].(string)
			if strings.Contains(source, "prompt") || strings.Contains(source, "message") {
				key, _ := v["key"].(map[string]any)
				v["title"] = shortSessionID(stringArg(key, "sessionId", ""))
				v["title_redacted"] = true
			}
		} else if id := stringArg(v, "sessionId", ""); id != "" {
			for _, field := range []string{"sessionTitle", "title"} {
				if _, ok := v[field]; ok {
					v[field] = shortSessionID(id)
				}
			}
		}
		for _, child := range v {
			redactAITitles(child, catalog)
		}
	case []any:
		for _, child := range v {
			redactAITitles(child, catalog)
		}
	}
}

func shortSessionID(id string) string {
	runes := []rune(id)
	if len(runes) > 12 {
		return string(runes[:12])
	}
	return id
}
