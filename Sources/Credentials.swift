import Foundation

// Claude Code's own cap for one `security -i` command line. A longer line
// is cut into pieces by `security`, and the first piece stores a truncated
// credential, so nothing longer is ever sent.
let securityLineLimit = 4032

enum CredentialSource: Equatable { case keychain(service: String), file(path: String) }

struct Credential {
    let root: [String: Any]       // whole stored object; every field is preserved on rotation
    let source: CredentialSource
    var oauth: [String: Any] { root["claudeAiOauth"] as? [String: Any] ?? [:] }
    var accessToken: String { oauth["accessToken"] as? String ?? "" }
    var refreshToken: String { oauth["refreshToken"] as? String ?? "" }
    var expiresAt: Date? { (oauth["expiresAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) } }
    var expired: Bool { expiresAt.map { $0 < Date().addingTimeInterval(60) } ?? false }
}

enum CredentialRead { case found(Credential), missing, unreadable(String) }

func decodeCredential(_ data: Data, source: CredentialSource) -> Credential? {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
          let oauth = root["claudeAiOauth"] as? [String: Any],
          let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
    return Credential(root: root, source: source)
}

// Keychain first, as Claude Code does. Only when the Keychain has no usable
// item (missing, empty or unparsable) does Claude Code use the credential
// file; a locked or failing Keychain is an error, never a reason to use it.
// /usr/bin/security is already trusted by the item's ACL, so no prompt appears.
func readCredential(_ config: ClaudeConfig) -> CredentialRead {
    let service = config.keychainService
    var result = run("/usr/bin/security", ["find-generic-password", "-a", ClaudeConfig.keychainAccount(), "-w", "-s", service])
    if injectedFault("keychain-locked") { result = (36, Data()) }
    switch result.status {
    case 0:
        if let object = (try? JSONSerialization.jsonObject(with: result.out)) as? [String: Any] {
            guard object["claudeAiOauth"] != nil else { return .missing }
            return decodeCredential(result.out, source: .keychain(service: service)).map { .found($0) } ?? .missing
        }
    case 44: break
    case 36: return .unreadable("the Keychain is locked")
    default: return .unreadable("the Keychain could not be read (security exit \(result.status))")
    }
    let path = config.credentialsFile
    guard let data = FileManager.default.contents(atPath: path) else { return .missing }
    return decodeCredential(data, source: .file(path: path)).map { .found($0) } ?? .missing
}

// The exact text Claude Code stores: JSON with every character outside
// printable ASCII escaped as \uXXXX (so `security -w` prints it as text,
// not hex). nil unless it parses back to the same object.
func credentialText(_ root: [String: Any]) -> Data? {
    guard JSONSerialization.isValidJSONObject(root),
          let json = try? JSONSerialization.data(withJSONObject: root, options: [.withoutEscapingSlashes, .sortedKeys]),
          let text = String(data: json, encoding: .utf8) else { return nil }
    var out = ""
    for unit in text.utf16 {
        if (0x20...0x7E).contains(unit), let scalar = Unicode.Scalar(unit) { out.unicodeScalars.append(scalar) }
        else { out += String(format: "\\u%04x", unit) }
    }
    let data = Data(out.utf8)
    guard let back = (try? JSONSerialization.jsonObject(with: data)) as? NSDictionary, back.isEqual(to: root) else { return nil }
    return data
}

func keychainCommand(_ text: Data, service: String) -> String {
    let hex = text.map { String(format: "%02x", $0) }.joined()
    return "add-generic-password -U -a \"\(ClaudeConfig.keychainAccount())\" -s \"\(service)\" -X \"\(hex)\"\n"
}

// Writes the credential and reads it back; true only when the store now
// holds exactly `text`.
func storeCredential(_ text: Data, to source: CredentialSource, fault: String) -> Bool {
    if injectedFault(fault) { return false }
    switch source {
    case .keychain(let service):
        let command = keychainCommand(text, service: service)
        guard command.utf8.count <= securityLineLimit else { return false }
        // security -i reads commands from stdin, so the secret never hits argv.
        // -U updates the item in place, keeping its access control list.
        run("/usr/bin/security", ["-i"], input: Data(command.utf8))
        // security -i can exit 0 after a failed command: verify by reading back.
        let check = run("/usr/bin/security", ["find-generic-password", "-a", ClaudeConfig.keychainAccount(), "-w", "-s", service])
        return check.status == 0 && (check.out.last == 0x0A ? check.out.dropLast() : check.out) == text
    case .file(let path):
        guard credentialFileProblem(path) == nil else { return false }
        let url = URL(fileURLWithPath: path)
        do {
            try text.write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        } catch { return false }
        return FileManager.default.contents(atPath: path) == text
    }
}

// An atomic write would replace a symlink (or anything odd) with a plain file.
func credentialFileProblem(_ path: String) -> String? {
    var info = stat()
    guard lstat(path, &info) == 0 else { return "the credential file cannot be inspected" }
    return info.st_mode & S_IFMT == S_IFREG ? nil : "the credential file is a symlink or not a plain file"
}

// Claude Code's locks are proper-lockfile directories, stale once their
// mtime is older than `stale` seconds (holders touch them while working).
final class LockDir {
    enum Outcome { case taken, busy, failed(String) }
    let path: String
    private let stale: TimeInterval
    private var held = false

    init(_ path: String, stale: TimeInterval) { self.path = path; self.stale = stale }

    func take() -> Outcome {
        if mkdir(path, 0o755) == 0 { held = true; return .taken }
        let error = errno
        guard error == EEXIST else { return .failed(String(cString: strerror(error))) }
        let modified = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date
        guard let modified, Date().timeIntervalSince(modified) > stale else { return .busy }
        rmdir(path)
        guard mkdir(path, 0o755) == 0 else { return .busy }
        held = true
        return .taken
    }

    func touch() { if held { utimes(path, nil) } }
    func release() { if held { rmdir(path); held = false } }
}
