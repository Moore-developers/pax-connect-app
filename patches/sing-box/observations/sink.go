// Package paxobs provides a passive, bounded-observer seam. It performs no I/O
// and never changes routing, forwarding, or protocol handshake behavior.
package paxobs

import (
	"context"
	"crypto/rand"
	"encoding/binary"
	"encoding/hex"
	"sync"
	"sync/atomic"
	"time"
)

var (
	flowIDPrefix [8]byte
	flowIDSeq    atomic.Uint64
)

func init() {
	if _, err := rand.Read(flowIDPrefix[:]); err != nil {
		binary.BigEndian.PutUint64(flowIDPrefix[:], uint64(time.Now().UnixNano()))
	}
}

func nextFlowID() string {
	var raw [16]byte
	copy(raw[:8], flowIDPrefix[:])
	binary.BigEndian.PutUint64(raw[8:], flowIDSeq.Add(1))
	var dst [32]byte
	hex.Encode(dst[:], raw[:])
	return string(dst[:])
}

// ByteBinder optionally binds a direct per-flow byte counter callback once at
// tracker creation time so per-packet updates bypass context lookups, event
// struct copies, and flow map hashing. Returning nil falls back to Emit.
type ByteBinder func(flowID string) func(upload, download int64)

type byteBinderKey struct{}

// WithByteBinder attaches an optional fast-path byte binder to the runtime context.
func WithByteBinder(ctx context.Context, binder ByteBinder) context.Context {
	return context.WithValue(ctx, byteBinderKey{}, binder)
}

// Event contains value-only runtime evidence. The consumer must not block forwarding.
type Event struct {
	Purpose, IPSource, ProcessStatus, Code, QueryType, DNSResult                         string
	Answers                                                                              []string
	ID, Stage, Source, Inbound, Network, Domain, IP, Process, Outbound, Rule, Raw, Level string
	Chain                                                                                []string
	Port                                                                                 uint16
	At                                                                                   time.Time
	Duration                                                                             time.Duration
	Upload, Download                                                                     int64
}
type sinkKey struct{}
type flowKey struct{}
type flowState struct {
	id                           string
	mu                           sync.Mutex
	dial                         time.Time
	ready                        bool
	responded                    atomic.Bool
	process, processStatus, rule string
}

// WithSink attaches a process-owned observer to the runtime context.
func WithSink(ctx context.Context, emit func(Event)) context.Context {
	return context.WithValue(ctx, sinkKey{}, emit)
}

// WithConnection establishes one identity inherited by logging and trackers.
func WithConnection(ctx context.Context) context.Context {
	if ctx.Value(sinkKey{}) == nil {
		return ctx
	}
	if _, ok := ctx.Value(flowKey{}).(*flowState); ok {
		return ctx
	}
	return context.WithValue(ctx, flowKey{}, &flowState{id: nextFlowID()})
}

// ID returns the identity only when established at the routing boundary.
func ID(ctx context.Context) string {
	if s, ok := ctx.Value(flowKey{}).(*flowState); ok {
		return s.id
	}
	return ""
}

// Emit synchronously invokes the nonblocking owner callback with a value snapshot.
func Emit(ctx context.Context, e Event) {
	emit, _ := ctx.Value(sinkKey{}).(func(Event))
	if emit == nil {
		return
	}
	s, _ := ctx.Value(flowKey{}).(*flowState)
	if s != nil {
		e.ID = s.id
	}
	if e.ID == "" && e.Stage != "diagnostic" {
		return
	}
	if s != nil && (e.Stage == "identity" || e.Stage == "matched") {
		s.mu.Lock()
		if e.Stage == "identity" {
			s.process, s.processStatus = e.Process, e.ProcessStatus
		} else {
			s.rule = e.Rule
		}
		s.mu.Unlock()
	}
	e.At = time.Now()
	emit(e)
}

// DialStarted records monotonic time after route preparation.
func DialStarted(ctx context.Context) {
	if s, ok := ctx.Value(flowKey{}).(*flowState); ok {
		s.mu.Lock()
		s.dial = time.Now()
		s.mu.Unlock()
		Emit(ctx, Event{Stage: "dial_started"})
	}
}

// DialResult reports an observed failure, or a proven transport-ready completion.
func DialResult(ctx context.Context, err error, ready bool) {
	s, ok := ctx.Value(flowKey{}).(*flowState)
	if !ok {
		return
	}
	s.mu.Lock()
	start := s.dial
	if ready && s.ready {
		s.mu.Unlock()
		return
	}
	if ready {
		s.ready = true
	}
	s.mu.Unlock()
	if start.IsZero() {
		return
	}
	if err != nil {
		Emit(ctx, Event{Stage: "failed", Duration: time.Since(start), Raw: err.Error(), Level: "error", Code: FailureCode(err)})
	} else if ready {
		Emit(ctx, Event{Stage: "ready", Duration: time.Since(start)})
	}
}

func (s *flowState) markResponded(emit func(Event)) {
	if s.responded.Load() {
		return
	}
	s.mu.Lock()
	if s.responded.Load() || s.dial.IsZero() {
		s.mu.Unlock()
		return
	}
	s.responded.Store(true)
	s.ready = true
	start := s.dial
	s.mu.Unlock()
	if emit != nil {
		emit(Event{ID: s.id, Stage: "response", Duration: time.Since(start), Rule: "first_response", At: time.Now()})
	}
}

// ResponseReceived observes the first inbound payload on the existing tracker.
// It proves the channel responded, while duration remains an upper bound.
func ResponseReceived(ctx context.Context, bytes int64) {
	if bytes <= 0 {
		return
	}
	s, ok := ctx.Value(flowKey{}).(*flowState)
	if !ok || s.responded.Load() {
		return
	}
	emit, _ := ctx.Value(sinkKey{}).(func(Event))
	s.markResponded(emit)
}

// BindByteCounters resolves per-connection upload/download observers once at
// tracker creation so the packet hot path performs zero context lookups.
func BindByteCounters(ctx context.Context) (onUpload func(int64), onDownload func(int64)) {
	emit, _ := ctx.Value(sinkKey{}).(func(Event))
	if emit == nil {
		return nil, nil
	}
	s, _ := ctx.Value(flowKey{}).(*flowState)
	if s == nil {
		return nil, nil
	}
	if binder, _ := ctx.Value(byteBinderKey{}).(ByteBinder); binder != nil {
		if fast := binder(s.id); fast != nil {
			return func(n int64) {
					if n > 0 {
						fast(n, 0)
					}
				}, func(n int64) {
					if n > 0 {
						if !s.responded.Load() {
							s.markResponded(emit)
						}
						fast(0, n)
					}
				}
		}
	}
	id := s.id
	return func(n int64) {
			if n > 0 {
				emit(Event{ID: id, Stage: "bytes", Upload: n, At: time.Now()})
			}
		}, func(n int64) {
			if n > 0 {
				if !s.responded.Load() {
					s.markResponded(emit)
				}
				emit(Event{ID: id, Stage: "bytes", Download: n, At: time.Now()})
			}
		}
}

// Rule names are immutable labels captured when a table is constructed. They
// contain caller-owned display values only, never alter match or outbound logic.
type ruleNamesKey struct{}
type ruleNamesState struct {
	values atomic.Pointer[[]string]
}

func WithRuleNames(ctx context.Context) context.Context {
	return context.WithValue(ctx, ruleNamesKey{}, &ruleNamesState{})
}
func SetRuleNames(ctx context.Context, names []string) {
	if state, ok := ctx.Value(ruleNamesKey{}).(*ruleNamesState); ok {
		cp := append([]string(nil), names...)
		state.values.Store(&cp)
	}
}
func RuleNames(ctx context.Context) []string {
	if state, ok := ctx.Value(ruleNamesKey{}).(*ruleNamesState); ok {
		if p := state.values.Load(); p != nil {
			return *p
		}
	}
	return nil
}
