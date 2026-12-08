package shmring

import (
	"encoding/binary"
	"time"

	"pax-connect/daemon/internal/config"
)

const (
	flagHasFlow          uint8 = 1 << 0
	flagHasDNS           uint8 = 1 << 1
	flagResponseKnown    uint8 = 1 << 2
	flagStateUnknown     uint8 = 1 << 3
	flagHasObservedUntil uint8 = 1 << 4
	flagHasClosedAt      uint8 = 1 << 5
)

func putStr(b []byte, s string) []byte {
	n := len(s)
	b = append(b, byte(n), byte(n>>8))
	return append(b, s...)
}

func putU64(b []byte, v uint64) []byte { return binary.LittleEndian.AppendUint64(b, v) }
func putI64(b []byte, v int64) []byte  { return binary.LittleEndian.AppendUint64(b, uint64(v)) }
func putU32(b []byte, v uint32) []byte { return binary.LittleEndian.AppendUint32(b, v) }
func putU16(b []byte, v uint16) []byte { return binary.LittleEndian.AppendUint16(b, v) }

func timeNano(t time.Time) int64 {
	if t.IsZero() {
		return 0
	}
	return t.UnixNano()
}

func encodeObservation(b []byte, o *config.Observation) []byte {
	var flags uint8
	if o.Flow != nil {
		flags |= flagHasFlow
		if o.Flow.DNS != nil {
			flags |= flagHasDNS
		}
		if o.Flow.ResponseKnown {
			flags |= flagResponseKnown
		}
		if o.Flow.StateUnknown {
			flags |= flagStateUnknown
		}
		if o.Flow.ObservedUntil != nil {
			flags |= flagHasObservedUntil
		}
		if o.Flow.ClosedAt != nil {
			flags |= flagHasClosedAt
		}
	}
	var obsMask uint8
	if o.Session != "" {
		obsMask |= 1 << 0
	}
	if o.Kind != "" {
		obsMask |= 1 << 1
	}
	if o.Raw != "" {
		obsMask |= 1 << 2
	}
	if o.Level != "" {
		obsMask |= 1 << 3
	}
	if o.Code != "" {
		obsMask |= 1 << 4
	}
	if o.Upload != 0 {
		obsMask |= 1 << 5
	}
	if o.Download != 0 {
		obsMask |= 1 << 6
	}
	b = append(b, flags, obsMask)
	b = putU64(b, o.Sequence)
	b = putI64(b, timeNano(o.At))
	if obsMask&(1<<5) != 0 {
		b = putU64(b, o.Upload)
	}
	if obsMask&(1<<6) != 0 {
		b = putU64(b, o.Download)
	}
	if obsMask&(1<<0) != 0 {
		b = putStr(b, o.Session)
	}
	if obsMask&(1<<1) != 0 {
		b = putStr(b, o.Kind)
	}
	if obsMask&(1<<2) != 0 {
		b = putStr(b, o.Raw)
	}
	if obsMask&(1<<3) != 0 {
		b = putStr(b, o.Level)
	}
	if obsMask&(1<<4) != 0 {
		b = putStr(b, o.Code)
	}

	if o.Flow == nil {
		return b
	}
	f := o.Flow
	var fMask uint32
	if !f.RoutingMatchedAt.IsZero() {
		fMask |= 1 << 0
	}
	if !f.StartedAt.IsZero() {
		fMask |= 1 << 1
	}
	if f.ResponseMS != 0 {
		fMask |= 1 << 2
	}
	if f.EstablishmentMS != 0 {
		fMask |= 1 << 3
	}
	if f.Port != 0 {
		fMask |= 1 << 4
	}
	if f.Key != "" {
		fMask |= 1 << 5
	}
	if f.Phase != "" {
		fMask |= 1 << 6
	}
	if f.Purpose != "" {
		fMask |= 1 << 7
	}
	if f.IPSource != "" {
		fMask |= 1 << 8
	}
	if f.ProcessStatus != "" {
		fMask |= 1 << 9
	}
	if f.ApplicationID != "" {
		fMask |= 1 << 10
	}
	if f.Application != "" {
		fMask |= 1 << 11
	}
	if f.Process != "" {
		fMask |= 1 << 12
	}
	if f.Domain != "" {
		fMask |= 1 << 13
	}
	if f.IP != "" {
		fMask |= 1 << 14
	}
	if f.Transport != "" {
		fMask |= 1 << 15
	}
	if f.RouteID != "" {
		fMask |= 1 << 16
	}
	if f.RouteName != "" {
		fMask |= 1 << 17
	}
	if f.Direction != "" {
		fMask |= 1 << 18
	}
	if f.Rule != "" {
		fMask |= 1 << 19
	}
	if f.RuleSource != "" {
		fMask |= 1 << 20
	}
	if f.EstablishmentState != "" {
		fMask |= 1 << 21
	}
	if f.Failure != "" {
		fMask |= 1 << 22
	}
	if f.Evidence != "" {
		fMask |= 1 << 23
	}
	b = putU32(b, fMask)
	if fMask&(1<<0) != 0 {
		b = putI64(b, f.RoutingMatchedAt.UnixNano())
	}
	if fMask&(1<<1) != 0 {
		b = putI64(b, f.StartedAt.UnixNano())
	}
	if fMask&(1<<2) != 0 {
		b = putU64(b, f.ResponseMS)
	}
	if fMask&(1<<3) != 0 {
		b = putU64(b, f.EstablishmentMS)
	}
	if fMask&(1<<4) != 0 {
		b = putU16(b, f.Port)
	}
	if f.ObservedUntil != nil {
		b = putI64(b, timeNano(*f.ObservedUntil))
	}
	if f.ClosedAt != nil {
		b = putI64(b, timeNano(*f.ClosedAt))
	}
	if fMask&(1<<5) != 0 {
		b = putStr(b, f.Key)
	}
	if fMask&(1<<6) != 0 {
		b = putStr(b, f.Phase)
	}
	if fMask&(1<<7) != 0 {
		b = putStr(b, f.Purpose)
	}
	if fMask&(1<<8) != 0 {
		b = putStr(b, f.IPSource)
	}
	if fMask&(1<<9) != 0 {
		b = putStr(b, f.ProcessStatus)
	}
	if fMask&(1<<10) != 0 {
		b = putStr(b, f.ApplicationID)
	}
	if fMask&(1<<11) != 0 {
		b = putStr(b, f.Application)
	}
	if fMask&(1<<12) != 0 {
		b = putStr(b, f.Process)
	}
	if fMask&(1<<13) != 0 {
		b = putStr(b, f.Domain)
	}
	if fMask&(1<<14) != 0 {
		b = putStr(b, f.IP)
	}
	if fMask&(1<<15) != 0 {
		b = putStr(b, f.Transport)
	}
	if fMask&(1<<16) != 0 {
		b = putStr(b, f.RouteID)
	}
	if fMask&(1<<17) != 0 {
		b = putStr(b, f.RouteName)
	}
	if fMask&(1<<18) != 0 {
		b = putStr(b, f.Direction)
	}
	if fMask&(1<<19) != 0 {
		b = putStr(b, f.Rule)
	}
	if fMask&(1<<20) != 0 {
		b = putStr(b, f.RuleSource)
	}
	if fMask&(1<<21) != 0 {
		b = putStr(b, f.EstablishmentState)
	}
	if fMask&(1<<22) != 0 {
		b = putStr(b, f.Failure)
	}
	if fMask&(1<<23) != 0 {
		b = putStr(b, f.Evidence)
	}

	if f.DNS != nil {
		d := f.DNS
		b = putI64(b, timeNano(d.UpstreamAt))
		b = putStr(b, d.Upstream)
		b = putStr(b, d.Outbound)
		b = putStr(b, d.Pool)
		b = putStr(b, d.QueryType)
		b = putStr(b, d.Result)
		b = putU16(b, uint16(len(d.Answers)))
		for _, a := range d.Answers {
			b = putStr(b, a)
		}
	}
	return b
}

type decoder struct {
	blob string
	off  int
	err  bool
}

func (d *decoder) u8() uint8 {
	if d.off+1 > len(d.blob) {
		d.err = true
		return 0
	}
	v := d.blob[d.off]
	d.off++
	return v
}

func (d *decoder) u16() uint16 {
	if d.off+2 > len(d.blob) {
		d.err = true
		return 0
	}
	v := uint16(d.blob[d.off]) | uint16(d.blob[d.off+1])<<8
	d.off += 2
	return v
}

func (d *decoder) u32() uint32 {
	if d.off+4 > len(d.blob) {
		d.err = true
		return 0
	}
	b := d.blob[d.off : d.off+4]
	d.off += 4
	return uint32(b[0]) | uint32(b[1])<<8 | uint32(b[2])<<16 | uint32(b[3])<<24
}

func (d *decoder) u64() uint64 {
	if d.off+8 > len(d.blob) {
		d.err = true
		return 0
	}
	b := d.blob[d.off : d.off+8]
	d.off += 8
	return uint64(b[0]) | uint64(b[1])<<8 | uint64(b[2])<<16 | uint64(b[3])<<24 |
		uint64(b[4])<<32 | uint64(b[5])<<40 | uint64(b[6])<<48 | uint64(b[7])<<56
}

func (d *decoder) i64() int64 { return int64(d.u64()) }

func (d *decoder) str() string {
	n := int(d.u16())
	if d.err || d.off+n > len(d.blob) {
		d.err = true
		return ""
	}
	s := d.blob[d.off : d.off+n]
	d.off += n
	return s
}

func nanoTime(ns int64) time.Time {
	if ns == 0 {
		return time.Time{}
	}
	return time.Unix(0, ns)
}

func decodeObservationBlob(blob string, dst *config.Observation, flowDst *config.FlowFact) error {
	d := decoder{blob: blob}
	flags := d.u8()
	obsMask := d.u8()
	dst.Sequence = d.u64()
	dst.At = nanoTime(d.i64())
	if obsMask&(1<<5) != 0 {
		dst.Upload = d.u64()
	}
	if obsMask&(1<<6) != 0 {
		dst.Download = d.u64()
	}
	if obsMask&(1<<0) != 0 {
		dst.Session = d.str()
	}
	if obsMask&(1<<1) != 0 {
		dst.Kind = d.str()
	}
	if obsMask&(1<<2) != 0 {
		dst.Raw = d.str()
	}
	if obsMask&(1<<3) != 0 {
		dst.Level = d.str()
	}
	if obsMask&(1<<4) != 0 {
		dst.Code = d.str()
	}

	if flags&flagHasFlow != 0 {
		f := flowDst
		if f == nil {
			f = &config.FlowFact{}
		}
		f.ResponseKnown = flags&flagResponseKnown != 0
		f.StateUnknown = flags&flagStateUnknown != 0
		fMask := d.u32()
		if fMask&(1<<0) != 0 {
			f.RoutingMatchedAt = nanoTime(d.i64())
		}
		if fMask&(1<<1) != 0 {
			f.StartedAt = nanoTime(d.i64())
		}
		if fMask&(1<<2) != 0 {
			f.ResponseMS = d.u64()
		}
		if fMask&(1<<3) != 0 {
			f.EstablishmentMS = d.u64()
		}
		if fMask&(1<<4) != 0 {
			f.Port = d.u16()
		}
		if flags&flagHasObservedUntil != 0 {
			t := nanoTime(d.i64())
			f.ObservedUntil = &t
		}
		if flags&flagHasClosedAt != 0 {
			t := nanoTime(d.i64())
			f.ClosedAt = &t
		}
		if fMask&(1<<5) != 0 {
			f.Key = d.str()
		}
		if fMask&(1<<6) != 0 {
			f.Phase = d.str()
		}
		if fMask&(1<<7) != 0 {
			f.Purpose = d.str()
		}
		if fMask&(1<<8) != 0 {
			f.IPSource = d.str()
		}
		if fMask&(1<<9) != 0 {
			f.ProcessStatus = d.str()
		}
		if fMask&(1<<10) != 0 {
			f.ApplicationID = d.str()
		}
		if fMask&(1<<11) != 0 {
			f.Application = d.str()
		}
		if fMask&(1<<12) != 0 {
			f.Process = d.str()
		}
		if fMask&(1<<13) != 0 {
			f.Domain = d.str()
		}
		if fMask&(1<<14) != 0 {
			f.IP = d.str()
		}
		if fMask&(1<<15) != 0 {
			f.Transport = d.str()
		}
		if fMask&(1<<16) != 0 {
			f.RouteID = d.str()
		}
		if fMask&(1<<17) != 0 {
			f.RouteName = d.str()
		}
		if fMask&(1<<18) != 0 {
			f.Direction = d.str()
		}
		if fMask&(1<<19) != 0 {
			f.Rule = d.str()
		}
		if fMask&(1<<20) != 0 {
			f.RuleSource = d.str()
		}
		if fMask&(1<<21) != 0 {
			f.EstablishmentState = d.str()
		}
		if fMask&(1<<22) != 0 {
			f.Failure = d.str()
		}
		if fMask&(1<<23) != 0 {
			f.Evidence = d.str()
		}

		if flags&flagHasDNS != 0 {
			dns := &config.DNSFact{}
			dns.UpstreamAt = nanoTime(d.i64())
			dns.Upstream = d.str()
			dns.Outbound = d.str()
			dns.Pool = d.str()
			dns.QueryType = d.str()
			dns.Result = d.str()
			nAns := int(d.u16())
			if nAns > 0 {
				dns.Answers = make([]string, nAns)
				for i := 0; i < nAns; i++ {
					dns.Answers[i] = d.str()
				}
			}
			f.DNS = dns
		}
		dst.Flow = f
	}
	if d.err || d.off != len(d.blob) {
		return ErrCorruptEncoding
	}
	return nil
}
