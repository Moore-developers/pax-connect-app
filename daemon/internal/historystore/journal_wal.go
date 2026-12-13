package historystore

import (
	"bufio"
	"encoding/binary"
	"errors"
	"fmt"
	"hash/crc32"
	"io"
	"math"
	"os"
	"syscall"
)

const (
	walHeaderSize   = 16
	walFrameHdrSize = 12
	walVersion      = uint32(1)
	walFrameMagic   = uint32(0x50415842) // "PAXB"
	walMaxPayload   = 64 << 20
)

var (
	walMagic    = [8]byte{'P', 'A', 'X', 'J', 'W', 'A', 'L', '1'}
	crc32cTable = crc32.MakeTable(crc32.Castagnoli)
)

func walCorrupt(detail string) error {
	return fmt.Errorf("historystore: journal wal %s: %w", detail, errIntegrity)
}

// seqSet tracks seen (session, seq) pairs with O(1) memory for monotonic streams
// and exact deduplication for out-of-order or gapped sequences.
type seqSet struct {
	contiguous map[string]uint64
	sparse     map[string]map[uint64]struct{}
}

func newSeqSet() seqSet {
	return seqSet{contiguous: map[string]uint64{}}
}

func (s *seqSet) clone() seqSet {
	out := seqSet{contiguous: make(map[string]uint64, len(s.contiguous))}
	for k, v := range s.contiguous {
		out.contiguous[k] = v
	}
	if len(s.sparse) > 0 {
		out.sparse = make(map[string]map[uint64]struct{}, len(s.sparse))
		for sess, m := range s.sparse {
			cp := make(map[uint64]struct{}, len(m))
			for seq := range m {
				cp[seq] = struct{}{}
			}
			out.sparse[sess] = cp
		}
	}
	return out
}

func (s *seqSet) has(session string, seq uint64) bool {
	if seq == 0 {
		if m := s.sparse[session]; m != nil {
			_, ok := m[0]
			return ok
		}
		return false
	}
	if seq <= s.contiguous[session] {
		return true
	}
	if m := s.sparse[session]; m != nil {
		_, ok := m[seq]
		return ok
	}
	return false
}

func (s *seqSet) add(session string, seq uint64) {
	if seq == 0 {
		if s.sparse == nil {
			s.sparse = map[string]map[uint64]struct{}{}
		}
		if s.sparse[session] == nil {
			s.sparse[session] = map[uint64]struct{}{}
		}
		s.sparse[session][0] = struct{}{}
		return
	}
	c := s.contiguous[session]
	if seq <= c {
		return
	}
	if seq == c+1 {
		c++
		if m := s.sparse[session]; m != nil {
			for {
				if _, ok := m[c+1]; !ok {
					break
				}
				delete(m, c+1)
				c++
			}
			if len(m) == 0 {
				delete(s.sparse, session)
			}
		}
		s.contiguous[session] = c
		return
	}
	if s.sparse == nil {
		s.sparse = map[string]map[uint64]struct{}{}
	}
	if s.sparse[session] == nil {
		s.sparse[session] = map[uint64]struct{}{}
	}
	s.sparse[session][seq] = struct{}{}
}

type walWriter struct {
	f      *os.File
	offset int64
	buf    []byte
	seen   seqSet
}

func openWALWriter(path string, owner uint32) (*walWriter, error) {
	exists, err := guardExisting(path, owner)
	if err != nil {
		return nil, err
	}
	f, err := os.OpenFile(path, os.O_RDWR|os.O_CREATE|os.O_APPEND|syscall.O_NOFOLLOW, 0600)
	if err != nil {
		return nil, fmt.Errorf("historystore: open wal: %w", err)
	}
	info, err := f.Stat()
	if err != nil {
		_ = f.Close()
		return nil, err
	}
	if err := checkInfo(info, owner); err != nil {
		_ = f.Close()
		return nil, err
	}
	w := &walWriter{
		f:    f,
		buf:  make([]byte, 0, 64<<10),
		seen: newSeqSet(),
	}
	if !exists || info.Size() == 0 {
		var hdr [walHeaderSize]byte
		copy(hdr[0:8], walMagic[:])
		binary.LittleEndian.PutUint32(hdr[8:12], walVersion)
		binary.LittleEndian.PutUint32(hdr[12:16], 0)
		if _, err := f.Write(hdr[:]); err != nil {
			_ = f.Close()
			return nil, fmt.Errorf("historystore: write wal header: %w", err)
		}
		w.offset = walHeaderSize
		return w, nil
	}

	// Existing file: validate header and all frames, and rebuild dedup index.
	if _, _, err := scanWALReader(f, func(_ Cursor, records []Observation) bool {
		for _, r := range records {
			w.seen.add(r.Session, r.Seq)
		}
		return true
	}); err != nil {
		_ = f.Close()
		return nil, err
	}
	off, err := f.Seek(0, io.SeekEnd)
	if err != nil {
		_ = f.Close()
		return nil, err
	}
	w.offset = off
	return w, nil
}

func appendWALStr16(b []byte, s string) []byte {
	n := len(s)
	b = append(b, byte(n), byte(n>>8))
	return append(b, s...)
}

func (w *walWriter) appendBatch(batch []Observation, cursor Cursor) ([]Observation, error) {
	// Validate entire batch before writing a single byte (atomic rollback contract).
	if len(cursor.Session) > math.MaxUint16 {
		return nil, fmt.Errorf("historystore: journal cursor session too long")
	}
	for _, o := range batch {
		if o.Seq > math.MaxInt64 {
			return nil, ErrCursorRange
		}
		if len(o.Session) > math.MaxUint16 || len(o.Kind) > math.MaxUint16 || len(o.FlowKey) > math.MaxUint16 {
			return nil, fmt.Errorf("historystore: journal record field too long")
		}
	}

	// Build frame in reusable buffer: [12B frame header][payload].
	b := w.buf[:0]
	b = append(b, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0) // placeholder for 12B frame header
	b = appendWALStr16(b, cursor.Session)
	b = binary.LittleEndian.AppendUint64(b, cursor.Seq)
	countOff := len(b)
	b = append(b, 0, 0, 0, 0) // placeholder for recordCount

	// Track duplicates both against prior frames and within this batch.
	var written uint32
	var committed []Observation
	if len(batch) > 0 {
		committed = make([]Observation, 0, len(batch))
	}
	var batchSeen map[Cursor]struct{}
	if len(batch) > 1 {
		batchSeen = make(map[Cursor]struct{}, len(batch))
	}
	for _, o := range batch {
		if w.seen.has(o.Session, o.Seq) {
			continue
		}
		if batchSeen != nil {
			key := Cursor{Session: o.Session, Seq: o.Seq}
			if _, dup := batchSeen[key]; dup {
				continue
			}
			batchSeen[key] = struct{}{}
		}
		b = appendWALStr16(b, o.Session)
		b = binary.LittleEndian.AppendUint64(b, o.Seq)
		b = binary.LittleEndian.AppendUint64(b, uint64(o.AtMs))
		b = appendWALStr16(b, o.Kind)
		b = appendWALStr16(b, o.FlowKey)
		b = binary.LittleEndian.AppendUint32(b, uint32(len(o.Body)))
		b = append(b, o.Body...)
		committed = append(committed, o)
		written++
	}
	binary.LittleEndian.PutUint32(b[countOff:countOff+4], written)

	payload := b[walFrameHdrSize:]
	if len(payload) > walMaxPayload {
		return nil, fmt.Errorf("historystore: journal batch exceeds frame limit")
	}
	binary.LittleEndian.PutUint32(b[0:4], walFrameMagic)
	binary.LittleEndian.PutUint32(b[4:8], uint32(len(payload)))
	binary.LittleEndian.PutUint32(b[8:12], crc32.Checksum(payload, crc32cTable))
	w.buf = b

	n, err := w.f.Write(b)
	if err != nil || n != len(b) {
		_ = w.f.Truncate(w.offset)
		_, _ = w.f.Seek(w.offset, io.SeekStart)
		if err != nil {
			return nil, fmt.Errorf("historystore: journal wal append: %w", err)
		}
		return nil, fmt.Errorf("historystore: journal wal short write")
	}
	w.offset += int64(n)
	for _, o := range committed {
		w.seen.add(o.Session, o.Seq)
	}
	return committed, nil
}

func (w *walWriter) Close() error {
	if w == nil || w.f == nil {
		return nil
	}
	err := w.f.Close()
	w.f = nil
	return err
}

func scanWALFile(path string, owner uint32, onFrame func(Cursor, []Observation) bool) (bool, Cursor, error) {
	return scanWALFileFrom(path, owner, 0, func(_ int64, _ int64, cur Cursor, recs []Observation) bool {
		if onFrame == nil {
			return true
		}
		return onFrame(cur, recs)
	})
}

// scanWALFileFrom scans a binary WAL file starting at startOffset (0 validates the 16-byte header
// and starts at walHeaderSize; >= walHeaderSize seeks directly to startOffset).
// onFrame receives (frameStartOffset, frameEndOffset, cursor, records).
func scanWALFileFrom(
	path string,
	owner uint32,
	startOffset int64,
	onFrame func(frameStart, frameEnd int64, cur Cursor, recs []Observation) bool,
) (bool, Cursor, error) {
	exists, err := guardExisting(path, owner)
	if err != nil || !exists {
		return false, Cursor{}, err
	}
	info, err := os.Stat(path)
	if err != nil {
		return false, Cursor{}, err
	}
	if info.Size() == 0 {
		return false, Cursor{}, nil
	}
	f, err := os.OpenFile(path, os.O_RDONLY|syscall.O_NOFOLLOW, 0)
	if err != nil {
		return false, Cursor{}, err
	}
	defer func() { _ = f.Close() }()
	fInfo, err := f.Stat()
	if err != nil {
		return false, Cursor{}, err
	}
	if err := checkInfo(fInfo, owner); err != nil {
		return false, Cursor{}, err
	}
	if startOffset >= walHeaderSize {
		if _, err := f.Seek(startOffset, io.SeekStart); err != nil {
			return false, Cursor{}, err
		}
		return scanWALFrames(f, startOffset, onFrame)
	}
	return scanWALReaderWithOffsets(f, onFrame)
}

func scanWALReader(r io.Reader, onFrame func(Cursor, []Observation) bool) (bool, Cursor, error) {
	return scanWALReaderWithOffsets(r, func(_ int64, _ int64, cur Cursor, recs []Observation) bool {
		if onFrame == nil {
			return true
		}
		return onFrame(cur, recs)
	})
}

func scanWALReaderWithOffsets(
	r io.Reader,
	onFrame func(frameStart, frameEnd int64, cur Cursor, recs []Observation) bool,
) (bool, Cursor, error) {
	br := bufio.NewReaderSize(r, 64<<10)
	var hdr [walHeaderSize]byte
	if _, err := io.ReadFull(br, hdr[:]); err != nil {
		return false, Cursor{}, walCorrupt("truncated header")
	}
	if string(hdr[0:8]) != string(walMagic[:]) {
		return false, Cursor{}, walCorrupt("bad magic")
	}
	if ver := binary.LittleEndian.Uint32(hdr[8:12]); ver != walVersion {
		return false, Cursor{}, ErrSchemaVersion
	}
	return scanWALBufferedFrames(br, walHeaderSize, onFrame)
}

func scanWALFrames(
	r io.Reader,
	startOffset int64,
	onFrame func(frameStart, frameEnd int64, cur Cursor, recs []Observation) bool,
) (bool, Cursor, error) {
	return scanWALBufferedFrames(bufio.NewReaderSize(r, 64<<10), startOffset, onFrame)
}

func scanWALBufferedFrames(
	br *bufio.Reader,
	offset int64,
	onFrame func(frameStart, frameEnd int64, cur Cursor, recs []Observation) bool,
) (bool, Cursor, error) {
	var frameHdr [walFrameHdrSize]byte
	var payloadBuf []byte
	var hasCursor bool
	var lastCursor Cursor

	for {
		frameStart := offset
		_, err := io.ReadFull(br, frameHdr[:])
		if errors.Is(err, io.EOF) {
			return hasCursor, lastCursor, nil
		}
		if err != nil {
			return false, Cursor{}, walCorrupt("truncated frame header")
		}
		if frameHdr == ([walFrameHdrSize]byte{}) {
			// Clean EOF at preallocated/zero-padded tail.
			return hasCursor, lastCursor, nil
		}
		if binary.LittleEndian.Uint32(frameHdr[0:4]) != walFrameMagic {
			return false, Cursor{}, walCorrupt("bad frame magic")
		}
		pLen := binary.LittleEndian.Uint32(frameHdr[4:8])
		wantCRC := binary.LittleEndian.Uint32(frameHdr[8:12])
		if pLen == 0 || pLen > walMaxPayload {
			return false, Cursor{}, walCorrupt("invalid payload length")
		}
		if cap(payloadBuf) < int(pLen) {
			payloadBuf = make([]byte, pLen)
		} else {
			payloadBuf = payloadBuf[:pLen]
		}
		if _, err := io.ReadFull(br, payloadBuf); err != nil {
			return false, Cursor{}, walCorrupt("truncated frame payload")
		}
		if crc32.Checksum(payloadBuf, crc32cTable) != wantCRC {
			return false, Cursor{}, walCorrupt("crc mismatch")
		}
		cur, recs, err := decodeWALFrame(payloadBuf)
		if err != nil {
			return false, Cursor{}, err
		}
		offset = frameStart + walFrameHdrSize + int64(pLen)
		hasCursor = true
		lastCursor = cur
		if onFrame != nil && !onFrame(frameStart, offset, cur, recs) {
			return hasCursor, lastCursor, nil
		}
	}
}

func decodeWALFrame(p []byte) (Cursor, []Observation, error) {
	off := 0
	readStr16 := func() (string, bool) {
		if off+2 > len(p) {
			return "", false
		}
		n := int(binary.LittleEndian.Uint16(p[off : off+2]))
		off += 2
		if off+n > len(p) {
			return "", false
		}
		s := string(p[off : off+n])
		off += n
		return s, true
	}
	readU64 := func() (uint64, bool) {
		if off+8 > len(p) {
			return 0, false
		}
		v := binary.LittleEndian.Uint64(p[off : off+8])
		off += 8
		return v, true
	}
	readU32 := func() (uint32, bool) {
		if off+4 > len(p) {
			return 0, false
		}
		v := binary.LittleEndian.Uint32(p[off : off+4])
		off += 4
		return v, true
	}

	curSess, ok := readStr16()
	if !ok {
		return Cursor{}, nil, walCorrupt("bad cursor session")
	}
	curSeq, ok := readU64()
	if !ok {
		return Cursor{}, nil, walCorrupt("bad cursor seq")
	}
	recCount, ok := readU32()
	if !ok || recCount > 1<<20 {
		return Cursor{}, nil, walCorrupt("bad record count")
	}
	var recs []Observation
	if recCount > 0 {
		recs = make([]Observation, recCount)
	}
	for i := uint32(0); i < recCount; i++ {
		sess, ok := readStr16()
		if !ok {
			return Cursor{}, nil, walCorrupt("bad record session")
		}
		seq, ok := readU64()
		if !ok {
			return Cursor{}, nil, walCorrupt("bad record seq")
		}
		atMs, ok := readU64()
		if !ok {
			return Cursor{}, nil, walCorrupt("bad record at_ms")
		}
		kind, ok := readStr16()
		if !ok {
			return Cursor{}, nil, walCorrupt("bad record kind")
		}
		flowKey, ok := readStr16()
		if !ok {
			return Cursor{}, nil, walCorrupt("bad record flow_key")
		}
		bodyLen, ok := readU32()
		if !ok || off+int(bodyLen) > len(p) {
			return Cursor{}, nil, walCorrupt("bad record body")
		}
		body := make([]byte, bodyLen)
		copy(body, p[off:off+int(bodyLen)])
		off += int(bodyLen)
		recs[i] = Observation{
			Session: sess,
			Seq:     seq,
			AtMs:    int64(atMs),
			Kind:    kind,
			FlowKey: flowKey,
			Body:    body,
		}
	}
	if off != len(p) {
		return Cursor{}, nil, walCorrupt("trailing frame bytes")
	}
	return Cursor{Session: curSess, Seq: curSeq}, recs, nil
}
