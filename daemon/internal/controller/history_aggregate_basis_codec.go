package controller

import (
	"encoding/binary"
	"encoding/json"
	"errors"
	"math"
	"time"

	"pax-connect/daemon/internal/stats"
)

const ruleBasisBinaryVersion = 0x02

// encodeRuleBases serializes aggregateBasis entries into a compact binary format
// prefixed with ruleBasisBinaryVersion (0x02), eliminating JSON overhead on writes.
func encodeRuleBases(bases map[string]aggregateBasis) []byte {
	if len(bases) == 0 {
		return nil
	}
	buf := make([]byte, 0, 1+len(bases)*64)
	buf = append(buf, ruleBasisBinaryVersion)
	buf = binary.AppendUvarint(buf, uint64(len(bases)))
	for k, b := range bases {
		buf = appendBinString(buf, k)
		buf = appendBinString(buf, b.Rule)
		buf = appendBinString(buf, b.Source)
		buf = appendBinString(buf, b.RouteName)
		buf = binary.AppendUvarint(buf, b.Connections)
		buf = binary.AppendUvarint(buf, b.Observations)
		var flags byte
		if b.MatchTracked {
			flags |= 1 << 0
		}
		if b.Contribution != nil {
			flags |= 1 << 1
		}
		if b.LatestMatch != nil {
			flags |= 1 << 2
		}
		if !b.MatchUnknownUntil.IsZero() {
			flags |= 1 << 3
		}
		buf = append(buf, flags)
		if b.Contribution != nil {
			c := b.Contribution
			buf = binary.AppendUvarint(buf, c.Upload)
			buf = binary.AppendUvarint(buf, c.Download)
			buf = binary.AppendUvarint(buf, c.Connections)
			buf = binary.AppendUvarint(buf, c.Failed)
			buf = binary.AppendUvarint(buf, c.Latest)
			buf = binary.AppendUvarint(buf, c.Maximum)
			buf = binary.AppendVarint(buf, unixNanoOrZero(c.LatestAt))
			hist := c.Latency.EncodeBinary()
			buf = appendBinBytes(buf, hist)
		}
		if b.LatestMatch != nil {
			m := b.LatestMatch
			buf = binary.AppendVarint(buf, unixNanoOrZero(m.At))
			buf = appendBinString(buf, m.Rule)
			buf = appendBinString(buf, m.Source)
			buf = appendBinString(buf, m.ApplicationID)
			buf = appendBinString(buf, m.Application)
			buf = appendBinString(buf, m.Identity)
			buf = appendBinString(buf, m.Direction)
			buf = appendBinString(buf, m.RouteName)
		}
		if !b.MatchUnknownUntil.IsZero() {
			buf = binary.AppendVarint(buf, b.MatchUnknownUntil.UTC().UnixNano())
		}
	}
	return buf
}

// decodeRuleBases decodes either the compact binary format (0x02) or legacy JSON.
func decodeRuleBases(raw []byte) (map[string]aggregateBasis, error) {
	if len(raw) == 0 {
		return nil, nil
	}
	if raw[0] == '{' {
		return decodeRuleBasesLegacyJSON(raw)
	}
	if raw[0] != ruleBasisBinaryVersion {
		return nil, errors.New("controller: unknown rule_basis encoding")
	}
	pos := 1
	count, n := binary.Uvarint(raw[pos:])
	if n <= 0 || count > 1<<16 {
		return nil, errors.New("controller: invalid rule_basis count")
	}
	pos += n
	out := make(map[string]aggregateBasis, count)
	for i := uint64(0); i < count; i++ {
		var key string
		var b aggregateBasis
		var err error
		if key, pos, err = readBinString(raw, pos); err != nil {
			return nil, err
		}
		if b.Rule, pos, err = readBinString(raw, pos); err != nil {
			return nil, err
		}
		if b.Source, pos, err = readBinString(raw, pos); err != nil {
			return nil, err
		}
		if b.RouteName, pos, err = readBinString(raw, pos); err != nil {
			return nil, err
		}
		if b.Connections, pos, err = readUvarint(raw, pos); err != nil {
			return nil, err
		}
		if b.Observations, pos, err = readUvarint(raw, pos); err != nil {
			return nil, err
		}
		if pos >= len(raw) {
			return nil, errors.New("controller: truncated rule_basis flags")
		}
		flags := raw[pos]
		pos++
		b.MatchTracked = flags&(1<<0) != 0
		if flags&(1<<1) != 0 {
			c := &ruleContribution{}
			if c.Upload, pos, err = readUvarint(raw, pos); err != nil {
				return nil, err
			}
			if c.Download, pos, err = readUvarint(raw, pos); err != nil {
				return nil, err
			}
			if c.Connections, pos, err = readUvarint(raw, pos); err != nil {
				return nil, err
			}
			if c.Failed, pos, err = readUvarint(raw, pos); err != nil {
				return nil, err
			}
			if c.Latest, pos, err = readUvarint(raw, pos); err != nil {
				return nil, err
			}
			if c.Maximum, pos, err = readUvarint(raw, pos); err != nil {
				return nil, err
			}
			var ns int64
			if ns, pos, err = readVarint(raw, pos); err != nil {
				return nil, err
			}
			if ns != 0 {
				c.LatestAt = time.Unix(0, ns).UTC()
			}
			var histRaw []byte
			if histRaw, pos, err = readBinBytes(raw, pos); err != nil {
				return nil, err
			}
			if len(histRaw) > 0 {
				if c.Latency, err = stats.DecodeLogHistogram32(histRaw); err != nil {
					return nil, err
				}
			}
			b.Contribution = c
		}
		if flags&(1<<2) != 0 {
			m := &trafficRoutingMatch{}
			var ns int64
			if ns, pos, err = readVarint(raw, pos); err != nil {
				return nil, err
			}
			if ns != 0 {
				m.At = time.Unix(0, ns).UTC()
			}
			if m.Rule, pos, err = readBinString(raw, pos); err != nil {
				return nil, err
			}
			if m.Source, pos, err = readBinString(raw, pos); err != nil {
				return nil, err
			}
			if m.ApplicationID, pos, err = readBinString(raw, pos); err != nil {
				return nil, err
			}
			if m.Application, pos, err = readBinString(raw, pos); err != nil {
				return nil, err
			}
			if m.Identity, pos, err = readBinString(raw, pos); err != nil {
				return nil, err
			}
			if m.Direction, pos, err = readBinString(raw, pos); err != nil {
				return nil, err
			}
			if m.RouteName, pos, err = readBinString(raw, pos); err != nil {
				return nil, err
			}
			b.LatestMatch = m
		}
		if flags&(1<<3) != 0 {
			var ns int64
			if ns, pos, err = readVarint(raw, pos); err != nil {
				return nil, err
			}
			if ns != 0 {
				b.MatchUnknownUntil = time.Unix(0, ns).UTC()
			}
		}
		out[key] = b
	}
	return out, nil
}

type legacyRuleContributionJSON struct {
	Upload, Download, Connections, Failed uint64
	Latency                               map[int]uint64 `json:",omitempty"`
	Latest, Maximum                       uint64
	LatestAt                              time.Time
}

type legacyAggregateBasisJSON struct {
	Rule, Source, RouteName string
	Connections             uint64
	Observations            uint64
	Contribution            *legacyRuleContributionJSON `json:",omitempty"`
	MatchTracked            bool                        `json:",omitempty"`
	LatestMatch             *trafficRoutingMatch        `json:",omitempty"`
	MatchUnknownUntil       time.Time                   `json:",omitempty"`
}

func decodeRuleBasesLegacyJSON(raw []byte) (map[string]aggregateBasis, error) {
	var legacy map[string]legacyAggregateBasisJSON
	if err := json.Unmarshal(raw, &legacy); err != nil {
		return nil, err
	}
	out := make(map[string]aggregateBasis, len(legacy))
	for k, lb := range legacy {
		b := aggregateBasis{
			Rule:              lb.Rule,
			Source:            lb.Source,
			RouteName:         lb.RouteName,
			Connections:       lb.Connections,
			Observations:      lb.Observations,
			MatchTracked:      lb.MatchTracked,
			LatestMatch:       lb.LatestMatch,
			MatchUnknownUntil: lb.MatchUnknownUntil,
		}
		if lb.Contribution != nil {
			lc := lb.Contribution
			var h stats.LogHistogram32
			for bin, count := range lc.Latency {
				if count == 0 {
					continue
				}
				var bound uint64
				if bin > 0 {
					bound = uint64(math.Ceil(math.Pow(1.25, float64(bin-1))))
				}
				h.AddCount(bound, count)
			}
			b.Contribution = &ruleContribution{
				Upload:      lc.Upload,
				Download:    lc.Download,
				Connections: lc.Connections,
				Failed:      lc.Failed,
				Latency:     h,
				Latest:      lc.Latest,
				Maximum:     lc.Maximum,
				LatestAt:    lc.LatestAt,
			}
		}
		out[k] = b
	}
	return out, nil
}

func unixNanoOrZero(t time.Time) int64 {
	if t.IsZero() {
		return 0
	}
	return t.UTC().UnixNano()
}

func appendBinString(buf []byte, s string) []byte {
	buf = binary.AppendUvarint(buf, uint64(len(s)))
	return append(buf, s...)
}

func appendBinBytes(buf, b []byte) []byte {
	buf = binary.AppendUvarint(buf, uint64(len(b)))
	return append(buf, b...)
}

func readUvarint(raw []byte, pos int) (uint64, int, error) {
	v, n := binary.Uvarint(raw[pos:])
	if n <= 0 {
		return 0, pos, errors.New("controller: invalid binary uvarint")
	}
	return v, pos + n, nil
}

func readVarint(raw []byte, pos int) (int64, int, error) {
	v, n := binary.Varint(raw[pos:])
	if n <= 0 {
		return 0, pos, errors.New("controller: invalid binary varint")
	}
	return v, pos + n, nil
}

func readBinString(raw []byte, pos int) (string, int, error) {
	l, next, err := readUvarint(raw, pos)
	if err != nil || int(l) > len(raw)-next {
		return "", pos, errors.New("controller: truncated binary string")
	}
	return string(raw[next : next+int(l)]), next + int(l), nil
}

func readBinBytes(raw []byte, pos int) ([]byte, int, error) {
	l, next, err := readUvarint(raw, pos)
	if err != nil || int(l) > len(raw)-next {
		return nil, pos, errors.New("controller: truncated binary bytes")
	}
	return raw[next : next+int(l)], next + int(l), nil
}
