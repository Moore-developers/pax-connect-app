package main

import (
	"context"
	"log/slog"
	"path/filepath"
	"sync"
	"sync/atomic"

	"pax-connect/daemon/internal/controller"
	"pax-connect/daemon/internal/siteicon"
	"pax-connect/daemon/internal/subfetch"
)

// makeEphemeralLazyHooks constructs thread-safe sync.Once initializers so ephemeral 2.0
// pax-core user workers start with ~15-20 MB RAM and load rulesets, SQLite handles, and icons
// only on the first frame RPC that actually needs each subsystem.
func makeEphemeralLazyHooks(
	ctx context.Context,
	state *controller.Controller,
	logger *slog.Logger,
	directory string,
	resources string,
	cacheRoot string,
	cacheErr error,
	owner uint32,
	iconStorePtr *atomic.Pointer[siteicon.Store],
) *controller.FrameLazyHooks {
	var (
		rulesOnce   sync.Once
		logsOnce    sync.Once
		trafficOnce sync.Once
		iconsOnce   sync.Once
	)
	return &controller.FrameLazyHooks{
		EnsureRules: func() {
			rulesOnce.Do(func() {
				if err := state.ConfigureGeoRules(resources); err != nil {
					logger.Warn("lazy geo rules unavailable", "error", err.Error())
				}
				if err := state.ConfigureAdblockRules(ctx, resources); err != nil {
					logger.Warn("lazy adblock rules unavailable", "error", err.Error())
				}
				if err := state.ConfigureClaudeRules(ctx); err != nil {
					logger.Warn("lazy claude rules unavailable", "error", err.Error())
				}
			})
		},
		EnsureLogs: func() {
			logsOnce.Do(func() {
				if err := state.ConfigureHistoryLogs(context.WithoutCancel(ctx), directory, owner); err != nil {
					logger.Warn("lazy history logs unavailable", "error", err.Error())
				}
			})
		},
		EnsureTraffic: func() {
			trafficOnce.Do(func() {
				if err := state.ConfigureHistoryTraffic(context.WithoutCancel(ctx), directory, owner); err != nil {
					logger.Warn("lazy history traffic unavailable", "error", err.Error())
				}
			})
		},
		EnsureIcons: func() {
			iconsOnce.Do(func() {
				if cacheErr != nil {
					return
				}
				proxyIconFetcher := subfetch.NewWithOptions(subfetch.Options{LoopbackProxy: "http://127.0.0.1:17890"})
				iconStore, iconErr := siteicon.NewWithMaxConcurrent(filepath.Join(cacheRoot, "Pax Connect", "ObjectIcons", "v1"), owner, 12, func(iconCtx context.Context, host string) ([]byte, error) {
					if state.IconProxyAddress() != "" {
						return proxyIconFetcher.FetchIcon(iconCtx, host)
					}
					return subfetch.New().FetchIcon(iconCtx, host)
				})
				if iconErr == nil {
					iconStorePtr.Store(iconStore)
					state.ConfigureObjectIcons(iconStore)
				}
			})
		},
	}
}

// startEphemeralDataPlane launches concurrent logs/traffic single-writers and live history ingest
// right after READY so SQLite WAL commits flow continuously for Swift PaxStorageWatcher direct reads,
// without starting obsolete Go ReadModel / query-cache layers (M2).
func startEphemeralDataPlane(
	ctx context.Context,
	state *controller.Controller,
	logger *slog.Logger,
	directory string,
	owner uint32,
	hooks *controller.FrameLazyHooks,
	stage1WG *sync.WaitGroup,
	coreReady <-chan struct{},
	logsDone chan struct{},
	trafficDone chan struct{},
) {
	stage1WG.Add(1)
	go func() {
		defer stage1WG.Done()
		defer close(logsDone)
		defer state.CompleteAsyncLogs()
		hooks.EnsureLogs()
	}()
	stage1WG.Add(1)
	go func() {
		defer stage1WG.Done()
		defer close(trafficDone)
		defer state.CompleteAsyncTraffic()
		hooks.EnsureTraffic()
	}()
	stage1WG.Add(1)
	go func() {
		defer stage1WG.Done()
		select {
		case <-coreReady:
		case <-ctx.Done():
			return
		}
		<-logsDone
		<-trafficDone
		if ctx.Err() != nil {
			return
		}
		if err := state.ConfigureHistoryIngest(context.WithoutCancel(ctx), directory, owner); err != nil {
			logger.Warn("ephemeral history ingest unavailable", "error", err.Error())
		}
	}()
}
