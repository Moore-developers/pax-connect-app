package mcpserver

import (
	"strings"
)

// redactAITitles prevents prompt-derived titles from leaking raw user prompts.
func redactAITitles(value any, catalog bool) {
	switch v := value.(type) {
	case map[string]any:
		if catalog {
			source, _ := v["titleSource"].(string)
			if strings.Contains(source, "prompt") || strings.Contains(source, "message") {
				key, _ := v["key"].(map[string]any)
				v["title"] = shortSessionID(stringArg(key, "sessionId", ""))
				v["title_redacted"] = true
			}
		} else if id := stringArg(v, "sessionId", ""); id != "" {
			for _, field := range []string{"sessionTitle", "title"} {
				if _, ok := v[field]; ok {
					v[field] = shortSessionID(id)
				}
			}
		}
		for _, child := range v {
			redactAITitles(child, catalog)
		}
	case []any:
		for _, child := range v {
			redactAITitles(child, catalog)
		}
	}
}

func shortSessionID(id string) string {
	runes := []rune(id)
	if len(runes) > 12 {
		return string(runes[:12])
	}
	return id
}
