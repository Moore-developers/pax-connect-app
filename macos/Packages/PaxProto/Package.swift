// swift-tools-version: 6.1
import PackageDescription

// PaxProto：api/pax.proto 的 Swift 生成物（scripts/gen-proto.sh 产出）。
// 规则：只有 PaxClient 可以 import 本模块（code-standards.md §二）。
// M3 Phase 4：已彻底移除 grpc-swift-2 与 grpc-swift-protobuf，仅保留轻量 SwiftProtobuf 模型编解码。
let package = Package(
  name: "PaxProto",
  platforms: [.macOS(.v15)],
  products: [.library(name: "PaxProto", targets: ["PaxProto"])],
  dependencies: [
    .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.38.0")
  ],
  targets: [
    .target(
      name: "PaxProto",
      dependencies: [
        .product(name: "SwiftProtobuf", package: "swift-protobuf")
      ]
    )
  ]
)
