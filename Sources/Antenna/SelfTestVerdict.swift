import Foundation

/// What makes a self-test end in failure, read from its result. Short words only: errors can name stream addresses.
enum SelfTestVerdict {
    static func screenshots(_ o: LaunchOptions) -> [String] {
        [o.shot, o.capture, o.captureBrowser, o.qualityMenuShot, o.batmanMenuShot].compactMap { $0 }
    }

    static func failures(_ result: [String: Any], options: LaunchOptions, launchErrors: [String]) -> [String] {
        func listed(_ key: String) -> Bool { !(result[key] as? [String] ?? []).isEmpty }
        var failed: [String] = []
        if !launchErrors.isEmpty { failed.append("launch") }
        if listed("castErrors") { failed.append("cast") }
        if listed("batmanErrors") { failed.append("batman") }
        if result["fullScreenCyclesPassed"] as? Bool == false { failed.append("full screen") }
        if result["guideCyclesPassed"] as? Bool == false { failed.append("guide cycles") }
        if !(result["gateMeasurementError"] as? String ?? "").isEmpty { failed.append("gate measurement") }
        if screenshots(options).contains(where: { !FileManager.default.fileExists(atPath: $0) }) { failed.append("screenshot") }
        // The wall and a cast stop the normal player, so each is judged by its own picture.
        let pictured: Bool
        if options.batman {
            pictured = result["batmanTilesPlaying"] as? Int ?? 0 > 0
        } else if options.castTo != nil {
            pictured = listed("castLoadedURLs")
        } else {
            pictured = result["playing"] as? Bool == true ||
                (result["secondsAdvanced"] as? Double ?? 0 > 0 && result["unavailable"] as? Bool != true)
        }
        if !pictured && !options.expectNoPicture { failed.append("no picture") }
        return failed
    }
}
