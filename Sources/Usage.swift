// Subscription limits (5-hour and weekly) of both apps, always asked live:
//  - Claude: from the service behind Claude Code's /usage screen, using Claude Code's own
//    login from the Keychain.
//  - ChatGPT: from the Codex tool that ships inside the ChatGPT app.
// Figures are never guessed or kept past a failed lookup for long: when an app's limits
// cannot be read, its row says so instead of showing numbers that may be wrong.
import Foundation

struct UsageWindow: Equatable {
    let left: Double   // percent remaining, 0–100
    let resets: Date?
}

struct Usage: Equatable {
    let source: Source
    let fiveHour: UsageWindow?
    let week: UsageWindow?
    let updated: Date
    /// Set instead of figures when the limits could not be read: a short hint for the panel.
    var problem: String? = nil

    /// Older than one missed refresh: the row dims.
    var isStale: Bool { Date().timeIntervalSince(updated) > 6 * 60 }
}

/// Why a lookup failed: `hint` is shown in the panel, `detail` by `--print`. Neither ever
/// contains a credential.
struct UsageFailure: Equatable {
    let hint: String
    let detail: String
    /// How long the last figures may still be shown (dimmed) after this failure.
    var grace: TimeInterval = usageGrace
    /// Do not ask again before this many seconds have passed (the service said so).
    var retryAfter: TimeInterval = 0
}

/// What one lookup produced. Built off the main thread, applied on it.
private struct Fetched {
    var usage: Usage?
    var failure: UsageFailure?
    var loginExpires: Date?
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

// MARK: - Claude

/// The Terminal command that signs Claude Code in, for the panel's "copy" button.
let claudeSignInCommand = #""$(ls -d ~/Library/Application\ Support/Claude/claude-code/*/*/claude.app/Contents/MacOS/claude | tail -1)" auth login"#

let signInHint = "Sign in to see limits"

/// The Claude Code command-line tool: the newest one inside the Claude desktop app's
/// support folder, or one installed separately.
private func claudeTool() -> String? {
    let fm = FileManager.default
    let home = fm.homeDirectoryForCurrentUser
    let root = home.appendingPathComponent("Library/Application Support/Claude/claude-code")
    var found: [(Date, String)] = []
    for a in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
        for b in (try? fm.contentsOfDirectory(at: a, includingPropertiesForKeys: nil)) ?? [] {
            let exe = b.appendingPathComponent("claude.app/Contents/MacOS/claude")
            guard fm.isExecutableFile(atPath: exe.path) else { continue }
            let date = (try? exe.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            found.append((date ?? .distantPast, exe.path))
        }
    }
    if let newest = found.max(by: { $0.0 < $1.0 }) { return newest.1 }
    return ["\(home.path)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        .first { fm.isExecutableFile(atPath: $0) }
}

/// Runs a tool and returns its output, or nil if it failed or ran past `timeout` seconds.
func runTool(_ path: String, _ arguments: [String], timeout: TimeInterval = 15, directory: URL? = nil) -> Data? {
    let process = Process()
    process.currentDirectoryURL = directory
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if process.isRunning { process.terminate() } }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? data : nil
}

enum Login {
    case ok(token: String, expires: Date?)
    case expired
    case missing(UsageFailure)
}

/// Claude Code's login, read through macOS's own `security` tool, the same way Claude Code
/// reads it. Sessionbar never refreshes or stores the token itself.
private func claudeLogin() -> Login {
    guard let data = runTool("/usr/bin/security", ["find-generic-password", "-s", "Claude Code-credentials", "-w"]) else {
        return .missing(UsageFailure(hint: signInHint, detail: "the Keychain has no Claude Code login"))
    }
    return claudeLogin(fromKeychain: data)
}

/// Reads the login out of the Keychain entry's contents.
private func claudeLogin(fromKeychain data: Data, now: Date = Date()) -> Login {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let oauth = root["claudeAiOauth"] as? [String: Any],
          let token = oauth["accessToken"] as? String, !token.isEmpty
    else {
        // The entry exists but holds no Claude account login (only connector logins, say).
        return .missing(UsageFailure(hint: signInHint, detail: "the Keychain entry holds no Claude account login"))
    }
    let ms = num(oauth["expiresAt"])
    let expires = ms > 0 ? Date(timeIntervalSince1970: ms / 1000) : nil
    if let expires, expires < now { return .expired }
    return .ok(token: token, expires: expires)
}

/// Whether the Keychain contents hold a usable login, for the self-test: "ok", "expired"
/// or "missing".
func claudeLoginState(fromKeychain data: Data, now: Date) -> String {
    switch claudeLogin(fromKeychain: data, now: now) {
    case .ok: return "ok"
    case .expired: return "expired"
    case .missing: return "missing"
    }
}

let isoFormats: [ISO8601DateFormatter] = {
    let options: [ISO8601DateFormatter.Options] = [[.withInternetDateTime, .withFractionalSeconds], [.withInternetDateTime]]
    return options.map {
        let f = ISO8601DateFormatter()
        f.formatOptions = $0
        return f
    }
}()

private var lastRenewal = Date.distantPast  // touched only by the Claude lookup, one at a time

/// Asks the service behind Claude Code's /usage screen for the account's limits. This is
/// not a public API: it can change or stop working without notice. Blocks; call it off the
/// main thread.
private func fetchClaudeUsage() -> Fetched {
    var login = claudeDesktopLogin()
    if case .ok = login {} else { login = claudeLogin() }
    if case .expired = login, Date().timeIntervalSince(lastRenewal) > 600, let tool = claudeTool() {
        // An expired login is Claude Code's to renew, and it only does so when it has a
        // request to make ("auth status" does not). So ask it one tiny question, in an empty
        // folder, saving nothing, then look again. Best effort, at most every 10 minutes;
        // a renewed login lasts about 8 hours.
        lastRenewal = Date()
        _ = runTool(tool, ["-p", "Reply with the single word ok", "--model", "haiku",
                           "--no-session-persistence", "--tools", ""],
                    timeout: 60, directory: FileManager.default.temporaryDirectory)
        login = claudeLogin()
    }
    let token: String, expires: Date?
    switch login {
    case .missing(let failure): return Fetched(failure: failure)
    case .expired:
        return Fetched(failure: UsageFailure(hint: "Sign-in expired · sign in again",
                                             detail: "the Claude Code login has expired"))
    case .ok(let t, let e): (token, expires) = (t, e)
    }

    guard let url = URL(string: "https://api.anthropic.com/api/oauth/usage") else { return Fetched() }
    var request = URLRequest(url: url, timeoutInterval: 15)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    var body: Data?
    var status: Int?
    var retryAfter: TimeInterval = 0
    var networkError = "no response"
    let done = DispatchSemaphore(value: 0)
    URLSession(configuration: .ephemeral).dataTask(with: request) { data, response, error in
        let http = response as? HTTPURLResponse
        status = http?.statusCode
        retryAfter = http?.value(forHTTPHeaderField: "Retry-After").flatMap(TimeInterval.init) ?? 0
        if status == 200 { body = data }
        if let error { networkError = error.localizedDescription }
        done.signal()
    }.resume()
    done.wait()

    if status == 401 || status == 403 {
        return Fetched(failure: UsageFailure(hint: "Sign-in no longer valid · sign in again",
                                             detail: "the usage service refused the login (HTTP \(status!))"), loginExpires: expires)
    }
    if status == 429 {
        // Asked too often. Wait as long as the service says (at least 5 minutes, at most an
        // hour), and keep the last figures, dimmed, a little longer meanwhile.
        return Fetched(failure: UsageFailure(hint: "Limits unavailable right now",
                                             detail: "the usage service is rate limiting (HTTP 429)",
                                             grace: 15 * 60, retryAfter: min(3600, max(300, retryAfter))),
                       loginExpires: expires)
    }
    guard let body else {
        let detail = status.map { "the usage service answered HTTP \($0)" } ?? "network error: \(networkError)"
        return Fetched(failure: UsageFailure(hint: "Limits unavailable right now", detail: detail), loginExpires: expires)
    }
    guard let root = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
          let usage = claudeUsage(fromResponse: root)
    else {
        return Fetched(failure: UsageFailure(hint: "Limits unavailable right now",
                                             detail: "the usage service's answer had no limits in it"), loginExpires: expires)
    }
    return Fetched(usage: usage, loginExpires: expires)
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

/// Turns the Codex tool's `rateLimits` answer into limits; `usedPercent` is percent used.
/// The short window is shown as "5h" and the long one as "Week". They are told apart by
/// their length when the answer gives it, else by position (primary, then secondary).
func chatGPTUsage(fromLimits limits: [String: Any], now: Date = Date()) -> Usage? {
    func w(_ d: [String: Any]?) -> UsageWindow? {
        guard let d, d["usedPercent"] is NSNumber else { return nil }
        let resets = num(d["resetsAt"])
        if resets > 0 && resets < now.timeIntervalSince1970 { return UsageWindow(left: 100, resets: nil) }
        return UsageWindow(left: min(100, max(0, 100 - num(d["usedPercent"]))),
                           resets: resets > 0 ? Date(timeIntervalSince1970: resets) : nil)
    }
    var short = limits["primary"] as? [String: Any], long = limits["secondary"] as? [String: Any]
    let day = 1440.0
    let a = num(short?["windowDurationMins"]), b = num(long?["windowDurationMins"])
    if (a >= day && long == nil) || (b > 0 && b < day && short == nil) || (a >= day && b > 0 && b < day) {
        swap(&short, &long)
    }
    if w(short) == nil && w(long) == nil { return nil }
    return Usage(source: .chatGPT, fiveHour: w(short), week: w(long), updated: now)
}

private func fetchChatGPTUsage() -> Fetched {
    // No ChatGPT app and no Codex tool: nothing to show, and nothing wrong.
    guard let binary = codexBinary() else { return Fetched() }
    guard let limits = fetchChatGPTLimits(binary), let usage = chatGPTUsage(fromLimits: limits) else {
        return Fetched(failure: UsageFailure(hint: "Limits unavailable · is ChatGPT signed in?",
                                             detail: "ChatGPT's Codex tool gave no limits"))
    }
    return Fetched(usage: usage)
}

// MARK: - Live figures, cached (main thread only)

private var live: [Source: Usage] = [:]
private var failures: [Source: UsageFailure] = [:]
private var fetchedAt: [Source: Date] = [:]
private var fetching: Set<Source> = []
private var notBefore: [Source: Date] = [:]
private(set) var claudeLoginExpires: Date?

/// How long figures may still be shown after a lookup has failed.
let usageGrace: TimeInterval = 5 * 60

/// Fetches each enabled app's limits in the background if its last attempt is older than
/// `maxAge`, calling `done` on the main thread after each one.
func refreshLiveUsage(maxAge: TimeInterval, done: @escaping () -> Void) {
    for source in [Source.claude, .chatGPT] where source.isEnabled && !fetching.contains(source)
        && Date().timeIntervalSince(fetchedAt[source] ?? .distantPast) > maxAge
        && Date() >= (notBefore[source] ?? .distantPast) {
        fetching.insert(source)
        DispatchQueue.global(qos: .utility).async {
            let fetched = source == .claude ? fetchClaudeUsage() : fetchChatGPTUsage()
            DispatchQueue.main.async {
                fetching.remove(source)
                fetchedAt[source] = Date()
                failures[source] = fetched.failure
                notBefore[source] = fetched.failure.map { Date().addingTimeInterval($0.retryAfter) }
                if let usage = fetched.usage { live[source] = usage }
                else if fetched.failure == nil { live[source] = nil }
                if source == .claude { claudeLoginExpires = fetched.loginExpires }
                done()
            }
        }
    }
}

/// True while the sign-in started from the panel is waiting for the browser.
private(set) var claudeSignInRunning = false

/// Whether the panel can offer a Sign in button: it needs the Claude Code tool.
var canSignInClaude: Bool { claudeTool() != nil }

/// Signs Claude Code in the way its own command does: the tool opens the browser, the
/// person approves there, and the tool saves the login in the Keychain. Sessionbar never
/// sees the login. Gives up after five minutes. `changed` runs when the state changes.
func startClaudeSignIn(changed: @escaping () -> Void) {
    guard !claudeSignInRunning, let tool = claudeTool() else { return }
    claudeSignInRunning = true
    changed()
    DispatchQueue.global(qos: .userInitiated).async {
        _ = runTool(tool, ["auth", "login", "--claudeai"], timeout: 300, directory: FileManager.default.temporaryDirectory)
        DispatchQueue.main.async {
            claudeSignInRunning = false
            fetchedAt[.claude] = nil
            notBefore[.claude] = nil
            changed()
            refreshLiveUsage(maxAge: 0, done: changed)
        }
    }
}

/// True while a fetch started by `refreshLiveUsage` is still under way.
var isFetchingUsage: Bool { !fetching.isEmpty }

/// Why an app's last lookup failed, for `--print`.
func usageFailure(_ source: Source) -> UsageFailure? { failures[source] }

/// What the panel shows for one app, from its last figures and last failure: figures while
/// they are current, a hint once a failed lookup has made them older than `grace`.
func shownUsage(_ source: Source, figures: Usage?, failure: UsageFailure?, now: Date = Date()) -> Usage? {
    guard let failure else { return figures }
    if let figures, now.timeIntervalSince(figures.updated) < failure.grace { return figures }
    return Usage(source: source, fiveHour: nil, week: nil, updated: now, problem: failure.hint)
}

func loadUsages() -> [Usage] {
    [Source.claude, .chatGPT].compactMap { source in
        source.isEnabled ? shownUsage(source, figures: live[source], failure: failures[source]) : nil
    }
}

func until(_ date: Date) -> String {
    let s = max(0, Int(date.timeIntervalSinceNow))
    if s < 3600 { return "\(max(1, s / 60))m" }
    if s < 86400 { return "\(s / 3600)h \(s % 3600 / 60)m" }
    return "\(s / 86400)d \(s % 86400 / 3600)h"
}
