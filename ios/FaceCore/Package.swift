// swift-tools-version: 5.10
// Run ios/fetch_onnxruntime.sh once before building.
import PackageDescription

let package = Package(
    name: "FaceCore",
    platforms: [.iOS(.v16), .macCatalyst(.v16)],
    products: [.library(name: "FaceCore", targets: ["FaceCore"])],
    targets: [
        .binaryTarget(name: "onnxruntime", path: "Vendor/onnxruntime.xcframework"),
        .target(name: "OrtShim", dependencies: ["onnxruntime"],
                linkerSettings: [.linkedLibrary("c++"), .linkedLibrary("z"), .linkedFramework("CoreML")]),
        .target(name: "FaceCore", dependencies: ["OrtShim"]),
        .testTarget(name: "FaceCoreTests", dependencies: ["FaceCore"]),
    ]
)
