// swift-tools-version: 5.9
//
// Vendored copy of k2-fsa/sherpa-onnx v2.0.2 (Apache-2.0).
// Only the static Swift wrapper is kept. See NOTICE for the local patch.
//
// Binary targets point at the xcframeworks under ./artifacts so neither
// SwiftPM nor Xcode has to download ~350 MB on every clean build.
// Run scripts/download_binaries.sh to populate ./artifacts.
import PackageDescription

let package = Package(
  name: "SherpaOnnx",
  platforms: [
    .iOS(.v15),
    .macOS(.v10_15),
  ],
  products: [
    .library(name: "sherpa-onnx", targets: ["SherpaOnnx"]),
    .library(name: "onnxruntime-macos", targets: ["OnnxruntimeMacOS"]),
    .library(name: "onnxruntime-ios", targets: ["OnnxruntimeIOS"]),
  ],
  targets: [
    .binaryTarget(
      name: "SherpaOnnxMacOS",
      path: "artifacts/sherpa-onnx-macos.xcframework"
    ),
    .binaryTarget(
      name: "SherpaOnnxIOS",
      path: "artifacts/sherpa-onnx-ios.xcframework"
    ),
    .binaryTarget(
      name: "OnnxruntimeMacOS",
      path: "artifacts/onnxruntime-macos.xcframework"
    ),
    .binaryTarget(
      name: "OnnxruntimeIOS",
      path: "artifacts/onnxruntime-ios.xcframework"
    ),
    .target(
      name: "SherpaOnnx",
      dependencies: [
        .target(name: "OnnxruntimeMacOS", condition: .when(platforms: [.macOS])),
        .target(name: "OnnxruntimeIOS", condition: .when(platforms: [.iOS])),
        .target(name: "SherpaOnnxMacOS", condition: .when(platforms: [.macOS])),
        .target(name: "SherpaOnnxIOS", condition: .when(platforms: [.iOS])),
      ],
      path: "swift-api-examples",
      sources: ["SherpaOnnx.swift"],
      linkerSettings: [
        .linkedLibrary("c++")
      ]
    ),
  ]
)
