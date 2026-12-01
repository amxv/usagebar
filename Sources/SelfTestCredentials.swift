import Foundation

// Self-test cases for config-dir resolution, Keychain naming and the
// rules that decide whether a refresh is safe. No Keychain access.
func credentialChecks(_ check: (String, Bool) -> Void) {
    let home = "/tmp/home-test"
    func config(_ dir: String?, storage: String? = nil, custom: Bool = false) -> ClaudeConfig {
        ClaudeConfig(configDir: dir, storageDirEnv: storage, customOAuth: custom, home: home)
    }

    // Names and paths, as Claude Code derives them.
    let base = config(nil)
    check("config: default dir uses the unscoped Keychain service", base.keychainService == "Claude Code-credentials")
    check("config: default dir keeps .claude.json in the home dir", base.stateFile == home + "/.claude.json")
    check("config: default credential file and locks in ~/.claude", base.credentialsFile == home + "/.claude/.credentials.json"
          && base.refreshLock == home + "/.claude/.oauth_refresh.lock" && base.writeLock == home + "/.claude/.storage-write.lock")
    let custom = config("/tmp/claude-test")
    check("config: custom dir scopes the service by sha256(dir)", custom.keychainService == "Claude Code-credentials-9adeedd0")
    check("config: custom dir keeps .claude.json inside it", custom.stateFile == "/tmp/claude-test/.claude.json")
    let slash = config("/tmp/claude-test/")
    check("config: trailing slash hashed as set, paths trimmed",
          slash.keychainService == "Claude Code-credentials-fb3a03a5" && slash.dir == "/tmp/claude-test")
    check("config: dir NFC-normalized before hashing", config("/tmp/cafe\u{301}").keychainService == "Claude Code-credentials-0873cca0")
    let storage = config("/tmp/claude-test", storage: "/tmp/secure-test")
    check("config: CLAUDE_SECURESTORAGE_CONFIG_DIR scopes service, file and locks",
          storage.keychainService == "Claude Code-credentials-d5b8735b" && storage.credentialsFile == "/tmp/secure-test/.credentials.json"
          && storage.refreshLock == "/tmp/secure-test/.oauth_refresh.lock" && storage.stateFile == "/tmp/claude-test/.claude.json")
    let emptyStorage = config("/tmp/claude-test", storage: "")
    check("config: empty CLAUDE_SECURESTORAGE_CONFIG_DIR means unscoped ~/.claude",
          emptyStorage.keychainService == "Claude Code-credentials" && emptyStorage.writeLock == home + "/.claude/.storage-write.lock")
    let oauth = config("/tmp/claude-test", custom: true)
    check("config: custom OAuth URL changes service and state file",
          oauth.keychainService == "Claude Code-custom-oauth-credentials-9adeedd0" && oauth.stateFile == "/tmp/claude-test/.claude-custom-oauth.json")
    check("config: Keychain account is $USER", ClaudeConfig.keychainAccount("some.user_1-x") == "some.user_1-x")
    check("config: unusual user names use claude-code-user",
          ClaudeConfig.keychainAccount("some user") == "claude-code-user" && ClaudeConfig.keychainAccount("jos\u{e9}") == "claude-code-user")

    // Which dir: flag (remembered) > environment > remembered flag > login shell (never stored) > default.
    let suite = "usagebar-selftest-config-\(getpid())"
    if let prefs = UserDefaults(suiteName: suite) {
        var probes = 0
        let shell: () -> [String: String]? = { probes += 1; return ["CLAUDE_CONFIG_DIR": "/tmp/from-shell"] }
        let none: () -> [String: String]? = { probes += 1; return nil }
        check("resolve: default when nothing is set", ClaudeConfig.resolve(override: nil, remember: true, defaults: prefs, environment: [:], probe: none).isDefault)
        let probed = ClaudeConfig.resolve(override: nil, remember: true, defaults: prefs, environment: [:], probe: shell)
        check("resolve: login shell value used but not stored", probed.dir == "/tmp/from-shell" && prefs.string(forKey: "claudeConfigDir") == nil)
        let env = ClaudeConfig.resolve(override: nil, remember: true, defaults: prefs, environment: ["CLAUDE_CONFIG_DIR": "/tmp/from-env"], probe: shell)
        check("resolve: environment wins and is not stored", env.dir == "/tmp/from-env" && prefs.string(forKey: "claudeConfigDir") == nil)
        let flag = ClaudeConfig.resolve(override: "/tmp/from-flag", remember: true, defaults: prefs, environment: ["CLAUDE_CONFIG_DIR": "/tmp/from-env"], probe: shell)
        check("resolve: --config-dir wins and is remembered", flag.dir == "/tmp/from-flag" && prefs.string(forKey: "claudeConfigDir") == "/tmp/from-flag")
        probes = 0
        let saved = ClaudeConfig.resolve(override: nil, remember: true, defaults: prefs, environment: [:], probe: shell)
        check("resolve: remembered --config-dir beats the shell, no probe", saved.dir == "/tmp/from-flag" && probes == 0)
        let secure = ClaudeConfig.resolve(override: nil, remember: false, defaults: UserDefaults(suiteName: suite + "-2")!, environment: [:],
                                          probe: { ["CLAUDE_SECURESTORAGE_CONFIG_DIR": "/tmp/secure-test"] })
        check("resolve: shell CLAUDE_SECURESTORAGE_CONFIG_DIR applied", secure.isDefault && secure.keychainService == "Claude Code-credentials-d5b8735b")
        prefs.removePersistentDomain(forName: suite)
        UserDefaults.standard.removePersistentDomain(forName: suite + "-2")
    }
    let noisy = Data("Welcome!\n@usagebar@ spoof\nCLAUDE_CONFIG_DIR=/wrong\n@usagebar@\nPATH=/bin\nCLAUDE_CONFIG_DIR=/tmp/x y\nXCLAUDE_CONFIG_DIR=/no\nCLAUDE_SECURESTORAGE_CONFIG_DIR=\n".utf8)
    check("probe: reads only after the last marker, exact names",
          ClaudeConfig.parseProbe(noisy) == ["CLAUDE_CONFIG_DIR": "/tmp/x y", "CLAUDE_SECURESTORAGE_CONFIG_DIR": ""])
    check("probe: no marker means nothing found", ClaudeConfig.parseProbe(Data("CLAUDE_CONFIG_DIR=/x\n".utf8)) == nil)

    // Stored text matches Claude Code's: printable ASCII, non-ASCII as \uXXXX.
    let text = credentialText(["claudeAiOauth": ["accessToken": "a"], "name": "caf\u{e9} \u{1F600}", "url": "https://x/y"])
        .flatMap { String(data: $0, encoding: .utf8) }
    check("text: non-ASCII escaped like Claude Code", text?.contains("caf\\u00e9 \\ud83d\\ude00") == true
          && text?.unicodeScalars.allSatisfy { (0x20...0x7E).contains($0.value) } == true)
    check("text: slashes not escaped", text?.contains("https://x/y") == true)

    // Refresh safety rules.
    func credential(_ extra: [String: Any] = [:], source: CredentialSource = .keychain(service: "Claude Code-credentials-9adeedd0")) -> Credential {
        var root: [String: Any] = ["claudeAiOauth": ["accessToken": String(repeating: "a", count: 108), "refreshToken": String(repeating: "r", count: 108),
                                                     "expiresAt": 1_765_000_000_000, "scopes": ["user:inference", "user:profile"]]]
        root.merge(extra) { $1 }
        return Credential(root: root, source: source)
    }
    check("safety: a typical Keychain credential can refresh", refreshBlocker(credential(), config: custom) == nil)
    check("safety: never with Keychain overflow items", refreshBlocker(credential(["keychainOverflow": ["slot": "a", "key": "k"]]), config: custom) != nil)
    check("safety: never with a custom OAuth server", refreshBlocker(credential(), config: oauth) != nil)
    let near = credential(["mcpOAuth": ["srv": ["accessToken": String(repeating: "m", count: 1500)]]])
    let nearLength = credentialText(near.root).map { keychainCommand($0, service: "Claude Code-credentials-9adeedd0").utf8.count } ?? 0
    check("safety: never when longer tokens could overflow one security -i line",
          nearLength <= securityLineLimit && refreshBlocker(near, config: custom) != nil)
    check("safety: never a credential that would not save unchanged", refreshBlocker(credential(["bad": Double.nan]), config: custom) != nil)
    let dir = NSTemporaryDirectory() + "usagebar-selftest-\(getpid())"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    FileManager.default.createFile(atPath: dir + "/real.json", contents: Data("{}".utf8))
    try? FileManager.default.createSymbolicLink(atPath: dir + "/link.json", withDestinationPath: dir + "/real.json")
    check("safety: a plain credential file can refresh", refreshBlocker(credential(source: .file(path: dir + "/real.json")), config: custom) == nil)
    check("safety: never through a symlinked credential file", refreshBlocker(credential(source: .file(path: dir + "/link.json")), config: custom) != nil)
    try? FileManager.default.removeItem(atPath: dir)
}
