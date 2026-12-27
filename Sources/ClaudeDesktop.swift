import Foundation
import CommonCrypto

// The Claude desktop app's own login, so the limits show with no sign-in step. The app
// keeps it encrypted: an OAuth token under `oauth:tokenCacheV2` in its config.json, sealed
// with the "Claude Safe Storage" key macOS holds for it. We read that key through the same
// `security` tool we use elsewhere, decrypt the token in memory, and use it exactly as the
// Keychain login is used. The token is never written, logged or refreshed; the desktop app
// renews it while it runs. The format is Electron's safeStorage (AES-128-CBC, a key from
// PBKDF2-SHA1 over the Safe Storage password); it is an internal detail of the other app
// and can change without notice, so every step fails quietly and the Keychain login remains
// the fallback. Read-only throughout.

private let safeStorageService = "Claude Safe Storage"
private let configRelativePath = "Library/Application Support/Claude/config.json"
private let desktopCacheKeys = ["oauth:tokenCacheV2", "oauth:tokenCache"]

// Electron safeStorage constants.
private let electronSalt = "saltysalt"
private let electronIterations: UInt32 = 1003
private let electronKeyLength = 16              // AES-128
private let electronPrefix = Data([0x76, 0x31, 0x30])  // "v10"

/// The AES key, derived once from the Safe Storage password and kept for the process. Nil
/// until the first successful read; `desktopKeyTriedAt` keeps a denied Keychain prompt from
/// coming back on every refresh.
private var desktopKey: Data?
private var desktopKeyTriedAt = Date.distantPast

/// Claude desktop's login, or why there is none. Shares `Login` with the Keychain reader.
func claudeDesktopLogin(now: Date = Date()) -> Login {
    guard let key = desktopAESKey() else {
        return .missing(UsageFailure(hint: signInHint, detail: "the Claude desktop login could not be read"))
    }
    let config = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(configRelativePath)
    guard let data = try? Data(contentsOf: config) else {
        return .missing(UsageFailure(hint: signInHint, detail: "the Claude desktop app has no saved login"))
    }
    return claudeDesktopLogin(fromConfig: data, key: key, now: now)
}

/// The same, from raw config.json bytes and the AES key, so the self-test can exercise the
/// whole decrypt-and-parse path without touching the real Keychain or config file.
func claudeDesktopLogin(fromConfig data: Data, key: Data, now: Date) -> Login {
    guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        return .missing(UsageFailure(hint: signInHint, detail: "the Claude desktop config could not be read"))
    }
    for cacheKey in desktopCacheKeys {
        guard let encrypted = json[cacheKey] as? String, !encrypted.isEmpty,
              let decrypted = electronDecrypt(encrypted, key: key),
              let found = desktopCredential(fromDecrypted: decrypted, now: now)
        else { continue }
        if let expires = found.expires, expires < now { return .expired }
        return .ok(token: found.token, expires: found.expires)
    }
    return .missing(UsageFailure(hint: signInHint, detail: "the Claude desktop app holds no usable login"))
}

/// Picks the usable login out of the decrypted cache. The desktop app stores several, one
/// per client and scope set; only one carrying `user:profile` can read the usage endpoint
/// (an inference-only token is answered with a permanent 429). Prefer that scope, then a
/// live token, then the latest expiry, so the choice does not wander between launches.
func desktopCredential(fromDecrypted data: Data, now: Date) -> (token: String, expires: Date?)? {
    // The single-login shape, like the Keychain entry: { "claudeAiOauth": { ... } }.
    if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        if let oauth = root["claudeAiOauth"] as? [String: Any],
           let token = oauth["accessToken"] as? String, !token.isEmpty {
            return (token, expiryDate(oauth["expiresAt"]))
        }
        // The multi-login shape: keys like "acct:...|client:org:api:scopes" → { token, expiresAt }.
        struct Candidate { let token: String; let expires: Date?; let profile: Bool; let live: Bool }
        let candidates: [Candidate] = root.compactMap { key, value in
            guard let entry = value as? [String: Any],
                  let token = entry["token"] as? String, token.hasPrefix("sk-ant-") else { return nil }
            let expires = expiryDate(entry["expiresAt"])
            return Candidate(token: token, expires: expires,
                             profile: key.contains("user:profile"),
                             live: expires.map { $0 > now } ?? true)
        }
        let best = candidates.max { a, b in
            if a.profile != b.profile { return !a.profile }
            if a.live != b.live { return !a.live }
            return (a.expires ?? .distantPast) < (b.expires ?? .distantPast)
        }
        if let best { return (best.token, best.expires) }
    }
    return nil
}

/// Accepts an expiry as milliseconds since the epoch (a number or numeric string) or an
/// ISO-8601 string, the shapes the desktop app uses.
private func expiryDate(_ value: Any?) -> Date? {
    let ms = num(value)
    if ms > 0 { return Date(timeIntervalSince1970: ms / 1000) }
    if let s = value as? String {
        for f in isoFormats { if let d = f.date(from: s) { return d } }
    }
    return nil
}

/// The AES key, derived from the Safe Storage password. Cached for the process; a failed
/// read (for instance a declined Keychain prompt) is not retried for an hour, so the prompt
/// does not return on every refresh.
private func desktopAESKey() -> Data? {
    if let desktopKey { return desktopKey }
    guard Date().timeIntervalSince(desktopKeyTriedAt) > 3600 else { return nil }
    desktopKeyTriedAt = Date()
    guard let password = runTool("/usr/bin/security", ["find-generic-password", "-s", safeStorageService, "-w"]),
          let text = String(data: password, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !text.isEmpty
    else { return nil }
    desktopKey = deriveElectronKey(password: text)
    return desktopKey
}

/// PBKDF2-SHA1 over the Safe Storage password, the way Electron derives its key.
func deriveElectronKey(password: String) -> Data {
    let pw = Array(password.utf8), salt = Array(electronSalt.utf8)
    var out = [UInt8](repeating: 0, count: electronKeyLength)
    _ = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), pw, pw.count, salt, salt.count,
                             CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1), electronIterations,
                             &out, electronKeyLength)
    return Data(out)
}

/// Decrypts a base64 "v10"-prefixed Electron safeStorage value. Nil on any mismatch.
func electronDecrypt(_ base64: String, key: Data) -> Data? {
    guard let raw = Data(base64Encoded: base64), raw.count > electronPrefix.count,
          raw.prefix(electronPrefix.count) == electronPrefix else { return nil }
    let cipher = Data(raw.dropFirst(electronPrefix.count))
    guard cipher.count >= kCCBlockSizeAES128 else { return nil }
    return electronAES(CCOperation(kCCDecrypt), cipher, key: key)
}

/// AES-128-CBC with the fixed 16-space IV the format uses.
private func electronAES(_ op: CCOperation, _ input: Data, key: Data) -> Data? {
    let iv = [UInt8](repeating: 0x20, count: kCCBlockSizeAES128)
    var out = [UInt8](repeating: 0, count: input.count + kCCBlockSizeAES128)
    var moved = 0
    let status = input.withUnsafeBytes { inPtr in
        key.withUnsafeBytes { keyPtr in
            CCCrypt(op, CCAlgorithm(kCCAlgorithmAES128), CCOptions(kCCOptionPKCS7Padding),
                    keyPtr.baseAddress, electronKeyLength, iv,
                    inPtr.baseAddress, input.count, &out, out.count, &moved)
        }
    }
    return status == kCCSuccess ? Data(out.prefix(moved)) : nil
}

/// Seals a value the way the desktop app does, so the self-test can make a config to read.
/// Test-only: the fixed IV the format uses is unsafe for real encryption, so this is never
/// used to seal anything Sessionbar stores.
func electronEncryptForTest(_ plaintext: Data, key: Data) -> String {
    var sealed = electronPrefix
    sealed.append(electronAES(CCOperation(kCCEncrypt), plaintext, key: key) ?? Data())
    return sealed.base64EncodedString()
}
