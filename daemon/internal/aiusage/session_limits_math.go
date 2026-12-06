package aiusage

import (
	"sort"
	"strings"
)

const cacheRewriteRatioThreshold = 0.30

type limitFact struct {
	row                AnalysisRow
	agent, agentTitle  string
	root               SessionKey
	lines              *ModelLimit
	nativeContextLimit *int64
	cacheBand          int32
}

// classifyCacheBand splits each chain request into 0 normal cache, 1 cache rewrite, or 2 over limit.
func classifyCacheBand(seqIdx int, input, read int64, lines *ModelLimit) int32 {
	if lines != nil && input > lines.Limit {
		return 2
	}
	if seqIdx > 0 && input > 0 && float64(input-read)/float64(input) >= cacheRewriteRatioThreshold {
		return 1
	}
	return 0
}

type cacheChainKey struct{ cli, session, agent string }

func assignCacheBands(facts []limitFact) {
	if len(facts) == 0 {
		return
	}
	sorted := true
	for i := 1; i < len(facts); i++ {
		a, b := &facts[i-1].row, &facts[i].row
		if a.At > b.At || (a.At == b.At && (a.CLI > b.CLI || (a.CLI == b.CLI && a.RequestID > b.RequestID))) {
			sorted = false
			break
		}
	}
	seq := map[cacheChainKey]int{}
	if sorted {
		for i := range facts {
			f := &facts[i]
			chain := cacheChainKey{f.row.CLI, f.row.Session, f.agent}
			step := seq[chain]
			seq[chain] = step + 1
			f.cacheBand = classifyCacheBand(step, f.row.Input, f.row.Read, f.lines)
		}
		return
	}
	order := make([]int, len(facts))
	for i := range facts {
		order[i] = i
	}
	sort.SliceStable(order, func(i, j int) bool {
		a, b := facts[order[i]].row, facts[order[j]].row
		if a.At != b.At {
			return a.At < b.At
		}
		if a.CLI != b.CLI {
			return a.CLI < b.CLI
		}
		return a.RequestID < b.RequestID
	})
	for _, idx := range order {
		f := &facts[idx]
		chain := cacheChainKey{f.row.CLI, f.row.Session, f.agent}
		step := seq[chain]
		seq[chain] = step + 1
		f.cacheBand = classifyCacheBand(step, f.row.Input, f.row.Read, f.lines)
	}
}

func (f limitFact) money() LimitMoney {
	return LimitMoney{Official: float64(f.row.Costs[0]+f.row.Costs[1]+f.row.Costs[2]) / 1e6, Channel: float64(f.row.BilledCosts[0]+f.row.BilledCosts[1]+f.row.BilledCosts[2]) / 1e6, ChannelUnknown: f.row.UnconfirmedChannel > 0}
}

type limitSample struct {
	money    LimitMoney
	baseline *float64
	group    string
}

func judgeLimits(over, rest []limitSample) (*float64, *LimitMoney) {
	if len(over) == 0 {
		empty := &LimitMoney{}
		for _, sample := range rest {
			empty.ChannelUnknown = empty.ChannelUnknown || sample.money.ChannelUnknown
		}
		return nil, empty
	}
	type average struct {
		money LimitMoney
		count int
	}
	means := map[string]average{}
	for _, v := range rest {
		avg := means[v.group]
		avg.money.add(v.money)
		avg.count++
		means[v.group] = avg
	}
	var spend LimitMoney
	var denominator, total float64
	for _, v := range over {
		avg := means[v.group]
		base := avg.money
		if avg.count > 0 {
			base.Official /= float64(avg.count)
			base.Channel /= float64(avg.count)
		}
		if avg.count == 0 {
			if v.baseline == nil {
				return nil, nil
			}
			base.Official = *v.baseline
			base.Channel = base.Official
			if v.money.Official > 0 {
				base.Channel *= v.money.Channel / v.money.Official
			}
		}
		denominator += base.Official
		total += v.money.Official
		spend.Official += v.money.Official - base.Official
		spend.Channel += v.money.Channel - base.Channel
		spend.ChannelUnknown = spend.ChannelUnknown || v.money.ChannelUnknown || base.ChannelUnknown
	}
	if denominator <= 0 {
		return nil, nil
	}
	multiple := total / denominator
	return &multiple, &spend
}
func limitRow(id, cli, session, title string, facts []limitFact) LimitRow {
	if len(facts) == 0 {
		return LimitRow{ID: id, CLI: cli, Session: session, Title: title}
	}
	indices := make([]int, len(facts))
	for i := range facts {
		indices[i] = i
	}
	return limitRowIndices(id, cli, session, title, facts, indices)
}

func limitRowIndices(id, cli, session, title string, facts []limitFact, indices []int) LimitRow {
	v := LimitRow{ID: id, CLI: cli, Session: session, Title: title}
	if len(indices) == 0 {
		return v
	}
	latest := &facts[indices[len(indices)-1]]
	for i := len(indices) - 1; i >= 0; i-- {
		if facts[indices[i]].agent == "" {
			latest = &facts[indices[i]]
			break
		}
	}
	v.Model, v.Effort, v.Lines = latest.row.Model, latest.row.Effort, latest.lines
	if latest.row.Input > 0 {
		ctx := latest.row.Input
		v.LatestContext = &ctx
	}
	if latest.row.At > 0 {
		at := latest.row.At
		v.LatestAt = &at
	}
	v.LatestStepCost, v.BaselineStepCost = sessionStepCosts(facts, indices, latest)
	savings := sessionRealizedSavingsAndPause(cli, facts, indices)
	v.SavedCompactUSD, v.SavedCompactOps = savings.savedCompactUSD, savings.savedCompactOps
	v.CompactCount, v.CompactCostUSD = savings.compactCount, savings.compactCostUSD
	v.SavedSwitchUSD, v.SavedSwitchOps, v.ClaudePauseMin = savings.savedSwitchUSD, savings.savedSwitchOps, savings.claudePauseMin
	var totalSpendMicro int64
	var anyPriced bool
	counts := map[string]int64{}
	lineMap := map[string]*ModelLimit{}
	var over, rest, flatOver, flatRest []limitSample
	var flatCost LimitMoney
	var flatN int64
	hasLimit := false
	hasFlat := false
	for _, idx := range indices {
		f := &facts[idx]
		counts[f.row.Model]++
		lineMap[f.row.Model] = f.lines
		band := limitBand(f.row.Input, f.lines)
		v.Bands[band].Requests++
		cb := max(int32(0), min(int32(2), f.cacheBand))
		v.CacheBands[cb].Requests++
		if f.row.PricedRequests == 0 {
			v.Unpriced++
			continue
		}
		anyPriced = true
		totalSpendMicro += f.row.Costs[0] + f.row.Costs[1] + f.row.Costs[2] + f.row.Costs[3]
		money := f.money()
		v.Bands[band].PricedRequests++
		v.Bands[band].Money.add(money)
		v.CacheBands[cb].PricedRequests++
		v.CacheBands[cb].Money.add(money)
		if f.lines == nil {
			continue
		}
		hasLimit = true
		sample := f.sample()
		switch band {
		case 2:
			over = append(over, sample)
		case 0:
			rest = append(rest, sample)
		}
		if f.lines.FlatLimit == f.lines.Limit {
			continue
		}
		hasFlat = true
		if strings.HasPrefix(f.row.Model, "gpt-") && f.row.Input > 272000 {
			sample.money.Official /= 2
			sample.money.Channel /= 2
		}
		if f.row.Input > f.lines.FlatLimit {
			flatOver = append(flatOver, sample)
			flatN++
			flatCost.add(sample.money)
		} else if f.row.Input <= f.lines.FlatWarn {
			flatRest = append(flatRest, sample)
		}
	}
	if anyPriced {
		ts := float64(totalSpendMicro) / 1e6
		v.TotalSpend = &ts
	}
	if hasLimit {
		v.Multiple, v.OverSpend = judgeLimits(over, rest)
	}
	v.ReadMultiple = sessionReadMultiple(facts, indices)
	if hasFlat {
		_, spend := judgeLimits(flatOver, flatRest)
		v.Flat = &LimitFlat{Limit: 350000, Requests: flatN, Cost: flatCost, OverSpend: spend}
	}
	if len(counts) > 1 {
		for model, n := range counts {
			v.ModelLines = append(v.ModelLines, LimitModelLine{model, lineMap[model], n})
		}
		sort.Slice(v.ModelLines, func(i, j int) bool {
			a, b := v.ModelLines[i], v.ModelLines[j]
			if a.Requests != b.Requests {
				return a.Requests > b.Requests
			}
			return a.Model < b.Model
		})
	}
	return v
}
func sortLimitRows(rows []LimitRow) {
	spend := func(v LimitRow) float64 {
		if v.OverSpend != nil {
			return v.OverSpend.Official
		}
		return 0
	}
	share := func(v LimitRow) float64 {
		total := v.Bands[0].Money.Official + v.Bands[1].Money.Official + v.Bands[2].Money.Official
		if total > 0 {
			return v.Bands[2].Money.Official / total
		}
		return 0
	}
	sort.Slice(rows, func(i, j int) bool {
		a, b := rows[i], rows[j]
		if spend(a) != spend(b) {
			return spend(a) > spend(b)
		}
		if share(a) != share(b) {
			return share(a) > share(b)
		}
		if a.Title != b.Title {
			return a.Title < b.Title
		}
		return a.ID < b.ID
	})
}

// Other families retain their existing pooled comparison; DeepSeek matches model and tariff period.
func (f limitFact) sample() limitSample {
	v := limitSample{money: f.money(), baseline: f.lines.Baseline}
	if strings.HasPrefix(f.row.Model, "deepseek") {
		v.group = limitBaselineKey(f.row.Model, f.row.At)
	}
	return v
}

// trimmedMean drops extreme low/high outliers (10% each side, at least 1 each when n >= 3).
func trimmedMean(vals []float64) (float64, bool) {
	n := len(vals)
	if n == 0 {
		return 0, false
	}
	cp := make([]float64, n)
	copy(cp, vals)
	sort.Float64s(cp)
	if n <= 2 {
		sum := 0.0
		for _, v := range cp {
			sum += v
		}
		return sum / float64(n), true
	}
	trim := max(1, int(float64(n)*0.10))
	if 2*trim >= n {
		trim = (n - 1) / 2
	}
	sub := cp[trim : n-trim]
	sum := 0.0
	for _, v := range sub {
		sum += v
	}
	return sum / float64(len(sub)), true
}

// sessionReadMultiple returns the peak per-turn (or 10-step block) trimmed-mean cache-read cost
// divided by the session's initial model's low-waterline cache-read anchor.
func sessionReadMultiple(facts []limitFact, indices []int) *float64 {
	if len(indices) == 0 {
		return nil
	}
	// Prefer main-line requests when present so subagent traffic doesn't distort main waterline ratio.
	use := make([]int, 0, len(indices))
	for _, idx := range indices {
		if facts[idx].agent == "" {
			use = append(use, idx)
		}
	}
	if len(use) == 0 {
		use = indices
	}
	var anchor float64
	for _, idx := range use {
		f := &facts[idx]
		if f.row.PricedRequests == 0 {
			continue
		}
		if f.lines != nil && f.lines.ReadBaseline != nil && *f.lines.ReadBaseline > 0 {
			anchor = *f.lines.ReadBaseline
			break
		}
		if f.row.Read > 0 && f.row.Costs[1] > 0 {
			rate := (float64(f.row.Costs[1]) / 1e6) / float64(f.row.Read)
			if strings.HasPrefix(f.row.Model, "gpt-") && f.row.Input > 272000 {
				rate /= 2
			} else if f.row.Model == "claude-haiku-5-5" && f.row.Input > 100000 {
				rate /= 5
			}
			anchor = rate * 100000.0
			break
		}
	}
	if anchor <= 0 {
		return nil
	}
	var peak float64
	flush := func(block []float64) {
		if mean, ok := trimmedMean(block); ok && mean > 0 {
			if ratio := mean / anchor; ratio > peak {
				peak = ratio
			}
		}
	}
	var curTurn string
	var curBlock []float64
	unturnedCount := 0
	for _, idx := range use {
		f := &facts[idx]
		if f.row.PricedRequests == 0 || f.row.Read <= 0 || f.row.Costs[1] <= 0 {
			continue
		}
		t := f.row.Turn
		if t != "" {
			if len(curBlock) > 0 && (curTurn != t) {
				flush(curBlock)
				curBlock = curBlock[:0]
			}
			curTurn = t
			unturnedCount = 0
		} else {
			if len(curBlock) > 0 && (curTurn != "" || unturnedCount >= 10) {
				flush(curBlock)
				curBlock = curBlock[:0]
				unturnedCount = 0
			}
			curTurn = ""
			unturnedCount++
		}
		curBlock = append(curBlock, float64(f.row.Costs[1])/1e6)
	}
	flush(curBlock)
	if peak <= 0 {
		return nil
	}
	return &peak
}

// sessionStepCosts returns the latest warm main-line input step cost and early warm baseline step cost (USD).
func sessionStepCosts(facts []limitFact, indices []int, latest *limitFact) (*float64, *float64) {
	use := make([]int, 0, len(indices))
	for _, idx := range indices {
		if facts[idx].agent == "" {
			use = append(use, idx)
		}
	}
	if len(use) == 0 {
		use = indices
	}
	stepUSD := func(f *limitFact) float64 {
		return float64(f.row.Costs[0]+f.row.Costs[1]+f.row.Costs[2]) / 1e6
	}
	var latestCost *float64
	for i := len(use) - 1; i >= 0; i-- {
		f := &facts[use[i]]
		if f.cacheBand != 1 && f.row.Costs[1] > 0 {
			c := stepUSD(f)
			if c > 0 {
				latestCost = &c
				break
			}
		}
	}
	if latestCost == nil && latest != nil && latest.row.PricedRequests > 0 {
		if c := stepUSD(latest); c > 0 {
			latestCost = &c
		}
	}
	var baseCost *float64
	limit := min(len(use), 8)
	for i := 0; i < limit; i++ {
		f := &facts[use[i]]
		if f.cacheBand != 1 && f.row.Costs[1] > 0 && f.row.Input >= 15000 {
			c := stepUSD(f)
			if c > 0 {
				baseCost = &c
				break
			}
		}
	}
	if baseCost == nil && latest != nil && latest.lines != nil && latest.lines.ReadBaseline != nil && *latest.lines.ReadBaseline > 0 {
		c := *latest.lines.ReadBaseline
		baseCost = &c
	}
	return latestCost, baseCost
}

type sessionSavingsResult struct {
	savedCompactUSD *float64
	savedCompactOps int32
	compactCount    int32
	compactCostUSD  *float64
	savedSwitchUSD  *float64
	savedSwitchOps  int32
	claudePauseMin  *int32
}

// sessionRealizedSavingsAndPause computes realized USD savings from actual compressions and
// cheaper-model switches, total compression count and spend, plus the largest Claude rewrite pause.
func sessionRealizedSavingsAndPause(cli string, facts []limitFact, indices []int) sessionSavingsResult {
	use := make([]int, 0, len(indices))
	for _, idx := range indices {
		if facts[idx].agent == "" {
			use = append(use, idx)
		}
	}
	if len(use) == 0 {
		use = indices
	}
	stepUSD := func(f *limitFact) float64 {
		return float64(f.row.Costs[0]+f.row.Costs[1]+f.row.Costs[2]) / 1e6
	}
	readRate := func(f *limitFact) float64 {
		if f.cacheBand != 1 && f.row.Read > 0 && f.row.Costs[1] > 0 {
			return (float64(f.row.Costs[1]) / 1e6) / float64(f.row.Read)
		}
		if f.lines != nil && f.lines.ReadBaseline != nil && *f.lines.ReadBaseline > 0 {
			return *f.lines.ReadBaseline / 100000.0
		}
		return 0
	}
	isClaude := strings.Contains(strings.ToLower(cli), "claude")
	var maxPause int32
	var compactUSD, compactCostUSD, switchUSD float64
	var compactOps, compactCount, switchOps int32
	n := len(use)
	for i := 1; i < n; i++ {
		prev := &facts[use[i-1]]
		cur := &facts[use[i]]
		if isClaude && cur.cacheBand == 1 {
			gapMin := (cur.row.At - prev.row.At) / 60000
			if gapMin >= 5 && gapMin <= 720 && int32(gapMin) > maxPause {
				maxPause = int32(gapMin)
			}
		}
		// 1. Detect context compression (explicit turn flag or sharp >45% drop on same model).
		sameModel := cur.row.Model == prev.row.Model && cur.row.Model != "unknown"
		newTurn := prev.row.Turn == "" || cur.row.Turn != prev.row.Turn
		compressed := cur.row.Compressed && (!prev.row.Compressed || newTurn)
		sharpDrop := sameModel && prev.row.Input >= 120000 && cur.row.Input > 0 && cur.row.Input <= prev.row.Input*55/100
		if compressed || sharpDrop {
			compactCount++
			var preStep float64
			preInput := prev.row.Input
			for j := i - 1; j >= max(0, i-6); j-- {
				p := &facts[use[j]]
				if p.cacheBand != 1 && p.row.Costs[1] > 0 {
					preStep = stepUSD(p)
					if p.row.Input > preInput {
						preInput = p.row.Input
					}
					break
				}
			}
			if preStep > 0 {
				eventCost := preStep * 1.45
				compactCostUSD += eventCost
				var gross float64
				end := min(n, i+40)
				for j := i; j < end; j++ {
					f := &facts[use[j]]
					if f.row.Model != cur.row.Model || (j > i && f.row.Input >= preInput*90/100) {
						break
					}
					if f.cacheBand != 1 {
						if d := preStep - stepUSD(f); d > 0 {
							gross += d
						}
					}
				}
				if net := gross - eventCost; net > 0.05 {
					compactUSD += net
					compactOps++
				}
			} else if curCost := stepUSD(cur); curCost > 0 {
				compactCostUSD += curCost
			}
		}
		// 2. Detect switch to a cheaper model (>25% lower cache-read rate).
		if cur.row.Model != prev.row.Model && cur.row.Model != "unknown" && prev.row.Model != "unknown" {
			var beforeRate, afterRate float64
			for j := i - 1; j >= max(0, i-6); j-- {
				if r := readRate(&facts[use[j]]); r > 0 {
					beforeRate = r
					break
				}
			}
			for j := i; j < min(n, i+6); j++ {
				f := &facts[use[j]]
				if f.row.Model != cur.row.Model {
					break
				}
				if r := readRate(f); r > 0 {
					afterRate = r
					break
				}
			}
			if beforeRate > 0 && afterRate > 0 && afterRate < beforeRate*0.75 {
				var gross float64
				rebuild := 0.0
				if cur.cacheBand == 1 {
					rebuild = stepUSD(cur)
				}
				end := min(n, i+60)
				for j := i; j < end; j++ {
					f := &facts[use[j]]
					if f.row.Model != cur.row.Model {
						break
					}
					if f.row.Read > 0 {
						gross += (beforeRate - afterRate) * float64(f.row.Read)
					}
				}
				if net := gross - rebuild; net > 0.05 {
					switchUSD += net
					switchOps++
				}
			}
		}
	}
	var cPtr, costPtr, sPtr *float64
	if compactUSD > 0 {
		cPtr = &compactUSD
	}
	if compactCostUSD > 0 {
		costPtr = &compactCostUSD
	}
	if switchUSD > 0 {
		sPtr = &switchUSD
	}
	var pPtr *int32
	if maxPause > 0 {
		pPtr = &maxPause
	}
	return sessionSavingsResult{
		savedCompactUSD: cPtr,
		savedCompactOps: compactOps,
		compactCount:    compactCount,
		compactCostUSD:  costPtr,
		savedSwitchUSD:  sPtr,
		savedSwitchOps:  switchOps,
		claudePauseMin:  pPtr,
	}
}
