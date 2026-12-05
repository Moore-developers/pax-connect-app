package controller

import (
	"context"
	"time"

	"google.golang.org/protobuf/types/known/timestamppb"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/historystore"
)

type routeAlertPeriod struct {
	from   time.Time
	rule   config.TrafficAlertRule
	sample *pb.RouteAlertWindow
}

type routeFocus struct {
	period    *routeAlertPeriod
	direction string
	fraction  float64
	overBytes uint64
}

func effectiveAlertWindows(p config.TrafficAlertSettings) []alertWindow {
	if p.Enabled {
		return enabledAlertWindows(p)
	}
	defaults := config.DefaultTrafficAlertSettings()
	medium := p.Hour
	defaultMedium := defaults.Hour
	if p.MediumSeconds == 7200 {
		medium = p.TwoHours
		defaultMedium = defaults.TwoHours
	}
	fallback := func(r, d config.TrafficAlertRule) config.TrafficAlertRule {
		if r.Upload == 0 || r.Download == 0 {
			return d
		}
		r.Enabled = true
		return r
	}
	return []alertWindow{
		{seconds: 300, rule: fallback(p.Short, defaults.Short)},
		{seconds: p.MediumSeconds, rule: fallback(medium, defaultMedium)},
		{seconds: 86400, rule: fallback(p.Day, defaults.Day)},
	}
}

func buildRouteAlertPeriods(rules []alertWindow, until time.Time) ([]routeAlertPeriod, time.Time, time.Time) {
	boundary := until.Truncate(trafficBucket5m)
	recentFrom, archiveFrom := boundary, boundary
	periods := make([]routeAlertPeriod, 0, len(rules))
	for _, w := range rules {
		from := until.Add(-time.Duration(w.seconds) * time.Second)
		if w.seconds == 300 {
			recentFrom = from
		} else {
			// Older history has five-minute precision. Use only buckets inside
			// the window, then add the recent tail through the common cutoff.
			from = firstFullTrafficBucket(from)
			archiveFrom = minTime(archiveFrom, from)
		}
		periods = append(periods, routeAlertPeriod{
			from: from,
			rule: w.rule,
			sample: &pb.RouteAlertWindow{
				Seconds: w.seconds, Until: timestamppb.New(until),
			},
		})
	}
	return periods, archiveFrom, recentFrom
}

func pickRouteFocus(periods []routeAlertPeriod) *routeFocus {
	pick := func(allowPartialBelowLimit bool) *routeFocus {
		var best *routeFocus
		for i := range periods {
			p := &periods[i]
			if !p.rule.Enabled || p.rule.Upload == 0 || p.rule.Download == 0 {
				continue
			}
			upRatio := float64(p.sample.Upload) / float64(p.rule.Upload)
			downRatio := float64(p.sample.Download) / float64(p.rule.Download)
			isUpload := upRatio >= downRatio
			ratio := max(upRatio, downRatio)
			if !allowPartialBelowLimit && p.sample.Partial && ratio < 1 {
				continue
			}
			if best != nil && ratio <= best.fraction {
				continue
			}
			used, limit, dir := p.sample.Download, p.rule.Download, "download"
			if isUpload {
				used, limit, dir = p.sample.Upload, p.rule.Upload, "upload"
			}
			var over uint64
			if used > limit {
				over = used - limit
			}
			best = &routeFocus{period: p, direction: dir, fraction: ratio, overBytes: over}
		}
		return best
	}
	if best := pick(false); best != nil {
		return best
	}
	return pick(true)
}

func (c *Controller) alertEvaluationState(snap *trafficSnapshot, proof *coverageSpan) (config.TrafficAlertSettings, string, bool) {
	p := c.trafficAlerts
	if p == nil {
		return config.TrafficAlertSettings{}, "", false
	}
	p.mu.Lock()
	settings, failure := p.settings, p.failure
	p.mu.Unlock()
	c.mu.Lock()
	off := c.current.Status == pb.ProtectionStatus_PROTECTION_STATUS_OFF
	c.mu.Unlock()
	switch {
	case failure != nil || snap.meta.Error != "":
		return settings, "failed", false
	case !settings.Enabled:
		canSample := !off && proof != nil && proof.collecting && snap.now.Sub(proof.last) <= trafficPollSpacing
		return settings, "disabled", canSample
	case off:
		return settings, "proxy_off", false
	case proof == nil || !proof.collecting || snap.now.Sub(proof.last) > trafficPollSpacing:
		return settings, "collection_interrupted", false
	default:
		return settings, "collecting", true
	}
}

// The readout uses the request's pinned history and matching live tail. It
// doesn't wait for the independent per-source notification evaluator.
func (c *Controller) routeAlertProgress(ctx context.Context, snap *trafficSnapshot, proof *coverageSpan, route string) (*pb.RouteAlertProgress, *routeFocus) {
	settings, state, canSample := c.alertEvaluationState(snap, proof)
	if state == "" {
		return nil, nil
	}
	out := &pb.RouteAlertProgress{MonitorState: state, Settings: alertSettingsProto(settings)}
	if !canSample {
		return out, nil
	}
	rules := effectiveAlertWindows(settings)
	if len(rules) == 0 {
		return out, nil
	}
	until := minTime(snap.now, proof.last).Truncate(trafficBucket5s)
	periods, archiveFrom, recentFrom := buildRouteAlertPeriods(rules, until)
	perRoute, err := readAllRouteAlertPeriods(ctx, snap, proof, route, periods, archiveFrom, recentFrom, until)
	if err != nil {
		out.MonitorState = "failed"
		return out, nil
	}
	routePeriods := perRoute[route]
	if routePeriods == nil {
		routePeriods = periods
	}
	for i := range routePeriods {
		if settings.Enabled && routePeriods[i].sample.Partial {
			out.MonitorState = "partial"
		}
		out.Windows = append(out.Windows, routePeriods[i].sample)
	}
	focus := pickRouteFocus(routePeriods)
	if focus != nil {
		out.FocusSeconds = focus.period.sample.Seconds
		out.FocusDirection = focus.direction
	}
	return out, focus
}

func (c *Controller) populateOverviewAlerts(ctx context.Context, snap *trafficSnapshot, proof *coverageSpan, out *pb.RouteUsageResponse) {
	settings, _, canSample := c.alertEvaluationState(snap, proof)
	if !canSample || !settings.Enabled || len(out.Routes) == 0 {
		return
	}
	rules := enabledAlertWindows(settings)
	if len(rules) == 0 {
		return
	}
	until := minTime(snap.now, proof.last).Truncate(trafficBucket5s)
	periods, archiveFrom, recentFrom := buildRouteAlertPeriods(rules, until)
	perRoute, err := readAllRouteAlertPeriods(ctx, snap, proof, "", periods, archiveFrom, recentFrom, until)
	if err != nil {
		return
	}
	for _, summary := range out.Routes {
		routePeriods := perRoute[summary.RouteId]
		if len(routePeriods) == 0 {
			continue
		}
		if focus := pickRouteFocus(routePeriods); focus != nil {
			summary.PeakFraction = focus.fraction
			summary.PeakWindowSeconds = focus.period.sample.Seconds
			summary.PeakOverBytes = focus.overBytes
			summary.PeakDirection = focus.direction
		}
	}
}

func readAllRouteAlertPeriods(
	ctx context.Context, snap *trafficSnapshot, proof *coverageSpan, onlyRoute string,
	template []routeAlertPeriod, archiveFrom, recentFrom, until time.Time,
) (map[string][]routeAlertPeriod, error) {
	earliest := minTime(archiveFrom, recentFrom)
	coverage, err := snap.coverageWithPoll(ctx, earliest, until, proof)
	if err != nil {
		return nil, err
	}
	partialFor := make([]bool, len(template))
	for i, period := range template {
		partialFor[i] = snap.compact.Partial || !fullAggregateCoverage(coverage, period.from, until)
		template[i].sample.Partial = partialFor[i]
	}
	perRoute := map[string][]routeAlertPeriod{}
	ensureRoute := func(route string) []routeAlertPeriod {
		if list := perRoute[route]; list != nil {
			return list
		}
		list := make([]routeAlertPeriod, len(template))
		for i, p := range template {
			list[i] = routeAlertPeriod{
				from: p.from,
				rule: p.rule,
				sample: &pb.RouteAlertWindow{
					Seconds: p.sample.Seconds,
					Until:   p.sample.Until,
					Partial: partialFor[i],
				},
			}
		}
		perRoute[route] = list
		return list
	}
	if onlyRoute != "" {
		ensureRoute(onlyRoute)
	}
	boundary := until.Truncate(trafficBucket5m)
	add := func(route string, at time.Time, up, down uint64, archived, legacy bool) {
		list := ensureRoute(route)
		for i := range list {
			period := &list[i]
			if at.Before(period.from) || (archived && period.sample.Seconds == 300) ||
				(!archived && at.Before(boundary) && period.sample.Seconds != 300) {
				continue
			}
			if legacy {
				period.sample.Partial = true
			} else {
				period.sample.Upload += up
				period.sample.Download += down
			}
		}
	}
	dimensions := []string{"route"}
	read := func(recent bool, from, end time.Time) error {
		if !from.Before(end) {
			return nil
		}
		return snap.read.Rows(ctx, recent, from, end, dimensions, func(row historystore.TrafficRow) error {
			if onlyRoute != "" && row.Object != onlyRoute {
				return nil
			}
			add(row.Object, time.UnixMilli(row.BucketMs), uint64(row.UpBytes), uint64(row.DownBytes), !recent, row.LegacyGap)
			return nil
		})
	}
	if err = read(false, archiveFrom, boundary); err != nil {
		return nil, err
	}
	if err = read(true, recentFrom, until); err != nil {
		return nil, err
	}
	// The uncommitted tail has a single five-second representation. Older
	// uncommitted rows can fill both the short cut and its long-period bucket.
	for _, row := range pendingBuckets(snap.entries, earliest, until) {
		if row.Identity.Dimension != "route" || (onlyRoute != "" && row.Identity.Object != onlyRoute) {
			continue
		}
		list := ensureRoute(row.Identity.Object)
		for i := range list {
			period := &list[i]
			if !row.At.Before(period.from) {
				period.sample.Upload += row.Upload
				period.sample.Download += row.Download
			}
		}
	}
	return perRoute, nil
}
