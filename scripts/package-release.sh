#!/usr/bin/env bash
# Local ad-hoc Release candidate. Does not upload or change Gatekeeper settings.
# Usage: scripts/package-release.sh 0.1.0
# Env:   PAX_RELEASE_CLEAN=smart|all|none (default: smart)
#        PAX_CHECK_KERNEL=1 to run pre-package sing-box version check (default: 0)
#        PAX_RELEASE_BACKUP=1 to run personal data backup after DMG (default: 0)
#        PAX_SOURCE_COMMIT=<sha> to stamp verified public commit in manifest.json
set -euo pipefail
cd "$(dirname "$0")/.."
RELEASE_VERSION="${1:?usage: scripts/package-release.sh 0.1.0}"
[[ "$RELEASE_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
  echo 'error: version must be major.minor.patch' >&2; exit 1;
}
[ "$(uname -m)" = arm64 ] || { echo 'error: arm64 host required' >&2; exit 1; }
if [ "${PAX_CHECK_KERNEL:-0}" = "1" ] && [ "${PAX_SKIP_KERNEL_CHECK:-0}" != "1" ]; then
  python3 scripts/check-singbox-upgrade.py --interactive
fi
export PAX_BUILD_CONFIGURATION=Release PAX_RELEASE_VERSION="$RELEASE_VERSION"
# The candidate always uses the product identity and ad-hoc signing.
unset PAX_BUILD_BUNDLE_ID
VERSION="$RELEASE_VERSION" ./scripts/build-daemon.sh
./scripts/build-app.sh
APP="$PWD/build/DerivedData/Build/Products/Release/PaxConnect.app"
BUILD=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$APP/Contents/Info.plist")
OUT="$PWD/build/releases/PaxConnect-${RELEASE_VERSION}-${BUILD}-arm64"
mkdir -p "$(dirname "$OUT")"
mkdir "$OUT"
STAGE=$(mktemp -d "$PWD/build/release-stage.XXXXXX")
trap 'rm -rf "$STAGE"' EXIT
# Copy first, so validation covers the exact bundle going into the image.
cp -cR "$APP" "$STAGE/PaxConnect.app" 2>/dev/null || ditto "$APP" "$STAGE/PaxConnect.app"
ln -s /Applications "$STAGE/应用程序"
cp docs/release/INSTALL.zh-CN.html "$STAGE/安装与首次打开.html"
mkdir "$STAGE/说明与许可"
cp docs/release/RELEASE-NOTES.zh-CN.md "$STAGE/说明与许可/版本说明.md"
python3 scripts/release-materials.py "$STAGE/PaxConnect.app" "$OUT"
# Additional dependency notices are outside the signed bundle.
cp -cR "$OUT/licenses" "$STAGE/说明与许可/第三方许可" 2>/dev/null || ditto "$OUT/licenses" "$STAGE/说明与许可/第三方许可"
cp "$OUT/manifest.json" "$STAGE/说明与许可/manifest.json"
# Pax's own licenses (GPL-3.0, MIT API definitions, trademarks).
PAXLIC="$STAGE/说明与许可/Pax 许可"
mkdir "$PAXLIC"
cp LICENSE "$PAXLIC/GPL-3.0.txt"
cp api/LICENSE "$PAXLIC/API-MIT.txt"
cp TRADEMARKS.md "$PAXLIC/TRADEMARKS.md"
python3 scripts/create-release-dmg.py "$STAGE" "$OUT/PaxConnect-${RELEASE_VERSION}-arm64.dmg"
cp docs/release/INSTALL.zh-CN.html docs/release/RELEASE-NOTES.zh-CN.md "$OUT/"
RELEASE_REPO="${PAX_RELEASE_REPO:-Moore-developers/pax-connect-app}"
SIGNING_KEY="${PAX_UPDATE_SIGNING_KEY:-}"
if [ -z "$SIGNING_KEY" ] && [ -f "$HOME/.pax/update-ed25519.pem" ]; then
  SIGNING_KEY="$HOME/.pax/update-ed25519.pem"
fi
python3 scripts/sign-update-feed.py generate \
  --manifest "$OUT/manifest.json" \
  --dmg "$OUT/PaxConnect-${RELEASE_VERSION}-arm64.dmg" \
  --download-url "https://github.com/${RELEASE_REPO}/releases/download/v${RELEASE_VERSION}/PaxConnect-${RELEASE_VERSION}-arm64.dmg" \
  --release-url "https://github.com/${RELEASE_REPO}/releases/tag/v${RELEASE_VERSION}" \
  --notes docs/release/RELEASE-NOTES.zh-CN.md \
  --ledger docs/release/release-notes.json \
  --key "$SIGNING_KEY" \
  --out "$OUT/stable.json"
(cd "$OUT" && shasum -a 256 *.dmg manifest.json stable.json *.html *.md > SHA256SUMS.txt)
if [ "${PAX_RELEASE_BACKUP:-0}" = "1" ]; then
  python3 scripts/backup-release-data.py
fi
./scripts/clean-after-release.sh "${PAX_RELEASE_CLEAN:-smart}"
echo "Release candidate: $OUT"
