// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "PXCWire",
    platforms: [.iOS(.v17)],
    products: [.library(name: "PXCWire", targets: ["PXCWire"])],
    targets: [
        .target(name: "PXCWire"),
        .testTarget(name: "PXCWireTests", dependencies: ["PXCWire"])
    ]
)
