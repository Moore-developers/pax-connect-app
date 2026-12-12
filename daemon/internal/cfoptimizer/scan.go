package cfoptimizer

import (
	"context"
	"errors"
	"math/rand"
	"net/netip"
	"sort"
	"sync"
	"time"
)

// Probe injects physical network I/O. It never reads or writes route configuration.
// ErrEnvironment suspends measurement without blaming individual IPs.
var ErrEnvironment = errors.New("cf_environment_unavailable")

type Probe struct {
	Locate   func(context.Context, string) (Location, error)
	Trace    func(context.Context, string) (time.Duration, Location, error)
	Validate func(context.Context) error
	TCP      func(context.Context, string) (time.Duration, error)
	TCPBatch func(ctx context.Context, ips []string, adaptiveCutoff bool, emit func(ip string, rtt time.Duration, err error)) error
	Download func(context.Context, string) (float64, error)
	Now      func() time.Time
}

// Progress is immutable stage progress, independent of UI/RPC types.
type Progress struct {
	Phase            string
	Completed, Total int
}

func (p Probe) now() time.Time {
	if p.Now != nil {
		return p.Now()
	}
	return time.Now()
}

// DiscoveryTargets samples two addresses per /24 in the versioned CF IPv4 ranges.
func DiscoveryTargets() []string {
	out := make([]string, 0, 11912)
	for _, prefix := range networks {
		if !prefix.Addr().Is4() {
			continue
		}
		for a := prefix.Masked().Addr(); prefix.Contains(a); {
			out = append(out, a.Next().String())
			bytes := a.As4()
			bytes[3] = 128
			out = append(out, netip.AddrFrom4(bytes).String())
			next := a.As4()
			v := uint32(next[0])<<24 | uint32(next[1])<<16 | uint32(next[2])<<8 | uint32(next[3])
			v += 256
			a = netip.AddrFrom4([4]byte{byte(v >> 24), byte(v >> 16), byte(v >> 8), 0})
		}
	}
	return out
}

// StratifiedTargets picks one randomized non-gateway host per CF IPv4 /24
// (5,956 subnets) to avoid ISP .1 rate limits and cut wave-1 probes in half.
func StratifiedTargets(random *rand.Rand) []string {
	out := make([]string, 0, 5956)
	for _, prefix := range networks {
		if !prefix.Addr().Is4() {
			continue
		}
		for a := prefix.Masked().Addr(); prefix.Contains(a); {
			b := a.As4()
			host := byte(2 + random.Intn(252))
			b[3] = host
			out = append(out, netip.AddrFrom4(b).String())
			v := uint32(b[0])<<24 | uint32(b[1])<<16 | uint32(b[2])<<8
			v += 256
			a = netip.AddrFrom4([4]byte{byte(v >> 24), byte(v >> 16), byte(v >> 8), 0})
		}
	}
	return out
}

// MeasureTCP uses Darwin kqueue batch probing when injected, falling back to
// bounded concurrent dials; precise samples take the median of >=2 successes.
func MeasureTCP(ctx context.Context, ips []string, network string, rounds, parallel int, p Probe, emit func(Record), progress func(Progress)) error {
	if p.Validate != nil {
		if err := p.Validate(ctx); err != nil {
			return ErrEnvironment
		}
	}
	if len(ips) == 0 {
		return nil
	}
	if p.TCPBatch != nil && len(ips) > 1 {
		return measureTCPBatch(ctx, ips, network, rounds, p, emit, progress)
	}
	task, cancel := context.WithCancel(ctx)
	defer cancel()
	jobs := make(chan string)
	type observation struct {
		record Record
		fatal  bool
	}
	workers := max(1, min(parallel, len(ips)))
	results := make(chan observation, workers)
	var wg sync.WaitGroup
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for ip := range jobs {
				good := make([]float64, 0, rounds)
				fatal := false
				for j := 0; j < rounds && task.Err() == nil; j++ {
					bounded, stop := context.WithTimeout(task, 800*time.Millisecond)
					value, err := p.TCP(bounded, ip)
					stop()
					if errors.Is(err, ErrEnvironment) {
						fatal = true
						break
					}
					if err == nil && value > 0 {
						good = append(good, float64(value)/float64(time.Millisecond))
					}
				}
				if task.Err() != nil {
					continue
				}
				at := p.now()
				sample := Sample{Attempt: at, Rounds: len(good)}
				if len(good) > rounds/2 {
					sort.Float64s(good)
					sample.Value = median(good)
					sample.At = at
				} else {
					sample.Error = "cf_tcp_unreachable"
				}
				results <- observation{record: Record{IP: ip, Prefix: Prefix(ip), Network: network, TCP: sample, Reachable: sample.Error == ""}, fatal: fatal}
			}
		}()
	}
	go func() {
		defer close(jobs)
		for _, ip := range ips {
			select {
			case jobs <- ip:
			case <-task.Done():
				return
			}
		}
	}()
	go func() { wg.Wait(); close(results) }()
	done := 0
	environmentFailed := false
	for r := range results {
		if r.fatal {
			environmentFailed = true
			cancel()
		} else if task.Err() == nil {
			emit(r.record)
		}
		done++
		if done == len(ips) || done%max(1, min(64, workers)) == 0 {
			progress(Progress{Completed: done, Total: len(ips)})
		}
	}
	if environmentFailed {
		return ErrEnvironment
	}
	return ctx.Err()
}

func measureTCPBatch(ctx context.Context, ips []string, network string, rounds int, p Probe, emit func(Record), progress func(Progress)) error {
	if rounds <= 1 {
		done := 0
		adaptive := len(ips) >= 64
		err := p.TCPBatch(ctx, ips, adaptive, func(ip string, rtt time.Duration, probeErr error) {
			at := p.now()
			sample := Sample{Attempt: at}
			if probeErr == nil && rtt > 0 {
				sample.Value = float64(rtt) / float64(time.Millisecond)
				sample.At = at
				sample.Rounds = 1
			} else {
				sample.Error = "cf_tcp_unreachable"
			}
			emit(Record{IP: ip, Prefix: Prefix(ip), Network: network, TCP: sample, Reachable: sample.Error == ""})
			done++
			if done == len(ips) || done%64 == 0 {
				progress(Progress{Completed: done, Total: len(ips)})
			}
		})
		return err
	}

	// Interleaved multi-round batch probing: all IPs advance round-by-round via kqueue.
	samples := make(map[string][]float64, len(ips))
	alive := ips
	for round := 0; round < rounds; round++ {
		if err := ctx.Err(); err != nil {
			return err
		}
		var nextAlive []string
		roundDone := 0
		err := p.TCPBatch(ctx, alive, false, func(ip string, rtt time.Duration, probeErr error) {
			if probeErr == nil && rtt > 0 {
				samples[ip] = append(samples[ip], float64(rtt)/float64(time.Millisecond))
				nextAlive = append(nextAlive, ip)
			} else if len(samples[ip])+rounds-1-round > rounds/2 {
				// Still mathematically possible to reach majority in remaining rounds.
				nextAlive = append(nextAlive, ip)
			}
			roundDone++
			if round == rounds-1 && (roundDone == len(alive) || roundDone%32 == 0) {
				progress(Progress{Completed: roundDone, Total: len(alive)})
			}
		})
		if err != nil {
			return err
		}
		alive = nextAlive
		if len(alive) == 0 {
			break
		}
	}

	at := p.now()
	for idx, ip := range ips {
		good := samples[ip]
		sample := Sample{Attempt: at, Rounds: len(good)}
		if len(good) > rounds/2 {
			sort.Float64s(good)
			sample.Value = median(good)
			sample.At = at
		} else {
			sample.Error = "cf_tcp_unreachable"
		}
		emit(Record{IP: ip, Prefix: Prefix(ip), Network: network, TCP: sample, Reachable: sample.Error == ""})
		if idx+1 == len(ips) || (idx+1)%64 == 0 {
			progress(Progress{Completed: idx + 1, Total: len(ips)})
		}
	}
	return ctx.Err()
}

func median(v []float64) float64 {
	middle := len(v) / 2
	if len(v)%2 == 0 {
		return (v[middle-1] + v[middle]) / 2
	}
	return v[middle]
}

// Scan runs high-concurrency discovery + 256-way precision + optional direct colo trace.
// Opening/querying a workspace never invokes this function.
func Scan(ctx context.Context, network string, p Probe, random *rand.Rand, emit func(Record), progress func(Progress)) error {
	coarse := map[string]Record{}
	var targets []string
	if p.TCPBatch != nil {
		// Wave 0 seeds + Wave 1 stratified /24 sweep over Darwin kqueue.
		seeds := Seeds("")
		stratified := StratifiedTargets(random)
		seen := make(map[string]struct{}, len(seeds)+len(stratified))
		targets = make([]string, 0, len(seeds)+len(stratified))
		for _, ip := range seeds {
			if _, ok := seen[ip]; !ok {
				seen[ip] = struct{}{}
				targets = append(targets, ip)
			}
		}
		for _, ip := range stratified {
			if _, ok := seen[ip]; !ok {
				seen[ip] = struct{}{}
				targets = append(targets, ip)
			}
		}
	} else {
		targets = DiscoveryTargets()
	}

	err := MeasureTCP(ctx, targets, network, 1, 256, p, func(r Record) {
		if r.Reachable {
			coarse[r.Prefix] = best(coarse[r.Prefix], r)
		}
	}, func(v Progress) { v.Phase = "discovery"; progress(v) })
	if err != nil {
		return err
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}

	prefixes := make([]Record, 0, len(coarse))
	for _, r := range coarse {
		prefixes = append(prefixes, r)
	}
	sort.Slice(prefixes, func(i, j int) bool {
		if prefixes[i].TCP.Value == prefixes[j].TCP.Value {
			return prefixes[i].IP < prefixes[j].IP
		}
		return prefixes[i].TCP.Value < prefixes[j].TCP.Value
	})
	if len(prefixes) > 32 {
		prefixes = prefixes[:32]
	}
	ips := make([]string, 0, 1200)
	for _, seed := range prefixes {
		ips = append(ips, seed.IP)
		prefix := netip.MustParsePrefix(seed.Prefix)
		addresses := make([]string, 0, 254)
		for a := prefix.Addr().Next(); prefix.Contains(a); a = a.Next() {
			if a.String() != seed.IP {
				addresses = append(addresses, a.String())
			}
		}
		random.Shuffle(len(addresses), func(i, j int) { addresses[i], addresses[j] = addresses[j], addresses[i] })
		count := min(40, len(addresses), 1200-len(ips))
		ips = append(ips, addresses[:count]...)
		if len(ips) >= 1200 {
			break
		}
	}

	var precise []Record
	err = MeasureTCP(ctx, ips, network, 3, 256, p, func(r Record) {
		if r.Reachable && r.TCP.Error == "" && r.TCP.Rounds >= 2 {
			r.ScannedAt = p.now()
			precise = append(precise, r)
			emit(r)
		}
	}, func(v Progress) { v.Phase = "precision"; progress(v) })
	if err != nil || p.Trace == nil || len(precise) == 0 {
		return err
	}

	// Wave 2b: Piggyback direct /cdn-cgi/trace on top 200 lowest-RTT IPs (256-way, <150ms)
	// to attach true Anycast edge colo datacenters with zero external GeoIP API calls.
	sort.Slice(precise, func(i, j int) bool { return precise[i].TCP.Value < precise[j].TCP.Value })
	top := precise
	if len(top) > 200 {
		top = top[:200]
	}
	traceJobs := make(chan Record, len(top))
	for _, r := range top {
		traceJobs <- r
	}
	close(traceJobs)
	var wg sync.WaitGroup
	workers := min(128, len(top))
	for i := 0; i < workers; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for r := range traceJobs {
				if ctx.Err() != nil {
					return
				}
				bounded, cancel := context.WithTimeout(ctx, 900*time.Millisecond)
				_, loc, traceErr := p.Trace(bounded, r.IP)
				cancel()
				if traceErr == nil && !loc.At.IsZero() {
					r.Location = loc
					emit(r)
				}
			}
		}()
	}
	wg.Wait()
	return ctx.Err()
}

func best(previous, current Record) Record {
	if previous.IP == "" || current.TCP.Value < previous.TCP.Value {
		return current
	}
	return previous
}

// Download samples each candidate with a bounded worker pool. Results are
// emitted on completion, independent of other candidates. Probe owns HTTP budget.
func Download(ctx context.Context, network string, ips []string, parallel int, p Probe, emit func(Record), progress func(Progress)) error {
	if p.Validate != nil {
		if err := p.Validate(ctx); err != nil {
			return ErrEnvironment
		}
	}
	if len(ips) == 0 || len(ips) > 4000 {
		return errors.New("cf_candidate_limit")
	}
	parallel = min(8, max(1, parallel), len(ips))
	task, cancel := context.WithCancel(ctx)
	defer cancel()
	type outcome struct {
		record Record
		fatal  bool
	}
	jobs := make(chan string)
	results := make(chan outcome, parallel)
	var workers sync.WaitGroup
	for i := 0; i < parallel; i++ {
		workers.Add(1)
		go func() {
			defer workers.Done()
			for ip := range jobs {
				if task.Err() != nil {
					return
				}
				value, err := p.Download(task, ip)
				if errors.Is(err, ErrEnvironment) {
					results <- outcome{fatal: true}
					cancel()
					return
				}
				if task.Err() != nil {
					return
				}
				at := p.now()
				sample := Sample{Attempt: at}
				if err == nil && value > 0 {
					sample.Value = value
					sample.At = at
					sample.Rounds = 1
				} else {
					sample.Error = "cf_download_incomplete"
				}
				select {
				case results <- outcome{record: Record{IP: ip, Prefix: Prefix(ip), Network: network, Download: sample}}:
				case <-task.Done():
					return
				}
			}
		}()
	}
	producerDone := make(chan struct{})
	go func() {
		defer close(producerDone)
		defer close(jobs)
		for _, ip := range ips {
			select {
			case jobs <- ip:
			case <-task.Done():
				return
			}
		}
	}()
	go func() { workers.Wait(); close(results) }()
	completed := 0
	environmentFailed := false
	for result := range results {
		if result.fatal {
			environmentFailed = true
			continue
		}
		if ctx.Err() != nil {
			continue
		}
		emit(result.record)
		completed++
		progress(Progress{Phase: "download", Completed: completed, Total: len(ips)})
	}
	<-producerDone
	if environmentFailed {
		return ErrEnvironment
	}
	return ctx.Err()
}
