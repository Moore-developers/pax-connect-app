package siteicon

import (
	"crypto/rand"
	"crypto/sha256"
	"encoding/binary"
	"errors"
	"os"
	"path/filepath"
	"sync/atomic"
	"syscall"
	"time"
	"unsafe"
)

const (
	atlasMagic         uint64 = 0x314E4F4349584150 // "PAXICON1" little-endian
	atlasVersion       uint32 = 4
	atlasHeaderBytes          = 16384 // 1 Apple Silicon VM page
	atlasTableSlots           = 2048  // power of 2
	atlasSlotBytes            = 32
	atlasTableBytes           = atlasTableSlots * atlasSlotBytes // 65536
	atlasArenaSlots           = 1024
	atlasPixelBytes           = 64 * 64 * 4 // 16384 (BGRA8888 premultipliedFirst)
	atlasTableOffset          = atlasHeaderBytes
	atlasArenaOffset          = atlasHeaderBytes + atlasTableBytes
	atlasTotalBytes           = atlasArenaOffset + atlasArenaSlots*atlasPixelBytes

	atlasStateEmpty       uint32 = 0
	atlasStateReady       uint32 = 1
	atlasStateUnavailable uint32 = 2
)

const (
	hdrOffMagic      = 0
	hdrOffVersion    = 8
	hdrOffTableCap   = 12
	hdrOffArenaCap   = 16
	hdrOffPixelBytes = 20
	hdrOffGeneration = 24
	hdrOffSeed0      = 32
	hdrOffSeed1      = 40
	hdrOffNextArena  = 48
)

const (
	slotOffSeq     = 0
	slotOffState   = 4
	slotOffKeyHi   = 8
	slotOffKeyLo   = 16
	slotOffExpires = 24
	slotOffArena   = 28
)

// AtlasFileName is the single private mmap file shared read-only with the App.
const AtlasFileName = "site_icons.atlas"

type atlas struct {
	file *os.File
	data []byte
	path string
}

func openAtlas(dir string, owner uint32) (*atlas, error) {
	path := filepath.Join(dir, AtlasFileName)
	fd, err := syscall.Open(path, syscall.O_RDWR|syscall.O_CREAT|syscall.O_NOFOLLOW, 0600)
	if err != nil {
		return nil, err
	}
	f := os.NewFile(uintptr(fd), path)
	var st syscall.Stat_t
	if err := syscall.Fstat(fd, &st); err != nil {
		_ = f.Close()
		return nil, err
	}
	if st.Mode&syscall.S_IFMT != syscall.S_IFREG || st.Uid != owner {
		_ = f.Close()
		return nil, errors.New("icon_atlas_ownership")
	}
	if st.Mode&0077 != 0 {
		_ = syscall.Fchmod(fd, 0600)
	}
	fresh := st.Size != atlasTotalBytes
	if fresh {
		if err := syscall.Ftruncate(fd, atlasTotalBytes); err != nil {
			_ = f.Close()
			return nil, err
		}
	}
	data, err := syscall.Mmap(fd, 0, atlasTotalBytes, syscall.PROT_READ|syscall.PROT_WRITE, syscall.MAP_SHARED)
	if err != nil {
		_ = f.Close()
		return nil, err
	}
	a := &atlas{file: f, data: data, path: path}
	if fresh || !a.headerValid() {
		a.reset(0)
	}
	return a, nil
}

func (a *atlas) headerValid() bool {
	if len(a.data) < atlasTotalBytes {
		return false
	}
	return binary.LittleEndian.Uint64(a.data[hdrOffMagic:]) == atlasMagic &&
		binary.LittleEndian.Uint32(a.data[hdrOffVersion:]) == atlasVersion &&
		binary.LittleEndian.Uint32(a.data[hdrOffTableCap:]) == atlasTableSlots &&
		binary.LittleEndian.Uint32(a.data[hdrOffArenaCap:]) == atlasArenaSlots &&
		binary.LittleEndian.Uint32(a.data[hdrOffPixelBytes:]) == atlasPixelBytes
}

func (a *atlas) generation() uint64 {
	return atomic.LoadUint64((*uint64)(unsafe.Pointer(&a.data[hdrOffGeneration])))
}

func (a *atlas) setGeneration(gen uint64) {
	atomic.StoreUint64((*uint64)(unsafe.Pointer(&a.data[hdrOffGeneration])), gen)
}

func (a *atlas) seeds() (uint64, uint64) {
	s0 := atomic.LoadUint64((*uint64)(unsafe.Pointer(&a.data[hdrOffSeed0])))
	s1 := atomic.LoadUint64((*uint64)(unsafe.Pointer(&a.data[hdrOffSeed1])))
	return s0, s1
}

func (a *atlas) hashKey(host string) (uint64, uint64) {
	s0, s1 := a.seeds()
	var buf [16]byte
	binary.LittleEndian.PutUint64(buf[0:8], s0)
	binary.LittleEndian.PutUint64(buf[8:16], s1)
	h := sha256.New()
	h.Write(buf[:])
	h.Write([]byte(host))
	sum := h.Sum(nil)
	return binary.LittleEndian.Uint64(sum[0:8]), binary.LittleEndian.Uint64(sum[8:16])
}

func (a *atlas) reset(generation uint64) {
	// Publish new generation first so concurrent readers immediately see invalidation.
	used := int(binary.LittleEndian.Uint32(a.data[hdrOffNextArena:]))
	if used > atlasArenaSlots {
		used = atlasArenaSlots
	}
	a.setGeneration(generation)
	var rnd [16]byte
	_, _ = rand.Read(rnd[:])
	atomic.StoreUint64((*uint64)(unsafe.Pointer(&a.data[hdrOffSeed0])), binary.LittleEndian.Uint64(rnd[0:8]))
	atomic.StoreUint64((*uint64)(unsafe.Pointer(&a.data[hdrOffSeed1])), binary.LittleEndian.Uint64(rnd[8:16]))
	clear(a.data[atlasTableOffset : atlasTableOffset+atlasTableBytes])
	binary.LittleEndian.PutUint32(a.data[hdrOffNextArena:], 0)
	binary.LittleEndian.PutUint32(a.data[hdrOffVersion:], atlasVersion)
	binary.LittleEndian.PutUint32(a.data[hdrOffTableCap:], atlasTableSlots)
	binary.LittleEndian.PutUint32(a.data[hdrOffArenaCap:], atlasArenaSlots)
	binary.LittleEndian.PutUint32(a.data[hdrOffPixelBytes:], atlasPixelBytes)
	binary.LittleEndian.PutUint64(a.data[hdrOffMagic:], atlasMagic)
	// Only zero actually allocated arena pages so the sparse file stays tiny on APFS.
	if used > 0 {
		clear(a.data[atlasArenaOffset : atlasArenaOffset+used*atlasPixelBytes])
	}
}

func (a *atlas) put(host string, state uint32, expires time.Time, bgra []byte) {
	if a == nil || len(a.data) < atlasTotalBytes {
		return
	}
	keyHi, keyLo := a.hashKey(host)
	idx := int(keyHi & (atlasTableSlots - 1))
	targetIdx := -1
	existingArena := uint32(0)
	hasArena := false

	for probe := 0; probe < 64; probe++ {
		i := (idx + probe) & (atlasTableSlots - 1)
		off := atlasTableOffset + i*atlasSlotBytes
		st := binary.LittleEndian.Uint32(a.data[off+slotOffState:])
		if st == atlasStateEmpty {
			if targetIdx == -1 {
				targetIdx = i
			}
			break
		}
		kHi := binary.LittleEndian.Uint64(a.data[off+slotOffKeyHi:])
		kLo := binary.LittleEndian.Uint64(a.data[off+slotOffKeyLo:])
		if kHi == keyHi && kLo == keyLo {
			targetIdx = i
			if st == atlasStateReady {
				existingArena = binary.LittleEndian.Uint32(a.data[off+slotOffArena:])
				hasArena = existingArena < atlasArenaSlots
			}
			break
		}
		if targetIdx == -1 {
			exp := binary.LittleEndian.Uint32(a.data[off+slotOffExpires:])
			if int64(exp) <= time.Now().Unix() {
				targetIdx = i
			}
		}
	}
	if targetIdx == -1 {
		targetIdx = idx
	}

	off := atlasTableOffset + targetIdx*atlasSlotBytes
	seqPtr := (*uint32)(unsafe.Pointer(&a.data[off+slotOffSeq]))
	seq := atomic.LoadUint32(seqPtr)
	if seq%2 == 1 {
		seq++
	}
	// Mark slot as being updated (odd seqlock).
	atomic.StoreUint32(seqPtr, seq+1)

	arenaSlot := existingArena
	if state == atlasStateReady && len(bgra) == atlasPixelBytes {
		if !hasArena {
			next := binary.LittleEndian.Uint32(a.data[hdrOffNextArena:])
			arenaSlot = next % atlasArenaSlots
			binary.LittleEndian.PutUint32(a.data[hdrOffNextArena:], next+1)
		}
		arenaOff := atlasArenaOffset + int(arenaSlot)*atlasPixelBytes
		copy(a.data[arenaOff:arenaOff+atlasPixelBytes], bgra)
	}

	binary.LittleEndian.PutUint32(a.data[off+slotOffState:], state)
	binary.LittleEndian.PutUint64(a.data[off+slotOffKeyHi:], keyHi)
	binary.LittleEndian.PutUint64(a.data[off+slotOffKeyLo:], keyLo)
	expUnix := uint32(0)
	if u := expires.Unix(); u > 0 {
		expUnix = uint32(u)
	}
	binary.LittleEndian.PutUint32(a.data[off+slotOffExpires:], expUnix)
	binary.LittleEndian.PutUint32(a.data[off+slotOffArena:], arenaSlot)

	// Publish update (even seqlock).
	atomic.StoreUint32(seqPtr, seq+2)
}

func (a *atlas) get(host string, now time.Time) (state uint32, expires time.Time, bgra []byte, ok bool) {
	if a == nil || len(a.data) < atlasTotalBytes {
		return 0, time.Time{}, nil, false
	}
	keyHi, keyLo := a.hashKey(host)
	idx := int(keyHi & (atlasTableSlots - 1))
	nowUnix := now.Unix()
	for probe := 0; probe < 64; probe++ {
		i := (idx + probe) & (atlasTableSlots - 1)
		off := atlasTableOffset + i*atlasSlotBytes
		st := binary.LittleEndian.Uint32(a.data[off+slotOffState:])
		if st == atlasStateEmpty {
			return 0, time.Time{}, nil, false
		}
		kHi := binary.LittleEndian.Uint64(a.data[off+slotOffKeyHi:])
		kLo := binary.LittleEndian.Uint64(a.data[off+slotOffKeyLo:])
		if kHi == keyHi && kLo == keyLo {
			expUnix := int64(binary.LittleEndian.Uint32(a.data[off+slotOffExpires:]))
			if expUnix <= nowUnix {
				return 0, time.Time{}, nil, false
			}
			exp := time.Unix(expUnix, 0)
			if st == atlasStateReady {
				arenaSlot := binary.LittleEndian.Uint32(a.data[off+slotOffArena:])
				if arenaSlot >= atlasArenaSlots {
					return 0, time.Time{}, nil, false
				}
				arenaOff := atlasArenaOffset + int(arenaSlot)*atlasPixelBytes
				pix := make([]byte, atlasPixelBytes)
				copy(pix, a.data[arenaOff:arenaOff+atlasPixelBytes])
				return st, exp, pix, true
			}
			return st, exp, nil, true
		}
	}
	return 0, time.Time{}, nil, false
}

func (a *atlas) close() {
	if a == nil {
		return
	}
	if a.data != nil {
		_ = syscall.Munmap(a.data)
		a.data = nil
	}
	if a.file != nil {
		_ = a.file.Close()
		a.file = nil
	}
}
