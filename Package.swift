// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "vitals",
    platforms: [.macOS("27.0")],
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
        .executableTarget(
            name: "vitals",
            dependencies: ["VitalsCore", "VitalsKernel", "VitalsClaude", "VitalsMCP"],
            linkerSettings: [.linkedFramework("Carbon")]
        ),
        .executableTarget(name: "selftest", dependencies: ["VitalsCore", "VitalsKernel", "VitalsRule"]),
        .executableTarget(name: "claude-selftest", dependencies: ["VitalsClaude", "VitalsCore"]),
        .executableTarget(name: "mcp-selftest", dependencies: ["VitalsMCP"])
    ],
    cxxLanguageStandard: .cxx20
)
