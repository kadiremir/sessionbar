// Subscription limits (5-hour and weekly), read from a file that the optional
// Claude Code status line script (Scripts/statusline-usage.sh) keeps up to date.
import Foundation

let usageFile = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/ClaudeMenubar/usage.json")

struct UsageWindow: Equatable {
    let left: Double   // percent remaining, 0–100
    let resets: Date?
}

struct Usage: Equatable {
    let fiveHour: UsageWindow?
    let week: UsageWindow?
    let updated: Date

    var isStale: Bool { Date().timeIntervalSince(updated) > 15 * 60 }
}

func loadUsage() -> Usage? {
    guard let data = try? Data(contentsOf: usageFile),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let limits = root["rate_limits"] as? [String: Any]
    else { return nil }
    let updated = (try? usageFile.resourceValues(forKeys: [.contentModificationDateKey]))?
        .contentModificationDate ?? Date()

    func window(_ key: String) -> UsageWindow? {
        guard let w = limits[key] as? [String: Any], w["used_percentage"] is NSNumber else { return nil }
        let resets = num(w["resets_at"])
        // A window whose reset time has passed is full again, whatever the file still says.
        if resets > 0 && resets < Date().timeIntervalSince1970 { return UsageWindow(left: 100, resets: nil) }
        return UsageWindow(left: min(100, max(0, 100 - num(w["used_percentage"]))),
                           resets: resets > 0 ? Date(timeIntervalSince1970: resets) : nil)
    }
    let five = window("five_hour"), week = window("seven_day")
    if five == nil && week == nil { return nil }
    return Usage(fiveHour: five, week: week, updated: updated)
}

func until(_ date: Date) -> String {
    let s = max(0, Int(date.timeIntervalSinceNow))
    if s < 3600 { return "\(max(1, s / 60))m" }
    if s < 86400 { return "\(s / 3600)h \(s % 3600 / 60)m" }
    return "\(s / 86400)d \(s % 86400 / 3600)h"
}
