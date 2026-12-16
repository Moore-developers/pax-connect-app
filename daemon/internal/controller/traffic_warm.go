package controller

import (
	"bytes"
	"context"
	"encoding/binary"
	"os"
	"path/filepath"
	"sync"
	"time"

	"google.golang.org/protobuf/proto"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/storage"
)

const (
	trafficWarmMagic   uint64 = 0x3130575254584150 // "PAXTRW01" little-endian
	trafficWarmVersion uint32 = 1
	trafficWarmFile           = "traffic_warm.bin"
)

type trafficWarmStamp struct {
	trafficRev uint64
	deleteGen  uint64
	day        string
}

var (
	trafficWarmMu        sync.Mutex
	trafficWarmLastWrite time.Time
	trafficWarmLastStamp trafficWarmStamp
)

func (c *Controller) trafficWarmPath() (string, uint32, bool) {
	if c.history == nil || c.history.storageDirectory == "" {
		return "", 0, false
	}
	return filepath.Join(c.history.storageDirectory, "cache", trafficWarmFile), c.history.storageOwner, true
}

// StartTrafficWarmWriter writes an initial warm snapshot right after daemon startup
// (covering today's application/domain/system top 15 rows) and refreshes periodically
// so opening the App and switching to Traffic renders in ~80us with zero empty flash.
func (c *Controller) StartTrafficWarmWriter(ctx context.Context) {
	select {
	case <-ctx.Done():
		return
	case <-time.After(1500 * time.Millisecond):
	}
	c.writeTrafficWarmSnapshot(ctx)

	ticker := time.NewTicker(45 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-ticker.C:
			c.writeTrafficWarmSnapshot(ctx)
		}
	}
}

// maybeRefreshTrafficWarmAsync throttles warm snapshot updates when live today pages are queried.
func (c *Controller) maybeRefreshTrafficWarmAsync(q *pb.TrafficQuery) {
	if q == nil || q.Window != "today" || q.Direction != "all" || q.Search != "" || q.Cursor != "" {
		return
	}
	trafficWarmMu.Lock()
	if time.Since(trafficWarmLastWrite) < 15*time.Second {
		trafficWarmMu.Unlock()
		return
	}
	trafficWarmLastWrite = time.Now()
	trafficWarmMu.Unlock()
	go c.writeTrafficWarmSnapshot(context.Background())
}

func (c *Controller) removeTrafficWarmSnapshot() {
	trafficWarmMu.Lock()
	trafficWarmLastStamp = trafficWarmStamp{}
	trafficWarmMu.Unlock()
	path, _, ok := c.trafficWarmPath()
	if !ok {
		return
	}
	_ = os.Remove(path)
}

func (c *Controller) writeTrafficWarmSnapshot(ctx context.Context) {
	path, owner, ok := c.trafficWarmPath()
	if !ok || c.history == nil {
		return
	}
	c.mu.Lock()
	h := c.current.GetHistory()
	gen := h.GetLogDeletionGeneration()
	tRev := h.GetTrafficRevision()
	c.mu.Unlock()

	stamp := trafficWarmStamp{
		trafficRev: tRev,
		deleteGen:  gen,
		day:        time.Now().Format("2006-01-02"),
	}
	trafficWarmMu.Lock()
	unchanged := stamp == trafficWarmLastStamp && stamp.day != ""
	trafficWarmMu.Unlock()
	if unchanged {
		if _, err := os.Stat(path); err == nil {
			return
		}
	}

	dir := filepath.Dir(path)
	if err := storage.PreparePrivateDirectory(dir, owner); err != nil {
		return
	}

	dims := []struct {
		name  string
		group bool
	}{
		{"application", true},
		{"domain", false},
		{"system", false},
	}

	type encodedEntry struct {
		dim  string
		data []byte
	}
	entries := make([]encodedEntry, 0, len(dims))
	for _, d := range dims {
		if ctx.Err() != nil {
			return
		}
		qCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
		page, err := c.QueryTraffic(qCtx, &pb.TrafficQuery{
			Dimension:         d.name,
			Direction:         "all",
			Window:            "today",
			Limit:             15,
			GroupApplications: d.group,
		})
		cancel()
		if err != nil || page == nil || len(page.Items) == 0 {
			if page != nil && page.ReadToken != "" {
				c.readTokens.release(page.ReadToken)
			}
			continue
		}
		raw, err := proto.Marshal(page)
		if page.ReadToken != "" {
			c.readTokens.release(page.ReadToken)
		}
		if err != nil || len(raw) == 0 || len(raw) > 512<<10 {
			continue
		}
		entries = append(entries, encodedEntry{dim: d.name, data: raw})
	}
	if len(entries) == 0 {
		return
	}

	// Verify privacy generation didn't advance during queries.
	c.mu.Lock()
	currentGen := c.current.GetHistory().GetLogDeletionGeneration()
	c.mu.Unlock()
	if currentGen != gen {
		return
	}

	now := time.Now()
	dayStart := time.Date(now.Year(), now.Month(), now.Day(), 0, 0, 0, 0, now.Location()).Unix()

	var buf bytes.Buffer
	buf.Grow(32 + len(entries)*4096)
	_ = binary.Write(&buf, binary.LittleEndian, trafficWarmMagic)
	_ = binary.Write(&buf, binary.LittleEndian, trafficWarmVersion)
	_ = binary.Write(&buf, binary.LittleEndian, gen)
	_ = binary.Write(&buf, binary.LittleEndian, dayStart)
	_ = binary.Write(&buf, binary.LittleEndian, uint32(len(entries)))
	for _, e := range entries {
		_ = binary.Write(&buf, binary.LittleEndian, uint16(len(e.dim)))
		buf.WriteString(e.dim)
		_ = binary.Write(&buf, binary.LittleEndian, uint32(len(e.data)))
		buf.Write(e.data)
	}

	if err := storage.NewPrivateFile(path, owner, 2<<20).Write(context.Background(), buf.Bytes()); err == nil {
		trafficWarmMu.Lock()
		trafficWarmLastWrite = time.Now()
		trafficWarmLastStamp = stamp
		trafficWarmMu.Unlock()
	}
}
