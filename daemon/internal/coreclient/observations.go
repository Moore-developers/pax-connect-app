package coreclient

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"time"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/config"
)

// ErrStreamUnsupported indicates the core does not implement StreamObservations.
var ErrStreamUnsupported = errors.New("core_stream_unsupported")

func (s *Session) openObs(ctx context.Context) (pb.PaxCoreClient, io.Closer, error) {
	s.obsMu.Lock()
	if s.obsClient != nil && s.obsCloser != nil {
		c, cl := s.obsClient, s.obsCloser
		s.obsMu.Unlock()
		return c, cl, nil
	}
	s.obsMu.Unlock()

	client, closer, _, err := s.open(ctx)
	if err != nil {
		return nil, nil, err
	}
	s.obsMu.Lock()
	if s.obsClient != nil && s.obsCloser != nil {
		// Another goroutine raced and established a connection.
		existing, existingCloser := s.obsClient, s.obsCloser
		s.obsMu.Unlock()
		_ = closer.Close()
		return existing, existingCloser, nil
	}
	s.obsClient, s.obsCloser = client, closer
	s.obsMu.Unlock()
	return client, closer, nil
}

func (s *Session) resetObs(closer io.Closer) {
	s.obsMu.Lock()
	if s.obsCloser == closer {
		s.obsClient = nil
		s.obsCloser = nil
	}
	s.obsMu.Unlock()
	if closer != nil {
		_ = closer.Close()
	}
}

// ReadObservations uses only immutable connection identity, never lifecycle state.
func (s *Session) ReadObservations(ctx context.Context, session string, after uint64) (config.ObservationBatch, error) {
	return s.ReadObservationPage(ctx, config.ObservationRead{Session: session, After: after, Limit: 256})
}

// ReadObservationPage follows a bounded reset snapshot using a persistent authenticated connection.
func (s *Session) ReadObservationPage(ctx context.Context, q config.ObservationRead) (config.ObservationBatch, error) {
	req := &pb.ObservationRequest{
		Session:       q.Session,
		AfterSequence: q.After,
		Limit:         256,
		ResetToken:    q.ResetToken,
		Cursor:        q.Cursor,
	}
	var v *pb.ObservationBatch
	for attempt := 0; attempt < 2; attempt++ {
		client, closer, err := s.openObs(ctx)
		if err != nil {
			return config.ObservationBatch{}, err
		}
		v, err = client.ReadObservations(ctx, req)
		if err == nil {
			break
		}
		s.resetObs(closer)
		if attempt == 1 || ctx.Err() != nil {
			return config.ObservationBatch{}, ErrUnavailable
		}
	}
	return decodeObservationBatch(v)
}

// StreamObservations opens a persistent observation feed from pax-core.
// It prefers the lock-free mmap SPSC shared-memory ring when available and
// transparently falls back to gRPC server-streaming on reset, overrun, or older core.
func (s *Session) StreamObservations(ctx context.Context, q config.ObservationRead, onBatch func(config.ObservationBatch) error) error {
	if err := s.streamObservationsSHM(ctx, q, onBatch); !errors.Is(err, errSHMFallback) {
		return err
	}
	client, closer, err := s.openObs(ctx)
	if err != nil {
		return err
	}
	stream, err := client.StreamObservations(ctx, &pb.ObservationRequest{
		Session:       q.Session,
		AfterSequence: q.After,
		Limit:         256,
		ResetToken:    q.ResetToken,
		Cursor:        q.Cursor,
	})
	if err != nil {
		if status.Code(err) == codes.Unimplemented {
			return ErrStreamUnsupported
		}
		s.resetObs(closer)
		return ErrUnavailable
	}
	for {
		v, err := stream.Recv()
		if err != nil {
			if status.Code(err) == codes.Unimplemented {
				return ErrStreamUnsupported
			}
			if ctx.Err() == nil && !errors.Is(err, io.EOF) {
				s.resetObs(closer)
			}
			return ErrUnavailable
		}
		batch, err := decodeObservationBatch(v)
		if err != nil {
			return err
		}
		if err := onBatch(batch); err != nil {
			return err
		}
	}
}

func decodeObservationBatch(v *pb.ObservationBatch) (config.ObservationBatch, error) {
	if len(v.Session) > 128 {
		return config.ObservationBatch{}, errors.New("observation_invalid")
	}
	out := config.ObservationBatch{
		Session:           v.Session,
		HighWater:         v.HighWater,
		LostBefore:        v.LostBefore,
		Collecting:        v.Collecting,
		ResetRequired:     v.ResetRequired,
		ResetToken:        v.ResetToken,
		NextCursor:        v.NextCursor,
		BaselineComplete:  v.BaselineComplete,
		BaselineHighWater: v.BaselineHighWater,
	}

	// Fast path: native protobuf fields (0 JSON allocations).
	if len(v.ProtoBaseline) > 0 || len(v.ProtoRecords) > 0 {
		if len(v.ProtoBaseline) > 256 || len(v.ProtoRecords) > 256 {
			return config.ObservationBatch{}, errors.New("observation_invalid")
		}
		if len(v.ProtoBaseline) > 0 {
			out.Baseline = make([]config.FlowFact, len(v.ProtoBaseline))
			for i, pf := range v.ProtoBaseline {
				if pf == nil || pf.Key == "" {
					return config.ObservationBatch{}, errors.New("observation_invalid")
				}
				out.Baseline[i] = decodeFlowFact(pf)
			}
		}
		if len(v.ProtoRecords) > 0 {
			out.Records = make([]config.Observation, len(v.ProtoRecords))
			for i, po := range v.ProtoRecords {
				if po == nil || po.Session != v.Session || po.AtUnixNano == 0 {
					return config.ObservationBatch{}, errors.New("observation_invalid")
				}
				out.Records[i] = decodeObservation(po)
			}
		}
		return out, nil
	}

	// Legacy JSON fallback for older mocks or tests.
	if len(v.Records) > 256 || len(v.Baseline) > 256 {
		return config.ObservationBatch{}, errors.New("observation_invalid")
	}
	size := 0
	for _, raw := range v.Baseline {
		size += len(raw)
		if size > 1<<20 {
			return config.ObservationBatch{}, errors.New("observation_invalid")
		}
		var f config.FlowFact
		if json.Unmarshal(raw, &f) != nil || f.Key == "" {
			return config.ObservationBatch{}, errors.New("observation_invalid")
		}
		out.Baseline = append(out.Baseline, f)
	}
	for _, raw := range v.Records {
		size += len(raw)
		if size > 1<<20 {
			return config.ObservationBatch{}, errors.New("observation_invalid")
		}
		var e config.Observation
		if json.Unmarshal(raw, &e) != nil || e.Session != v.Session || e.At.IsZero() {
			return config.ObservationBatch{}, errors.New("observation_invalid")
		}
		out.Records = append(out.Records, e)
	}
	return out, nil
}

func decodeObservation(po *pb.ObservationProto) config.Observation {
	o := config.Observation{
		Session:  po.Session,
		Sequence: po.Sequence,
		At:       time.Unix(0, po.AtUnixNano),
		Kind:     po.Kind,
		Upload:   po.Upload,
		Download: po.Download,
		Raw:      po.Raw,
		Level:    po.Level,
		Code:     po.Code,
	}
	if po.Flow != nil {
		f := decodeFlowFact(po.Flow)
		o.Flow = &f
	}
	return o
}

func decodeFlowFact(pf *pb.FlowFactProto) config.FlowFact {
	f := config.FlowFact{
		Phase:              pf.Phase,
		Purpose:            pf.Purpose,
		IPSource:           pf.IpSource,
		ProcessStatus:      pf.ProcessStatus,
		ResponseKnown:      pf.ResponseKnown,
		ResponseMS:         pf.ResponseMs,
		StateUnknown:       pf.StateUnknown,
		Key:                pf.Key,
		ApplicationID:      pf.ApplicationId,
		Application:        pf.Application,
		Process:            pf.Process,
		Domain:             pf.Domain,
		IP:                 pf.Ip,
		Port:               uint16(pf.Port),
		Transport:          pf.Transport,
		RouteID:            pf.RouteId,
		RouteName:          pf.RouteName,
		Direction:          pf.Direction,
		Rule:               pf.Rule,
		RuleSource:         pf.RuleSource,
		EstablishmentState: pf.EstablishmentState,
		EstablishmentMS:    pf.EstablishmentMs,
		Failure:            pf.Failure,
		Evidence:           pf.Evidence,
	}
	if pf.RoutingMatchedAtUnixNano != 0 {
		f.RoutingMatchedAt = time.Unix(0, pf.RoutingMatchedAtUnixNano)
	}
	if pf.StartedAtUnixNano != 0 {
		f.StartedAt = time.Unix(0, pf.StartedAtUnixNano)
	}
	if pf.HasObservedUntil {
		var t time.Time
		if pf.ObservedUntilUnixNano != 0 {
			t = time.Unix(0, pf.ObservedUntilUnixNano)
		}
		f.ObservedUntil = &t
	}
	if pf.HasClosedAt {
		var t time.Time
		if pf.ClosedAtUnixNano != 0 {
			t = time.Unix(0, pf.ClosedAtUnixNano)
		}
		f.ClosedAt = &t
	}
	if pf.Dns != nil {
		d := &config.DNSFact{
			Upstream:  pf.Dns.Upstream,
			Outbound:  pf.Dns.Outbound,
			Pool:      pf.Dns.Pool,
			QueryType: pf.Dns.QueryType,
			Result:    pf.Dns.Result,
			Answers:   pf.Dns.Answers,
		}
		if pf.Dns.UpstreamAtUnixNano != 0 {
			d.UpstreamAt = time.Unix(0, pf.Dns.UpstreamAtUnixNano)
		}
		f.DNS = d
	}
	return f
}
