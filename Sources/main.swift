import AppKit

let args = CommandLine.arguments
func argument(_ flag: String) -> String? {
    args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
}

if let dir = argument("--self-test") { exit(selfTest(fixtures: dir) ? 0 : 1) }

#if USAGEBAR_TESTS
// Test builds only: lets Tests/ scripts check they have one, and drive Start at Login.
if args.contains("--test-build") { print("usagebar test build"); exit(0) }
if let change = argument("--login-item") {
    do { if change != "status" { try StartAtLogin.set(change == "on") } } catch { print("error: \(error)") }
    print("start at login: \(StartAtLogin.current)"); exit(0)
}
#endif

let config = ClaudeConfig.resolve(override: argument("--config-dir"), remember: !args.contains("--once"))

// One endpoint read through the app's real credential path; prints % left
// per window as JSON. Never prints credentials.
if args.contains("--once") {
    fputs("config dir: \(config.dir)\nkeychain service: \(config.keychainService)\n", stderr)
    var pending: PendingSave?   // ends with this process
    switch Engine.read(config, rejected: nil, pending: &pending) {
    case .usage(let usage, let note):
        if let note { fputs(note + "\n", stderr) }
        let rows = usage.windows.map { w -> [String: Any] in
            ["key": w.key, "title": w.title, "used": w.used ?? NSNull(), "left": w.leftText,
             "resets_at": w.resetsAt.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull()]
        }
        let headline = usage.headline.map { "\($0.label) \($0.window?.leftText ?? "–")" }.joined(separator: "  ")
        let out = try! JSONSerialization.data(withJSONObject: ["headline": headline, "windows": rows], options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: out, as: UTF8.self)); exit(0)
    case .rateLimited(let until): fputs("rate limited until \(until)\n", stderr)
    case .signInNeeded(_, let message): fputs("sign-in needed: " + message + "\n", stderr)
    case .failed(let why): fputs(why + "\n", stderr)
    }
    exit(1)
}

// One menu bar instance per user.
let me = Bundle.main.bundleIdentifier ?? "xyz.ashray.usagebar"
if NSRunningApplication.runningApplications(withBundleIdentifier: me).contains(where: { $0 != .current }) { exit(0) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let engine = Engine(config: config)
if args.contains("--verbose") {
    let stamp = ISO8601DateFormatter(); stamp.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    engine.log = { fputs(stamp.string(from: Date()) + " " + $0 + "\n", stderr) }
}
let delegate = AppDelegate(engine: engine)
app.delegate = delegate
app.run()
