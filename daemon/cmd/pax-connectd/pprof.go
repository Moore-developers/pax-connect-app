package main

import (
	"context"
	"log/slog"
	"net"
	"net/http"
	"net/http/pprof"
	"os"
	"strings"
	"time"
)

// startDebugPprof starts a loopback-only pprof HTTP server when PAX_PPROF_ADDR
// is explicitly set (for example "127.0.0.1:6060"). Production launches leave
// it unset and incur zero runtime overhead.
func startDebugPprof(ctx context.Context, logger *slog.Logger) {
	addr := strings.TrimSpace(os.Getenv("PAX_PPROF_ADDR"))
	if addr == "" {
		return
	}
	host, _, err := net.SplitHostPort(addr)
	if err != nil || (host != "127.0.0.1" && host != "localhost" && host != "::1") {
		logger.Warn("ignoring non-loopback PAX_PPROF_ADDR", "addr", addr)
		return
	}
	mux := http.NewServeMux()
	mux.HandleFunc("/debug/pprof/", pprof.Index)
	mux.HandleFunc("/debug/pprof/cmdline", pprof.Cmdline)
	mux.HandleFunc("/debug/pprof/profile", pprof.Profile)
	mux.HandleFunc("/debug/pprof/symbol", pprof.Symbol)
	mux.HandleFunc("/debug/pprof/trace", pprof.Trace)
	srv := &http.Server{
		Addr:              addr,
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
	}
	ln, err := net.Listen("tcp", addr)
	if err != nil {
		logger.Warn("pprof listen failed", "addr", addr, "err", err)
		return
	}
	go func() {
		<-ctx.Done()
		shutdownCtx, cancel := context.WithTimeout(context.Background(), time.Second)
		defer cancel()
		_ = srv.Shutdown(shutdownCtx)
	}()
	go func() {
		logger.Info("debug pprof listening", "addr", ln.Addr().String())
		_ = srv.Serve(ln)
	}()
}
