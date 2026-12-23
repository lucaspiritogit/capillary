// swift-tools-version: 5.10
import PackageDescription

// CapillaryCore has no Apple-only code, so it can also be built and tested on Linux.
let package = Package(
    name: "Capillary",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CapillaryCore"),
        .testTarget(name: "CapillaryCoreTests", dependencies: ["CapillaryCore"]),
    ]
)
#if os(macOS)
package.targets.append(.executableTarget(name: "Capillary", dependencies: ["CapillaryCore"]))
#endif
