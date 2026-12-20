// Package aihelper implements the short-lived, unprivileged user-mode CLI for
// AI usage ingestion, session limits analysis, repricing, model catalogs, and
// AI profile management. It links zero sing-box/core/controller/gRPC packages
// and exits immediately after each invocation (0 resident memory).
package aihelper

import (
	"context"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"
)

// Run executes the pax-ai-helper CLI with the provided argv slice and returns an exit code.
func Run(args []string) int {
	fs := flag.NewFlagSet("pax-ai-helper", flag.ExitOnError)
	dataDir := fs.String("data-dir", "", "optional data directory (defaults to PAX_DATA_DIR or ~/Library/Application Support/Pax Connect)")
	ingestAIUsage := fs.Bool("ingest-ai-usage", false, "short-lived user-mode AI usage ingest & billing single-writer")
	repriceAIUsage := fs.Bool("reprice-ai-usage", false, "short-lived user-mode AI usage reprice (protobuf stdin -> stdout)")
	queryAIAnalysis := fs.Bool("query-ai-analysis", false, "short-lived user-mode AI session analysis query (protobuf stdin -> stdout)")
	antigravityModels := fs.Bool("antigravity-models", false, "short-lived Antigravity models catalog query (protobuf stdout)")
	profilesQuery := fs.Bool("profiles-query", false, "short-lived AI profiles workspace query (protobuf stdout)")
	profilesHistory := fs.Bool("profiles-history", false, "short-lived AI profile client history query (protobuf stdin -> stdout)")
	profilesMutate := fs.Bool("profiles-mutate", false, "short-lived AI profile mutation (protobuf stdin -> stdout)")
	profilesRefreshModels := fs.Bool("profiles-refresh-models", false, "short-lived AI profile provider model refresh (protobuf stdin -> stdout)")
	profilesValidate := fs.Bool("profiles-validate", false, "short-lived AI profile validation (protobuf stdin -> stdout)")
	profilesPlan := fs.Bool("profiles-plan", false, "short-lived AI profile apply preview plan (protobuf stdin -> stdout)")
	profilesApply := fs.Bool("profiles-apply", false, "short-lived atomic AI profile plan+apply (protobuf stdin -> stdout)")
	_ = fs.Parse(args)
	if fs.NArg() != 0 {
		fmt.Fprintln(os.Stderr, "pax-ai-helper: invalid_arguments")
		return 2
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	switch {
	case *ingestAIUsage:
		return runIngestAIUsage(ctx, *dataDir)
	case *repriceAIUsage:
		return runRepriceAIUsage(ctx, *dataDir, os.Stdin, os.Stdout)
	case *queryAIAnalysis:
		return runQueryAIAnalysis(ctx, *dataDir, os.Stdin, os.Stdout)
	case *antigravityModels:
		return runAntigravityModels(os.Stdout)
	case *profilesQuery:
		return runProfilesQuery(ctx, *dataDir, os.Stdout)
	case *profilesHistory:
		return runProfilesHistory(ctx, *dataDir, os.Stdin, os.Stdout)
	case *profilesMutate:
		return runProfilesMutate(ctx, *dataDir, os.Stdin, os.Stdout)
	case *profilesRefreshModels:
		return runProfilesRefreshModels(ctx, *dataDir, os.Stdin, os.Stdout)
	case *profilesValidate:
		return runProfilesValidate(ctx, *dataDir, os.Stdin, os.Stdout)
	case *profilesPlan:
		return runProfilesPlan(ctx, *dataDir, os.Stdin, os.Stdout)
	case *profilesApply:
		return runProfilesApply(ctx, *dataDir, os.Stdin, os.Stdout)
	default:
		fmt.Fprintln(os.Stderr, "pax-ai-helper: missing_command")
		return 2
	}
}
