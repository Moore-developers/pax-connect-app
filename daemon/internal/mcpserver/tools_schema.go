package mcpserver

import "github.com/modelcontextprotocol/go-sdk/mcp"

type toolSpec struct {
	name        string
	permission  string // "read" or "control"
	description string
	readOnly    bool
	idempotent  bool
	openWorld   bool
	cacheable   bool
	schema      map[string]any
}

var coreTools = []toolSpec{
	{
		name:        "pax_status",
		permission:  "read",
		description: "Get Pax Connect overview: proxy status, active route, exit IP, physical egress, active issues, today's traffic summary, and privacy protection settings.",
		readOnly:    true,
		idempotent:  true,
		cacheable:   true,
		schema:      objSchema(nil, nil),
	},
	{
		name:        "pax_diagnose",
		permission:  "read",
		description: "Diagnose network connectivity, routing path, DNS, and recent errors. Optionally pass target (domain/host) to inspect how a specific host is routed and whether it failed recently, or mode ('path'|'connection'|'network') for deeper active checks.",
		readOnly:    true,
		idempotent:  true,
		openWorld:   true,
		schema: objSchema(map[string]any{
			"target": map[string]any{"type": "string", "description": "Optional domain or host to inspect (e.g. api.openai.com)."},
			"mode":   map[string]any{"type": "string", "enum": []string{"path", "connection", "network"}, "description": "Diagnostic scope: path (default, fast), connection (active connection check), or network (full quick diagnostic)."},
		}, nil),
	},
	{
		name:        "pax_routes",
		permission:  "read",
		description: "List available proxy routes with latency, exit info, and groups. Pass route_id to drill into a specific route's 24h quality history and today's usage.",
		readOnly:    true,
		idempotent:  true,
		cacheable:   true,
		schema: objSchema(map[string]any{
			"route_id":       map[string]any{"type": "string", "description": "Optional route ID to fetch detailed history and usage."},
			"search":         map[string]any{"type": "string", "description": "Optional case-insensitive substring filter on route name."},
			"include_hidden": map[string]any{"type": "boolean", "description": "Include hidden routes (default false)."},
		}, nil),
	},
	{
		name:        "pax_traffic",
		permission:  "read",
		description: "Query traffic breakdown by application or domain (proxy vs direct vs unclassified). Pass row_id + read_token to drill into connection details for a row.",
		readOnly:    true,
		idempotent:  true,
		cacheable:   true,
		schema: objSchema(map[string]any{
			"dimension":  map[string]any{"type": "string", "enum": []string{"application", "domain"}, "description": "Grouping dimension (default application)."},
			"direction":  map[string]any{"type": "string", "enum": []string{"all", "proxy", "direct", "unclassified"}, "description": "Traffic direction filter (default all)."},
			"window":     map[string]any{"type": "string", "enum": []string{"today", "24h", "7d"}, "description": "Time window (default today)."},
			"search":     map[string]any{"type": "string", "description": "Optional app or domain filter."},
			"row_id":     map[string]any{"type": "string", "description": "Optional row ID from a prior pax_traffic call to inspect connection details."},
			"read_token": map[string]any{"type": "string", "description": "Optional read_token returned by pax_traffic when drilling into row_id."},
			"limit":      map[string]any{"type": "integer", "minimum": 1, "maximum": 50, "description": "Max rows to return (default 20)."},
		}, nil),
	},
	{
		name:        "pax_logs",
		permission:  "read",
		description: "Search recent Pax Connect activity/error logs (default last 1 hour). Pass record_id or event_id to inspect a single log entry.",
		readOnly:    true,
		idempotent:  true,
		schema: objSchema(map[string]any{
			"search":    map[string]any{"type": "string", "description": "Optional domain/keyword filter."},
			"level":     map[string]any{"type": "string", "enum": []string{"", "error", "warning", "info"}, "description": "Optional severity filter."},
			"quick":     map[string]any{"type": "string", "enum": []string{"all", "errors", "warnings", "system"}, "description": "Quick filter preset (default all)."},
			"route_id":  map[string]any{"type": "string", "description": "Optional route ID filter."},
			"from":      map[string]any{"type": "string", "description": "Optional RFC3339 start timestamp (default 1h ago, max 24h span)."},
			"until":     map[string]any{"type": "string", "description": "Optional RFC3339 end timestamp (default now)."},
			"record_id": map[string]any{"type": "string", "description": "Optional record_id to inspect full redacted detail."},
			"event_id":  map[string]any{"type": "string", "description": "Optional event_id to inspect full redacted detail."},
			"limit":     map[string]any{"type": "integer", "minimum": 1, "maximum": 50, "description": "Max items to return (default 25)."},
		}, nil),
	},
	{
		name:        "pax_ai_usage",
		permission:  "read",
		description: "Get AI model usage, costs, top models, and optional time-bucket trends or context/limit analysis.",
		readOnly:    true,
		idempotent:  true,
		cacheable:   true,
		schema: objSchema(map[string]any{
			"from":            map[string]any{"type": "string", "description": "Optional RFC3339 start timestamp (default start of today)."},
			"until":           map[string]any{"type": "string", "description": "Optional RFC3339 end timestamp (default now)."},
			"granularity":     map[string]any{"type": "string", "enum": []string{"hour", "day"}, "description": "Bucket granularity when include_buckets is true (default day)."},
			"include_buckets": map[string]any{"type": "boolean", "description": "Include time-series cost/token buckets (default false)."},
			"analysis":        map[string]any{"type": "string", "enum": []string{"", "context", "limits"}, "description": "Optional deep analysis: context (context-window usage) or limits (rate-limit trends)."},
		}, nil),
	},
	{
		name:        "pax_ai_sessions",
		permission:  "read",
		description: "List AI coding sessions ranked by activity/cost, or inspect individual AI requests when mode is 'logs' or session/model filters are provided.",
		readOnly:    true,
		idempotent:  true,
		cacheable:   true,
		schema: objSchema(map[string]any{
			"mode":     map[string]any{"type": "string", "enum": []string{"sessions", "logs"}, "description": "Return session summaries (default) or per-request logs."},
			"cli":      map[string]any{"type": "string", "description": "Optional CLI filter (e.g. claude, codex, antigravity)."},
			"model_id": map[string]any{"type": "string", "description": "Optional model ID filter (used in logs mode)."},
			"search":   map[string]any{"type": "string", "description": "Optional session or query filter."},
			"from":     map[string]any{"type": "string", "description": "Optional RFC3339 start timestamp (default 7d ago for sessions, 24h ago for logs)."},
			"until":    map[string]any{"type": "string", "description": "Optional RFC3339 end timestamp (default now)."},
			"limit":    map[string]any{"type": "integer", "minimum": 1, "maximum": 50, "description": "Max rows to return (default 20)."},
		}, nil),
	},
	{
		name:        "pax_proxy_set",
		permission:  "control",
		description: "Turn Pax Connect proxy protection on or off and wait briefly for the resulting status.",
		readOnly:    false,
		idempotent:  true,
		openWorld:   true,
		schema: objSchema(map[string]any{
			"enabled": map[string]any{"type": "boolean", "description": "true to enable proxy protection, false to turn it off."},
		}, []string{"enabled"}),
	},
	{
		name:        "pax_route_select",
		permission:  "control",
		description: "Switch Pax Connect to a specific route by route_id (or empty string for automatic selection) and wait for the switch result.",
		readOnly:    false,
		idempotent:  true,
		openWorld:   true,
		schema: objSchema(map[string]any{
			"route_id": map[string]any{"type": "string", "description": "Target route ID from pax_routes, or empty string for automatic selection."},
		}, []string{"route_id"}),
	},
	{
		name:        "pax_routes_test",
		permission:  "control",
		description: "Test route latency/exit quality or recheck the current active path, returning measured results directly.",
		readOnly:    false,
		idempotent:  true,
		openWorld:   true,
		schema: objSchema(map[string]any{
			"mode":      map[string]any{"type": "string", "enum": []string{"routes", "path"}, "description": "routes (default, test specified or all visible routes) or path (recheck current active path)."},
			"kind":      map[string]any{"type": "string", "enum": []string{"latency", "exit", "download"}, "description": "Measurement kind for routes mode (default latency)."},
			"route_ids": map[string]any{"type": "array", "items": map[string]any{"type": "string"}, "description": "Optional route IDs to test; omit to test up to 10 visible routes."},
		}, nil),
	},
}

func objSchema(props map[string]any, required []string) map[string]any {
	if props == nil {
		props = map[string]any{}
	}
	out := map[string]any{
		"type":                 "object",
		"properties":           props,
		"additionalProperties": false,
	}
	if len(required) > 0 {
		out["required"] = required
	}
	return out
}

func (spec toolSpec) annotations() *mcp.ToolAnnotations {
	boolPtr := func(v bool) *bool { return &v }
	return &mcp.ToolAnnotations{
		ReadOnlyHint:    spec.readOnly,
		IdempotentHint:  spec.idempotent,
		DestructiveHint: boolPtr(false),
		OpenWorldHint:   boolPtr(spec.openWorld),
	}
}
