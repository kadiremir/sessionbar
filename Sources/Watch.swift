// The panel's two switches (beside the filters): keep the display awake while any session is working, and
// announce each session (a small popup and a sound) when it stops.
import AppKit
import IOKit.pwr_mgt
import SwiftUI
import os

let watchLog = Logger(subsystem: "local.sessionbar", category: "watch")

/// What the bell and the cup need to know about one session.
struct Watched: Equatable {
    let id: String
    let working: Bool
    let turnEnded: Double  // ms, 0 when the app does not record it
}

/// Remembers what was seen at the last refresh, to tell which sessions have just stopped.
struct WatchState: Equatable {
    var working: Set<String> = []
    var turnEnded: [String: Double] = [:]
    var since: Double  // ms, the last refresh: turns that ended before it are old news
}

/// What to do after a refresh. A session is announced when it has stopped since the last
/// refresh: either its recorded end-of-turn time moved on (this catches turns shorter than
/// the refresh interval, which are never seen working), or, where no such time is
/// recorded, it was working last time and is not now. With the cup on, the display is held
/// while anything is working.
func watchOutcome(_ sessions: [Watched], state: WatchState, now: Double, awake: Bool, notify: Bool)
    -> (finished: [String], holdDisplay: Bool, state: WatchState) {
    var next = WatchState(working: Set(sessions.filter(\.working).map(\.id)), turnEnded: [:], since: now)
    var finished: [String] = []
    for s in sessions {
        let before = state.turnEnded[s.id] ?? state.since
        next.turnEnded[s.id] = max(s.turnEnded, state.turnEnded[s.id] ?? 0)
        if s.working { continue }
        let ended = s.turnEnded > 0 ? s.turnEnded > before : state.working.contains(s.id)
        if ended { finished.append(s.id) }
    }
    return (notify ? finished.sorted() : [], awake && !next.working.isEmpty, next)
}

/// Holds the display awake while `on`, through macOS's own power assertion (what
/// `caffeinate -d` uses). Released when switched off or when Sessionbar quits.
final class DisplayAwake {
    private var assertion: IOPMAssertionID = 0
    private(set) var isHeld = false

    func set(_ on: Bool) {
        guard on != isHeld else { return }
        if on {
            isHeld = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "Sessionbar: a session is working" as CFString,
                                                 &assertion) == kIOReturnSuccess
        } else {
            IOPMAssertionRelease(assertion)
            isHeld = false
        }
    }
}

/// The popup shown when a watched session stops: stays for a few seconds under the menu
/// bar, and opens the session when clicked.
final class DonePopups {
    private var panels: [NSPanel] = []
    private(set) var lastFrame = NSRect.zero  // where the latest popup was put, for checks

    private let silent: Bool
    init(silent: Bool = false) { self.silent = silent }

    /// The frames of the popups now on screen, and a way to clear them, for checks.
    var frames: [NSRect] { panels.map(\.frame) }
    func closeAll() { panels.forEach { $0.orderOut(nil) }; panels = [] }

    func show(_ s: Session, needsYou: Bool, open: @escaping () -> Void) {
        let played = silent ? false : (NSSound(named: "Glass")?.play() ?? false)
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let close = { [weak self, weak panel] in
            guard let self, let panel else { return }
            panel.orderOut(nil)
            self.panels.removeAll { $0 === panel }
        }
        let host = NSHostingView(rootView: DonePopupView(s: s, needsYou: needsYou, open: { close(); open() }, close: close))
        // Measured before the view goes into the panel, which would shrink it to the panel's
        // (still empty) size; and kept fixed, so the panel stays where it is put.
        host.sizingOptions = []
        var size = host.fittingSize
        if size.width < 100 || size.height < 30 { size = NSSize(width: 340, height: 68) }
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        // On the display the pointer is on: that is where the user is looking. (For an app
        // without windows, NSScreen.main can be a display nobody is watching.)
        let pointer = NSEvent.mouseLocation
        let screen = (NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let y = screen.maxY - 12 - (size.height + 8) * CGFloat(panels.count + 1) + 8
        var frame = NSRect(x: screen.maxX - size.width - 14, y: y, width: size.width, height: size.height)
        // Whatever happens, entirely inside the visible screen.
        frame.origin.x = min(max(frame.minX, screen.minX + 8), screen.maxX - size.width - 8)
        frame.origin.y = min(max(frame.minY, screen.minY + 8), screen.maxY - size.height - 8)
        panel.setFrame(frame, display: true)
        lastFrame = frame
        panel.orderFrontRegardless()
        panels.append(panel)
        // For checking that an announcement really happened; no session details.
        watchLog.notice("Announced a session that stopped: popup on screen \(panel.isVisible), sound played \(played)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { close() }
    }
}

struct DonePopupView: View {
    let s: Session
    let needsYou: Bool
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if let icon = appIcon(s.source) {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 30, height: 30)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(needsYou ? "Waiting on you" : "Finished")
                    .font(.system(size: 11, weight: .semibold)).foregroundStyle(needsYou ? amber : .green)
                Text(s.title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(s.folder).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button("Open", action: open).controlSize(.small)
            IconButton(symbol: "xmark", help: "Dismiss", plain: true, action: close)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(width: 340)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
    }
}
