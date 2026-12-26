//go:build darwin

package shmring

import (
	"encoding/binary"
	"errors"
	"fmt"
	"hash/fnv"
	"os"
	"path/filepath"
	"sync/atomic"
	"syscall"
	"unsafe"
)

const (
	// LiveShmPageSize is one fixed 4 KiB Apple Silicon / POSIX shared page.
	LiveShmPageSize = 4096

	// LiveShmMagic identifies the v1 binary ABI ("PAXLIVE1").
	LiveShmMagic uint64 = 0x5041584C49564531

	// LiveShmMaxRoutes bounds per-outbound counters inside the 4 KiB page.
	LiveShmMaxRoutes = 64

	liveShmHeaderSize = 128
	liveShmSlotSize   = 48

	LiveStatusOff      uint32 = 0
	LiveStatusStarting uint32 = 1
	LiveStatusStarted  uint32 = 2
	LiveStatusDegraded uint32 = 3
	LiveStatusFatal    uint32 = 4

	LiveFlagConnsKnown uint32 = 1 << 0
	LiveFlagHasProblem uint32 = 1 << 1
	LiveFlagPaused     uint32 = 1 << 2
)

// LiveRouteSlot is one fixed 48-byte outbound counter slot inside live.shm.
type LiveRouteSlot struct {
	Tag      string
	Upload   uint64
	Download uint64
	RttMs    uint32
	Flags    uint32
}

// LiveScalarSnapshot is the consistent scalar state published into 4KB live.shm.
type LiveScalarSnapshot struct {
	UpdatedMs         int64
	Status            uint32
	Flags             uint32
	SessionHash       uint64
	SelectedRouteHash uint64
	ActiveConns       uint64
	UploadTotal       uint64
	DownloadTotal     uint64
	ProxyUpload       uint64
	ProxyDownload     uint64
	DirectUpload      uint64
	DirectDownload    uint64
	UploadBps         uint64
	DownloadBps       uint64
	Routes            []LiveRouteSlot
}

// LiveShmHash computes the deterministic 64-bit FNV-1a tag/session hash shared by Go and Swift.
func LiveShmHash(s string) uint64 {
	if s == "" {
		return 0
	}
	h := fnv.New64a()
	_, _ = h.Write([]byte(s))
	return h.Sum64()
}

// LiveShm is a single-writer, lock-free Seqlock 4 KiB shared-memory page.
// pax-engine writes updates with 2 atomic stores (~3 ns, 0 syscalls); PaxMenu and
// Pax Connect UI map the page read-only (~15 ns, 0 wakeups when idle).
type LiveShm struct {
	path string
	file *os.File
	mem  []byte
}

// CreateLiveShm opens or creates the 4 KiB MAP_SHARED scalar page at path,
// setting mode 0600 and fchown(ownerUID) when running as root.
func CreateLiveShm(path string, ownerUID uint32) (*LiveShm, error) {
	if !filepath.IsAbs(path) {
		return nil, fmt.Errorf("shmring: live.shm path must be absolute: %q", path)
	}
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return nil, err
	}
	if os.Geteuid() == 0 && ownerUID != 0 {
		_ = os.Chown(filepath.Dir(path), int(ownerUID), -1)
	}
	fd, err := syscall.Open(path, syscall.O_RDWR|syscall.O_CREAT|syscall.O_NOFOLLOW|syscall.O_CLOEXEC, 0600)
	if err != nil {
		return nil, fmt.Errorf("shmring: open live.shm: %w", err)
	}
	f := os.NewFile(uintptr(fd), path)
	if err := f.Chmod(0600); err != nil {
		_ = f.Close()
		return nil, err
	}
	if os.Geteuid() == 0 && ownerUID != 0 {
		if err := f.Chown(int(ownerUID), -1); err != nil {
			_ = f.Close()
			return nil, err
		}
	}
	if err := f.Truncate(LiveShmPageSize); err != nil {
		_ = f.Close()
		return nil, err
	}
	mem, err := syscall.Mmap(int(f.Fd()), 0, LiveShmPageSize, syscall.PROT_READ|syscall.PROT_WRITE, syscall.MAP_SHARED)
	if err != nil {
		_ = f.Close()
		return nil, fmt.Errorf("shmring: mmap live.shm: %w", err)
	}
	clear(mem)
	binary.LittleEndian.PutUint64(mem[0:8], LiveShmMagic)
	return &LiveShm{path: path, file: f, mem: mem}, nil
}

// OpenLiveShmReadOnly maps an existing 4 KiB live.shm page read-only.
func OpenLiveShmReadOnly(path string) (*LiveShm, error) {
	fd, err := syscall.Open(path, syscall.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_CLOEXEC, 0)
	if err != nil {
		return nil, err
	}
	f := os.NewFile(uintptr(fd), path)
	mem, err := syscall.Mmap(int(f.Fd()), 0, LiveShmPageSize, syscall.PROT_READ, syscall.MAP_SHARED)
	if err != nil {
		_ = f.Close()
		return nil, err
	}
	if binary.LittleEndian.Uint64(mem[0:8]) != LiveShmMagic {
		_ = syscall.Munmap(mem)
		_ = f.Close()
		return nil, errors.New("shmring: invalid live.shm magic")
	}
	return &LiveShm{path: path, file: f, mem: mem}, nil
}

func (l *LiveShm) seqPtr() *uint64 {
	return (*uint64)(unsafe.Pointer(&l.mem[8]))
}

func (l *LiveShm) u64Ptr(off int) *uint64 {
	return (*uint64)(unsafe.Pointer(&l.mem[off]))
}

func (l *LiveShm) u32Ptr(off int) *uint32 {
	return (*uint32)(unsafe.Pointer(&l.mem[off]))
}

// Write publishes snap atomically using a Seqlock (odd seq during write, even when consistent).
// Uses atomic.AddUint64 (ARM64 LDADDAL full acq+rel barrier) on entry so payload stores cannot
// reorder before the odd sequence mark, and atomic.StoreUint64 (STLR) on exit to publish.
func (l *LiveShm) Write(snap LiveScalarSnapshot) {
	if l == nil || len(l.mem) < LiveShmPageSize {
		return
	}
	seqPtr := l.seqPtr()
	cur := atomic.LoadUint64(seqPtr)
	if cur&1 != 0 {
		cur = atomic.AddUint64(seqPtr, 1)
	}
	// Mark write in progress (odd) with full acquire+release barrier.
	odd := atomic.AddUint64(seqPtr, 1)

	m := l.mem
	atomic.StoreUint64(l.u64Ptr(16), uint64(snap.UpdatedMs))
	atomic.StoreUint32(l.u32Ptr(24), snap.Status)
	atomic.StoreUint32(l.u32Ptr(28), snap.Flags)
	atomic.StoreUint64(l.u64Ptr(32), snap.SessionHash)
	atomic.StoreUint64(l.u64Ptr(40), snap.SelectedRouteHash)
	atomic.StoreUint64(l.u64Ptr(48), snap.ActiveConns)

	nRoutes := len(snap.Routes)
	if nRoutes > LiveShmMaxRoutes {
		nRoutes = LiveShmMaxRoutes
	}
	atomic.StoreUint32(l.u32Ptr(56), uint32(nRoutes))
	atomic.StoreUint32(l.u32Ptr(60), 0)

	atomic.StoreUint64(l.u64Ptr(64), snap.UploadTotal)
	atomic.StoreUint64(l.u64Ptr(72), snap.DownloadTotal)
	atomic.StoreUint64(l.u64Ptr(80), snap.ProxyUpload)
	atomic.StoreUint64(l.u64Ptr(88), snap.ProxyDownload)
	atomic.StoreUint64(l.u64Ptr(96), snap.DirectUpload)
	atomic.StoreUint64(l.u64Ptr(104), snap.DirectDownload)
	atomic.StoreUint64(l.u64Ptr(112), snap.UploadBps)
	atomic.StoreUint64(l.u64Ptr(120), snap.DownloadBps)

	for i := 0; i < nRoutes; i++ {
		r := snap.Routes[i]
		off := liveShmHeaderSize + i*liveShmSlotSize
		atomic.StoreUint64(l.u64Ptr(off), LiveShmHash(r.Tag))
		atomic.StoreUint64(l.u64Ptr(off+8), r.Upload)
		atomic.StoreUint64(l.u64Ptr(off+16), r.Download)
		atomic.StoreUint32(l.u32Ptr(off+24), r.RttMs)
		atomic.StoreUint32(l.u32Ptr(off+28), r.Flags)
		clear(m[off+32 : off+48])
		copy(m[off+32:off+48], r.Tag)
	}

	// Publish consistent snapshot (even) with release semantics.
	atomic.StoreUint64(seqPtr, odd+1)
}

// Read captures a consistent snapshot via Seqlock verification.
// Uses Load-Acquire (LDAR) for seq and aligned scalar fields so ARM64 cannot reorder
// payload loads past the closing s2 verification load.
func (l *LiveShm) Read() (LiveScalarSnapshot, bool) {
	if l == nil || len(l.mem) < LiveShmPageSize {
		return LiveScalarSnapshot{}, false
	}
	m := l.mem
	if atomic.LoadUint64(l.u64Ptr(0)) != LiveShmMagic {
		return LiveScalarSnapshot{}, false
	}
	seqPtr := l.seqPtr()
	for attempt := 0; attempt < 8; attempt++ {
		s1 := atomic.LoadUint64(seqPtr)
		if s1&1 != 0 {
			continue
		}
		var out LiveScalarSnapshot
		out.UpdatedMs = int64(atomic.LoadUint64(l.u64Ptr(16)))
		out.Status = atomic.LoadUint32(l.u32Ptr(24))
		out.Flags = atomic.LoadUint32(l.u32Ptr(28))
		out.SessionHash = atomic.LoadUint64(l.u64Ptr(32))
		out.SelectedRouteHash = atomic.LoadUint64(l.u64Ptr(40))
		out.ActiveConns = atomic.LoadUint64(l.u64Ptr(48))
		nRoutes := int(atomic.LoadUint32(l.u32Ptr(56)))
		if nRoutes > LiveShmMaxRoutes {
			nRoutes = LiveShmMaxRoutes
		}
		out.UploadTotal = atomic.LoadUint64(l.u64Ptr(64))
		out.DownloadTotal = atomic.LoadUint64(l.u64Ptr(72))
		out.ProxyUpload = atomic.LoadUint64(l.u64Ptr(80))
		out.ProxyDownload = atomic.LoadUint64(l.u64Ptr(88))
		out.DirectUpload = atomic.LoadUint64(l.u64Ptr(96))
		out.DirectDownload = atomic.LoadUint64(l.u64Ptr(104))
		out.UploadBps = atomic.LoadUint64(l.u64Ptr(112))
		out.DownloadBps = atomic.LoadUint64(l.u64Ptr(120))
		if nRoutes > 0 {
			out.Routes = make([]LiveRouteSlot, nRoutes)
			for i := 0; i < nRoutes; i++ {
				off := liveShmHeaderSize + i*liveShmSlotSize
				tagEnd := off + 32
				for tagEnd < off+48 && m[tagEnd] != 0 {
					tagEnd++
				}
				out.Routes[i] = LiveRouteSlot{
					Tag:      string(m[off+32 : tagEnd]),
					Upload:   atomic.LoadUint64(l.u64Ptr(off + 8)),
					Download: atomic.LoadUint64(l.u64Ptr(off + 16)),
					RttMs:    atomic.LoadUint32(l.u32Ptr(off + 24)),
					Flags:    atomic.LoadUint32(l.u32Ptr(off + 28)),
				}
			}
		}
		s2 := atomic.LoadUint64(seqPtr)
		if s1 == s2 {
			return out, true
		}
	}
	return LiveScalarSnapshot{}, false
}

// Close unmaps the shared page and closes its file descriptor.
func (l *LiveShm) Close() error {
	if l == nil {
		return nil
	}
	var err error
	if l.mem != nil {
		err = syscall.Munmap(l.mem)
		l.mem = nil
	}
	if l.file != nil {
		if ferr := l.file.Close(); ferr != nil && err == nil {
			err = ferr
		}
		l.file = nil
	}
	return err
}
