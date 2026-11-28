// swift-tools-version: 5.9
import PackageDescription

let package = Package(
  name: "DemixCore",
  platforms: [
    .iOS(.v16),
    .macOS(.v13),
  ],
  products: [
    .library(name: "DemixCore", targets: ["DemixCore"]),
    .executable(name: "separation-check", targets: ["SeparationCheck"]),
  ],
  dependencies: [
    .package(path: "../../Vendor/SherpaOnnx")
  ],
  targets: [
    .target(
      name: "CMDX",
      dependencies: [
        .product(
          name: "onnxruntime-macos", package: "SherpaOnnx",
          condition: .when(platforms: [.macOS])),
        .product(
          name: "onnxruntime-ios", package: "SherpaOnnx",
          condition: .when(platforms: [.iOS])),
      ],
      path: "Sources/CMDX",
      publicHeadersPath: "include",
      cxxSettings: [
        .headerSearchPath("ort")
      ],
      linkerSettings: [
        .linkedFramework("Accelerate"),
        .linkedFramework("CoreML"),
        .linkedLibrary("c++"),
      ]
    ),
    .target(
      name: "DemixCore",
      dependencies: [
        "CMDX",
        .product(name: "sherpa-onnx", package: "SherpaOnnx"),
      ],
      path: "Sources/DemixCore",
      linkerSettings: [
        // onnxruntime's static archive references CoreML classes
        // (MLComputePlan / MLOptimizationHints) that are not auto-linked.
        .linkedFramework("CoreML")
      ]
    ),
    .executableTarget(
      name: "SeparationCheck",
      dependencies: ["DemixCore"],
      path: "Sources/SeparationCheck",
      linkerSettings: [
        .linkedFramework("CoreML"),
        // onnxruntime 1.28.2 was built against a newer SDK and references
        // MLComputePlan / MLOptimizationHints, which Xcode 15's CoreML.tbd
        // does not export. We only use the CPU provider, so resolve the
        // CoreML-EP symbols lazily at runtime.
        .unsafeFlags(["-Xlinker", "-undefined", "-Xlinker", "dynamic_lookup"]),
      ]
    ),
  ],
  cxxLanguageStandard: .cxx17
)
