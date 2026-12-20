package controller

import "time"

// isInProcessCollecting reports whether the bound in-process core runtime is actively collecting.
func (in *historyIngest) isInProcessCollecting() bool {
	if in == nil || in.core == nil {
		return false
	}
	if rt, ok := in.core.(interface{ IsInProcessCollecting() bool }); ok {
		return rt.IsInProcessCollecting()
	}
	return false
}

// currentCoverage returns the latest coverageSpan, extending `last` on-demand to `now` when
// running in-process against an actively collecting core (zero-heartbeat liveness proof).
func (in *historyIngest) currentCoverage(now time.Time) *coverageSpan {
	if in == nil {
		return nil
	}
	proof := in.coverage.Load()
	if proof == nil {
		return nil
	}
	if proof.collecting && in.isInProcessCollecting() && now.After(proof.last) {
		extended := *proof
		extended.last = now
		return &extended
	}
	return proof
}

// trackSpan folds one successful read into the coverage span. A change of session or collecting flag,
// or a pause longer than trafficPollSpacing (outside in-process zero-heartbeat mode), ends the span
// (queued for the next commit when it proved collection) and starts a new one at this read.
func (in *historyIngest) trackSpan(session string, collecting bool, now time.Time) {
	s := &in.span
	defer func() {
		if in.pending != nil {
			s.runFrom = now
		}
		value := *s
		in.coverage.Store(&value)
	}()
	inProcContinuous := collecting && s.collecting && in.isInProcessCollecting()
	if s.valid && (s.session != session || s.collecting != collecting || (!inProcContinuous && now.Sub(s.last) > trafficPollSpacing)) {
		if s.collecting && s.last.After(s.start) {
			in.closed = append(in.closed, journalPoll{Session: s.session, Collecting: true, AtMs: s.last.UnixMilli(), FromMs: s.start.UnixMilli()})
		}
		s.valid = false
	}
	if !s.valid {
		*s = coverageSpan{valid: true, session: session, collecting: collecting, start: now, last: now, runFrom: now}
		return
	}
	s.last = now
}
