// Sessionbar — your most recently used Claude and ChatGPT coding sessions, one click away
// in the menu bar. Reads both desktop apps' session records (read-only) and opens a
// session in its app with a deep link when you pick it.
import AppKit
import ServiceManagement
import SwiftUI
import os

let refreshSeconds = 5.0
let cornerRadius: CGFloat = 18

/// Session records are read on this queue, one read at a time.
let sessionLoader = DispatchQueue(label: "sessionbar.sessions", qos: .userInitiated)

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
    var loading = false
    var closing = 0  // counts hides, so a late close does not shut a reopened panel
    let displayAwake = DisplayAwake()
    let popups = DonePopups()
    var known: [String: Session] = [:]    // every session seen, as last seen, for the popup
    var watchState = WatchState(since: Date().timeIntervalSince1970 * 1000)
    var top: CGFloat = 0     // screen y of the panel's top edge
    var left: CGFloat = 0
    var height: CGFloat = 420

    func applicationDidFinishLaunching(_ n: Notification) {
        onUsageChanged = { [weak self] in self?.store.usages = loadUsages() }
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

        if let i = CommandLine.arguments.firstIndex(of: "--verify-panel") {  // see verifyPanel
            let path = CommandLine.arguments.count > i + 1 ? CommandLine.arguments[i + 1] : nil
            // From a timer, not the main queue: the checks wait on work that arrives on that queue.
            Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in self.verifyPanel(snapshot: path) }
        }
        if CommandLine.arguments.contains("--open") {  // debug: open the panel right away
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.show() }
        }
    }

    func refresh() {
        store.enabled = [.claude: Source.claude.isEnabled, .chatGPT: Source.chatGPT.isEnabled]
        store.usages = loadUsages()
        // Live figures: every 5 minutes in the background, every 2 minutes while open. Asking
        // much more often gets Claude's usage service to refuse for a while.
        refreshLiveUsage(maxAge: panel?.isVisible == true ? 120 : 300) { [weak self] in
            self?.store.usages = loadUsages()
        }
        // Both apps' records are read off the main thread, one read at a time, so a long
        // history never makes the menu bar stutter.
        guard !loading else { return }
        loading = true
        sessionLoader.async { [weak self] in
            let sessions = loadSessions()
            DispatchQueue.main.async {
                guard let self else { return }
                self.loading = false
                if self.store.sessions != sessions { self.store.sessions = sessions }
                self.updateBadge()
                self.watch()
            }
        }
    }

    /// Applies the header's switches: holds the display awake while a session is working,
    /// and announces sessions that have just stopped.
    func watch() {
        for s in store.sessions { known[s.id] = s }
        let seen = store.sessions.map { Watched(id: $0.id, working: $0.status == .working, turnEnded: $0.turnEnded) }
        let out = watchOutcome(seen, state: watchState, now: Date().timeIntervalSince1970 * 1000, awake: store.awakeAll, notify: store.notifyAll)
        if out.state.working != watchState.working || !out.finished.isEmpty {
            watchLog.notice("Working \(self.watchState.working.count) -> \(out.state.working.count), announcing \(out.finished.count), bell \(self.store.notifyAll), cup \(self.store.awakeAll)")
        }
        watchState = out.state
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
        // Opening the panel asks for fresh limits, unless they are under a minute old.
        refreshLiveUsage(maxAge: 60) { [weak self] in self?.store.usages = loadUsages() }
        applyAppearance()
        store.launchAtLogin = SMAppService.mainApp.status == .enabled
        guard let bw = item.button?.window else { return }
        let screen = bw.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        top = bw.frame.minY - 5
        left = min(max(bw.frame.midX - panelWidth / 2, screen.minX + 8), screen.maxX - panelWidth - 8)
        closing += 1  // cancels a close still pending from a hide just before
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
        guard panel.isVisible, panel.alphaValue > 0 || monitors.count > 0 else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        NSAnimationContext.runAnimationGroup { $0.duration = 0.1; panel.animator().alphaValue = 0 }
        // Taken off screen on a timer, not in the animation's completion: a faded-out panel
        // that is still "open" would swallow the next click on the menu bar icon.
        closing += 1
        let mine = closing
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard mine == self.closing else { return }  // reopened meanwhile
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

    // MARK: Checking the real panel

    /// `--verify-panel [file.png]`: opens the real panel as a click on the menu bar icon
    /// does, checks what it shows against fresh reads, drives the keyboard and the two
    /// switches, optionally saves a picture of the panel's own content, closes it and
    /// exits non-zero if a check failed. Run by Scripts/test.sh.
    func verifyPanel(snapshot: String?) {
        var failed = 0
        func check(_ name: String, _ ok: Bool) {
            print((ok ? "ok    " : "FAIL  ") + name)
            if !ok { failed += 1 }
        }
        func wait(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func press(_ code: UInt16, _ chars: String = "") -> Bool {
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                           windowNumber: panel.windowNumber, context: nil, characters: chars,
                                           charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code)
            else { return false }
            return key(e) == nil  // nil: the panel handled the key
        }

        toggle()
        wait(0.6)
        // A locked Mac shows no windows at all, so this one cannot be judged then.
        let locked = (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
        if locked { print("skip  Clicking the menu bar icon opens the panel (the screen is locked)") }
        else { check("Clicking the menu bar icon opens the panel", panel.isVisible && panel.alphaValue > 0.9) }
        if let screen = item.button?.window?.screen {
            check("The panel is inside the screen, below the menu bar",
                  screen.frame.contains(panel.frame) && panel.frame.maxY <= screen.visibleFrame.maxY + 1)
        }
        let deadline = Date().addingTimeInterval(40)
        while isFetchingUsage && Date() < deadline { wait(0.1) }
        wait(0.5)
        check("Opening the panel fetched fresh limits", !isFetchingUsage)
        check("The panel's height follows its content", panel.frame.height > 120 && abs(panel.frame.height - height) < 1)
        check("The panel lists what a fresh read of both apps gives",
              store.sessions.map(\.id) == sessionLoader.sync { loadSessions() }.map(\.id))
        check("The panel's limit rows are the live figures", store.usages == loadUsages())
        for source in store.sources {
            guard let u = store.usages.first(where: { $0.source == source }) else {
                print("panel \(source.rawValue) usage: no row")
                continue
            }
            if let problem = u.problem { check("\(source.rawValue) limits are shown (row says: \(problem))", false) }
            else {
                check("\(source.rawValue) limits are at most two minutes old", Date().timeIntervalSince(u.updated) < 125)
                print("panel \(source.rawValue) usage: 5h \(u.fiveHour?.left ?? -1)% left, week \(u.week?.left ?? -1)% left")
            }
        }

        // Keyboard, as typed into the open panel.
        if let first = store.visible.first {
            check("Arrow down selects the first session", press(125) && store.selection == first.id)
        }
        check("Typing searches", press(6, "z") && press(6, "z") && press(6, "z") && store.query == "zzz")
        check("Escape clears the search first", press(53) && store.query.isEmpty && panel.isVisible)

        // The two switches, restored afterwards.
        let before = (store.awakeAll, store.notifyAll)
        let anyWorking = store.sessions.contains { $0.status == .working }
        store.setWatch(true, true)
        check("Awake holds the display exactly while a session is working", displayAwake.isHeld == anyWorking)
        store.setWatch(false, false)
        check("Switching Awake off lets the display go", !displayAwake.isHeld)
        store.setWatch(before.0, before.1)
        check("The switches are back as they were", store.awakeAll == before.0 && store.notifyAll == before.1)

        if let snapshot, let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: snapshot))
        }

        let handled = press(53)
        let closing = Date().addingTimeInterval(3)
        while panel.isVisible && Date() < closing { wait(0.1) }
        check("Escape closes the panel", handled && !panel.isVisible)
        if panel.isVisible { print("      handled=\(handled) alpha=\(panel.alphaValue) monitors=\(monitors.count)") }
        print(failed == 0 ? "Panel checks passed" : "\(failed) panel check(s) failed")
        exit(failed == 0 ? 0 : 1)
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

// Debug: report whether the Claude desktop app's own login can be read, and when it
// expires — never the token itself. Triggers the one-time Keychain prompt on first use.
if CommandLine.arguments.contains("--claude-desktop-check") {
    switch claudeDesktopLogin() {
    case .ok(_, let expires):
        let when = expires.map { "expires in \(Int($0.timeIntervalSinceNow / 60)) min" } ?? "no expiry given"
        print("Claude desktop login: readable, \(when)")
    case .expired: print("Claude desktop login: readable but expired")
    case .missing(let f): print("Claude desktop login: not read (\(f.detail))")
    }
    exit(0)
}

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
    if let h = args.firstIndex(of: "--hint"), args.count > h + 1 { store.hintPreview = args[h + 1] }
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
