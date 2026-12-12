package config

import (
	"errors"
)

// CatalogIndex provides O(1) connection-equivalence and ID lookups across batch preview,
// import confirmation, and subscription merges without changing Catalog's persisted schema.
type CatalogIndex struct {
	ids                map[string]bool
	allHiddenByKey     map[string]bool
	localIDByKey       map[string]string
	sourceHiddenByKey  map[string]map[string]bool
	sourceVisibleIDKey map[string]map[string]string
}

// NewIndex builds a linear O(M) hash index over all existing catalog routes once.
func (c *Catalog) NewIndex() *CatalogIndex {
	n := len(c.Routes)
	idx := &CatalogIndex{
		ids:                make(map[string]bool, n),
		allHiddenByKey:     make(map[string]bool, n*2),
		localIDByKey:       make(map[string]string, n),
		sourceHiddenByKey:  make(map[string]map[string]bool, len(c.Subscriptions)),
		sourceVisibleIDKey: make(map[string]map[string]string, len(c.Subscriptions)),
	}
	for i := range c.Routes {
		r := &c.Routes[i]
		if r.Config.ID != "" {
			idx.ids[r.Config.ID] = true
		}
		if r.Chain != nil {
			continue
		}
		effKey := configKey(r.Config)
		if _, exists := idx.allHiddenByKey[effKey]; !exists {
			idx.allHiddenByKey[effKey] = r.Hidden
		}
		if !r.IsSubscription() {
			if _, exists := idx.localIDByKey[effKey]; !exists {
				idx.localIDByKey[effKey] = r.Config.ID
			}
			continue
		}
		srcKey := effKey
		if len(r.SourceDocument) > 0 && len(r.Overrides) > 0 {
			srcKey = configKey(r.sourceConfig())
		}
		if _, exists := idx.allHiddenByKey[srcKey]; !exists {
			idx.allHiddenByKey[srcKey] = r.Hidden
		}
		bySrc := idx.sourceHiddenByKey[r.SourceID]
		if bySrc == nil {
			bySrc = make(map[string]bool)
			idx.sourceHiddenByKey[r.SourceID] = bySrc
		}
		if _, exists := bySrc[srcKey]; !exists {
			bySrc[srcKey] = r.Hidden
		}
		if !r.Hidden {
			vis := idx.sourceVisibleIDKey[r.SourceID]
			if vis == nil {
				vis = make(map[string]string)
				idx.sourceVisibleIDKey[r.SourceID] = vis
			}
			if _, exists := vis[effKey]; !exists {
				vis[effKey] = r.Config.ID
			}
		}
	}
	return idx
}

// RegisterWithIndex classifies one preview candidate in O(1) using a pre-built CatalogIndex.
func (c *Catalog) RegisterWithIndex(idx *CatalogIndex, p RouteConfig, sourceID string, seen map[string]bool) (duplicate, hidden bool, err error) {
	if err := ValidateRoute(p); err != nil {
		return false, false, err
	}
	key := configKey(p)
	if seen[key] {
		return true, false, nil
	}
	if sourceID == "" {
		if h, exists := idx.allHiddenByKey[key]; exists {
			return true, h, nil
		}
	} else if bySrc := idx.sourceHiddenByKey[sourceID]; bySrc != nil {
		if h, exists := bySrc[key]; exists {
			return true, h, nil
		}
	}
	seen[key] = true
	return false, false, nil
}

// AddWithIndex appends a local route in O(1), deduplicating identical local connection parameters.
func (c *Catalog) AddWithIndex(idx *CatalogIndex, p RouteConfig) (string, bool, error) {
	if err := ValidateRoute(p); err != nil {
		return "", false, err
	}
	key := configKey(p)
	if existingID, exists := idx.localIDByKey[key]; exists {
		return existingID, false, nil
	}
	id, added, err := c.appendIndexed(idx, p, RouteRecord{Config: p, Revision: 1, Origin: OriginLocal})
	if err == nil && added {
		idx.localIDByKey[key] = id
		if _, exists := idx.allHiddenByKey[key]; !exists {
			idx.allHiddenByKey[key] = false
		}
	}
	return id, added, err
}

// AddFromSourceWithIndex saves one provider node in O(1) within its source scope.
func (c *Catalog) AddFromSourceWithIndex(idx *CatalogIndex, p RouteConfig, sourceID, sourceName string, hidden bool) (string, bool, error) {
	if err := ValidateRoute(p); err != nil {
		return "", false, err
	}
	return c.addFromSourcePrekeyed(idx, p, configKey(p), sourceID, sourceName, hidden)
}

func (c *Catalog) addFromSourcePrekeyed(idx *CatalogIndex, p RouteConfig, key, sourceID, sourceName string, hidden bool) (string, bool, error) {
	if _, ok := c.FindSubscription(sourceID); !ok {
		return "", false, errors.New("subscription_not_found")
	}
	if vis := idx.sourceVisibleIDKey[sourceID]; vis != nil {
		if existingID, exists := vis[key]; exists {
			return existingID, false, nil
		}
	}
	id, added, err := c.appendIndexed(idx, p, RouteRecord{Config: p, Revision: 1, Origin: OriginSubscription, SourceID: sourceID, SourceName: sourceName, Hidden: hidden})
	if err == nil && added {
		if !hidden {
			vis := idx.sourceVisibleIDKey[sourceID]
			if vis == nil {
				vis = make(map[string]string)
				idx.sourceVisibleIDKey[sourceID] = vis
			}
			vis[key] = id
		}
		bySrc := idx.sourceHiddenByKey[sourceID]
		if bySrc == nil {
			bySrc = make(map[string]bool)
			idx.sourceHiddenByKey[sourceID] = bySrc
		}
		if _, exists := bySrc[key]; !exists {
			bySrc[key] = hidden
		}
	}
	return id, added, err
}

func (c *Catalog) appendIndexed(idx *CatalogIndex, p RouteConfig, record RouteRecord) (string, bool, error) {
	if len(c.Routes) >= 1000 {
		return "", false, errors.New("catalog_limit")
	}
	if p.ID == "" {
		id, err := randomID()
		if err != nil {
			return "", false, errors.New("route_save_failed")
		}
		p.ID = id
	}
	if idx.ids[p.ID] {
		return "", false, errors.New("route_stale")
	}
	idx.ids[p.ID] = true
	record.Config = p
	record.initializeDocument()
	c.Routes = append(c.Routes, record)
	c.Revision++
	return p.ID, true, nil
}

func uniqueBucketMatch(bucket []int, used map[int]bool) int {
	match := -1
	for _, idx := range bucket {
		if used[idx] {
			continue
		}
		if match >= 0 {
			return -2
		}
		match = idx
	}
	return match
}

func (c *Catalog) fastMergeSource(sourceID string, nodes []SourceNode, complete bool) (MergeReport, error) {
	report := MergeReport{RefreshReport: RefreshReport{Partial: !complete}}
	if _, ok := c.FindSubscription(sourceID); !ok {
		return report, errors.New("subscription_not_found")
	}

	var indexes []int
	for i := range c.Routes {
		if c.Routes[i].IsSubscription() && c.Routes[i].SourceID == sourceID {
			indexes = append(indexes, i)
		}
	}

	exactBuckets := make(map[string][]int, len(indexes))
	nameTLSBuckets := make(map[string][]int, len(indexes))
	tlsBuckets := make(map[string][]int, len(indexes))
	existingEffKeys := make(map[int]string, len(indexes))

	for _, i := range indexes {
		r := &c.Routes[i]
		srcCfg := r.sourceConfig()
		exactKey := configKey(srcCfg)
		if len(r.Overrides) == 0 {
			existingEffKeys[i] = exactKey
		} else {
			existingEffKeys[i] = configKey(r.Config)
		}
		ntKey := sourceKey(r.SourceName, srcCfg)
		tKey := TLSIdentity(srcCfg)
		exactBuckets[exactKey] = append(exactBuckets[exactKey], i)
		nameTLSBuckets[ntKey] = append(nameTLSBuckets[ntKey], i)
		tlsBuckets[tKey] = append(tlsBuckets[tKey], i)
	}

	idx := c.NewIndex()
	used := make(map[int]bool, len(indexes))
	seen := make(map[string]bool, len(nodes))

	for _, node := range nodes {
		if err := ValidateRoute(node.Config); err != nil {
			return report, err
		}
		key := configKey(node.Config)
		if seen[key] {
			continue
		}
		seen[key] = true

		match := -1
		for _, candidateIdx := range exactBuckets[key] {
			if !used[candidateIdx] {
				match = candidateIdx
				break
			}
		}
		if match < 0 {
			match = uniqueBucketMatch(nameTLSBuckets[sourceKey(node.Name, node.Config)], used)
		}
		if match == -2 {
			return report, errors.New("subscription_match_ambiguous")
		}
		if match < 0 {
			match = uniqueBucketMatch(tlsBuckets[TLSIdentity(node.Config)], used)
		}
		if match == -2 {
			return report, errors.New("subscription_match_ambiguous")
		}
		if match < 0 {
			if _, added, err := c.addFromSourcePrekeyed(idx, node.Config, key, sourceID, node.Name, false); err != nil {
				return report, err
			} else if added {
				report.Added++
			} else {
				report.Updated++
			}
			continue
		}

		record := c.Routes[match]
		used[match] = true
		record.initializeDocument()

		next := node.Config
		next.ID = record.Config.ID
		next.Name = node.Name
		record.SourceDocument = DocumentForRoute(next)

		var nextKey string
		if len(record.Overrides) == 0 {
			next.Document = record.SourceDocument
			nextKey = key
		} else {
			raw, err := applyOverrides(record.SourceDocument, record.Overrides)
			if err != nil {
				return report, err
			}
			next, err = RouteFromDocument(raw, next.ID, "")
			if err != nil {
				return report, err
			}
			nextKey = configKey(next)
		}
		if record.NameOverride != "" {
			next.Name = record.NameOverride
		}
		prevKey := existingEffKeys[match]
		connChanged := prevKey != nextKey
		changed := connChanged || record.Config.Name != next.Name || record.SourceName != node.Name || record.SourceRemoved
		if connChanged {
			record.ConfigRevision++
		}
		record.Config = next
		record.SourceName = node.Name
		record.SourceRemoved = false
		if changed {
			record.Revision++
			c.Revision++
		}
		c.Routes[match] = record
		if record.Hidden {
			report.Hidden++
		} else {
			report.Updated++
		}
	}

	for _, i := range indexes {
		if used[i] {
			continue
		}
		record := c.Routes[i]
		if complete && !record.Hidden {
			if !record.SourceRemoved {
				record.SourceRemoved = true
				record.Revision++
				c.Routes[i] = record
				c.Revision++
			}
			report.Removed++
			continue
		}
		report.Kept++
	}

	if err := c.recordRefresh(sourceID, report); err != nil {
		return report, err
	}
	return report, nil
}

// DeleteBatch removes or hides multiple routes in one O(N) pass, skipping the active
// route, routes referenced by surviving chains, and routes referenced by caller rules.
func (c *Catalog) DeleteBatch(ids []string, active string, isReferenced func(string) bool) (deleted []string, skipped int, lastReason string) {
	if len(ids) == 0 {
		return nil, 0, ""
	}
	targets := make(map[string]bool, len(ids))
	for _, id := range ids {
		if id != "" {
			targets[id] = true
		}
	}
	if len(targets) == 0 {
		return nil, 0, ""
	}
	// A chain route's hops are protected only if the chain route itself survives this batch.
	chainRefs := make(map[string]bool)
	for _, r := range c.Routes {
		if r.Chain != nil && !targets[r.Config.ID] {
			chainRefs[r.Chain.FrontID] = true
			chainRefs[r.Chain.FinalID] = true
		}
	}
	kept := make([]RouteRecord, 0, len(c.Routes))
	for _, r := range c.Routes {
		id := r.Config.ID
		if !targets[id] {
			kept = append(kept, r)
			continue
		}
		if id == active {
			skipped++
			lastReason = "route_in_use"
			kept = append(kept, r)
			continue
		}
		if chainRefs[id] || (isReferenced != nil && isReferenced(id)) {
			skipped++
			lastReason = "route_referenced"
			kept = append(kept, r)
			continue
		}
		if r.IsSubscription() {
			if !r.Hidden {
				r.Hidden = true
				r.Revision++
				deleted = append(deleted, id)
			}
			kept = append(kept, r)
		} else {
			deleted = append(deleted, id)
		}
		if c.SelectedID == id {
			c.SelectedID = ""
		}
	}
	if len(deleted) > 0 {
		c.Routes = kept
		c.Revision++
	}
	return deleted, skipped, lastReason
}
