package stats

import (
	"encoding/binary"
	"encoding/json"
	"errors"
	"math"
	"math/bits"
)

const (
	logHistogram32Bins    = 32
	logHistogram32Version = 0x01
)

// logHistogram32Bounds defines 32 monotonic upper bounds (in milliseconds) aligned
// with the legacy 1.25^k boundary lattice so legacy JSON histograms remap without
// boundary drift. Bin 0 is 0 ms; bin 31 is unbounded and clamped to maximum.
var logHistogram32Bounds = [logHistogram32Bins]uint64{
	0, 1, 2, 4, 8, 12, 16, 24,
	36, 45, 56, 70, 87, 109, 136, 170,
	212, 265, 331, 414, 517, 646, 808, 1010,
	1263, 1578, 1973, 2466, 3082, 4815, 9404, math.MaxUint64,
}

// LogHistogram32 is a fixed-size, zero-allocation logarithmic latency histogram.
type LogHistogram32 struct {
	Bins [logHistogram32Bins]uint64
}

// LogHistogram32Bin returns the bin index [0, 31] for a latency in milliseconds.
func LogHistogram32Bin(ms uint64) int {
	if ms == 0 {
		return 0
	}
	lo, hi := 1, logHistogram32Bins-1
	for lo < hi {
		mid := int(uint(lo+hi) >> 1)
		if logHistogram32Bounds[mid] < ms {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// Add records a single latency sample in milliseconds.
func (h *LogHistogram32) Add(ms uint64) {
	h.Bins[LogHistogram32Bin(ms)]++
}

// AddCount records count samples into the bin corresponding to ms.
func (h *LogHistogram32) AddCount(ms, count uint64) {
	if count == 0 {
		return
	}
	h.Bins[LogHistogram32Bin(ms)] += count
}

// Merge adds all bin counts from other into h.
func (h *LogHistogram32) Merge(other LogHistogram32) {
	for i := range h.Bins {
		h.Bins[i] += other.Bins[i]
	}
}

// Count returns the total number of recorded samples.
func (h LogHistogram32) Count() uint64 {
	var total uint64
	for _, c := range h.Bins {
		total += c
	}
	return total
}

// IsEmpty reports whether the histogram has zero samples.
func (h LogHistogram32) IsEmpty() bool {
	for _, c := range h.Bins {
		if c != 0 {
			return false
		}
	}
	return true
}

// Quantile returns the percentile (1..100) latency upper bound in milliseconds,
// clamped to maximum. Returns 0 when the histogram is empty.
func (h LogHistogram32) Quantile(percentile, maximum uint64) uint64 {
	n := h.Count()
	if n == 0 {
		return 0
	}
	rank := (n*percentile + 99) / 100
	var seen uint64
	for i, c := range h.Bins {
		seen += c
		if seen >= rank {
			bound := logHistogram32Bounds[i]
			if bound > maximum {
				return maximum
			}
			return bound
		}
	}
	return maximum
}

// EncodeBinary serializes h into a compact binary format:
// [version:1][bitmask:4 LE][uvarint counts for set bits in ascending order].
// Returns nil for an empty histogram.
func (h LogHistogram32) EncodeBinary() []byte {
	var mask uint32
	for i, c := range h.Bins {
		if c != 0 {
			mask |= uint32(1) << uint(i)
		}
	}
	if mask == 0 {
		return nil
	}
	active := bits.OnesCount32(mask)
	buf := make([]byte, 5, 5+active*2)
	buf[0] = logHistogram32Version
	binary.LittleEndian.PutUint32(buf[1:5], mask)
	for m := mask; m != 0; m &= m - 1 {
		idx := bits.TrailingZeros32(m)
		buf = binary.AppendUvarint(buf, h.Bins[idx])
	}
	return buf
}

// DecodeLogHistogram32 decodes either the compact binary format or a legacy JSON
// map[int]uint64 histogram (65-bin 1.25^i bounds) into a LogHistogram32.
func DecodeLogHistogram32(raw []byte) (LogHistogram32, error) {
	var h LogHistogram32
	if len(raw) == 0 {
		return h, nil
	}
	switch raw[0] {
	case logHistogram32Version:
		if len(raw) < 5 {
			return h, errors.New("stats: truncated binary histogram")
		}
		mask := binary.LittleEndian.Uint32(raw[1:5])
		pos := 5
		for m := mask; m != 0; m &= m - 1 {
			idx := bits.TrailingZeros32(m)
			val, n := binary.Uvarint(raw[pos:])
			if n <= 0 {
				return h, errors.New("stats: invalid binary histogram varint")
			}
			pos += n
			h.Bins[idx] = val
		}
		return h, nil
	case '{':
		var legacy map[int]uint64
		if err := json.Unmarshal(raw, &legacy); err != nil {
			return h, err
		}
		for bin, count := range legacy {
			if count == 0 {
				continue
			}
			h.AddCount(legacyLatencyBound(bin), count)
		}
		return h, nil
	default:
		return h, errors.New("stats: unknown histogram encoding")
	}
}

// UnmarshalJSON decodes a legacy JSON map[int]uint64 histogram into h.
func (h *LogHistogram32) UnmarshalJSON(data []byte) error {
	if len(data) == 0 || string(data) == "null" {
		*h = LogHistogram32{}
		return nil
	}
	decoded, err := DecodeLogHistogram32(data)
	if err != nil {
		return err
	}
	*h = decoded
	return nil
}

func legacyLatencyBound(bin int) uint64 {
	if bin <= 0 {
		return 0
	}
	return uint64(math.Ceil(math.Pow(1.25, float64(bin-1))))
}
