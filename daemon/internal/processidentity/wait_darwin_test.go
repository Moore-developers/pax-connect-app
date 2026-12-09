//go:build darwin

package processidentity

import (
	"context"
	"os/exec"
	"testing"
	"time"
)

func TestWatchExitNotifiesImmediatelyWhenProcessExits(t *testing.T) {
	cmd := exec.Command("/bin/sleep", "30")
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
	})
	id, err := Read(cmd.Process.Pid)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	exited, ok := WatchExit(ctx, id)
	if !ok {
		t.Fatal("WatchExit returned ok=false for live child process")
	}
	select {
	case <-exited:
		t.Fatal("exited closed while child is still alive")
	default:
	}
	if err := cmd.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	_ = cmd.Wait()
	select {
	case <-exited:
	case <-time.After(time.Second):
		t.Fatal("WatchExit did not notify within 1s after child exit")
	}
}

func TestWatchExitCancelsCleanlyWithoutClosingChannel(t *testing.T) {
	cmd := exec.Command("/bin/sleep", "30")
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		_ = cmd.Process.Kill()
		_ = cmd.Wait()
	})
	id, err := Read(cmd.Process.Pid)
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	exited, ok := WatchExit(ctx, id)
	if !ok {
		t.Fatal("WatchExit returned ok=false")
	}
	cancel()
	select {
	case <-exited:
		t.Fatal("exited must not close when context is cancelled while process is alive")
	case <-time.After(50 * time.Millisecond):
	}
}
