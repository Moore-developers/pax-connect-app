package aiusage

import (
	"fmt"
	"sort"
)

func sessionLimitID(k SessionKey) string { return k.CLI + ":" + k.Session }
func limitTitle(g agentGraph, k SessionKey) string {
	if title := g.Catalog[k].Title; title != "" {
		if g.Catalog[k].TitleSource == "claude.last-prompt" || g.Catalog[k].TitleSource == "claude.user-message" {
			return "最近消息：" + title
		}
		return title
	}
	id := k.Session
	if len(id) > 12 {
		id = id[:12]
	}
	return "未命名会话 · " + id
}
func limitSessionRow(g agentGraph, k SessionKey, facts []limitFact) LimitRow {
	row := limitRow("s:"+sessionLimitID(k), k.CLI, k.Session, limitTitle(g, k), facts)
	return applySessionTitleMeta(row, g, k)
}

func limitSessionRowIndices(g agentGraph, k SessionKey, facts []limitFact, indices []int) LimitRow {
	row := limitRowIndices("s:"+sessionLimitID(k), k.CLI, k.Session, limitTitle(g, k), facts, indices)
	return applySessionTitleMeta(row, g, k)
}

func applySessionTitleMeta(row LimitRow, g agentGraph, k SessionKey) LimitRow {
	catalog := g.Catalog[k]
	row.TitleSource, row.RawTitle, row.ProjectName = catalog.TitleSource, catalog.Title, catalog.ProjectName
	if catalog.Title == "" {
		row.TitleSource = "pax.unnamed"
		row.RawTitle = k.Session
		if len(row.RawTitle) > 12 {
			row.RawTitle = row.RawTitle[:12]
		}
	}
	return row
}

func limitModelRows(facts []limitFact, prefix string) []LimitRow {
	return limitModelRowsIndices(facts, nil, prefix)
}

func limitModelRowsIndices(facts []limitFact, indices []int, prefix string) []LimitRow {
	groups := map[string][]int{}
	sessions := map[string]map[SessionKey]bool{}
	if indices == nil {
		for i := range facts {
			f := &facts[i]
			k := f.row.Model + "\x1f" + f.row.Effort
			groups[k] = append(groups[k], i)
			if sessions[k] == nil {
				sessions[k] = map[SessionKey]bool{}
			}
			sessions[k][f.root] = true
		}
	} else {
		for _, i := range indices {
			f := &facts[i]
			k := f.row.Model + "\x1f" + f.row.Effort
			groups[k] = append(groups[k], i)
			if sessions[k] == nil {
				sessions[k] = map[SessionKey]bool{}
			}
			sessions[k][f.root] = true
		}
	}
	var rows []LimitRow
	for k, idxs := range groups {
		first := &facts[idxs[0]]
		v := limitRowIndices(prefix+k, first.row.CLI, "", first.row.Model, facts, idxs)
		if prefix == "m:" {
			v.Note = fmt.Sprintf("%d 个会话", len(sessions[k]))
			count := int64(len(sessions[k]))
			v.SessionCount = &count
		}
		rows = append(rows, v)
	}
	sortLimitRows(rows)
	return rows
}
func limitFactInScope(f limitFact, g agentGraph, selected *SessionKey) bool {
	if selected == nil {
		return true
	}
	return g.inScope(SessionKey{f.row.CLI, f.row.Session}, *selected)
}
func assembleLimits(facts []limitFact, g agentGraph, active map[agentKey]bool, selected *SessionKey) *SessionLimits {
	out := &SessionLimits{AgentsIncomplete: g.Incomplete}
	out.Summary.TurnsComplete = true
	sessions := map[SessionKey][]int{}
	turns := map[contextTurn]bool{}
	agents := map[string][]int{}
	subagentsByRoot := map[SessionKey]map[string]bool{}
	cliClients := map[string]*LimitClientSummary{}
	cliSessions := map[string]map[SessionKey]bool{}
	var scoped []limitFact
	var mainIdx []int
	var safeSamples, overSamples []limitSample
	if selected == nil {
		scoped = facts
	} else {
		for _, f := range facts {
			source := SessionKey{f.row.CLI, f.row.Session}
			if !limitFactInScope(f, g, selected) {
				continue
			}
			// A directly selected native child is its own main line. Only its descendants
			// remain subagents; Claude's same-session request mapping still applies.
			if source == *selected && source.CLI != "claude" {
				f.agent = ""
			}
			scoped = append(scoped, f)
		}
	}
	assignCacheBands(scoped)
	for i := range scoped {
		f := &scoped[i]
		if selected == nil {
			sessions[f.root] = append(sessions[f.root], i)
		}
		if f.agent != "" {
			if selected != nil {
				agents[f.agent] = append(agents[f.agent], i)
			} else {
				agents[f.agent] = nil
			}
			if subagentsByRoot[f.root] == nil {
				subagentsByRoot[f.root] = map[string]bool{}
			}
			subagentsByRoot[f.root][f.agent] = true
		} else if selected != nil {
			mainIdx = append(mainIdx, i)
		}
		client := cliClients[f.row.CLI]
		if client == nil {
			client = &LimitClientSummary{CLI: f.row.CLI}
			cliClients[f.row.CLI] = client
		}
		if cliSessions[f.row.CLI] == nil {
			cliSessions[f.row.CLI] = map[SessionKey]bool{}
		}
		cliSessions[f.row.CLI][f.root] = true
		out.Summary.Requests++
		out.Summary.InputTokens += f.row.Input
		cb := max(int32(0), min(int32(2), f.cacheBand))
		out.Summary.CacheBands[cb].Requests++
		client.CacheBands[cb].Requests++
		if f.lines != nil {
			bandIdx := limitBand(f.row.Input, f.lines)
			band := &out.Summary.Bands[bandIdx]
			band.Requests++
			if f.row.PricedRequests > 0 {
				band.PricedRequests++
				band.Money.add(f.money())
				if bandIdx == 0 || bandIdx == 2 {
					sample := f.sample()
					sample.baseline = nil // Summary compares observed safe samples only.
					if bandIdx == 0 {
						safeSamples = append(safeSamples, sample)
					} else {
						overSamples = append(overSamples, sample)
					}
				}
			}
		}
		if f.row.Turn == "" {
			out.Summary.TurnsComplete = false
		} else {
			turns[contextTurn{f.row.CLI, f.row.Session, f.row.Turn}] = true
		}
		if f.row.PricedRequests > 0 {
			money := f.money()
			out.Summary.Input.add(money)
			out.Summary.CacheBands[cb].PricedRequests++
			out.Summary.CacheBands[cb].Money.add(money)
			client.CacheBands[cb].PricedRequests++
			client.CacheBands[cb].Money.add(money)
			client.Input.add(money)
		}
	}
	for cli, item := range cliClients {
		item.Sessions = int64(len(cliSessions[cli]))
		out.Summary.Clients = append(out.Summary.Clients, *item)
	}
	sort.Slice(out.Summary.Clients, func(i, j int) bool {
		a, b := out.Summary.Clients[i], out.Summary.Clients[j]
		if a.Input.Official != b.Input.Official {
			return a.Input.Official > b.Input.Official
		}
		return a.CLI < b.CLI
	})
	out.Summary.Multiple, _ = judgeLimits(overSamples, safeSamples)
	out.Summary.Turns = int64(len(turns))
	out.Summary.Sessions = int64(len(sessions))
	var totalRows []LimitRow
	if selected == nil {
		totalRows = make([]LimitRow, 0, len(sessions))
		for k, idxs := range sessions {
			v := limitSessionRowIndices(g, k, scoped, idxs)
			totalRows = append(totalRows, v)
		}
	} else {
		totalRows = []LimitRow{limitSessionRow(g, *selected, scoped)}
		if len(scoped) > 0 {
			out.Summary.Sessions = 1
		}
	}
	const problemSpendMaterialityUSD = 1.0
	for _, row := range totalRows {
		if row.Bands[2].Requests > 0 {
			out.Summary.OverSessions++
		}
		total := row.CacheBands[0].Money.Official + row.CacheBands[1].Money.Official + row.CacheBands[2].Money.Official
		problemSpend := row.CacheBands[1].Money.Official + row.CacheBands[2].Money.Official
		if total > 0 && row.CacheBands[0].Money.Official/total < 0.80 && problemSpend >= problemSpendMaterialityUSD {
			out.Summary.ProblemSessions++
		}
		if row.OverSpend != nil {
			out.Summary.OverSpend.add(*row.OverSpend)
		}
	}
	// Native activity includes agents with no priced/request records; retain explicit empty rows.
	for key := range active {
		a, ok := g.Agents[key]
		if !ok {
			continue
		}
		owners := g.owners(a)
		included := selected == nil
		if selected != nil {
			for _, owner := range owners {
				if owner == *selected {
					included = true
					break
				}
			}
		}
		if !included {
			continue
		}
		id := key.CLI + ":" + key.Session
		if key.CLI == "claude" {
			id += ":" + key.ID
		}
		if _, ok := agents[id]; !ok {
			agents[id] = nil
		}
		if selected == nil && len(owners) > 0 {
			root := owners[len(owners)-1]
			if subagentsByRoot[root] == nil {
				subagentsByRoot[root] = map[string]bool{}
			}
			subagentsByRoot[root][id] = true
		}
		out.AgentsIncomplete = out.AgentsIncomplete || g.incomplete(a)
	}
	out.Summary.Subagents = int64(len(agents))
	if selected == nil {
		for i := range totalRows {
			r := &totalRows[i]
			r.Subagents = int64(len(subagentsByRoot[SessionKey{r.CLI, r.Session}]))
		}
		out.Primary = totalRows
		activity := g.lastActivity()
		for i := range scoped {
			fact := &scoped[i]
			activity[fact.root] = max(activity[fact.root], fact.row.At)
		}
		problemSpend := func(r LimitRow) float64 {
			return r.CacheBands[1].Money.Official + r.CacheBands[2].Money.Official
		}
		sort.Slice(out.Primary, func(i, j int) bool {
			a, b := out.Primary[i], out.Primary[j]
			if pa, pb := problemSpend(a), problemSpend(b); pa != pb {
				return pa > pb
			}
			at, bt := activity[SessionKey{a.CLI, a.Session}], activity[SessionKey{b.CLI, b.Session}]
			if at != bt {
				return at > bt
			}
			if a.CLI != b.CLI {
				return a.CLI < b.CLI
			}
			return a.Session < b.Session
		})
		out.Secondary = limitModelRowsIndices(scoped, nil, "m:")
		return out
	}
	total := limitRowIndices("main", selected.CLI, "", "主线路", scoped, mainIdx)
	total.Emphasized = true
	total.Subagents = out.Summary.Subagents
	out.Primary = []LimitRow{total}
	models := limitModelRowsIndices(scoped, mainIdx, "main:")
	if len(models) > 1 {
		out.Primary = append(out.Primary, models...)
	}
	for id, idxs := range agents {
		title := id
		if len(idxs) > 0 {
			title = scoped[idxs[len(idxs)-1]].agentTitle
		} else {
			for k := range active {
				if id == k.CLI+":"+k.Session || id == k.CLI+":"+k.Session+":"+k.ID {
					title = g.Names[k]
					if title == "" {
						title = k.ID
					}
					if t := g.Catalog[SessionKey{k.CLI, k.Session}].Title; t != "" && k.CLI != "claude" {
						title = t
					}
					break
				}
			}
		}
		v := limitRowIndices("a:"+id, selected.CLI, "", title, scoped, idxs)
		out.Secondary = append(out.Secondary, v)
	}
	sortLimitRows(out.Secondary)
	return out
}
