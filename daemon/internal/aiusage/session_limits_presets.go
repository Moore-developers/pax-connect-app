package aiusage

import (
	"strings"
)

// Presets live beside prices.go. Changes require user approval (limits spec §3).
func modelLimit(model string) *ModelLimit {
	v := &ModelLimit{Model: model}
	var base float64
	switch model {
	case "gpt-6.1-sol":
		v.Limit, v.Warn, v.FlatLimit, v.FlatWarn, base = 272000, 250000, 350000, 300000, .023
	case "gpt-6.1-terra":
		v.Limit, v.Warn, v.FlatLimit, v.FlatWarn, base = 272000, 250000, 350000, 300000, .009
	case "gpt-6-astra":
		v.Limit, v.Warn, base = 200000, 150000, .137
	case "claude-opus-5-5":
		v.Limit, v.Warn, base = 200000, 150000, .069
	case "claude-fable-5-2":
		v.Limit, v.Warn, base = 200000, 150000, .12
	case "claude-sonnet-5-5":
		v.Limit, v.Warn, base = 250000, 200000, .025
	case "claude-haiku-5-5":
		v.Limit, v.Warn, base = 100000, 80000, .0011
	case "deepseek-flash":
		v.Limit, v.Warn = 300000, 250000
	case "gemini-4-neon":
		v.Limit, v.Warn, base = 350000, 300000, .034625
	default:
		if strings.HasPrefix(model, "gpt-") {
			v.Limit, v.Warn = 272000, 250000
		} else if strings.HasPrefix(model, "claude-") {
			v.Limit, v.Warn = 200000, 150000
		} else if strings.HasPrefix(model, "deepseek") {
			v.Limit, v.Warn = 300000, 250000
		} else {
			return nil
		}
	}
	if v.FlatLimit == 0 {
		v.FlatLimit, v.FlatWarn = v.Limit, v.Warn
	}
	if base > 0 {
		v.Baseline = &base
	}
	return v
}
func limitBand(input int64, line *ModelLimit) int32 {
	if line == nil || input <= line.Warn {
		return 0
	}
	if input <= line.Limit {
		return 1
	}
	return 2
}

func limitBaselineKey(model string, at int64) string {
	if !strings.HasPrefix(model, "deepseek") {
		return model
	}
	if deepseekTariff(at).input == .3 {
		return model + "\x1fpeak"
	}
	return model + "\x1foff-peak"
}
