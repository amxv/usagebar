import CommonCrypto
import Foundation

// Claude Code's config dir: --config-dir, CLAUDE_CONFIG_DIR, the remembered
// choice, or the login shell's CLAUDE_CONFIG_DIR (apps opened from Finder
// don't inherit shell variables), otherwise ~/.claude.
struct ClaudeConfig {
    let dir: String
    let isDefault: Bool

    static func resolve(override: String? = nil, remember: Bool) -> ClaudeConfig {
        let defaults = UserDefaults.standard
        let home = NSHomeDirectory() + "/.claude"
        if let value = override ?? ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"], !value.isEmpty {
            let dir = normalize(value)
            if remember { defaults.set(dir, forKey: "claudeConfigDir") }
            return ClaudeConfig(dir: dir, isDefault: false)
        }
        if let saved = defaults.string(forKey: "claudeConfigDir"), !saved.isEmpty {
            return ClaudeConfig(dir: saved, isDefault: saved == home)
        }
        if let probed = loginShellConfigDir() {
            let dir = normalize(probed)
            if remember { defaults.set(dir, forKey: "claudeConfigDir") }
            return ClaudeConfig(dir: dir, isDefault: false)
        }
        return ClaudeConfig(dir: home, isDefault: true)
    }

    // Asks an interactive login shell (where CLAUDE_CONFIG_DIR is usually
    // exported) once; a marker skips anything the rc files print.
    private static func loginShellConfigDir() -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let out = run(shell, ["-lic", "printf '\\n@usagebar@%s' \"$CLAUDE_CONFIG_DIR\""], timeout: 5).out
        guard let text = String(data: out, encoding: .utf8), let marker = text.range(of: "@usagebar@", options: .backwards) else { return nil }
        let value = text[marker.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    private static func normalize(_ path: String) -> String {
        var dir = (path as NSString).expandingTildeInPath
        while dir.count > 1 && dir.hasSuffix("/") { dir.removeLast() }
        return dir
    }

    var stateFile: String { dir + "/.claude.json" }
    var refreshLock: String { dir + "/.oauth_refresh.lock" }

    // Claude Code stores the OAuth credential in the login Keychain under a
    // service scoped by the first 8 hex chars of sha256(config dir).
    var keychainServices: [String] {
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        let bytes = Array(dir.utf8)
        CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
        let hash = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        let scoped = "Claude Code-credentials-" + hash
        return isDefault ? ["Claude Code-credentials", scoped] : [scoped]
    }
}

struct Credential {
    let root: [String: Any]       // whole stored object; every field is preserved on rotation
    let oauth: [String: Any]
    let service: String?          // Keychain service, or nil for <dir>/.credentials.json
    var accessToken: String { oauth["accessToken"] as? String ?? "" }
    var refreshToken: String { oauth["refreshToken"] as? String ?? "" }
    var expiresAt: Date? { (oauth["expiresAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } }
    var expired: Bool { expiresAt.map { $0 < Date().addingTimeInterval(60) } ?? false }
}

enum FetchResult {
    case usage(Usage)
    case rateLimited(until: Date)
    case signInNeeded(token: String)   // this access token can't be used or refreshed
    case failed(String)
}

// USAGEBAR_TEST_SERVER (loopback only) lets the self-test drive the refresh
// path against a local mock without touching the real account.
private let testServer = ProcessInfo.processInfo.environment["USAGEBAR_TEST_SERVER"].flatMap {
    $0.hasPrefix("http://127.0.0.1:") ? $0 : nil
}
let usageURL = URL(string: (testServer ?? "https://api.anthropic.com") + "/api/oauth/usage")!
private let tokenURL = URL(string: (testServer ?? "https://platform.claude.com") + "/v1/oauth/token")!
private let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"   // Claude Code's public OAuth client
private let session = URLSession(configuration: {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 15
    c.requestCachePolicy = .reloadIgnoringLocalCacheData
    return c
}())

// Runs a short-lived tool with optional stdin; secrets go through stdin, never argv.
@discardableResult
func run(_ tool: String, _ args: [String], input: Data? = nil, timeout: TimeInterval = 10) -> (status: Int32, out: Data) {
    let process = Process(), out = Pipe(), inp = Pipe()
    process.executableURL = URL(fileURLWithPath: tool)
    process.arguments = args
    process.standardOutput = out
    process.standardError = FileHandle.nullDevice
    process.standardInput = input == nil ? FileHandle.nullDevice : inp
    do { try process.run() } catch { return (-1, Data()) }
    if let input { inp.fileHandleForWriting.write(input); try? inp.fileHandleForWriting.close() }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if process.isRunning { process.terminate() } }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, data)
}

// Keychain first (as Claude Code does), then the plaintext credential file.
// /usr/bin/security is already trusted by the item's ACL, so no prompt appears.
func readCredential(_ config: ClaudeConfig) -> Credential? {
    for service in config.keychainServices {
        let result = run("/usr/bin/security", ["find-generic-password", "-a", NSUserName(), "-w", "-s", service])
        if result.status == 0, let credential = decodeCredential(result.out, service: service) { return credential }
    }
    let path = config.dir + "/.credentials.json"
    guard let data = FileManager.default.contents(atPath: path) else { return nil }
    return decodeCredential(data, service: nil)
}

func decodeCredential(_ data: Data, service: String?) -> Credential? {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let oauth = root["claudeAiOauth"] as? [String: Any],
          let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
    return Credential(root: root, oauth: oauth, service: service)
}

func fetchUsage(token: String) -> FetchResult {
    var request = URLRequest(url: usageURL)
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("usagebar", forHTTPHeaderField: "User-Agent")
    let (data, response) = send(request)
    guard let response else { return .failed("usage endpoint unreachable") }
    switch response.statusCode {
    case 200:
        do { return .usage(try parseUsage(data, fetchedAt: Date())) } catch { return .failed("\(error)") }
    case 401, 403: return .signInNeeded(token: token)
    case 429: return .rateLimited(until: retryDate(response.value(forHTTPHeaderField: "Retry-After"), now: Date()))
    default: return .failed("usage endpoint returned HTTP \(response.statusCode)")
    }
}

// Retry-After is seconds or an HTTP date. The endpoint has been seen sending
// "Retry-After: 0" while still limiting, so anything under a minute (or
// missing) means the default 5 minutes; capped at an hour.
func retryDate(_ header: String?, now: Date) -> Date {
    var wait: TimeInterval = 0
    if let header = header?.trimmingCharacters(in: .whitespaces) {
        if let seconds = Double(header) { wait = seconds }
        else {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "GMT")
            f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = f.date(from: header) { wait = date.timeIntervalSince(now) }
        }
    }
    return now.addingTimeInterval(wait < 60 ? 300 : min(wait, 3600))
}

private func send(_ request: URLRequest) -> (Data, HTTPURLResponse?) {
    let done = DispatchSemaphore(value: 0)
    var result: (Data, HTTPURLResponse?) = (Data(), nil)
    session.dataTask(with: request) { data, response, _ in
        result = (data ?? Data(), response as? HTTPURLResponse); done.signal()
    }.resume()
    done.wait()
    return result
}

enum RefreshResult: Equatable { case refreshed, notNeeded, busy, rejected, failed(String) }

// Rotates an expired token. Holds Claude Code's own refresh lock (a
// proper-lockfile directory, stale after 60s) and re-reads the credential
// inside it, because a running Claude Code may already have rotated it.
func refreshCredential(_ config: ClaudeConfig, force: Bool, staleToken: String? = nil) -> RefreshResult {
    let fm = FileManager.default
    if mkdir(config.refreshLock, 0o755) != 0 {
        let modified = (try? fm.attributesOfItem(atPath: config.refreshLock)[.modificationDate]) as? Date
        guard let modified, Date().timeIntervalSince(modified) > 60 else { return .busy }
        rmdir(config.refreshLock)
        guard mkdir(config.refreshLock, 0o755) == 0 else { return .busy }
    }
    defer { rmdir(config.refreshLock) }
    guard let current = readCredential(config) else { return .failed("Claude Code credential not found") }
    if !current.expired && !(force && current.accessToken == staleToken) { return .notNeeded }
    let refresh = current.refreshToken
    guard !refresh.isEmpty else { return .rejected }
    var fields = ["grant_type": "refresh_token", "refresh_token": refresh, "client_id": clientID]
    if let scopes = current.oauth["scopes"] as? [String], !scopes.isEmpty { fields["scope"] = scopes.joined(separator: " ") }
    var request = URLRequest(url: tokenURL)
    request.httpMethod = "POST"
    request.httpBody = try? JSONSerialization.data(withJSONObject: fields)
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let (data, response) = send(request)
    guard let response else { return .failed("token endpoint unreachable") }
    guard response.statusCode == 200 else {
        return response.statusCode == 400 || response.statusCode == 401
            ? .rejected : .failed("token endpoint returned HTTP \(response.statusCode)")
    }
    guard let updated = rotatedCredential(current.root, response: data, now: Date()) else { return .failed("invalid token response") }
    return store(updated, config: config, service: current.service) ? .refreshed : .failed("could not save rotated credential")
}

// Applies a token response to the stored object, preserving every other field.
func rotatedCredential(_ root: [String: Any], response: Data, now: Date) -> Data? {
    guard let body = (try? JSONSerialization.jsonObject(with: response)) as? [String: Any],
          let access = body["access_token"] as? String, !access.isEmpty,
          let expiresIn = (body["expires_in"] as? NSNumber)?.doubleValue, expiresIn >= 1, expiresIn <= 7 * 86400,
          var oauth = root["claudeAiOauth"] as? [String: Any] else { return nil }
    oauth["accessToken"] = access
    if let refresh = body["refresh_token"] as? String, !refresh.isEmpty { oauth["refreshToken"] = refresh }
    oauth["expiresAt"] = Int64((now.timeIntervalSince1970 + expiresIn) * 1000)
    var updated = root
    updated["claudeAiOauth"] = oauth
    return try? JSONSerialization.data(withJSONObject: updated, options: [.withoutEscapingSlashes])
}

private func store(_ data: Data, config: ClaudeConfig, service: String?) -> Bool {
    guard let service else {
        let url = URL(fileURLWithPath: config.dir + "/.credentials.json")
        do {
            try data.write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch { return false }
    }
    // security -i reads commands from stdin, so the secret never hits argv.
    // -U updates the item in place, keeping its access control list.
    let hex = data.map { String(format: "%02x", $0) }.joined()
    let command = "add-generic-password -U -a \"\(NSUserName())\" -s \"\(service)\" -X \(hex)\n"
    run("/usr/bin/security", ["-i"], input: Data(command.utf8))
    // security -i can exit 0 after a failed command: verify by reading back.
    let check = run("/usr/bin/security", ["find-generic-password", "-a", NSUserName(), "-w", "-s", service])
    return check.status == 0 && check.out.trimmingSuffixNewline() == data
}

private extension Data {
    func trimmingSuffixNewline() -> Data { last == 0x0A ? dropLast() : self }
}

// Claude Code caches its own usage-endpoint reads in .claude.json. Adopt
// that copy (free and often fresh) when it belongs to the signed-in account.
func cachedUsage(stateFile: String) -> Usage? {
    guard let data = FileManager.default.contents(atPath: stateFile),
          let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let cache = root["cachedUsageUtilization"] as? [String: Any],
          let fetched = (cache["fetchedAtMs"] as? NSNumber)?.doubleValue,
          let utilization = cache["utilization"] as? [String: Any] else { return nil }
    let account = (root["oauthAccount"] as? [String: Any])?["accountUuid"] as? String
    if let owner = cache["accountUuid"] as? String, owner != account { return nil }
    return try? parseUsage(utilization, fetchedAt: Date(timeIntervalSince1970: fetched / 1000))
}
