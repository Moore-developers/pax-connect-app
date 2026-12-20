#!/usr/bin/env bash
# 生成 App协议的Go/Swift，以及仅paxd/core内部协议的Go代码。
# 工具版本锁定在下面，保证两端生成物可复现。
#
#   ./scripts/gen-proto.sh
#
# 依赖：
#   protoc              —— brew install protobuf（本机 /opt/homebrew/include 提供 well-known types）
#   protoc-gen-go       —— go install google.golang.org/protobuf/cmd/protoc-gen-go@v1.36.6
#   protoc-gen-go-grpc  —— go install google.golang.org/grpc/cmd/protoc-gen-go-grpc@v1.5.1
#   protoc-gen-swift    —— 见下方 SWIFT_PROTOBUF_VERSION
# Swift 插件由本仓库的 .tools/bin 提供（从锁定版本的源码构建，不进版本库）：
#   swift build --product protoc-gen-swift          # 在 swift-protobuf 检出目录
set -euo pipefail
cd "$(dirname "$0")/.."

PROTOC_GEN_GO_VERSION=v1.36.6
PROTOC_GEN_GO_GRPC_VERSION=v1.5.1
SWIFT_PROTOBUF_VERSION=1.38.1

GO_MODULE=pax-connect/daemon
PROTO_DIR=api
PROTO="${PROTO_DIR}/pax.proto"
GO_OUT=daemon
SWIFT_OUT=macos/Packages/PaxProto/Sources/PaxProto/Generated
# protoc 自带的 well-known types（timestamp.proto 等）
WELL_KNOWN_INCLUDE="$(dirname "$(dirname "$(command -v protoc)")")/include"
[ -d "${WELL_KNOWN_INCLUDE}/google/protobuf" ] || WELL_KNOWN_INCLUDE=/opt/homebrew/include

PATH="$(pwd)/.tools/bin:$(go env GOPATH)/bin:${PATH}"

require() {
  command -v "$1" >/dev/null 2>&1 || {
    echo "缺少 $1；安装方式见本脚本头部注释" >&2
    exit 1
  }
}
require protoc
require protoc-gen-go
require protoc-gen-go-grpc
require protoc-gen-swift

echo "--- Go（daemon）---"
mkdir -p "${GO_OUT}"
protoc -I "${PROTO_DIR}" -I "${WELL_KNOWN_INCLUDE}" \
  --go_out="${GO_OUT}" --go_opt=module="${GO_MODULE}" \
  --go-grpc_out="${GO_OUT}" --go-grpc_opt=module="${GO_MODULE}" \
  "${PROTO}" "${PROTO_DIR}/presentation.proto" "${PROTO_DIR}/route_edit.proto" "${PROTO_DIR}/operation.proto" "${PROTO_DIR}/operation_context.proto" "${PROTO_DIR}/traffic.proto" "${PROTO_DIR}/privacy.proto" "${PROTO_DIR}/route_exit.proto" "${PROTO_DIR}/route_usage.proto" "${PROTO_DIR}/ai_profile_state.proto" "${PROTO_DIR}/ai_profiles.proto" "${PROTO_DIR}/ai_usage.proto" "${PROTO_DIR}/network_diagnostics.proto"
# 标记 paxv1 *_grpc.pb.go 为 !nogrpc，使独立 pax-mcp 二进制彻底零 grpc-go 依赖。
for f in "${GO_OUT}"/gen/proto/paxv1/*_grpc.pb.go; do
  [ -f "$f" ] || continue
  if ! head -n 1 "$f" | grep -q '//go:build !nogrpc'; then
    printf '//go:build !nogrpc\n\n' | cat - "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  fi
done
find "${GO_OUT}" -name '*.go' | sort | sed 's/^/  /'

echo "--- Go（internal paxd/core only）---"
protoc -I "${PROTO_DIR}" -I "${WELL_KNOWN_INCLUDE}" \
  --go_out="${GO_OUT}" --go_opt=module="${GO_MODULE}" \
  --go-grpc_out="${GO_OUT}" --go-grpc_opt=module="${GO_MODULE}" \
  "${PROTO_DIR}/pax_core.proto"
for f in "${GO_OUT}"/gen/proto/corev1/*_grpc.pb.go; do
  [ -f "$f" ] || continue
  if ! head -n 1 "$f" | grep -q '//go:build !nogrpc'; then
    printf '//go:build !nogrpc\n\n' | cat - "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  fi
done

echo "--- Swift（PaxProto，仅 SwiftProtobuf 模型，零 grpc-swift）---"
mkdir -p "${SWIFT_OUT}"
rm -f "${SWIFT_OUT}"/*.grpc.swift
protoc -I "${PROTO_DIR}" -I "${WELL_KNOWN_INCLUDE}" \
  --swift_out="${SWIFT_OUT}" --swift_opt=Visibility=Public \
  "${PROTO}" "${PROTO_DIR}/presentation.proto" "${PROTO_DIR}/route_edit.proto" "${PROTO_DIR}/operation.proto" "${PROTO_DIR}/operation_context.proto" "${PROTO_DIR}/traffic.proto" "${PROTO_DIR}/privacy.proto" "${PROTO_DIR}/route_exit.proto" "${PROTO_DIR}/route_usage.proto" "${PROTO_DIR}/ai_profile_state.proto" "${PROTO_DIR}/ai_profiles.proto" "${PROTO_DIR}/ai_usage.proto" "${PROTO_DIR}/network_diagnostics.proto"
find "${SWIFT_OUT}" -name '*.swift' | sort | sed 's/^/  /'

echo "--- 版本 ---"
echo "  protoc: $(protoc --version)"
echo "  protoc-gen-go: ${PROTOC_GEN_GO_VERSION}"
echo "  protoc-gen-go-grpc: ${PROTOC_GEN_GO_GRPC_VERSION}"
echo "  protoc-gen-swift: swift-protobuf ${SWIFT_PROTOBUF_VERSION}"
