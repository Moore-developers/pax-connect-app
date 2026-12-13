package aiusage

import "time"

const limitsCacheIdleTTL = 60 * time.Second

// touchLocked records access time and arms a 60s idle eviction timer so the
// snapshot and its SQLite reader connection are freed when AI Usage is not open.
func (c *limitsCache) touchLocked() {
	c.lastAccess = time.Now()
	if c.closed {
		return
	}
	if c.idleTimer == nil {
		c.idleTimer = time.AfterFunc(limitsCacheIdleTTL, c.evictIfIdle)
	} else {
		c.idleTimer.Reset(limitsCacheIdleTTL)
	}
}

func (c *limitsCache) evictIfIdle() {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.closed || c.snap == nil {
		return
	}
	if time.Since(c.lastAccess) < limitsCacheIdleTTL {
		if c.idleTimer != nil {
			c.idleTimer.Reset(limitsCacheIdleTTL - time.Since(c.lastAccess))
		}
		return
	}
	c.snap = nil
	c.dirtyFull = true
	c.minDirtyAt = 0
	if c.probe != nil {
		_ = c.probe.Close()
		c.probe = nil
	}
}
