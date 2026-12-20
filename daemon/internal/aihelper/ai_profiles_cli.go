package aihelper

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"

	"google.golang.org/protobuf/proto"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/aiprofile"
)

func aiProfileErrorCode(err error) string {
	if err == nil {
		return ""
	}
	if errors.Is(err, context.Canceled) {
		return "ai_request_cancelled"
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return "ai_request_timeout"
	}
	var failure aiprofile.Failure
	if errors.As(err, &failure) {
		return string(failure)
	}
	return "ai_store_invalid"
}

func encodeAIWorkspace(w aiprofile.Workspace) *pb.AIProfilesWorkspace {
	out := &pb.AIProfilesWorkspace{}
	for _, p := range w.Profiles {
		summary := &pb.AIProfileSummary{
			Id:                 p.ID,
			Revision:           p.Revision,
			ConnectionRevision: p.ConnectionRevision,
			Name:               p.Name,
			BaseUrl:            p.BaseURL,
			Multiplier:         p.Multiplier,
			ModelIds:           p.ModelIDs,
			HasKey:             p.HasKey,
			Kind:               p.Kind,
			NativeCli:          string(p.NativeCLI),
			ModelsState:        p.ModelsState,
			ModelsEndpoint:     p.ModelsEndpoint,
			ModelsChecked:      p.ModelsChecked,
			ModelsError:        p.ModelsError,
			ModelMultipliers:   p.ModelMultipliers,
		}
		for _, v := range p.Catalog {
			summary.Catalog = append(summary.Catalog, &pb.AIProviderModel{
				Id:            v.ID,
				Owner:         v.Owner,
				DisplayName:   v.Name,
				ContextWindow: v.ContextWindow,
			})
		}
		out.Profiles = append(out.Profiles, summary)
	}
	for _, b := range w.Bindings {
		out.Bindings = append(out.Bindings, &pb.AIClientBinding{
			Cli:              string(b.CLI),
			ProfileId:        b.ProfileID,
			State:            b.State,
			Reason:           b.Reason,
			InspectionId:     b.InspectionID,
			TemplateRevision: b.TemplateRevision,
			Endpoint:         b.Endpoint,
			TargetPath:       b.TargetPath,
			RequiresModel:    b.RequiresModel,
			ServiceSource:    b.ServiceSource,
			ValidationState:  b.ValidationState,
			ValidationDetail: b.ValidationDetail,
			ExternalDiff:     b.ExternalDiff,
		})
	}
	return out
}

func openProfilesForCLI(ctx context.Context, dataDir string, _ bool) (*aiprofile.Manager, func(), error) {
	dir, err := resolveAIUsageDataDir(dataDir)
	if err != nil {
		return nil, nil, err
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return nil, nil, err
	}
	// Always serialize via the advisory helper lock before calling aiprofile.New, because
	// aiprofile.Manager acquires a non-blocking exclusive flock on AIProfiles/.lock.
	// Blocking briefly here prevents concurrent --profiles-query and --ingest-ai-usage
	// calls from tripping spurious ai_profile_conflict errors.
	unlock, err := acquireAIUsageWriteLock(ctx, dir)
	if err != nil {
		return nil, nil, err
	}
	mgr, err := openShortLivedAIProfiles(dir, home)
	if err != nil {
		unlock()
		return nil, nil, err
	}
	cleanup := func() {
		_ = mgr.Close()
		unlock()
	}
	return mgr, cleanup, nil
}

func writeProtoStdout(stdout io.Writer, msg proto.Message) int {
	raw, err := proto.Marshal(msg)
	if err != nil {
		fmt.Fprintln(os.Stderr, "ai_store_invalid")
		return 1
	}
	if _, err = stdout.Write(raw); err != nil {
		return 1
	}
	return 0
}

func readProtoStdin(stdin io.Reader, dst proto.Message) error {
	raw, err := io.ReadAll(io.LimitReader(stdin, 2<<20))
	if err != nil {
		return aiprofile.Invalid
	}
	if len(raw) == 0 {
		return nil
	}
	if err = proto.Unmarshal(raw, dst); err != nil {
		return aiprofile.Invalid
	}
	return nil
}

func runProfilesQuery(ctx context.Context, dataDir string, stdout io.Writer) int {
	mgr, cleanup, err := openProfilesForCLI(ctx, dataDir, false)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	defer cleanup()
	w, err := mgr.Query(ctx)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	return writeProtoStdout(stdout, encodeAIWorkspace(w))
}

func runProfilesHistory(ctx context.Context, dataDir string, stdin io.Reader, stdout io.Writer) int {
	req := &pb.AIProfileHistoryQuery{}
	if err := readProtoStdin(stdin, req); err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	mgr, cleanup, err := openProfilesForCLI(ctx, dataDir, false)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	defer cleanup()
	before := aiprofile.HistoryCursor{At: req.Before.GetAtNs(), RowID: req.Before.GetRowId()}
	events, next, err := mgr.ListClientHistory(ctx, aiprofile.CLI(req.Cli), before)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	out := &pb.AIProfileHistoryPage{}
	for _, ev := range events {
		out.Events = append(out.Events, &pb.AIProfileHistoryEvent{
			AtMs:          ev.At / 1e6,
			Kind:          ev.Kind,
			ProfileId:     ev.ProfileID,
			ProfileName:   ev.ProfileName,
			ServiceSource: ev.ServiceSource,
		})
	}
	if next.RowID != 0 {
		out.Next = &pb.AIProfileHistoryCursor{AtNs: next.At, RowId: next.RowID}
	}
	return writeProtoStdout(stdout, out)
}

func runProfilesMutate(ctx context.Context, dataDir string, stdin io.Reader, stdout io.Writer) int {
	req := &pb.AIProfileMutation{}
	if err := readProtoStdin(stdin, req); err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	m := aiprofile.Mutation{OperationID: req.OperationId}
	switch a := req.Action.(type) {
	case *pb.AIProfileMutation_Save:
		if a.Save.Profile == nil {
			fmt.Fprintln(os.Stderr, string(aiprofile.Invalid))
			return 1
		}
		p := a.Save.Profile
		m.Action = "save"
		m.Profile = aiprofile.Profile{
			ID:               p.Id,
			Name:             p.Name,
			BaseURL:          p.BaseUrl,
			Multiplier:       p.Multiplier,
			ModelIDs:         p.ModelIds,
			ModelMultipliers: p.ModelMultipliers,
			Kind:             p.Kind,
			NativeCLI:        aiprofile.CLI(p.NativeCli),
		}
		m.ExpectedRevision = a.Save.ExpectedRevision
		if a.Save.ReplaceKey {
			if a.Save.ApiKey == "" {
				fmt.Fprintln(os.Stderr, string(aiprofile.Invalid))
				return 1
			}
			m.Key = a.Save.ApiKey
		}
	case *pb.AIProfileMutation_Delete:
		m.Action = "delete"
		m.Profile.ID = a.Delete.ProfileId
		m.ExpectedRevision = a.Delete.ExpectedRevision
	case *pb.AIProfileMutation_ImportProfile:
		m.Action = "import"
		m.CLI = aiprofile.CLI(a.ImportProfile.Cli)
		m.InspectionID = a.ImportProfile.InspectionId
		m.Profile = aiprofile.Profile{
			ID:         a.ImportProfile.Id,
			Name:       a.ImportProfile.Name,
			Multiplier: a.ImportProfile.Multiplier,
		}
	case *pb.AIProfileMutation_InitializeTemplate:
		m.Action = "initialize_template"
		m.CLI = aiprofile.CLI(a.InitializeTemplate.Cli)
		m.InspectionID = a.InitializeTemplate.InspectionId
	default:
		fmt.Fprintln(os.Stderr, string(aiprofile.Invalid))
		return 1
	}

	mgr, cleanup, err := openProfilesForCLI(ctx, dataDir, true)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	defer cleanup()
	w, err := mgr.Mutate(ctx, m)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	return writeProtoStdout(stdout, encodeAIWorkspace(w))
}

func runProfilesRefreshModels(ctx context.Context, dataDir string, stdin io.Reader, stdout io.Writer) int {
	req := &pb.AIProfileModelsRequest{}
	if err := readProtoStdin(stdin, req); err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	mgr, cleanup, err := openProfilesForCLI(ctx, dataDir, true)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	defer cleanup()
	w, err := mgr.RefreshModels(ctx, req.ProfileId)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	return writeProtoStdout(stdout, encodeAIWorkspace(w))
}

func runProfilesValidate(ctx context.Context, dataDir string, stdin io.Reader, stdout io.Writer) int {
	req := &pb.AIProfileValidateRequest{}
	if err := readProtoStdin(stdin, req); err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	mgr, cleanup, err := openProfilesForCLI(ctx, dataDir, false)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	defer cleanup()
	res, err := mgr.Validate(ctx, aiprofile.CLI(req.Cli), req.ProfileId)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	return writeProtoStdout(stdout, &pb.AIProfileValidateResult{
		State:     res.State,
		Reason:    res.Reason,
		Detail:    res.Detail,
		LatencyMs: res.LatencyMS,
	})
}

func toProfilePlanRequest(r *pb.AIProfilePlanRequest) aiprofile.PlanRequest {
	return aiprofile.PlanRequest{
		CLI:              aiprofile.CLI(r.Cli),
		ProfileID:        r.ProfileId,
		Revision:         r.Revision,
		TemplateRevision: r.TemplateRevision,
		InspectionID:     r.InspectionId,
		Restore:          r.Restore,
		ClearLocal:       r.ClearLocal,
		WipeDirectory:    r.WipeDirectory,
		BackupDirectory:  r.BackupDirectory,
		Initialize:       r.Initialize,
		ModelID:          r.ModelId,
	}
}

func runProfilesPlan(ctx context.Context, dataDir string, stdin io.Reader, stdout io.Writer) int {
	req := &pb.AIProfilePlanRequest{}
	if err := readProtoStdin(stdin, req); err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	mgr, cleanup, err := openProfilesForCLI(ctx, dataDir, false)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	defer cleanup()
	p, err := mgr.Plan(ctx, toProfilePlanRequest(req))
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	return writeProtoStdout(stdout, &pb.AIProfilePlan{
		Id:          p.ID,
		Cli:         string(p.CLI),
		ProfileId:   p.ProfileID,
		BaseUrl:     p.BaseURL,
		ExpiresUnix: p.ExpiresAt.Unix(),
		Initializes: p.Initializes,
		TargetPath:  p.TargetPath,
		BackupPath:  p.BackupPath,
	})
}

// runProfilesApply executes Plan + Apply atomically inside one short-lived process
// using the caller's original AIProfilePlanRequest (which contains zero secrets and
// carries the deterministic InspectionID so external file edits still reject safely).
func runProfilesApply(ctx context.Context, dataDir string, stdin io.Reader, stdout io.Writer) int {
	req := &pb.AIProfilePlanRequest{}
	if err := readProtoStdin(stdin, req); err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	mgr, cleanup, err := openProfilesForCLI(ctx, dataDir, true)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	defer cleanup()
	plan, err := mgr.Plan(ctx, toProfilePlanRequest(req))
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	w, err := mgr.Apply(ctx, aiprofile.ApplyRequest{PlanID: plan.ID, OperationID: plan.ID})
	if err != nil {
		fmt.Fprintln(os.Stderr, aiProfileErrorCode(err))
		return 1
	}
	return writeProtoStdout(stdout, encodeAIWorkspace(w))
}
