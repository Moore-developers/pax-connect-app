package controller

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"pax-connect/daemon/internal/config"
)

// Rule candidates are installed bundles, not the broader traffic source list.
func (c *Controller) localRoutingApplications(ctx context.Context) []config.RoutingApplication {
	values := c.installedRoutingBundleMap(ctx, routingApplicationRoots())
	c.attachRecentApplicationDomains(ctx, values)
	return sortedRoutingApplications(values)
}

func (c *Controller) localRoutingBundles(ctx context.Context) []config.RoutingApplication {
	return sortedRoutingApplications(c.installedRoutingBundleMap(ctx, routingApplicationRoots()))
}

func (c *Controller) queryRoutingApplications(ctx context.Context) []config.RoutingApplication {
	if c.routing != nil && c.routing.applicationQuery != nil {
		return c.routing.applicationQuery(ctx)
	}
	return c.localRoutingApplications(ctx)
}

func (c *Controller) resolveRoutingAppsForCore(ctx context.Context) []config.RoutingApplication {
	if c.routing != nil && c.routing.applicationQuery != nil {
		return c.routing.applicationQuery(ctx)
	}
	return c.localRoutingBundles(ctx)
}

func routingApplicationRoots() []string {
	roots := []string{"/Applications"}
	if home, err := os.UserHomeDir(); err == nil {
		roots = append(roots, filepath.Join(home, "Applications"))
	}
	return roots
}

func (c *Controller) installedRoutingApplications(ctx context.Context, roots []string) []config.RoutingApplication {
	values := c.installedRoutingBundleMap(ctx, roots)
	c.attachRecentApplicationDomains(ctx, values)
	return sortedRoutingApplications(values)
}

func (c *Controller) installedRoutingBundleMap(ctx context.Context, roots []string) map[string]config.RoutingApplication {
	values := map[string]config.RoutingApplication{}
	add := func(f config.FlowFact) {
		source := config.ClassifyTrafficSource(f)
		if source.Kind != "app" {
			return
		}
		if f.Process == "" || !filepath.IsAbs(f.Process) || ctx.Err() != nil {
			return
		}
		// Revalidate current on-disk identity, rather than trust a historical display name.
		identifyHistoryApplicationContext(ctx, &f)
		if f.ApplicationID == "" || strings.HasPrefix(f.ApplicationID, "process:") {
			return
		}
		path := f.Process
		bundle := false
		for p := filepath.Dir(path); p != "/" && p != "."; p = filepath.Dir(p) {
			if strings.HasSuffix(p, ".app") {
				path = p
				bundle = true
			}
		}
		if !bundle {
			return
		}
		resolved, err := filepath.EvalSymlinks(path)
		if err != nil || strings.HasPrefix(resolved, "/System/") || strings.HasPrefix(resolved, "/Library/Apple/") {
			return
		}
		if info, err := os.Stat(resolved); err != nil || !info.IsDir() {
			return
		}
		a, exists := values[f.ApplicationID]
		if !exists {
			a = config.RoutingApplication{ID: f.ApplicationID, Name: f.Application, Path: path, Bundle: bundle}
		}
		if len(values) < 512 || exists {
			values[a.ID] = a
		}
	}
	// Installed main bundles can be chosen before their first observed connection.
	for _, root := range roots {
		entries, _ := os.ReadDir(root)
		for _, entry := range entries {
			if ctx.Err() != nil {
				break
			}
			if strings.HasSuffix(entry.Name(), ".app") {
				add(config.FlowFact{Process: filepath.Join(root, entry.Name(), "Contents/MacOS/pax-identity")})
			} else if entry.IsDir() {
				nested, _ := os.ReadDir(filepath.Join(root, entry.Name()))
				for _, app := range nested {
					if strings.HasSuffix(app.Name(), ".app") {
						add(config.FlowFact{Process: filepath.Join(root, entry.Name(), app.Name(), "Contents/MacOS/pax-identity")})
					}
				}
			}
		}
	}
	return values
}

func (c *Controller) attachRecentApplicationDomains(ctx context.Context, values map[string]config.RoutingApplication) {
	domainBudget := 4096
	if job, e := c.logJob(); e == nil && ctx.Err() == nil {
		if source, ok := job.logs.(interface {
			RecentSummaries(context.Context, int64, int64, int) ([]config.LogConnectionSummary, error)
		}); ok {
			summaries, _ := source.RecentSummaries(ctx, time.Now().Add(-24*time.Hour).UnixMilli(), time.Now().UnixMilli(), 10000)
			for _, summary := range summaries {
				f := summary.Fact
				source := config.ClassifyTrafficSource(f)
				if source.Kind != "app" {
					continue
				}
				if a, ok := values[f.ApplicationID]; ok {
					if f.Domain != "" && len(a.Domains) < 32 && domainBudget > 0 && !slices.Contains(a.Domains, f.Domain) {
						if v, e := config.NormalizeRoutingTarget("domain", f.Domain); e == nil {
							a.Domains = append(a.Domains, v)
							domainBudget--
							values[a.ID] = a
						}
					}
				}
			}
		}
	}
}

func sortedRoutingApplications(values map[string]config.RoutingApplication) []config.RoutingApplication {
	out := make([]config.RoutingApplication, 0, len(values))
	for _, a := range values {
		slices.Sort(a.Domains)
		out = append(out, a)
	}
	slices.SortFunc(out, func(a, b config.RoutingApplication) int {
		if n := strings.Compare(a.Name, b.Name); n != 0 {
			return n
		}
		return strings.Compare(a.ID, b.ID)
	})
	return out
}

func libraryHasEnabledApplicationRule(l config.RoutingLibrary) bool {
	for _, pkg := range l.Packages {
		if !pkg.Enabled {
			continue
		}
		for _, r := range pkg.RulesForMatching() {
			if r.Enabled && r.Method == "application" {
				return true
			}
		}
	}
	return false
}

func (c *Controller) routingRouteTags(ctx context.Context) map[string]string {
	out := map[string]string{}
	for _, p := range c.coreProfiles(ctx) {
		out["route:"+p.ID] = config.RuntimeTag(p)
	}
	return out
}

func (c *Controller) routingRouteNames() map[string]string {
	if c.routes == nil {
		return nil
	}
	names := make(map[string]string, len(c.routes.catalog.Routes))
	for _, record := range c.routes.catalog.Routes {
		names["route:"+record.Config.ID] = record.Config.Name
	}
	return names
}

// Existing references survive loss of availability. New assignments must
// name a route that the catalog can resolve, even while the rule is disabled.
func validateNewRoutingDestinations(old, next config.RoutingLibrary, available map[string]string) error {
	previous := map[[2]string]string{}
	for _, p := range old.Packages {
		previous[[2]string{p.ID, ""}] = p.Destination
		if p.Kind == "priority" {
			for _, r := range p.Rules {
				previous[[2]string{p.ID, r.ID}] = r.Destination
			}
		}
	}
	missing := func(packageID, ruleID, destination string) bool {
		return strings.HasPrefix(destination, "route:") &&
			destination != previous[[2]string{packageID, ruleID}] && available[destination] == ""
	}
	for _, p := range next.Packages {
		if missing(p.ID, "", p.Destination) {
			return errors.New("routing_route_unavailable")
		}
		if p.Kind == "priority" {
			for _, r := range p.Rules {
				if missing(p.ID, r.ID, r.Destination) {
					return errors.New("routing_route_unavailable")
				}
			}
		}
	}
	return nil
}

func newEnabledFixedDestinations(old, next config.RoutingLibrary) []string {
	type state struct {
		destination string
		enabled     bool
	}
	previous := map[[2]string]state{}
	for _, p := range old.Packages {
		previous[[2]string{p.ID, ""}] = state{destination: p.Destination, enabled: p.Enabled}
		if p.Kind == "priority" {
			for _, r := range p.Rules {
				previous[[2]string{p.ID, r.ID}] = state{destination: r.Destination, enabled: p.Enabled && r.Enabled}
			}
		}
	}
	var changed []string
	collect := func(packageID, ruleID, destination string, enabled bool) {
		if !enabled || !strings.HasPrefix(destination, "route:") {
			return
		}
		prev := previous[[2]string{packageID, ruleID}]
		if prev.enabled && prev.destination == destination {
			return
		}
		changed = append(changed, destination)
	}
	for _, p := range next.Packages {
		collect(p.ID, "", p.Destination, p.Enabled)
		if p.Kind == "priority" {
			for _, r := range p.Rules {
				collect(p.ID, r.ID, r.Destination, p.Enabled && r.Enabled)
			}
		}
	}
	return changed
}

// validateLoadedNewRoutingDestinations rejects newly assigned or newly enabled
// fixed routes that are absent from the running core, while preserving older
// saved rules whose routes later became unavailable.
func validateLoadedNewRoutingDestinations(old, next config.RoutingLibrary, available map[string]string, loaded func(string) bool) error {
	for _, destination := range newEnabledFixedDestinations(old, next) {
		tag := available[destination]
		if tag == "" || !loaded(tag) {
			return errors.New("routing_route_unavailable")
		}
	}
	return nil
}

// References include disabled rules: deleting a route cannot silently break a saved choice.
func (c *Controller) routingReferences(id string) bool {
	if c.routing == nil {
		return false
	}
	for _, p := range c.routing.library.Packages {
		if p.Destination == "route:"+id {
			return true
		}
		if p.Kind == "priority" {
			for _, r := range p.Rules {
				if r.Destination == "route:"+id {
					return true
				}
			}
		}
	}
	return false
}
