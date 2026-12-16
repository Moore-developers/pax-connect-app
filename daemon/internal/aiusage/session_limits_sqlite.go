package aiusage

import (
	"context"
	"database/sql"
	"encoding/json"
	"sort"
	"strings"
	"sync"
	"time"
	"unsafe"
)

const limitBaselinesDDL = `CREATE TABLE IF NOT EXISTS limit_baselines_cache(
	id INTEGER PRIMARY KEY CHECK(id=1),
	revision INTEGER NOT NULL,
	generation INTEGER NOT NULL,
	retained_day INTEGER NOT NULL,
	payload BLOB NOT NULL
);`

// limitBaselinesCache holds ONLY the ~2 KB per-model baseline map in RAM and
// persists it in ai_usage.db (limit_baselines_cache) so cold-start queries
// never scan all 93 days of requests or allocate the 55 MB limitsSnapshot.
type limitBaselinesCache struct {
	mu          sync.Mutex
	dataVersion int64
	revision    uint64
	generation  uint64
	retainedDay int64
	lines       map[string]*ModelLimit
}

func newLimitBaselinesCache() *limitBaselinesCache {
	return &limitBaselinesCache{}
}

func (c *limitBaselinesCache) get(
	ctx context.Context,
	tx *sql.Tx,
	w *sql.DB,
	retainedFrom int64,
	dv int64,
	rev, gen uint64,
) (map[string]*ModelLimit, error) {
	retainedDay := limitDayStart(retainedFrom, time.Local).UnixMilli()
	c.mu.Lock()
	if c.lines != nil && c.dataVersion == dv && c.revision == rev && c.generation == gen && c.retainedDay == retainedDay {
		lines := c.lines
		c.mu.Unlock()
		return lines, nil
	}
	c.mu.Unlock()

	// Try persisted SQLite baseline cache first (< 0.2ms, zero full-table scan on cold start).
	if cached, ok := readPersistedBaselines(ctx, tx, rev, gen, retainedDay); ok {
		c.mu.Lock()
		c.dataVersion, c.revision, c.generation, c.retainedDay = dv, rev, gen, retainedDay
		c.lines = cached
		c.mu.Unlock()
		return cached, nil
	}

	// Compute baselines via streaming SQL scan (no []limitFact slice, no join maps).
	lines, err := computeLimitBaselinesStreaming(ctx, tx, retainedFrom)
	if err != nil {
		return nil, err
	}
	c.mu.Lock()
	c.dataVersion, c.revision, c.generation, c.retainedDay = dv, rev, gen, retainedDay
	c.lines = lines
	c.mu.Unlock()

	if w != nil {
		go persistBaselinesBestEffort(w, rev, gen, retainedDay, lines)
	}
	return lines, nil
}

func readPersistedBaselines(ctx context.Context, tx *sql.Tx, rev, gen uint64, retainedDay int64) (map[string]*ModelLimit, bool) {
	var raw []byte
	err := tx.QueryRowContext(ctx,
		`SELECT payload FROM limit_baselines_cache WHERE id=1 AND revision=? AND generation=? AND retained_day=?`,
		rev, gen, retainedDay,
	).Scan(&raw)
	if err != nil || len(raw) == 0 {
		return nil, false
	}
	var out map[string]*ModelLimit
	if json.Unmarshal(raw, &out) != nil || out == nil {
		return nil, false
	}
	return out, true
}

func persistBaselinesBestEffort(w *sql.DB, rev, gen uint64, retainedDay int64, lines map[string]*ModelLimit) {
	payload, err := json.Marshal(lines)
	if err != nil || len(payload) == 0 {
		return
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	_, _ = w.ExecContext(ctx, limitBaselinesDDL)
	_, _ = w.ExecContext(ctx,
		`INSERT OR REPLACE INTO limit_baselines_cache(id,revision,generation,retained_day,payload) VALUES(1,?,?,?,?)`,
		rev, gen, retainedDay, payload,
	)
}

func computeLimitBaselinesStreaming(ctx context.Context, tx *sql.Tx, retainedFrom int64) (map[string]*ModelLimit, error) {
	rows, err := tx.QueryContext(ctx,
		`SELECT model,at,input,read,c0,c1,c2,details FROM requests WHERE at>=?`,
		retainedFrom,
	)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()

	type total struct {
		count     int64
		money     float64
		readCosts []float64
		model     string
	}
	totals := map[string]total{}
	modelsSeen := map[string]struct{}{}
	var d rawLimitDetails
	for rows.Next() {
		var model, detailsRaw string
		var at, input, read, c0, c1, c2 int64
		if err = rows.Scan(&model, &at, &input, &read, &c0, &c1, &c2, &detailsRaw); err != nil {
			return nil, err
		}
		modelsSeen[model] = struct{}{}
		if model == "unknown" {
			continue
		}
		limit := int64(150000)
		if model == "claude-haiku-5-5" {
			limit = 100000
		}
		if input > limit {
			continue
		}
		if detailsRaw == "" || detailsRaw == "{}" {
			continue
		}
		d = rawLimitDetails{}
		rawBytes := unsafe.Slice(unsafe.StringData(detailsRaw), len(detailsRaw))
		if json.Unmarshal(rawBytes, &d) != nil || len(d.Prices[0]) == 0 || string(d.Prices[0]) == "null" {
			continue
		}
		key := limitBaselineKey(model, at)
		v := totals[key]
		v.count++
		v.money += float64(c0+c1+c2) / 1e6
		if read > 0 && c1 > 0 {
			v.readCosts = append(v.readCosts, float64(c1)/1e6)
		}
		v.model = model
		totals[key] = v
	}
	if err = rows.Err(); err != nil {
		return nil, err
	}
	lines := make(map[string]*ModelLimit, len(totals)+len(modelsSeen))
	for model := range modelsSeen {
		if line := modelLimit(model); line != nil {
			lines[model] = line
		}
	}
	for key, v := range totals {
		if line := modelLimit(v.model); line != nil {
			if v.count >= 50 {
				mean := v.money / float64(v.count)
				line.Baseline = &mean
			}
			if len(v.readCosts) >= 10 {
				if trimmed, ok := trimmedMean(v.readCosts); ok && trimmed > 0 {
					line.ReadBaseline = &trimmed
				}
			}
			lines[key] = line
		}
	}
	return lines, nil
}

// sqliteLimitSource executes window-scoped and session-scoped indexed SQL
// queries directly against ai_usage.db without retaining all historical facts
// in Go RAM.
type sqliteLimitSource struct {
	ctx   context.Context
	tx    *sql.Tx
	graph agentGraph
}

func (s *sqliteLimitSource) factGraph() agentGraph { return s.graph }

func (s *sqliteLimitSource) activeAgents(from, to int64) map[agentKey]bool {
	out := map[agentKey]bool{}
	rows, err := s.tx.QueryContext(s.ctx,
		`SELECT cli,session,agent FROM session_agent_days WHERE (first_at>=? AND first_at<?) OR (last_at>=? AND last_at<?)`,
		from, to, from, to,
	)
	if err != nil {
		return out
	}
	defer func() { _ = rows.Close() }()
	for rows.Next() {
		var k agentKey
		if rows.Scan(&k.CLI, &k.Session, &k.ID) == nil {
			out[k] = true
		}
	}
	return out
}

func (s *sqliteLimitSource) sliceFacts(from, to int64, lines map[string]*ModelLimit, capRows int) ([]limitFact, bool) {
	if to <= from || capRows <= 0 {
		return nil, false
	}
	const q = `SELECT r.cli,r.session,r.request_key,r.model,r.at,r.input,r.read,r.write,r.c0,r.c1,r.c2,r.c3,r.details,
		COALESCE(ar.turn,''),
		CASE WHEN atn.compressed IS NOT NULL AND atn.compressed<>0 THEN 1 ELSE 0 END,
		COALESCE(sar.agent,'')
		FROM requests r
		LEFT JOIN analysis_requests ar ON ar.cli=r.cli AND ar.request_key=r.request_key
		LEFT JOIN analysis_turns atn ON atn.cli=ar.cli AND atn.session=ar.session AND atn.turn=ar.turn
		LEFT JOIN session_agent_requests sar ON sar.cli=r.cli AND sar.request_key=r.request_key AND sar.session=r.session
		WHERE r.at>=? AND r.at<?
		ORDER BY r.at
		LIMIT ?`
	rows, err := s.tx.QueryContext(s.ctx, q, from, to, capRows+1)
	if err != nil {
		return nil, false
	}
	defer func() { _ = rows.Close() }()
	return scanJoinedLimitFacts(rows, s.graph, lines, capRows)
}

func (s *sqliteLimitSource) sliceSessionFacts(selected SessionKey, from, to int64, lines map[string]*ModelLimit, capRows int) ([]limitFact, bool) {
	if to <= from || capRows <= 0 {
		return nil, false
	}
	keys := s.graph.descendants(selected)
	if len(keys) == 0 {
		return nil, false
	}
	var all []limitFact
	partial := false
	for _, k := range keys {
		const q = `SELECT r.cli,r.session,r.request_key,r.model,r.at,r.input,r.read,r.write,r.c0,r.c1,r.c2,r.c3,r.details,
			COALESCE(ar.turn,''),
			CASE WHEN atn.compressed IS NOT NULL AND atn.compressed<>0 THEN 1 ELSE 0 END,
			COALESCE(sar.agent,'')
			FROM requests r
			LEFT JOIN analysis_requests ar ON ar.cli=r.cli AND ar.request_key=r.request_key
			LEFT JOIN analysis_turns atn ON atn.cli=ar.cli AND atn.session=ar.session AND atn.turn=ar.turn
			LEFT JOIN session_agent_requests sar ON sar.cli=r.cli AND sar.request_key=r.request_key AND sar.session=r.session
			WHERE r.cli=? AND r.session=? AND r.at>=? AND r.at<?
			ORDER BY r.at
			LIMIT ?`
		rows, err := s.tx.QueryContext(s.ctx, q, k.CLI, k.Session, from, to, capRows+1)
		if err != nil {
			return nil, false
		}
		chunk, p := scanJoinedLimitFacts(rows, s.graph, lines, capRows)
		_ = rows.Close()
		partial = partial || p
		all = append(all, chunk...)
	}
	if len(keys) > 1 && len(all) > 1 {
		sort.SliceStable(all, func(i, j int) bool { return all[i].row.At < all[j].row.At })
	}
	if len(all) > capRows {
		all = all[:capRows]
		partial = true
	}
	return all, partial
}

func (s *sqliteLimitSource) trendFacts(selected SessionKey, retainedFrom int64, lines map[string]*ModelLimit, capRows int) ([]limitFact, bool) {
	if capRows <= 0 {
		return nil, false
	}
	const q = `SELECT r.cli,r.session,r.request_key,r.model,r.at,r.input,r.read,r.write,r.c0,r.c1,r.c2,r.c3,r.details,
		COALESCE(ar.turn,''),
		CASE WHEN atn.compressed IS NOT NULL AND atn.compressed<>0 THEN 1 ELSE 0 END,
		COALESCE(sar.agent,'')
		FROM requests r
		LEFT JOIN analysis_requests ar ON ar.cli=r.cli AND ar.request_key=r.request_key
		LEFT JOIN analysis_turns atn ON atn.cli=ar.cli AND atn.session=ar.session AND atn.turn=ar.turn
		LEFT JOIN session_agent_requests sar ON sar.cli=r.cli AND sar.request_key=r.request_key AND sar.session=r.session
		WHERE r.cli=? AND r.session=? AND r.at>=?
		ORDER BY r.at`
	rows, err := s.tx.QueryContext(s.ctx, q, selected.CLI, selected.Session, retainedFrom)
	if err != nil {
		return nil, false
	}
	defer func() { _ = rows.Close() }()

	prefix := selected.CLI + ":" + selected.Session + ":"
	var out []limitFact
	partial := false
	var d rawLimitDetails
	for rows.Next() {
		f, ok := scanOneJoinedLimitFact(rows, s.graph, lines, &d)
		if !ok {
			continue
		}
		if f.agent != "" && strings.HasPrefix(f.agent, prefix) {
			continue
		}
		if len(out) == capRows {
			partial = true
			break
		}
		out = append(out, f)
	}
	return out, partial
}

func scanJoinedLimitFacts(rows *sql.Rows, g agentGraph, lines map[string]*ModelLimit, capRows int) ([]limitFact, bool) {
	var out []limitFact
	partial := false
	var d rawLimitDetails
	for rows.Next() {
		if len(out) == capRows {
			partial = true
			break
		}
		if f, ok := scanOneJoinedLimitFact(rows, g, lines, &d); ok {
			out = append(out, f)
		}
	}
	return out, partial
}

func scanOneJoinedLimitFact(rows *sql.Rows, g agentGraph, lines map[string]*ModelLimit, d *rawLimitDetails) (limitFact, bool) {
	var f limitFact
	var detailsRaw, turn, agent string
	var compressed int
	r := &f.row
	if err := rows.Scan(
		&r.CLI, &r.Session, &r.RequestID, &r.Model, &r.At,
		&r.Input, &r.Read, &r.Write,
		&r.Costs[0], &r.Costs[1], &r.Costs[2], &r.Costs[3],
		&detailsRaw, &turn, &compressed, &agent,
	); err != nil {
		return f, false
	}
	if detailsRaw != "" && detailsRaw != "{}" {
		*d = rawLimitDetails{}
		rawBytes := unsafe.Slice(unsafe.StringData(detailsRaw), len(detailsRaw))
		if json.Unmarshal(rawBytes, d) == nil {
			r.Effort = d.ReasoningEffort
			r.BilledCosts[0], r.BilledCosts[1], r.BilledCosts[2] = d.Billed[0], d.Billed[1], d.Billed[2]
			if len(d.Prices[0]) > 0 && string(d.Prices[0]) != "null" && r.Model != "unknown" {
				r.PricedRequests = 1
			}
			if d.ServiceSource == "official_account" || d.ServiceSource == "unknown" {
				r.UnconfirmedChannel = 1
			}
			f.nativeContextLimit = d.NativeContextLimit
		}
	}
	if turn != "" {
		r.Turn = turn
		r.KnownTurnRequests = 1
		if compressed != 0 {
			r.Compressed = true
		}
	}
	f.agent = agent
	r.Count = 1
	r.MaxInput = r.Input

	source := SessionKey{r.CLI, r.Session}
	f.root = g.root(source)
	r.SessionTitle = g.Catalog[source].Title
	if f.agent != "" {
		f.agentTitle = g.Names[agentKey{r.CLI, r.Session, f.agent}]
		if f.agentTitle == "" {
			f.agentTitle = f.agent
		}
		f.agent = r.CLI + ":" + r.Session + ":" + f.agent
	} else if f.root != source {
		f.agent = r.CLI + ":" + r.Session
		f.agentTitle = g.Names[agentKey{r.CLI, r.Session, ""}]
		if f.agentTitle == "" {
			f.agentTitle = r.SessionTitle
		}
		if f.agentTitle == "" {
			f.agentTitle = r.Session
		}
	}
	bindFactLine(&f, lines)
	return f, true
}

type rawLimitDetails struct {
	ServiceSource      string             `json:"ServiceSource"`
	Prices             [1]json.RawMessage `json:"Prices"`
	Billed             [3]int64           `json:"Billed"`
	ReasoningEffort    string             `json:"ReasoningEffort"`
	NativeContextLimit *int64             `json:"NativeContextLimit"`
}

func bindFactLine(f *limitFact, lines map[string]*ModelLimit) {
	key := f.row.Model
	if strings.HasPrefix(key, "deepseek") {
		key = limitBaselineKey(key, f.row.At)
	}
	if line, ok := lines[key]; ok {
		f.lines = line
	} else if line, ok := lines[f.row.Model]; ok {
		f.lines = line
	} else {
		f.lines = modelLimit(f.row.Model)
	}
}
