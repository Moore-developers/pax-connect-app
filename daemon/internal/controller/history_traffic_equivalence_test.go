package controller

import (
	"time"

	"pax-connect/daemon/internal/config"
)

func trafficFlow(key string, mutate func(*config.FlowFact)) *config.FlowFact {
	f := &config.FlowFact{Key: key, StartedAt: trafficEpoch, Direction: "proxy", RouteID: "route-a", RouteName: "Route A",
		Transport: "tcp", Rule: "domain=example.com", RuleSource: "user"}
	mutate(f)
	return f
}

func withClosed(f *config.FlowFact, at time.Time) *config.FlowFact {
	c := *f
	c.ClosedAt = &at
	return &c
}

func withFact(f *config.FlowFact, mutate func(*config.FlowFact)) *config.FlowFact {
	c := *f
	mutate(&c)
	return &c
}
