// Sessionbar — your most recently used Claude and ChatGPT coding sessions, one click away
// in the menu bar. Reads both desktop apps' session records (read-only) and opens a
// session in its app with a deep link when you pick it.
import AppKit
import ServiceManagement
import SwiftUI

let refreshSeconds = 5.0
let cornerRadius: CGFloat = 18

final class Panel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// A stretchable rounded-rectangle mask, so the blurred backdrop gets round corners.
func roundedMask(_ r: CGFloat) -> NSImage {
    let side = r * 2 + 1
    let img = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
        NSColor.black.setFill()
        NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r).fill()
        return true
    }
    img.capInsets = NSEdgeInsets(top: r, left: r, bottom: r, right: r)
    img.resizingMode = .stretch
    return img
}

final class App: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let store = Store()
    let badge = NSView(frame: NSRect(x: 0, y: 0, width: 7, height: 7))
    var panel: Panel!
    var timer: Timer?
    var monitors: [Any] = []
    let displayAwake = DisplayAwake()
    let popups = DonePopups()
    var known: [String: Session] = [:]    // every session seen, as last seen, for the popup
    var previousWorking: Set<String> = []
    var top: CGFloat = 0     // screen y of the panel's top edge
    var left: CGFloat = 0
    var height: CGFloat = 420

    func applicationDidFinishLaunching(_ n: Notification) {
        if let b = item.button {
            b.image = spark
            b.target = self
            b.action = #selector(toggle)
            b.sendAction(on: [.leftMouseDown])
            badge.wantsLayer = true
            badge.layer?.cornerRadius = 3.5
            badge.isHidden = true
            b.addSubview(badge)
        }

        let blur = NSVisualEffectView()
        blur.material = .popover
        blur.blendingMode = .behindWindow
        blur.state = .active
        blur.maskImage = roundedMask(cornerRadius)
        let host = NSHostingView(rootView: PanelView(store: store))
        host.sizingOptions = []
        host.frame = blur.bounds
        host.autoresizingMask = [.width, .height]
        blur.addSubview(host)

        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: panelWidth, height: height),
                      styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = blur
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.delegate = self

        store.open = { [weak self] s in self?.open(s) }
        store.openApp = { [weak self] source in self?.openApp(source) }
        store.setEnabled = { [weak self] source, on in
            source.isEnabled = on
            self?.refresh()
        }
        store.setLaunchAtLogin = { [weak self] on in self?.setLaunchAtLogin(on) }
        store.awakeAll = UserDefaults.standard.bool(forKey: "awakeAll")
        store.notifyAll = UserDefaults.standard.bool(forKey: "notifyAll")
        store.setWatch = { [weak self] awake, notify in
            UserDefaults.standard.set(awake, forKey: "awakeAll")
            UserDefaults.standard.set(notify, forKey: "notifyAll")
            self?.store.awakeAll = awake
            self?.store.notifyAll = notify
            self?.watch()
        }
        store.setAppearance = { [weak self] choice in
            UserDefaults.standard.set(choice, forKey: "appearance")
            self?.applyAppearance()
        }
        applyAppearance()
        store.onHeight = { [weak self] h in
            DispatchQueue.main.async { self?.resize(to: h) }
        }

        refresh()
        timer = Timer(timeInterval: refreshSeconds, repeats: true) { [weak self] _ in self?.refresh() }
        RunLoop.main.add(timer!, forMode: .common)

        if CommandLine.arguments.contains("--open") {  // debug: open the panel right away
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.show() }
        }
    }

    func refresh() {
        store.enabled = [.claude: Source.claude.isEnabled, .chatGPT: Source.chatGPT.isEnabled]
        store.sessions = loadSessions()
        store.usages = loadUsages()
        // Live figures: every 5 minutes in the background, every minute while open.
        refreshLiveUsage(maxAge: panel?.isVisible == true ? 60 : 300) { [weak self] in
            self?.store.usages = loadUsages()
        }
        updateBadge()
        watch()
    }

    /// Applies the header's switches: holds the display awake while a session is working,
    /// and announces sessions that have just stopped.
    func watch() {
        for s in store.sessions { known[s.id] = s }
        let working = Set(store.sessions.filter { $0.status == .working }.map(\.id))
        let out = watchOutcome(working: working, previous: previousWorking, awake: store.awakeAll, notify: store.notifyAll)
        previousWorking = working
        displayAwake.set(out.holdDisplay)
        for id in out.finished {
            guard let s = known[id] else { continue }
            popups.show(s, needsYou: s.status == .needsYou) { [weak self] in self?.open(s) }
        }
        let listed = Set(store.sessions.map(\.id))
        known = known.filter { listed.contains($0.key) }
    }

    /// One small dot on the icon: amber if a session waits on you, else pulsing green while
    /// one is working, else blue for unread.
    func updateBadge() {
        guard let b = item.button, let layer = badge.layer else { return }
        let has = { (st: Status) in self.store.sessions.contains { $0.status == st } }
        let color: NSColor? = has(.needsYou) ? NSColor(srgbRed: 0.96, green: 0.69, blue: 0.22, alpha: 1)
            : has(.working) ? .systemGreen : has(.unread) ? .systemBlue : nil
        badge.isHidden = color == nil
        layer.backgroundColor = color?.cgColor
        badge.frame.origin = NSPoint(x: b.bounds.midX + 4.5,
                                     y: b.isFlipped ? b.bounds.midY - 9.5 : b.bounds.midY + 2.5)
        let pulsing = has(.working) && !has(.needsYou)
        if pulsing && layer.animation(forKey: "pulse") == nil {
            let a = CABasicAnimation(keyPath: "opacity")
            a.fromValue = 1.0
            a.toValue = 0.25
            a.duration = 0.9
            a.autoreverses = true
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(a, forKey: "pulse")
        } else if !pulsing {
            layer.removeAnimation(forKey: "pulse")
        }
    }

    // MARK: Showing and hiding

    @objc func toggle() { panel.isVisible ? hide() : show() }

    /// Dark or light as chosen in the panel, or the system's when nothing was chosen.
    func applyAppearance() {
        let choice = UserDefaults.standard.string(forKey: "appearance")
        panel.appearance = choice == "dark" ? NSAppearance(named: .darkAqua)
            : choice == "light" ? NSAppearance(named: .aqua) : nil
        store.followsSystem = panel.appearance == nil
        store.dark = panel.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    func show() {
        refresh()
        // Opening the panel always asks for fresh limits, unless they are seconds old.
        refreshLiveUsage(maxAge: 15) { [weak self] in self?.store.usages = loadUsages() }
        applyAppearance()
        store.launchAtLogin = SMAppService.mainApp.status == .enabled
        guard let bw = item.button?.window else { return }
        let screen = bw.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        top = bw.frame.minY - 5
        left = min(max(bw.frame.midX - panelWidth / 2, screen.minX + 8), screen.maxX - panelWidth - 8)
        store.shown = false
        resize(to: height)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { $0.duration = 0.14; panel.animator().alphaValue = 1 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { self.store.shown = true }

        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.hide() },
            NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.key(e) ?? e },
        ].compactMap { $0 }
    }

    func hide() {
        guard panel.isVisible else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.1; panel.animator().alphaValue = 0 }) {
            self.panel.orderOut(nil)
            self.store.shown = false
            self.store.query = ""
            self.store.searchOpen = false
            self.store.selection = nil
        }
    }

    func windowDidResignKey(_ n: Notification) { hide() }

    func resize(to h: CGFloat) {
        guard h > 0 else { return }
        height = h
        let frame = NSRect(x: left, y: top - h, width: panelWidth, height: h)
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
        }
    }

    // MARK: Keyboard

    func key(_ e: NSEvent) -> NSEvent? {
        let v = store.visible
        switch e.keyCode {
        case 53:  // esc: leave search first, then close
            if store.searchOpen || !store.query.isEmpty { store.query = ""; store.searchOpen = false } else { hide() }
            return nil
        case 125: store.move(1); return nil
        case 126: store.move(-1); return nil
        case 36, 76:
            if let s = v.first(where: { $0.id == store.selection }) ?? v.first { open(s) }
            return nil
        case 51:
            if !store.query.isEmpty { store.query.removeLast() }
            return nil
        default: break
        }
        guard let ch = e.charactersIgnoringModifiers, ch.count == 1 else { return e }
        if e.modifierFlags.contains(.command) {
            if let n = Int(ch), n >= 1, n <= v.count { open(v[n - 1]); return nil }
            if ch == "k" || ch == "f" {
                store.searchOpen.toggle()
                if !store.searchOpen { store.query = "" }
                return nil
            }
            if ch == "q" { NSApp.terminate(nil); return nil }
            return e
        }
        // Anything printable goes into the search.
        if e.modifierFlags.intersection([.control, .option]).isEmpty,
           let u = ch.unicodeScalars.first, u.value >= 32, u.value != 127, u.value < 0xF700 {
            store.query += e.characters ?? ch
            store.selection = nil
            return nil
        }
        return e
    }

    // MARK: Actions

    func open(_ s: Session) {
        hide()
        if let url = s.source.link(s.id) { NSWorkspace.shared.open(url) }
    }

    func openApp(_ source: Source) {
        hide()
        guard let app = source.appURL else { return }
        NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Launch at login: \(error.localizedDescription)")
        }
        store.launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

// Writing to a helper tool that has already exited must fail quietly, not end the app.
signal(SIGPIPE, SIG_IGN)

if CommandLine.arguments.contains("--self-test") { exit(runSelfTest() ? 0 : 1) }

if CommandLine.arguments.contains("--print") {
    for s in loadSessions() {
        print("\(s.status.dot) \(s.source.rawValue) | \(s.title) | \(s.folder) | \(s.branch ?? "-") | \(s.model) | \(ago(s.lastTouched)) | \(s.id)")
    }
    if CommandLine.arguments.contains("--chatgpt") {
        print("ChatGPT sessions on their own:")
        for s in loadChatGPTSessions() {
            print("\(s.status.dot) \(s.title) | \(s.folder) | \(s.branch ?? "-") | \(s.model) | \(ago(s.lastTouched)) | \(s.id)")
        }
    }
    refreshLiveUsage(maxAge: 0) {}  // asynchronous: wait for it here
    while isFetchingUsage { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    for source in [Source.claude, .chatGPT] {
        if let f = usageFailure(source) { print("\(source.rawValue) usage: unavailable, \(f.detail)") }
    }
    if let expires = claudeLoginExpires {
        print("Claude usage login: valid for another \(until(expires))")
    }
    for u in loadUsages() where u.problem == nil {
        print("\(u.source.rawValue) usage: 5h \(u.fiveHour?.left ?? -1)% left, week \(u.week?.left ?? -1)% left, updated \(ago(u.updated.timeIntervalSince1970 * 1000)) ago")
    }
    exit(0)
}

// Debug: show the "finished" popup with a made-up session and play its sound.
if CommandLine.arguments.contains("--demo-popup") {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let popups = DonePopups()
    if let s = sampleSessions().first(where: { $0.status == .working }) { popups.show(s, needsYou: false) {} }
    RunLoop.main.run(until: Date().addingTimeInterval(4))
    exit(0)
}

// Render the panel to a PNG without showing it (no blur behind it).
//   --snapshot <file.png> [--light] [--sample]
// --sample fills it with made-up sessions and usage: use it for anything that gets shared,
// such as the README screenshots (see Scripts/update-screenshots.sh).
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 1 {
    let args = CommandLine.arguments
    NSApplication.shared.appearance = NSAppearance(named: args.contains("--light") ? .aqua : .darkAqua)
    let store = Store()
    let sample = args.contains("--sample")
    store.sessions = sample ? sampleSessions() : loadSessions()
    if !sample {  // real data: fetch the live limits first, as the running app does
        refreshLiveUsage(maxAge: 0) {}
        while isFetchingUsage { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
    }
    store.usages = sample ? sampleUsages(signedOut: args.contains("--signed-out")) : loadUsages()
    store.dark = !args.contains("--light")
    if sample { store.notifyAll = true }  // show one switch on and one off
    store.shown = true
    let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    let host = NSHostingView(rootView: PanelView(store: store)
        .background(Color(nsColor: .windowBackgroundColor)).clipShape(shape))
    host.frame = NSRect(origin: .zero, size: host.fittingSize)
    let window = NSWindow(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = host
    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
    // Twice the point size, so the image is sharp on Retina displays.
    let size = host.bounds.size
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * 2, pixelsHigh: Int(size.height) * 2,
                                     bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { exit(1) }
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 1]))
    exit(0)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
