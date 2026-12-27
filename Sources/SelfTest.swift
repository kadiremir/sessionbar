// `sessionbar --self-test`: checks the logic that turns each app's answer into the figures
// the panel shows. No network, no Keychain; exits non-zero if any check fails.
// Scripts/test.sh runs this, then compares live figures between two independent reads.
import AppKit
import SQLite3

func runSelfTest() -> Bool {
    var failed = 0, passed = 0
    func check(_ name: String, _ ok: Bool) {
        if ok { passed += 1 } else { failed += 1; print("FAIL  \(name)") }
    }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let later = now.addingTimeInterval(3600), earlier = now.addingTimeInterval(-60)
    let iso = ISO8601DateFormatter()

    // Claude: "utilization" is percent used, so 24 used shows as 76 left.
    let claude = claudeUsage(fromResponse: [
        "five_hour": ["utilization": 24.0, "resets_at": iso.string(from: later)],
        "seven_day": ["utilization": 25, "resets_at": iso.string(from: later)],
        "seven_day_opus": NSNull(),
    ], now: now)
    check("Claude 5-hour: 24% used is 76% left", claude?.fiveHour?.left == 76)
    check("Claude weekly: 25% used is 75% left", claude?.week?.left == 75)
    check("Claude reset time is kept", claude?.fiveHour?.resets == later)
    check("Claude source is Claude", claude?.source == .claude)

    // A window whose reset time has passed is full again.
    let reset = claudeUsage(fromResponse: ["five_hour": ["utilization": 90, "resets_at": iso.string(from: earlier)]], now: now)
    check("Claude: a window past its reset shows 100% left", reset?.fiveHour?.left == 100)
    check("Claude: a missing weekly window stays missing", reset?.week == nil && reset != nil)
    check("Claude: fractional-second reset times parse",
          claudeUsage(fromResponse: ["five_hour": ["utilization": 1, "resets_at": "2099-01-01T00:00:00.123456+00:00"]], now: now)?.fiveHour?.resets != nil)
    check("Claude: an answer without limits gives nothing", claudeUsage(fromResponse: ["error": "x"], now: now) == nil)
    check("Claude: values are clamped to 0–100",
          claudeUsage(fromResponse: ["five_hour": ["utilization": 140]], now: now)?.fiveHour?.left == 0)

    // ChatGPT: "usedPercent" is percent used; primary = 5-hour, secondary = weekly.
    let chat = chatGPTUsage(fromLimits: [
        "primary": ["usedPercent": 81, "windowDurationMins": 300, "resetsAt": later.timeIntervalSince1970],
        "secondary": ["usedPercent": 13, "windowDurationMins": 10080, "resetsAt": later.timeIntervalSince1970],
    ], now: now)
    check("ChatGPT 5-hour: 81% used is 19% left", chat?.fiveHour?.left == 19)
    check("ChatGPT weekly: 13% used is 87% left", chat?.week?.left == 87)
    check("ChatGPT source is ChatGPT", chat?.source == .chatGPT)
    check("ChatGPT: a window past its reset shows 100% left",
          chatGPTUsage(fromLimits: ["primary": ["usedPercent": 81, "resetsAt": earlier.timeIntervalSince1970]], now: now)?.fiveHour?.left == 100)
    check("ChatGPT: an answer without limits gives nothing", chatGPTUsage(fromLimits: ["credits": [:]], now: now) == nil)

    // ChatGPT windows are told apart by their length, not only by position.
    let swapped = chatGPTUsage(fromLimits: [
        "primary": ["usedPercent": 13, "windowDurationMins": 10080],
        "secondary": ["usedPercent": 81, "windowDurationMins": 300],
    ], now: now)
    check("ChatGPT: a weekly window listed first still shows as Week", swapped?.week?.left == 87 && swapped?.fiveHour?.left == 19)
    let weeklyOnly = chatGPTUsage(fromLimits: ["primary": ["usedPercent": 40, "windowDurationMins": 10080]], now: now)
    check("ChatGPT: a lone weekly window shows as Week", weeklyOnly?.week?.left == 60 && weeklyOnly?.fiveHour == nil)

    // A failed lookup must never leave old numbers on screen for long.
    let figures = Usage(source: .claude, fiveHour: UsageWindow(left: 50, resets: nil), week: nil, updated: now)
    let failure = UsageFailure(hint: "Sign-in expired", detail: "x")
    check("No failure: figures are shown", shownUsage(.claude, figures: figures, failure: nil, now: now) == figures)
    check("Failure just now: recent figures stay", shownUsage(.claude, figures: figures, failure: failure, now: now.addingTimeInterval(60)) == figures)
    let late = shownUsage(.claude, figures: figures, failure: failure, now: now.addingTimeInterval(6 * 60))
    check("Failure for over 5 minutes: a hint replaces the figures", late?.problem == "Sign-in expired" && late?.fiveHour == nil)
    let limited = UsageFailure(hint: "Limits unavailable right now", detail: "x", grace: 15 * 60, retryAfter: 300)
    check("Rate limited: the last figures stay for up to 15 minutes",
          shownUsage(.claude, figures: figures, failure: limited, now: now.addingTimeInterval(14 * 60)) == figures)
    check("Rate limited for longer: a hint replaces the figures",
          shownUsage(.claude, figures: figures, failure: limited, now: now.addingTimeInterval(16 * 60))?.problem != nil)
    check("Failure with no figures: a hint is shown", shownUsage(.claude, figures: nil, failure: failure, now: now)?.problem != nil)
    check("No figures and no failure: no row", shownUsage(.chatGPT, figures: nil, failure: nil, now: now) == nil)

    // Claude login as stored in the Keychain.
    func keychain(_ object: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: object) }
    let future = (now.timeIntervalSince1970 + 3600) * 1000, past = (now.timeIntervalSince1970 - 60) * 1000
    check("Claude login: a current login is usable",
          claudeLoginState(fromKeychain: keychain(["claudeAiOauth": ["accessToken": "t", "expiresAt": future]]), now: now) == "ok")
    check("Claude login: an expired login is not used",
          claudeLoginState(fromKeychain: keychain(["claudeAiOauth": ["accessToken": "t", "expiresAt": past]]), now: now) == "expired")
    check("Claude login: connector logins alone count as missing",
          claudeLoginState(fromKeychain: keychain(["mcpOAuth": ["x": [:]]]), now: now) == "missing")
    check("Claude login: unreadable contents count as missing",
          claudeLoginState(fromKeychain: Data("nope".utf8), now: now) == "missing")

    // Claude desktop login: decrypt the app's own sealed token and pick the usable one.
    func state(_ l: Login) -> String {
        switch l { case .ok: return "ok"; case .expired: return "expired"; case .missing: return "missing" }
    }
    func token(_ l: Login) -> String? { if case .ok(let t, _) = l { return t } else { return nil } }
    let dkey = deriveElectronKey(password: "test-safe-storage-password")
    check("Desktop: a value round-trips through the Electron seal",
          electronDecrypt(electronEncryptForTest(Data("hello".utf8), key: dkey), key: dkey) == Data("hello".utf8))
    check("Desktop: the wrong key does not decrypt",
          electronDecrypt(electronEncryptForTest(Data("hello".utf8), key: dkey), key: deriveElectronKey(password: "other")) != Data("hello".utf8))
    func config(_ cache: [String: Any], key kname: String = "oauth:tokenCacheV2") -> Data {
        let sealed = electronEncryptForTest(try! JSONSerialization.data(withJSONObject: cache), key: dkey)
        return try! JSONSerialization.data(withJSONObject: [kname: sealed])
    }
    check("Desktop: a single sealed login is read",
          token(claudeDesktopLogin(fromConfig: config(["claudeAiOauth": ["accessToken": "d", "expiresAt": future]]), key: dkey, now: now)) == "d")
    check("Desktop: an expired sealed login is not used",
          state(claudeDesktopLogin(fromConfig: config(["claudeAiOauth": ["accessToken": "d", "expiresAt": past]]), key: dkey, now: now)) == "expired")
    let multi: [String: Any] = [
        "acct:me|cli:org:api:user:inference": ["token": "sk-ant-inference", "expiresAt": future + 9999],
        "acct:me|cli:org:api:user:profile":   ["token": "sk-ant-profile",   "expiresAt": future],
    ]
    check("Desktop: among several logins the user:profile one is chosen",
          token(claudeDesktopLogin(fromConfig: config(multi), key: dkey, now: now)) == "sk-ant-profile")
    check("Desktop: the legacy cache key is read when V2 is absent",
          token(claudeDesktopLogin(fromConfig: config(["claudeAiOauth": ["accessToken": "d", "expiresAt": future]], key: "oauth:tokenCache"), key: dkey, now: now)) == "d")
    check("Desktop: a config without a cache key counts as missing",
          state(claudeDesktopLogin(fromConfig: keychain(["something": "else"]), key: dkey, now: now)) == "missing")

    // Deleted and archived sessions must drop out of the list, for both apps.
    let fm = FileManager.default
    let tmp = fm.temporaryDirectory.appendingPathComponent("sessionbar-selftest-\(ProcessInfo.processInfo.processIdentifier)")
    try? fm.removeItem(at: tmp)
    try? fm.createDirectory(at: tmp.appendingPathComponent("a/b"), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: tmp) }
    func record(_ id: String, archived: Bool = false) -> URL {
        let url = tmp.appendingPathComponent("a/b/local_\(id).json")
        let d: [String: Any] = ["sessionId": "local_\(id)", "title": id, "cwd": "/tmp/x", "isArchived": archived,
                                "latestUserFrameAt": 1000, "lastTurnEdgeAt": 2000, "lastFocusedAt": 3000]
        try? JSONSerialization.data(withJSONObject: d).write(to: url)
        return url
    }
    let keep = record("keep"), gone = record("gone")
    _ = record("archived", archived: true)
    _ = keep
    var titles = Set(loadClaudeSessions(root: tmp).map(\.title))
    check("Claude: live sessions are listed, archived ones are not", titles == ["keep", "gone"])
    try? fm.removeItem(at: gone)
    titles = Set(loadClaudeSessions(root: tmp).map(\.title))
    check("Claude: a deleted session disappears", titles == ["keep"])

    func sql(_ path: String, _ statements: String) {
        var db: OpaquePointer?
        sqlite3_open(path, &db)
        sqlite3_exec(db, statements, nil, nil, nil)
        sqlite3_close(db)
    }
    // The bell, end to end on thread records shaped like the Claude app's: a turn that is
    // seen working and then ends, and a turn so short it is only ever seen finished.
    let bellRoot = tmp.appendingPathComponent("bell")
    try? fm.createDirectory(at: bellRoot, withIntermediateDirectories: true)
    func thread(_ id: String, user: Double, edge: Double) {
        let d: [String: Any] = ["sessionId": id, "title": id, "cwd": "/tmp/x", "isArchived": false, "createdAt": user,
                                "latestUserFrameAt": user, "lastTurnEdgeAt": edge, "lastActivityAt": max(user, edge)]
        try? JSONSerialization.data(withJSONObject: d).write(to: bellRoot.appendingPathComponent("local_\(id).json"))
    }
    func seen() -> [Watched] {
        loadClaudeSessions(root: bellRoot).map { Watched(id: $0.id, working: $0.status == .working, turnEnded: $0.turnEnded) }
    }
    thread("long", user: 10_000, edge: 9_984)          // turn started: the edge is just before the message
    var bell = watchOutcome(seen(), state: WatchState(since: 9_000), now: 12_000, awake: true, notify: true)
    check("A thread whose turn has started shows as working and is not announced",
          bell.state.working == ["long"] && bell.finished.isEmpty && bell.holdDisplay)
    thread("long", user: 10_000, edge: 40_000)         // turn ended
    thread("quick", user: 13_000, edge: 16_000)        // a 3-second turn, never seen working
    bell = watchOutcome(seen(), state: bell.state, now: 42_000, awake: true, notify: true)
    check("When it ends it is announced, and so is a 3-second turn never seen working",
          bell.finished == ["long", "quick"] && !bell.holdDisplay)
    bell = watchOutcome(seen(), state: bell.state, now: 47_000, awake: true, notify: true)
    check("Neither is announced a second time", bell.finished.isEmpty)
    thread("long", user: 50_000, edge: 49_990)         // the next message: working again
    bell = watchOutcome(seen(), state: bell.state, now: 52_000, awake: true, notify: true)
    check("A new message starts it working again without an announcement",
          bell.finished.isEmpty && bell.state.working == ["long"])

    let state = tmp.appendingPathComponent("state_1.sqlite").path
    sql(state, """
        CREATE TABLE threads (id TEXT, name TEXT, title TEXT, first_user_message TEXT, cwd TEXT, recency_at_ms INTEGER,
            updated_at_ms INTEGER, git_branch TEXT, model TEXT, rollout_path TEXT, archived INTEGER, preview TEXT,
            attached_thread_parent_id TEXT, source TEXT);
        CREATE TABLE thread_read_receipts (thread_id TEXT, first_unread_turn TEXT);
        INSERT INTO threads VALUES ('selftest-t1','','keep','', '/tmp/x', 5000, 5000, 'main', 'gpt-5', '', 0, 'p', NULL, 'cli');
        INSERT INTO threads VALUES ('selftest-t2','','gone','', '/tmp/x', 4000, 4000, 'main', 'gpt-5', '', 0, 'p', NULL, 'cli');
        INSERT INTO threads VALUES ('selftest-t3','','archived','', '/tmp/x', 3000, 3000, 'main', 'gpt-5', '', 1, 'p', NULL, 'cli');
        """)
    check("ChatGPT threads: archived ones are not listed",
          Set(loadCodingThreads(database: state).map(\.title)) == ["keep", "gone"])
    sql(state, "DELETE FROM threads WHERE id = 'selftest-t2'")
    check("ChatGPT threads: a deleted thread disappears", loadCodingThreads(database: state).map(\.title) == ["keep"])
    let history = tmp.appendingPathComponent("thread_history_1.sqlite").path
    let nowS = Int(Date().timeIntervalSince1970)
    sql(history, "CREATE TABLE thread_turns (thread_id TEXT, turn_id TEXT, completed_at INTEGER); INSERT INTO thread_turns VALUES ('k', 'a', \(nowS - 90)), ('k', 'b', \(nowS - 30)), ('old', 'c', \(nowS - 200_000));")
    let ends = turnEnds(database: history)
    check("ChatGPT threads: the latest end of turn is read, old ones are left out",
          ends["k"] == Double(nowS - 30) * 1000 && ends["old"] == nil)
    check("ChatGPT threads: no turn records means no stamps, not a failure",
          turnEnds(database: tmp.appendingPathComponent("none.sqlite").path).isEmpty)

    let catalog = tmp.appendingPathComponent("codex.db").path
    sql(catalog, """
        CREATE TABLE active_chat_turns (thread_id TEXT, observed_at_ms INTEGER);
        CREATE TABLE local_thread_catalog (thread_id TEXT, display_title TEXT, source_recency_at REAL,
            source_updated_at REAL, source_kind TEXT, missing_candidate INTEGER);
        INSERT INTO local_thread_catalog VALUES ('c1','keep',50,50,'chatgpt',0);
        INSERT INTO local_thread_catalog VALUES ('c2','gone',40,40,'chatgpt',0);
        INSERT INTO local_thread_catalog VALUES ('c3','flagged',30,30,'chatgpt',0);
        """)
    check("ChatGPT chats: all present chats are listed", loadChats(database: catalog).count == 3)
    sql(catalog, "DELETE FROM local_thread_catalog WHERE thread_id = 'c2'; UPDATE local_thread_catalog SET missing_candidate = 1 WHERE thread_id = 'c3'")
    check("ChatGPT chats: deleted and missing chats disappear", loadChats(database: catalog).map(\.title) == ["keep"])
    // A chat reply: nothing is recorded while it is written, then the chat's update stamp
    // moves to the moment it finished.
    func chats() -> [Watched] { loadChats(database: catalog).map { Watched(id: $0.id, working: $0.status == .working, turnEnded: $0.turnEnded) } }
    var chatBell = watchOutcome(chats(), state: WatchState(since: 60_000), now: 70_000, awake: false, notify: true)
    check("ChatGPT chats: a chat last updated before the previous look is not announced", chatBell.finished.isEmpty)
    sql(catalog, "UPDATE local_thread_catalog SET source_updated_at = 75, source_recency_at = 75 WHERE thread_id = 'c1'")
    chatBell = watchOutcome(chats(), state: chatBell.state, now: 76_000, awake: false, notify: true)
    check("ChatGPT chats: a reply that has just finished is announced", chatBell.finished == ["c1"])
    chatBell = watchOutcome(chats(), state: chatBell.state, now: 81_000, awake: false, notify: true)
    check("ChatGPT chats: and only once", chatBell.finished.isEmpty)
    sql(catalog, "INSERT INTO local_thread_catalog VALUES ('c4','new',90,90,'chatgpt',0)")
    chatBell = watchOutcome(chats(), state: chatBell.state, now: 91_000, awake: false, notify: true)
    check("ChatGPT chats: a new chat is announced when its first reply finishes", chatBell.finished == ["c4"])

    // The cup and the bell.
    func w(_ id: String, _ working: Bool, _ ended: Double = 0) -> Watched { Watched(id: id, working: working, turnEnded: ended) }
    var st = WatchState(since: 1000)
    var o = watchOutcome([w("a", true, 500), w("b", false, 900)], state: st, now: 5000, awake: true, notify: true)
    check("Bell: turns that ended before Sessionbar started are not announced", o.finished.isEmpty)
    check("Cup: the display is held while anything works", o.holdDisplay)
    st = o.state
    o = watchOutcome([w("a", false, 2000), w("b", false, 900)], state: st, now: 5000, awake: true, notify: true)
    check("Bell: a session that just stopped is announced", o.finished == ["a"])
    check("Cup: nothing working, nothing held", !o.holdDisplay)
    st = o.state
    o = watchOutcome([w("a", false, 2000), w("b", false, 900)], state: st, now: 5000, awake: true, notify: true)
    check("Bell: it is announced once only", o.finished.isEmpty)
    o = watchOutcome([w("a", false, 2000), w("n", false, 6000)], state: o.state, now: 7000, awake: false, notify: true)
    check("Bell: a short turn never seen working is still announced", o.finished == ["n"])
    check("Bell: an old thread that only now enters the list is not announced",
          watchOutcome([w("old", false, 100)], state: o.state, now: 8000, awake: false, notify: true).finished.isEmpty)
    o = watchOutcome([w("a", true, 0), w("n", false, 3000)], state: o.state, now: 5000, awake: false, notify: true)
    check("Bell: starting to work announces nothing", o.finished.isEmpty)
    o = watchOutcome([w("a", false, 9000)], state: o.state, now: 9500, awake: false, notify: false)
    check("Bell off: nothing is announced", o.finished.isEmpty)
    var plain = watchOutcome([w("c", true)], state: WatchState(since: 1000), now: 5000, awake: false, notify: true)
    plain = watchOutcome([w("c", false)], state: plain.state, now: 5000, awake: false, notify: true)
    check("Bell: without an end-of-turn time, working then stopped is announced", plain.finished == ["c"])
    check("Bell: without an end-of-turn time, never seen working is not",
          watchOutcome([w("d", false)], state: plain.state, now: 5000, awake: false, notify: true).finished.isEmpty)

    // The "finished" popup must land entirely on a screen, at its full size.
    if let sample = sampleSessions().first(where: { $0.status == .working }), !NSScreen.screens.isEmpty {
        _ = NSApplication.shared
        let popups = DonePopups(silent: true)
        popups.show(sample, needsYou: false) {}
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let frame = popups.lastFrame
        let actual = popups.frames.first ?? .zero
        check("Popup has its full size", frame.width >= 300 && frame.height >= 50)
        check("Popup is entirely inside a screen's visible area",
              NSScreen.screens.contains { $0.visibleFrame.contains(frame) })
        check("Popup window is where it was put", actual == frame)
        popups.closeAll()
    }

    // Keep-awake really holds macOS's display assertion, and lets go of it.
    func holdsDisplay() -> Bool {
        let out = runTool("/usr/bin/pmset", ["-g", "assertions"]).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return out.contains("Sessionbar: a session is working")
    }
    let keeper = DisplayAwake()
    keeper.set(true)
    check("Keep-awake holds the display awake (seen in pmset)", keeper.isHeld && holdsDisplay())
    keeper.set(false)
    check("Keep-awake lets go when switched off", !keeper.isHeld && !holdsDisplay())

    // Staleness and labels.
    check("Figures that missed a refresh count as stale (dimmed)",
          Usage(source: .claude, fiveHour: nil, week: nil, updated: Date().addingTimeInterval(-7 * 60)).isStale)
    check("Fresh figures are not stale", !Usage(source: .claude, fiveHour: nil, week: nil, updated: Date()).isStale)
    check("Model label: claude-opus-5-5 is Opus 5.5", modelLabel("claude-opus-5-5") == "Opus 5.5")
    check("Sample data covers both apps", Set(sampleSessions().map(\.source)) == [.claude, .chatGPT] && sampleUsages().count == 2)

    print("\(passed) passed, \(failed) failed")
    return failed == 0
}
