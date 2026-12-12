package controller

import (
	"context"
	"os/exec"
	"strconv"
	"strings"
	"time"
)

const defaultPaxMixedPort = 17890

// identifyPortOwner queries who is currently listening on the given local TCP port
// (bounded to 300ms). Returns the process/app display name, or "" if unavailable.
func identifyPortOwner(ctx context.Context, port int) string {
	if port <= 0 || port > 65535 {
		return ""
	}
	probeCtx, cancel := context.WithTimeout(ctx, 300*time.Millisecond)
	defer cancel()
	out, err := exec.CommandContext(probeCtx, "/usr/sbin/lsof", "-nP", "-iTCP:"+strconv.Itoa(port), "-sTCP:LISTEN", "-F", "c").Output()
	if err != nil {
		return ""
	}
	return parseLsofCommandName(string(out))
}

func parseLsofCommandName(raw string) string {
	for _, line := range strings.Split(raw, "\n") {
		if strings.HasPrefix(line, "c") && len(line) > 1 {
			name := strings.TrimSpace(line[1:])
			// lsof encodes spaces as \x20 in -F output.
			name = strings.ReplaceAll(name, `\x20`, " ")
			if name != "" {
				return name
			}
		}
	}
	return ""
}

// enrichConflictParams attaches human-readable port/owner context to
// core_profile_start_failed errors when concrete conflict attribution is available.
func (c *Controller) enrichConflictParams(ctx context.Context, code string, params []string) []string {
	if code != "core_profile_start_failed" || len(params) == 0 {
		return params
	}
	switch params[0] {
	case "address_in_use":
		if owner := identifyPortOwner(ctx, defaultPaxMixedPort); owner != "" {
			return []string{"address_in_use", strconv.Itoa(defaultPaxMixedPort), owner}
		}
	case "route_conflict":
		c.mu.Lock()
		ext := c.current.ExternalTun
		c.mu.Unlock()
		if ext != nil && ext.GetInterface() != "" {
			if identifier, ok := c.coreSession.(interface {
				IdentifyTUNOwner(context.Context, string) (string, string, error)
			}); ok {
				idCtx, cancel := context.WithTimeout(ctx, 500*time.Millisecond)
				owner, kind, err := identifier.IdentifyTUNOwner(idCtx, ext.GetInterface())
				cancel()
				if err == nil && owner != "" {
					return []string{"route_conflict", owner, kind}
				}
			}
		}
	}
	return params
}
