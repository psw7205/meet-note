// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Note",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "NoteCore", targets: ["NoteCore"]),
        .executable(name: "NoteApp", targets: ["NoteApp"]),
    ],
    targets: [
        .target(
            name: "NoteCore"
        ),
        .executableTarget(
            name: "NoteApp",
            dependencies: ["NoteCore"]
        ),
        .testTarget(name: "NoteAppTests", dependencies: ["NoteApp", "NoteCore"]),
        .testTarget(
            name: "NoteCoreTests",
            dependencies: ["NoteCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
