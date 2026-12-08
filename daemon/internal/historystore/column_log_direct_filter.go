package historystore

import (
	"context"
	"database/sql"
	"net/netip"
	"path/filepath"
	"strings"

	"pax-connect/daemon/internal/config"
)

type identityFilterRow struct {
	appID       string
	appName     string
	appLower    string
	process     string
	purpose     string
	domainLower string
	normIP      string
	ipAddr      netip.Addr
	port        uint32
	transport   string
	direction   string
	routeID     string
	routeName   string
}

func (r *ColumnRollup) identityFilterCache(ctx context.Context, db *sql.DB) (map[int64]identityFilterRow, error) {
	r.idFilterMu.RLock()
	if r.idFilterRows != nil {
		m := r.idFilterRows
		r.idFilterMu.RUnlock()
		return m, nil
	}
	r.idFilterMu.RUnlock()

	rows, err := db.QueryContext(ctx, "SELECT id,application_id,application,process,purpose,domain,ip,port,transport,direction,route_id,route_name FROM col_identities")
	if err != nil {
		return nil, err
	}
	defer func() { _ = rows.Close() }()

	out := make(map[int64]identityFilterRow, 4096)
	for rows.Next() {
		var id int64
		var row identityFilterRow
		var domain, rawIP string
		var port int64
		if err = rows.Scan(&id, &row.appID, &row.appName, &row.process, &row.purpose, &domain, &rawIP, &port, &row.transport, &row.direction, &row.routeID, &row.routeName); err != nil {
			return nil, err
		}
		row.appLower = strings.ToLower(row.appName + " " + row.appID)
		row.domainLower = strings.TrimSuffix(strings.ToLower(domain), ".")
		if port > 0 {
			row.port = uint32(port)
		}
		if addr, perr := netip.ParseAddr(strings.TrimSpace(rawIP)); perr == nil {
			addr = addr.Unmap()
			row.ipAddr = addr
			row.normIP = addr.String()
		}
		out[id] = row
	}
	if err = rows.Err(); err != nil {
		return nil, err
	}

	r.idFilterMu.Lock()
	r.idFilterRows = out
	r.idFilterMu.Unlock()
	return out, nil
}

type ipMatcher struct {
	active bool
	prefix netip.Prefix
	hasPfx bool
	addr   netip.Addr
	hasAdr bool
}

func newIPMatcher(raw string) ipMatcher {
	if raw == "" {
		return ipMatcher{}
	}
	m := ipMatcher{active: true}
	if p, err := netip.ParsePrefix(raw); err == nil {
		m.prefix, m.hasPfx = p, true
	} else if a, err := netip.ParseAddr(raw); err == nil {
		m.addr, m.hasAdr = a.Unmap(), true
	}
	return m
}

func (m ipMatcher) match(addr netip.Addr) bool {
	if !addr.IsValid() {
		return false
	}
	if m.hasPfx {
		return m.prefix.Contains(addr)
	}
	if m.hasAdr {
		return m.addr == addr
	}
	return false
}

type directActivityMatcher struct {
	f          ColumnLogFilter
	collection string
	userMap    map[int64]bool
	appMap     map[int64]string
	sysMap     map[int64]string
	idRows     map[int64]identityFilterRow
	dnsKeys    map[string]struct{}

	levelNum   int
	levels     map[int]struct{}
	kinds      map[string]struct{}
	transports map[string]struct{}
	directions map[string]struct{}
	dnsOnly    bool
	appSub     string
	domTarget  string
	domSuffix  string
	targetIP   ipMatcher
	slowMin    uint64

	// When non-nil, identity_id must be in this set for flow_present==1 rows.
	// If flowIdentityOnly is true and len(allowedFlowIDs)==0, no row can match at all.
	allowedFlowIDs   map[int64]struct{}
	flowIdentityOnly bool
	needsExtraCols   bool
}

func newDirectActivityMatcher(
	ctx context.Context,
	db *sql.DB,
	r *ColumnRollup,
	f ColumnLogFilter,
	collection string,
	appsCount int,
	classify func(string, string) (config.RoutingApplication, bool),
) (*directActivityMatcher, error) {
	m := &directActivityMatcher{
		f:          f,
		collection: collection,
		levelNum:   levelNum(f.Level),
		dnsOnly:    len(f.Kinds) == 1 && f.Kinds[0] == "dns",
		appSub:     strings.ToLower(f.Application),
		targetIP:   newIPMatcher(f.TargetIP),
	}
	if f.Domain != "" {
		m.domTarget = strings.TrimSuffix(strings.ToLower(f.Domain), ".")
		m.domSuffix = "." + m.domTarget
	}
	if f.Quick == "slow" {
		m.slowMin = f.MinLatency
		if m.slowMin == 0 {
			m.slowMin = 1000
		}
	}
	if len(f.Levels) > 0 {
		m.levels = make(map[int]struct{}, len(f.Levels))
		for _, v := range f.Levels {
			m.levels[levelNum(v)] = struct{}{}
		}
	}
	if len(f.Kinds) > 0 {
		m.kinds = make(map[string]struct{}, len(f.Kinds))
		for _, v := range f.Kinds {
			m.kinds[v] = struct{}{}
		}
	}
	if len(f.Transports) > 0 {
		m.transports = make(map[string]struct{}, len(f.Transports))
		for _, v := range f.Transports {
			m.transports[v] = struct{}{}
		}
	}
	if len(f.Directions) > 0 {
		m.directions = make(map[string]struct{}, len(f.Directions))
		for _, v := range f.Directions {
			m.directions[v] = struct{}{}
		}
	}

	var err error
	m.userMap, m.appMap, m.sysMap, err = r.identityLookup(ctx, db, appsCount, classify)
	if err != nil {
		return nil, err
	}
	m.idRows, err = r.identityFilterCache(ctx, db)
	if err != nil {
		return nil, err
	}

	if f.DNSAnswerIP != "" {
		ansMatcher := newIPMatcher(f.DNSAnswerIP)
		m.dnsKeys = make(map[string]struct{})
		if ansMatcher.hasPfx || ansMatcher.hasAdr {
			rows, qerr := db.QueryContext(ctx, "SELECT owner_key,value FROM col_answers WHERE owner_kind=2")
			if qerr != nil {
				return nil, qerr
			}
			for rows.Next() {
				var ok, val string
				if qerr = rows.Scan(&ok, &val); qerr != nil {
					_ = rows.Close()
					return nil, qerr
				}
				if addr, perr := netip.ParseAddr(strings.TrimSpace(val)); perr == nil && ansMatcher.match(addr.Unmap()) {
					m.dnsKeys[strings.TrimPrefix(ok, "activity\x00")] = struct{}{}
				}
			}
			_ = rows.Close()
		}
	}

	m.needsExtraCols = f.Quick != "" || len(f.Kinds) > 0 || f.RulePackage != "" || f.MinLatency > 0 ||
		f.Dimension == "system" || f.Scope == "system"

	// Pre-filter identity_ids in Go when identity-level criteria are present.
	hasIDCriteria := f.Application != "" || f.Domain != "" || f.TargetIP != "" || f.Port > 0 ||
		f.Route != "" || len(f.Transports) > 0 || len(f.Directions) > 0 ||
		(f.Dimension == "ip" && f.ObjectID != "" && f.ObjectID != "all")
	if hasIDCriteria {
		m.flowIdentityOnly = f.Scope == "access" || f.Application != "" || f.Domain != "" || f.TargetIP != "" ||
			f.Port > 0 || f.Route != "" || len(f.Transports) > 0 || len(f.Directions) > 0
		m.allowedFlowIDs = make(map[int64]struct{}, 256)
		for id, row := range m.idRows {
			if m.matchIdentity(id, row) {
				m.allowedFlowIDs[id] = struct{}{}
			}
		}
	}
	return m, nil
}

func (m *directActivityMatcher) matchIdentity(id int64, row identityFilterRow) bool {
	if len(m.transports) > 0 {
		if _, ok := m.transports[row.transport]; !ok {
			return false
		}
	}
	if len(m.directions) > 0 {
		if _, ok := m.directions[row.direction]; !ok {
			return false
		}
	}
	if m.appSub != "" && !strings.Contains(row.appLower, m.appSub) {
		return false
	}
	if m.domTarget != "" {
		switch m.f.DomainMode {
		case "exact":
			if row.domainLower != m.domTarget {
				return false
			}
		case "suffix":
			if row.domainLower != m.domTarget && !strings.HasSuffix(row.domainLower, m.domSuffix) {
				return false
			}
		default:
			if !strings.Contains(row.domainLower, m.domTarget) {
				return false
			}
		}
	}
	if m.targetIP.active {
		if row.purpose == "dns" || !m.targetIP.match(row.ipAddr) {
			return false
		}
	}
	if m.f.Port > 0 && row.port != m.f.Port {
		return false
	}
	if m.f.Route != "" && row.routeID != m.f.Route && row.routeName != m.f.Route {
		return false
	}
	if m.f.Dimension == "ip" && m.f.ObjectID != "" && m.f.ObjectID != "all" {
		want := m.f.ObjectID
		got := row.normIP
		if got == "" {
			got = "unknown"
		}
		if got != want {
			return false
		}
	}
	_ = id
	return true
}

type directScanRow struct {
	key             string
	lastNS          int64
	flowPresent     int
	identityID      int64
	level           int
	primaryDomain   string
	recordKind      string
	systemCategory  string
	categoryName    string
	categorySymbol  string
	rulePackage     string
	latencyKnown    int
	latency         int64
	stateUnknown    int
	closedAtValid   bool
	metricsPresent  int
	asOf            string
	failure         string
}

func (m *directActivityMatcher) matchRow(row *directScanRow) bool {
	if m.levelNum != 0 && row.level != m.levelNum {
		return false
	}
	if len(m.levels) > 0 {
		if _, ok := m.levels[row.level]; !ok {
			return false
		}
	}
	if m.f.Scope == "access" {
		if row.flowPresent != 1 {
			return false
		}
		if m.f.Dimension == "application" && !m.userMap[row.identityID] {
			return false
		}
	}
	if m.f.Scope == "system" || m.f.Dimension == "system" {
		if m.f.Scope == "" {
			if row.flowPresent != 0 {
				return false
			}
		} else if row.flowPresent == 1 && m.userMap[row.identityID] {
			return false
		}
	}
	if m.allowedFlowIDs != nil {
		if row.flowPresent != 1 {
			if m.flowIdentityOnly {
				return false
			}
		} else if _, ok := m.allowedFlowIDs[row.identityID]; !ok {
			return false
		}
	}

	idRow := m.idRows[row.identityID]
	if !m.f.IncludeDNS && !m.dnsOnly && m.f.ConnectionKey == "" && m.f.Scope != "system" {
		if row.flowPresent == 1 && idRow.purpose == "dns" && row.level == 1 {
			return false
		}
	}

	kind := row.recordKind
	if row.flowPresent == 1 {
		if idRow.purpose == "dns" {
			kind = "dns"
		} else {
			kind = "access"
		}
	}
	if len(m.kinds) > 0 {
		if _, ok := m.kinds[kind]; !ok {
			return false
		}
	}

	switch m.f.Quick {
	case "problems":
		if row.level != 2 && row.level != 3 {
			if row.flowPresent != 1 {
				return false
			}
			state := row.stateUnknown == 1
			if !state && m.collection != "collecting" {
				state = !row.closedAtValid && row.metricsPresent == 1 && row.asOf != "0001-01-01T00:00:00Z"
			}
			if !state {
				return false
			}
		}
	case "blocked":
		if row.flowPresent != 1 || (idRow.direction != "blocked" && row.failure != "rule_rejected") {
			return false
		}
	case "slow":
		if kind != "access" || row.latencyKnown != 1 || uint64(row.latency) < m.slowMin {
			return false
		}
	}

	if m.f.RulePackage != "" && (row.flowPresent != 1 || row.rulePackage != m.f.RulePackage) {
		return false
	}
	if m.f.MinLatency > 0 && (kind != "access" || row.latencyKnown != 1 || uint64(row.latency) < m.f.MinLatency) {
		return false
	}
	if m.f.DNSAnswerIP != "" {
		if kind != "dns" {
			return false
		}
		if _, ok := m.dnsKeys[row.key]; !ok {
			return false
		}
	}

	if m.f.ObjectID != "" && m.f.ObjectID != "all" {
		objID, _, _ := m.objectIdentity(row, idRow)
		if objID != m.f.ObjectID {
			return false
		}
	}
	return true
}

func (m *directActivityMatcher) objectIdentity(row *directScanRow, idRow identityFilterRow) (string, string, string) {
	if m.f.Dimension == "system" {
		if row.flowPresent == 0 {
			name := row.categoryName
			if name == "" {
				name = "系统事件"
			}
			return row.systemCategory, name, row.categorySymbol
		}
		sysID := m.sysMap[row.identityID]
		name := "未识别进程"
		switch {
		case idRow.purpose == "dns":
			name = "域名解析"
		case idRow.appName != "":
			name = idRow.appName
		case idRow.process != "":
			name = filepath.Base(idRow.process)
		}
		sym := "gearshape"
		if m.userMap[row.identityID] {
			sym = "app"
		}
		return sysID, name, sym
	}
	sym := row.categorySymbol
	if row.flowPresent == 1 {
		if m.userMap[row.identityID] {
			sym = "app"
		} else {
			sym = "gearshape"
		}
	}
	switch m.f.Dimension {
	case "application":
		if m.userMap[row.identityID] {
			return m.appMap[row.identityID], idRow.appName, sym
		}
		trimmed := strings.TrimSpace(idRow.appName)
		if trimmed != "" && trimmed != "unknown" && trimmed != "未识别应用" && trimmed != "未识别的应用" {
			if idRow.appID != "" {
				return idRow.appID, trimmed, sym
			}
			return trimmed, trimmed, sym
		}
		return "unknown", "未记录", sym
	case "ip":
		if idRow.normIP != "" {
			return idRow.normIP, idRow.normIP, sym
		}
		return "unknown", "未记录", sym
	default:
		if row.primaryDomain != "" {
			return row.primaryDomain, row.primaryDomain, sym
		}
		return "unknown", "未记录", sym
	}
}

