package historystore

import (
	"context"
	"database/sql"
	"errors"
	"strings"

	"pax-connect/daemon/internal/config"
)

var (
	columnIdentityLookup   = "SELECT id FROM col_identities WHERE digest=?"
	columnIdentityInsert   = columnInsert("col_identities", "digest,"+identityColumnNames, "ON CONFLICT(digest) DO UPDATE SET digest=excluded.digest RETURNING id")
	columnEventInsert      = columnInsert("col_events", eventColumnNames+","+stateColumnNames+","+metricsColumnNames+","+systemColumnNames, "ON CONFLICT(event_id) DO NOTHING")
	columnConnectionInsert = columnInsert("col_connections", connectionColumnNames+","+stateColumnNames+","+metricsColumnNames+",started_ns,last_activity_ms", "ON CONFLICT(flow_key) DO UPDATE SET "+columnUpdates(connectionColumnNames+","+stateColumnNames+","+metricsColumnNames+",started_ns,last_activity_ms"))
)

// lookupIdentityOnly resolves an existing identity from cache or read-only SELECT without writing.
func (t *ColumnsTx) lookupIdentityOnly(ctx context.Context, f config.FlowFact) ([32]byte, int64, bool, error) {
	key := identityKey(f)
	if id, ok := t.identities[key]; ok {
		return key, id, true, nil
	}
	if !t.removed && t.owner != nil {
		if id, ok := t.owner.lookupIdentityCache(key); ok {
			t.rememberTxIdentity(key, id, false)
			return key, id, true, nil
		}
	}
	lookupStmt, err := t.statement(ctx, columnIdentityLookup)
	if err != nil {
		return key, 0, false, err
	}
	var id int64
	err = lookupStmt.QueryRowContext(ctx, key[:]).Scan(&id)
	if err == nil {
		t.rememberTxIdentity(key, id, true)
		return key, id, true, nil
	}
	if errors.Is(err, sql.ErrNoRows) {
		return key, 0, false, nil
	}
	return key, 0, false, err
}

func (t *ColumnsTx) insertIdentity(ctx context.Context, key [32]byte, f config.FlowFact) (int64, error) {
	v := identityValues(f)
	args := make([]any, 1, len(v)+1)
	args[0] = key[:]
	args = append(args, v...)
	st, e := t.statement(ctx, columnIdentityInsert)
	if e != nil {
		return 0, e
	}
	var id int64
	e = st.QueryRowContext(ctx, args...).Scan(&id)
	if e == nil {
		t.rememberTxIdentity(key, id, true)
	}
	return id, e
}

func (t *ColumnsTx) putIdentity(ctx context.Context, f config.FlowFact) (int64, error) {
	key, id, found, err := t.lookupIdentityOnly(ctx, f)
	if err != nil || found {
		return id, err
	}
	return t.insertIdentity(ctx, key, f)
}

func (t *ColumnsTx) rememberTxIdentity(key [32]byte, id int64, propagate bool) {
	if len(t.identities) < columnBatchDictionaryLimit {
		if t.identities == nil {
			t.identities = map[[32]byte]int64{}
		}
		t.identities[key] = id
	}
	if propagate && len(t.newIdentities) < columnBatchDictionaryLimit {
		if t.newIdentities == nil {
			t.newIdentities = map[[32]byte]int64{}
		}
		t.newIdentities[key] = id
	}
}

const eventColumnNames = "seq,event_id,at,at_ns,kind,title,level,source,result,operation_id,operation_from,operation_to,truncated,raw_omitted,raw_present,flow_present,metrics_present,system_present,identity_id"
const connectionColumnNames = "flow_key,last_event_id,last_log_at,last_sequence,identity_id"

// PutEvent inserts immutable event evidence once. Replayed IDs leave all fields unchanged.
func (t *ColumnsTx) PutEvent(ctx context.Context, e config.HistoryEvent) (bool, error) {
	if found, ok := t.events[e.ID]; ok && found {
		return false, nil
	}
	var f config.FlowFact
	if e.Flow != nil {
		f = *e.Flow
	}
	var m config.ConnectionMetrics
	if e.Metrics != nil {
		m = *e.Metrics
	}
	var s config.SystemEvent
	if e.System != nil {
		s = *e.System
	}
	key, identity, found, err := t.lookupIdentityOnly(ctx, f)
	if err != nil {
		return false, err
	}
	if !found {
		// Guard against inserting an orphan identity row when an existing event_id is replayed with mutated fields.
		if exists, e := t.columnEventExists(ctx, e.ID); e != nil || exists {
			return false, e
		}
		identity, err = t.insertIdentity(ctx, key, f)
		if err != nil {
			return false, err
		}
	}
	v := make([]any, 0, 52)
	v = append(v, int64(e.Sequence), e.ID, columnTime(e.At), e.At.UnixNano(), e.Kind, e.Title, e.Level, e.Source, e.Result, e.OperationID, e.OperationFrom, e.OperationTo, e.Truncated, e.RawOmitted, e.Raw != nil, e.Flow != nil, e.Metrics != nil, e.System != nil, identity)
	v = append(v, stateValues(f)...)
	v = append(v, metricsValues(m)...)
	v = append(v, systemValues(s)...)
	stmt, err := t.statement(ctx, columnEventInsert)
	if err != nil {
		return false, err
	}
	res, err := stmt.ExecContext(ctx, v...)
	if err != nil {
		return false, err
	}
	affected, err := res.RowsAffected()
	if err != nil {
		return false, err
	}
	if affected == 0 {
		t.rememberEvent(e.ID, true)
		return false, nil
	}
	if f.DNS != nil && len(f.DNS.Answers) > 0 {
		if err = t.insertAnswers(ctx, 0, e.ID, f.DNS.Answers); err != nil {
			return false, err
		}
	}
	for i, line := range e.Raw {
		if err = t.exec(ctx, "INSERT INTO col_raw VALUES(?,?,?)", e.ID, i, line); err != nil {
			return false, err
		}
	}
	for i, section := range s.Sections {
		if err = t.exec(ctx, "INSERT INTO col_sections VALUES(?,?,?,?,?)", e.ID, i, section.Kind, section.Title, section.Fields != nil); err != nil {
			return false, err
		}
		for j, field := range section.Fields {
			if err = t.exec(ctx, "INSERT INTO col_fields VALUES(?,?,?,?,?,?,?)", e.ID, i, j, field.Label, field.Value, field.Before, field.After); err != nil {
				return false, err
			}
		}
	}
	if err := t.putEventTexts(ctx, e); err != nil {
		return false, err
	}
	t.rememberEvent(e.ID, true)
	return true, nil
}

func (t *ColumnsTx) columnEventExists(ctx context.Context, id string) (bool, error) {
	if found, ok := t.events[id]; ok {
		return found, nil
	}
	st, err := t.statement(ctx, "SELECT EXISTS(SELECT 1 FROM col_events WHERE event_id=?)")
	if err != nil {
		return false, err
	}
	var found bool
	err = st.QueryRowContext(ctx, id).Scan(&found)
	if err == nil {
		t.rememberEvent(id, found)
	}
	return found, err
}

func (t *ColumnsTx) rememberEvent(id string, found bool) {
	if _, ok := t.events[id]; !ok && len(t.events) >= columnBatchDictionaryLimit {
		return
	}
	if t.events == nil {
		t.events = map[string]bool{}
	}
	t.events[id] = found
}

// PutConnection replaces the latest summary, retaining immutable event snapshots.
func (t *ColumnsTx) PutConnection(ctx context.Context, c config.LogConnectionSummary) error {
	f, m := c.Fact, c.Metrics
	identity, err := t.putIdentity(ctx, f)
	if err != nil {
		return err
	}
	v := make([]any, 0, 31)
	v = append(v, c.Fact.Key, c.LastEventID, columnTime(c.LastLogAt), int64(c.LastSequence), identity)
	v = append(v, stateValues(f)...)
	v = append(v, metricsValues(m)...)
	v = append(v, f.StartedAt.UnixNano(), columnSummaryActivity(c))
	if err = t.exec(ctx, columnConnectionInsert, v...); err != nil {
		return err
	}
	if f.DNS == nil && f.Purpose != "dns" {
		return nil
	}
	return t.writeAnswers(ctx, 1, c.Fact.Key, f)
}
func (t *ColumnsTx) writeAnswers(ctx context.Context, kind int, key string, f config.FlowFact) error {
	if err := t.exec(ctx, "DELETE FROM col_answers WHERE owner_kind=? AND owner_key=?", kind, key); err != nil {
		return err
	}
	if f.DNS != nil && len(f.DNS.Answers) > 0 {
		return t.insertAnswers(ctx, kind, key, f.DNS.Answers)
	}
	return nil
}

func (t *ColumnsTx) insertAnswers(ctx context.Context, kind int, key string, answers []string) error {
	for i, answer := range answers {
		if err := t.exec(ctx, "INSERT INTO col_answers VALUES(?,?,?,?)", kind, key, i, answer); err != nil {
			return err
		}
	}
	return nil
}

func columnUpdates(names string) string {
	cols := strings.Split(names, ",")
	for i, n := range cols {
		cols[i] = n + "=excluded." + n
	}
	return strings.Join(cols, ",")
}
