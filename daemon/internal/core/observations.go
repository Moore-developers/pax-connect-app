package core

import (
	"context"
	"time"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	pb "pax-connect/daemon/gen/proto/corev1"
	"pax-connect/daemon/internal/config"
)

const (
	obsStreamCoalesce  = 4 * time.Millisecond
	obsStreamHeartbeat = 500 * time.Millisecond
)

type observationRuntime interface {
	ReadObservationPage(context.Context, config.ObservationRead) config.ObservationBatch
}

type observationNotifier interface {
	ObservationNotify() <-chan struct{}
}

func (s *server) ReadObservations(ctx context.Context, q *pb.ObservationRequest) (*pb.ObservationBatch, error) {
	runtime, ok := s.runtime.(observationRuntime)
	if !ok {
		return nil, status.Error(codes.Unimplemented, "observations_unavailable")
	}
	b := runtime.ReadObservationPage(ctx, config.ObservationRead{
		Session:    q.Session,
		After:      q.AfterSequence,
		Limit:      int(q.Limit),
		ResetToken: q.ResetToken,
		Cursor:     q.Cursor,
	})
	return encodeObservationBatch(b), nil
}

func (s *server) StreamObservations(q *pb.ObservationRequest, stream pb.PaxCore_StreamObservationsServer) error {
	runtime, ok := s.runtime.(observationRuntime)
	if !ok {
		return status.Error(codes.Unimplemented, "observations_unavailable")
	}
	var notify <-chan struct{}
	if n, ok := s.runtime.(observationNotifier); ok {
		notify = n.ObservationNotify()
	}
	ctx := stream.Context()
	req := config.ObservationRead{
		Session:    q.Session,
		After:      q.AfterSequence,
		Limit:      int(q.Limit),
		ResetToken: q.ResetToken,
		Cursor:     q.Cursor,
	}
	if req.Limit <= 0 || req.Limit > 256 {
		req.Limit = 256
	}
	heartbeat := time.NewTimer(obsStreamHeartbeat)
	defer heartbeat.Stop()

	for {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		b := runtime.ReadObservationPage(ctx, req)
		hasData := len(b.Records) > 0 || len(b.Baseline) > 0 || b.ResetRequired || b.ResetToken != ""
		if hasData {
			if err := stream.Send(encodeObservationBatch(b)); err != nil {
				return err
			}
			// Advance cursor for the next push in this stream.
			if b.Session != "" && b.Session != req.Session {
				req.Session = b.Session
				req.After = 0
			}
			if b.ResetToken != "" {
				if !b.BaselineComplete {
					req.ResetToken = b.ResetToken
					req.Cursor = b.NextCursor
					continue
				}
				req.ResetToken = ""
				req.Cursor = ""
				if b.ResetRequired || req.After < b.BaselineHighWater {
					req.After = max(req.After, b.BaselineHighWater)
				}
			}
			if n := len(b.Records); n > 0 {
				req.After = b.Records[n-1].Sequence
			}
			if b.NextCursor != "" || len(b.Records) >= req.Limit || req.After < b.HighWater {
				continue
			}
		} else {
			// Send an empty heartbeat batch so the consumer keeps coverage span alive.
			if err := stream.Send(encodeObservationBatch(b)); err != nil {
				return err
			}
		}

		if !heartbeat.Stop() {
			select {
			case <-heartbeat.C:
			default:
			}
		}
		heartbeat.Reset(obsStreamHeartbeat)

		if notify == nil {
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-heartbeat.C:
			}
			continue
		}
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-heartbeat.C:
		case <-notify:
			// Brief coalesce window to micro-batch bursty events into one gRPC frame.
			coalesce := time.NewTimer(obsStreamCoalesce)
			select {
			case <-ctx.Done():
				coalesce.Stop()
				return ctx.Err()
			case <-coalesce.C:
			}
		}
	}
}

func encodeObservationBatch(b config.ObservationBatch) *pb.ObservationBatch {
	out := &pb.ObservationBatch{
		Session:           b.Session,
		HighWater:         b.HighWater,
		LostBefore:        b.LostBefore,
		Collecting:        b.Collecting,
		ResetRequired:     b.ResetRequired,
		ResetToken:        b.ResetToken,
		NextCursor:        b.NextCursor,
		BaselineComplete:  b.BaselineComplete,
		BaselineHighWater: b.BaselineHighWater,
	}
	if len(b.Baseline) > 0 {
		out.ProtoBaseline = make([]*pb.FlowFactProto, len(b.Baseline))
		for i := range b.Baseline {
			out.ProtoBaseline[i] = encodeFlowFact(&b.Baseline[i])
		}
	}
	if len(b.Records) > 0 {
		out.ProtoRecords = make([]*pb.ObservationProto, len(b.Records))
		for i := range b.Records {
			out.ProtoRecords[i] = encodeObservation(&b.Records[i])
		}
	}
	return out
}

func encodeObservation(o *config.Observation) *pb.ObservationProto {
	p := &pb.ObservationProto{
		Session:  o.Session,
		Sequence: o.Sequence,
		Kind:     o.Kind,
		Upload:   o.Upload,
		Download: o.Download,
		Raw:      o.Raw,
		Level:    o.Level,
		Code:     o.Code,
	}
	if !o.At.IsZero() {
		p.AtUnixNano = o.At.UnixNano()
	}
	if o.Flow != nil {
		p.Flow = encodeFlowFact(o.Flow)
	}
	return p
}

func encodeFlowFact(f *config.FlowFact) *pb.FlowFactProto {
	p := &pb.FlowFactProto{
		Phase:              f.Phase,
		Purpose:            f.Purpose,
		IpSource:           f.IPSource,
		ProcessStatus:      f.ProcessStatus,
		ResponseKnown:      f.ResponseKnown,
		ResponseMs:         f.ResponseMS,
		StateUnknown:       f.StateUnknown,
		Key:                f.Key,
		ApplicationId:      f.ApplicationID,
		Application:        f.Application,
		Process:            f.Process,
		Domain:             f.Domain,
		Ip:                 f.IP,
		Port:               uint32(f.Port),
		Transport:          f.Transport,
		RouteId:            f.RouteID,
		RouteName:          f.RouteName,
		Direction:          f.Direction,
		Rule:               f.Rule,
		RuleSource:         f.RuleSource,
		EstablishmentState: f.EstablishmentState,
		EstablishmentMs:    f.EstablishmentMS,
		Failure:            f.Failure,
		Evidence:           f.Evidence,
	}
	if !f.RoutingMatchedAt.IsZero() {
		p.RoutingMatchedAtUnixNano = f.RoutingMatchedAt.UnixNano()
	}
	if !f.StartedAt.IsZero() {
		p.StartedAtUnixNano = f.StartedAt.UnixNano()
	}
	if f.ObservedUntil != nil {
		p.HasObservedUntil = true
		if !f.ObservedUntil.IsZero() {
			p.ObservedUntilUnixNano = f.ObservedUntil.UnixNano()
		}
	}
	if f.ClosedAt != nil {
		p.HasClosedAt = true
		if !f.ClosedAt.IsZero() {
			p.ClosedAtUnixNano = f.ClosedAt.UnixNano()
		}
	}
	if f.DNS != nil {
		d := &pb.DNSFactProto{
			Upstream:  f.DNS.Upstream,
			Outbound:  f.DNS.Outbound,
			Pool:      f.DNS.Pool,
			QueryType: f.DNS.QueryType,
			Result:    f.DNS.Result,
			Answers:   f.DNS.Answers,
		}
		if !f.DNS.UpstreamAt.IsZero() {
			d.UpstreamAtUnixNano = f.DNS.UpstreamAt.UnixNano()
		}
		p.Dns = d
	}
	return p
}
