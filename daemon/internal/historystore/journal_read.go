package historystore

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"strconv"
	"time"
)

// openLegacyForRead opens a one-connection read-only SQLite pool on a legacy .db hour file.
func (j *Journal) openLegacyForRead(ctx context.Context, path string) (*sql.DB, error) {
	exists, err := guardExisting(path, j.owner)
	if err != nil || !exists {
		return nil, err
	}
	if info, e := os.Stat(path); e != nil {
		return nil, e
	} else if info.Size() == 0 {
		return nil, nil
	}
	db, err := openReader(path, 1)
	if err != nil {
		return nil, err
	}
	if err = checkVersion(ctx, db, journalVersion); err != nil {
		_ = db.Close()
		if errors.Is(err, ErrSchemaVersion) {
			return nil, ErrSchemaVersion
		}
		return nil, err
	}
	return db, nil
}

// drop renames a corrupt hour file aside (closing the writer if it holds it) and records the gap.
func (j *Journal) drop(ctx context.Context, hour time.Time, reason string) error {
	j.mu.Lock()
	defer j.mu.Unlock()
	if j.writer != nil && j.writerHour.Equal(hour) {
		if err := j.closeWriter(); err != nil {
			return err
		}
	}
	dropped, err := j.loseLocked(ctx, hour, reason)
	if err != nil {
		return err
	}
	if dropped.ID != "" {
		j.dropped = append(j.dropped, dropped)
	}
	j.cache.invalidate()
	return nil
}

// Cursor returns the ingest cursor stored with the newest valid hour file. A corrupt
// newest file is dropped and the previous one is used; files without a cursor
// (empty) are skipped. The second result is false when no file holds a cursor.
func (j *Journal) Cursor(ctx context.Context) (Cursor, bool, error) {
	files, err := j.Files()
	if err != nil {
		return Cursor{}, false, err
	}
	for i := len(files) - 1; i >= 0; i-- {
		c, ok, err := j.fileCursor(ctx, files[i].Hour)
		if isCorrupt(err) || errors.Is(err, ErrSchemaVersion) {
			reason := "corrupt"
			if errors.Is(err, ErrSchemaVersion) {
				reason = "schema"
			}
			if err = j.drop(ctx, files[i].Hour, reason); err != nil {
				return Cursor{}, false, err
			}
			continue
		}
		if err != nil || ok {
			return c, ok, err
		}
	}
	return Cursor{}, false, nil
}

func (j *Journal) fileCursor(ctx context.Context, hour time.Time) (Cursor, bool, error) {
	path, legacy := j.segmentPath(hour)
	if !legacy {
		ok, c, err := scanWALFile(path, j.owner, nil)
		return c, ok, err
	}
	db, err := j.openLegacyForRead(ctx, path)
	if err != nil || db == nil {
		return Cursor{}, false, err
	}
	defer func() { _ = db.Close() }()
	if err = quickCheck(ctx, db); err != nil {
		return Cursor{}, false, err
	}
	session, okSession, err := readMeta(ctx, db, metaCursorSess)
	if err != nil {
		return Cursor{}, false, err
	}
	raw, okSeq, err := readMeta(ctx, db, metaCursorSeq)
	if err != nil || !okSession || !okSeq {
		return Cursor{}, false, err
	}
	seq, err := strconv.ParseUint(raw, 10, 63)
	if err != nil {
		return Cursor{}, false, fmt.Errorf("historystore: journal cursor: %w", err)
	}
	return Cursor{Session: session, Seq: seq}, true, nil
}

// ReadAfter returns up to limit records after cursor, oldest first, across hour files in
// order (within a file by append order). The zero cursor, or a cursor whose record is no
// longer in any file, starts at the oldest file. Damaged files return JournalDamage without moving the caller cursor.
func (j *Journal) ReadAfter(ctx context.Context, after Cursor, limit int) ([]Observation, error) {
	state, err := j.losses()
	if err != nil {
		return nil, err
	}
	if len(state.Pending) > 0 {
		return nil, ErrJournalRecoveryPending
	}
	if limit <= 0 {
		return nil, ErrInvalidLimits
	}
	if err := after.validate(); err != nil {
		return nil, err
	}
	files, err := j.Files()
	if err != nil {
		return nil, err
	}
	if len(files) == 0 {
		return nil, nil
	}

	// Fast path 1: in-memory tail ring (zero disk I/O, zero CRC, zero decode).
	if !after.IsZero() {
		newest := files[len(files)-1]
		if rows, hit := j.cache.tryReadTail(after, limit, newest.Hour, j.path(newest.Hour)); hit {
			return rows, nil
		}
	}

	// Fast path 2: cursor -> WAL byte-offset cache (direct seek, O(new bytes)).
	first, rowid := 0, int64(0)
	var startPos *walResumePos
	if !after.IsZero() {
		if idx, pos, hit := j.tryResolveCachedOffset(files, after); hit {
			if pos.inFrameSkip == 0 && idx == len(files)-1 {
				if stamp, ok := statWALFile(j.path(pos.hour)); ok && stamp.id == pos.id && stamp.size == pos.frameOffset {
					return nil, nil
				}
			}
			first = idx
			startPos = &pos
		} else {
			first, rowid, startPos, err = j.locate(ctx, files, after)
			if err != nil {
				return nil, err
			}
		}
	}

	var out []Observation
	var lastPos *walResumePos
	for i := first; i < len(files) && len(out) < limit; i++ {
		var rows []Observation
		var endPos *walResumePos
		if i == first && startPos != nil {
			rows, endPos, err = j.readWALFileFromPos(files[i].Hour, *startPos, limit-len(out))
		} else {
			from := int64(0)
			if i == first {
				from = rowid
			}
			rows, endPos, err = j.readFile(ctx, files[i].Hour, from, limit-len(out))
		}
		if isCorrupt(err) || errors.Is(err, ErrSchemaVersion) {
			j.cache.invalidate()
			return nil, &JournalDamage{Hour: files[i].Hour, Cause: err}
		}
		if err != nil {
			return nil, err
		}
		out = append(out, rows...)
		if endPos != nil {
			lastPos = endPos
		}
	}

	if lastPos != nil {
		cacheKey := after
		if len(out) > 0 {
			last := out[len(out)-1]
			cacheKey = Cursor{Session: last.Session, Seq: last.Seq}
		}
		if !cacheKey.IsZero() {
			j.cache.storeOffset(cacheKey, *lastPos)
		}
	}
	return out, nil
}

func (j *Journal) tryResolveCachedOffset(files []JournalFile, after Cursor) (int, walResumePos, bool) {
	pos, ok := j.cache.lookupOffset(after)
	if !ok {
		return 0, walResumePos{}, false
	}
	for i := len(files) - 1; i >= 0; i-- {
		if !files[i].Hour.Equal(pos.hour) {
			continue
		}
		path, legacy := j.segmentPath(pos.hour)
		if legacy {
			return 0, walResumePos{}, false
		}
		stamp, ok := statWALFile(path)
		if !ok || stamp.id != pos.id || stamp.size < pos.frameOffset {
			return 0, walResumePos{}, false
		}
		return i, pos, true
	}
	return 0, walResumePos{}, false
}

// locate finds where to resume after a cursor: the file index, rowid, and (for binary WAL)
// the exact byte-offset resume position so ReadAfter never scans the same file twice.
func (j *Journal) locate(ctx context.Context, files []JournalFile, after Cursor) (int, int64, *walResumePos, error) {
	weakFile, weakRowid, weak := 0, int64(0), false
	var weakPos *walResumePos
	for i := len(files) - 1; i >= 0; i-- {
		rowid, exact, found, pos, err := j.findRow(ctx, files[i].Hour, after)
		if isCorrupt(err) || errors.Is(err, ErrSchemaVersion) {
			return 0, 0, nil, &JournalDamage{Hour: files[i].Hour, Cause: err}
		}
		if err != nil {
			return 0, 0, nil, err
		}
		if exact {
			return i, rowid, pos, nil
		}
		if found {
			weakFile, weakRowid, weak, weakPos = i, rowid, true, pos
		}
	}
	if weak {
		return weakFile, weakRowid, weakPos, nil
	}
	return 0, 0, nil, nil
}

// findRow looks in one file for the cursor's session. exact reports a row with
// seq <= c.Seq (rowid is that row, the newest such one); otherwise found reports that
// the session has rows in this file, all with larger seqs, and rowid precedes the first.
func (j *Journal) findRow(ctx context.Context, hour time.Time, c Cursor) (rowid int64, exact, found bool, pos *walResumePos, err error) {
	path, legacy := j.segmentPath(hour)
	if !legacy {
		stamp, hasStamp := statWALFile(path)
		seen := newSeqSet()
		var idx int64
		var maxExact int64
		var minAny int64
		var exactPos, anyPos walResumePos
		_, _, err = scanWALFileFrom(path, j.owner, 0, func(frameStart, frameEnd int64, _ Cursor, recs []Observation) bool {
			for i, r := range recs {
				if seen.has(r.Session, r.Seq) {
					continue
				}
				// Capture position BEFORE adding the first record of this session (for weak match).
				if r.Session == c.Session && !found {
					minAny = idx
					found = true
					if hasStamp {
						anyPos = walResumePos{
							hour:        hour,
							id:          stamp.id,
							frameOffset: frameStart,
							inFrameSkip: i,
							seen:        seen.clone(),
						}
					}
				}
				seen.add(r.Session, r.Seq)
				idx++
				if r.Session != c.Session {
					continue
				}
				if r.Seq <= c.Seq {
					maxExact = idx
					exact = true
					if hasStamp {
						nextOff := frameStart
						nextSkip := i + 1
						if nextSkip >= len(recs) {
							nextOff = frameEnd
							nextSkip = 0
						}
						exactPos = walResumePos{
							hour:        hour,
							id:          stamp.id,
							frameOffset: nextOff,
							inFrameSkip: nextSkip,
							seen:        seen.clone(),
						}
					}
				}
			}
			return true
		})
		if err != nil {
			return 0, false, false, nil, err
		}
		if exact {
			if hasStamp {
				return maxExact, true, true, &exactPos, nil
			}
			return maxExact, true, true, nil, nil
		}
		if found {
			if hasStamp {
				return minAny, false, true, &anyPos, nil
			}
			return minAny, false, true, nil, nil
		}
		return 0, false, false, nil, nil
	}

	db, err := j.openLegacyForRead(ctx, path)
	if err != nil || db == nil {
		return 0, false, false, nil, err
	}
	defer func() { _ = db.Close() }()
	var anchor sql.NullInt64
	if err = db.QueryRowContext(ctx, "SELECT max(rowid) FROM observations WHERE session=? AND seq<=?", c.Session, int64(c.Seq)).Scan(&anchor); err != nil {
		return 0, false, false, nil, fmt.Errorf("historystore: journal locate: %w", err)
	}
	if anchor.Valid {
		return anchor.Int64, true, true, nil, nil
	}
	if err = db.QueryRowContext(ctx, "SELECT min(rowid)-1 FROM observations WHERE session=?", c.Session).Scan(&anchor); err != nil {
		return 0, false, false, nil, fmt.Errorf("historystore: journal locate: %w", err)
	}
	return anchor.Int64, false, anchor.Valid, nil, nil
}

func (j *Journal) readWALFileFromPos(hour time.Time, start walResumePos, limit int) ([]Observation, *walResumePos, error) {
	path := j.path(hour)
	stamp, hasStamp := statWALFile(path)
	seen := start.seen.clone()
	var out []Observation
	skipFirstFrame := start.inFrameSkip
	firstFrame := true
	endPos := start
	if hasStamp {
		endPos.id = stamp.id
	}
	_, _, err := scanWALFileFrom(path, j.owner, start.frameOffset, func(frameStart, frameEnd int64, _ Cursor, recs []Observation) bool {
		startIdx := 0
		if firstFrame {
			firstFrame = false
			startIdx = skipFirstFrame
		}
		for i := startIdx; i < len(recs); i++ {
			r := recs[i]
			if seen.has(r.Session, r.Seq) {
				continue
			}
			seen.add(r.Session, r.Seq)
			out = append(out, r)
			if len(out) >= limit {
				nextOff := frameStart
				nextSkip := i + 1
				if nextSkip >= len(recs) {
					nextOff = frameEnd
					nextSkip = 0
				}
				endPos = walResumePos{
					hour:        hour,
					id:          stamp.id,
					frameOffset: nextOff,
					inFrameSkip: nextSkip,
					seen:        seen.clone(),
				}
				return false
			}
		}
		endPos = walResumePos{
			hour:        hour,
			id:          stamp.id,
			frameOffset: frameEnd,
			inFrameSkip: 0,
			seen:        seen.clone(),
		}
		return true
	})
	if err != nil {
		return nil, nil, err
	}
	if !hasStamp {
		return out, nil, nil
	}
	return out, &endPos, nil
}

func (j *Journal) readFile(ctx context.Context, hour time.Time, afterRowid int64, limit int) ([]Observation, *walResumePos, error) {
	path, legacy := j.segmentPath(hour)
	if !legacy {
		stamp, hasStamp := statWALFile(path)
		seen := newSeqSet()
		var out []Observation
		var idx int64
		var endPos *walResumePos
		_, _, err := scanWALFileFrom(path, j.owner, 0, func(frameStart, frameEnd int64, _ Cursor, recs []Observation) bool {
			for i, r := range recs {
				if seen.has(r.Session, r.Seq) {
					continue
				}
				seen.add(r.Session, r.Seq)
				idx++
				if idx <= afterRowid {
					continue
				}
				out = append(out, r)
				if len(out) >= limit {
					if hasStamp {
						nextOff := frameStart
						nextSkip := i + 1
						if nextSkip >= len(recs) {
							nextOff = frameEnd
							nextSkip = 0
						}
						p := walResumePos{
							hour:        hour,
							id:          stamp.id,
							frameOffset: nextOff,
							inFrameSkip: nextSkip,
							seen:        seen.clone(),
						}
						endPos = &p
					}
					return false
				}
			}
			if hasStamp {
				p := walResumePos{
					hour:        hour,
					id:          stamp.id,
					frameOffset: frameEnd,
					inFrameSkip: 0,
					seen:        seen.clone(),
				}
				endPos = &p
			}
			return true
		})
		if err != nil {
			return nil, nil, err
		}
		return out, endPos, nil
	}

	db, err := j.openLegacyForRead(ctx, path)
	if err != nil || db == nil {
		return nil, nil, err
	}
	defer func() { _ = db.Close() }()
	rows, err := db.QueryContext(ctx, "SELECT session,seq,at_ms,kind,flow_key,body FROM observations WHERE rowid>? ORDER BY rowid LIMIT ?", afterRowid, limit)
	if err != nil {
		return nil, nil, fmt.Errorf("historystore: journal read: %w", err)
	}
	defer func() { _ = rows.Close() }()
	var out []Observation
	for rows.Next() {
		var o Observation
		var seq int64
		if err = rows.Scan(&o.Session, &seq, &o.AtMs, &o.Kind, &o.FlowKey, &o.Body); err != nil {
			return nil, nil, fmt.Errorf("historystore: journal read: %w", err)
		}
		o.Seq = uint64(seq)
		out = append(out, o)
	}
	if err = rows.Err(); err != nil {
		return nil, nil, fmt.Errorf("historystore: journal read: %w", err)
	}
	return out, nil, nil
}

// HourOf returns the hour of the file holding the row ReadAfter would resume from
// for c (see locate). ok is false for the zero cursor and for a cursor that matches
// nothing, so a caller reading "a file earlier than HourOf is fully consumed"
// never treats an unknown position as progress.
func (j *Journal) HourOf(ctx context.Context, c Cursor) (time.Time, bool, error) {
	if c.IsZero() {
		return time.Time{}, false, nil
	}
	if err := c.validate(); err != nil {
		return time.Time{}, false, err
	}
	files, err := j.Files()
	if err != nil {
		return time.Time{}, false, err
	}
	index, rowid, _, err := j.locate(ctx, files, c)
	if err != nil || len(files) == 0 || index == 0 && rowid == 0 {
		return time.Time{}, false, err
	}
	return files[index].Hour, true, nil
}

// Tail returns the newest appended row, including synthetic poll/gap records. It
// freezes a processing horizon without following records appended during a backlog scan.
func (j *Journal) Tail(ctx context.Context) (Cursor, error) {
	files, err := j.Files()
	if err != nil {
		return Cursor{}, err
	}
	for i := len(files) - 1; i >= 0; i-- {
		path, legacy := j.segmentPath(files[i].Hour)
		if !legacy {
			var last Cursor
			var found bool
			_, _, e := scanWALFile(path, j.owner, func(_ Cursor, recs []Observation) bool {
				if n := len(recs); n > 0 {
					last = Cursor{Session: recs[n-1].Session, Seq: recs[n-1].Seq}
					found = true
				}
				return true
			})
			if isCorrupt(e) || errors.Is(e, ErrSchemaVersion) {
				return Cursor{}, &JournalDamage{Hour: files[i].Hour, Cause: e}
			}
			if e != nil {
				return Cursor{}, e
			}
			if found {
				return last, nil
			}
			continue
		}

		db, e := j.openLegacyForRead(ctx, path)
		if isCorrupt(e) || errors.Is(e, ErrSchemaVersion) {
			return Cursor{}, &JournalDamage{Hour: files[i].Hour, Cause: e}
		}
		if e != nil {
			return Cursor{}, e
		}
		if db == nil {
			continue
		}
		var c Cursor
		e = db.QueryRowContext(ctx, "SELECT session,seq FROM observations ORDER BY rowid DESC LIMIT 1").Scan(&c.Session, &c.Seq)
		_ = db.Close()
		if errors.Is(e, sql.ErrNoRows) {
			continue
		}
		if isCorrupt(e) || errors.Is(e, ErrSchemaVersion) {
			return Cursor{}, &JournalDamage{Hour: files[i].Hour, Cause: e}
		}
		return c, e
	}
	return Cursor{}, nil
}
