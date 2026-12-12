package controller

import (
	"context"
	"errors"

	paxv1 "pax-connect/daemon/gen/proto/paxv1"
)

// DeleteRoutes deletes or hides multiple routes in one atomic catalog transaction
// (1 fsync, 1 snapshot broadcast), automatically skipping the active route or any
// route referenced by routing rules or surviving chain routes.
func (c *Controller) DeleteRoutes(ctx context.Context, req *paxv1.DeleteRoutesRequest) (*paxv1.OperationAck, error) {
	return c.mutationRequest(ctx, "route.delete_batch", req, req.ClientId, req.RequestId, func() (*paxv1.OperationAck, error) {
		return c.admitNamedRoute(ctx, "route.delete_batch", "批量删除线路", func(ctx context.Context) error {
			if len(req.RouteIds) == 0 {
				return errors.New("route_not_found")
			}
			if req.ExpectedCatalogRevision != 0 && c.routes.catalog.Revision != req.ExpectedCatalogRevision {
				return errors.New("catalog_stale")
			}
			c.mu.Lock()
			active := c.current.GetCurrentRoute().GetId()
			c.mu.Unlock()
			next := c.routes.catalog.Clone()
			deleted, skipped, reason := next.DeleteBatch(req.RouteIds, active, c.routingReferences)
			if len(deleted) == 0 {
				if skipped > 0 && reason != "" {
					return errors.New(reason)
				}
				return errors.New("route_not_found")
			}
			for _, id := range deleted {
				delete(c.routes.testResults, id)
			}
			return c.saveCatalog(ctx, next)
		})
	})
}
