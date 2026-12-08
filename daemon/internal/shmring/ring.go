package shmring

import (
	"encoding/binary"
	"errors"
	"os"
	"sync/atomic"
	"unsafe"

	"golang.org/x/sys/unix"
	"pax-connect/daemon/internal/config"
)

const (
	// DefaultCapacity is 4 MiB of circular data space (must be a power of 2).
	DefaultCapacity = 4 << 20
	headerSize      = 256
	ringVersion     = 1
	skipMarker      = 0xFFFFFFFF
	maxFramePayload = 256 << 10
)

var (
	ringMagic          = [8]byte{'P', 'A', 'X', 'R', 'I', 'N', 'G', '1'}
	ErrInvalidRing     = errors.New("shmring: invalid shared memory ring")
	ErrFrameTooLarge   = errors.New("shmring: frame exceeds ring limit")
	ErrCorruptEncoding = errors.New("shmring: corrupt observation frame")
)

// header sits at offset 0 of the mmap region (256 bytes, cache-line separated).
type header struct {
	magic      [8]byte
	version    uint32
	capacity   uint32
	overruns   atomic.Uint64
	collecting atomic.Uint32
	_          [36]byte

	// Cache line 1: written exclusively by producer, read by consumer.
	writePos atomic.Uint64
	_        [56]byte

	// Cache line 2: written exclusively by consumer, read by producer.
	readPos atomic.Uint64
	_       [56]byte

	// Cache line 3: reserved.
	_ [64]byte
}

// Ring is a lock-free SPSC shared-memory ring buffer backed by an unlinked mmap'd file.
// One goroutine in the producer process calls Write*; one goroutine in the consumer
// process calls Read*.
type Ring struct {
	fd             int
	raw            []byte
	hdr            *header
	data           []byte
	mask           uint64
	cap            uint64
	cachedWritePos uint64
	cachedReadPos  uint64
	scratch        []byte
	closed         bool
}

// Create allocates a new shared-memory ring backed by an unlinked 0600 file.
// The caller may pass Ring.FD() to another process via SCM_RIGHTS.
func Create(dir string, capacity uint32) (*Ring, error) {
	if capacity == 0 {
		capacity = DefaultCapacity
	}
	if capacity < 4096 || (capacity&(capacity-1)) != 0 {
		return nil, ErrInvalidRing
	}
	f, err := os.CreateTemp(dir, "pax-ring-*")
	if err != nil {
		return nil, err
	}
	path := f.Name()
	// Unlink immediately so the OS reclaims the backing storage once all fds close.
	_ = os.Remove(path)
	if err := f.Chmod(0600); err != nil {
		_ = f.Close()
		return nil, err
	}
	totalSize := int64(headerSize) + int64(capacity)
	if err := f.Truncate(totalSize); err != nil {
		_ = f.Close()
		return nil, err
	}
	fd := int(f.Fd())
	dupFD, err := unix.FcntlInt(uintptr(fd), unix.F_DUPFD_CLOEXEC, 0)
	_ = f.Close()
	if err != nil {
		return nil, err
	}
	raw, err := unix.Mmap(dupFD, 0, int(totalSize), unix.PROT_READ|unix.PROT_WRITE, unix.MAP_SHARED)
	if err != nil {
		_ = unix.Close(dupFD)
		return nil, err
	}
	hdr := (*header)(unsafe.Pointer(&raw[0]))
	hdr.magic = ringMagic
	hdr.version = ringVersion
	hdr.capacity = capacity
	hdr.overruns.Store(0)
	hdr.collecting.Store(0)
	hdr.writePos.Store(0)
	hdr.readPos.Store(0)

	return &Ring{
		fd:      dupFD,
		raw:     raw,
		hdr:     hdr,
		data:    raw[headerSize:],
		mask:    uint64(capacity - 1),
		cap:     uint64(capacity),
		scratch: make([]byte, 0, 2048),
	}, nil
}

// OpenFD maps an existing shared-memory ring received via SCM_RIGHTS.
// OpenFD takes ownership of fd and closes it on error or Ring.Close().
func OpenFD(fd int) (*Ring, error) {
	var st unix.Stat_t
	if err := unix.Fstat(fd, &st); err != nil {
		_ = unix.Close(fd)
		return nil, err
	}
	if st.Size < headerSize+4096 || st.Size > headerSize+(64<<20) {
		_ = unix.Close(fd)
		return nil, ErrInvalidRing
	}
	raw, err := unix.Mmap(fd, 0, int(st.Size), unix.PROT_READ|unix.PROT_WRITE, unix.MAP_SHARED)
	if err != nil {
		_ = unix.Close(fd)
		return nil, err
	}
	hdr := (*header)(unsafe.Pointer(&raw[0]))
	if hdr.magic != ringMagic || hdr.version != ringVersion {
		_ = unix.Munmap(raw)
		_ = unix.Close(fd)
		return nil, ErrInvalidRing
	}
	capBytes := uint64(hdr.capacity)
	if capBytes < 4096 || (capBytes&(capBytes-1)) != 0 || int64(headerSize+capBytes) != st.Size {
		_ = unix.Munmap(raw)
		_ = unix.Close(fd)
		return nil, ErrInvalidRing
	}
	r := &Ring{
		fd:   fd,
		raw:  raw,
		hdr:  hdr,
		data: raw[headerSize:],
		mask: capBytes - 1,
		cap:  capBytes,
	}
	r.cachedReadPos = hdr.readPos.Load()
	r.cachedWritePos = hdr.writePos.Load()
	return r, nil
}

// FD returns the underlying shared-memory file descriptor for SCM_RIGHTS passing.
func (r *Ring) FD() int { return r.fd }

// Overruns returns the cumulative count of observations dropped due to full ring.
func (r *Ring) Overruns() uint64 { return r.hdr.overruns.Load() }

// SetCollecting updates the shared collecting flag visible to the consumer.
func (r *Ring) SetCollecting(v bool) {
	if v {
		r.hdr.collecting.Store(1)
	} else {
		r.hdr.collecting.Store(0)
	}
}

// Collecting returns the current shared collecting flag.
func (r *Ring) Collecting() bool { return r.hdr.collecting.Load() != 0 }

// Close unmaps the shared memory and closes the file descriptor.
func (r *Ring) Close() error {
	if r.closed {
		return nil
	}
	r.closed = true
	var firstErr error
	if r.raw != nil {
		if err := unix.Munmap(r.raw); err != nil {
			firstErr = err
		}
		r.raw = nil
		r.data = nil
		r.hdr = nil
	}
	if r.fd >= 0 {
		if err := unix.Close(r.fd); err != nil && firstErr == nil {
			firstErr = err
		}
		r.fd = -1
	}
	return firstErr
}

func align8(n uint64) uint64 { return (n + 7) &^ 7 }

// WriteBytes appends a single payload frame to the ring without blocking.
// Returns false (and increments overruns) if the ring lacks space.
func (r *Ring) WriteBytes(payload []byte) bool {
	if len(payload) == 0 || len(payload) > maxFramePayload {
		r.hdr.overruns.Add(1)
		return false
	}
	frameSize := align8(4 + uint64(len(payload)))
	w := r.cachedWritePos
	offset := w & r.mask
	rem := r.cap - offset

	need := frameSize
	wrap := false
	if rem < frameSize {
		// Need to place a skip marker at tail and wrap to offset 0.
		need = rem + frameSize
		wrap = true
	}

	avail := r.cap - (w - r.cachedReadPos)
	if avail < need {
		r.cachedReadPos = r.hdr.readPos.Load()
		avail = r.cap - (w - r.cachedReadPos)
		if avail < need {
			r.hdr.overruns.Add(1)
			return false
		}
	}

	if wrap {
		binary.LittleEndian.PutUint32(r.data[offset:offset+4], skipMarker)
		w += rem
		offset = 0
	}
	binary.LittleEndian.PutUint32(r.data[offset:offset+4], uint32(len(payload)))
	copy(r.data[offset+4:offset+4+uint64(len(payload))], payload)
	w += frameSize
	r.cachedWritePos = w
	r.hdr.writePos.Store(w)
	return true
}

// WriteObservation encodes and pushes one observation into the SPSC ring.
func (r *Ring) WriteObservation(o *config.Observation) bool {
	r.scratch = encodeObservation(r.scratch[:0], o)
	return r.WriteBytes(r.scratch)
}

// ReadObservations drains up to max observations from the ring into dst,
// returning the updated slice and any decode error.
func (r *Ring) ReadObservations(dst []config.Observation, max int) ([]config.Observation, error) {
	if max <= 0 {
		return dst, nil
	}
	rd := r.cachedReadPos
	wr := r.cachedWritePos
	if rd == wr {
		wr = r.hdr.writePos.Load()
		r.cachedWritePos = wr
		if rd == wr {
			return dst, nil
		}
	}

	type frameSpan struct {
		offset uint64
		length uint32
	}
	var stackSpans [256]frameSpan
	spans := stackSpans[:0]
	if max > len(stackSpans) {
		spans = make([]frameSpan, 0, max)
	}

	totalBytes := 0
	flowCount := 0
	scan := rd
	for len(spans) < max && scan < wr {
		offset := scan & r.mask
		if r.cap-offset < 4 {
			scan += r.cap - offset
			continue
		}
		n := binary.LittleEndian.Uint32(r.data[offset : offset+4])
		if n == skipMarker {
			scan += r.cap - offset
			continue
		}
		frameSize := align8(4 + uint64(n))
		if uint64(n) > maxFramePayload || offset+frameSize > r.cap || scan+frameSize > wr {
			r.cachedReadPos = wr
			r.hdr.readPos.Store(wr)
			return dst, ErrCorruptEncoding
		}
		spans = append(spans, frameSpan{offset: offset + 4, length: n})
		totalBytes += int(n)
		if n > 0 && r.data[offset+4]&flagHasFlow != 0 {
			flowCount++
		}
		scan += frameSize
	}

	if len(spans) == 0 {
		if scan != r.cachedReadPos {
			r.cachedReadPos = scan
			r.hdr.readPos.Store(scan)
		}
		return dst, nil
	}

	// Copy all frames into one contiguous immutable slab (1 alloc) and allocate
	// all FlowFact structs in one slice (1 alloc) instead of 2 allocs per event.
	slab := make([]byte, totalBytes)
	pos := 0
	for _, sp := range spans {
		pos += copy(slab[pos:], r.data[sp.offset:sp.offset+uint64(sp.length)])
	}
	r.cachedReadPos = scan
	r.hdr.readPos.Store(scan)

	blob := unsafe.String(unsafe.SliceData(slab), len(slab))
	var flows []config.FlowFact
	if flowCount > 0 {
		flows = make([]config.FlowFact, flowCount)
	}
	flowIdx := 0
	pos = 0
	for _, sp := range spans {
		end := pos + int(sp.length)
		var obs config.Observation
		var flowDst *config.FlowFact
		if sp.length > 0 && blob[pos]&flagHasFlow != 0 {
			flowDst = &flows[flowIdx]
			flowIdx++
		}
		if err := decodeObservationBlob(blob[pos:end], &obs, flowDst); err != nil {
			return dst, err
		}
		dst = append(dst, obs)
		pos = end
	}
	return dst, nil
}
