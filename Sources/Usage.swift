// Subscription limits (5-hour and weekly) of both apps.
//  - Claude: asked live from the service behind Claude Code's /usage screen, using Claude
//    Code's own login. Fallback: a file the optional status line script keeps up to date.
//  - ChatGPT: asked live from the Codex tool that ships inside the ChatGPT app.
import Foundation

let usageFile = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Sessionbar/usage.json")

struct UsageWindow: Equatable {
    let left: Double   // percent remaining, 0–100
    let resets: Date?
}

struct Usage: Equatable {
    let source: Source
    let fiveHour: UsageWindow?
    let week: UsageWindow?
    let updated: Date

    var isStale: Bool { Date().timeIntervalSince(updated) > 15 * 60 }
}

/// One limit window from its "percent used" and "resets at" (epoch seconds) values.
private func window(_ w: Any?, used key: String) -> UsageWindow? {
    guard let w = w as? [String: Any], w[key] is NSNumber else { return nil }
    let resets = num(w["resets_at"])
    // A window whose reset time has passed is full again, whatever was recorded.
    if resets > 0 && resets < Date().timeIntervalSince1970 { return UsageWindow(left: 100, resets: nil) }
    return UsageWindow(left: min(100, max(0, 100 - num(w[key]))),
                       resets: resets > 0 ? Date(timeIntervalSince1970: resets) : nil)
}

func loadClaudeUsage() -> Usage? {
    guard let data = try? Data(contentsOf: usageFile),
          let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let limits = root["rate_limits"] as? [String: Any]
    else { return nil }
    let updated = (try? usageFile.resourceValues(forKeys: [.contentModificationDateKey]))?
        .contentModificationDate ?? Date()
    let five = window(limits["five_hour"], used: "used_percentage")
    let week = window(limits["seven_day"], used: "used_percentage")
    if five == nil && week == nil { return nil }
    return Usage(source: .claude, fiveHour: five, week: week, updated: updated)
}

// MARK: - ChatGPT

/// The Codex command-line tool that ships inside the ChatGPT app (or one on the PATH).
private func codexBinary() -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let bundled: String? = Source.chatGPT.appURL.map {
        $0.appendingPathComponent("Contents/Resources/codex-cli/bin/codex").path
    }
    let candidates: [String?] = [bundled, "/opt/homebrew/bin/codex", "/usr/local/bin/codex", "\(home)/.local/bin/codex"]
    return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0) }
}

/// Asks ChatGPT's own tool for the account's current limits: starts `codex app-server`,
/// sends one `account/rateLimits/read` request over its stdio protocol, and stops it.
/// The tool uses the login it already has; Sessionbar never sees or stores credentials.
/// Blocks for up to 20 seconds, so call it off the main thread.
private func fetchChatGPTLimits(_ binary: String) -> [String: Any]? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: binary)
    // Keep the tool's own log files out of ~/.codex.
    let logs = FileManager.default.temporaryDirectory.appendingPathComponent("sessionbar-codex-logs").path
    process.arguments = ["app-server", "--log-dir", logs]
    let input = Pipe(), output = Pipe()
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    defer { if process.isRunning { process.terminate() } }
    // Ending the process closes its output, which ends the read loop below.
    DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if process.isRunning { process.terminate() } }

    let requests: [[String: Any]] = [
        ["id": 1, "method": "initialize",
         "params": ["clientInfo": ["name": "sessionbar", "title": "Sessionbar", "version": "0.1.0"]]],
        ["method": "initialized", "params": [String: Any]()],
        ["id": 2, "method": "account/rateLimits/read"],
    ]
    for r in requests {
        guard var line = try? JSONSerialization.data(withJSONObject: r) else { return nil }
        line.append(0x0A)
        do { try input.fileHandleForWriting.write(contentsOf: line) } catch { return nil }
    }

    var buffer = Data()
    while true {
        let chunk = output.fileHandleForReading.availableData
        if chunk.isEmpty { return nil }  // the tool exited or timed out
        buffer.append(chunk)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            guard let d = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  (d["id"] as? NSNumber)?.intValue == 2 else { continue }
            return (d["result"] as? [String: Any])?["rateLimits"] as? [String: Any]
        }
    }
}

// MARK: - Claude (live)

/// Claude Code's current login token, read through macOS's own `security` tool, the same
/// way Claude Code reads it. Returns nil when there is none or it has expired: Sessionbar
/// never refreshes or stores the token, since refreshing would sign Claude Code out.
/// Why the last Claude lookup produced nothing, for `--print`. Never contains the token.
var claudeUsageNote: String?

private func claudeAccessToken() -> String? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    process.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { claudeUsageNote = "could not run the security tool"; return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
        claudeUsageNote = "the Keychain gave no Claude Code login (security exit \(process.terminationStatus))"
        return nil
    }
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let oauth = root["claudeAiOauth"] as? [String: Any],
          let token = oauth["accessToken"] as? String, !token.isEmpty
    else {
        // Describe the shape only (field names, size), never the contents.
        let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let shape = parsed.map { root in
            "fields: " + root.keys.sorted().map { k in
                (root[k] as? [String: Any]).map { "\(k){\($0.keys.sorted().joined(separator: ","))}" } ?? k
            }.joined(separator: ", ")
        } ?? "not JSON, \(data.count) bytes, hex-looking: \(data.prefix(64).allSatisfy { "0123456789abcdefABCDEF\n".utf8.contains($0) })"
        claudeUsageNote = "the Keychain entry is not in the expected format (\(shape))"
        return nil
    }
    let expires = num(oauth["expiresAt"])  // ms
    if expires > 0 && expires < Date().timeIntervalSince1970 * 1000 {
        claudeUsageNote = "the Claude Code login has expired; it renews when Claude Code next runs"
        return nil
    }
    return token
}

private let isoFormats: [ISO8601DateFormatter] = {
    let options: [ISO8601DateFormatter.Options] = [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]]
    return options.map {
        let f = ISO8601DateFormatter()
        f.formatOptions = $0
        return f
    }
}()

/// Asks the service behind Claude Code's /usage screen for the account's limits. This is
/// not a public API: it can change or stop working without notice. Blocks; call it off the
/// main thread.
private func fetchClaudeUsage() -> Usage? {
    guard let token = claudeAccessToken(), let url = URL(string: "https://api.anthropic.com/api/oauth/usage") else { return nil }
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    var body: Data?
    var failure = "no response"
    let done = DispatchSemaphore(value: 0)
    URLSession(configuration: .ephemeral).dataTask(with: request) { data, response, error in
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 200 { body = data }
        else { failure = status.map { "the usage service answered HTTP \($0)" } ?? "network error: \(error?.localizedDescription ?? "unknown")" }
        done.signal()
    }.resume()
    done.wait()
    guard let body else { claudeUsageNote = failure; return nil }
    guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
        claudeUsageNote = "the usage service's answer was not understood"
        return nil
    }

    guard let usage = claudeUsage(fromResponse: root) else {
        claudeUsageNote = "the answer had no limits in it (fields: \(root.keys.sorted().joined(separator: ", ")))"
        return nil
    }
    claudeUsageNote = nil
    return usage
}

/// Turns the usage service's answer into limits. `utilization` is percent used.
func claudeUsage(fromResponse root: [String: Any], now: Date = Date()) -> Usage? {
    func w(_ key: String) -> UsageWindow? {
        guard let d = root[key] as? [String: Any], d["utilization"] is NSNumber else { return nil }
        let resets = (d["resets_at"] as? String).flatMap { s in isoFormats.lazy.compactMap { $0.date(from: s) }.first }
        if let resets, resets < now { return UsageWindow(left: 100, resets: nil) }
        return UsageWindow(left: min(100, max(0, 100 - num(d["utilization"]))), resets: resets)
    }
    let five = w("five_hour"), week = w("seven_day")
    if five == nil && week == nil { return nil }
    return Usage(source: .claude, fiveHour: five, week: week, updated: now)
}

/// Turns the Codex tool's `rateLimits` answer into limits. "primary" is the 5-hour window
/// and "secondary" the weekly one; `usedPercent` is percent used.
func chatGPTUsage(fromLimits limits: [String: Any], now: Date = Date()) -> Usage? {
    func w(_ key: String) -> UsageWindow? {
        guard let d = limits[key] as? [String: Any], d["usedPercent"] is NSNumber else { return nil }
        let resets = num(d["resetsAt"])
        if resets > 0 && resets < now.timeIntervalSince1970 { return UsageWindow(left: 100, resets: nil) }
        return UsageWindow(left: min(100, max(0, 100 - num(d["usedPercent"]))),
                           resets: resets > 0 ? Date(timeIntervalSince1970: resets) : nil)
    }
    if w("primary") == nil && w("secondary") == nil { return nil }
    return Usage(source: .chatGPT, fiveHour: w("primary"), week: w("secondary"), updated: now)
}

private func fetchChatGPTUsage() -> Usage? {
    guard let binary = codexBinary(), let limits = fetchChatGPTLimits(binary) else { return nil }
    return chatGPTUsage(fromLimits: limits)
}

// MARK: - Live figures, cached

private var live: [Source: Usage] = [:]
private var fetchedAt: [Source: Date] = [:]
private var fetching: Set<Source> = []

/// Fetches each enabled app's limits in the background if its last attempt is older than
/// `maxAge`, calling `done` on the main thread after each one. A failed fetch keeps the
/// previous figures, which dim in the panel once they are stale.
func refreshLiveUsage(maxAge: TimeInterval, done: @escaping () -> Void) {
    for source in [Source.claude, .chatGPT] where source.isEnabled && !fetching.contains(source)
        && Date().timeIntervalSince(fetchedAt[source] ?? .distantPast) > maxAge {
        fetching.insert(source)
        DispatchQueue.global(qos: .utility).async {
            let usage = source == .claude ? fetchClaudeUsage() : fetchChatGPTUsage()
            DispatchQueue.main.async {
                fetching.remove(source)
                fetchedAt[source] = Date()
                if let usage { live[source] = usage }
                done()
            }
        }
    }
}

/// True while a fetch started by `refreshLiveUsage` is still under way.
var isFetchingUsage: Bool { !fetching.isEmpty }

func loadUsages() -> [Usage] {
    // Claude: the live figures, else whatever the optional status line script saved.
    [Source.claude.isEnabled ? live[.claude] ?? loadClaudeUsage() : nil,
     Source.chatGPT.isEnabled ? live[.chatGPT] : nil].compactMap { $0 }
}

func until(_ date: Date) -> String {
    let s = max(0, Int(date.timeIntervalSinceNow))
    if s < 3600 { return "\(max(1, s / 60))m" }
    if s < 86400 { return "\(s / 3600)h \(s % 3600 / 60)m" }
    return "\(s / 86400)d \(s % 86400 / 3600)h"
}
