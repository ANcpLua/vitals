// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "vitals",
    platforms: [.macOS("27.0")],
    targets: [
        .target(name: "VitalsCore"),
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
        .executableTarget(name: "selftest", dependencies: ["VitalsCore", "VitalsKernel"]),
        .executableTarget(name: "claude-selftest", dependencies: ["VitalsClaude", "VitalsCore"]),
        .executableTarget(name: "mcp-selftest", dependencies: ["VitalsMCP"])
    ]
)
