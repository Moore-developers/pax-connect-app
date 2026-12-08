package historystore

import (
	"context"
	"sort"
	"strings"
)

// fastObjects handles the common activity directory (application / domain) using an index-only
// GROUP BY over snap_col_groups instead of materializing and window-sorting 1M rows.
func (s *ColumnLogSelection) fastObjects(ctx context.Context, f ColumnLogFilter, search, selected string, offset, limit int) (items []ColumnLogObject, total, unknown, objects uint64, chosen *ColumnLogObject, handled bool, err error) {
	if s.hasDelta || s.Window.Route != "" || s.Window.ConnectionKey != "" || !s.basicActivity(f) || f.Scope != "access" {
		return nil, 0, 0, 0, nil, false, nil
	}
	if f.Dimension != "application" && f.Dimension != "domain" && f.Dimension != "" {
		return nil, 0, 0, 0, nil, false, nil
	}
	if f.Dimension == "application" {
		items, total, unknown, objects, chosen, err = s.fastApplicationObjects(ctx, f, search, selected, offset, limit)
		return items, total, unknown, objects, chosen, true, err
	}
	items, total, unknown, objects, chosen, err = s.fastDomainObjects(ctx, f, search, selected, offset, limit)
	return items, total, unknown, objects, chosen, true, err
}

func (s *ColumnLogSelection) fastObjectWhere(f ColumnLogFilter) (string, []any) {
	clauses := []string{
		"g.view=?",
		"g.last_ns>?",
		"g.last_ns<=?",
		"g.first_ns>?",
		"g.first_ns>=?",
		"g.until_ns<=?",
		"g.flow_present=1",
	}
	args := []any{
		s.Window.View,
		columnQueryTime(s.Window.From),
		columnQueryTime(s.Window.Until),
		columnQueryTime(s.Window.From),
		columnQueryTime(s.Window.Cutoff),
		columnQueryTime(s.Window.Until),
	}
	if f.Level != "" {
		clauses = append(clauses, "g.level=?")
		args = append(args, map[string]int{"info": 1, "warning": 2, "error": 3}[f.Level])
	}
	if !f.IncludeDNS {
		clauses = append(clauses, "NOT(g.source_kind='dns' AND g.level=1)")
	}
	return strings.Join(clauses, " AND "), args
}

func (s *ColumnLogSelection) fastApplicationObjects(ctx context.Context, f ColumnLogFilter, search, selected string, offset, limit int) (items []ColumnLogObject, total, unknown, objects uint64, chosen *ColumnLogObject, err error) {
	where, args := s.fastObjectWhere(f)
	// Step 1: index-only GROUP BY identity_id on col_groups_window (0 table lookups for 1M rows),
	// then join only the ~hundreds of distinct identity_ids to log_app_matches.
	query := `
WITH id_counts AS (
  SELECT g.identity_id, count(*) AS cnt
  FROM snap_col_groups g
  WHERE ` + where + `
  GROUP BY g.identity_id
)
SELECT ua.id, ua.name, sum(c.cnt) AS n
FROM id_counts c
JOIN snap_col_identities i ON i.id = c.identity_id
JOIN log_app_matches ua ON ua.app_id = i.application_id AND ua.process = i.process
GROUP BY ua.id, ua.name`
	rows, err := s.q.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, 0, 0, 0, nil, err
	}
	var all []ColumnLogObject
	for rows.Next() {
		var id, name string
		var cnt uint64
		if err = rows.Scan(&id, &name, &cnt); err != nil {
			_ = rows.Close()
			return nil, 0, 0, 0, nil, err
		}
		total += cnt
		all = append(all, ColumnLogObject{ID: id, Name: name, Symbol: "app", Count: cnt})
	}
	err = rows.Err()
	closeErr := rows.Close()
	if err != nil {
		return nil, 0, 0, 0, nil, err
	}
	if closeErr != nil {
		return nil, 0, 0, 0, nil, closeErr
	}
	items, objects, chosen = finishFastObjects(all, search, selected, offset, limit)
	return items, total, 0, objects, chosen, nil
}

func (s *ColumnLogSelection) fastDomainObjects(ctx context.Context, f ColumnLogFilter, search, selected string, offset, limit int) (items []ColumnLogObject, total, unknown, objects uint64, chosen *ColumnLogObject, err error) {
	where, args := s.fastObjectWhere(f)
	// Index-only GROUP BY primary_domain over col_groups_domain_window.
	query := `
SELECT g.primary_domain, count(*) AS cnt
FROM snap_col_groups g
WHERE ` + where + `
GROUP BY g.primary_domain`
	rows, err := s.q.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, 0, 0, 0, nil, err
	}
	var all []ColumnLogObject
	for rows.Next() {
		var domain string
		var cnt uint64
		if err = rows.Scan(&domain, &cnt); err != nil {
			_ = rows.Close()
			return nil, 0, 0, 0, nil, err
		}
		total += cnt
		if domain == "" {
			unknown += cnt
			continue
		}
		all = append(all, ColumnLogObject{ID: domain, Name: domain, Symbol: "app", Count: cnt})
	}
	err = rows.Err()
	closeErr := rows.Close()
	if err != nil {
		return nil, 0, 0, 0, nil, err
	}
	if closeErr != nil {
		return nil, 0, 0, 0, nil, closeErr
	}
	items, objects, chosen = finishFastObjects(all, search, selected, offset, limit)
	return items, total, unknown, objects, chosen, nil
}

func finishFastObjects(all []ColumnLogObject, search, selected string, offset, limit int) (items []ColumnLogObject, objects uint64, chosen *ColumnLogObject) {
	if selected != "" {
		for i := range all {
			if all[i].ID == selected {
				c := all[i]
				chosen = &c
				break
			}
		}
	}
	needle := strings.ToLower(search)
	filtered := all
	if needle != "" {
		filtered = make([]ColumnLogObject, 0, len(all))
		for _, o := range all {
			if strings.Contains(strings.ToLower(o.Name), needle) {
				filtered = append(filtered, o)
			}
		}
	}
	type ranked struct {
		obj   ColumnLogObject
		lower string
	}
	r := make([]ranked, len(filtered))
	for i, o := range filtered {
		r[i] = ranked{obj: o, lower: strings.ToLower(o.Name)}
	}
	sort.Slice(r, func(i, j int) bool {
		if r[i].obj.Count != r[j].obj.Count {
			return r[i].obj.Count > r[j].obj.Count
		}
		if r[i].lower != r[j].lower {
			return r[i].lower < r[j].lower
		}
		return r[i].obj.ID < r[j].obj.ID
	})
	objects = uint64(len(r))
	if offset < 0 {
		offset = 0
	}
	if offset >= len(r) || limit <= 0 {
		return nil, objects, chosen
	}
	end := min(len(r), offset+limit)
	items = make([]ColumnLogObject, 0, end-offset)
	for i := offset; i < end; i++ {
		items = append(items, r[i].obj)
	}
	return items, objects, chosen
}
