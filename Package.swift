// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "NoteCore",
    platforms: [.macOS(.v27)],
    products: [
        .library(name: "NoteCore", targets: ["NoteCore"]),
    ],
    targets: [
        .target(
            name: "NoteCore"
        ),
        .testTarget(
            name: "NoteCoreTests",
            dependencies: ["NoteCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
