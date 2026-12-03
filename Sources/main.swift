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

/// A round status dot drawn as an image, so it can be faded for blinking (emoji can't).
func dotImage(_ status: Status, faded: Bool = false) -> NSImage {
    let img = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
        let path = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
        let color: NSColor
        switch status {
        case .working: color = .systemGreen
        case .needsYou: color = .systemYellow
        case .unread: color = .systemBlue
        case .idle: color = .clear
        }
        color.withAlphaComponent(faded ? 0.2 : 1).setFill()
        path.fill()
        if status == .idle {
            NSColor.secondaryLabelColor.setStroke()
            path.lineWidth = 1
            path.stroke()
        }
        return true
    }
    return img
}

func dot(_ status: Status, faded: Bool = false, font: NSFont) -> NSAttributedString {
    let a = NSTextAttachment()
    a.image = dotImage(status, faded: faded)
    a.bounds = NSRect(x: 0, y: (font.capHeight - 10) / 2, width: 10, height: 10)
    return NSAttributedString(attachment: a)
}

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let menu = NSMenu()
    var timer: Timer?
    var blinkTimer: Timer?
    var blinkOn = true
    var sessions: [Session] = []
    var rows: [(NSMenuItem, Session)] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        menu.delegate = self
        item.menu = menu
        item.button?.image = badge
        item.button?.imagePosition = .imageLeading
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: refreshSeconds, repeats: true) { [weak self] _ in
            self?.refresh()
        }
        // Blink the green "working" dot; .common keeps it going while the menu is open.
        let blink = Timer(timeInterval: 0.6, repeats: true) { [weak self] _ in self?.blink() }
        RunLoop.main.add(blink, forMode: .common)
        blinkTimer = blink
    }

    func menuWillOpen(_ m: NSMenu) { refresh() }

    var anyWorking: Bool { sessions.contains { $0.status == .working } }

    func blink() {
        guard anyWorking else {
            if !blinkOn { blinkOn = true; drawTitle() }
            return
        }
        blinkOn.toggle()
        drawTitle()
        for (mi, s) in rows where s.status == .working { mi.attributedTitle = rowTitle(s) }
    }

    func drawTitle() {
        let font = NSFont.menuBarFont(ofSize: 0)
        let t = NSMutableAttributedString()
        for status in [Status.working, .needsYou, .unread] {
            let n = sessions.filter { $0.status == status }.count
            guard n > 0 else { continue }
            t.append(NSAttributedString(string: " ", attributes: [.font: font]))
            t.append(dot(status, faded: status == .working && !blinkOn, font: font))
            t.append(NSAttributedString(string: "\u{2009}\(n)", attributes: [.font: font]))
        }
        item.button?.attributedTitle = t
    }

    func rowTitle(_ s: Session) -> NSAttributedString {
        let font = NSFont.menuFont(ofSize: 0)
        let t = NSMutableAttributedString(attributedString:
            dot(s.status, faded: s.status == .working && !blinkOn, font: font))
        t.append(NSAttributedString(string: "  \(s.title)", attributes: [.font: font]))
        t.append(NSAttributedString(
            string: "   \(s.folder) · \(ago(s.lastTouched))",
            attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        return t
    }

    func refresh() {
        sessions = loadSessions()
        drawTitle()

        menu.removeAllItems()
        rows = []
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
            mi.attributedTitle = rowTitle(s)
            menu.addItem(mi)
            rows.append((mi, s))
        }
        menu.addItem(.separator())
        let legendFont = NSFont.menuFont(ofSize: 11)
        let legend = NSMutableAttributedString()
        for status in [Status.working, .needsYou, .unread, .idle] {
            legend.append(dot(status, font: legendFont))
            legend.append(NSAttributedString(string: " \(status.rawValue.lowercased())   ",
                attributes: [.font: legendFont, .foregroundColor: NSColor.secondaryLabelColor]))
        }
        let legendItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        legendItem.attributedTitle = legend
        legendItem.isEnabled = false
        menu.addItem(legendItem)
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
