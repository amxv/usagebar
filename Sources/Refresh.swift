import Foundation

// Token refresh that can never sign anyone out of Claude Code. A refresh
// token is single-use: once POSTed, the stored one is dead. So usagebar
// only POSTs after proving the new credential will save:
//   - Claude Code's refresh locks and its credential store's write lock
//     are held throughout, so nothing else writes the credential meanwhile;
//   - the credential is in a layout usagebar writes exactly as Claude Code
//     does (no Keychain overflow items, fits one `security -i` line even
//     with longer tokens, not a symlinked file, round-trips unchanged);
//   - the store takes a test write of the unchanged credential, byte-exact.
// Otherwise it stays read-only and waits for Claude Code to refresh.

enum RefreshResult: Equatable {
    case refreshed, notNeeded, busy, rejected
    case readOnly(String)          // can't refresh safely; nothing was sent
    case failed(String)
    case unsaved(token: String)    // refreshed, but the save failed; kept in memory and retried
}

let clientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"   // Claude Code's public OAuth client
private let tokenGrowth = 128                           // headroom per token for the saved size check

// Why this credential can't be rotated safely, or nil.
func refreshBlocker(_ credential: Credential, config: ClaudeConfig) -> String? {
    if config.customOAuth { return "Claude Code uses a custom OAuth server" }
    if credential.root["keychainOverflow"] != nil { return "Claude Code split its credential across several Keychain items" }
    guard credentialText(credential.root) != nil else { return "the credential would not be saved unchanged" }
    switch credential.source {
    case .keychain(let service):
        var padded = credential.oauth
        padded["accessToken"] = String(repeating: "x", count: credential.accessToken.count + tokenGrowth)
        padded["refreshToken"] = String(repeating: "x", count: credential.refreshToken.count + tokenGrowth)
        var root = credential.root
        root["claudeAiOauth"] = padded
        guard let text = credentialText(root), keychainCommand(text, service: service).utf8.count <= securityLineLimit else {
            return "the credential is too large to save through security -i"
        }
    case .file(let path):
        if let problem = credentialFileProblem(path) { return problem }
    }
    return nil
}

// Takes Claude Code's locks in its order: the refresh lock, the legacy
// lock beside the dir, then the credential store's write lock.
private func withLocks(_ config: ClaudeConfig, _ body: ([LockDir]) -> RefreshResult) -> RefreshResult {
    let locks = [LockDir(config.refreshLock, stale: 60), LockDir(config.legacyRefreshLock, stale: 60), LockDir(config.writeLock, stale: 15)]
    defer { locks.reversed().forEach { $0.release() } }
    for lock in locks {
        switch lock.take() {
        case .taken: continue
        case .busy: return .busy
        case .failed(let why): return .failed("cannot take Claude Code's lock \((lock.path as NSString).abbreviatingWithTildeInPath): \(why)")
        }
    }
    return body(locks)
}

// Rotates an expired (or, with force, a rejected) token. Re-reads the
// credential inside the locks, because Claude Code may already have rotated it.
// `pending` receives a rotated credential that could not be saved.
func refreshCredential(_ config: ClaudeConfig, force: Bool, staleToken: String? = nil, pending: inout PendingSave?) -> RefreshResult {
    if config.customOAuth { return .readOnly("Claude Code uses a custom OAuth server") }
    return withLocks(config) { locks in
        let current: Credential
        switch readCredential(config) {
        case .found(let credential): current = credential
        case .missing: return .failed("Claude Code credential not found")
        case .unreadable(let why): return .readOnly(why)
        }
        if !current.expired && !(force && current.accessToken == staleToken) { return .notNeeded }
        guard !current.refreshToken.isEmpty else { return .rejected }
        if let why = refreshBlocker(current, config: config) { return .readOnly(why) }
        guard let same = credentialText(current.root), storeCredential(same, to: current.source, fault: "probe-write") else {
            return .readOnly("the credential store did not accept a test write")
        }
        locks.forEach { $0.touch() }
        let (data, response) = send(tokenRequest(current))
        locks.forEach { $0.touch() }
        guard let response else { return .failed("token endpoint unreachable") }
        guard response.statusCode == 200 else {
            return response.statusCode == 400 || response.statusCode == 401
                ? .rejected : .failed("token endpoint returned HTTP \(response.statusCode)")
        }
        guard let rotated = rotatedCredential(current.root, response: data, now: Date()),
              let oauth = rotated["claudeAiOauth"] as? [String: Any] else { return .failed("invalid token response") }
        return save(oauth, config: config, posted: current.refreshToken, source: current.source, pending: &pending)
    }
}

private func tokenRequest(_ credential: Credential) -> URLRequest {
    // The stored client and scopes, as Claude Code sends them.
    var fields = ["grant_type": "refresh_token", "refresh_token": credential.refreshToken,
                  "client_id": credential.oauth["clientId"] as? String ?? clientID]
    if let scopes = credential.oauth["scopes"] as? [String], !scopes.isEmpty { fields["scope"] = scopes.joined(separator: " ") }
    var request = URLRequest(url: tokenURL, timeoutInterval: 10)   // the write lock goes stale after 15 s
    request.httpMethod = "POST"
    request.httpBody = try? JSONSerialization.data(withJSONObject: fields)
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    return request
}

// Applies a token response to the stored object, preserving every other field.
func rotatedCredential(_ root: [String: Any], response: Data, now: Date) -> [String: Any]? {
    guard let body = (try? JSONSerialization.jsonObject(with: response)) as? [String: Any],
          let access = body["access_token"] as? String, !access.isEmpty,
          let expiresIn = (body["expires_in"] as? NSNumber)?.doubleValue, expiresIn >= 1, expiresIn <= 7 * 86400,
          var oauth = root["claudeAiOauth"] as? [String: Any] else { return nil }
    oauth["accessToken"] = access
    if let refresh = body["refresh_token"] as? String, !refresh.isEmpty { oauth["refreshToken"] = refresh }
    oauth["expiresAt"] = Int64((now.timeIntervalSince1970 + expiresIn) * 1000)
    var updated = root
    updated["claudeAiOauth"] = oauth
    return updated
}

// A rotated credential whose save failed, in memory only. The Engine keeps
// it between reads and lends it to the read that is running.
struct PendingSave {
    fileprivate let store: String
    fileprivate let oauth: Data       // the rotated claudeAiOauth object, as JSON
    fileprivate let posted: String
    fileprivate let source: CredentialSource
}

// Saves onto what is stored now (keeping any section written meanwhile),
// only while it still holds the refresh token we posted: a credential that
// Claude Code stored since then always wins.
private func save(_ oauth: [String: Any], config: ClaudeConfig, posted: String, source: CredentialSource, pending: inout PendingSave?) -> RefreshResult {
    for attempt in 0..<3 {
        if attempt > 0 { usleep(200_000) }
        guard case .found(let stored) = readCredential(config) else { continue }
        guard stored.refreshToken == posted, stored.source == source else { pending = nil; return .notNeeded }
        guard stored.root["keychainOverflow"] == nil else { break }
        var root = stored.root
        root["claudeAiOauth"] = oauth
        if let text = credentialText(root), storeCredential(text, to: source, fault: "final-write") { pending = nil; return .refreshed }
    }
    pending = (try? JSONSerialization.data(withJSONObject: oauth)).map {
        PendingSave(store: config.storageDir + "|" + config.keychainService, oauth: $0, posted: posted, source: source)
    }
    return .unsaved(token: oauth["accessToken"] as? String ?? "")
}

// Retries a pending save; .unsaved(token) while it is still pending, nil
// when there is nothing (left) to save.
func retryPendingSave(_ config: ClaudeConfig, pending: inout PendingSave?) -> RefreshResult? {
    guard let saved = pending, saved.store == config.storageDir + "|" + config.keychainService,
          let oauth = (try? JSONSerialization.jsonObject(with: saved.oauth)) as? [String: Any] else { return nil }
    let result = withLocks(config) { _ in save(oauth, config: config, posted: saved.posted, source: saved.source, pending: &pending) }
    if result == .busy { return .unsaved(token: oauth["accessToken"] as? String ?? "") }
    if case .unsaved = result { return result }
    return nil
}

let unsavedNote = "Refreshed Claude Code's sign-in but could not save it yet; retrying"
