// `sessionbar --self-test`: checks the logic that turns each app's answer into the figures
// the panel shows. No network, no Keychain; exits non-zero if any check fails.
// Scripts/test.sh runs this, then compares live figures between two independent reads.
import Foundation

func runSelfTest() -> Bool {
    var failed = 0, passed = 0
    func check(_ name: String, _ ok: Bool) {
        if ok { passed += 1 } else { failed += 1; print("FAIL  \(name)") }
    }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let later = now.addingTimeInterval(3600), earlier = now.addingTimeInterval(-60)
    let iso = ISO8601DateFormatter()

    // Claude: "utilization" is percent used, so 24 used shows as 76 left.
    let claude = claudeUsage(fromResponse: [
        "five_hour": ["utilization": 24.0, "resets_at": iso.string(from: later)],
        "seven_day": ["utilization": 25, "resets_at": iso.string(from: later)],
        "seven_day_opus": NSNull(),
    ], now: now)
    check("Claude 5-hour: 24% used is 76% left", claude?.fiveHour?.left == 76)
    check("Claude weekly: 25% used is 75% left", claude?.week?.left == 75)
    check("Claude reset time is kept", claude?.fiveHour?.resets == later)
    check("Claude source is Claude", claude?.source == .claude)

    // A window whose reset time has passed is full again.
    let reset = claudeUsage(fromResponse: ["five_hour": ["utilization": 90, "resets_at": iso.string(from: earlier)]], now: now)
    check("Claude: a window past its reset shows 100% left", reset?.fiveHour?.left == 100)
    check("Claude: a missing weekly window stays missing", reset?.week == nil && reset != nil)
    check("Claude: fractional-second reset times parse",
          claudeUsage(fromResponse: ["five_hour": ["utilization": 1, "resets_at": "2099-01-01T00:00:00.123456+00:00"]], now: now)?.fiveHour?.resets != nil)
    check("Claude: an answer without limits gives nothing", claudeUsage(fromResponse: ["error": "x"], now: now) == nil)
    check("Claude: values are clamped to 0–100",
          claudeUsage(fromResponse: ["five_hour": ["utilization": 140]], now: now)?.fiveHour?.left == 0)

    // ChatGPT: "usedPercent" is percent used; primary = 5-hour, secondary = weekly.
    let chat = chatGPTUsage(fromLimits: [
        "primary": ["usedPercent": 81, "windowDurationMins": 300, "resetsAt": later.timeIntervalSince1970],
        "secondary": ["usedPercent": 13, "windowDurationMins": 10080, "resetsAt": later.timeIntervalSince1970],
    ], now: now)
    check("ChatGPT 5-hour: 81% used is 19% left", chat?.fiveHour?.left == 19)
    check("ChatGPT weekly: 13% used is 87% left", chat?.week?.left == 87)
    check("ChatGPT source is ChatGPT", chat?.source == .chatGPT)
    check("ChatGPT: a window past its reset shows 100% left",
          chatGPTUsage(fromLimits: ["primary": ["usedPercent": 81, "resetsAt": earlier.timeIntervalSince1970]], now: now)?.fiveHour?.left == 100)
    check("ChatGPT: an answer without limits gives nothing", chatGPTUsage(fromLimits: ["credits": [:]], now: now) == nil)

    // Staleness and labels.
    check("Figures older than 15 minutes count as stale",
          Usage(source: .claude, fiveHour: nil, week: nil, updated: Date().addingTimeInterval(-16 * 60)).isStale)
    check("Fresh figures are not stale", !Usage(source: .claude, fiveHour: nil, week: nil, updated: Date()).isStale)
    check("Model label: claude-opus-5-5 is Opus 5.5", modelLabel("claude-opus-5-5") == "Opus 5.5")
    check("Sample data covers both apps", Set(sampleSessions().map(\.source)) == [.claude, .chatGPT] && sampleUsages().count == 2)

    print("\(passed) passed, \(failed) failed")
    return failed == 0
}
