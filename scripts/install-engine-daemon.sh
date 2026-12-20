#!/usr/bin/env bash
# Zero-certificate macOS /Library/LaunchDaemons installer & uninstaller for pax-engine (Stage 2).
# Usage:
#   sudo ./scripts/install-engine-daemon.sh install [/Applications/PaxConnect.app]
#   sudo ./scripts/install-engine-daemon.sh uninstall
#   ./scripts/install-engine-daemon.sh status
set -euo pipefail

LABEL="dev.moore.pax-engine"
PLIST="/Library/LaunchDaemons/${LABEL}.plist"
HELPER_DIR="/Library/PrivilegedHelperTools"
HELPER="${HELPER_DIR}/${LABEL}"
RULESETS="${HELPER_DIR}/${LABEL}.rulesets"
SOCK="/private/var/run/pax-engine.sock"
LOG="/private/var/run/pax-engine.log"

cmd="${1:-status}"
case "$cmd" in
  status)
    echo "plist:  $([ -f "$PLIST" ] && echo present || echo absent) ($PLIST)"
    echo "helper: $([ -x "$HELPER" ] && echo present || echo absent) ($HELPER)"
    echo "socket: $([ -S "$SOCK" ] && echo listening || echo absent) ($SOCK)"
    launchctl print "system/${LABEL}" 2>/dev/null | head -n 12 || echo "launchd: not loaded"
    ;;
  install)
    if [ "$(id -u)" -ne 0 ]; then
      echo "error: install requires root (run with sudo)" >&2
      exit 1
    fi
    APP_BUNDLE="${2:-/Applications/PaxConnect.app}"
    BIN="${APP_BUNDLE}/Contents/MacOS/pax-engine"
    RULES="${APP_BUNDLE}/Contents/Resources/rulesets"
    if [ ! -x "$BIN" ]; then
      echo "error: executable not found: $BIN" >&2
      exit 1
    fi
    mkdir -p -m 755 "$HELPER_DIR"
    install -o root -g wheel -m 755 "$BIN" "${HELPER}.tmp"
    mv -f "${HELPER}.tmp" "$HELPER"
    if [ -d "$RULES" ]; then
      rm -rf "${RULESETS}.tmp"
      cp -Rp "$RULES" "${RULESETS}.tmp"
      chown -R root:wheel "${RULESETS}.tmp"
      chmod -R a+rX,go-w "${RULESETS}.tmp"
      rm -rf "$RULESETS"
      mv -f "${RULESETS}.tmp" "$RULESETS"
    fi
    cat > "${PLIST}.tmp" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>${LABEL}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${HELPER}</string>
    <string>--engine</string>
    <string>--resources</string>
    <string>${RULESETS}</string>
    <string>--mixed-port</string>
    <string>17890</string>
  </array>
  <key>Sockets</key>
  <dict>
    <key>EngineSocket</key>
    <dict>
      <key>SockPathName</key>
      <string>${SOCK}</string>
      <key>SockPathMode</key>
      <integer>432</integer>
      <key>SockType</key>
      <string>stream</string>
    </dict>
  </dict>
  <key>KeepAlive</key>
  <dict>
    <key>SuccessfulExit</key>
    <false/>
  </dict>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>StandardErrorPath</key>
  <string>${LOG}</string>
</dict>
</plist>
EOF
    chown root:wheel "${PLIST}.tmp"
    chmod 644 "${PLIST}.tmp"
    mv -f "${PLIST}.tmp" "$PLIST"
    launchctl bootout "system/${LABEL}" 2>/dev/null || true
    launchctl bootstrap system "$PLIST"
    echo "installed: ${LABEL} -> ${SOCK}"
    ;;
  uninstall)
    if [ "$(id -u)" -ne 0 ]; then
      echo "error: uninstall requires root (run with sudo)" >&2
      exit 1
    fi
    launchctl bootout "system/${LABEL}" 2>/dev/null || true
    rm -f "$PLIST" "$HELPER" "$SOCK" "$LOG"
    rm -rf "$RULESETS"
    echo "uninstalled: ${LABEL}"
    ;;
  *)
    echo "usage: $0 {install [app-bundle]|uninstall|status}" >&2
    exit 2
    ;;
esac
