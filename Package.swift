// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "vitals",
    platforms: [.macOS("27.0")],
    // Pigeon (github.com/ANcpLua/pigeon), which carries the agents' mail, builds with these at a pinned commit.
    products: [
        .library(name: "VitalsCore", targets: ["VitalsCore"]),
        .library(name: "VitalsKernel", targets: ["VitalsKernel"]),
        .library(name: "VitalsClaude", targets: ["VitalsClaude"]),
        .library(name: "VitalsMail", targets: ["VitalsMail"])
    ],
    targets: [
        // The sealed core. A changed byte in core/ stops the compiler here (core/rule/seal.cpp).
        .target(name: "VitalsRule", path: "core/rule"),
        .target(name: "VitalsCore", dependencies: ["VitalsRule"]),
        .target(name: "VitalsKernel", dependencies: ["VitalsCore"], resources: [.copy("credential_health.py")]),
        .target(
            name: "VitalsClaude",
            dependencies: ["VitalsCore"],
            linkerSettings: [.linkedFramework("Security")]
        ),
        .target(name: "VitalsMCP", dependencies: ["VitalsClaude"]),
        // What both Vitals and Pigeon know of an agent beyond the list: its open questions, and what a message meets.
        .target(name: "VitalsMail", dependencies: ["VitalsCore", "VitalsKernel", "VitalsClaude"]),
        .executableTarget(
            name: "vitals",
            dependencies: ["VitalsCore", "VitalsKernel", "VitalsClaude", "VitalsMail", "VitalsMCP"],
            linkerSettings: [.linkedFramework("Carbon")]
        ),
        .executableTarget(name: "selftest", dependencies: ["VitalsCore", "VitalsKernel", "VitalsRule"]),
        .executableTarget(name: "claude-selftest", dependencies: ["VitalsClaude", "VitalsCore"]),
        .executableTarget(name: "mcp-selftest", dependencies: ["VitalsMCP"])
    ],
    cxxLanguageStandard: .cxx20
)
