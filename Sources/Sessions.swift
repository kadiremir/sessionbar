// Session records: read (never written) from the Claude desktop app's own files.
import AppKit

/// How many sessions the list holds. `--max <n>` overrides it, for debugging.
let maxItems: Int = {
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--max"), args.count > i + 1, let n = Int(args[i + 1]), n > 0 { return n }
    return 10
}()
let sessionsRoot = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent("Library/Application Support/Claude/claude-code-sessions")

enum Status: String {
    case working = "Working", needsYou = "Needs you", unread = "Done, unread", idle = "Idle"
    var dot: String {
        switch self {
        case .working: return "🟢"
        case .needsYou: return "🟡"
        case .unread: return "🔵"
        case .idle: return "⚪️"
        }
    }
}

/// The app a session belongs to.
enum Source: String {
    case claude = "Claude", chatGPT = "ChatGPT"

    var appURL: URL? {
        switch self {
        case .claude: return URL(string: "claude://").flatMap { NSWorkspace.shared.urlForApplication(toOpen: $0) }
        case .chatGPT: return NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
        }
    }

    /// Whether this app's sessions and usage are shown at all (a switch in the gear menu).
    /// A disabled app's data is not read.
    var isEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "show\(rawValue)") as? Bool ?? true }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: "show\(rawValue)") }
    }

    /// Deep link that opens one session in its app.
    func link(_ id: String) -> URL? {
        switch self {
        case .claude: return URL(string: "claude://claude.ai/epitaxy/\(id)")
        case .chatGPT: return URL(string: "codex://threads/\(id)")
        }
    }
}

struct Session: Identifiable, Equatable {
    let id: String
    let source: Source
    let title: String
    let folder: String
    let cwd: String
    let lastTouched: Double  // ms: last time you typed in it or opened it
    let status: Status
    let question: String?    // what it is waiting on you for, when known
    let model: String        // short label, e.g. "Opus 5.5"
    var branch: String?
    /// When its latest turn ended (ms), where the app records that; 0 where it does not.
    var turnEnded: Double = 0

    var hasFolder: Bool { folder != "No folder" && !cwd.isEmpty }
}

func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }

func text(_ v: Any?) -> String? {
    guard let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
    return s
}

/// "claude-opus-5-5" -> "Opus 5.5"
func modelLabel(_ raw: String?) -> String {
    guard let raw, raw.hasPrefix("claude-") else { return "" }
    let parts = raw.dropFirst(7).split(separator: "[")[0].split(separator: "-")
    guard let name = parts.first else { return "" }
    let version = parts.dropFirst().filter { $0.allSatisfy(\.isNumber) && $0.count < 3 }.joined(separator: ".")
    return (name.prefix(1).uppercased() + name.dropFirst() + " " + version).trimmingCharacters(in: .whitespaces)
}

/// Current branch of the repository containing `cwd`, read from .git/HEAD.
/// Skips folders macOS guards with a permission prompt (Desktop, Documents, …).
func gitBranch(_ cwd: String) -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let guarded = ["Desktop", "Documents", "Downloads", "Library"].map { "\(home)/\($0)/" } + ["/Volumes/"]
    guard cwd.hasPrefix(home + "/"), !guarded.contains(where: { (cwd + "/").hasPrefix($0) }) else { return nil }
    var dir = URL(fileURLWithPath: cwd)
    while dir.path.count > home.count {
        let dotGit = dir.appendingPathComponent(".git")
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir) {
            var gitDir = dotGit
            if !isDir.boolValue {  // a worktree: ".git" is a file pointing at the real git dir
                guard let s = try? String(contentsOf: dotGit, encoding: .utf8), s.hasPrefix("gitdir:") else { return nil }
                let p = s.dropFirst(7).trimmingCharacters(in: .whitespacesAndNewlines)
                gitDir = URL(fileURLWithPath: p, relativeTo: dir)
            }
            guard let head = try? String(contentsOf: gitDir.appendingPathComponent("HEAD"), encoding: .utf8) else { return nil }
            let h = head.trimmingCharacters(in: .whitespacesAndNewlines)
            return h.hasPrefix("ref: refs/heads/") ? String(h.dropFirst(16)) : String(h.prefix(7))
        }
        dir = dir.deletingLastPathComponent()
    }
    return nil
}

/// A session deleted in the Claude app loses its record file and an archived one is
/// flagged in it; either way it drops out here at the next refresh.
func loadClaudeSessions(root: URL = sessionsRoot) -> [Session] {
    let fm = FileManager.default
    guard let e = fm.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
    var out: [Session] = []
    for case let url as URL in e {
        let name = url.lastPathComponent
        guard name.hasPrefix("local_"), name.hasSuffix(".json"),
              let data = try? Data(contentsOf: url),
              let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = d["sessionId"] as? String
        else { continue }
        if (d["isArchived"] as? Bool) == true { continue }

        let userAt = num(d["latestUserFrameAt"])
        let turnEdge = num(d["lastTurnEdgeAt"])
        let focused = num(d["lastFocusedAt"])
        let wrap = d["turnWrapUp"] as? [String: Any]
        // needsUser is either a flag or the question itself, depending on the app version.
        let asked = text(wrap?["needsUser"])
        let needsUser = asked != nil || (wrap?["needsUser"] as? Bool) == true
            || (d["interruptedAwaitingPerson"] != nil && !(d["interruptedAwaitingPerson"] is NSNull))

        let status: Status
        let activity = num(d["lastActivityAt"])
        // Working: you wrote after the last turn ended, or activity kept coming after it
        // (a turn that paused on a question card and then went on).
        if userAt > turnEdge || activity > turnEdge + 2_000 { status = .working }
        else if needsUser && turnEdge > focused { status = .needsYou }
        else if turnEdge > focused + 30_000 { status = .unread } // finished after you last looked
        else { status = .idle }

        let cwd = (d["cwd"] as? String) ?? ""
        var folder = (cwd as NSString).lastPathComponent
        if cwd.contains("/scratch-workspaces/") || folder.isEmpty { folder = "No folder" }
        let title = text(d["title"]) ?? "Untitled"
        let question = asked ?? text((d["answerBox"] as? [String: Any])?["ask"])
        out.append(Session(id: id, source: .claude, title: title, folder: folder, cwd: cwd,
                           lastTouched: max(userAt, focused, num(d["createdAt"])), status: status,
                           question: status == .needsYou ? question : nil,
                           model: modelLabel(d["model"] as? String), branch: nil,
                           // The app stamps a "turn edge" when a turn starts (just before the
                           // user's message) and when it ends; only the latter is an ending.
                           turnEnded: turnEdge > userAt ? turnEdge : 0))
    }
    return Array(out.sorted { $0.lastTouched > $1.lastTouched }.prefix(maxItems))
}

/// The most recently used sessions of both apps, newest first.
func loadSessions() -> [Session] {
    let all = (Source.claude.isEnabled ? loadClaudeSessions() : [])
        + (Source.chatGPT.isEnabled ? loadChatGPTSessions() : [])
    var top = Array(all.sorted { $0.lastTouched > $1.lastTouched }.prefix(maxItems))
    for i in top.indices where top[i].hasFolder && top[i].branch == nil { top[i].branch = gitBranch(top[i].cwd) }
    return top
}

func ago(_ ms: Double) -> String {
    let s = Int(Date().timeIntervalSince1970 - ms / 1000)
    if s < 60 { return "now" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h" }
    return "\(s / 86400)d"
}
