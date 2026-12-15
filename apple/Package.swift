// swift-tools-version:5.9
import PackageDescription

// Native macOS shell for OpenDex. The agent loop, skills, TTS and cloud STT run
// in the headless TypeScript host (src/host → out/host/host.mjs), spawned as a
// child process and driven over stdio (src/contracts/host-protocol.ts).
let package = Package(
    name: "OpenDex",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "OpenDex",
            path: "Sources/OpenDex"
        ),
    ]
)
