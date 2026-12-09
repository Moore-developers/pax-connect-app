#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

echo "=== [1/4] Go internal/aiprofile FMEA & unit suite ==="
make test-go PKG=./internal/aiprofile

echo "=== [2/4] Go real Unix Socket + real Codex CLI 12-case integration suite ==="
make test-go PKG=./internal/controller RUN="TestAIProfiles_UnixSocketE2E_FullLifecycle|TestAIProfiles_RealCLI_12CaseIntegrationSuite"

echo "=== [3/4] Swift PaxCore & PaxClient bilingual + mapping suite ==="
make test-swift PKG=macos/Packages/PaxCore FILTER="LanguagePackTests|BilingualPresentationTests"
make test-swift PKG=macos/Packages/PaxClient FILTER="ProfileOperationMappingTests|AIServiceSourceMappingTests"

echo "=== [4/4] File size & format gate ==="
./scripts/check-size.sh --changed

echo "=== ALL AI PROFILE REAL-ENVIRONMENT VERIFICATION CHECKS PASSED ==="
