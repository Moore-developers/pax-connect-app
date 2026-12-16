package controller

import (
	"bytes"
	"context"
	"encoding/binary"
	"encoding/json"
	"hash/crc32"
	"os"
	"path/filepath"
	"sync"

	"google.golang.org/protobuf/proto"

	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/aiusage"
	"pax-connect/daemon/internal/storage"
)

const (
	aiOverviewSnapMagic      uint64 = 0x3130564f49415850 // "PAXAIOV01"
	aiOverviewSnapVersion    uint32 = 1
	aiOverviewSnapFile              = "ai_overview.snap"
	aiOverviewSnapHeader            = 8 + 4 + 4 + 4
	aiOverviewSnapMaxSize           = 512 << 10
	aiOverviewSnapMaxEntries        = 8
)

type aiOverviewSnapKey struct {
	FromMs      int64  `json:"f"`
	ToMs        int64  `json:"t"`
	Granularity string `json:"g"`
	Timezone    string `json:"tz"`
}

type aiOverviewSnapStamp struct {
	Revision   uint64 `json:"r"`
	Generation uint64 `json:"g"`
}

type aiOverviewSnapDiskEntry struct {
	Key     aiOverviewSnapKey   `json:"k"`
	Stamp   aiOverviewSnapStamp `json:"s"`
	Payload []byte              `json:"p"`
}

type aiOverviewSnapMemEntry struct {
	key   aiOverviewSnapKey
	stamp aiOverviewSnapStamp
	resp  *pb.AIUsageBuckets
}

// aiOverviewSnapCache is a bounded, CRC32-verified L0 memory + L1 disk cache for
// QueryAIUsageBuckets so Overview period switches (Today/7d/Month/Year) return in
// sub-millisecond time without touching SQLite.
type aiOverviewSnapCache struct {
	dir   string
	owner uint32

	mu      sync.Mutex
	entries []aiOverviewSnapMemEntry
}

func newAIOverviewSnapCache(store *aiusage.Store) *aiOverviewSnapCache {
	if store == nil {
		return nil
	}
	dir, owner := store.StorageLocation()
	if dir == "" {
		return nil
	}
	c := &aiOverviewSnapCache{dir: dir, owner: owner}
	c.loadFromDisk()
	return c
}

func (c *aiOverviewSnapCache) snapPath() string {
	return filepath.Join(c.dir, "cache", aiOverviewSnapFile)
}

func currentOverviewStamp(s *aiusage.Store) (aiOverviewSnapStamp, bool) {
	if s == nil || s.RebuildRequired() {
		return aiOverviewSnapStamp{}, false
	}
	st := s.State()
	if st.Backfilling || st.Error != "" {
		return aiOverviewSnapStamp{}, false
	}
	return aiOverviewSnapStamp{Revision: st.Revision, Generation: st.Generation}, true
}

func (c *aiOverviewSnapCache) has(key aiOverviewSnapKey, stamp aiOverviewSnapStamp) bool {
	if c == nil {
		return false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	for i := range c.entries {
		e := &c.entries[i]
		if e.key == key && e.stamp == stamp && e.resp != nil {
			return true
		}
	}
	return false
}

func (c *aiOverviewSnapCache) lookup(key aiOverviewSnapKey, stamp aiOverviewSnapStamp) (*pb.AIUsageBuckets, bool) {
	if c == nil {
		return nil, false
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	for i := range c.entries {
		e := &c.entries[i]
		if e.key == key && e.stamp == stamp && e.resp != nil {
			return proto.Clone(e.resp).(*pb.AIUsageBuckets), true
		}
	}
	return nil, false
}

func (c *aiOverviewSnapCache) put(key aiOverviewSnapKey, stamp aiOverviewSnapStamp, resp *pb.AIUsageBuckets) {
	if c == nil || resp == nil {
		return
	}
	cloned := proto.Clone(resp).(*pb.AIUsageBuckets)
	c.mu.Lock()
	next := make([]aiOverviewSnapMemEntry, 0, aiOverviewSnapMaxEntries)
	next = append(next, aiOverviewSnapMemEntry{key: key, stamp: stamp, resp: cloned})
	for _, e := range c.entries {
		if e.key == key || e.stamp != stamp {
			continue
		}
		if len(next) >= aiOverviewSnapMaxEntries {
			break
		}
		next = append(next, e)
	}
	c.entries = next
	snapshot := make([]aiOverviewSnapMemEntry, len(next))
	copy(snapshot, next)
	c.mu.Unlock()

	go c.persistToDisk(snapshot)
}

func (c *aiOverviewSnapCache) loadFromDisk() {
	raw, err := os.ReadFile(c.snapPath())
	if err != nil || len(raw) < aiOverviewSnapHeader || len(raw) > aiOverviewSnapMaxSize {
		return
	}
	magic := binary.LittleEndian.Uint64(raw[0:8])
	ver := binary.LittleEndian.Uint32(raw[8:12])
	wantCRC := binary.LittleEndian.Uint32(raw[12:16])
	n := binary.LittleEndian.Uint32(raw[16:20])
	if magic != aiOverviewSnapMagic || ver != aiOverviewSnapVersion || n == 0 || int(n) != len(raw)-aiOverviewSnapHeader {
		return
	}
	payload := raw[aiOverviewSnapHeader:]
	if crc32.ChecksumIEEE(payload) != wantCRC {
		return
	}
	var disk []aiOverviewSnapDiskEntry
	if json.Unmarshal(payload, &disk) != nil || len(disk) == 0 {
		return
	}
	loaded := make([]aiOverviewSnapMemEntry, 0, min(len(disk), aiOverviewSnapMaxEntries))
	for _, d := range disk {
		if len(loaded) >= aiOverviewSnapMaxEntries || len(d.Payload) == 0 {
			break
		}
		var resp pb.AIUsageBuckets
		if proto.Unmarshal(d.Payload, &resp) != nil {
			continue
		}
		loaded = append(loaded, aiOverviewSnapMemEntry{key: d.Key, stamp: d.Stamp, resp: &resp})
	}
	if len(loaded) > 0 {
		c.mu.Lock()
		c.entries = loaded
		c.mu.Unlock()
	}
}

func (c *aiOverviewSnapCache) persistToDisk(entries []aiOverviewSnapMemEntry) {
	disk := make([]aiOverviewSnapDiskEntry, 0, len(entries))
	for _, e := range entries {
		if e.resp == nil {
			continue
		}
		pbBytes, err := proto.Marshal(e.resp)
		if err != nil || len(pbBytes) == 0 {
			continue
		}
		disk = append(disk, aiOverviewSnapDiskEntry{Key: e.key, Stamp: e.stamp, Payload: pbBytes})
	}
	if len(disk) == 0 {
		return
	}
	payload, err := json.Marshal(disk)
	if err != nil || len(payload) == 0 || aiOverviewSnapHeader+len(payload) > aiOverviewSnapMaxSize {
		return
	}
	var buf bytes.Buffer
	buf.Grow(aiOverviewSnapHeader + len(payload))
	_ = binary.Write(&buf, binary.LittleEndian, aiOverviewSnapMagic)
	_ = binary.Write(&buf, binary.LittleEndian, aiOverviewSnapVersion)
	_ = binary.Write(&buf, binary.LittleEndian, crc32.ChecksumIEEE(payload))
	_ = binary.Write(&buf, binary.LittleEndian, uint32(len(payload)))
	buf.Write(payload)

	path := c.snapPath()
	if err := storage.PreparePrivateDirectory(filepath.Dir(path), c.owner); err != nil {
		return
	}
	_ = storage.NewPrivateFile(path, c.owner, aiOverviewSnapMaxSize).Write(context.Background(), buf.Bytes())
}
