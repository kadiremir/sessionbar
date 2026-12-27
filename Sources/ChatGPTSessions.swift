// Sessions of the ChatGPT desktop app, read from its local databases and session logs
// under ~/.codex: coding threads from the state database, ordinary chats from the thread
// catalog. Nothing there is modified.
import Foundation
import SQLite3

let codexHome = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")

/// The newest state_<n>.sqlite; the number changes with the app's schema version.
func stateDatabase() -> String? { newestDatabase("state_") }

/// Where the app keeps each thread's turns, with the time each one ended.
func historyDatabase() -> String? { newestDatabase("thread_history_") }

private func newestDatabase(_ prefix: String) -> String? {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: codexHome.path)) ?? []
    let versions = names.compactMap { n -> (Int, String)? in
        guard n.hasPrefix(prefix), n.hasSuffix(".sqlite"), let v = Int(n.dropFirst(prefix.count).dropLast(7)) else { return nil }
        return (v, n)
    }
    return versions.max { $0.0 < $1.0 }.map { codexHome.appendingPathComponent($0.1).path }
}

/// When each thread's latest turn ended (ms), for turns that ended in the last day.
func turnEnds(database: String? = historyDatabase(), now: Double = Date().timeIntervalSince1970) -> [String: Double] {
    guard let path = database else { return [:] }
    var ends: [String: Double] = [:]
    query(path, "SELECT thread_id, MAX(completed_at) FROM thread_turns WHERE completed_at > \(Int(now - 86_400)) GROUP BY thread_id") { stmt in
        if let id = column(stmt, 0) { ends[id] = sqlite3_column_double(stmt, 1) * 1000 }
    }
    return ends
}

/// Threads ChatGPT imported from Claude Code, with the time of their latest import (seconds).
/// They duplicate sessions the Claude reader already lists.
private var importsCache: (stamp: Date, map: [String: Double]) = (.distantPast, [:])
private func importedThreads() -> [String: Double] {
    let url = codexHome.appendingPathComponent("external_agent_session_imports.json")
    guard let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    else { return [:] }
    if stamp == importsCache.stamp { return importsCache.map }
    var map: [String: Double] = [:]
    if let data = try? Data(contentsOf: url),
       let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let records = root["records"] as? [[String: Any]] {
        for r in records {
            guard let id = r["imported_thread_id"] as? String else { continue }
            map[id] = max(map[id] ?? 0, num(r["imported_at"]))
        }
    }
    importsCache = (stamp, map)
    return map
}

/// Whether the session log ends inside a task: its last task marker is a start, not a
/// completion or an abort. Only the tail of the log is read.
private func isWorking(log path: String) -> Bool {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
          let size = (attrs[.size] as? NSNumber)?.uint64Value,
          let modified = attrs[.modificationDate] as? Date,
          let handle = FileHandle(forReadingAtPath: path)
    else { return false }
    defer { try? handle.close() }
    let quiet = Date().timeIntervalSince(modified)
    if quiet > 3600 { return false }  // a task that wrote nothing for an hour is taken as dead
    let span: UInt64 = 262_144
    try? handle.seek(toOffset: size > span ? size - span : 0)
    guard let data = try? handle.readToEnd() else { return false }
    let tail = String(decoding: data, as: UTF8.self)
    func last(_ marker: String) -> String.Index? {
        tail.range(of: "\"type\":\"\(marker)\"", options: .backwards)?.lowerBound
    }
    let ended = [last("task_complete"), last("turn_aborted")].compactMap { $0 }.max()
    guard let started = last("task_started") else {
        // No marker this far back: a long task is under way if the log is still being written.
        return ended == nil && quiet < 120
    }
    return ended.map { started > $0 } ?? true
}

func modelName(_ raw: String?) -> String {
    guard let raw, !raw.isEmpty else { return "" }
    return raw.hasPrefix("gpt-") ? "GPT-" + raw.dropFirst(4) : raw
}

/// Runs a read-only query and hands each row to `row`. Returns false if the database or
/// the query could not be opened (for example after a schema change).
@discardableResult
private func query(_ path: String, _ sql: String, row: (OpaquePointer) -> Void) -> Bool {
    var db: OpaquePointer?
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt); sqlite3_close(db) }
    // Read-only first, which sees the app's latest writes. If that is refused (the folder
    // is not writable for the database's shared-memory file), read the file as a snapshot.
    let escaped = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
    for uri in ["file:\(escaped)?mode=ro", "file:\(escaped)?mode=ro&immutable=1"] {
        sqlite3_close(db)
        db = nil
        guard sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { continue }
        sqlite3_busy_timeout(db, 150)
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK { break }
        sqlite3_finalize(stmt)
        stmt = nil
    }
    guard let stmt else { return false }
    while sqlite3_step(stmt) == SQLITE_ROW { row(stmt) }
    return true
}

private func column(_ stmt: OpaquePointer, _ i: Int32) -> String? {
    sqlite3_column_text(stmt, i).map { String(cString: $0) }
}

private func oneLine(_ raw: String?) -> String {
    let first = (raw ?? "").split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    return text(first).map { $0.count > 90 ? String($0.prefix(90)) + "…" : $0 } ?? "Untitled"
}

/// Coding threads: interactive ones only, so no archived, empty or sub-agent threads.
/// A thread deleted in the app loses its row and an archived one is flagged; both drop out.
func loadCodingThreads(database: String? = stateDatabase(), history: String? = historyDatabase()) -> [Session] {
    guard let path = database else { return [] }
    let sql = """
        SELECT t.id, COALESCE(NULLIF(t.name, ''), NULLIF(t.title, ''), t.first_user_message),
               t.cwd, t.recency_at_ms, t.updated_at_ms, t.git_branch, t.model, t.rollout_path,
               r.first_unread_turn IS NOT NULL
        FROM threads t LEFT JOIN thread_read_receipts r ON r.thread_id = t.id
        WHERE t.archived = 0 AND t.preview <> '' AND t.attached_thread_parent_id IS NULL
              AND t.source NOT LIKE '{"subagent"%'
        ORDER BY t.recency_at_ms DESC LIMIT 200
        """
    let imported = importedThreads()
    let ends = turnEnds(database: history)
    let now = Date().timeIntervalSince1970 * 1000
    var out: [Session] = []
    query(path, sql) { stmt in
        guard out.count < maxItems, let id = column(stmt, 0) else { return }
        let recency = sqlite3_column_double(stmt, 3), updated = sqlite3_column_double(stmt, 4)
        // Skip imported Claude sessions unless they were carried on in ChatGPT afterwards.
        if let at = imported[id], recency <= at * 1000 { return }

        let cwd = column(stmt, 2) ?? ""
        var folder = (cwd as NSString).lastPathComponent
        if folder.isEmpty { folder = "No folder" }
        var status: Status = sqlite3_column_int(stmt, 8) != 0 ? .unread : .idle
        if now - updated < 3_600_000, let log = column(stmt, 7), isWorking(log: log) { status = .working }
        out.append(Session(id: id, source: .chatGPT, title: oneLine(column(stmt, 1)), folder: folder, cwd: cwd,
                           lastTouched: max(recency, status == .working ? updated : 0), status: status,
                           question: nil, model: modelName(column(stmt, 6)), branch: text(column(stmt, 5)),
                           // Lets the bell catch a turn too short to have been seen working.
                           turnEnded: status == .working ? 0 : ends[id] ?? 0))
    }
    return out
}

/// Ordinary chats, from the catalog the app keeps of the account's conversations. A chat
/// counts as working while the app lists it among its active turns, which it rarely does:
/// a reply in progress usually leaves no trace, but its end does (see `turnEnded` below).
/// A chat deleted in the app is removed from the catalog or flagged there as missing; both
/// drop out.
func loadChats(database: String = codexHome.appendingPathComponent("sqlite/codex.db").path) -> [Session] {
    let path = database
    guard FileManager.default.fileExists(atPath: path) else { return [] }
    var active: Set<String> = []
    let cutoff = (Date().timeIntervalSince1970 - 600) * 1000
    query(path, "SELECT thread_id FROM active_chat_turns WHERE observed_at_ms > \(Int(cutoff))") { stmt in
        if let id = column(stmt, 0) { active.insert(id) }
    }
    let sql = """
        SELECT thread_id, display_title, MAX(source_recency_at, source_updated_at), source_updated_at
        FROM local_thread_catalog
        WHERE source_kind = 'chatgpt' AND missing_candidate = 0
        ORDER BY 3 DESC LIMIT \(maxItems)
        """
    var out: [Session] = []
    query(path, sql) { stmt in
        guard let id = column(stmt, 0) else { return }
        out.append(Session(id: id, source: .chatGPT, title: oneLine(column(stmt, 1)), folder: "Chat", cwd: "",
                           lastTouched: sqlite3_column_double(stmt, 2) * 1000,
                           status: active.contains(id) ? .working : .idle,
                           question: nil, model: "", branch: nil,
                           // The app stamps a chat as updated when a reply has finished, not
                           // when the message is sent, so this is the end of its latest turn.
                           turnEnded: active.contains(id) ? 0 : sqlite3_column_double(stmt, 3) * 1000))
    }
    return out
}

func loadChatGPTSessions() -> [Session] {
    Array((loadCodingThreads() + loadChats()).sorted { $0.lastTouched > $1.lastTouched }.prefix(maxItems))
}
