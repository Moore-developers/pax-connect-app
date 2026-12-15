package controller

import (
	"context"
	"errors"
	"strconv"

	paxv1 "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/config"
)

func (c *Controller) SelectRoute(ctx context.Context, req *paxv1.SelectRouteRequest) (*paxv1.OperationAck, error) {
	admit := func() (*paxv1.OperationAck, error) { return c.selectRoute(ctx, req) }
	if req.Context != nil {
		return c.contextRequest(ctx, "route.select", req, req.Context, admit)
	}
	return c.appRequest(ctx, "route.select", req, "", admit)
}

func (c *Controller) selectRoute(ctx context.Context, req *paxv1.SelectRouteRequest) (*paxv1.OperationAck, error) {
	c.autoFailoverUserSelected(req.RouteId)
	var op *routeOperation
	op = &routeOperation{
		label:           "切换线路",
		switchesRuntime: true,
		targetRouteID:   req.RouteId,
		apply: func(ctx context.Context) error {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			c.mu.Lock()
			running := c.current.Status != paxv1.ProtectionStatus_PROTECTION_STATUS_OFF
			c.mu.Unlock()
			record, ok := c.routes.catalog.Find(req.RouteId)
			if !ok {
				return errors.New("route_not_found")
			}
			if record.Revision != req.ExpectedRouteRevision {
				return &productError{code: "route_stale", params: []string{strconv.FormatUint(record.Revision, 10)}}
			}
			if running {
				return c.selectCoreRouteWithID(ctx, op.id, record)
			}
			next := c.routes.catalog.Clone()
			if err := next.Select(req.RouteId); err != nil {
				return err
			}
			return c.saveSelectedCatalogFast(ctx, next)
		},
	}
	return c.admitRouteOperation(ctx, op)
}

// saveSelectedCatalogFast persists a selection-only catalog mutation without
// rebuilding all NodeProfile protos or re-resolving TLS policies when the
// published route slice length already matches the catalog.
func (c *Controller) saveSelectedCatalogFast(ctx context.Context, next config.Catalog) error {
	if c.routes.loadError != nil {
		return c.routes.loadError
	}
	if err := c.routes.store.Save(ctx, next); err != nil {
		return err
	}
	c.routes.catalog = next
	c.mu.Lock()
	fastEligible := len(c.current.Routes) == len(next.Routes)
	if fastEligible {
		changed := c.current.SelectedRouteId != next.SelectedID || c.current.CatalogRevision != next.Revision
		c.current.SelectedRouteId = next.SelectedID
		c.current.CatalogRevision = next.Revision
		if c.current.Status == paxv1.ProtectionStatus_PROTECTION_STATUS_OFF && c.current.SelectedRouteId != "" && c.current.GetDegradedReason().GetCode() == "profile_invalid" {
			c.current.DegradedReason = nil
			changed = true
		}
		if changed {
			c.commitLocked()
		}
		c.mu.Unlock()
		return nil
	}
	c.mu.Unlock()
	c.publishCatalog(ctx)
	return nil
}
