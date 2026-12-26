import CommonCrypto
import Foundation
import os

// Where Claude Code keeps its state, worked out the way Claude Code does
// from CLAUDE_CONFIG_DIR, CLAUDE_SECURESTORAGE_CONFIG_DIR and
// CLAUDE_CODE_CUSTOM_OAUTH_URL.
struct ClaudeConfig {
    static let probedNames = ["CLAUDE_CONFIG_DIR", "CLAUDE_SECURESTORAGE_CONFIG_DIR", "CLAUDE_CODE_CUSTOM_OAUTH_URL"]

    let configDir: String?        // CLAUDE_CONFIG_DIR exactly as Claude Code sees it; nil when unset
    let storageDirEnv: String?    // CLAUDE_SECURESTORAGE_CONFIG_DIR; nil when unset (empty means ~/.claude)
    let customOAuth: Bool         // CLAUDE_CODE_CUSTOM_OAUTH_URL is set
    let home: String

    init(configDir: String?, storageDirEnv: String? = nil, customOAuth: Bool = false, home: String = NSHomeDirectory()) {
        self.configDir = configDir.flatMap { $0.isEmpty ? nil : $0 }
        self.storageDirEnv = storageDirEnv
        self.customOAuth = customOAuth
        self.home = home
    }

    init(environment env: [String: String], configDir: String?) {
        self.init(configDir: configDir, storageDirEnv: env["CLAUDE_SECURESTORAGE_CONFIG_DIR"],
                  customOAuth: !(env["CLAUDE_CODE_CUSTOM_OAUTH_URL"] ?? "").isEmpty)
    }

    // In order: --config-dir (remembered), CLAUDE_CONFIG_DIR, the remembered
    // --config-dir, then the login shell's variables (apps opened from Finder
    // don't inherit them; asked again on every launch, never stored),
    // otherwise ~/.claude.
    static func resolve(override: String?, remember: Bool, defaults: UserDefaults = .standard,
                        environment env: [String: String] = ProcessInfo.processInfo.environment,
                        probe: () -> [String: String]? = loginShellEnvironment) -> ClaudeConfig {
        if let value = override, !value.isEmpty {
            let dir = expandTilde(value)
            if remember { defaults.set(dir, forKey: "claudeConfigDir") }
            return ClaudeConfig(environment: env, configDir: dir)
        }
        if let value = env["CLAUDE_CONFIG_DIR"], !value.isEmpty { return ClaudeConfig(environment: env, configDir: value) }
        if let saved = defaults.string(forKey: "claudeConfigDir"), !saved.isEmpty { return ClaudeConfig(environment: env, configDir: saved) }
        if let shell = probe() { return ClaudeConfig(environment: shell, configDir: shell["CLAUDE_CONFIG_DIR"]) }
        return ClaudeConfig(environment: env, configDir: nil)
    }

    // Asks the login shell for the variables: first non-interactive (-lc),
    // then interactive (-lic) because many people export them in .zshrc.
    // Only /usr/bin tools run inside, so any shell syntax works (fish too).
    static func loginShellEnvironment() -> [String: String]? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        for flags in ["-lc", "-lic"] {
            let out = run(shell, [flags, "/usr/bin/printf '\\n@usagebar@\\n'; /usr/bin/env"], timeout: 5).out
            if let found = parseProbe(out), !found.isEmpty { return found }
        }
        return nil
    }

    // A marker skips anything the shell's startup files print.
    static func parseProbe(_ out: Data) -> [String: String]? {
        guard let text = String(data: out, encoding: .utf8),
              let marker = text.range(of: "@usagebar@\n", options: .backwards) else { return nil }
        var found: [String: String] = [:]
        for line in text[marker.upperBound...].split(separator: "\n") {
            for name in probedNames where line.hasPrefix(name + "=") { found[name] = String(line.dropFirst(name.count + 1)) }
        }
        return found
    }

    private static func expandTilde(_ path: String) -> String {
        path == "~" || path.hasPrefix("~/") ? NSHomeDirectory() + path.dropFirst() : path
    }

    private static func trimmed(_ path: String) -> String {
        var dir = path
        while dir.count > 1 && dir.hasSuffix("/") { dir.removeLast() }
        return dir
    }

    private var suffix: String { customOAuth ? "-custom-oauth" : "" }
    var isDefault: Bool { configDir == nil }
    var dir: String { ClaudeConfig.trimmed(configDir ?? home + "/.claude") }
    // Claude Code keeps .claude.json in the home dir unless CLAUDE_CONFIG_DIR is set.
    var stateFile: String { (configDir == nil ? home : dir) + "/.claude" + suffix + ".json" }
    // Credential file and lock dir: CLAUDE_SECURESTORAGE_CONFIG_DIR if set.
    var storageDir: String {
        guard let env = storageDirEnv else { return dir }
        return ClaudeConfig.trimmed(env.isEmpty ? home + "/.claude" : env)
    }
    var credentialsFile: String { storageDir + "/.credentials.json" }
    var refreshLock: String { storageDir + "/.oauth_refresh.lock" }
    var writeLock: String { storageDir + "/.storage-write.lock" }
    // Older Claude Code versions lock "<real path of the dir>.lock".
    var legacyRefreshLock: String {
        guard let real = realpath(storageDir, nil) else { return storageDir + ".lock" }
        defer { free(real) }
        return String(cString: real) + ".lock"
    }

    // Login Keychain service: unscoped for the default dir, otherwise scoped
    // by the first 8 hex chars of sha256 of the dir string exactly as set
    // (NFC, no tilde or trailing-slash cleanup), like Claude Code.
    var keychainService: String {
        let base = "Claude Code" + suffix + "-credentials"
        let scope = storageDirEnv.map { $0.isEmpty ? nil : $0 } ?? configDir
        guard let scope else { return base }
        let bytes = Array(scope.precomposedStringWithCanonicalMapping.utf8)
        var digest = [UInt8](repeating: 0, count: Int(CC_SHA256_DIGEST_LENGTH))
        CC_SHA256(bytes, CC_LONG(bytes.count), &digest)
        return base + "-" + digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }

    // Keychain account: $USER, or "claude-code-user" when the name has other characters.
    static func keychainAccount(_ user: String? = ProcessInfo.processInfo.environment["USER"]) -> String {
        let name = (user?.isEmpty == false ? user : nil) ?? NSUserName()
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        return !name.isEmpty && name.unicodeScalars.allSatisfy(allowed.contains) ? name : "claude-code-user"
    }
}

enum FetchResult {
    case usage(Usage, note: String?)
    case rateLimited(until: Date)
    case signInNeeded(token: String, message: String)   // don't use this access token again
    case failed(String)
}

// Test builds only (build.sh --test): USAGEBAR_TEST_SERVER (loopback only)
// points both endpoints at a local mock, so the token paths can be driven
// without touching a real account. Release builds always use the real hosts.
#if USAGEBAR_TESTS
private let testServer = ProcessInfo.processInfo.environment["USAGEBAR_TEST_SERVER"].flatMap {
    $0.hasPrefix("http://127.0.0.1:") ? $0 : nil
}
#else
private let testServer: String? = nil
#endif
let usageURL = URL(string: (testServer ?? "https://api.anthropic.com") + "/api/oauth/usage")!
let tokenURL = URL(string: (testServer ?? "https://platform.claude.com") + "/v1/oauth/token")!
private let session = URLSession(configuration: {
    let c = URLSessionConfiguration.ephemeral
    c.timeoutIntervalForRequest = 15
    c.requestCachePolicy = .reloadIgnoringLocalCacheData
    return c
}())

// Test builds only: USAGEBAR_TEST_FAULT names one simulated failure.
@inline(__always) func injectedFault(_ name: String) -> Bool {
#if USAGEBAR_TESTS
    return ProcessInfo.processInfo.environment["USAGEBAR_TEST_FAULT"] == name
#else
    return false
#endif
}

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
        do { return .usage(try parseUsage(data, fetchedAt: Date()), note: nil) } catch { return .failed("\(error)") }
    case 401: return .signInNeeded(token: token, message: signInMessage)
    case 429: return .rateLimited(until: retryDate(response.value(forHTTPHeaderField: "Retry-After"), now: Date()))
    default: return .failed("usage endpoint returned HTTP \(response.statusCode)")   // 403 too: not a sign-in problem
    }
}

let signInMessage = "Claude Code sign-in expired; run claude to sign in"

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

func send(_ request: URLRequest) -> (Data, HTTPURLResponse?) {
    let done = DispatchSemaphore(value: 0)
    // Set on URLSession's queue, read by the caller.
    let result = OSAllocatedUnfairLock<(Data, HTTPURLResponse?)>(initialState: (Data(), nil))
    session.dataTask(with: request) { data, response, _ in
        let answer = (data ?? Data(), response as? HTTPURLResponse)
        result.withLock { $0 = answer }
        done.signal()
    }.resume()
    done.wait()
    return result.withLock { $0 }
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
