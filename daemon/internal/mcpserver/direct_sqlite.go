package mcpserver

import (
	"context"
	"database/sql"
	"os"
	"path/filepath"
	"sort"
	"time"

	pb "pax-connect/daemon/gen/proto/paxv1"
	_ "pax-connect/daemon/internal/sqlitedriver"
)

const aiUsageExpectedSchemaVersion = 13

// tryDirectAIUsage serves pax_ai_usage summary and optional time-series buckets
// directly from local ai_usage.db (read-only WAL + mmap) without dialing
// pax-connectd (Pax Connect 2.0 M2 Batch 2). Returns (nil, false) whenever
// direct SQLite is disabled, unsupported (e.g. analysis != ""), or unavailable,
// so the caller transparently falls back to gRPC.
func (s *Server) tryDirectAIUsage(ctx context.Context, args map[string]any) (map[string]any, bool) {
	analysis := stringArg(args, "analysis", "")
	if analysis != "" && analysis != "context" && analysis != "limits" {
		return nil, false
	}
	includeBuckets := boolArg(args, "include_buckets")
	granularity := stringArg(args, "granularity", "day")
	if includeBuckets && granularity != "hour" && granularity != "day" {
		return nil, false
	}
	from, until, err := parseTimeRange(args, 7*24*time.Hour, 93*24*time.Hour)
	if err != nil {
		return nil, false
	}

	var analysisProj map[string]any
	if analysis != "" {
		p, ok := s.tryHelperAIAnalysis(ctx, from.UnixMilli(), until.UnixMilli(), analysis)
		if !ok {
			return nil, false
		}
		analysisProj = p
	}

	db, ok := s.openDirectAIUsageDB(ctx)
	if !ok {
		return nil, false
	}
	defer func() { _ = db.Close() }()

	state, err := readDirectAIMeta(ctx, db)
	if err != nil {
		return nil, false
	}
	lastUsed, err := readDirectAILastUsed(ctx, db)
	if err != nil {
		return nil, false
	}
	summaryBuckets, err := readDirectAISummaryBuckets(ctx, db)
	if err != nil {
		return nil, false
	}

	summaryResp := &pb.AIUsageBuckets{
		Buckets:  summaryBuckets,
		State:    state,
		LastUsed: lastUsed,
	}
	summaryProj, err := projection(summaryResp)
	if err != nil {
		return nil, false
	}

	out := map[string]any{
		"timezone": time.Local.String(),
		"summary":  summaryProj,
	}

	if includeBuckets {
		rangeBuckets, err := readDirectAIRangeBuckets(ctx, db, from.UnixMilli(), until.UnixMilli(), granularity, time.Local)
		if err != nil {
			return nil, false
		}
		bucketsResp := &pb.AIUsageBuckets{
			Buckets:  rangeBuckets,
			State:    state,
			LastUsed: lastUsed,
		}
		if p, err := projection(bucketsResp); err == nil {
			if list, ok := p["buckets"].([]any); ok {
				p["buckets"], _ = trimSliceToBudget(list, 100, arrayByteBudget/2)
			}
			out["buckets"] = p
		}
	}

	if analysisProj != nil {
		out["analysis"] = analysisProj
	}

	return out, true
}

func (s *Server) resolveAIUsageDBPath() string {
	var p string
	if s.options.DataDir != "" {
		p = filepath.Join(s.options.DataDir, "ai_usage.db")
	} else if envDir := os.Getenv("PAX_DATA_DIR"); envDir != "" {
		p = filepath.Join(envDir, "ai_usage.db")
	} else {
		home, err := os.UserHomeDir()
		if err != nil || home == "" {
			return ""
		}
		p = filepath.Join(home, "Library", "Application Support", "Pax Connect", "ai_usage.db")
	}
	if abs, err := filepath.Abs(p); err == nil {
		return abs
	}
	return p
}

func readDirectAIMeta(ctx context.Context, db *sql.DB) (*pb.AIUsageState, error) {
	var rev, gen, catRev, catReady sql.NullInt64
	err := db.QueryRowContext(ctx, `SELECT
		(SELECT value FROM meta WHERE key='revision'),
		(SELECT value FROM meta WHERE key='generation'),
		(SELECT value FROM meta WHERE key='catalog_revision'),
		(SELECT value FROM meta WHERE key='catalog_ready')`).Scan(&rev, &gen, &catRev, &catReady)
	if err != nil {
		return nil, err
	}
	return &pb.AIUsageState{
		Revision:        uint64(max(0, rev.Int64)),
		Generation:      uint64(max(0, gen.Int64)),
		CatalogRevision: uint64(max(0, catRev.Int64)),
		CatalogReady:    catReady.Int64 != 0,
	}, nil
}

func readDirectAILastUsed(ctx context.Context, db *sql.DB) ([]*pb.AIUsageLastUsed, error) {
	latest := map[string]int64{}
	for _, q := range []string{
		"SELECT cli, MAX(hour) FROM usage_hourly WHERE count > 0 GROUP BY cli",
		"SELECT cli, MAX(at) FROM requests GROUP BY cli",
	} {
		rows, err := db.QueryContext(ctx, q)
		if err != nil {
			return nil, err
		}
		for rows.Next() {
			var cli string
			var at sql.NullInt64
			if err := rows.Scan(&cli, &at); err != nil {
				_ = rows.Close()
				return nil, err
			}
			if at.Valid && at.Int64 > 0 {
				latest[cli] = at.Int64
			}
		}
		if err := rows.Err(); err != nil {
			_ = rows.Close()
			return nil, err
		}
		_ = rows.Close()
	}
	out := make([]*pb.AIUsageLastUsed, 0, len(latest))
	for cli, at := range latest {
		out = append(out, &pb.AIUsageLastUsed{Cli: cli, AtMs: at})
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Cli < out[j].Cli })
	return out, nil
}

type directBucketKey struct {
	atMs          int64
	cli           string
	profileID     string
	model         string
	serviceSource string
}

func readDirectAISummaryBuckets(ctx context.Context, db *sql.DB) ([]*pb.AIUsageBucket, error) {
	rows, err := db.QueryContext(ctx, `SELECT cli,profile_id,model,MAX(profile_name),service_source,
		SUM(count),SUM(success),SUM(input),SUM(read),SUM(write),SUM(output),
		SUM(c0),SUM(c1),SUM(c2),SUM(c3),SUM(cost),
		SUM(tps_sum),SUM(elapsed_sum),SUM(tps_count),SUM(elapsed_count),
		SUM(b0),SUM(b1),SUM(b2),SUM(b3),SUM(unconfirmed_channel)
		FROM usage_hourly
		GROUP BY cli,profile_id,model,service_source`)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()

	var out []*pb.AIUsageBucket
	for rows.Next() {
		var cli, pid, model, pname, src string
		var count, success, input, read, write, output, c0, c1, c2, c3, cost, tpsC, elC, b0, b1, b2, b3, unconf int64
		var tpsSum, elSum float64
		if err := rows.Scan(&cli, &pid, &model, &pname, &src,
			&count, &success, &input, &read, &write, &output,
			&c0, &c1, &c2, &c3, &cost, &tpsSum, &elSum, &tpsC, &elC,
			&b0, &b1, &b2, &b3, &unconf); err != nil {
			return nil, err
		}
		out = append(out, &pb.AIUsageBucket{
			Cli:           cli,
			ProfileId:     pid,
			ProfileName:   pname,
			ModelId:       model,
			ServiceSource: src,
			Totals: &pb.AIUsageTotals{
				Count:              count,
				Success:            success,
				Input:              input,
				Read:               read,
				Write:              write,
				Output:             output,
				CostsMicro:         []int64{c0, c1, c2, c3},
				CostMicro:          cost,
				TpsSum:             tpsSum,
				ElapsedSum:         elSum,
				TpsCount:           tpsC,
				ElapsedCount:       elC,
				BilledCostsMicro:   []int64{b0, b1, b2, b3},
				UnconfirmedChannel: unconf,
			},
		})
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	sortDirectBuckets(out)
	return out, nil
}

func readDirectAIRangeBuckets(ctx context.Context, db *sql.DB, fromMs, toMs int64, granularity string, loc *time.Location) ([]*pb.AIUsageBucket, error) {
	rows, err := db.QueryContext(ctx, `SELECT hour,cli,profile_id,model,profile_name,service_source,
		count,success,input,read,write,output,
		c0,c1,c2,c3,cost,tps_sum,elapsed_sum,tps_count,elapsed_count,
		b0,b1,b2,b3,unconfirmed_channel
		FROM usage_hourly WHERE hour>=? AND hour<? ORDER BY hour`, fromMs, toMs)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()

	grouped := map[directBucketKey]*pb.AIUsageBucket{}
	for rows.Next() {
		var atMs int64
		var cli, pid, model, pname, src string
		var count, success, input, read, write, output, c0, c1, c2, c3, cost, tpsC, elC, b0, b1, b2, b3, unconf int64
		var tpsSum, elSum float64
		if err := rows.Scan(&atMs, &cli, &pid, &model, &pname, &src,
			&count, &success, &input, &read, &write, &output,
			&c0, &c1, &c2, &c3, &cost, &tpsSum, &elSum, &tpsC, &elC,
			&b0, &b1, &b2, &b3, &unconf); err != nil {
			return nil, err
		}
		if granularity == "day" {
			t := time.UnixMilli(atMs).In(loc)
			atMs = time.Date(t.Year(), t.Month(), t.Day(), 0, 0, 0, 0, loc).UnixMilli()
		}
		k := directBucketKey{atMs: atMs, cli: cli, profileID: pid, model: model, serviceSource: src}
		b := grouped[k]
		if b == nil {
			b = &pb.AIUsageBucket{
				AtMs:          atMs,
				Cli:           cli,
				ProfileId:     pid,
				ProfileName:   pname,
				ModelId:       model,
				ServiceSource: src,
				Totals: &pb.AIUsageTotals{
					CostsMicro:       make([]int64, 4),
					BilledCostsMicro: make([]int64, 4),
				},
			}
			grouped[k] = b
		}
		b.ProfileName = pname
		t := b.Totals
		t.Count += count
		t.Success += success
		t.Input += input
		t.Read += read
		t.Write += write
		t.Output += output
		t.CostsMicro[0] += c0
		t.CostsMicro[1] += c1
		t.CostsMicro[2] += c2
		t.CostsMicro[3] += c3
		t.CostMicro += cost
		t.TpsSum += tpsSum
		t.ElapsedSum += elSum
		t.TpsCount += tpsC
		t.ElapsedCount += elC
		t.BilledCostsMicro[0] += b0
		t.BilledCostsMicro[1] += b1
		t.BilledCostsMicro[2] += b2
		t.BilledCostsMicro[3] += b3
		t.UnconfirmedChannel += unconf
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	out := make([]*pb.AIUsageBucket, 0, len(grouped))
	for _, b := range grouped {
		out = append(out, b)
	}
	sortDirectBuckets(out)
	return out, nil
}

func sortDirectBuckets(out []*pb.AIUsageBucket) {
	sort.Slice(out, func(i, j int) bool {
		if out[i].AtMs != out[j].AtMs {
			return out[i].AtMs < out[j].AtMs
		}
		li := out[i].Cli + out[i].ProfileId + out[i].ModelId + out[i].ServiceSource
		lj := out[j].Cli + out[j].ProfileId + out[j].ModelId + out[j].ServiceSource
		return li < lj
	})
}
