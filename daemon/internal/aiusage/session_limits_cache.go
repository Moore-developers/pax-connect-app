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

const limitsCacheFloorMargin = 7 * 24 * time.Hour

type cachedAgentDay struct {
	Key           agentKey
	FirstAt, Last int64
}

type allLimitsCacheKey struct {
	from, to           int64
	startIdx, endIdx   int
	retainedDay        int64
	observedDay        int64
	retainedBeforeFrom bool
	baselineStart      int
}

type allLimitsCacheEntry struct {
	key     allLimitsCacheKey
	limits  *SessionLimits
	partial bool
}

type limitsSnapshot struct {
	dataVersion     int64
	revision        uint64
	generation      uint64
	catalogRevision uint64
	catalogReady    bool
	floor           int64
	graph           agentGraph
	agentDays       []cachedAgentDay
	facts           []limitFact
	bySession       map[SessionKey][]int

	baselineMu    sync.Mutex
	baselineStart int
	baselines     map[string]*ModelLimit

	allMu    sync.Mutex
	allCache []allLimitsCacheEntry
}

type limitsCache struct {
	mu         sync.Mutex
	probe      *sql.Conn
	snap       *limitsSnapshot
	dirtyFull  bool
	minDirtyAt int64
	lastAccess time.Time
	idleTimer  *time.Timer
	closed     bool
}

func newLimitsCache() *limitsCache {
	return &limitsCache{dirtyFull: true}
}

func (c *limitsCache) close() {
	if c == nil {
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	c.closed = true
	if c.idleTimer != nil {
		c.idleTimer.Stop()
		c.idleTimer = nil
	}
	if c.probe != nil {
		_ = c.probe.Close()
		c.probe = nil
	}
	c.snap = nil
}

func (c *limitsCache) invalidateFull() {
	if c == nil {
		return
	}
	c.mu.Lock()
	c.dirtyFull = true
	c.minDirtyAt = 0
	c.mu.Unlock()
}

func (c *limitsCache) noteCommit(minAt int64, full bool) {
	if c == nil {
		return
	}
	c.mu.Lock()
	if full || minAt <= 0 {
		c.dirtyFull = true
		c.minDirtyAt = 0
	} else if !c.dirtyFull && (c.minDirtyAt == 0 || minAt < c.minDirtyAt) {
		c.minDirtyAt = minAt
	}
	c.mu.Unlock()
}

func (c *limitsCache) get(ctx context.Context, db *sql.DB, retainedFrom int64) (*limitsSnapshot, error) {
	c.mu.Lock()
	defer c.mu.Unlock()

	if c.probe == nil {
		conn, err := db.Conn(ctx)
		if err != nil {
			return nil, err
		}
		c.probe = conn
	}

	var dv int64
	if err := c.probe.QueryRowContext(ctx, "PRAGMA data_version").Scan(&dv); err != nil {
		_ = c.probe.Close()
		c.probe = nil
		return nil, err
	}
	var rev, gen, catRev uint64
	var catReady bool
	if err := c.probe.QueryRowContext(ctx, `SELECT (SELECT value FROM meta WHERE key='revision'),(SELECT value FROM meta WHERE key='generation'),(SELECT value FROM meta WHERE key='catalog_revision'),(SELECT value FROM meta WHERE key='catalog_ready')`).Scan(&rev, &gen, &catRev, &catReady); err != nil {
		return nil, err
	}

	if s := c.snap; s != nil && s.dataVersion == dv && s.revision == rev && s.generation == gen && s.catalogRevision == catRev && s.catalogReady == catReady && s.floor <= retainedFrom {
		c.touchLocked()
		return s, nil
	}

	tx, err := c.probe.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return nil, err
	}
	defer func() { _ = tx.Rollback() }()

	if err = tx.QueryRowContext(ctx, "PRAGMA data_version").Scan(&dv); err != nil {
		return nil, err
	}
	if err = tx.QueryRowContext(ctx, `SELECT (SELECT value FROM meta WHERE key='revision'),(SELECT value FROM meta WHERE key='generation'),(SELECT value FROM meta WHERE key='catalog_revision'),(SELECT value FROM meta WHERE key='catalog_ready')`).Scan(&rev, &gen, &catRev, &catReady); err != nil {
		return nil, err
	}

	if s := c.snap; s != nil && !c.dirtyFull && c.minDirtyAt > 0 &&
		s.generation == gen && s.catalogRevision == catRev && s.catalogReady == catReady &&
		rev > s.revision && s.floor <= retainedFrom && c.minDirtyAt >= s.floor {
		next, err := patchLimitsSnapshot(ctx, tx, s, c.minDirtyAt, dv, rev)
		if err == nil {
			c.snap = next
			c.dirtyFull = false
			c.minDirtyAt = 0
			c.touchLocked()
			return next, nil
		}
	}

	floor := retainedFrom - limitsCacheFloorMargin.Milliseconds()
	if floor < 0 {
		floor = 0
	}
	next, err := loadLimitsSnapshot(ctx, tx, floor, dv, rev, gen, catRev, catReady)
	if err != nil {
		return nil, err
	}
	c.snap = next
	c.dirtyFull = false
	c.minDirtyAt = 0
	c.touchLocked()
	return next, nil
}

type rawLimitDetails struct {
	ServiceSource      string             `json:"ServiceSource"`
	Prices             [1]json.RawMessage `json:"Prices"`
	Billed             [3]int64           `json:"Billed"`
	ReasoningEffort    string             `json:"ReasoningEffort"`
	NativeContextLimit *int64             `json:"NativeContextLimit"`
}

type reqKey struct{ cli, req string }
type turnLookupKey struct{ cli, session, turn string }
type agentReqVal struct{ session, agent string }

func loadLimitsSnapshot(ctx context.Context, tx *sql.Tx, floor, dv int64, rev, gen, catRev uint64, catReady bool) (*limitsSnapshot, error) {
	graph, err := readAgentGraph(ctx, tx)
	if err != nil {
		return nil, err
	}
	agentDays, err := readCachedAgentDays(ctx, tx)
	if err != nil {
		return nil, err
	}
	turnsByReq, compressedTurns, agentByReq, err := readLimitJoinMaps(ctx, tx)
	if err != nil {
		return nil, err
	}
	facts, err := scanLimitFacts(ctx, tx, floor, graph, turnsByReq, compressedTurns, agentByReq)
	if err != nil {
		return nil, err
	}
	bySession := indexFactsBySession(facts)
	return &limitsSnapshot{
		dataVersion:     dv,
		revision:        rev,
		generation:      gen,
		catalogRevision: catRev,
		catalogReady:    catReady,
		floor:           floor,
		graph:           graph,
		agentDays:       agentDays,
		facts:           facts,
		bySession:       bySession,
		baselineStart:   -1,
	}, nil
}

func patchLimitsSnapshot(ctx context.Context, tx *sql.Tx, prev *limitsSnapshot, fromAt, dv int64, rev uint64) (*limitsSnapshot, error) {
	turnsByReq, compressedTurns, agentByReq, err := readLimitJoinMaps(ctx, tx)
	if err != nil {
		return nil, err
	}
	tail, err := scanLimitFacts(ctx, tx, fromAt, prev.graph, turnsByReq, compressedTurns, agentByReq)
	if err != nil {
		return nil, err
	}
	cut := sort.Search(len(prev.facts), func(i int) bool { return prev.facts[i].row.At >= fromAt })
	facts := make([]limitFact, cut+len(tail))
	copy(facts[:cut], prev.facts[:cut])
	copy(facts[cut:], tail)
	var bySession map[SessionKey][]int
	if cut == len(prev.facts) && prev.bySession != nil {
		// Pure-append fast path: clone map header and only re-slice sessions touched by tail.
		bySession = make(map[SessionKey][]int, len(prev.bySession)+len(tail))
		for k, v := range prev.bySession {
			bySession[k] = v
		}
		cloned := make(map[SessionKey]bool, len(tail))
		for i, f := range tail {
			if f.row.Session == "" {
				continue
			}
			k := SessionKey{CLI: f.row.CLI, Session: f.row.Session}
			if !cloned[k] {
				old := bySession[k]
				cp := make([]int, len(old), len(old)+4)
				copy(cp, old)
				bySession[k] = cp
				cloned[k] = true
			}
			bySession[k] = append(bySession[k], cut+i)
		}
	} else {
		bySession = indexFactsBySession(facts)
	}
	return &limitsSnapshot{
		dataVersion:     dv,
		revision:        rev,
		generation:      prev.generation,
		catalogRevision: prev.catalogRevision,
		catalogReady:    prev.catalogReady,
		floor:           prev.floor,
		graph:           prev.graph,
		agentDays:       prev.agentDays,
		facts:           facts,
		bySession:       bySession,
		baselineStart:   -1,
	}, nil
}

func readCachedAgentDays(ctx context.Context, tx *sql.Tx) ([]cachedAgentDay, error) {
	rows, err := tx.QueryContext(ctx, `SELECT cli,session,agent,first_at,last_at FROM session_agent_days`)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()
	var out []cachedAgentDay
	for rows.Next() {
		var d cachedAgentDay
		if err = rows.Scan(&d.Key.CLI, &d.Key.Session, &d.Key.ID, &d.FirstAt, &d.Last); err != nil {
			return nil, err
		}
		out = append(out, d)
	}
	return out, rows.Err()
}

func readLimitJoinMaps(ctx context.Context, tx *sql.Tx) (map[reqKey]string, map[turnLookupKey]bool, map[reqKey]agentReqVal, error) {
	intern := map[string]string{}
	internStr := func(v string) string {
		if v == "" {
			return ""
		}
		if s, ok := intern[v]; ok {
			return s
		}
		intern[v] = v
		return v
	}

	turnsByReq := map[reqKey]string{}
	rows, err := tx.QueryContext(ctx, `SELECT cli,request_key,session,turn FROM analysis_requests`)
	if err != nil {
		return nil, nil, nil, err
	}
	turnSessionByReq := map[reqKey]string{}
	for rows.Next() {
		var cli, rk, sess, turn string
		if err = rows.Scan(&cli, &rk, &sess, &turn); err != nil {
			_ = rows.Close()
			return nil, nil, nil, err
		}
		cli = internStr(cli)
		sess = internStr(sess)
		turn = internStr(turn)
		k := reqKey{cli, rk}
		turnsByReq[k] = turn
		turnSessionByReq[k] = sess
	}
	if err = rows.Err(); err != nil {
		_ = rows.Close()
		return nil, nil, nil, err
	}
	_ = rows.Close()

	compressedTurns := map[turnLookupKey]bool{}
	rows, err = tx.QueryContext(ctx, `SELECT cli,session,turn FROM analysis_turns WHERE compressed<>0`)
	if err != nil {
		return nil, nil, nil, err
	}
	for rows.Next() {
		var k turnLookupKey
		if err = rows.Scan(&k.cli, &k.session, &k.turn); err != nil {
			_ = rows.Close()
			return nil, nil, nil, err
		}
		compressedTurns[k] = true
	}
	if err = rows.Err(); err != nil {
		_ = rows.Close()
		return nil, nil, nil, err
	}
	_ = rows.Close()

	// Filter compressedTurns by analysis_requests' own session via turnSessionByReq.
	// Encode turnSession into compressedByReq only when compressedTurns is non-empty.
	if len(compressedTurns) > 0 {
		for k, turn := range turnsByReq {
			sess := turnSessionByReq[k]
			if compressedTurns[turnLookupKey{k.cli, sess, turn}] {
				compressedTurns[turnLookupKey{k.cli, k.req, ""}] = true
			}
		}
	}

	agentByReq := map[reqKey]agentReqVal{}
	rows, err = tx.QueryContext(ctx, `SELECT cli,request_key,session,agent FROM session_agent_requests`)
	if err != nil {
		return nil, nil, nil, err
	}
	for rows.Next() {
		var cli, rk string
		var val agentReqVal
		if err = rows.Scan(&cli, &rk, &val.session, &val.agent); err != nil {
			_ = rows.Close()
			return nil, nil, nil, err
		}
		cli = internStr(cli)
		val.session = internStr(val.session)
		val.agent = internStr(val.agent)
		agentByReq[reqKey{cli, rk}] = val
	}
	if err = rows.Err(); err != nil {
		_ = rows.Close()
		return nil, nil, nil, err
	}
	_ = rows.Close()

	return turnsByReq, compressedTurns, agentByReq, nil
}

func scanLimitFacts(
	ctx context.Context,
	tx *sql.Tx,
	floor int64,
	g agentGraph,
	turnsByReq map[reqKey]string,
	compressedTurns map[turnLookupKey]bool,
	agentByReq map[reqKey]agentReqVal,
) ([]limitFact, error) {
	var expected int
	_ = tx.QueryRowContext(ctx, `SELECT COUNT(*) FROM requests WHERE at>=?`, floor).Scan(&expected)

	// Iterates requests_at index in r.at order without temp B-tree or SQLite json_extract.
	rows, err := tx.QueryContext(ctx, `SELECT cli,session,request_key,model,at,input,read,write,c0,c1,c2,c3,details FROM requests WHERE at>=? ORDER BY at`, floor)
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()

	intern := map[string]string{}
	internStr := func(v string) string {
		if v == "" {
			return ""
		}
		if s, ok := intern[v]; ok {
			return s
		}
		intern[v] = v
		return v
	}
	internLimit := map[int64]*int64{}
	internLimitPtr := func(p *int64) *int64 {
		if p == nil {
			return nil
		}
		v := *p
		if cached, ok := internLimit[v]; ok {
			return cached
		}
		n := v
		internLimit[v] = &n
		return &n
	}

	facts := make([]limitFact, 0, max(expected, 0))
	var d rawLimitDetails
	for rows.Next() {
		var f limitFact
		var detailsRaw string
		r := &f.row
		if err = rows.Scan(&r.CLI, &r.Session, &r.RequestID, &r.Model, &r.At, &r.Input, &r.Read, &r.Write, &r.Costs[0], &r.Costs[1], &r.Costs[2], &r.Costs[3], &detailsRaw); err != nil {
			return nil, err
		}
		r.CLI = internStr(r.CLI)
		r.Session = internStr(r.Session)
		r.Model = internStr(r.Model)
		if detailsRaw != "" && detailsRaw != "{}" {
			d = rawLimitDetails{}
			rawBytes := unsafe.Slice(unsafe.StringData(detailsRaw), len(detailsRaw))
			if json.Unmarshal(rawBytes, &d) == nil {
				r.Effort = internStr(d.ReasoningEffort)
				r.BilledCosts[0], r.BilledCosts[1], r.BilledCosts[2] = d.Billed[0], d.Billed[1], d.Billed[2]
				if len(d.Prices[0]) > 0 && string(d.Prices[0]) != "null" && r.Model != "unknown" {
					r.PricedRequests = 1
				}
				if d.ServiceSource == "official_account" || d.ServiceSource == "unknown" {
					r.UnconfirmedChannel = 1
				}
				f.nativeContextLimit = internLimitPtr(d.NativeContextLimit)
			}
		}
		rk := reqKey{r.CLI, r.RequestID}
		if turn, ok := turnsByReq[rk]; ok {
			r.Turn = internStr(turn)
			if turn != "" {
				r.KnownTurnRequests = 1
			}
			if len(compressedTurns) > 0 && compressedTurns[turnLookupKey{r.CLI, r.RequestID, ""}] {
				r.Compressed = true
			}
		}
		if ar, ok := agentByReq[rk]; ok && ar.session == r.Session {
			f.agent = internStr(ar.agent)
		}
		r.Count = 1
		r.MaxInput = r.Input

		source := SessionKey{r.CLI, r.Session}
		f.root = g.root(source)
		r.SessionTitle = internStr(g.Catalog[source].Title)
		if f.agent != "" {
			f.agentTitle = g.Names[agentKey{r.CLI, r.Session, f.agent}]
			if f.agentTitle == "" {
				f.agentTitle = f.agent
			}
			f.agent = internStr(r.CLI + ":" + r.Session + ":" + f.agent)
			f.agentTitle = internStr(f.agentTitle)
		} else if f.root != source {
			f.agent = internStr(r.CLI + ":" + r.Session)
			f.agentTitle = g.Catalog[source].Title
			if f.agentTitle == "" {
				f.agentTitle = r.Session
			}
			f.agentTitle = internStr(f.agentTitle)
		}
		facts = append(facts, f)
	}
	if err = rows.Err(); err != nil {
		return nil, err
	}

	// Tie-break rows with identical timestamps by (CLI, RequestID) to match SQL ORDER BY r.at, r.cli, r.request_key.
	for i := 0; i < len(facts); {
		j := i + 1
		for j < len(facts) && facts[j].row.At == facts[i].row.At {
			j++
		}
		if j-i > 1 {
			sub := facts[i:j]
			sort.Slice(sub, func(a, b int) bool {
				if sub[a].row.CLI != sub[b].row.CLI {
					return sub[a].row.CLI < sub[b].row.CLI
				}
				return sub[a].row.RequestID < sub[b].row.RequestID
			})
		}
		i = j
	}
	return facts, nil
}

func indexFactsBySession(facts []limitFact) map[SessionKey][]int {
	out := map[SessionKey][]int{}
	for i := range facts {
		k := SessionKey{facts[i].row.CLI, facts[i].row.Session}
		out[k] = append(out[k], i)
	}
	return out
}

func (s *limitsSnapshot) baselinesFor(retainedFrom int64) (map[string]*ModelLimit, int) {
	start := sort.Search(len(s.facts), func(i int) bool { return s.facts[i].row.At >= retainedFrom })
	s.baselineMu.Lock()
	defer s.baselineMu.Unlock()
	if s.baselineStart == start && s.baselines != nil {
		return s.baselines, start
	}
	type total struct {
		count     int64
		money     float64
		readCosts []float64
		model     string
	}
	totals := map[string]total{}
	modelsSeen := map[string]struct{}{}
	for i := start; i < len(s.facts); i++ {
		r := &s.facts[i].row
		modelsSeen[r.Model] = struct{}{}
		if r.PricedRequests == 0 || r.Model == "unknown" {
			continue
		}
		limit := int64(150000)
		if r.Model == "claude-haiku-5-5" {
			limit = 100000
		}
		if r.Input > limit {
			continue
		}
		key := limitBaselineKey(r.Model, r.At)
		v := totals[key]
		v.count++
		v.money += float64(r.Costs[0]+r.Costs[1]+r.Costs[2]) / 1e6
		if r.Read > 0 && r.Costs[1] > 0 {
			v.readCosts = append(v.readCosts, float64(r.Costs[1])/1e6)
		}
		v.model = r.Model
		totals[key] = v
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
	s.baselineStart = start
	s.baselines = lines
	return lines, start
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

func (s *limitsSnapshot) rangeIndices(from, to int64) (int, int) {
	start := sort.Search(len(s.facts), func(i int) bool { return s.facts[i].row.At >= from })
	end := sort.Search(len(s.facts), func(i int) bool { return s.facts[i].row.At >= to })
	if end < start {
		end = start
	}
	return start, end
}

func (s *limitsSnapshot) sliceFacts(from, to int64, lines map[string]*ModelLimit, capRows int) ([]limitFact, bool) {
	start, end := s.rangeIndices(from, to)
	partial := end-start > capRows
	if partial {
		end = start + capRows
	}
	n := end - start
	if n == 0 {
		return nil, partial
	}
	out := make([]limitFact, n)
	copy(out, s.facts[start:end])
	for i := range out {
		bindFactLine(&out[i], lines)
	}
	return out, partial
}

func (s *limitsSnapshot) sliceSessionFacts(selected SessionKey, from, to int64, lines map[string]*ModelLimit, capRows int) ([]limitFact, bool) {
	start, end := s.rangeIndices(from, to)
	partial := end-start > capRows
	if partial {
		end = start + capRows
	}
	if end <= start {
		return nil, partial
	}
	keys := s.graph.descendants(selected)
	var indices []int
	for _, k := range keys {
		list := s.bySession[k]
		if len(list) == 0 {
			continue
		}
		lo := sort.SearchInts(list, start)
		hi := sort.SearchInts(list, end)
		if hi > lo {
			indices = append(indices, list[lo:hi]...)
		}
	}
	if len(indices) == 0 {
		return nil, partial
	}
	if len(keys) > 1 {
		sort.Ints(indices)
	}
	out := make([]limitFact, len(indices))
	for i, idx := range indices {
		out[i] = s.facts[idx]
		bindFactLine(&out[i], lines)
	}
	return out, partial
}

func (s *limitsSnapshot) trendFacts(selected SessionKey, retainedFrom int64, lines map[string]*ModelLimit, capRows int) ([]limitFact, bool) {
	list := s.bySession[selected]
	if len(list) == 0 {
		return nil, false
	}
	startIdx := sort.Search(len(s.facts), func(i int) bool { return s.facts[i].row.At >= retainedFrom })
	lo := sort.SearchInts(list, startIdx)
	var out []limitFact
	partial := false
	for _, idx := range list[lo:] {
		f := s.facts[idx]
		// Exclude Claude same-session subagent requests; direct Codex/dsh selected child is its own main line.
		if f.agent != "" && strings.HasPrefix(f.agent, selected.CLI+":"+selected.Session+":") {
			continue
		}
		if len(out) == capRows {
			partial = true
			break
		}
		bindFactLine(&f, lines)
		out = append(out, f)
	}
	return out, partial
}

func (s *limitsSnapshot) lookupAll(key allLimitsCacheKey) (*SessionLimits, bool, bool) {
	s.allMu.Lock()
	defer s.allMu.Unlock()
	for _, entry := range s.allCache {
		if entry.key == key {
			copied := *entry.limits
			return &copied, entry.partial, true
		}
	}
	return nil, false, false
}

func (s *limitsSnapshot) storeAll(key allLimitsCacheKey, limits *SessionLimits, partial bool) {
	s.allMu.Lock()
	defer s.allMu.Unlock()
	copied := *limits
	const maxEntries = 8
	for i := range s.allCache {
		if s.allCache[i].key == key {
			s.allCache[i] = allLimitsCacheEntry{key: key, limits: &copied, partial: partial}
			return
		}
	}
	if len(s.allCache) >= maxEntries {
		copy(s.allCache, s.allCache[1:])
		s.allCache[maxEntries-1] = allLimitsCacheEntry{key: key, limits: &copied, partial: partial}
	} else {
		s.allCache = append(s.allCache, allLimitsCacheEntry{key: key, limits: &copied, partial: partial})
	}
}

func (s *limitsSnapshot) activeAgents(from, to int64) map[agentKey]bool {
	out := map[agentKey]bool{}
	for _, d := range s.agentDays {
		if (d.FirstAt >= from && d.FirstAt < to) || (d.Last >= from && d.Last < to) {
			out[d.Key] = true
		}
	}
	return out
}
