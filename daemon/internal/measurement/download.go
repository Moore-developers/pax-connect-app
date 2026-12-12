package measurement

import (
	"context"
	"errors"
	"io"
	"net/http"
	"strconv"
	"sync/atomic"
	"time"
)

const DownloadBudget = 64 * 1024 * 1024

// ErrDownloadIncomplete indicates a short or otherwise incomplete sample.
var ErrDownloadIncomplete = errors.New("download_incomplete")
var errDownloadFailed = errors.New("download_failed")

func Download(ctx context.Context, client Client, bytes uint64) (DownloadResult, error) {
	if bytes == 0 || bytes > DownloadBudget {
		return DownloadResult{}, errDownloadFailed
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://speed.cloudflare.com/__down?bytes="+strconv.FormatUint(bytes, 10), nil)
	if err != nil {
		return DownloadResult{}, errDownloadFailed
	}
	request.Header.Set("Accept-Encoding", "identity")
	started := time.Now()
	requestContext, stop := context.WithCancel(ctx)
	defer stop()
	request = request.WithContext(requestContext)
	response, err := client.Do(request)
	if err != nil {
		value := DownloadResult{Setup: time.Since(started), End: "headers_failed"}
		var failure *Failure
		if errors.As(err, &failure) {
			return value, failure
		}
		return value, Classify(err, false)
	}
	defer func() { _ = response.Body.Close() }()
	if encoding := response.Header.Get("Content-Encoding"); encoding != "" && encoding != "identity" {
		return DownloadResult{}, errDownloadFailed
	}
	if response.StatusCode != http.StatusOK {
		return DownloadResult{}, &Failure{Code: "target_http_failed", Stage: "target_https", Reason: strconv.Itoa(response.StatusCode)}
	}
	setup := time.Since(started)
	bodyStarted := time.Now()
	var window atomic.Bool
	windowDuration := 6 * time.Second
	endReason := "sample_window"
	if deadline, ok := ctx.Deadline(); ok {
		available := time.Until(deadline) - 100*time.Millisecond
		if available < windowDuration {
			windowDuration = max(0, available)
			endReason = "budget_window"
		}
	}
	timer := time.AfterFunc(windowDuration, func() { window.Store(true); stop() })
	defer timer.Stop()
	read, err := io.Copy(io.Discard, io.LimitReader(response.Body, int64(bytes)))
	duration := time.Since(bodyStarted)
	value := DownloadResult{Bytes: uint64(read), Duration: duration, Setup: setup, End: "transfer_failed"}
	if duration > 0 {
		value.BytesPerSecond = float64(read) / duration.Seconds()
	}
	if ctx.Err() != nil {
		value.End = "total_timeout"
		if errors.Is(ctx.Err(), context.Canceled) {
			value.End = "cancelled"
		}
		return value, ctx.Err()
	}
	if window.Load() {
		value.End = endReason
		if read >= 256*1024 && duration >= time.Second {
			return value, nil
		}
		return value, ErrDownloadIncomplete
	}
	if err != nil {
		value.End = "body_interrupted"
		failure := Classify(err, false)
		return value, &Failure{Code: "download_body_interrupted", Stage: "download_body", Reason: failure.Code, cause: err}
	}
	if uint64(read) != bytes {
		value.End = "body_short"
		return value, ErrDownloadIncomplete
	}
	value.End = "byte_cap"
	if duration <= 0 {
		return value, errDownloadFailed
	}
	return value, nil
}

// DownloadFast measures throughput with adaptive early-exit:
// - 1.5s hard cap instead of 6s
// - 250ms stall/slow fast-abort
// - 350ms steady-state convergence (<10% variance across 3x100ms windows)
// - never rejects fast gigabit links that complete under 1s
func DownloadFast(ctx context.Context, client Client, bytes uint64) (DownloadResult, error) {
	if bytes == 0 || bytes > DownloadBudget {
		return DownloadResult{}, errDownloadFailed
	}
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, "https://speed.cloudflare.com/__down?bytes="+strconv.FormatUint(bytes, 10), nil)
	if err != nil {
		return DownloadResult{}, errDownloadFailed
	}
	request.Header.Set("Accept-Encoding", "identity")
	started := time.Now()
	requestContext, stop := context.WithCancel(ctx)
	defer stop()
	request = request.WithContext(requestContext)
	response, err := client.Do(request)
	if err != nil {
		value := DownloadResult{Setup: time.Since(started), End: "headers_failed"}
		var failure *Failure
		if errors.As(err, &failure) {
			return value, failure
		}
		return value, Classify(err, false)
	}
	defer func() { _ = response.Body.Close() }()
	if encoding := response.Header.Get("Content-Encoding"); encoding != "" && encoding != "identity" {
		return DownloadResult{}, errDownloadFailed
	}
	if response.StatusCode != http.StatusOK {
		return DownloadResult{}, &Failure{Code: "target_http_failed", Stage: "target_https", Reason: strconv.Itoa(response.StatusCode)}
	}
	setup := time.Since(started)
	bodyStarted := time.Now()
	var window atomic.Bool
	windowDuration := 1500 * time.Millisecond
	endReason := "sample_window"
	if deadline, ok := ctx.Deadline(); ok {
		available := time.Until(deadline) - 100*time.Millisecond
		if available < windowDuration {
			windowDuration = max(0, available)
			endReason = "budget_window"
		}
	}
	timer := time.AfterFunc(windowDuration, func() { window.Store(true); stop() })
	defer timer.Stop()

	buf := make([]byte, 32*1024)
	var total uint64
	var readErr error
	var winRates [3]float64
	winCount := 0
	lastTick := bodyStarted
	var lastBytes uint64
	converged := false

	for total < bytes {
		remaining := bytes - total
		chunk := buf
		if uint64(len(chunk)) > remaining {
			chunk = buf[:remaining]
		}
		n, err := response.Body.Read(chunk)
		if n > 0 {
			total += uint64(n)
			now := time.Now()
			if dt := now.Sub(lastTick); dt >= 100*time.Millisecond {
				rate := float64(total-lastBytes) / dt.Seconds()
				winRates[winCount%3] = rate
				winCount++
				lastTick = now
				lastBytes = total
				elapsed := now.Sub(bodyStarted)
				// Fast-abort stalled/crawling nodes after 250ms.
				if elapsed >= 250*time.Millisecond && total < 64*1024 {
					window.Store(true)
					stop()
					break
				}
				// Early steady-state convergence once >=350ms, >=512KiB, and <10% spread.
				if elapsed >= 350*time.Millisecond && total >= 512*1024 && winCount >= 3 {
					lo, hi := winRates[0], winRates[0]
					sum := 0.0
					for _, r := range winRates {
						if r < lo {
							lo = r
						}
						if r > hi {
							hi = r
						}
						sum += r
					}
					if avg := sum / 3.0; avg > 0 && (hi-lo)/avg < 0.10 {
						converged = true
						window.Store(true)
						stop()
						break
					}
				}
			}
		}
		if err != nil {
			if !errors.Is(err, io.EOF) {
				readErr = err
			}
			break
		}
	}

	duration := time.Since(bodyStarted)
	value := DownloadResult{Bytes: total, Duration: duration, Setup: setup, End: "transfer_failed"}
	if duration > 0 {
		value.BytesPerSecond = float64(total) / duration.Seconds()
	}
	if ctx.Err() != nil {
		value.End = "total_timeout"
		if errors.Is(ctx.Err(), context.Canceled) {
			value.End = "cancelled"
		}
		return value, ctx.Err()
	}
	if converged {
		value.End = "sample_window"
		return value, nil
	}
	if window.Load() {
		value.End = endReason
		if total >= 64*1024 && duration >= 100*time.Millisecond {
			return value, nil
		}
		return value, ErrDownloadIncomplete
	}
	if readErr != nil {
		value.End = "body_interrupted"
		failure := Classify(readErr, false)
		return value, &Failure{Code: "download_body_interrupted", Stage: "download_body", Reason: failure.Code, cause: readErr}
	}
	if total != bytes {
		value.End = "body_short"
		return value, ErrDownloadIncomplete
	}
	value.End = "byte_cap"
	if duration <= 0 {
		return value, errDownloadFailed
	}
	return value, nil
}
