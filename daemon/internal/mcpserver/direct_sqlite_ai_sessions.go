package mcpserver

import (
	"bytes"
	"context"
	"database/sql"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"google.golang.org/protobuf/proto"
	pb "pax-connect/daemon/gen/proto/paxv1"
	_ "pax-connect/daemon/internal/sqlitedriver"
)

func (s *Server) openDirectAIUsageDB(ctx context.Context) (*sql.DB, bool) {
	if !s.directSQLiteAllowed() {
		return nil, false
	}
	dbPath := s.resolveAIUsageDBPath()
	if dbPath == "" {
		return nil, false
	}
	if _, err := os.Stat(dbPath); err != nil {
		return nil, false
	}

	q := url.Values{}
	q.Set("mode", "ro")
	q.Add("_pragma", "query_only(1)")
	q.Add("_pragma", "busy_timeout(500)")
	q.Add("_pragma", "cache_size(-2048)")
	q.Add("_pragma", "temp_store(MEMORY)")
	q.Add("_pragma", "mmap_size(67108864)")
	dsn := (&url.URL{Scheme: "file", Path: dbPath, RawQuery: q.Encode()}).String()

	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, false
	}
	db.SetMaxOpenConns(1)

	var version int
	if err := db.QueryRowContext(ctx, "PRAGMA user_version").Scan(&version); err != nil || version != aiUsageExpectedSchemaVersion {
		_ = db.Close()
		return nil, false
	}
	return db, true
}

func (s *Server) resolveAIUsageDataDir() string {
	if s.options.DataDir != "" {
		return s.options.DataDir
	}
	if envDir := os.Getenv("PAX_DATA_DIR"); envDir != "" {
		return envDir
	}
	home, err := os.UserHomeDir()
	if err != nil || home == "" {
		return ""
	}
	return filepath.Join(home, "Library", "Application Support", "Pax Connect")
}

func (s *Server) resolveAIHelperBinary() string {
	if env := strings.TrimSpace(os.Getenv("PAX_AI_HELPER_BIN")); env != "" {
		if _, err := os.Stat(env); err == nil {
			return env
		}
	}
	if s.options.AppBundle != "" {
		cand := filepath.Join(s.options.AppBundle, "Contents", "MacOS", "pax-ai-helper")
		if _, err := os.Stat(cand); err == nil {
			return cand
		}
	}
	if exe, err := os.Executable(); err == nil {
		if resolved, rerr := filepath.EvalSymlinks(exe); rerr == nil {
			exe = resolved
		}
		cand := filepath.Join(filepath.Dir(exe), "pax-ai-helper")
		if _, err := os.Stat(cand); err == nil {
			return cand
		}
	}
	return ""
}

// tryHelperAIAnalysis runs short-lived pax-ai-helper --query-ai-analysis for context/limits
// analysis, decoupled from pax-engine. Returns (nil, false) if helper binary is unavailable.
func (s *Server) tryHelperAIAnalysis(ctx context.Context, fromMs, toMs int64, analysis string) (map[string]any, bool) {
	helper := s.resolveAIHelperBinary()
	if helper == "" {
		return nil, false
	}
	payload, err := proto.Marshal(&pb.AIUsageAnalysisQuery{
		FromMs:     fromMs,
		ToMs:       toMs,
		LimitsOnly: analysis == "limits",
	})
	if err != nil {
		return nil, false
	}
	args := []string{"--query-ai-analysis"}
	if dir := s.resolveAIUsageDataDir(); dir != "" {
		args = append(args, "--data-dir", dir)
	}
	cmd := exec.CommandContext(ctx, helper, args...)
	cmd.Stdin = bytes.NewReader(payload)
	var stdout bytes.Buffer
	cmd.Stdout = &stdout
	if err := cmd.Run(); err != nil {
		return nil, false
	}
	resp := &pb.AIUsageAnalysis{}
	if err := proto.Unmarshal(stdout.Bytes(), resp); err != nil {
		return nil, false
	}
	if analysis == "context" {
		resp.Rows, resp.Requests, resp.Limits = nil, nil, nil
	} else {
		resp.ContextUsage, resp.Rows, resp.Requests = nil, nil, nil
	}
	p, err := projection(resp)
	if err != nil {
		return nil, false
	}
	redactAITitles(p, false)
	return p, true
}

// tryDirectAISessions serves pax_ai_sessions (mode="sessions" or "logs") directly from
// local ai_usage.db (read-only WAL + mmap) without dialing pax-engine.
func (s *Server) tryDirectAISessions(ctx context.Context, args map[string]any) (map[string]any, bool) {
	mode := stringArg(args, "mode", "sessions")
	if mode != "sessions" && mode != "logs" {
		return nil, false
	}
	limit := intArg(args, "limit", 20, 1, 50)
	defaultSpan := 7 * 24 * time.Hour
	if mode == "logs" {
		defaultSpan = 24 * time.Hour
	}
	from, until, err := parseTimeRange(args, defaultSpan, 93*24*time.Hour)
	if err != nil {
		return nil, false
	}

	db, ok := s.openDirectAIUsageDB(ctx)
	if !ok {
		return nil, false
	}
	defer func() { _ = db.Close() }()

	if mode == "logs" {
		resp, err := readDirectAILogs(ctx, db, from.UnixMilli(), until.UnixMilli(),
			stringArg(args, "cli", ""), stringArg(args, "model_id", ""), stringArg(args, "search", ""), limit)
		if err != nil {
			return nil, false
		}
		out, err := projection(resp)
		if err != nil {
			return nil, false
		}
		redactAITitles(out, false)
		if reqs, ok := out["requests"].([]any); ok {
			trimmed, truncated := trimSliceToBudget(reqs, limit, arrayByteBudget)
			out["requests"] = trimmed
			out["truncated"] = truncated
		}
		return out, true
	}

	resp, err := readDirectAISessionCatalog(ctx, db, from.UnixMilli(), until.UnixMilli(),
		stringArg(args, "cli", ""), stringArg(args, "search", ""), limit)
	if err != nil {
		return nil, false
	}
	out, err := projection(resp)
	if err != nil {
		return nil, false
	}
	delete(out, "nextPageToken")
	redactAITitles(out, true)
	if items, ok := out["items"].([]any); ok {
		trimmed, truncated := trimSliceToBudget(items, limit, arrayByteBudget)
		out["items"] = trimmed
		out["truncated"] = truncated
	}
	return out, true
}

type directSessionKey struct {
	cli     string
	session string
}

type directCatalogRow struct {
	key          directSessionKey
	title        string
	titleSource  string
	titleStatus  string
	lastActivity int64
	isChild      bool
	projectName  string
}

func readDirectAISessionCatalog(ctx context.Context, db *sql.DB, fromMs, toMs int64, cliFilter, search string, limit int) (*pb.AISessionCatalogPage, error) {
	state, err := readDirectAIMeta(ctx, db)
	if err != nil {
		return nil, err
	}

	catalog := map[directSessionKey]directCatalogRow{}
	rows, err := db.QueryContext(ctx, `SELECT cli,session,title,title_source,title_status,last_activity,is_child,project_name FROM session_catalog`)
	if err != nil {
		return nil, err
	}
	for rows.Next() {
		var r directCatalogRow
		var isChild int64
		if err := rows.Scan(&r.key.cli, &r.key.session, &r.title, &r.titleSource, &r.titleStatus, &r.lastActivity, &isChild, &r.projectName); err != nil {
			_ = rows.Close()
			return nil, err
		}
		r.isChild = isChild != 0
		catalog[r.key] = r
	}
	if err := rows.Err(); err != nil {
		_ = rows.Close()
		return nil, err
	}
	_ = rows.Close()

	parentOf := map[directSessionKey]directSessionKey{}
	if agentRows, err := db.QueryContext(ctx, `SELECT cli,session,agent,parent FROM session_agents`); err == nil {
		for agentRows.Next() {
			var c, ownerSess, agentID, parentID string
			if agentRows.Scan(&c, &ownerSess, &agentID, &parentID) == nil {
				target := parentID
				if target == "" {
					target = ownerSess
				}
				if agentID != "" && target != "" && agentID != target {
					parentOf[directSessionKey{cli: c, session: agentID}] = directSessionKey{cli: c, session: target}
				}
			}
		}
		_ = agentRows.Close()
	}

	scopes := func(k directSessionKey) []directSessionKey {
		res := []directSessionKey{k}
		seen := map[directSessionKey]bool{k: true}
		cur := k
		for {
			parent, ok := parentOf[cur]
			if !ok || seen[parent] {
				break
			}
			seen[parent] = true
			res = append(res, parent)
			cur = parent
		}
		return res
	}

	included := map[directSessionKey]bool{}
	for k, r := range catalog {
		if toMs == 0 || (r.lastActivity >= fromMs && r.lastActivity < toMs) {
			included[k] = true
		}
	}
	if toMs > fromMs {
		if reqRows, err := db.QueryContext(ctx, `SELECT DISTINCT cli,session FROM requests WHERE at>=? AND at<?`, fromMs, toMs); err == nil {
			for reqRows.Next() {
				var k directSessionKey
				if reqRows.Scan(&k.cli, &k.session) == nil {
					for _, sc := range scopes(k) {
						included[sc] = true
					}
				}
			}
			_ = reqRows.Close()
		}
	}

	maxActivity := map[directSessionKey]int64{}
	for k, r := range catalog {
		for _, sc := range scopes(k) {
			if r.lastActivity > maxActivity[sc] {
				maxActivity[sc] = r.lastActivity
			}
		}
	}

	type rankedEntry struct {
		entry    *pb.AISessionCatalogEntry
		activity int64
	}
	counts := map[string]int64{}
	var filtered []rankedEntry
	lowerText := strings.ToLower(strings.TrimSpace(search))
	for k, r := range catalog {
		linked := len(scopes(k)) > 1
		if !included[k] || linked {
			continue
		}
		counts[k.cli]++
		if cliFilter != "" && k.cli != cliFilter {
			continue
		}
		if lowerText != "" && !strings.Contains(strings.ToLower(r.title), lowerText) && !strings.Contains(strings.ToLower(k.session), lowerText) {
			continue
		}
		act := max(r.lastActivity, maxActivity[k])
		filtered = append(filtered, rankedEntry{
			activity: act,
			entry: &pb.AISessionCatalogEntry{
				Key:            &pb.AIUsageSessionKey{Cli: k.cli, SessionId: k.session},
				Title:          r.title,
				TitleSource:    r.titleSource,
				TitleStatus:    r.titleStatus,
				LastActivityMs: act,
				UnlinkedChild:  r.isChild && !linked,
				ProjectName:    r.projectName,
			},
		})
	}
	sort.Slice(filtered, func(i, j int) bool {
		if filtered[i].activity != filtered[j].activity {
			return filtered[i].activity > filtered[j].activity
		}
		if filtered[i].entry.Key.Cli != filtered[j].entry.Key.Cli {
			return filtered[i].entry.Key.Cli < filtered[j].entry.Key.Cli
		}
		return filtered[i].entry.Key.SessionId < filtered[j].entry.Key.SessionId
	})

	total := int64(len(filtered))
	if limit > 0 && len(filtered) > limit {
		filtered = filtered[:limit]
	}
	out := &pb.AISessionCatalogPage{
		Revision:      state.CatalogRevision,
		UsageRevision: state.Revision,
		Ready:         state.CatalogReady,
		Total:         total,
		Items:         make([]*pb.AISessionCatalogEntry, 0, len(filtered)),
	}
	for _, r := range filtered {
		out.Items = append(out.Items, r.entry)
	}
	sourceErrors := map[string]string{}
	if errRows, err := db.QueryContext(ctx, `SELECT cli,error FROM session_catalog_status WHERE error<>''`); err == nil {
		for errRows.Next() {
			var cli, code string
			if errRows.Scan(&cli, &code) == nil {
				sourceErrors[cli] = code
			}
		}
		_ = errRows.Close()
	}
	for _, cli := range []string{"claude", "codex", "dsh"} {
		out.Counts = append(out.Counts, &pb.AISessionCatalogCount{Cli: cli, Count: counts[cli]})
		if code := sourceErrors[cli]; code != "" {
			out.Sources = append(out.Sources, &pb.AISessionCatalogSource{Cli: cli, ErrorCode: code})
		}
	}
	return out, nil
}

func readDirectAILogs(ctx context.Context, db *sql.DB, fromMs, toMs int64, cliFilter, modelFilter, search string, limit int) (*pb.AIUsageLogs, error) {
	state, err := readDirectAIMeta(ctx, db)
	if err != nil {
		return nil, err
	}
	where := []string{"at>=?", "at<?"}
	args := []any{fromMs, toMs}
	if cliFilter != "" {
		where = append(where, "cli=?")
		args = append(args, cliFilter)
	}
	if modelFilter != "" {
		where = append(where, "model=?")
		args = append(args, modelFilter)
	}
	if q := strings.ToLower(strings.TrimSpace(search)); q != "" {
		pat := "%" + q + "%"
		where = append(where, "(lower(model) LIKE ? OR lower(profile_name) LIKE ? OR lower(cli) LIKE ? OR lower(error) LIKE ?)")
		args = append(args, pat, pat, pat, pat)
	}
	clause := strings.Join(where, " AND ")

	var allCount, okCount, failCount int64
	if err := db.QueryRowContext(ctx, `SELECT COUNT(*),
		COALESCE(SUM(CASE WHEN succeeded<>0 THEN 1 ELSE 0 END),0),
		COALESCE(SUM(CASE WHEN succeeded=0 THEN 1 ELSE 0 END),0)
		FROM requests WHERE `+clause, args...).Scan(&allCount, &okCount, &failCount); err != nil {
		return nil, err
	}

	var input, read, write, output, cost, c0, c1, c2, c3 int64
	if err := db.QueryRowContext(ctx, `SELECT
		COALESCE(SUM(input),0),COALESCE(SUM(read),0),COALESCE(SUM(write),0),COALESCE(SUM(output),0),
		COALESCE(SUM(cost),0),COALESCE(SUM(c0),0),COALESCE(SUM(c1),0),COALESCE(SUM(c2),0),COALESCE(SUM(c3),0)
		FROM requests WHERE `+clause, args...).Scan(&input, &read, &write, &output, &cost, &c0, &c1, &c2, &c3); err != nil {
		return nil, err
	}

	pageArgs := append(append([]any{}, args...), limit)
	rows, err := db.QueryContext(ctx, `SELECT
		cli,request_key,at,profile_id,profile_name,model,streaming,succeeded,error,
		input,read,write,output,input_price,output_price,multiplier,tps,elapsed,cost,c0,c1,c2,c3
		FROM requests WHERE `+clause+` ORDER BY at DESC, request_key DESC LIMIT ?`, pageArgs...)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()

	var reqs []*pb.AIUsageRequest
	for rows.Next() {
		var cliCode, reqKey, pid, pname, model, errStr string
		var atMs, streaming, succeeded, inTok, rdTok, wrTok, outTok, reqCost, rc0, rc1, rc2, rc3 int64
		var mult float64
		var inPrice, outPrice, tps, elapsed sql.NullFloat64
		if err := rows.Scan(&cliCode, &reqKey, &atMs, &pid, &pname, &model, &streaming, &succeeded, &errStr,
			&inTok, &rdTok, &wrTok, &outTok, &inPrice, &outPrice, &mult, &tps, &elapsed, &reqCost, &rc0, &rc1, &rc2, &rc3); err != nil {
			return nil, err
		}
		item := &pb.AIUsageRequest{
			Id:           cliCode + ":" + reqKey,
			AtMs:         atMs,
			Cli:          cliCode,
			ProfileId:    pid,
			ProfileName:  pname,
			ModelId:      model,
			Succeeded:   succeeded != 0,
			Streaming:   streaming != 0,
			ErrorCode:   errStr,
			Input:        inTok,
			Read:         rdTok,
			Write:        wrTok,
			Output:       outTok,
			Multiplier:   mult,
			CostMicro:    reqCost,
			CostsMicro:   []int64{rc0, rc1, rc2, rc3},
		}
		if inPrice.Valid {
			v := inPrice.Float64
			item.InputPrice = &v
		}
		if outPrice.Valid {
			v := outPrice.Float64
			item.OutputPrice = &v
		}
		if tps.Valid {
			v := tps.Float64
			item.Tps = &v
		}
		if elapsed.Valid {
			v := elapsed.Float64
			item.Elapsed = &v
		}
		reqs = append(reqs, item)
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}

	return &pb.AIUsageLogs{
		All:     allCount,
		Success: okCount,
		Failed:  failCount,
		Totals: &pb.AIUsageTotals{
			Count:      allCount,
			Success:    okCount,
			Input:      input,
			Read:       read,
			Write:      write,
			Output:     output,
			CostMicro:  cost,
			CostsMicro: []int64{c0, c1, c2, c3},
		},
		Requests: reqs,
		State:    state,
	}, nil
}
