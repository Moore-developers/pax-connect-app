package singbox

import (
	"context"
	"pax-connect/daemon/internal/config"
	"time"
)

// ReadUsage is a compatibility projection of the observation owner. It never samples twice.
func (r *CoreRuntime) ReadUsage(_ context.Context) config.UsageSnapshot {
	o := r.observations
	o.mu.Lock()
	out := config.UsageSnapshot{Session: o.session, Sequence: o.sequence, At: time.Now(), Partial: o.lostBefore > 0, ConnectionsKnown: o.collecting.Load()}
	totals := make(map[string]config.UsageCounter, len(o.totals))
	for tag, total := range o.totals {
		totals[tag] = total
	}
	o.mu.Unlock()

	for i := range o.shards {
		s := &o.shards[i]
		s.mu.Lock()
		for _, f := range s.flows {
			total := totals[f.fact.RouteID]
			total.Tag = f.fact.RouteID
			total.Upload += f.up
			total.Download += f.down
			if f.fact.ClosedAt == nil {
				total.Connections++
			}
			totals[total.Tag] = total
		}
		s.mu.Unlock()
	}
	for _, total := range totals {
		out.Counters = append(out.Counters, total)
	}

	return out
}
