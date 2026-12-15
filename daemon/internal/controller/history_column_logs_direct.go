package controller

import (
	"context"
	"database/sql"
	"errors"
	"math"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/historystore"
)

func (c *Controller) logsCommitSerial() uint64 {
	job, err := c.logJob()
	if err != nil || job == nil {
		return 0
	}
	if provider, ok := job.logs.(interface{ CommitSerial() uint64 }); ok {
		return provider.CommitSerial()
	}
	return 0
}

func (c *Controller) logsReaderDB() *sql.DB {
	job, err := c.logJob()
	if err != nil || job == nil {
		return nil
	}
	if provider, ok := job.logs.(interface{ Reader() *sql.DB }); ok {
		return provider.Reader()
	}
	return nil
}

// PrewarmLogRollup builds the compact in-memory 10-min rollup asynchronously on startup
// so 1M-row directory switches and domain/app clicks hit <5ms from the very first click.
func (c *Controller) PrewarmLogRollup(ctx context.Context) {
	c.prewarmLogRollup(ctx)
}

// prewarmLogRollup builds the compact in-memory 10-min rollup asynchronously on startup
// so 1M-row directory switches and domain/app clicks hit <5ms from the very first click.
func (c *Controller) prewarmLogRollup(ctx context.Context) {
	if c.logHot == nil {
		return
	}
	db := c.logsReaderDB()
	if db == nil {
		return
	}
	meta, ok := c.logStateSnapshot()
	if !ok {
		if job, err := c.logJob(); err == nil && job != nil {
			if m, err := job.logs.SnapshotMeta(ctx); err == nil {
				meta, ok = m, true
			}
		}
	}
	if !ok {
		return
	}
	if r, stale := c.logHot.getRollup(meta); r != nil && !stale {
		return
	}
	leader, wait := c.logHot.beginOrWaitRollup()
	if !leader {
		if wait != nil {
			select {
			case <-wait:
			case <-ctx.Done():
			}
		}
		return
	}
	defer c.logHot.finishRollupBuild()

	buildCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	rollup, err := historystore.BuildColumnRollup(buildCtx, db, meta)
	if err != nil || rollup == nil {
		return
	}
	// Publish immediately so directory queries hit in <1ms, then warm app inventory & identity map.
	if latest, ok := c.logStateSnapshot(); !ok || (latest.ClearGeneration == meta.ClearGeneration &&
		latest.SummaryGeneration == meta.SummaryGeneration &&
		latest.JournalGeneration == meta.JournalGeneration) {
		c.logHot.setRollup(rollup)
		go func(r *historystore.ColumnRollup) {
			wctx, wcancel := context.WithTimeout(context.Background(), 5*time.Second)
			defer wcancel()
			if apps, aerr := c.historyUserApplications(wctx); aerr == nil {
				classify := func(id, path string) (config.RoutingApplication, bool) {
					return userApplicationMatch(id, path, apps)
				}
				r.WarmIdentityLookup(wctx, db, len(apps), classify)
			}
		}(rollup)
	}
}

func (c *Controller) currentLogRollup(ctx context.Context, meta historystore.LogsMeta) *historystore.ColumnRollup {
	if c.logHot == nil {
		return nil
	}
	if r, stale := c.logHot.getRollup(meta); r != nil {
		if !stale {
			return r
		}
		// Keep stale-while-revalidate for retention-only prunes (Cutoff already filters expired
		// buckets) and large datasets; refresh small datasets synchronously for exact read-after-write.
		if r.Meta.LogsRevision == meta.LogsRevision || len(r.Buckets) >= 1000 {
			go c.prewarmLogRollup(context.Background())
			return r
		}
	}
	// Singleflight wait/load: concurrent QueryLogObjects + QueryLogs both wait on the same
	// ~350ms pax_rollup_10m load instead of one racing past into a 5s full-table scan.
	fastCtx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	c.prewarmLogRollup(fastCtx)
	if r, _ := c.logHot.getRollup(meta); r != nil {
		return r
	}
	go c.prewarmLogRollup(context.Background())
	return nil
}

func directActivityQueryEligible(q *pb.LogQuery, r *historyRead) bool {
	if q == nil || r == nil || r.columnLogRead == nil {
		return false
	}
	if q.View != "activity" || (q.Scope != "access" && q.Scope != "system") || q.RouteId != "" || q.ConnectionKey != "" || q.ProblemId != "" {
		return false
	}
	if r.columnSnapshot != nil && !r.columnSnapshot.IsCurrent() {
		return false
	}
	return true
}

func directActivityEligible(q *pb.LogQuery, r *historyRead, rollup *historystore.ColumnRollup) bool {
	return rollup != nil && directActivityQueryEligible(q, r)
}

func directActivityUseRollup(q *pb.LogQuery, r *historyRead, rollup *historystore.ColumnRollup) bool {
	if hasLogCriteria(q.GetCriteria()) || (q.Quick != "" && q.Quick != "all") || q.Dimension == "ip" {
		return false
	}
	return rollup.MaxNS == 0 || r.until.UnixNano() >= rollup.MaxNS
}

func (c *Controller) tryDirectColumnLogObjects(ctx context.Context, q *pb.LogQuery, r *historyRead, token string) (*pb.LogObjectPage, bool, error) {
	if !directActivityQueryEligible(q, r) {
		return nil, false, nil
	}
	meta := r.columnSnapshot.Meta()
	rollup := c.currentLogRollup(ctx, meta)
	if rollup == nil {
		return nil, false, nil
	}
	f := columnLogFilter(q)
	f.ObjectID = ""
	if q.Scope == "" && q.Dimension != "system" {
		f.Level = ""
	}
	sig := querySignature([]any{"typed_count_desc_v3", q.Dimension, q.Search, q.ConnectionKey, q.IncludeDns, q.Quick, q.Criteria, q.Level, q.Scope})
	start, end, err := historyBoundPage(q.Cursor, math.MaxInt-100, int(q.Limit), 100, sig)
	if err != nil {
		return nil, true, err
	}
	w := r.columnLogRead.window
	classify := func(id, path string) (config.RoutingApplication, bool) { return userApplicationMatch(id, path, w.Apps) }
	var items []historystore.ColumnLogObject
	var total, unknown, objects uint64
	var chosen *historystore.ColumnLogObject
	if directActivityUseRollup(q, r, rollup) {
		items, total, unknown, objects, chosen = rollup.Objects(w.From, w.Until, w.Cutoff, f, len(w.Apps), classify, q.Search, q.ObjectId, start, end-start)
	} else {
		db := c.logsReaderDB()
		if db == nil {
			return nil, false, nil
		}
		if rollup.MaxNS > 0 && r.until.UnixNano() < rollup.MaxNS {
			if cut, cerr := historystore.HasBoundaryCut(ctx, db, w.From, w.Until, w.Cutoff); cerr != nil || cut {
				return nil, false, nil
			}
		}
		items, total, unknown, objects, chosen, err = rollup.DirectActivitySearchObjects(ctx, db, w.From, w.Until, w.Cutoff, f, w.Collection, len(w.Apps), classify, q.Search, q.ObjectId, start, end-start)
		if err != nil {
			return nil, true, err
		}
	}
	if start > int(objects) {
		return nil, true, errors.New("history_cursor_expired")
	}
	end = min(end, int(objects))
	out := &pb.LogObjectPage{
		ReadToken:     token,
		History:       historyState(r.meta),
		TotalEvents:   total,
		UnknownEvents: unknown,
		NextCursor:    historyBoundNext(end, int(objects), sig),
	}
	for _, v := range items {
		out.Items = append(out.Items, &pb.LogObject{Id: v.ID, Name: v.Name, Symbol: v.Symbol, Count: v.Count})
	}
	if (q.Scope != "" || q.Dimension == "system") && chosen != nil {
		out.SelectedObject = &pb.LogObject{Id: chosen.ID, Name: chosen.Name, Symbol: chosen.Symbol, Count: chosen.Count}
	}
	return out, true, nil
}

func (c *Controller) tryDirectColumnLogPage(ctx context.Context, q *pb.LogQuery, r *historyRead, token string) (*pb.LogPage, bool, error) {
	if !directActivityQueryEligible(q, r) {
		return nil, false, nil
	}
	meta := r.columnSnapshot.Meta()
	rollup := c.currentLogRollup(ctx, meta)
	if rollup == nil {
		return nil, false, nil
	}
	db := c.logsReaderDB()
	if db == nil {
		return nil, false, nil
	}
	f := columnLogFilter(q)
	w := r.columnLogRead.window
	classify := func(id, path string) (config.RoutingApplication, bool) { return userApplicationMatch(id, path, w.Apps) }
	sig := logViewSignature(q)
	workbench := applicationWorkbenchPage(q)
	useRollup := directActivityUseRollup(q, r, rollup)
	if !useRollup && rollup.MaxNS > 0 && r.until.UnixNano() < rollup.MaxNS {
		if cut, cerr := historystore.HasBoundaryCut(ctx, db, w.From, w.Until, w.Cutoff); cerr != nil || cut {
			return nil, false, nil
		}
	}

	if !useRollup {
		var after *historystore.ActivityPageKey
		var offset, limit int
		if workbench {
			if q.Cursor != "" {
				var err error
				after, err = parseApplicationPageCursor(q.Cursor, sig, q.ReadToken)
				if err != nil {
					return nil, true, err
				}
			}
			limit = int(q.Limit)
			if limit <= 0 || limit > 100 {
				limit = 100
			}
			total, page, groups, events, err := rollup.DirectActivitySearchPage(ctx, db, w.From, w.Until, w.Cutoff, f, w.Collection, len(w.Apps), classify, after, offset, limit+1, true)
			if err != nil {
				return nil, true, err
			}
			out := &pb.LogPage{
				ReadToken:    token,
				History:      historyState(r.meta),
				HeadSequence: r.meta.LogHeadSequence,
				Total:        total,
				AsOf:         timestamppb.New(r.until),
			}
			if len(page) > limit {
				page = page[:limit]
				out.NextCursor = applicationPageCursor(page[len(page)-1], sig, out.ReadToken)
			}
			for _, pk := range page {
				g, ok := groups[pk.Key]
				if !ok {
					return nil, true, errors.New("history_expired")
				}
				e, ok := events[g.EventID]
				if !ok {
					return nil, true, errors.New("history_expired")
				}
				out.Records = append(out.Records, columnGroupRecord(g, e))
			}
			if len(out.Records) > 0 {
				local := *r
				local.userApplications = classifySharedLogSources(out.Records, w.Apps)
				for i, record := range out.Records {
					out.Records[i] = local.materializeRecord(record)
				}
			}
			return out, true, nil
		}
		start, end, err := historyBoundPage(q.Cursor, math.MaxInt-100, int(q.Limit), 100, sig)
		if err != nil {
			return nil, true, err
		}
		total, page, groups, events, err := rollup.DirectActivitySearchPage(ctx, db, w.From, w.Until, w.Cutoff, f, w.Collection, len(w.Apps), classify, nil, start, end-start, true)
		if err != nil {
			return nil, true, err
		}
		if start > int(total) {
			return nil, true, errors.New("history_cursor_expired")
		}
		end = min(end, int(total))
		out := &pb.LogPage{
			ReadToken:    token,
			History:      historyState(r.meta),
			HeadSequence: r.meta.LogHeadSequence,
			Total:        total,
			NextCursor:   historyBoundNext(end, int(total), sig),
			AsOf:         timestamppb.New(r.until),
			Options:      &pb.LogOptions{Applications: rollup.Apps, Routes: rollup.Routes, RulePackages: rollup.RulePackages},
		}
		for _, pk := range page {
			g, ok := groups[pk.Key]
			if !ok {
				return nil, true, errors.New("history_expired")
			}
			e, ok := events[g.EventID]
			if !ok {
				return nil, true, errors.New("history_expired")
			}
			out.Records = append(out.Records, columnGroupRecord(g, e))
		}
		if len(out.Records) > 0 {
			local := *r
			local.userApplications = classifySharedLogSources(out.Records, w.Apps)
			for i, record := range out.Records {
				out.Records[i] = local.materializeRecord(record)
			}
		}
		return out, true, nil
	}

	total := rollup.Count(w.From, w.Until, w.Cutoff, f, len(w.Apps), classify)
	out := &pb.LogPage{
		ReadToken:    token,
		History:      historyState(r.meta),
		HeadSequence: r.meta.LogHeadSequence,
		Total:        total,
		AsOf:         timestamppb.New(r.until),
	}

	if total == 0 {
		if !workbench {
			out.Options = &pb.LogOptions{Applications: rollup.Apps, Routes: rollup.Routes, RulePackages: rollup.RulePackages}
		}
		return out, true, nil
	}

	var after *historystore.ActivityPageKey
	var offset, limit int
	if workbench {
		if q.Cursor != "" {
			var err error
			after, err = parseApplicationPageCursor(q.Cursor, sig, q.ReadToken)
			if err != nil {
				return nil, true, err
			}
		}
		limit = int(q.Limit)
		if limit <= 0 || limit > 100 {
			limit = 100
		}
		if q.RecoveryOffset > 0 && after == nil && q.ReadToken == "" && total > 0 {
			offset = min(int(q.RecoveryOffset)/limit, (int(total)-1)/limit) * limit
		}
		page, groups, events, err := rollup.DirectActivityPage(ctx, db, w.From, w.Until, w.Cutoff, f, len(w.Apps), classify, after, offset, limit+1)
		if err != nil {
			return nil, true, err
		}
		if len(page) > limit {
			page = page[:limit]
			out.NextCursor = applicationPageCursor(page[len(page)-1], sig, out.ReadToken)
		}
		for _, pk := range page {
			g, ok := groups[pk.Key]
			if !ok {
				return nil, true, errors.New("history_expired")
			}
			e, ok := events[g.EventID]
			if !ok {
				return nil, true, errors.New("history_expired")
			}
			out.Records = append(out.Records, columnGroupRecord(g, e))
		}
	} else {
		start, end, err := historyBoundPage(q.Cursor, int(total), int(q.Limit), 100, sig)
		if err != nil {
			return nil, true, err
		}
		out.NextCursor = historyBoundNext(end, int(total), sig)
		page, groups, events, err := rollup.DirectActivityPage(ctx, db, w.From, w.Until, w.Cutoff, f, len(w.Apps), classify, nil, start, end-start)
		if err != nil {
			return nil, true, err
		}
		for _, pk := range page {
			g, ok := groups[pk.Key]
			if !ok {
				return nil, true, errors.New("history_expired")
			}
			e, ok := events[g.EventID]
			if !ok {
				return nil, true, errors.New("history_expired")
			}
			out.Records = append(out.Records, columnGroupRecord(g, e))
		}
		out.Options = &pb.LogOptions{Applications: rollup.Apps, Routes: rollup.Routes, RulePackages: rollup.RulePackages}
	}

	if len(out.Records) > 0 {
		local := *r
		local.userApplications = classifySharedLogSources(out.Records, w.Apps)
		for i, record := range out.Records {
			out.Records[i] = local.materializeRecord(record)
		}
	}
	return out, true, nil
}
