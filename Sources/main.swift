// claude-macos-menubar — a menu-bar list of your most recently used Claude Code sessions.
// Reads the Claude desktop app's session records (read-only) and opens a session
// with its claude:// deep link when you click it.
import AppKit

let maxItems = 10
let refreshSeconds = 5.0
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

struct Session {
    let id: String
    let title: String
    let folder: String
    let lastTouched: Double  // ms: last time you typed in it or opened it
    let status: Status
}

func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }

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
        let needsUser = (wrap?["needsUser"] as? Bool) == true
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
        if cwd.contains("/scratch-workspaces/") { folder = "No folder" }
        let title = (d["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled"
        out.append(Session(id: id, title: title, folder: folder,
                           lastTouched: max(userAt, focused, num(d["createdAt"])), status: status))
    }
    return Array(out.sorted { $0.lastTouched > $1.lastTouched }.prefix(maxItems))
}

func ago(_ ms: Double) -> String {
    let s = Int(Date().timeIntervalSince1970 - ms / 1000)
    if s < 60 { return "now" }
    if s < 3600 { return "\(s / 60)m" }
    if s < 86400 { return "\(s / 3600)h" }
    return "\(s / 86400)d"
}

/// Menu-bar badge: an orange rounded square with a white ✳ (drawn here, not a logo file).
let badge: NSImage = {
    let size = NSSize(width: 18, height: 18)
    let img = NSImage(size: size, flipped: false) { rect in
        NSColor(srgbRed: 0.851, green: 0.467, blue: 0.341, alpha: 1).setFill()  // #D97757
        NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 4.5, yRadius: 4.5).fill()
        let glyph = NSAttributedString(string: "✳", attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .bold),
            .foregroundColor: NSColor.white,
        ])
        let g = glyph.size()
        glyph.draw(at: NSPoint(x: (rect.width - g.width) / 2, y: (rect.height - g.height) / 2))
        return true
    }
    img.isTemplate = false
    return img
}()

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    var timer: Timer?

    func applicationDidFinishLaunching(_ n: Notification) {
        menu.delegate = self
        item.menu = menu
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: refreshSeconds, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    func menuWillOpen(_ m: NSMenu) { refresh() }

    func refresh() {
        let sessions = loadSessions()
        let working = sessions.filter { $0.status == .working }.count
        let needsYou = sessions.filter { $0.status == .needsYou }.count
        let unread = sessions.filter { $0.status == .unread }.count
        var label = ""
        if working > 0 { label += " 🟢\(working)" }
        if needsYou > 0 { label += " 🟡\(needsYou)" }
        if unread > 0 { label += " 🔵\(unread)" }
        item.button?.image = badge
        item.button?.imagePosition = .imageLeading
        item.button?.title = label

        menu.removeAllItems()
        let header = NSMenuItem(title: "Recent Claude sessions", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        if sessions.isEmpty {
            let none = NSMenuItem(title: "No sessions found", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        }
        for (i, s) in sessions.enumerated() {
            let key = i < 9 ? String(i + 1) : (i == 9 ? "0" : "")
            let mi = NSMenuItem(title: "", action: #selector(open(_:)), keyEquivalent: key)
            mi.target = self
            mi.representedObject = s.id
            mi.toolTip = "\(s.status.rawValue) · \(s.folder)"
            let t = NSMutableAttributedString(
                string: "\(s.status.dot)  \(s.title)",
                attributes: [.font: NSFont.menuFont(ofSize: 0)])
            t.append(NSAttributedString(
                string: "   \(s.folder) · \(ago(s.lastTouched))",
                attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
            mi.attributedTitle = t
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        let legend = NSMenuItem(title: "🟢 working  🟡 needs you  🔵 done, unread  ⚪️ idle", action: nil, keyEquivalent: "")
        legend.isEnabled = false
        menu.addItem(legend)
        menu.addItem(NSMenuItem(title: "Quit Claude Menubar", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    @objc func open(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let url = URL(string: "claude://claude.ai/epitaxy/\(id)") else { return }
        NSWorkspace.shared.open(url)
    }
}

if CommandLine.arguments.contains("--print") {
    for s in loadSessions() { print("\(s.status.dot) \(s.title) | \(s.folder) | \(ago(s.lastTouched)) | \(s.id)") }
    exit(0)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
