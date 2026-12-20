package aiusage

import (
	"strings"
)

// Presets live beside prices.go. Changes require user approval (limits spec §3).
func modelLimit(model string) *ModelLimit {
	v := &ModelLimit{Model: model}
	canonical := canonicalAntigravityModel(model)
	var base, readBase float64
	switch canonical {
	case "gpt-6.1-sol":
		v.Limit, v.Warn, v.FlatLimit, v.FlatWarn, base, readBase = 272000, 250000, 350000, 300000, .023, .010
	case "gpt-6.2-sol":
		v.Limit, v.Warn, v.FlatLimit, v.FlatWarn, readBase = 272000, 250000, 350000, 300000, .010
	case "gpt-6.1-terra":
		v.Limit, v.Warn, v.FlatLimit, v.FlatWarn, base, readBase = 272000, 250000, 350000, 300000, .009, .005
	case "gpt-6.2-astra":
		v.Limit, v.Warn, readBase = 272000, 250000, .040
	case "gpt-6-astra":
		v.Limit, v.Warn, base, readBase = 272000, 250000, .137, .100
	case "claude-opus-5-5":
		v.Limit, v.Warn, base, readBase = 200000, 150000, .069, .020
	case "claude-fable-5-2":
		v.Limit, v.Warn, base, readBase = 200000, 150000, .12, .020
	case "claude-sonnet-5-5":
		v.Limit, v.Warn, base, readBase = 250000, 200000, .025, .010
	case "claude-sonnet-5":
		v.Limit, v.Warn, readBase = 250000, 200000, .020
	case "claude-haiku-5-5":
		v.Limit, v.Warn, base, readBase = 100000, 80000, .0011, .001
	case "deepseek-flash":
		v.Limit, v.Warn, readBase = 300000, 250000, .0003
	case "gemini-4-neon":
		v.Limit, v.Warn, base, readBase = 350000, 300000, .034625, .015
	case "gemini-4-hydrogen", "gemini-4-helium":
		v.Limit, v.Warn, readBase = 350000, 300000, .0075
	case "gemini-4-carbon", "gemini-4-argon":
		v.Limit, v.Warn, readBase = 350000, 300000, .020
	default:
		if strings.HasPrefix(canonical, "gpt-") {
			v.Limit, v.Warn = 272000, 250000
		} else if strings.HasPrefix(canonical, "claude-") {
			v.Limit, v.Warn = 200000, 150000
		} else if strings.HasPrefix(canonical, "deepseek") {
			v.Limit, v.Warn = 300000, 250000
		} else if strings.HasPrefix(canonical, "gemini-4-") {
			v.Limit, v.Warn = 350000, 300000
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
	if readBase > 0 {
		v.ReadBaseline = &readBase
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
