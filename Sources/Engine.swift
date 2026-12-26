import CoreServices
import Foundation

// FSEvents on the Claude config dir. Claude Code appends every API response
// to projects/<project>/<session>.jsonl and rewrites .claude.json when it
// refreshes its own usage cache, so one stream sees both signals.
final class DirWatcher {
    private var stream: FSEventStreamRef?
    private let handler: @MainActor ([String]) -> Void

    init?(dir: String, handler: @escaping @MainActor ([String]) -> Void) {
        self.handler = handler
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let handler = Unmanaged<DirWatcher>.fromOpaque(info).takeUnretainedValue().handler
            let list = Array((unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []).prefix(count))
            MainActor.assumeIsolated { handler(list) }   // the stream's queue is .main
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        guard let stream = FSEventStreamCreate(nil, callback, &context, [dir] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.05, flags) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        if let stream { FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream) }
    }
}

// Decides when to read usage. Local file events are free; the endpoint is
// not: measured, it allows about 5 reads per 5 minutes per token, shared
// with Claude Code's own reads. Reads are spaced by `minGap` (leaving room
// for Claude Code) and every 429 is honoured. State lives on the main actor;
// the read itself blocks, so it runs on `work` with copies of what it needs.
@MainActor
final class Engine {
    static let minGap: TimeInterval = 75        // shortest spacing between our endpoint reads
    static let settle: TimeInterval = 1.5       // let a burst of transcript writes finish
    static let idleRefresh: TimeInterval = 900  // reconcile usage from other devices/claude.ai

    let config: ClaudeConfig
    private(set) var usage: Usage?
    private(set) var source = ""
    private(set) var problem: String?
    // Persisted so a relaunch doesn't spend a read inside a 429 backoff.
    private(set) var blockedUntil = UserDefaults.standard.object(forKey: "blockedUntil") as? Date ?? .distantPast {
        didSet { UserDefaults.standard.set(blockedUntil, forKey: "blockedUntil") }
    }
    private(set) var fetching = false
    var onChange: () -> Void = {}
    var log: (@MainActor (String) -> Void)?      // --verbose: event timeline, never credentials

    private var gap = Engine.minGap              // widens after a 429, narrows after successes
    private var lastRead = Date.distantPast      // our last endpoint read, or Claude Code's
    private var rejectedToken: String?           // in memory only, never logged
    private var pendingSave: PendingSave?        // a rotated credential still to be saved
    private var dirtySince: Date?                // first Claude Code activity not yet reflected
    private var timer: DispatchSourceTimer?
    private var timerDate = Date.distantFuture
    private var watcher: DirWatcher?
    private let work = DispatchQueue(label: "usagebar.fetch", qos: .utility)

    // .claude.json, as FSEvents reports it (resolved). With the default
    // config dir it lives in the home dir, outside the watched dir, so it is
    // checked (by mtime) on every event batch instead.
    private let stateFile: String
    private let stateWatched: Bool
    private var stateModified: Date?

    init(config: ClaudeConfig) {
        self.config = config
        func resolved(_ path: String) -> String {
            guard let real = realpath(path, nil) else { return path }
            defer { free(real) }
            return String(cString: real)
        }
        let file = config.stateFile as NSString
        stateFile = resolved(file.deletingLastPathComponent) + "/" + file.lastPathComponent
        stateWatched = stateFile.hasPrefix(resolved(config.dir) + "/")
    }

    func start() {
        adoptClaudeCache()
        watcher = DirWatcher(dir: config.dir) { [weak self] paths in self?.filesChanged(paths) }
        if watcher == nil { problem = "cannot watch \(config.dir)" }
        dirtySince = Date()   // first endpoint read right away (cache may be minutes old)
        reschedule()
    }

    private func filesChanged(_ paths: [String]) {
        var activity = false
        if !stateWatched { adoptClaudeCache() }
        for path in paths {
            if path == stateFile { adoptClaudeCache() }
            else if path.hasSuffix(".jsonl") && path.contains("/projects/") { activity = true }
        }
        if activity && dirtySince == nil {
            log?("activity: " + (paths.last { $0.hasSuffix(".jsonl") } ?? ""))
            dirtySince = Date(); reschedule()
        }
    }

    private func adoptClaudeCache() {
        let modified = (try? FileManager.default.attributesOfItem(atPath: stateFile)[.modificationDate]) as? Date
        guard modified != stateModified else { return }
        stateModified = modified
        guard let cached = cachedUsage(stateFile: stateFile),
              cached.fetchedAt > (usage?.fetchedAt ?? .distantPast) else { return }
        // Claude Code's read used the same token budget and covers activity
        // up to its fetch time.
        lastRead = max(lastRead, cached.fetchedAt)
        if let dirty = dirtySince, dirty <= cached.fetchedAt { dirtySince = nil }
        log?("adopted Claude Code cache fetched \(cached.fetchedAt)")
        apply(cached, source: "Claude Code cache")
        reschedule()
    }

    // User asked: read now unless the endpoint told us to wait.
    func refreshNow() {
        dirtySince = Date(); lastRead = .distantPast; reschedule()
    }

    // Menu opened: read if what we show is older than the normal spacing.
    func menuOpened() {
        if Date().timeIntervalSince(usage?.fetchedAt ?? .distantPast) > Engine.minGap, dirtySince == nil {
            dirtySince = Date(); reschedule()
        }
    }

    func wake() { dirtySince = dirtySince ?? Date(); reschedule() }

    private func reschedule() {
        let now = Date()
        var due: Date
        if let dirty = dirtySince {
            due = max(dirty.addingTimeInterval(Engine.settle), lastRead.addingTimeInterval(gap))
        } else {
            due = lastRead.addingTimeInterval(Engine.idleRefresh)
            // Re-read just after the soonest window reset.
            if let reset = usage?.windows.compactMap(\.resetsAt).filter({ $0 > now }).min() {
                due = min(due, reset.addingTimeInterval(5))
            }
        }
        due = max(due, blockedUntil, now)
        guard !fetching, due != timerDate else { return }
        timerDate = due
        log?(String(format: "next read in %.1fs", due.timeIntervalSince(now)))
        timer?.cancel()
        let t = DispatchSource.makeTimerSource(queue: .main)
        t.schedule(deadline: .now() + due.timeIntervalSince(now), leeway: .milliseconds(100))
        t.setEventHandler { [weak self] in self?.fire() }
        t.resume()
        timer = t
    }

    private func fire() {
        timer?.cancel(); timer = nil; timerDate = .distantFuture
        guard !fetching else { return }
        fetching = true
        let started = Date()
        let covered = dirtySince
        dirtySince = nil
        lastRead = started
        onChange()
        work.async { [config, rejectedToken, pendingSave] in
            var pending = pendingSave
            let result = Engine.read(config, rejected: rejectedToken, pending: &pending)
            DispatchQueue.main.async { [pending] in self.finish(result, covered: covered, pending: pending) }
        }
    }

    private func finish(_ result: FetchResult, covered: Date?, pending: PendingSave?) {
        fetching = false
        pendingSave = pending
        switch result {   // never interpolate the result itself: it can carry a token
        case .usage: log?("endpoint read ok")
        case .rateLimited(let until): log?("endpoint read: rate limited until \(until)")
        case .signInNeeded: log?("endpoint read: sign-in needed")
        case .failed(let why): log?("endpoint read failed: " + why)
        }
        switch result {
        case .usage(let fresh, let note):
            problem = note
            rejectedToken = nil
            gap = max(Engine.minGap, gap - 15)
            if fresh.fetchedAt > (usage?.fetchedAt ?? .distantPast) { apply(fresh, source: "usage endpoint") }
        case .rateLimited(let until):
            blockedUntil = until
            gap = min(gap * 2, 600)   // other Claude Code sessions share this budget
            dirtySince = dirtySince ?? covered
            problem = "Rate limited until " + clock(until)
        case .signInNeeded(let token, let message):
            rejectedToken = token
            problem = message
        case .failed(let message):
            problem = message
            dirtySince = dirtySince ?? covered
            lastRead = Date()   // retry after minGap, not in a loop
        }
        onChange()
        reschedule()
    }

    private func apply(_ fresh: Usage, source: String) {
        usage = fresh; self.source = source; onChange()
        log?("bar updated: " + fresh.headline.map { "\($0.label) \($0.window?.leftText ?? "-")" }.joined(separator: " "))
    }

    // Credential handling: refresh an expired token first; on 401 refresh
    // once and retry, without ever looping. A credential that was rejected
    // is not used again until Claude Code stores a new one. When usagebar
    // can't refresh safely it waits for Claude Code to (read-only).
    nonisolated static func read(_ config: ClaudeConfig, rejected: String?, pending: inout PendingSave?) -> FetchResult {
        var token: String, note: String?
        if case .unsaved(let kept)? = retryPendingSave(config, pending: &pending) {
            token = kept; note = unsavedNote
        } else {
            switch readCredential(config) {
            case .missing: return .failed("Claude Code credential not found for " + (config.dir as NSString).abbreviatingWithTildeInPath)
            case .unreadable(let why): return .failed("Cannot read Claude Code's credential: " + why)
            case .found(let credential):
                if credential.accessToken == rejected { return .signInNeeded(token: credential.accessToken, message: signInMessage) }
                token = credential.accessToken
                if credential.expired {
                    switch renew(config, force: false, failing: token, pending: &pending) {
                    case .token(let fresh, let why): token = fresh; note = why
                    case .stop(let result): return result
                    }
                }
            }
        }
        let first = fetchUsage(token: token)
        guard case .signInNeeded = first else { return first.noting(note) }
        switch renew(config, force: true, failing: token, pending: &pending) {
        case .token(let fresh, let why) where fresh != token: return fetchUsage(token: fresh).noting(why)
        case .token: return first
        case .stop(let result): return result
        }
    }

    private enum Renewal { case token(String, note: String?), stop(FetchResult) }

    private nonisolated static func renew(_ config: ClaudeConfig, force: Bool, failing token: String,
                                          pending: inout PendingSave?) -> Renewal {
        switch refreshCredential(config, force: force, staleToken: token, pending: &pending) {
        case .rejected: return .stop(.signInNeeded(token: token, message: signInMessage))
        case .readOnly(let why):
            let message = "Waiting for Claude Code to refresh its sign-in (" + why + ")"
            // A rejected token isn't tried again until Claude Code stores a new one.
            return .stop(force ? .signInNeeded(token: token, message: message) : .failed(message))
        case .busy: return .stop(.failed("Claude Code is refreshing its sign-in; retrying"))
        case .failed(let why): return .stop(.failed(why))
        case .unsaved(let kept): return .token(kept, note: unsavedNote)
        case .refreshed, .notNeeded:
            guard case .found(let renewed) = readCredential(config), !renewed.expired else { return .stop(.failed("refreshed credential was not saved")) }
            return .token(renewed.accessToken, note: nil)
        }
    }
}

extension FetchResult {
    func noting(_ note: String?) -> FetchResult {
        guard let note, case .usage(let usage, _) = self else { return self }
        return .usage(usage, note: note)
    }
}

func clock(_ date: Date) -> String {
    let f = DateFormatter()
    f.setLocalizedDateFormatFromTemplate(date.timeIntervalSinceNow >= 86_400 ? "EEE j:mm" : "j:mm")
    return f.string(from: date)
}
