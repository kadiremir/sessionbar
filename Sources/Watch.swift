// The panel's two switches (beside the filters): keep the display awake while any session is working, and
// announce each session (a small popup and a sound) when it stops.
import AppKit
import IOKit.pwr_mgt
import SwiftUI
import os

private let watchLog = Logger(subsystem: "local.sessionbar", category: "watch")

/// What to do after a refresh. `working` are the sessions working now, `previous` those
/// working at the refresh before. With the bell on, the sessions that have just stopped
/// are announced; with the cup on, the display is held while anything is working.
func watchOutcome(working: Set<String>, previous: Set<String>, awake: Bool, notify: Bool)
    -> (finished: [String], holdDisplay: Bool) {
    (notify ? previous.subtracting(working).sorted() : [], awake && !working.isEmpty)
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

    func show(_ s: Session, needsYou: Bool, open: @escaping () -> Void) {
        let played = NSSound(named: "Glass")?.play() ?? false
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let close = { [weak self, weak panel] in
            guard let self, let panel else { return }
            panel.orderOut(nil)
            self.panels.removeAll { $0 === panel }
        }
        let host = NSHostingView(rootView: DonePopupView(s: s, needsYou: needsYou, open: { close(); open() }, close: close))
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        panel.contentView = host
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let size = host.frame.size
        let y = screen.maxY - 12 - (size.height + 8) * CGFloat(panels.count + 1) + 8
        panel.setFrame(NSRect(x: screen.maxX - size.width - 14, y: y, width: size.width, height: size.height), display: true)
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
