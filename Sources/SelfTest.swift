import AppKit

// `usagebar --self-test Tests`: fixture checks for the parser, the two-number
// headline, Claude Code's cached copy, token rotation, refresh safety
// rules, config-dir resolution, Retry-After, Start at Login state and the
// dropdown's layout.
@MainActor
func selfTest(fixtures dir: String) -> Bool {
    var failures = 0
    func check(_ name: String, _ ok: Bool) {
        print((ok ? "ok   " : "FAIL ") + name)
        if !ok { failures += 1 }
    }
    func load(_ file: String) -> Usage? {
        guard let data = FileManager.default.contents(atPath: dir + "/" + file) else { print("missing fixture \(file)"); return nil }
        do { return try parseUsage(data, fetchedAt: Date()) } catch { print("\(file): \(error)"); return nil }
    }
    func plain(_ usage: Usage?) -> String { usage.map { statusText($0.headline).string } ?? "<nil>" }

    let max = load("max.json")
    check("max: Fable present -> Weekly + Fable", plain(max) == "W 82%  F 80%")
    check("max: limits[] beat legacy seven_day (17.4 not 14.2)", max?.window("seven_day")?.used == 17.4)
    check("max: null and analytics windows hidden", max?.windows.map(\.key) == ["seven_day", "seven_day_fable"])
    check("max: fractional reset parsed", max?.window("seven_day_fable")?.resetsAt != nil)

    let pro = load("pro.json")
    check("pro: no Fable -> 5h + Weekly", plain(pro) == "5h 63%  W 39%")
    check("pro: second-precision resets parsed", pro?.windows.allSatisfy { $0.resetsAt != nil } == true)

    let nulls = load("nulls.json")
    check("nulls: null windows hidden, null utilization shown as unknown", nulls?.windows.map(\.key) == ["seven_day"] && plain(nulls) == "5h –  W –")
    check("nulls: unknown has no fill", nulls?.window("seven_day")?.left == nil)

    let precedence = load("precedence.json")
    check("precedence: session from limits[]", precedence?.window("five_hour")?.used == 12)
    check("precedence: weekly_all precise from limits[]", precedence?.window("seven_day")?.used == 33.2)
    check("precedence: Fable from limits[] over model_scoped and legacy", precedence?.window("seven_day_fable")?.used == 0)
    check("precedence: other scoped model kept, unknown kinds ignored",
          precedence?.windows.map(\.key) == ["five_hour", "seven_day", "seven_day_fable", "seven_day_opus"])
    check("precedence: headline", plain(precedence) == "W 66%  F 100%")
    check("titles", precedence?.windows.map(\.title) == ["5-hour", "Weekly", "Weekly Fable", "Weekly Opus"])

    check("schema change rejected", (try? parseUsage(Data("{\"foo\":1}".utf8), fetchedAt: Date())) == nil)
    check("bad utilization rejected", (try? parseUsage(Data("{\"seven_day\":{\"utilization\":\"x\",\"resets_at\":null}}".utf8), fetchedAt: Date())) == nil)
    check("zero utilization is a number, not a bool", (try? parseUsage(Data("{\"seven_day\":{\"utilization\":0,\"resets_at\":null}}".utf8), fetchedAt: Date()))?.window("seven_day")?.leftText == "100%")

    // Claude Code's cached copy in .claude.json, and the account guard.
    let state = dir + "/claude-state.json"
    let cached = cachedUsage(stateFile: state)
    check("claude cache: adopted with its fetch time", plain(cached) == "W 82%  F 80%" && cached?.fetchedAt.timeIntervalSince1970 == 1796159400.17)
    if let text = try? String(contentsOfFile: state, encoding: .utf8) {
        let other = NSTemporaryDirectory() + "usagebar-state-\(getpid()).json"
        try? text.replacingOccurrences(of: "\"accountUuid\": \"acct-1\", \"email", with: "\"accountUuid\": \"acct-2\", \"email")
            .write(toFile: other, atomically: true, encoding: .utf8)
        check("claude cache: ignored for another account", cachedUsage(stateFile: other) == nil)
        try? FileManager.default.removeItem(atPath: other)
    }

    // Token rotation keeps every field it does not own.
    let stored: [String: Any] = ["mcpOAuth": ["x": ["accessToken": "m"]],
        "claudeAiOauth": ["accessToken": "old", "refreshToken": "r1", "expiresAt": 1, "scopes": ["user:inference"], "subscriptionType": "max"]]
    let now = Date(timeIntervalSince1970: 1_000_000)
    func rotate(_ body: String) -> Credential? {
        rotatedCredential(stored, response: Data(body.utf8), now: now).map { Credential(root: $0, source: .file(path: "")) }
    }
    let rotated = rotate("{\"access_token\":\"new\",\"refresh_token\":\"r2\",\"expires_in\":3600}")
    check("rotation: tokens and expiry updated", rotated?.accessToken == "new" && rotated?.refreshToken == "r2"
          && rotated?.expiresAt == now.addingTimeInterval(3600))
    check("rotation: other fields preserved", rotated?.oauth["subscriptionType"] as? String == "max"
          && rotated?.oauth["scopes"] as? [String] == ["user:inference"] && rotated?.root["mcpOAuth"] != nil)
    check("rotation: refresh token kept when not rotated", rotate("{\"access_token\":\"new\",\"expires_in\":3600}")?.refreshToken == "r1")
    check("rotation: invalid response rejected", rotate("{\"expires_in\":3600}") == nil)

    credentialChecks(check)
    check("retry-after seconds", retryDate("120", now: now) == now.addingTimeInterval(120))
    check("retry-after missing -> 5 min", retryDate(nil, now: now) == now.addingTimeInterval(300))
    check("retry-after 0 or tiny -> 5 min", retryDate("0", now: now) == now.addingTimeInterval(300) && retryDate("5", now: now) == now.addingTimeInterval(300))
    check("retry-after capped at 1h", retryDate("99999", now: now) == now.addingTimeInterval(3600))
    check("retry-after HTTP date", retryDate("Mon, 12 Jan 1970 13:56:40 GMT", now: now) == now.addingTimeInterval(600))
    check("bars image", barsImage([82, nil]).isTemplate)
    let suite = "usagebar-selftest-\(getpid())"
    if let prefs = UserDefaults(suiteName: suite) {
        check("style: fill bars by default", BarStyle.stored(in: prefs) == .bars)
        prefs.set("text", forKey: "barStyle")
        check("style: a saved choice wins", BarStyle.stored(in: prefs) == .text)
        prefs.set("bogus", forKey: "barStyle")
        check("style: unknown value falls back to bars", BarStyle.stored(in: prefs) == .bars)
        prefs.removePersistentDomain(forName: suite)
    }
    check("start at login: enabled is on", StartAtLogin.state(.enabled) == .on)
    check("start at login: needs approval", StartAtLogin.state(.requiresApproval) == .needsApproval)
    check("start at login: not registered or not found is off",
          StartAtLogin.state(.notRegistered) == .off && StartAtLogin.state(.notFound) == .off)

    // The dropdown: windows, Refresh Now, Configure (style, login, config dir), Quit.
    let app = AppDelegate(engine: Engine(config: ClaudeConfig(configDir: dir)))
    app.buildMenu()
    func outline(_ menu: NSMenu?) -> [String] {
        (menu?.items ?? []).map { $0.isSeparatorItem ? "-" : $0.title + ($0.keyEquivalent.isEmpty ? "" : " ⌘" + $0.keyEquivalent.uppercased()) }
    }
    check("menu: top level", outline(app.menu) == ["Waiting for usage…", "-", "Refresh Now ⌘R", "Configure", "-", "Quit usagebar ⌘Q"])
    let configure = app.menu.items.first { $0.title == "Configure" }?.submenu
    let items = outline(configure)
    check("menu: Configure holds style, login and config dir", items.count == 4 && items[0] == "Menu Bar Style"
          && items[1].hasPrefix("Start at Login") && items[2] == "-" && items[3].hasPrefix("Claude config: "))
    check("menu: style choices", outline(configure?.items.first?.submenu) == BarStyle.allCases.map(\.title))

    print(failures == 0 ? "self-test passed" : "self-test: \(failures) failed")
    return failures == 0
}
