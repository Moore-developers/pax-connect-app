package siteicon

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"pax-connect/daemon/internal/storage"
	"strings"
	"sync"
	"time"
)

var ErrExpired = errors.New("icon_generation_expired")
var ErrBusy = errors.New("icon_busy")

// Result is a sanitized icon or a bounded negative cache result, never raw network bytes.
type Result struct {
	PNG           []byte
	State, Reason string
	Expires       time.Time
}

type flight struct {
	ctx     context.Context
	done    chan struct{}
	cancel  context.CancelFunc
	waiters int
	value   Result
	err     error
}

// Store owns the in-memory hot cache, single-file mmap shared atlas (site_icons.atlas),
// in-flight coalescing, and privacy-generation invalidation.
type Store struct {
	mu            sync.RWMutex
	dir           string
	owner         uint32
	fetch         func(context.Context, string) ([]byte, error)
	maxConcurrent int
	generation    uint64
	initialized   bool
	closed        bool
	mem           map[string]Result
	failCounts    map[string]int
	active        map[string]*flight
	slots         chan struct{}
	atlas         *atlas
	now           func() time.Time
}

// New creates a Store with the default concurrency limit (2) for bounded origin fetching.
func New(dir string, owner uint32, fetch func(context.Context, string) ([]byte, error)) (*Store, error) {
	return NewWithMaxConcurrent(dir, owner, 2, fetch)
}

// NewWithMaxConcurrent creates a Store with a configurable concurrent origin fetch limit.
func NewWithMaxConcurrent(dir string, owner uint32, maxConcurrent int, fetch func(context.Context, string) ([]byte, error)) (*Store, error) {
	if fetch == nil {
		return nil, errors.New("icon_fetch_unavailable")
	}
	if maxConcurrent < 1 {
		maxConcurrent = 2
	}
	if maxConcurrent > 32 {
		maxConcurrent = 32
	}
	var missing []string
	for path := dir; path != "/"; path = filepath.Dir(path) {
		if _, err := os.Lstat(path); errors.Is(err, os.ErrNotExist) {
			missing = append(missing, path)
		} else {
			break
		}
	}
	for i := len(missing) - 1; i >= 0; i-- {
		if err := storage.PreparePrivateDirectory(missing[i], owner); err != nil {
			return nil, err
		}
	}
	if err := storage.PreparePrivateDirectory(dir, owner); err != nil {
		return nil, err
	}
	removeLegacyIconFiles(dir)
	atl, err := openAtlas(dir, owner)
	if err != nil {
		return nil, err
	}
	return &Store{
		dir:           dir,
		owner:         owner,
		fetch:         fetch,
		maxConcurrent: maxConcurrent,
		mem:           make(map[string]Result, 256),
		failCounts:    make(map[string]int, 64),
		active:        make(map[string]*flight, maxConcurrent),
		slots:         make(chan struct{}, maxConcurrent),
		atlas:         atl,
		now:           time.Now,
	}, nil
}

// SetClockForTest overrides the clock used for cache TTL and retry cooldown evaluation.
func (s *Store) SetClockForTest(fn func() time.Time) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if fn == nil {
		s.now = time.Now
		return
	}
	s.now = fn
}

func (s *Store) currentTime() time.Time {
	if s.now != nil {
		return s.now()
	}
	return time.Now()
}

func removeLegacyIconFiles(dir string) {
	files, err := os.ReadDir(dir)
	if err != nil {
		return
	}
	for _, f := range files {
		if strings.HasSuffix(f.Name(), ".icon") {
			_ = os.Remove(filepath.Join(dir, f.Name()))
		}
	}
}

// fastReadLocked checks L1 in-memory cache under RLock (~80ns), falling back to mmap atlas.
func (s *Store) fastReadLocked(host string, generation uint64, now time.Time) (Result, bool) {
	if s.closed || !s.initialized || generation != s.generation {
		return Result{}, false
	}
	if val, ok := s.mem[host]; ok {
		if now.Before(val.Expires) {
			return val, true
		}
	}
	return Result{}, false
}

// readWithAtlasLocked checks L1 mem cache then L2 mmap atlas under write lock, promoting hits to L1.
func (s *Store) readWithAtlasLocked(host string, now time.Time) (Result, bool) {
	if val, ok := s.mem[host]; ok && now.Before(val.Expires) {
		return val, true
	}
	if s.atlas == nil || s.atlas.generation() != s.generation {
		return Result{}, false
	}
	st, exp, bgra, ok := s.atlas.get(host, now)
	if !ok {
		return Result{}, false
	}
	var res Result
	if st == atlasStateReady {
		pngBytes, err := PNGFromBGRA64(bgra)
		if err != nil {
			return Result{}, false
		}
		res = Result{PNG: pngBytes, State: "ready", Expires: exp}
	} else if st == atlasStateUnavailable {
		res = Result{State: "unavailable", Reason: "icon_unavailable", Expires: exp}
	} else {
		return Result{}, false
	}
	s.putMemLocked(host, res)
	return res, true
}

func (s *Store) putMemLocked(host string, value Result) {
	if len(s.mem) >= 1024 {
		// Evict expired entries first; if still full, drop a quarter.
		now := s.currentTime()
		for k, v := range s.mem {
			if !now.Before(v.Expires) {
				delete(s.mem, k)
			}
		}
		if len(s.mem) >= 1024 {
			dropped := 0
			for k := range s.mem {
				delete(s.mem, k)
				dropped++
				if dropped >= 256 {
					break
				}
			}
		}
	}
	s.mem[host] = value
}

func (s *Store) syncGenerationLocked(generation uint64) error {
	if !s.initialized {
		s.generation = generation
		s.initialized = true
		if s.atlas != nil && s.atlas.generation() != generation {
			s.atlas.reset(generation)
		}
		return nil
	}
	if s.closed || generation < s.generation {
		return ErrExpired
	}
	if generation > s.generation {
		return s.clearLocked(generation)
	}
	return nil
}

const (
	// iconHardTTL is the maximum lifetime before an icon is treated as expired.
	iconHardTTL = 30 * 24 * time.Hour
	// iconSoftTTL is the age after which a cached icon is still served immediately (SWR)
	// while a background revalidation refreshes the atlas in case the brand updated its icon.
	iconSoftTTL = 7 * 24 * time.Hour
	// iconRetryCooldown bounds transient network/timeout failures to at most once every 6 hours.
	iconRetryCooldown = 6 * time.Hour
	// iconMaxTransientRetries stops retrying a host after 3 consecutive transient failures.
	iconMaxTransientRetries = 3
	// iconPermanentNegativeTTL seals deterministic misses and exhausted retries for the current generation.
	iconPermanentNegativeTTL = 365 * 24 * time.Hour
)

// isStale reports whether a ready entry has passed its soft TTL (age >= 7d) and should be
// refreshed in the background while still serving the cached image immediately.
func isStale(val Result, now time.Time) bool {
	if val.State != "ready" || val.Expires.IsZero() {
		return false
	}
	return val.Expires.Sub(now) < (iconHardTTL - iconSoftTTL)
}

func (s *Store) Get(ctx context.Context, raw string, fetch bool, generation uint64) (Result, error) {
	if err := ctx.Err(); err != nil {
		return Result{}, err
	}
	host, err := Host(raw)
	if err != nil {
		return Result{}, err
	}

	now := s.currentTime()
	// Ultra-fast L1 read path under RLock (zero disk I/O, zero JSON, zero PNG decode).
	s.mu.RLock()
	if val, ok := s.fastReadLocked(host, generation, now); ok {
		s.mu.RUnlock()
		if fetch && isStale(val, now) {
			s.revalidateAsync(host, generation)
		}
		return val, nil
	}
	s.mu.RUnlock()

	s.mu.Lock()
	if err = s.syncGenerationLocked(generation); err != nil {
		s.mu.Unlock()
		return Result{}, err
	}
	if value, ok := s.readWithAtlasLocked(host, now); ok {
		s.mu.Unlock()
		if fetch && isStale(value, now) {
			s.revalidateAsync(host, generation)
		}
		return value, nil
	}
	if !fetch {
		s.mu.Unlock()
		return Result{State: "missing"}, nil
	}
	run := s.active[host]
	if run == nil {
		if len(s.active) >= s.maxConcurrent {
			s.mu.Unlock()
			return Result{}, ErrBusy
		}
		runCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		run = &flight{ctx: runCtx, done: make(chan struct{}), cancel: cancel}
		s.active[host] = run
		go s.run(runCtx, host, generation, run)
	}
	run.waiters++
	s.mu.Unlock()

	defer func() {
		s.mu.Lock()
		defer s.mu.Unlock()
		run.waiters--
	}()
	select {
	case <-ctx.Done():
		return Result{}, ctx.Err()
	case <-run.done:
		return run.value, run.err
	}
}

// BatchItem pairs a normalized host with its lookup result.
type BatchItem struct {
	Host   string
	Result Result
}

// GetBatch resolves up to 64 hosts in one pass: cache hits return immediately without
// consuming fetch slots; misses with fetch=true run concurrently up to maxConcurrent.
func (s *Store) GetBatch(ctx context.Context, rawHosts []string, fetch bool, generation uint64) ([]BatchItem, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	if len(rawHosts) > 64 {
		rawHosts = rawHosts[:64]
	}
	type pendingHost struct {
		idx  int
		host string
	}
	items := make([]BatchItem, 0, len(rawHosts))
	var misses []pendingHost
	seen := make(map[string]struct{}, len(rawHosts))
	now := s.currentTime()

	s.mu.Lock()
	if err := s.syncGenerationLocked(generation); err != nil {
		s.mu.Unlock()
		return nil, err
	}
	for _, raw := range rawHosts {
		host, err := Host(raw)
		if err != nil {
			continue
		}
		if _, dup := seen[host]; dup {
			continue
		}
		seen[host] = struct{}{}
		if val, ok := s.readWithAtlasLocked(host, now); ok {
			items = append(items, BatchItem{Host: host, Result: val})
		} else {
			idx := len(items)
			items = append(items, BatchItem{Host: host, Result: Result{State: "missing"}})
			if fetch {
				misses = append(misses, pendingHost{idx: idx, host: host})
			}
		}
	}
	s.mu.Unlock()

	if !fetch || len(misses) == 0 {
		return items, nil
	}
	// Bound batch wait so one slow/stalled origin never triggers RPC deadline for fast hits.
	waitCtx, waitCancel := context.WithTimeout(ctx, 2500*time.Millisecond)
	defer waitCancel()
	var wg sync.WaitGroup
	for _, m := range misses {
		wg.Add(1)
		go func(p pendingHost) {
			defer wg.Done()
			val, err := s.Get(waitCtx, p.host, true, generation)
			if err == nil {
				items[p.idx].Result = val
			}
		}(m)
	}
	wg.Wait()
	return items, nil
}

// IsCached reports whether host already has a non-expired positive or negative entry in cache/atlas.
func (s *Store) IsCached(raw string, generation uint64) bool {
	host, err := Host(raw)
	if err != nil {
		return true
	}
	now := s.currentTime()
	s.mu.RLock()
	if _, ok := s.fastReadLocked(host, generation, now); ok {
		s.mu.RUnlock()
		return true
	}
	s.mu.RUnlock()
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.syncGenerationLocked(generation); err != nil {
		return true
	}
	_, ok := s.readWithAtlasLocked(host, now)
	return ok
}

// revalidateAsync refreshes a soft-expired (SWR) icon in the background without blocking readers.
func (s *Store) revalidateAsync(host string, generation uint64) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed || !s.initialized || s.generation != generation {
		return
	}
	if s.active[host] != nil || len(s.active) >= max(1, s.maxConcurrent/2) {
		return
	}
	runCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	run := &flight{ctx: runCtx, done: make(chan struct{}), cancel: cancel, waiters: 1}
	s.active[host] = run
	go s.run(runCtx, host, generation, run)
}

// Prefetch opportunistically warms uncached hosts in the background using at most half
// of the concurrency budget so interactive UI fetches are never starved.
func (s *Store) Prefetch(hosts []string, generation uint64) {
	if len(hosts) == 0 {
		return
	}
	now := s.currentTime()
	s.mu.Lock()
	if err := s.syncGenerationLocked(generation); err != nil {
		s.mu.Unlock()
		return
	}
	budget := max(1, s.maxConcurrent/2)
	for _, raw := range hosts {
		if len(s.active) >= budget {
			break
		}
		host, err := Host(raw)
		if err != nil {
			continue
		}
		if _, ok := s.readWithAtlasLocked(host, now); ok {
			continue
		}
		if s.active[host] != nil {
			continue
		}
		runCtx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		run := &flight{ctx: runCtx, done: make(chan struct{}), cancel: cancel, waiters: 1}
		s.active[host] = run
		go s.run(runCtx, host, generation, run)
	}
	s.mu.Unlock()
}

func (s *Store) run(ctx context.Context, host string, generation uint64, run *flight) {
	defer run.cancel()
	select {
	case s.slots <- struct{}{}:
		defer func() { <-s.slots }()
	case <-ctx.Done():
		s.finish(host, generation, run, Result{}, nil, ctx.Err(), false, false)
		return
	}
	raw, err := s.fetch(ctx, host)
	var value Result
	var bgra []byte
	if err == nil {
		dst, decErr := Decode64(raw)
		if decErr != nil {
			err = decErr
		} else {
			bgra = BGRA64(dst)
			value.PNG, err = encodePNG(dst)
		}
	}
	if errors.Is(ctx.Err(), context.Canceled) {
		s.finish(host, generation, run, Result{}, nil, ctx.Err(), false, false)
		return
	}
	transient := false
	if err != nil {
		if isTransientFetchError(err) {
			transient = true
			value = Result{State: "unavailable", Reason: "icon_retry_later"}
		} else {
			value = Result{State: "unavailable", Reason: "icon_unavailable"}
		}
		bgra = nil
	} else {
		value.State = "ready"
	}
	s.finish(host, generation, run, value, bgra, nil, true, transient)
}

func isTransientFetchError(err error) bool {
	if errors.Is(err, context.DeadlineExceeded) {
		return true
	}
	msg := err.Error()
	return strings.Contains(msg, "fetch_failed") ||
		strings.Contains(msg, "icon_route_unavailable") ||
		strings.Contains(msg, "icon_tls_unavailable") ||
		strings.Contains(msg, "timeout")
}

func (s *Store) finish(host string, generation uint64, run *flight, value Result, bgra []byte, err error, persist bool, transient bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.generation != generation || s.closed || errors.Is(run.ctx.Err(), context.Canceled) {
		err = ErrExpired
	}
	if err == nil {
		now := s.currentTime()
		if transient {
			count := s.failCounts[host] + 1
			if count >= iconMaxTransientRetries {
				delete(s.failCounts, host)
				value = Result{State: "unavailable", Reason: "icon_unavailable", Expires: now.Add(iconPermanentNegativeTTL)}
			} else {
				s.failCounts[host] = count
				value = Result{State: "unavailable", Reason: "icon_retry_later", Expires: now.Add(iconRetryCooldown)}
			}
		} else {
			delete(s.failCounts, host)
			if value.State == "ready" {
				value.Expires = now.Add(iconHardTTL)
			} else if value.State == "unavailable" {
				value.Expires = now.Add(iconPermanentNegativeTTL)
			}
		}
		s.putMemLocked(host, value)
		if persist && s.atlas != nil {
			if value.State == "ready" && len(bgra) == atlasPixelBytes {
				s.atlas.put(host, atlasStateReady, value.Expires, bgra)
			} else if value.State == "unavailable" {
				s.atlas.put(host, atlasStateUnavailable, value.Expires, nil)
			}
		}
	}
	run.value, run.err = value, err
	if s.active[host] == run {
		delete(s.active, host)
	}
	close(run.done)
}

func (s *Store) clearLocked(generation uint64) error {
	if generation < s.generation {
		return nil
	}
	s.generation = generation
	s.initialized = true
	s.mem = make(map[string]Result, 256)
	s.failCounts = make(map[string]int, 64)
	for _, run := range s.active {
		run.cancel()
	}
	s.active = make(map[string]*flight, s.maxConcurrent)
	if s.atlas != nil {
		s.atlas.reset(generation)
	}
	ResetDynamicAliases()
	removeLegacyIconFiles(s.dir)
	return nil
}

func (s *Store) Clear(generation uint64) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.clearLocked(generation)
}

func (s *Store) Close() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.closed = true
	for _, run := range s.active {
		run.cancel()
	}
	if s.atlas != nil {
		s.atlas.close()
		s.atlas = nil
	}
}
