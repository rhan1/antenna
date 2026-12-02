// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Antenna",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "AntennaCore", path: "Sources/AntennaCore"),
        .executableTarget(
            name: "Antenna",
            dependencies: ["AntennaCore"],
            path: "Sources/Antenna",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "relay-probe",
            dependencies: ["AntennaCore"],
            path: "Sources/relay-probe",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "AntennaCoreTests", dependencies: ["AntennaCore"], path: "Tests/AntennaCoreTests"),
    ]
)
