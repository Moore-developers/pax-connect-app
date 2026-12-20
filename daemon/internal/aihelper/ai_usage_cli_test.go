package aihelper

import (
	"bytes"
	"context"
	"errors"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"google.golang.org/protobuf/proto"
	pb "pax-connect/daemon/gen/proto/paxv1"
	"pax-connect/daemon/internal/aiusage"
)

func TestShortLivedAIUsageCLISubcommands(t *testing.T) {
	tmp, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatalf("EvalSymlinks: %v", err)
	}
	dir := filepath.Join(tmp, "data")
	ctx := context.Background()

	// 1. --antigravity-models
	var modelsOut bytes.Buffer
	if code := runAntigravityModels(&modelsOut); code != 0 {
		t.Fatalf("runAntigravityModels exit=%d", code)
	}
	var models pb.AntigravityModels
	if err := proto.Unmarshal(modelsOut.Bytes(), &models); err != nil {
		t.Fatalf("unmarshal models: %v", err)
	}
	if len(models.Models) == 0 || len(models.Rates) == 0 {
		t.Fatalf("expected non-empty models and rates, got %d / %d", len(models.Models), len(models.Rates))
	}

	// 2. --ingest-ai-usage on fresh empty dir (isolated home)
	t.Setenv("HOME", filepath.Join(tmp, "home"))
	if code := runIngestAIUsage(ctx, dir); code != 0 {
		t.Fatalf("runIngestAIUsage exit=%d", code)
	}

	// 3. --query-ai-analysis (limitsOnly)
	now := time.Now()
	reqBytes, err := proto.Marshal(&pb.AIUsageAnalysisQuery{
		FromMs:     now.Add(-24 * time.Hour).UnixMilli(),
		ToMs:       now.Add(time.Hour).UnixMilli(),
		LimitsOnly: true,
	})
	if err != nil {
		t.Fatalf("marshal analysis query: %v", err)
	}
	var analysisOut bytes.Buffer
	if code := runQueryAIAnalysis(ctx, dir, bytes.NewReader(reqBytes), &analysisOut); code != 0 {
		t.Fatalf("runQueryAIAnalysis exit=%d", code)
	}
	var analysis pb.AIUsageAnalysis
	if err := proto.Unmarshal(analysisOut.Bytes(), &analysis); err != nil {
		t.Fatalf("unmarshal analysis: %v", err)
	}
	if analysis.Limits == nil || analysis.Limits.Summary == nil {
		t.Fatalf("expected non-nil limits summary")
	}
}

func TestResolveDefaultDataDirAndWriteLock(t *testing.T) {
	tmp, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatalf("EvalSymlinks: %v", err)
	}
	t.Setenv("PAX_DATA_DIR", "")
	t.Setenv("HOME", tmp)
	got, err := resolveAIUsageDataDir("")
	if err != nil {
		t.Fatalf("resolveAIUsageDataDir: %v", err)
	}
	if !strings.HasSuffix(got, filepath.Join("Library", "Application Support", "Pax Connect")) {
		t.Fatalf("unexpected default data dir: %q", got)
	}

	lockDir := filepath.Join(tmp, "lock-data")
	unlock, err := acquireAIUsageWriteLock(context.Background(), lockDir)
	if err != nil {
		t.Fatalf("first acquireAIUsageWriteLock: %v", err)
	}
	defer unlock()

	ctx, cancel := context.WithTimeout(context.Background(), 60*time.Millisecond)
	defer cancel()
	if _, err := acquireAIUsageWriteLock(ctx, lockDir); !errors.Is(err, aiusage.ErrBusy) {
		t.Fatalf("expected ErrBusy on contended lock, got %v", err)
	}
}
