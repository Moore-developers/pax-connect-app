// swift-tools-version: 6.1
import PackageDescription

// PaxClient：裸 UDS 帧传输（PaxFrameClient）、重连、事件聚合，以及 proto → 领域模型的映射。
// 规则：不碰主线程；不把 proto 类型暴露给上层（code-standards.md §二）。
// M3 Phase 4：已彻底移除 grpc-swift-2 与 grpc-swift-nio-transport（零 SwiftNIO / 零 HTTP2）。
let package = Package(
  name: "PaxClient",
  platforms: [.macOS(.v15)],
  products: [.library(name: "PaxClient", targets: ["PaxClient"])],
  dependencies: [
    .package(path: "../PaxProto"),
    .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.38.0"),
  ],
  targets: [
    .target(
      name: "PaxClient",
      dependencies: [
        "PaxProto",
        .product(name: "SwiftProtobuf", package: "swift-protobuf"),
      ]
    ),
    .testTarget(name: "PaxClientTests", dependencies: ["PaxClient"]),
  ]
)
