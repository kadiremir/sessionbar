// Session records: read (never written) from the Claude desktop app's own files.
import Foundation

let maxItems = 10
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

struct Session: Identifiable, Equatable {
    let id: String
    let title: String
    let folder: String
    let cwd: String
    let lastTouched: Double  // ms: last time you typed in it or opened it
    let status: Status
    let question: String?    // what it is waiting on you for, when known
    let model: String        // short label, e.g. "Opus 5.5"
    var branch: String?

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

func loadSessions() -> [Session] {
    let fm = FileManager.default
    guard let e = fm.enumerator(at: sessionsRoot, includingPropertiesForKeys: nil) else { return [] }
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
        out.append(Session(id: id, title: title, folder: folder, cwd: cwd,
                           lastTouched: max(userAt, focused, num(d["createdAt"])), status: status,
                           question: status == .needsYou ? question : nil,
                           model: modelLabel(d["model"] as? String), branch: nil))
    }
    var top = Array(out.sorted { $0.lastTouched > $1.lastTouched }.prefix(maxItems))
    for i in top.indices where top[i].hasFolder { top[i].branch = gitBranch(top[i].cwd) }
    return top
}

func ago(_ ms: Double) -> String {
    let s = Int(Date().timeIntervalSince1970 - ms / 1000)
    if s < 60 { return "now" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h" }
    return "\(s / 86400)d"
}
