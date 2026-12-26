package aihelper

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"syscall"
	"time"

	"google.golang.org/protobuf/proto"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/aiprofile"
	"pax-connect/daemon/internal/aiusage"
	"pax-connect/daemon/internal/storage"
)

func resolveAIUsageDataDir(explicit string) (string, error) {
	if explicit != "" {
		return filepath.Abs(explicit)
	}
	if env := os.Getenv("PAX_DATA_DIR"); env != "" {
		return filepath.Abs(env)
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return "", err
	}
	return filepath.Join(home, "Library", "Application Support", "Pax Connect"), nil
}

// acquireAIUsageWriteLock serializes concurrent short-lived writers (e.g. ingest + reprice)
// against ai_usage.db via an advisory flock file in dataDir.
func acquireAIUsageWriteLock(ctx context.Context, directory string) (func(), error) {
	if err := storage.PreparePrivateDirectory(directory, uint32(os.Geteuid())); err != nil {
		return nil, err
	}
	lockPath := filepath.Join(directory, ".pax-ai-helper.lock")
	f, err := os.OpenFile(lockPath, os.O_CREATE|os.O_RDWR, 0o600)
	if err != nil {
		return nil, err
	}
	for {
		err = syscall.Flock(int(f.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
		if err == nil {
			return func() {
				_ = syscall.Flock(int(f.Fd()), syscall.LOCK_UN)
				_ = f.Close()
			}, nil
		}
		if !errors.Is(err, syscall.EWOULDBLOCK) && !errors.Is(err, syscall.EINTR) {
			_ = f.Close()
			return nil, err
		}
		select {
		case <-ctx.Done():
			_ = f.Close()
			return nil, aiusage.ErrBusy
		case <-time.After(25 * time.Millisecond):
		}
	}
}

func openShortLivedAIProfiles(directory, home string) (*aiprofile.Manager, error) {
	if err := storage.PreparePrivateDirectory(directory, uint32(os.Geteuid())); err != nil {
		return nil, err
	}
	root := filepath.Join(directory, "AIProfiles")
	if err := storage.PreparePrivateDirectory(root, uint32(os.Geteuid())); err != nil {
		return nil, err
	}
	dirs := map[aiprofile.CLI]string{}
	for variable, cli := range map[string]aiprofile.CLI{
		"CODEX_HOME":        aiprofile.Codex,
		"CLAUDE_CONFIG_DIR": aiprofile.Claude,
		"DSH_HOME":          aiprofile.DSH,
	} {
		if p := os.Getenv(variable); p != "" {
			if !filepath.IsAbs(p) {
				return nil, aiprofile.Unsafe
			}
			dirs[cli] = filepath.Clean(p)
		}
	}
	return aiprofile.New(aiprofile.Options{
		UsageOnlyDSH: true,
		ModelClient:  aiModelHTTPClient(),
		Directory:    root,
		Home:         home,
		Owner:        uint32(os.Geteuid()),
		Directories:  dirs,
		DSHVersion:   "read_only",
	})
}

func openShortLivedAIUsage(ctx context.Context, directory string, needProfiles bool) (*aiusage.Store, *aiprofile.Manager, error) {
	home, err := os.UserHomeDir()
	if err != nil {
		return nil, nil, err
	}
	roots := map[string]string{}
	for env, cli := range map[string]string{
		"CLAUDE_CONFIG_DIR": "claude",
		"CODEX_HOME":        "codex",
		"DSH_HOME":          "dsh",
	} {
		if v := os.Getenv(env); v != "" {
			roots[cli] = v
		}
	}
	var profiles *aiprofile.Manager
	var timeline func(context.Context) (aiusage.Resolver, error)
	if needProfiles {
		profiles, err = openShortLivedAIProfiles(directory, home)
		if err != nil {
			return nil, nil, err
		}
		timeline = func(ctx context.Context) (aiusage.Resolver, error) {
			t, e := profiles.Timeline(ctx)
			if e != nil {
				return nil, e
			}
			return func(cli string, at time.Time) aiusage.Attribution {
				a := t.Resolve(aiprofile.CLI(cli), at)
				return aiusage.Attribution{
					ProfileID:     a.ProfileID,
					ProfileName:   a.ProfileName,
					Multiplier:    a.Multiplier,
					Models:        a.Models,
					ServiceSource: a.ServiceSource,
					Since:         a.Since,
				}
			}, nil
		}
	}
	store, err := aiusage.Open(ctx, aiusage.Options{
		Directory: directory,
		Home:      home,
		Owner:     uint32(os.Geteuid()),
		Roots:     roots,
		Timeline:  timeline,
	})
	if err != nil {
		if profiles != nil {
			_ = profiles.Close()
		}
		return nil, nil, err
	}
	return store, profiles, nil
}

func aiUsageErrorCode(err error) string {
	switch {
	case errors.Is(err, aiusage.ErrRange):
		return "ai_usage_range_invalid"
	case errors.Is(err, aiusage.ErrBusy):
		return "ai_usage_busy"
	default:
		return "ai_usage_unavailable"
	}
}

func runIngestAIUsage(ctx context.Context, dataDir string) int {
	dir, err := resolveAIUsageDataDir(dataDir)
	if err != nil {
		fmt.Fprintln(os.Stderr, "ai_usage_unavailable")
		return 1
	}
	unlock, err := acquireAIUsageWriteLock(ctx, dir)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiUsageErrorCode(err))
		return 1
	}
	defer unlock()

	store, profiles, err := openShortLivedAIUsage(ctx, dir, true)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiUsageErrorCode(err))
		return 1
	}
	defer func() {
		_ = store.Close(context.Background())
		if profiles != nil {
			_ = profiles.Close()
		}
	}()
	if store.RebuildRequired() {
		fmt.Fprintln(os.Stderr, aiusage.ErrRebuildCode)
		return 2
	}
	before := store.State()
	if err = store.Scan(ctx); err != nil {
		fmt.Fprintln(os.Stderr, aiUsageErrorCode(err))
		return 1
	}
	refreshed, _ := store.RefreshLimitsCaches(ctx, store.DrainDirtySessions())
	after := store.State()
	if refreshed || after.Revision != before.Revision || after.CatalogRevision != before.CatalogRevision {
		store.CheckpointPassive(ctx)
	}
	return 0
}

func runQueryAIAnalysis(ctx context.Context, dataDir string, stdin io.Reader, stdout io.Writer) int {
	raw, err := io.ReadAll(io.LimitReader(stdin, 1<<20))
	if err != nil {
		fmt.Fprintln(os.Stderr, "ai_usage_range_invalid")
		return 1
	}
	q := &pb.AIUsageAnalysisQuery{}
	if err = proto.Unmarshal(raw, q); err != nil {
		fmt.Fprintln(os.Stderr, "ai_usage_range_invalid")
		return 1
	}
	if (q.ComparisonFromMs == nil) != (q.ComparisonToMs == nil) || (!q.LimitsOnly && q.ComparisonFromMs != nil) {
		fmt.Fprintln(os.Stderr, "ai_usage_range_invalid")
		return 1
	}
	dir, err := resolveAIUsageDataDir(dataDir)
	if err != nil {
		fmt.Fprintln(os.Stderr, "ai_usage_unavailable")
		return 1
	}
	store, _, err := openShortLivedAIUsage(ctx, dir, false)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiUsageErrorCode(err))
		return 1
	}
	defer func() { _ = store.Close(context.Background()) }()

	keys := make([]aiusage.SessionKey, len(q.Sessions))
	for i, k := range q.Sessions {
		keys[i] = aiusage.SessionKey{CLI: k.Cli, Session: k.SessionId}
	}
	var comparison []aiusage.LimitComparisonRange
	if q.ComparisonFromMs != nil {
		comparison = append(comparison, aiusage.LimitComparisonRange{
			From: *q.ComparisonFromMs,
			To:   *q.ComparisonToMs,
		})
	}
	var out []byte
	if q.LimitsOnly {
		out, err = store.AnalyzeLimitsEncoded(ctx, q.FromMs, q.ToMs, keys, comparison...)
		if err != nil {
			fmt.Fprintln(os.Stderr, aiUsageErrorCode(err))
			return 1
		}
	} else {
		a, err := store.Analyze(ctx, q.FromMs, q.ToMs, keys)
		if err != nil {
			fmt.Fprintln(os.Stderr, aiUsageErrorCode(err))
			return 1
		}
		out, err = proto.Marshal(aiusage.EncodeAnalysis(a))
		if err != nil {
			fmt.Fprintln(os.Stderr, "ai_usage_unavailable")
			return 1
		}
	}
	if _, err = stdout.Write(out); err != nil {
		return 1
	}
	return 0
}

func runRepriceAIUsage(ctx context.Context, dataDir string, stdin io.Reader, stdout io.Writer) int {
	raw, err := io.ReadAll(io.LimitReader(stdin, 1<<20))
	if err != nil {
		fmt.Fprintln(os.Stderr, "ai_usage_range_invalid")
		return 1
	}
	r := &pb.RepriceAIUsageRequest{}
	if err = proto.Unmarshal(raw, r); err != nil {
		fmt.Fprintln(os.Stderr, "ai_usage_range_invalid")
		return 1
	}
	if r.ProfileId == "" || (r.ModelId != nil && *r.ModelId == "") {
		fmt.Fprintln(os.Stderr, "ai_usage_range_invalid")
		return 1
	}
	dir, err := resolveAIUsageDataDir(dataDir)
	if err != nil {
		fmt.Fprintln(os.Stderr, "ai_usage_unavailable")
		return 1
	}
	unlock, err := acquireAIUsageWriteLock(ctx, dir)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiUsageErrorCode(err))
		return 1
	}
	defer unlock()

	store, profiles, err := openShortLivedAIUsage(ctx, dir, true)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiUsageErrorCode(err))
		return 1
	}
	defer func() {
		_ = store.Close(context.Background())
		if profiles != nil {
			_ = profiles.Close()
		}
	}()

	m, models, found, err := profiles.Pricing(ctx, r.ProfileId)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiUsageErrorCode(err))
		return 1
	}
	if !found {
		fmt.Fprintln(os.Stderr, "ai_profile_not_found")
		return 1
	}
	q := aiusage.RepriceQuery{
		ProfileID:  r.ProfileId,
		FromDay:    r.FromDay,
		ToDay:      r.ToDay,
		All:        r.All,
		DryRun:     r.DryRun,
		Multiplier: m,
		Models:     models,
	}
	if r.ModelId != nil {
		q.Model = *r.ModelId
	}
	res, err := store.Reprice(ctx, q)
	if err != nil {
		fmt.Fprintln(os.Stderr, aiUsageErrorCode(err))
		return 1
	}
	out, err := proto.Marshal(&pb.RepriceAIUsageResult{
		Requests:           res.Requests,
		AggregatedRequests: res.Aggregated,
		OldCostMicro:       res.OldCost,
		NewCostMicro:       res.NewCost,
		DryRun:             r.DryRun,
		OverrideId:         res.OverrideID,
		State:              aiusage.EncodeState(store.State()),
	})
	if err != nil {
		fmt.Fprintln(os.Stderr, "ai_usage_unavailable")
		return 1
	}
	if _, err = stdout.Write(out); err != nil {
		return 1
	}
	return 0
}

func runAntigravityModels(stdout io.Writer) int {
	out, err := proto.Marshal(aiusage.EncodeAntigravityModels(time.Now()))
	if err != nil {
		fmt.Fprintln(os.Stderr, "ai_usage_unavailable")
		return 1
	}
	if _, err = stdout.Write(out); err != nil {
		return 1
	}
	return 0
}
