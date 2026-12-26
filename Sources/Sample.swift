// Made-up sessions and usage for screenshots, so nothing personal ends up in an image.
import Foundation

func sampleSessions() -> [Session] {
    let now = Date().timeIntervalSince1970 * 1000
    func s(_ source: Source, _ title: String, _ folder: String, _ branch: String?, _ model: String,
           _ minutesAgo: Double, _ status: Status, _ question: String? = nil) -> Session {
        Session(id: "sample-\(title)", source: source, title: title, folder: folder,
                cwd: folder == "Chat" ? "" : "/sample/\(folder)", lastTouched: now - minutesAgo * 60_000,
                status: status, question: question, model: model, branch: branch)
    }
    return [
        s(.claude, "Migrate settings to the new schema", "atlas-api", "feat/settings-v2", "Opus 5.6", 9, .needsYou,
          "Keep the legacy column for one release, or drop it now?"),
        s(.claude, "Fix flaky upload test", "atlas-api", "fix/upload-retry", "Fable 5.2", 1, .working),
        s(.chatGPT, "Add dark mode to the dashboard", "atlas-web", "feat/dark-mode", "GPT-6.3", 3, .working),
        s(.chatGPT, "Draft the release notes", "Chat", nil, "", 12, .idle),
        s(.claude, "Review pagination change", "atlas-web", "main", "Opus 5.6", 48, .unread),
        s(.chatGPT, "Profile slow startup", "atlas-cli", "perf/startup", "GPT-6.3", 95, .unread),
        s(.claude, "Update contributor guide", "atlas-docs", "main", "Sonnet 5.6", 240, .idle),
        s(.chatGPT, "Name ideas for the CLI", "Chat", nil, "", 420, .idle),
        s(.claude, "Explore caching options", "atlas-api", "main", "Fable 5.2", 1500, .idle),
    ]
}

/// `signedOut` shows the hint the Claude row carries when there is no login to read.
func sampleUsages(signedOut: Bool = false) -> [Usage] {
    [signedOut ? Usage(source: .claude, fiveHour: nil, week: nil, updated: Date(), problem: "Sign in from Terminal to see limits") :
     Usage(source: .claude, fiveHour: UsageWindow(left: 62, resets: Date().addingTimeInterval(6500)),
           week: UsageWindow(left: 18, resets: Date().addingTimeInterval(200_000)), updated: Date()),
     Usage(source: .chatGPT, fiveHour: UsageWindow(left: 88, resets: Date().addingTimeInterval(9000)),
           week: UsageWindow(left: 47, resets: Date().addingTimeInterval(400_000)), updated: Date())]
}
