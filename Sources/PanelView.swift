// The panel that opens under the menu bar icon.
import AppKit
import SwiftUI

let panelWidth: CGFloat = 380
let amber = Color(red: 0.96, green: 0.69, blue: 0.22)
/// Sessionbar's own colour (indigo, #5856D6): deliberately neither Claude's nor ChatGPT's.
let brand = Color(red: 0.345, green: 0.337, blue: 0.839)

enum Filter: String, CaseIterable {
    case all = "All", active = "Active", unread = "Unread"
    func matches(_ s: Session) -> Bool {
        switch self {
        case .all: return true
        case .active: return s.status == .working || s.status == .needsYou
        case .unread: return s.status == .unread
        }
    }
}

final class Store: ObservableObject {
    @Published var sessions: [Session] = []
    @Published var usages: [Usage] = []
    @Published var filter: Filter = .all
    @Published var query = ""
    @Published var searchOpen = false
    @Published var selection: String?
    @Published var shown = false
    @Published var launchAtLogin = false
    @Published var dark = true            // the panel's current appearance
    @Published var followsSystem = true   // false once the user picked dark or light
    @Published var enabled: [Source: Bool] = [.claude: true, .chatGPT: true]

    /// Keep the display awake while sessions work / announce sessions that stop. Kept.
    @Published var awakeAll = false
    @Published var notifyAll = false
    var setWatch: (_ awake: Bool, _ notify: Bool) -> Void = { _, _ in }
    var hintPreview: String?  // "Awake" or "Notify": show that hint, for snapshots

    var open: (Session) -> Void = { _ in }
    var openApp: (Source) -> Void = { _ in }
    var setEnabled: (Source, Bool) -> Void = { _, _ in }

    /// The apps whose sessions are shown.
    var sources: [Source] { [Source.claude, .chatGPT].filter { enabled[$0] ?? true } }
    var setLaunchAtLogin: (Bool) -> Void = { _ in }
    var setAppearance: (String?) -> Void = { _ in }  // "dark", "light", or nil for the system's
    var onHeight: (CGFloat) -> Void = { _ in }

    func count(_ f: Filter) -> Int { sessions.filter(f.matches).count }

    /// What the list shows, in display order: waiting on you, working, then the rest by recency.
    var visible: [Session] {
        let q = query.lowercased()
        let list = sessions.filter {
            filter.matches($0) && (q.isEmpty || $0.title.lowercased().contains(q) || $0.folder.lowercased().contains(q))
        }
        return list.filter { $0.status == .needsYou } + list.filter { $0.status == .working }
            + list.filter { $0.status == .unread || $0.status == .idle }
    }

    func move(_ delta: Int) {
        let v = visible
        guard !v.isEmpty else { return }
        let i = v.firstIndex { $0.id == selection }.map { $0 + delta } ?? (delta > 0 ? 0 : v.count - 1)
        selection = v[min(max(i, 0), v.count - 1)].id
    }

    var summary: String {
        let w = sessions.filter { $0.status == .working }.count
        let n = sessions.filter { $0.status == .needsYou }.count
        let u = sessions.filter { $0.status == .unread }.count
        var parts: [String] = []
        if w > 0 { parts.append("\(w) working") }
        if n > 0 { parts.append("\(n) waiting") }
        if u > 0 { parts.append("\(u) unread") }
        return parts.isEmpty ? "All quiet" : parts.joined(separator: " · ")
    }
}

/// The menu bar glyph: an eight-ray spark, drawn as a template so macOS tints it.
let spark: NSImage = {
    let img = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
        let c = NSPoint(x: rect.midX, y: rect.midY)
        let path = NSBezierPath()
        path.lineWidth = 1.9
        path.lineCapStyle = .round
        for k in 0..<8 {
            let a = CGFloat(k) * .pi / 4
            let outer: CGFloat = k % 2 == 0 ? 7 : 5.4
            path.move(to: NSPoint(x: c.x + cos(a) * 1.9, y: c.y + sin(a) * 1.9))
            path.line(to: NSPoint(x: c.x + cos(a) * outer, y: c.y + sin(a) * outer))
        }
        NSColor.black.setStroke()
        path.stroke()
        return true
    }
    img.isTemplate = true
    return img
}()

// MARK: - Panel

private struct HeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct PanelView: View {
    @ObservedObject var store: Store

    var body: some View {
        VStack(spacing: 0) {
            header
            if !store.usages.isEmpty {
                VStack(spacing: 7) {
                    ForEach(store.usages, id: \.source) { UsageRow(usage: $0) }
                }
                .padding(.horizontal, 16).padding(.bottom, 10)
            }
            if store.searchOpen || !store.query.isEmpty { search }
            controls
            list
            footer
        }
        .frame(width: panelWidth)
        .fixedSize(horizontal: false, vertical: true)
        .background(GeometryReader { g in Color.clear.preference(key: HeightKey.self, value: g.size.height) })
        .onPreferenceChange(HeightKey.self) { store.onHeight($0) }
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.14), lineWidth: 1))
        .scaleEffect(store.shown ? 1 : 0.97, anchor: .top)
        .opacity(store.shown ? 1 : 0)
        .animation(.spring(response: 0.26, dampingFraction: 0.8), value: store.shown)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    var header: some View {
        HStack(spacing: 10) {
            Image(nsImage: spark).renderingMode(.template).foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(brand))
            VStack(alignment: .leading, spacing: 1) {
                Text("Sessions").font(.system(size: 14, weight: .semibold))
                Text(store.summary).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.85)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: 4)
            HStack(spacing: 1) {
                IconButton(symbol: "magnifyingglass", help: "Search (⌘K)", plain: true) {
                    store.searchOpen.toggle()
                    if !store.searchOpen { store.query = "" }
                }
                IconButton(symbol: store.dark ? "sun.max" : "moon",
                           help: store.dark ? "Switch to light appearance" : "Switch to dark appearance", plain: true) {
                    store.setAppearance(store.dark ? "light" : "dark")
                }
                Menu {
                    Toggle("Match system appearance", isOn: Binding(
                        get: { store.followsSystem },
                        set: { store.setAppearance($0 ? nil : (store.dark ? "dark" : "light")) }))
                    Toggle("Launch at login", isOn: Binding(get: { store.launchAtLogin }, set: { store.setLaunchAtLogin($0) }))
                    Divider()
                    ForEach([Source.claude, .chatGPT], id: \.self) { source in
                        Toggle("Show \(source.rawValue) sessions", isOn: Binding(
                            get: { store.enabled[source] ?? true }, set: { store.setEnabled(source, $0) }))
                    }
                    Divider()
                    ForEach(store.sources, id: \.self) { source in
                        Button("Open \(source.rawValue)") { store.openApp(source) }
                    }
                    Divider()
                    Button("Quit Sessionbar") { NSApp.terminate(nil) }
                } label: {
                    Image(systemName: "gearshape").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .frame(width: 24, height: 24)
            }
        }
        .padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 10)
    }

    var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            if store.query.isEmpty {
                Text("Type to search").foregroundStyle(.tertiary)
            } else {
                Text(store.query).lineLimit(1)
            }
            RoundedRectangle(cornerRadius: 1).fill(Color.accentColor).frame(width: 1.5, height: 14)
            Spacer()
        }
        .font(.system(size: 12))
        .padding(.horizontal, 9).frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.07)))
        .padding(.horizontal, 12).padding(.bottom, 8)
    }

    var filters: some View {
        HStack(spacing: 2) {
            ForEach(Filter.allCases, id: \.self) { f in
                let on = store.filter == f
                Text(f == .all ? f.rawValue : "\(f.rawValue) · \(store.count(f))")
                    .font(.system(size: 11.5, weight: on ? .medium : .regular))
                    .monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
                    .foregroundStyle(on ? .primary : .secondary)
                    .frame(maxWidth: .infinity).frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(on ? 0.12 : 0)))
                    .contentShape(Rectangle())
                    .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { store.filter = f; store.selection = nil } }
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
    }

    /// The filters, and beside them the two switches for sessions that are working.
    var controls: some View {
        HStack(spacing: 6) {
            filters
            HStack(spacing: 2) {
                WatchSwitch(symbol: "cup.and.saucer", label: "Awake", on: store.awakeAll,
                            hint: "Keep the display awake while a thread is working",
                            preview: store.hintPreview == "Awake") {
                    store.setWatch(!store.awakeAll, store.notifyAll)
                }
                WatchSwitch(symbol: "bell", label: "Notify", on: store.notifyAll,
                            hint: "Popup and sound when a thread finishes or needs you",
                            preview: store.hintPreview == "Notify") {
                    store.setWatch(store.awakeAll, !store.notifyAll)
                }
            }
            .padding(2)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.06)))
        }
        .padding(.horizontal, 12).padding(.bottom, 6)
        .zIndex(2)  // the hint bubbles hang over the list below
    }

    var list: some View {
        let v = store.visible
        let index = Dictionary(uniqueKeysWithValues: v.enumerated().map { ($1.id, $0) })
        let waiting = v.filter { $0.status == .needsYou }
        let working = v.filter { $0.status == .working }
        let rest = v.filter { $0.status == .unread || $0.status == .idle }
        return VStack(spacing: 2) {
            ForEach(waiting) { s in
                AttentionCard(s: s, selected: store.selection == s.id) { store.open(s) }
            }
            if !working.isEmpty { SectionLabel(text: "Working") }
            ForEach(working) { s in
                Row(s: s, index: index[s.id] ?? 99, selected: store.selection == s.id) { store.open(s) }
            }
            if !rest.isEmpty { SectionLabel(text: "Recent") }
            ForEach(rest) { s in
                Row(s: s, index: index[s.id] ?? 99, selected: store.selection == s.id) { store.open(s) }
            }
            if v.isEmpty { empty }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: v.map(\.id))
    }

    var empty: some View {
        let filtered = !store.query.isEmpty || store.filter != .all
        return VStack(spacing: 6) {
            Image(systemName: filtered ? "magnifyingglass" : "checkmark.circle")
                .font(.system(size: 24, weight: .light)).foregroundStyle(.tertiary)
            Text(store.sources.isEmpty ? "Both apps are switched off in the gear menu"
                 : store.sessions.isEmpty ? "No sessions yet" : filtered ? "Nothing matches" : "All caught up")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 28)
    }

    var footer: some View {
        HStack(spacing: 4) {
            Kbd(text: "↑↓"); Text("move")
            Kbd(text: "↵").padding(.leading, 6); Text("open")
            Kbd(text: "⌘K").padding(.leading, 6); Text("search")
            Spacer()
            ForEach(store.sources, id: \.self) { source in
                Button { store.openApp(source) } label: {
                    HStack(spacing: 3) {
                        Text(source.rawValue)
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .semibold))
                    }
                }
                .buttonStyle(.plain).help("Open \(source.rawValue)")
                .padding(.leading, 8)
            }
        }
        .font(.system(size: 11)).foregroundStyle(.secondary)
        .padding(.horizontal, 14).frame(height: 34)
        .background(Color.primary.opacity(0.04))
        .overlay(alignment: .top) { Rectangle().fill(Color.primary.opacity(0.08)).frame(height: 1) }
        .padding(.top, 8)
    }
}

// MARK: - Usage

/// One of the two switches beside the filters: an icon while off, a filled pill with its
/// name while on. Hovering shows what it does in a small bubble of its own, since system
/// tooltips do not appear in a panel that never becomes the active app.
struct WatchSwitch: View {
    let symbol: String
    let label: String
    let on: Bool
    let hint: String
    var preview = false  // show the bubble without hovering, for snapshots
    let action: () -> Void
    @StateObject private var hover = Flag()

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: on ? symbol + ".fill" : symbol).font(.system(size: 11, weight: .medium))
            if on { Text(label).font(.system(size: 11, weight: .medium)).fixedSize() }
        }
        .foregroundStyle(on ? AnyShapeStyle(Color.white) : AnyShapeStyle(hover.on ? .primary : .secondary))
        .padding(.horizontal, on ? 8 : 0)
        .frame(minWidth: 28).frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(on ? brand.opacity(hover.on ? 0.85 : 1) : Color.primary.opacity(hover.on ? 0.12 : 0)))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover.on = h } }
        .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { action() } }
        .overlay(alignment: .topTrailing) {
            if hover.on || preview {
                VStack(alignment: .trailing, spacing: 1) {
                    Text(hint).font(.system(size: 11, weight: .medium))
                    Text(on ? "On · click to turn off" : "Off · click to turn on")
                        .font(.system(size: 10.5)).foregroundStyle(.secondary)
                }
                .fixedSize()
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.14)))
                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                .offset(y: 28)
                .allowsHitTesting(false)
                .transition(.opacity)
            }
        }
        .accessibilityLabel(label)
        .accessibilityHint(hint)
    }
}

/// Set by the app: re-reads the usage rows after something changed them.
var onUsageChanged: () -> Void = {}

struct UsageRow: View {
    let usage: Usage
    @StateObject private var copied = Flag()

    var body: some View {
        HStack(spacing: 12) {
            if let icon = appIcon(usage.source) {
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 16, height: 16)
                    .help("\(usage.source.rawValue) limits")
            }
            if let problem = usage.problem {
                Text(problem).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                if usage.source == .claude, canSignInClaude {
                    Button(claudeSignInRunning ? "Waiting for browser…" : "Sign in") {
                        startClaudeSignIn { onUsageChanged() }
                    }
                    .buttonStyle(.plain).font(.system(size: 11, weight: .medium))
                    .foregroundStyle(claudeSignInRunning ? AnyShapeStyle(.secondary) : AnyShapeStyle(brand))
                    .disabled(claudeSignInRunning)
                } else if usage.source == .claude {
                    Button(copied.on ? "Copied" : "Copy command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(claudeSignInCommand, forType: .string)
                        copied.on = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied.on = false }
                    }
                    .buttonStyle(.plain).font(.system(size: 11, weight: .medium)).foregroundStyle(brand)
                    .help("Copies the sign-in command. Paste it into Terminal, then approve in the browser.")
                }
            } else {
                Group {
                    if let w = usage.fiveHour { meter("5h", w) }
                    if let w = usage.week { meter("Week", w) }
                }
                .opacity(usage.isStale ? 0.55 : 1)
            }
        }
    }

    func meter(_ label: String, _ w: UsageWindow) -> some View {
        let color: Color = w.left < 10 ? .red : w.left < 20 ? amber : .green
        var tip = w.resets.map { "Resets in \(until($0))" } ?? "Window has reset"
        if usage.isStale { tip += " · updated \(ago(usage.updated.timeIntervalSince1970 * 1000)) ago" }
        return HStack(spacing: 7) {
            Text(label).foregroundStyle(.secondary)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule().fill(color).frame(width: max(3, g.size.width * w.left / 100))
                }
            }
            .frame(height: 3)
            Text("\(Int(w.left.rounded()))%").monospacedDigit()
                .foregroundStyle(w.left < 20 ? color : .primary)
                .contentTransition(.numericText())
        }
        .font(.system(size: 11))
        .help(tip)
    }
}

// MARK: - Rows

func tileHue(_ name: String) -> Double {
    var h: UInt32 = 5381
    for b in name.utf8 { h = (h &* 33) ^ UInt32(b) }
    return Double(h % 360) / 360
}

func initials(_ name: String) -> String {
    let parts = name.split(whereSeparator: { "-_. ".contains($0) }).filter { !$0.isEmpty }
    let s = parts.count >= 2 ? String(parts[0].prefix(1)) + String(parts[1].prefix(1)) : String(name.prefix(2))
    return s.uppercased()
}

/// Icons of the installed apps, loaded once. Nothing is bundled: an app that is not
/// installed has no icon and its sessions fall back to folder initials.
private var appIcons: [Source: NSImage?] = [:]
func appIcon(_ source: Source) -> NSImage? {
    if let cached = appIcons[source] { return cached }
    let icon = source.appURL.map { NSWorkspace.shared.icon(forFile: $0.path) }
    appIcons[source] = icon
    return icon
}

/// The session's app icon, with the session's status drawn around it.
struct Tile: View {
    let s: Session
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let ring = RoundedRectangle(cornerRadius: 12, style: .continuous).inset(by: 1)
        ZStack {
            if let icon = appIcon(s.source) {
                // App icons carry their own margin, so draw slightly larger than the 28 pt slot.
                Image(nsImage: icon).resizable().interpolation(.high).frame(width: 33, height: 33)
            } else {
                let hue = tileHue(s.folder), dark = scheme == .dark
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(hue: hue, saturation: dark ? 0.55 : 0.20, brightness: dark ? 0.32 : 0.97))
                    .frame(width: 28, height: 28)
                Text(initials(s.hasFolder ? s.folder : s.source.rawValue))
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(Color(hue: hue, saturation: dark ? 0.38 : 0.80, brightness: dark ? 0.97 : 0.45))
            }
            switch s.status {
            case .working:
                ring.stroke(Color.green.opacity(0.22), lineWidth: 2)
                TimelineView(.animation) { t in
                    let p = t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6
                    ZStack {
                        ring.trim(from: p, to: min(p + 0.25, 1)).stroke(Color.green, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        if p + 0.25 > 1 {
                            ring.trim(from: 0, to: p + 0.25 - 1).stroke(Color.green, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        }
                    }
                }
            case .needsYou:
                ring.stroke(amber, lineWidth: 2)
            case .unread, .idle:
                EmptyView()
            }
        }
        .frame(width: 36, height: 36)
        .overlay(alignment: .topTrailing) {
            if s.status == .unread {
                Circle().fill(Color.blue).frame(width: 9, height: 9).offset(x: -1, y: 1)
            }
        }
    }
}

struct Row: View {
    let s: Session
    let index: Int
    let selected: Bool
    let open: () -> Void
    @StateObject private var hover = Flag()

    var body: some View {
        HStack(spacing: 9) {
            Tile(s: s)
            VStack(alignment: .leading, spacing: 3) {
                Text(s.title)
                    .font(.system(size: 13, weight: s.status == .idle ? .regular : .medium))
                    .foregroundStyle(s.status == .idle ? Color.primary.opacity(0.82) : Color.primary)
                    .lineLimit(1)
                HStack(spacing: 5) {
                    Text(s.folder).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).layoutPriority(2)
                    if let b = s.branch { Chip(symbol: "arrow.triangle.branch", text: b) }
                    if !s.model.isEmpty { Chip(symbol: nil, text: s.model).layoutPriority(1) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if hover.on {
                HStack(spacing: 4) {
                    if s.hasFolder {
                        IconButton(symbol: "folder", help: "Show folder in Finder") {
                            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: s.cwd)
                        }
                    }
                    IconButton(symbol: "link", help: "Copy session link") { copyLink(s) }
                }
                .transition(.opacity)
            } else {
                Text(ago(s.lastTouched)).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                if index < 9 { Kbd(text: "⌘\(index + 1)") }
            }
        }
        .padding(.leading, 6).padding(.trailing, 10).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(hover.on || selected ? 0.085 : 0)))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover.on = h } }
        .onTapGesture(perform: open)
        .padding(.horizontal, 6)
    }
}

/// A session that is waiting on you: larger, tinted, with its question.
struct AttentionCard: View {
    let s: Session
    let selected: Bool
    let open: () -> Void
    @StateObject private var hover = Flag()

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Tile(s: s)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(s.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(ago(s.lastTouched)).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
                }
                Text(s.question ?? "Waiting for you")
                    .font(.system(size: 12)).foregroundStyle(Color.primary.opacity(0.8))
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Text("Answer")
                        .font(.system(size: 11.5, weight: .semibold)).foregroundStyle(.black.opacity(0.85))
                        .padding(.horizontal, 11).frame(height: 22)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(amber))
                    Text(s.folder).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).layoutPriority(1)
                    if let b = s.branch { Chip(symbol: "arrow.triangle.branch", text: b) }
                }
                .padding(.top, 3)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.leading, 8).padding(.trailing, 12).padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(amber.opacity(hover.on || selected ? 0.22 : 0.14)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(amber.opacity(0.45), lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { h in withAnimation(.easeOut(duration: 0.12)) { hover.on = h } }
        .onTapGesture(perform: open)
        .padding(.horizontal, 10).padding(.bottom, 4)
    }
}

func copyLink(_ s: Session) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(s.source.link(s.id)?.absoluteString ?? "", forType: .string)
}

// MARK: - Small pieces

/// View-local state. `@State` is a macro in current SDKs and its compiler plugin ships only
/// with full Xcode, so this keeps the app buildable with just the command-line tools.
final class Flag: ObservableObject { @Published var on = false }

struct SectionLabel: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 18).padding(.top, 8).padding(.bottom, 2)
    }
}

struct Chip: View {
    let symbol: String?
    let text: String
    var body: some View {
        HStack(spacing: 3) {
            if let symbol { Image(systemName: symbol).font(.system(size: 8, weight: .semibold)) }
            Text(text).lineLimit(1).truncationMode(.middle)
        }
        .font(.system(size: 10.5)).foregroundStyle(.secondary)
        .padding(.horizontal, 5).frame(height: 16)
        .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(Color.primary.opacity(0.08)))
    }
}

struct Kbd: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(.secondary)
            .padding(.horizontal, 5).frame(height: 16)
            .background(RoundedRectangle(cornerRadius: 4.5, style: .continuous).fill(Color.primary.opacity(0.09)))
    }
}

struct IconButton: View {
    let symbol: String
    var active = false
    let help: String
    var plain = false
    let action: () -> Void
    @StateObject private var hover = Flag()
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: plain ? 13 : 11, weight: .medium))
                .foregroundStyle(active ? AnyShapeStyle(brand) : AnyShapeStyle(hover.on ? .primary : .secondary))
                .frame(width: 24, height: 24)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(active ? brand.opacity(hover.on ? 0.3 : 0.2)
                                 : Color.primary.opacity(plain ? (hover.on ? 0.09 : 0) : (hover.on ? 0.18 : 0.11))))
        }
        .buttonStyle(.plain)
        .onHover { hover.on = $0 }
        .help(help)
    }
}
