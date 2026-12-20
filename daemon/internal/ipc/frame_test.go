package ipc

import (
	"bytes"
	"context"
	"errors"
	"net"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"
)

func shortTempSock(tb testing.TB) string {
	tb.Helper()
	dir, err := os.MkdirTemp("/tmp", "pax-frame-")
	if err != nil {
		tb.Fatalf("MkdirTemp: %v", err)
	}
	tb.Cleanup(func() { _ = os.RemoveAll(dir) })
	return filepath.Join(dir, "f.sock")
}

func TestFrameConnMultiplexedRPCAndPush(t *testing.T) {
	sock := shortTempSock(t)
	ln, err := net.Listen("unix", sock)
	if err != nil {
		t.Fatalf("listen: %v", err)
	}
	defer func() { _ = ln.Close() }()

	serverReady := make(chan *FrameConn, 1)
	go func() {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		fc := NewFrameConn(conn, func(_ context.Context, msgType uint16, payload []byte) ([]byte, error) {
			if msgType == 99 {
				return nil, errors.New("boom_code")
			}
			out := append([]byte("echo:"), payload...)
			return out, nil
		}, nil)
		serverReady <- fc
	}()

	rawClient, err := net.Dial("unix", sock)
	if err != nil {
		t.Fatalf("dial: %v", err)
	}
	pushCh := make(chan Frame, 1)
	client := NewFrameConn(rawClient, nil, func(msgType uint16, payload []byte) {
		pushCh <- Frame{MsgType: msgType, Payload: payload}
	})
	defer func() { _ = client.Close() }()

	server := <-serverReady
	defer func() { _ = server.Close() }()

	// 32 concurrent multiplexed RPCs.
	var wg sync.WaitGroup
	for i := 0; i < 32; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
			defer cancel()
			req := []byte{byte('a' + i%26), byte('0' + i%10)}
			resp, err := client.Call(ctx, 1, req)
			if err != nil {
				t.Errorf("call %d failed: %v", i, err)
				return
			}
			want := append([]byte("echo:"), req...)
			if !bytes.Equal(resp, want) {
				t.Errorf("call %d got %q want %q", i, resp, want)
			}
		}(i)
	}
	wg.Wait()

	// Error frame round-trip.
	_, err = client.Call(context.Background(), 99, nil)
	var fe *FrameError
	if !errors.As(err, &fe) || fe.Code != "boom_code" {
		t.Fatalf("expected FrameError(boom_code), got %v", err)
	}

	// Server push frame (ReqID == 0).
	if err := server.SendPush(7, []byte("hello-push")); err != nil {
		t.Fatalf("SendPush: %v", err)
	}
	select {
	case p := <-pushCh:
		if p.MsgType != 7 || string(p.Payload) != "hello-push" {
			t.Fatalf("unexpected push: %+v", p)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("timed out waiting for push frame")
	}
}

func TestReadFrameRejectsOversizedPayload(t *testing.T) {
	var hdr [FrameHeaderBytes]byte
	EncodeFrameHeader(hdr[:], MaxFramePayload+1, 1, 1, FrameFlagRequest)
	_, err := ReadFrame(bytes.NewReader(hdr[:]))
	if !errors.Is(err, ErrFrameTooLarge) {
		t.Fatalf("expected ErrFrameTooLarge, got %v", err)
	}
}

func BenchmarkFrameConnUDSRoundTrip(b *testing.B) {
	sock := shortTempSock(b)
	ln, err := net.Listen("unix", sock)
	if err != nil {
		b.Fatal(err)
	}
	defer func() { _ = ln.Close() }()

	go func() {
		conn, err := ln.Accept()
		if err != nil {
			return
		}
		_ = NewFrameConn(conn, func(_ context.Context, _ uint16, payload []byte) ([]byte, error) {
			return payload, nil
		}, nil)
	}()

	raw, err := net.Dial("unix", sock)
	if err != nil {
		b.Fatal(err)
	}
	client := NewFrameConn(raw, nil, nil)
	defer func() { _ = client.Close() }()

	payload := make([]byte, 128)
	ctx := context.Background()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := client.Call(ctx, 1, payload); err != nil {
			b.Fatal(err)
		}
	}
}
