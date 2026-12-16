package controller

import (
	"context"
	"sort"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/historystore"
)

// Only complete archived buckets inside the hour are counted. The immutable
// snapshot also includes the current collected tail, without counting it twice.
func routeUsageHourStart(at time.Time) time.Time {
	return firstFullTrafficBucket(at.Add(-time.Hour))
}

func firstFullTrafficBucket(from time.Time) time.Time {
	start := from.Truncate(trafficBucket5m)
	if start.Before(from) {
		start = start.Add(trafficBucket5m)
	}
	return start
}

func routeUsageOverview(
	ctx context.Context, snap *trafficSnapshot, at time.Time,
	today []aggregateBucket, todayFrom time.Time, todayCoverage map[int64]aggregateCoverage,
) (*pb.RouteUsageResponse, error) {
	midnight, _, _ := calendarWindow("today", at)
	hour := routeUsageHourStart(at)
	var values []aggregateBucket
	var coverage map[int64]aggregateCoverage
	var err error
	if !hour.Before(todayFrom) && todayCoverage != nil {
		// Reuse already-loaded today route buckets & coverage rows (eliminates 2 redundant SQLite scans).
		values = today
		coverage = todayCoverage
	} else {
		values, err = snap.buckets(ctx, hour, at, []string{"route"})
		if err != nil {
			return nil, historyError(err)
		}
		coverage, err = snap.coverageRows(ctx, hour, at)
		if err != nil {
			return nil, historyError(err)
		}
	}
	out := &pb.RouteUsageResponse{
		From: timestamppb.New(midnight), Until: timestamppb.New(at), SampledAt: timestamppb.New(at),
		HourFrom: timestamppb.New(hour), CoverageStart: timestamppb.New(snap.coverage), Basis: "actual_outbound",
		Partial: snap.meta.Partial || !fullAggregateCoverage(coverage, hour, at),
	}
	sums := map[string]*pb.RouteUsageSummary{}
	sumFor := func(v aggregateBucket) *pb.RouteUsageSummary {
		id := v.Identity.Object
		if sums[id] == nil {
			sums[id] = &pb.RouteUsageSummary{RouteId: id}
		}
		return sums[id]
	}
	for _, v := range today {
		if v.Identity.Kind == "legacy" {
			out.Partial = true
			continue
		}
		if !v.At.Before(midnight) {
			sum := sumFor(v)
			sum.TodayUpload += v.Upload
			sum.TodayDownload += v.Download
		}
	}
	for _, v := range values {
		if v.Identity.Kind == "legacy" {
			out.Partial = true
			continue
		}
		if !v.At.Before(hour) {
			sum := sumFor(v)
			sum.HourUpload += v.Upload
			sum.HourDownload += v.Download
		}
	}
	for _, v := range sums {
		out.Routes = append(out.Routes, v)
	}
	sort.Slice(out.Routes, func(i, j int) bool { return out.Routes[i].RouteId < out.Routes[j].RouteId })
	return out, nil
}

func directionalMetric(up, down uint64, direction string) uint64 {
	switch direction {
	case "upload":
		return up
	case "download":
		return down
	default:
		return up + down
	}
}

func sortUsageRanks(rows []*pb.RouteUsageRank, direction string) []*pb.RouteUsageRank {
	sort.Slice(rows, func(i, j int) bool {
		ma := directionalMetric(rows[i].Upload, rows[i].Download, direction)
		mb := directionalMetric(rows[j].Upload, rows[j].Download, direction)
		if ma != mb {
			return ma > mb
		}
		ta, tb := rows[i].Upload+rows[i].Download, rows[j].Upload+rows[j].Download
		if ta != tb {
			return ta > tb
		}
		return rows[i].Id < rows[j].Id
	})
	return rows[:min(3, len(rows))]
}

func attachAppDomains(
	ctx context.Context, snap *trafficSnapshot, route string,
	from, until time.Time, recentOnly bool, direction string, apps []*pb.RouteUsageRank,
) error {
	if len(apps) == 0 {
		return nil
	}
	wanted := map[string]*pb.RouteUsageRank{}
	for _, app := range apps {
		wanted[app.Id] = app
	}
	grouped := map[string]map[string]*pb.RouteUsageDomainRank{}
	err := snap.eachAppDomain(ctx, from, until, route, recentOnly, func(row historystore.AppDomainRow) error {
		if wanted[row.Source] == nil || (row.UpBytes == 0 && row.DownBytes == 0) {
			return nil
		}
		if grouped[row.Source] == nil {
			grouped[row.Source] = map[string]*pb.RouteUsageDomainRank{}
		}
		entry := grouped[row.Source][row.Target]
		if entry == nil {
			entry = &pb.RouteUsageDomainRank{Id: row.Target, Name: row.TargetName}
			grouped[row.Source][row.Target] = entry
		}
		entry.Upload += uint64(row.UpBytes)
		entry.Download += uint64(row.DownBytes)
		return nil
	})
	if err != nil {
		return historyError(err)
	}
	for id, app := range wanted {
		var list []*pb.RouteUsageDomainRank
		for _, item := range grouped[id] {
			if item.Upload+item.Download > 0 {
				list = append(list, item)
			}
		}
		sort.Slice(list, func(i, j int) bool {
			ma := directionalMetric(list[i].Upload, list[i].Download, direction)
			mb := directionalMetric(list[j].Upload, list[j].Download, direction)
			if ma != mb {
				return ma > mb
			}
			ta, tb := list[i].Upload+list[i].Download, list[j].Upload+list[j].Download
			if ta != tb {
				return ta > tb
			}
			return list[i].Id < list[j].Id
		})
		app.Domains = list[:min(2, len(list))]
	}
	return nil
}

func routeUsageWindowApps(
	ctx context.Context, snap *trafficSnapshot, route string,
	from, until time.Time, recentOnly bool, direction string,
) ([]*pb.RouteUsageRank, error) {
	if !from.Before(until) {
		return nil, nil
	}
	groups := map[string]*pb.RouteUsageRank{}
	accumulate := func(v aggregateBucket) {
		id := v.Identity
		if id.Route != route || id.Kind == "legacy" || v.At.Before(from) || !v.At.Before(until) {
			return
		}
		if id.Dimension != "application" && id.Dimension != "system" && id.Dimension != "unknown" {
			return
		}
		key := id.Kind + ":" + id.Object
		entry := groups[key]
		if entry == nil {
			entry = &pb.RouteUsageRank{Id: key, Name: storedAggregateName(id)}
			groups[key] = entry
		}
		entry.Upload += v.Upload
		entry.Download += v.Download
	}
	dims := []string{"application", "system", "unknown"}
	if recentOnly && !until.Before(snap.now.Add(-trafficRecentRetention)) {
		err := snap.read.Rows(ctx, true, from, until, dims, func(row historystore.TrafficRow) error {
			if row.Route != route {
				return nil
			}
			v, err := decodeTrafficRow(row)
			if err != nil {
				return err
			}
			v.Identity = projectStoredIdentity(v.Identity)
			accumulate(v)
			return nil
		})
		if err != nil {
			return nil, historyError(err)
		}
		for _, v := range pendingBuckets(snap.entries, from, until) {
			v.Identity = projectStoredIdentity(v.Identity)
			accumulate(v)
		}
	} else {
		err := snap.eachBucket(ctx, from, until, dims, func(v aggregateBucket) error {
			accumulate(v)
			return nil
		})
		if err != nil {
			return nil, historyError(err)
		}
	}
	var rows []*pb.RouteUsageRank
	for _, v := range groups {
		if v.Upload+v.Download > 0 {
			rows = append(rows, v)
		}
	}
	top := sortUsageRanks(rows, direction)
	if err := attachAppDomains(ctx, snap, route, from, until, recentOnly, direction, top); err != nil {
		return nil, err
	}
	return top, nil
}

func routeUsageRanks(ctx context.Context, snap *trafficSnapshot, route string, from, at time.Time, out *pb.RouteUsageResponse) error {
	groups := map[string]map[string]*pb.RouteUsageRank{}
	addRank := func(id aggregateIdentity, up, down uint64) {
		if id.Kind == "legacy" || (up == 0 && down == 0) {
			return
		}
		dimension := id.Dimension
		if dimension == "system" || dimension == "unknown" {
			dimension = "application"
		}
		if groups[dimension] == nil {
			groups[dimension] = map[string]*pb.RouteUsageRank{}
		}
		key := id.Object
		if dimension == "application" {
			key = id.Kind + ":" + key
		}
		if groups[dimension][key] == nil {
			groups[dimension][key] = &pb.RouteUsageRank{Id: key, Name: storedAggregateName(id)}
		}
		sum := groups[dimension][key]
		sum.Upload += up
		sum.Download += down
	}
	dims := []string{"application", "system", "unknown", "domain", "ip"}
	consumeSQL := func(row historystore.RouteDimensionRankRow) error {
		id := projectStoredIdentity(aggregateIdentity{
			Dimension: row.Dimension,
			Object:    row.Object,
			Route:     route,
			Name:      row.Name,
			Kind:      row.SourceKind,
		})
		addRank(id, uint64(max(0, row.UpBytes)), uint64(max(0, row.DownBytes)))
		return nil
	}
	// Push route + dimension filtering and SUM() aggregation into SQLite (uses traffic_5m_route_dim_bucket).
	boundary := at.Truncate(trafficBucket5m)
	from5m := from.Truncate(trafficBucket5m)
	if from5m.Before(boundary) {
		if err := snap.read.RouteDimensionRanks(ctx, "traffic_5m", route, from5m, boundary, dims, consumeSQL); err != nil {
			return historyError(err)
		}
	}
	if at.After(boundary) {
		if at.Before(snap.now.Add(-10 * time.Minute)) {
			if err := snap.read.RouteDimensionRanks(ctx, "traffic_5m", route, boundary, boundary.Add(trafficBucket5m), dims, consumeSQL); err != nil {
				return historyError(err)
			}
		} else {
			if err := snap.read.RouteDimensionRanks(ctx, "recent_cuts", route, boundary, at, dims, consumeSQL); err != nil {
				return historyError(err)
			}
		}
	}
	for _, v := range pendingBuckets(snap.entries, from, at) {
		v.Identity = projectStoredIdentity(v.Identity)
		if v.Identity.Route != route || v.At.Before(from) {
			continue
		}
		switch v.Identity.Dimension {
		case "application", "system", "unknown", "domain", "ip":
			addRank(v.Identity, v.Upload, v.Download)
		}
	}
	top := func(dimension string) []*pb.RouteUsageRank {
		rows := []*pb.RouteUsageRank{}
		for _, v := range groups[dimension] {
			if v.Upload+v.Download > 0 {
				rows = append(rows, v)
			}
		}
		return sortUsageRanks(rows, "")
	}
	out.Applications, out.Domains, out.Ips = top("application"), top("domain"), top("ip")
	return attachAppDomains(ctx, snap, route, from, at, false, "", out.Applications)
}
