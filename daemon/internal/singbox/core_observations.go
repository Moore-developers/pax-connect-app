package singbox

import (
	"context"
	"crypto/rand"
	"github.com/sagernet/sing-box/experimental/paxobs"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/telemetry"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

const (
	// byteBucket is the per-flow byte merge window: samples are 5 s wide (history-storage §4.3).
	byteBucket            = 5 * time.Second
	maxObservationRecords = 32768
	maxObservationBytes   = 8 << 20
	flowShardCount        = 64
)

type observedFlow struct {
	fact          config.FlowFact
	rejectionRule string
	at            time.Time
	up, down      uint64
	pendingUp     atomic.Uint64
	pendingDown   atomic.Uint64
	dirty         atomic.Bool
	closed        atomic.Bool
	mainProxy     bool
}

type flowShard struct {
	mu           sync.Mutex
	flows        map[string]*observedFlow
	dirty        map[string]*observedFlow
	liveUpload   atomic.Uint64
	liveDownload atomic.Uint64
	_            [128]byte
}

type pendingSample struct {
	at       time.Time
	fact     config.FlowFact
	up, down uint64
}

type coreObservations struct {
	probeMu              sync.Mutex
	probeActive          atomic.Bool
	probes               map[string]*currentPathLease
	probeIDs             map[string]*currentPathLease
	baseline             *activeBaseline
	collecting           atomic.Bool
	epochPrefix          atomic.Pointer[string]
	flowCount            atomic.Int64
	dirtyCount           atomic.Int64
	_                    [128]byte
	trafficArmed         atomic.Bool
	_                    [128]byte
	trafficWake          chan struct{}
	onFirstDirty         func()
	shards               [flowShardCount]flowShard
	mu                   sync.Mutex
	session              string
	epoch                uint64
	sequence, lostBefore uint64
	bytes                int
	ring                 []config.Observation
	ringHead             int
	ringLen              int
	totals               map[string]config.UsageCounter
	notify               chan struct{}
	ringSink             func(config.Observation)
	onProxyOutcome       func(bool)
	lastDirectSuccessNS  atomic.Int64
	lastDirectFailureNS  atomic.Int64
}

func newCoreObservations() *coreObservations {
	sess := rand.Text()
	o := &coreObservations{
		probes:      map[string]*currentPathLease{},
		probeIDs:    map[string]*currentPathLease{},
		session:     sess,
		totals:      map[string]config.UsageCounter{},
		notify:      make(chan struct{}, 1),
		trafficWake: make(chan struct{}, 1),
	}
	prefix := sess + "/0/"
	o.epochPrefix.Store(&prefix)
	for i := range o.shards {
		o.shards[i].flows = map[string]*observedFlow{}
		o.shards[i].dirty = map[string]*observedFlow{}
	}
	return o
}

func (o *coreObservations) shardFor(id string) *flowShard {
	var h uint64 = 14695981039346656037
	for i := 0; i < len(id); i++ {
		h ^= uint64(id[i])
		h *= 1099511628211
	}
	return &o.shards[h&(flowShardCount-1)]
}

func (o *coreObservations) setEpochLocked(epoch uint64) {
	o.epoch = epoch
	prefix := o.session + "/" + strconv.FormatUint(epoch, 10) + "/"
	o.epochPrefix.Store(&prefix)
}

// setFlow and flowSnapshot are package-internal helpers for tests.
func (o *coreObservations) setFlow(id string, f *observedFlow) {
	s := o.shardFor(id)
	s.mu.Lock()
	if _, exists := s.flows[id]; !exists {
		o.flowCount.Add(1)
	}
	s.flows[id] = f
	s.mu.Unlock()
}

func (o *coreObservations) deleteFlow(id string) {
	s := o.shardFor(id)
	s.mu.Lock()
	if _, exists := s.flows[id]; exists {
		delete(s.flows, id)
		o.flowCount.Add(-1)
	}
	if _, exists := s.dirty[id]; exists {
		delete(s.dirty, id)
		o.dirtyCount.Add(-1)
	}
	s.mu.Unlock()
}

func (o *coreObservations) flowFact(id string) (config.FlowFact, bool) {
	s := o.shardFor(id)
	s.mu.Lock()
	defer s.mu.Unlock()
	f := s.flows[id]
	if f == nil {
		return config.FlowFact{}, false
	}
	return f.fact, true
}

func (o *coreObservations) SetRingSink(sink func(config.Observation)) {
	o.mu.Lock()
	o.ringSink = sink
	o.mu.Unlock()
}

func (o *coreObservations) snapshotRecords() []config.Observation {
	o.mu.Lock()
	defer o.mu.Unlock()
	out := make([]config.Observation, o.ringLen)
	capN := len(o.ring)
	for i := 0; i < o.ringLen; i++ {
		out[i] = o.ring[(o.ringHead+i)%capN]
	}
	return out
}

func (o *coreObservations) append(e config.Observation) {
	o.sequence++
	e.Session = o.session
	e.Sequence = o.sequence
	size := observationSize(e)
	capN := len(o.ring)
	for o.ringLen > 0 && (o.ringLen >= maxObservationRecords || o.bytes+size > maxObservationBytes) {
		oldest := o.ring[o.ringHead]
		o.bytes -= observationSize(oldest)
		o.lostBefore = oldest.Sequence + 1
		o.ring[o.ringHead] = config.Observation{}
		o.ringHead++
		if o.ringHead == capN {
			o.ringHead = 0
		}
		o.ringLen--
	}
	if o.ringLen == capN {
		newCap := capN * 2
		if newCap == 0 {
			newCap = 256
		} else if newCap > maxObservationRecords {
			newCap = maxObservationRecords
		}
		next := make([]config.Observation, newCap)
		if o.ringLen > 0 {
			first := copy(next, o.ring[o.ringHead:])
			if first < o.ringLen {
				copy(next[first:], o.ring[:o.ringLen-first])
			}
		}
		o.ring = next
		o.ringHead = 0
		capN = newCap
	}
	tail := o.ringHead + o.ringLen
	if tail >= capN {
		tail -= capN
	}
	o.ring[tail] = e
	o.ringLen++
	o.bytes += size
	if o.ringSink != nil {
		o.ringSink(e)
	}
	select {
	case o.notify <- struct{}{}:
	default:
	}
}

func observationSize(e config.Observation) int {
	size := len(e.Raw) + 1024
	if e.Flow == nil {
		return size
	}
	size += len(e.Flow.Rule)
	if e.Flow.DNS != nil {
		for _, answer := range e.Flow.DNS.Answers {
			size += len(answer) + 16
		}
	}
	return size
}

func (o *coreObservations) snapshotActiveFlows() []config.FlowFact {
	out := make([]config.FlowFact, 0, max(0, o.flowCount.Load()))
	for i := range o.shards {
		s := &o.shards[i]
		s.mu.Lock()
		for _, f := range s.flows {
			out = append(out, f.fact)
		}
		s.mu.Unlock()
	}
	return out
}

func (o *coreObservations) capture(e paxobs.Event) {
	if o.captureProbe(e) || e.Stage == "detour" {
		return
	}
	if e.ID == "" && e.Stage == "diagnostic" {
		if e.Level == "error" || e.Level == "warn" {
			raw, _, _ := telemetry.ScrubRaw(e.Raw)
			o.mu.Lock()
			o.append(config.Observation{At: e.At, Kind: "diagnostic", Raw: raw, Level: e.Level})
			o.mu.Unlock()
		}
		return
	}

	s := o.shardFor(e.ID)
	s.mu.Lock()
	f := s.flows[e.ID]
	if e.Stage == "accepted" {
		if e.Inbound != "tun" && e.Inbound != "mixed" {
			s.mu.Unlock()
			return
		}
		if o.flowCount.Load() >= 20000 {
			s.mu.Unlock()
			o.mu.Lock()
			o.sequence++
			o.lostBefore = o.sequence + 1
			o.mu.Unlock()
			return
		}
		prefix := *o.epochPrefix.Load()
		key := prefix + e.ID
		fact := config.FlowFact{Key: key, StartedAt: e.At, Domain: e.Domain, IP: validObservedIP(e.IP), Port: e.Port, Transport: e.Network, Direction: "unknown", EstablishmentState: "not_measurable", Purpose: "access", Phase: "routing", Process: e.Process, ProcessStatus: e.ProcessStatus}
		if fact.IP != "" {
			fact.IPSource = "destination"
		}
		if e.Purpose == "dns" {
			fact.Purpose, fact.Direction, fact.RouteName = "dns", "dns", "Pax DNS"
			fact.Phase = "dns"
			fact.DNS = &config.DNSFact{QueryType: e.QueryType}
			recordFlowRule(&fact, e.Rule, e.At)
		}
		if _, exists := s.flows[e.ID]; !exists {
			o.flowCount.Add(1)
		}
		s.flows[e.ID] = &observedFlow{fact: fact}
		s.mu.Unlock()
		return
	}
	if f == nil {
		s.mu.Unlock()
		return
	}
	if e.Stage == "dns_control" {
		delete(s.flows, e.ID)
		o.flowCount.Add(-1)
		if _, ok := s.dirty[e.ID]; ok {
			delete(s.dirty, e.ID)
			o.dirtyCount.Add(-1)
		}
		s.mu.Unlock()
		return
	}
	if e.Stage == "identity" {
		f.fact.Process, f.fact.ProcessStatus = e.Process, e.ProcessStatus
		s.mu.Unlock()
		return
	}
	if e.Stage == "bytes" {
		at := e.At.UTC().Truncate(byteBucket).Add(byteBucket)
		var flushSample pendingSample
		var hasFlush bool
		if !f.at.IsZero() && !at.Equal(f.at) {
			flushSample, hasFlush = o.extractSampleLocked(s, e.ID, f)
		}
		f.at = at
		up := uint64(max(0, e.Upload))
		down := uint64(max(0, e.Download))
		if up > 0 {
			s.liveUpload.Add(up)
		}
		if down > 0 {
			s.liveDownload.Add(down)
		}
		if (up > 0 || down > 0) && o.trafficArmed.Load() && o.trafficArmed.Swap(false) {
			select {
			case o.trafficWake <- struct{}{}:
			default:
			}
		}
		f.up += up
		f.down += down
		if f.up > 0 || f.down > 0 {
			f.dirty.Store(true)
			if _, ok := s.dirty[e.ID]; !ok {
				if o.dirtyCount.Add(1) == 1 && o.onFirstDirty != nil {
					o.onFirstDirty()
				}
			}
			s.dirty[e.ID] = f
		}
		s.mu.Unlock()
		if hasFlush {
			o.mu.Lock()
			o.appendSampleLocked(flushSample)
			o.mu.Unlock()
		}
		return
	}
	if e.Stage == "matched" {
		f.rejectionRule = ""
		if recordFlowRule(&f.fact, e.Rule, e.At) {
			f.rejectionRule = e.Rule
		}
		if e.Process != "" {
			f.fact.Process, f.fact.ProcessStatus = e.Process, "identified"
		}
		if e.Network != "" {
			f.fact.Transport = e.Network
		}
		if e.Domain != "" {
			f.fact.Domain = e.Domain
		}
		s.mu.Unlock()
		return
	}
	if e.Stage == "routed" {
		f.rejectionRule = ""
		f.fact.Transport = e.Network
		f.fact.Domain = e.Domain
		f.fact.IP = validObservedIP(e.IP)
		f.fact.IPSource = "not_observed"
		if f.fact.IP != "" {
			f.fact.IPSource = "destination"
		} else if e.Outbound != "direct" {
			f.fact.IPSource = "proxy_domain"
		}
		f.fact.Process = e.Process
		if e.Process != "" {
			f.fact.ProcessStatus = "identified"
		}
		f.fact.Port = e.Port
		recordFlowRule(&f.fact, e.Rule, e.At)
		f.fact.RouteID = e.Outbound
		f.mainProxy = e.Outbound == "proxy"
		for _, tag := range e.Chain {
			if tag == "proxy" {
				f.mainProxy = true
			}
			if strings.HasPrefix(tag, "pax-node-") {
				f.fact.RouteID = tag
			}
		}
		f.fact.Direction = "proxy"
		if e.Outbound == "direct" && f.fact.RouteID == "direct" {
			f.fact.Direction = "direct"
		}
		f.fact.RouteName = f.fact.RouteID
		f.fact.Evidence = "native_tracker"
		e.Stage = "started"
	}
	if e.Stage == "dial_started" {
		f.fact.Phase = "connecting"
		e.Stage = "phase"
	}
	if e.Stage == "dns_started" {
		e.Stage = "started"
	}
	if e.Stage == "connected" {
		f.fact.IP, f.fact.IPSource = e.IP, e.IPSource
		if f.mainProxy && o.onProxyOutcome != nil {
			o.onProxyOutcome(true)
		} else if f.fact.Direction == "direct" && f.fact.Purpose != "dns" {
			o.lastDirectSuccessNS.Store(time.Now().UnixNano())
		}
	}
	if e.Stage == "failed" && f.fact.Purpose != "dns" {
		if f.mainProxy && o.onProxyOutcome != nil {
			o.onProxyOutcome(false)
		} else if f.fact.Direction == "direct" {
			o.lastDirectFailureNS.Store(time.Now().UnixNano())
		}
	}
	if e.Stage == "dns_upstream" {
		if f.fact.Purpose != "dns" || f.fact.DNS == nil {
			s.mu.Unlock()
			return
		}
		proof := *f.fact.DNS
		proof.Upstream, proof.Outbound, proof.Pool, proof.UpstreamAt = e.IP, e.Outbound, e.Rule, e.At
		f.fact.DNS = &proof
		s.mu.Unlock()
		return // Publish with this query's final response, never as a business flow.
	}

	if e.Stage == "dns_response" {
		queryType := ""
		if f.fact.DNS != nil {
			queryType = f.fact.DNS.QueryType
		}
		proof := config.DNSFact{}
		if f.fact.DNS != nil {
			proof = *f.fact.DNS
		}
		proof.QueryType, proof.Result, proof.Answers = queryType, e.DNSResult, append([]string(nil), e.Answers...)
		f.fact.DNS = &proof
		f.fact.ResponseKnown, f.fact.ResponseMS = true, uint64(max(0, e.Duration.Milliseconds()))
		f.fact.EstablishmentState, f.fact.EstablishmentMS, f.fact.Evidence = "response_ready", f.fact.ResponseMS, "dns_response"
		e.Stage = "ready"
		if e.Code != "" {
			e.Stage = "failed"
		}
	}
	if e.Stage == "ready" {
		f.fact.EstablishmentState = "ready"
		f.fact.EstablishmentMS = uint64(max(0, e.Duration.Milliseconds()))
		if e.Rule == "first_response" {
			f.fact.Evidence = "first_response"
			f.fact.EstablishmentState = "response_ready"
		}
	}
	if e.Stage == "response" {
		f.fact.ResponseKnown = true
		f.fact.ResponseMS = uint64(max(0, e.Duration.Milliseconds()))
		if f.fact.EstablishmentState != "ready" {
			f.fact.EstablishmentState = "response_ready"
			f.fact.EstablishmentMS = f.fact.ResponseMS
			f.fact.Evidence = "first_response"
		}
	}
	if e.Stage == "rejected" {
		if f.fact.RoutingMatchedAt.IsZero() {
			f.fact.RoutingMatchedAt = e.At
		}
		f.fact.Direction = "blocked"
		f.fact.EstablishmentState = "failed"
		f.fact.Failure = "rule_rejected"
		if f.rejectionRule != "" {
			f.fact.Rule = f.rejectionRule
		}
	}
	if e.Stage == "failed" {
		f.fact.EstablishmentState = "failed"
		f.fact.Failure = "connection_failed"
		if e.Code != "" {
			f.fact.Failure = e.Code
		}
	}
	var closeSample pendingSample
	var hasCloseSample bool
	if e.Stage == "closed" {
		f.closed.Store(true)
		closeSample, hasCloseSample = o.extractSampleLocked(s, e.ID, f)
		at := e.At
		f.fact.ClosedAt = &at
	}
	fact := f.fact
	if e.Stage == "closed" {
		delete(s.flows, e.ID)
		o.flowCount.Add(-1)
		if _, ok := s.dirty[e.ID]; ok {
			delete(s.dirty, e.ID)
			o.dirtyCount.Add(-1)
		}
	}
	s.mu.Unlock()

	var safe string
	if e.Raw != "" {
		safe, _, _ = telemetry.ScrubRaw(e.Raw)
	}
	o.mu.Lock()
	if hasCloseSample {
		o.appendSampleLocked(closeSample)
	}
	o.append(config.Observation{At: e.At, Kind: e.Stage, Flow: &fact, Raw: safe, Level: e.Level, Code: fact.Failure})
	o.mu.Unlock()
}
func validObservedIP(ip string) string {
	if ip == "invalid IP" {
		return ""
	}
	return ip
}
func (o *coreObservations) seal() {
	var samples []pendingSample
	var closed []config.Observation
	now := time.Now()
	for i := range o.shards {
		s := &o.shards[i]
		s.mu.Lock()
		for id, f := range s.flows {
			f.closed.Store(true)
			if sample, ok := o.extractSampleLocked(s, id, f); ok {
				samples = append(samples, sample)
			}
			at := now
			f.fact.ClosedAt = &at
			fact := f.fact
			closed = append(closed, config.Observation{At: at, Kind: "closed", Flow: &fact})
			delete(s.flows, id)
			o.flowCount.Add(-1)
		}
		if n := len(s.dirty); n > 0 {
			clear(s.dirty)
			o.dirtyCount.Add(-int64(n))
		}
		s.mu.Unlock()
	}
	if len(samples) == 0 && len(closed) == 0 {
		return
	}
	o.mu.Lock()
	defer o.mu.Unlock()
	for _, sample := range samples {
		o.appendSampleLocked(sample)
	}
	for _, obs := range closed {
		o.append(obs)
	}
}

func (o *coreObservations) directHealthy(now time.Time) bool {
	if o == nil {
		return false
	}
	okNS := o.lastDirectSuccessNS.Load()
	if okNS == 0 {
		return false
	}
	failNS := o.lastDirectFailureNS.Load()
	if failNS > okNS && now.UnixNano()-failNS < int64(5*time.Second) {
		return false
	}
	return now.UnixNano()-okNS <= int64(30*time.Second)
}

func (o *coreObservations) setCollecting(v bool) {
	if o == nil {
		return
	}
	prev := o.collecting.Swap(v)
	if prev != v && o.notify != nil {
		select {
		case o.notify <- struct{}{}:
		default:
		}
	}
}

// IsCollecting reports whether this in-process runtime is actively collecting observations.
func (r *CoreRuntime) IsCollecting() bool {
	return r != nil && r.observations != nil && r.observations.collecting.Load()
}

// ObservationNotify returns a channel signaled whenever a new observation is appended.
func (r *CoreRuntime) ObservationNotify() <-chan struct{} {
	return r.observations.notify
}

// SetObservationRingSink registers a non-blocking sink invoked on every appended observation.
func (r *CoreRuntime) SetObservationRingSink(sink func(config.Observation)) {
	r.observations.SetRingSink(sink)
}

// ReadObservations reads replayable Pax facts without taking the lifecycle owner lock.
func (r *CoreRuntime) ReadObservations(ctx context.Context, session string, after uint64, limit int) config.ObservationBatch {
	o := r.observations
	o.flushDueSamples(time.Now())
	o.mu.Lock()
	defer o.mu.Unlock()
	b := config.ObservationBatch{Session: o.session, HighWater: o.sequence, LostBefore: o.lostBefore, Collecting: o.collecting.Load()}
	if session != "" && session != o.session || after > o.sequence {
		b.ResetRequired = true
		after = 0
	}
	if after+1 < o.lostBefore {
		b.ResetRequired = true
	}
	if limit <= 0 || limit > 256 {
		limit = 256
	}
	if o.ringLen == 0 || after >= o.sequence {
		return b
	}
	capN := len(o.ring)
	start := 0
	if after > 0 {
		oldestSeq := o.ring[o.ringHead].Sequence
		if after >= oldestSeq {
			start = sort.Search(o.ringLen, func(i int) bool {
				idx := o.ringHead + i
				if idx >= capN {
					idx -= capN
				}
				return o.ring[idx].Sequence > after
			})
		}
	}
	remaining := o.ringLen - start
	if remaining <= 0 {
		return b
	}
	b.Records = make([]config.Observation, 0, min(limit, remaining))
	bytes := 0
	for i := start; i < o.ringLen; i++ {
		if ctx.Err() != nil {
			break
		}
		idx := o.ringHead + i
		if idx >= capN {
			idx -= capN
		}
		e := o.ring[idx]
		bytes += observationSize(e)
		if bytes > 1<<20 || len(b.Records) >= limit {
			break
		}
		b.Records = append(b.Records, e)
	}
	return b
}

// recordFlowRule keeps the normal rule identity and reports whether a rejection
// would carry an unavailable-route reason.
func recordFlowRule(f *config.FlowFact, raw string, at time.Time) bool {
	previous := f.Rule + "\x00" + f.RuleSource
	defer func() {
		if raw != "" && (f.RoutingMatchedAt.IsZero() || previous != f.Rule+"\x00"+f.RuleSource) {
			f.RoutingMatchedAt = at
		}
	}()
	if evidence, ok := config.RecordedRoutingEvidence(raw); ok {
		f.Rule = evidence.Method + "=" + evidence.Target
		f.RuleSource = "Pax 包：" + evidence.Package
		return evidence.UnavailableRoute != ""
	}
	f.Rule = raw
	f.RuleSource = "内核规则"
	return false
}
