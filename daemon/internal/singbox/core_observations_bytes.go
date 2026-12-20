package singbox

import (
	"time"

	"pax-connect/daemon/internal/config"
)

func (o *coreObservations) extractSampleLocked(s *flowShard, id string, f *observedFlow) (pendingSample, bool) {
	// Clear dirty BEFORE draining atomic byte counters so concurrent lock-free writers
	// either have their Add observed by Swap(0) or observe dirty==false and re-mark dirty.
	f.dirty.Store(false)
	up := f.up + f.pendingUp.Swap(0)
	down := f.down + f.pendingDown.Swap(0)
	if up == 0 && down == 0 {
		if id != "" {
			if _, ok := s.dirty[id]; ok {
				delete(s.dirty, id)
				o.dirtyCount.Add(-1)
			}
		}
		return pendingSample{}, false
	}
	at := f.at
	if at.IsZero() {
		at = time.Now().UTC().Truncate(byteBucket).Add(byteBucket)
	}
	sample := pendingSample{at: at, fact: f.fact, up: up, down: down}
	f.up = 0
	f.down = 0
	f.at = time.Time{}
	if id != "" {
		if _, ok := s.dirty[id]; ok {
			delete(s.dirty, id)
			o.dirtyCount.Add(-1)
		}
	}
	return sample, true
}

// bindFlowBytes resolves a direct per-flow lock-free byte updater once at connection
// routing time. Per-packet calls perform atomic adds only; shard mutex is acquired at
// most once per 5 s flush bucket on the clean->dirty transition.
func (o *coreObservations) bindFlowBytes(id string) func(upload, download int64) {
	if id == "" {
		return nil
	}
	s := o.shardFor(id)
	s.mu.Lock()
	f := s.flows[id]
	s.mu.Unlock()
	if f == nil {
		return nil
	}
	return func(upload, download int64) {
		if upload > 0 {
			u := uint64(upload)
			s.liveUpload.Add(u)
			f.pendingUp.Add(u)
		}
		if download > 0 {
			d := uint64(download)
			s.liveDownload.Add(d)
			f.pendingDown.Add(d)
		}
		if upload <= 0 && download <= 0 {
			return
		}
		if o.trafficArmed.Load() && o.trafficArmed.Swap(false) {
			select {
			case o.trafficWake <- struct{}{}:
			default:
			}
		}
		if !f.dirty.Load() && !f.closed.Load() && f.dirty.CompareAndSwap(false, true) {
			o.markFlowDirty(s, id, f)
		}
	}
}

func (o *coreObservations) markFlowDirty(s *flowShard, id string, f *observedFlow) {
	s.mu.Lock()
	if s.flows[id] != f || f.closed.Load() {
		f.dirty.Store(false)
		s.mu.Unlock()
		return
	}
	if f.at.IsZero() {
		f.at = time.Now().UTC().Truncate(byteBucket).Add(byteBucket)
	}
	if _, ok := s.dirty[id]; !ok {
		s.dirty[id] = f
		if o.dirtyCount.Add(1) == 1 && o.onFirstDirty != nil {
			o.onFirstDirty()
		}
	}
	s.mu.Unlock()
}

func (o *coreObservations) appendSampleLocked(sample pendingSample) {
	fact := sample.fact
	o.append(config.Observation{At: sample.at, Kind: "sample", Flow: &fact, Upload: sample.up, Download: sample.down})
	total := o.totals[fact.RouteID]
	total.Tag = fact.RouteID
	total.Upload += sample.up
	total.Download += sample.down
	o.totals[total.Tag] = total
}

// LiveByteTotals returns lock-free, strictly monotonic session byte totals so 1Hz speed ticks
// never dip to zero when a flow flushes a 5s bucket or closes between shard and totals locks.
func (r *CoreRuntime) LiveByteTotals() (up, down uint64) {
	return r.observations.liveTotals()
}

func (o *coreObservations) liveTotals() (up, down uint64) {
	for i := range o.shards {
		up += o.shards[i].liveUpload.Load()
		down += o.shards[i].liveDownload.Load()
	}
	return up, down
}

// ArmTrafficWake arms a one-shot wake channel that fires on the very next non-zero
// upload or download byte so StartLiveShmPump can idle-park with 0 timers at 0 B/s.
func (r *CoreRuntime) ArmTrafficWake() <-chan struct{} {
	if r == nil || r.observations == nil {
		return nil
	}
	// Drain any stale token before arming.
	select {
	case <-r.observations.trafficWake:
	default:
	}
	r.observations.trafficArmed.Store(true)
	return r.observations.trafficWake
}

// FlushExpiredSamples flushes any 5 s byte buckets whose window has elapsed into the observation
// ring and SHM sink so long-lived keep-alive flows never stall in shard memory when SHM streaming
// bypasses ReadObservations. Zero lock and zero allocation when no dirty buckets exist.
func (r *CoreRuntime) FlushExpiredSamples(now time.Time) {
	if r == nil || r.observations == nil {
		return
	}
	r.observations.flushDueSamples(now)
}

func (o *coreObservations) flushDueSamples(now time.Time) {
	if o.dirtyCount.Load() <= 0 {
		return
	}
	cutoff := now.UTC().Truncate(time.Second)
	var due []pendingSample
	for i := range o.shards {
		s := &o.shards[i]
		s.mu.Lock()
		for id, f := range s.dirty {
			if !f.at.After(cutoff) {
				if sample, ok := o.extractSampleLocked(s, id, f); ok {
					due = append(due, sample)
				}
			}
		}
		s.mu.Unlock()
	}
	if len(due) == 0 {
		return
	}
	o.mu.Lock()
	for _, sample := range due {
		o.appendSampleLocked(sample)
	}
	o.mu.Unlock()
}
