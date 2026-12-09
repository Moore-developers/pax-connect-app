package controller

import (
	"context"
	"io"
	"os"
	"path/filepath"
	"pax-connect/daemon/internal/config"
	"strings"
	"sync"
	"time"
)

func identifyHistoryApplicationContext(ctx context.Context, f *config.FlowFact) {
	if ctx.Err() != nil {
		return
	}
	path := f.Process
	if path == "" || len(path) > 4096 || !filepath.IsAbs(path) {
		return
	}
	f.ApplicationID = "process:" + path
	f.Application = config.FlowApplicationName(*f)
	var app string
	for p := filepath.Dir(path); p != "/" && p != "."; p = filepath.Dir(p) {
		if strings.HasSuffix(p, ".app") {
			app = p
		}
	}
	if app == "" {
		return
	}
	file, err := os.Open(filepath.Join(app, "Contents", "Info.plist"))
	if err != nil {
		return
	}
	defer func() { _ = file.Close() }()
	data, err := io.ReadAll(io.LimitReader(file, 64<<10))
	if err != nil {
		return
	}
	if id, display, name, ok := parseInfoPlistNative(data); ok && id != "" {
		f.ApplicationID = id
		f.Application = display
		if f.Application == "" {
			f.Application = name
		}
		if f.Application == "" {
			f.Application = strings.TrimSuffix(filepath.Base(app), ".app")
		}
	}
}

func (c *Controller) mapHistoryRoute(f *config.FlowFact) {
	if f.Direction == "direct" {
		f.RouteID = "direct"
		f.RouteName = "直连"
		return
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.data != nil {
		if name, ok := c.data.routeNames[f.RouteID]; ok {
			f.RouteID, f.RouteName = c.data.tags[f.RouteID], name
			return
		}
	}
}

// mapHistoryRouteBatch maps all flows in an observation batch under a single c.mu lock.
func (c *Controller) mapHistoryRouteBatch(batch *config.ObservationBatch) {
	c.mu.Lock()
	defer c.mu.Unlock()
	var routeNames, tags map[string]string
	if c.data != nil {
		routeNames = c.data.routeNames
		tags = c.data.tags
	}
	apply := func(f *config.FlowFact) {
		if f.Direction == "direct" {
			f.RouteID = "direct"
			f.RouteName = "直连"
			return
		}
		if name, ok := routeNames[f.RouteID]; ok {
			f.RouteID, f.RouteName = tags[f.RouteID], name
		}
	}
	for i := range batch.Records {
		if batch.Records[i].Flow != nil {
			f := cloneFlowFact(*batch.Records[i].Flow)
			apply(&f)
			batch.Records[i].Flow = &f
		}
	}
	for i := range batch.Baseline {
		apply(&batch.Baseline[i])
	}
}

type historyApp struct {
	ID, Name string
	At       time.Time
}

// applicationIdentities is the bounded process-to-app cache shared by the legacy owner and
// the SQLite log job. Each owner keeps its own instance; the mutex makes one instance safe
// when a caller reads and writes from more than one goroutine.
type applicationIdentities struct {
	mu   sync.RWMutex
	apps map[string]historyApp
}

func newApplicationIdentities() *applicationIdentities {
	return &applicationIdentities{apps: map[string]historyApp{}}
}

func (h *applicationIdentities) identifyContext(ctx context.Context, f *config.FlowFact) {
	if ctx.Err() != nil {
		return
	}
	if h == nil || f.Process == "" {
		return
	}
	h.mu.RLock()
	cached, ok := h.apps[f.Process]
	h.mu.RUnlock()
	if ok && time.Since(cached.At) < 5*time.Minute {
		f.ApplicationID = cached.ID
		f.Application = cached.Name
		return
	}
	// Resolve Info.plist outside lock (native CoreFoundation, ~15 us, 0 subprocesses).
	identifyHistoryApplicationContext(ctx, f)
	if ctx.Err() != nil {
		return
	}
	h.mu.Lock()
	if len(h.apps) >= 2048 {
		h.apps = map[string]historyApp{}
	}
	h.apps[f.Process] = historyApp{f.ApplicationID, f.Application, time.Now()}
	h.mu.Unlock()
}
