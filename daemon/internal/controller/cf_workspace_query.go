package controller

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"sort"
	"time"

	"google.golang.org/grpc/codes"
	"google.golang.org/grpc/status"
	"google.golang.org/protobuf/types/known/timestamppb"
	pb "pax-connect/daemon/gen/proto/paxv1"
	cf "pax-connect/daemon/internal/cfoptimizer"
	"pax-connect/daemon/internal/config"
	"pax-connect/daemon/internal/network"
)

func cfSample(v cf.Sample) *pb.CFSample {
	out := &pb.CFSample{Value: v.Value, ErrorCode: v.Error, SuccessfulRounds: uint32(v.Rounds)}
	if !v.At.IsZero() {
		out.MeasuredAt = timestamppb.New(v.At)
	}
	if !v.Attempt.IsZero() {
		out.AttemptedAt = timestamppb.New(v.Attempt)
	}
	return out
}
func cfProofPrefix(p config.RouteConfig) (map[string]any, config.TLSPolicyView, []byte, bool) {
	var document map[string]any
	if json.Unmarshal(p.Document, &document) != nil {
		return nil, config.TLSPolicyView{}, nil, false
	}
	delete(document, "bind_interface")
	var extra []byte
	if p.Front != nil {
		front := *p.Front
		var frontDoc map[string]any
		if json.Unmarshal(front.Document, &frontDoc) != nil {
			return nil, config.TLSPolicyView{}, nil, false
		}
		delete(frontDoc, "bind_interface")
		front.Document, _ = json.Marshal(frontDoc)
		extra, _ = json.Marshal(struct {
			Document json.RawMessage
			Policy   config.TLSPolicyView
		}{front.Document, front.TLSResolved})
	}
	return document, p.TLSResolved, extra, true
}

func cfProofKeyWithTemplate(p config.RouteConfig, baseDoc map[string]any, resolved config.TLSPolicyView, extra []byte, ip, network string) string {
	document := make(map[string]any, len(baseDoc)+1)
	for k, v := range baseDoc {
		document[k] = v
	}
	document["server"] = ip
	effective := p
	effective.Server = ip
	effective.Document, _ = json.Marshal(document)
	policy := config.SourceTLSPolicy(effective)
	if resolved.IdentityToken == config.TLSIdentity(effective) {
		policy = resolved
	}
	raw, _ := json.Marshal(struct {
		Document map[string]any
		Policy   config.TLSPolicyView
		Network  string
	}{document, policy, network})
	if len(extra) > 0 {
		raw = append(raw, extra...)
	}
	digest := sha256.Sum256(raw)
	return hex.EncodeToString(digest[:])
}

func cfProofKey(p config.RouteConfig, ip, network string) string {
	doc, resolved, extra, ok := cfProofPrefix(p)
	if !ok {
		return ""
	}
	return cfProofKeyWithTemplate(p, doc, resolved, extra, ip, network)
}
func (c *Controller) cfQueryProfile(ctx context.Context, r *pb.CFWorkspaceRequest) (config.RouteConfig, error) {
	var profile config.RouteConfig
	var failure error
	if r.RouteId == "" {
		return profile, nil
	}
	err := c.query(ctx, func(ctx context.Context) {
		record, ok := c.routes.catalog.Find(r.RouteId)
		if !ok || record.Revision != r.ExpectedRevision {
			failure = errors.New("route_stale")
			return
		}
		raw := []byte(r.DocumentJson)
		if len(raw) == 0 {
			raw = config.DocumentForRoute(record.Config)
		}
		if r.ExpectedConfigRevision != 0 {
			resolved, e := c.resolvedRecord(ctx, record)
			if e != nil || connectionVersion(resolved, resolved.Config.TLSResolved) != r.ExpectedConfigRevision {
				failure = errors.New("route_stale")
				return
			}
		}
		profile, failure = config.RouteFromDocument(raw, record.Config.ID, record.Config.Name)
		if failure != nil {
			return
		}
		profile.TLSResolved = config.SourceTLSPolicy(profile)
		if c.tls != nil {
			v, e := c.tls.Resolve(ctx, record.Config)
			if e != nil {
				failure = e
				return
			}
			if v.IdentityToken == config.TLSIdentity(profile) {
				profile.TLSResolved = v
			}
		}
	})
	if err != nil {
		return profile, err
	}
	return profile, failure
}
func (c *Controller) QueryCFWorkspace(ctx context.Context, r *pb.CFWorkspaceRequest) (*pb.CFWorkspace, error) {
	if c.cf == nil || c.physical == nil {
		return nil, status.Error(codes.Unimplemented, "cf_unavailable")
	}
	p, physicalErr := c.physical.sample(ctx)
	if physicalErr != nil {
		p = network.Physical{}
	}
	profile, err := c.cfQueryProfile(ctx, r)
	if err != nil {
		return nil, status.Error(codes.FailedPrecondition, "route_stale")
	}
	c.cf.mu.Lock()
	defer c.cf.mu.Unlock()
	w := c.cf.workspace
	if w == nil {
		return nil, status.Error(codes.Unimplemented, "cf_workspace_unavailable")
	}
	selected := r.Network
	if selected == "" {
		selected = p.Epoch
	}
	out := &pb.CFWorkspace{Network: selected, CurrentNetwork: p.Epoch, OperationId: w.operation, Phase: w.phase, Completed: uint32(w.completed), Total: uint32(w.total)}
	if physicalErr != nil {
		out.Error = &pb.ProductError{Code: "physical_network_unavailable"}
	}
	if w.failure != "" {
		out.Error = &pb.ProductError{Code: w.failure}
	}
	records := w.document.Records
	if w.document.ScanNetwork != "" {
		out.Network = w.document.ScanNetwork
	}
	if w.scan != nil {
		records = w.scan.records
		out.Network = w.scan.network
	}
	// Persistent candidate pool: when no explicit network filter is passed,
	// return all saved CF IPs across networks (preferring current network's
	// sample per IP) so network changes never wipe the discovered list.
	explicitFilter := r.Network != ""
	type chosenRecord struct {
		rec    cf.Record
		valNet string
	}
	var chosen []chosenRecord
	if explicitFilter {
		for _, v := range records {
			if v.Network == r.Network {
				chosen = append(chosen, chosenRecord{rec: v, valNet: v.Network})
			}
		}
	} else {
		byIP := make(map[string]chosenRecord, len(records))
		for _, v := range records {
			prev, exists := byIP[v.IP]
			if !exists {
				byIP[v.IP] = chosenRecord{rec: v, valNet: v.Network}
				continue
			}
			// Prefer current physical network record as base, while preserving
			// prior-network TCP / Download / Location / Validation stages that
			// have not yet been re-measured on the new network.
			prevCurrent := p.Epoch != "" && prev.rec.Network == p.Epoch
			curCurrent := p.Epoch != "" && v.Network == p.Epoch
			primary, primaryValNet := prev.rec, prev.valNet
			secondary, secondaryValNet := v, v.Network
			if (curCurrent && !prevCurrent) || (curCurrent == prevCurrent && v.CheckedAt.After(prev.rec.CheckedAt)) {
				primary, primaryValNet = v, v.Network
				secondary, secondaryValNet = prev.rec, prev.valNet
			}
			if primary.TCP.Attempt.IsZero() && !secondary.TCP.Attempt.IsZero() {
				primary.TCP = secondary.TCP
				primary.Reachable = secondary.Reachable
			}
			if primary.Download.Attempt.IsZero() && !secondary.Download.Attempt.IsZero() {
				primary.Download = secondary.Download
			}
			if primary.Location.At.IsZero() && !secondary.Location.At.IsZero() {
				primary.Location = secondary.Location
			}
			if primary.Validation.Attempt.IsZero() && !secondary.Validation.Attempt.IsZero() {
				primary.Validation = secondary.Validation
				primary.ValidationKey = secondary.ValidationKey
				primaryValNet = secondaryValNet
			}
			byIP[v.IP] = chosenRecord{rec: primary, valNet: primaryValNet}
		}
		chosen = make([]chosenRecord, 0, len(byIP))
		for _, v := range byIP {
			chosen = append(chosen, v)
		}
	}
	var baseDoc map[string]any
	var baseResolved config.TLSPolicyView
	var baseExtra []byte
	var hasProofTemplate bool
	if r.RouteId != "" {
		cp := profile
		w.activeRoute = &cp
		baseDoc, baseResolved, baseExtra, hasProofTemplate = cfProofPrefix(profile)
	}
	for _, entry := range chosen {
		v := entry.rec
		key := ""
		if v.ValidationKey != "" && hasProofTemplate {
			key = cfProofKeyWithTemplate(profile, baseDoc, baseResolved, baseExtra, v.IP, entry.valNet)
		}
		location := v.Location
		var geo *pb.CFIPLocation
		if !location.At.IsZero() {
			geo = &pb.CFIPLocation{CountryCode: location.CountryCode, Country: location.Country, Region: location.Region, City: location.City, Source: location.Source, At: timestamppb.New(location.At), ErrorCode: location.Error}
		}
		proof := w.proofs[key]
		fresh := entry.valNet == p.Epoch && p.Epoch != "" && key != "" && key == v.ValidationKey && v.Validation.Error == "" && !proof.IsZero() && time.Since(proof) < 5*time.Minute
		out.Records = append(out.Records, &pb.CFRecord{Ip: v.IP, Location: geo, Prefix: v.Prefix, Network: v.Network, Tcp: cfSample(v.TCP), Download: cfSample(v.Download), Validation: cfSample(v.Validation), Reachable: v.Reachable, ProofCurrent: fresh, Issue: v.Issue, ValidationMatches: key != "" && key == v.ValidationKey})
		if !v.CheckedAt.IsZero() && (out.OldestCheck == nil || v.CheckedAt.Before(out.OldestCheck.AsTime())) {
			out.OldestCheck = timestamppb.New(v.CheckedAt)
		}
	}
	out.RecordCount = uint32(len(out.Records))
	sort.Slice(out.Records, func(i, j int) bool { return out.Records[i].Ip < out.Records[j].Ip })
	return out, nil
}
