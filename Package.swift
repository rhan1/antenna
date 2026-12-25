// swift-tools-version: 6.0
import PackageDescription
import Foundation

// Optional libmpv engine is opt-in (ANTENNA_MPV=1). Default builds and plain
// `swift test` do not link libmpv and behave as rounds 1-2.
func output(_ arguments: [String]) -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = arguments
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else { return nil }
    return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
}

let environment = ProcessInfo.processInfo.environment
let wantMPV = environment["ANTENNA_MPV"] == "1" && environment["ANTENNA_NO_MPV"] != "1"
let pkgMPV = wantMPV && (environment["ANTENNA_MPV_PKG_CONFIG"] == "1" || output(["pkg-config", "--exists", "mpv"]) != nil)
let brewPrefix = !wantMPV || pkgMPV ? nil : (environment["ANTENNA_MPV_PREFIX"] ?? output(["brew", "--prefix"]))
let fallbackPrefix = brewPrefix.flatMap {
    FileManager.default.fileExists(atPath: $0 + "/lib/libmpv.dylib") ? $0 : nil
}
let hasMPV = pkgMPV || fallbackPrefix != nil
var appDependencies: [Target.Dependency] = ["AntennaCore"]
var appSettings: [SwiftSetting] = [.swiftLanguageMode(.v5), .unsafeFlags(["-gnone"], .when(configuration: .release))]
var appLinkerSettings: [LinkerSetting] = []
var systemTargets: [Target] = []
if hasMPV {
    appDependencies.append("CLibMPV")
    appSettings.append(.define("ANTENNA_MPV"))
    systemTargets.append(.systemLibrary(name: "CLibMPV", path: "Sources/CLibMPV", pkgConfig: pkgMPV ? "mpv" : nil))
    appLinkerSettings.append(.linkedFramework("OpenGL"))
    if let prefix = fallbackPrefix {
        appSettings.append(.unsafeFlags(["-Xcc", "-I" + prefix + "/include"]))
        appLinkerSettings.append(.unsafeFlags(["-L" + prefix + "/lib", "-Xlinker", "-rpath", "-Xlinker", prefix + "/lib"]))
    } else if let directory = output(["pkg-config", "--variable=libdir", "mpv"]), !directory.isEmpty {
        appLinkerSettings.append(.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", directory]))
    }
}

let package = Package(
    name: "Antenna",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "AntennaCore", path: "Sources/AntennaCore",
                swiftSettings: [.unsafeFlags(["-gnone"], .when(configuration: .release))]),
        .executableTarget(
            name: "Antenna",
            dependencies: appDependencies,
            path: "Sources/Antenna",
            swiftSettings: appSettings,
            linkerSettings: appLinkerSettings
        ),
        .executableTarget(
            name: "relay-probe",
            dependencies: ["AntennaCore"],
            path: "Sources/relay-probe",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "AntennaCoreTests", dependencies: ["AntennaCore"], path: "Tests/AntennaCoreTests"),
        // Tests of the app's own objects; same settings as the app so it builds with and without libmpv.
        .testTarget(name: "AntennaAppTests", dependencies: ["Antenna"] + appDependencies, path: "Tests/AntennaAppTests",
                    swiftSettings: appSettings, linkerSettings: appLinkerSettings),
    ] + systemTargets
)
