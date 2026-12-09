package mcpserver

import (
	"sync"
	"time"
)

const microCacheTTL = 750 * time.Millisecond

type cacheEntry struct {
	payload []byte
	expires time.Time
}

type inflightCall struct {
	done    chan struct{}
	payload []byte
	err     error
}

// microCache coalesces concurrent identical read-only tool calls (singleflight)
// and serves repeat queries within 750ms directly from memory (~50µs).
// Any control write clears the cache immediately.
type microCache struct {
	mu       sync.Mutex
	entries  map[string]cacheEntry
	inflight map[string]*inflightCall
	ttl      time.Duration
}

func newMicroCache(ttl time.Duration) *microCache {
	return &microCache{
		entries:  make(map[string]cacheEntry),
		inflight: make(map[string]*inflightCall),
		ttl:      ttl,
	}
}

func (c *microCache) Do(key string, fn func() ([]byte, error)) ([]byte, error) {
	if c == nil || c.ttl <= 0 {
		return fn()
	}
	now := time.Now()
	c.mu.Lock()
	if entry, ok := c.entries[key]; ok && now.Before(entry.expires) {
		c.mu.Unlock()
		return entry.payload, nil
	}
	if call, ok := c.inflight[key]; ok {
		c.mu.Unlock()
		<-call.done
		return call.payload, call.err
	}
	call := &inflightCall{done: make(chan struct{})}
	c.inflight[key] = call
	c.mu.Unlock()

	payload, err := fn()

	c.mu.Lock()
	delete(c.inflight, key)
	if err == nil && len(payload) > 0 {
		if len(c.entries) >= 64 {
			c.pruneLocked(time.Now())
		}
		c.entries[key] = cacheEntry{payload: payload, expires: time.Now().Add(c.ttl)}
	}
	call.payload = payload
	call.err = err
	close(call.done)
	c.mu.Unlock()
	return payload, err
}

func (c *microCache) Clear() {
	if c == nil {
		return
	}
	c.mu.Lock()
	clear(c.entries)
	c.mu.Unlock()
}

func (c *microCache) pruneLocked(now time.Time) {
	for k, v := range c.entries {
		if !now.Before(v.expires) {
			delete(c.entries, k)
		}
	}
	if len(c.entries) >= 64 {
		clear(c.entries)
	}
}
