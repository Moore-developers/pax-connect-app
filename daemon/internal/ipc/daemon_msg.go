package ipc

import (
	"path/filepath"
	"strings"
)

// FrameSocketPath derives the sibling raw-frame UDS path for a user daemon socket.
// Stage 2 single-process engine sockets (`engine.sock`, `engine-unpriv.sock`,
// `pax-engine.sock`) and already-suffixed `*-frame.sock` paths speak raw frames directly.
func FrameSocketPath(socketPath string) string {
	if socketPath == "" {
		return ""
	}
	dir := filepath.Dir(socketPath)
	base := filepath.Base(socketPath)
	if base == "engine.sock" || base == "engine-unpriv.sock" || base == "pax-engine.sock" || strings.HasSuffix(base, "-frame.sock") {
		return socketPath
	}
	if strings.HasSuffix(base, ".sock") {
		return filepath.Join(dir, strings.TrimSuffix(base, ".sock")+"-frame.sock")
	}
	return filepath.Join(dir, base+"-frame.sock")
}

// EncodeFrameError packs a canonical status code and message into a FrameFlagError payload.
func EncodeFrameError(code, msg string) string {
	if code == "" {
		return msg
	}
	if msg == "" {
		return code
	}
	return code + ":" + msg
}

// SplitFrameError unpacks a FrameFlagError payload encoded by EncodeFrameError.
func SplitFrameError(raw string) (code, msg string) {
	if i := strings.IndexByte(raw, ':'); i > 0 {
		prefix := raw[:i]
		switch prefix {
		case "unavailable", "deadline_exceeded", "canceled", "permission_denied",
			"unauthenticated", "failed_precondition", "resource_exhausted",
			"invalid_argument", "unimplemented", "not_found", "internal":
			return prefix, raw[i+1:]
		}
	}
	return "", raw
}

// DaemonMsg* identifies every PaxService RPC and push event
// over the raw UDS FrameConn transport (Pax Connect 2.0 M3 Phase 4).
// Must stay in sync with Swift `PaxClient/Sources/PaxClient/DaemonFrameProtocol.swift`.
const (
	// PaxService (1..100)
	DaemonMsgHello                       uint16 = 1
	DaemonMsgGetSnapshot                 uint16 = 2
	DaemonMsgWatch                       uint16 = 3
	DaemonMsgWatchEvent                  uint16 = 4 // Server-initiated push (ReqID == 0)
	DaemonMsgWatchEnd                    uint16 = 5 // Server-initiated push (ReqID == 0)
	DaemonMsgSetViewVisibility           uint16 = 6
	DaemonMsgShutdownAppSession          uint16 = 7
	DaemonMsgNotifyPowerEvent            uint16 = 8
	DaemonMsgGetOperation                uint16 = 9
	DaemonMsgCancelOperation             uint16 = 10
	DaemonMsgSetProxyEnabled             uint16 = 11
	DaemonMsgReconnectProxy              uint16 = 12
	DaemonMsgSelectRoute                 uint16 = 13
	DaemonMsgRecheckCurrentPath          uint16 = 14
	DaemonMsgTestRoute                   uint16 = 15
	DaemonMsgPreviewRoutes               uint16 = 16
	DaemonMsgCancelRoutesPreview         uint16 = 17
	DaemonMsgConfirmImportRoutes         uint16 = 18
	DaemonMsgImportRoutes                uint16 = 19
	DaemonMsgAddRoute                    uint16 = 20
	DaemonMsgUpdateRoute                 uint16 = 21
	DaemonMsgDeleteRoute                 uint16 = 22
	DaemonMsgDeleteRoutes                uint16 = 23
	DaemonMsgGetRouteEditor              uint16 = 24
	DaemonMsgUpdateRouteTLS              uint16 = 27
	DaemonMsgConfirmRouteTLSBatch        uint16 = 28
	DaemonMsgSaveChainRoute              uint16 = 29
	DaemonMsgSaveRouteGroups             uint16 = 30
	DaemonMsgDeleteSubscription          uint16 = 31
	DaemonMsgRefreshSubscription         uint16 = 32
	DaemonMsgRestoreSubscriptionRoute    uint16 = 33
	DaemonMsgQueryRouteHistory           uint16 = 34
	DaemonMsgQueryRouteUsage             uint16 = 35
	DaemonMsgUpdateSettings              uint16 = 36
	DaemonMsgGetNetworkPrivacy           uint16 = 37
	DaemonMsgSaveNetworkPrivacy          uint16 = 38
	DaemonMsgGetMeasurementPreferences   uint16 = 39
	DaemonMsgSaveMeasurementPreferences  uint16 = 40
	DaemonMsgEvaluateMeasurementPrefs    uint16 = 41
	DaemonMsgGetPhysicalEgress           uint16 = 42
	DaemonMsgGetTrafficPathDiagnostics   uint16 = 43
	DaemonMsgDiagnoseConnection          uint16 = 44
	DaemonMsgDiagnoseNetwork             uint16 = 45
	DaemonMsgInspectEnvironment          uint16 = 46
	DaemonMsgStartConnectionDiagnostic   uint16 = 47
	DaemonMsgStartNetworkDiagnostic      uint16 = 48
	DaemonMsgQueryCFCandidates           uint16 = 50
	DaemonMsgValidateCFCandidate         uint16 = 51
	DaemonMsgQueryCFWorkspace            uint16 = 52
	DaemonMsgRunCFTask                   uint16 = 53
	DaemonMsgQueryRoutingRules           uint16 = 56
	DaemonMsgQueryRoutingLibrary         uint16 = 57
	DaemonMsgQueryRoutingProcesses       uint16 = 58
	DaemonMsgQueryGeoRules               uint16 = 59
	DaemonMsgMutateRoutingLibrary        uint16 = 60
	DaemonMsgQueryObjectIcon             uint16 = 61
	DaemonMsgBatchQueryObjectIcons       uint16 = 62
	DaemonMsgQueryLogs                   uint16 = 63
	DaemonMsgQueryLogObjects             uint16 = 64
	DaemonMsgQueryLogUpdates             uint16 = 65
	DaemonMsgGetLogDetail                uint16 = 66
	DaemonMsgClearLogs                   uint16 = 67
	DaemonMsgQueryTraffic                uint16 = 68
	DaemonMsgQueryTrafficDetail          uint16 = 69
	DaemonMsgGetTrafficAlerts            uint16 = 70
	DaemonMsgSaveTrafficAlertSettings    uint16 = 71
	DaemonMsgQueryEngineMetrics          uint16 = 72
	DaemonMsgRenameSubscription          uint16 = 73

	// Engine Push Events (400..499, ReqID == 0, Stage 3)
	DaemonMsgStoreCommitted  uint16 = 401 // 16-byte payload: [4B DomainMask][4B Reserved][8B Revision]
	DaemonMsgUserAlert       uint16 = 402 // Alert payload for PaxMenu thin notification relay
	DaemonMsgLiveTrafficWake uint16 = 403 // 0-byte edge-wake when live traffic transitions 0 -> active
)

const (
	StoreDomainTraffic uint32 = 1 << 0
	StoreDomainLogs    uint32 = 1 << 1
	StoreDomainAIUsage uint32 = 1 << 2
	StoreDomainRoutes  uint32 = 1 << 3
)

// EncodeStoreCommitted packs a 16-byte big-endian StoreCommitted push payload.
func EncodeStoreCommitted(mask uint32, revision uint64) []byte {
	var b [16]byte
	b[0] = byte(mask >> 24)
	b[1] = byte(mask >> 16)
	b[2] = byte(mask >> 8)
	b[3] = byte(mask)
	b[8] = byte(revision >> 56)
	b[9] = byte(revision >> 48)
	b[10] = byte(revision >> 40)
	b[11] = byte(revision >> 32)
	b[12] = byte(revision >> 24)
	b[13] = byte(revision >> 16)
	b[14] = byte(revision >> 8)
	b[15] = byte(revision)
	return b[:]
}

// DecodeStoreCommitted unpacks a 16-byte big-endian StoreCommitted push payload.
func DecodeStoreCommitted(b []byte) (mask uint32, revision uint64, ok bool) {
	if len(b) < 16 {
		return 0, 0, false
	}
	mask = uint32(b[0])<<24 | uint32(b[1])<<16 | uint32(b[2])<<8 | uint32(b[3])
	revision = uint64(b[8])<<56 | uint64(b[9])<<48 | uint64(b[10])<<40 | uint64(b[11])<<32 |
		uint64(b[12])<<24 | uint64(b[13])<<16 | uint64(b[14])<<8 | uint64(b[15])
	return mask, revision, true
}
