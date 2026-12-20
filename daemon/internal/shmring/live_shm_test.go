//go:build darwin

package shmring

import (
	"os"
	"path/filepath"
	"sync"
	"testing"
)

func TestLiveShmSeqlockRoundTripAndConcurrency(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "live.shm")

	writer, err := CreateLiveShm(path, uint32(os.Geteuid()))
	if err != nil {
		t.Fatalf("CreateLiveShm: %v", err)
	}
	defer func() { _ = writer.Close() }()

	reader, err := OpenLiveShmReadOnly(path)
	if err != nil {
		t.Fatalf("OpenLiveShmReadOnly: %v", err)
	}
	defer func() { _ = reader.Close() }()

	want := LiveScalarSnapshot{
		UpdatedMs:         1760000000123,
		Status:            LiveStatusStarted,
		Flags:             LiveFlagConnsKnown,
		SessionHash:       LiveShmHash("sess-1"),
		SelectedRouteHash: LiveShmHash("route-hk"),
		ActiveConns:       42,
		UploadTotal:       100_000,
		DownloadTotal:     5_000_000,
		ProxyUpload:       80_000,
		ProxyDownload:     4_500_000,
		DirectUpload:      20_000,
		DirectDownload:    500_000,
		UploadBps:         12_345,
		DownloadBps:       678_901,
		Routes: []LiveRouteSlot{
			{Tag: "route-hk", Upload: 80_000, Download: 4_500_000, RttMs: 38},
			{Tag: "direct", Upload: 20_000, Download: 500_000, RttMs: 0},
		},
	}
	writer.Write(want)

	got, ok := reader.Read()
	if !ok {
		t.Fatal("expected consistent Seqlock read")
	}
	if got.Status != want.Status || got.UploadBps != want.UploadBps || got.DownloadBps != want.DownloadBps ||
		got.UploadTotal != want.UploadTotal || got.DownloadTotal != want.DownloadTotal ||
		got.ActiveConns != want.ActiveConns || len(got.Routes) != 2 || got.Routes[0].Tag != "route-hk" || got.Routes[0].RttMs != 38 {
		t.Fatalf("mismatch:\ngot:  %+v\nwant: %+v", got, want)
	}

	// Concurrent writer + reader stress: every observed snapshot must satisfy upload*10 == download invariant.
	writer.Write(LiveScalarSnapshot{})
	var wg sync.WaitGroup
	stop := make(chan struct{})
	wg.Add(1)
	go func() {
		defer wg.Done()
		for i := uint64(1); i <= 2000; i++ {
			writer.Write(LiveScalarSnapshot{
				Status:        LiveStatusStarted,
				UploadTotal:   i,
				DownloadTotal: i * 10,
				UploadBps:     i * 2,
				DownloadBps:   i * 20,
			})
		}
		close(stop)
	}()

	for {
		select {
		case <-stop:
			wg.Wait()
			return
		default:
			if s, ok := reader.Read(); ok && s.UploadTotal > 0 {
				if s.DownloadTotal != s.UploadTotal*10 || s.DownloadBps != s.UploadBps*10 {
					t.Fatalf("torn read detected: %+v", s)
				}
			}
		}
	}
}
