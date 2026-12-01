import Foundation

// One subscription window. `used` is the provider's 0...100 utilization.
struct Limit: Equatable {
    let key: String          // five_hour, seven_day, seven_day_fable, seven_day_<model>...
    let used: Double?
    let resetsAt: Date?

    var left: Double? { used.map { max(0, min(100, 100 - $0)) } }
    // The endpoint's integer percent is ceil(precise), so floor(left) agrees with it.
    var leftText: String { left.map { "\(Int(($0 + 1e-9).rounded(.down)))%" } ?? "–" }
    var title: String {
        switch key {
        case "five_hour": return "5-hour"
        case "seven_day": return "Weekly"
        default:
            let parts = key.split(separator: "_").dropFirst(2).map { $0.prefix(1).uppercased() + $0.dropFirst() }
            return (key.hasPrefix("five_hour_") ? "5-hour " : "Weekly ") + parts.joined(separator: " ")
        }
    }
}

struct Usage: Equatable {
    var windows: [Limit]
    var fetchedAt: Date

    func window(_ key: String) -> Limit? { windows.first { $0.key == key } }

    // Always two numbers: Weekly + Fable when the plan has a Fable weekly
    // limit (Max), otherwise the 5-hour session + Weekly (Pro).
    var headline: [(label: String, window: Limit?)] {
        if let fable = window("seven_day_fable") { return [("W", window("seven_day")), ("F", fable)] }
        return [("5h", window("five_hour")), ("W", window("seven_day"))]
    }
}

struct UsageError: Error, CustomStringConvertible {
    let description: String
    init(_ text: String) { description = text }
}

func parseUsage(_ data: Data, fetchedAt: Date) throws -> Usage {
    guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
        throw UsageError("usage response is not a JSON object")
    }
    return try parseUsage(root, fetchedAt: fetchedAt)
}

// Accepts the GET /api/oauth/usage body (also cached by Claude Code in
// .claude.json). The limits[] list supersedes the legacy named windows,
// which can lag behind claude.ai; a null window is not enforced and is hidden.
func parseUsage(_ root: [String: Any], fetchedAt: Date) throws -> Usage {
    guard root["limits"] != nil || root["seven_day"] != nil || root["five_hour"] != nil else {
        throw UsageError("usage schema changed: no limits or windows")
    }
    var byKey: [String: Limit] = [:]
    for (key, value) in root {
        guard key == "five_hour" || key == "seven_day" || key.hasPrefix("five_hour_") || key.hasPrefix("seven_day_"),
              let fields = value as? [String: Any], fields["utilization"] != nil else { continue }
        byKey[key] = Limit(key: key, used: try percent(fields["utilization_precise"], fields["utilization"]),
                            resetsAt: try isoDate(fields["resets_at"]))
    }
    for item in root["model_scoped"] as? [[String: Any]] ?? [] {
        guard let model = modelSlug(item["display_name"]) else { continue }
        let key = "seven_day_" + model
        byKey[key] = Limit(key: key, used: try percent(item["utilization"], nil), resetsAt: try isoDate(item["resets_at"]))
    }
    if let raw = root["limits"], !(raw is NSNull) {
        guard let limits = raw as? [[String: Any]] else { throw UsageError("usage limits[] must be a list") }
        for item in limits {
            let group = item["group"] as? String
            let key: String?
            switch item["kind"] as? String {
            case "session" where group == nil || group == "session": key = "five_hour"
            case "weekly_all" where group == nil || group == "weekly": key = "seven_day"
            case "weekly_scoped" where group == nil || group == "weekly":
                let model = ((item["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"]
                key = modelSlug(model).map { "seven_day_" + $0 }
            default: key = nil
            }
            guard let key else { continue }
            byKey[key] = Limit(key: key, used: try percent(item["percent_precise"], item["percent"]),
                                resetsAt: try isoDate(item["resets_at"]))
        }
    }
    let rank = ["five_hour": 0, "seven_day": 1, "seven_day_fable": 2]
    let windows = byKey.values.sorted { (rank[$0.key] ?? 9, $0.key) < (rank[$1.key] ?? 9, $1.key) }
    return Usage(windows: windows, fetchedAt: fetchedAt)
}

// "Fable", "Claude Fable", "Fable 5.2" -> "fable".
private func modelSlug(_ value: Any?) -> String? {
    guard var name = (value as? String)?.lowercased().trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
    if name.hasPrefix("claude ") { name.removeFirst(7) }
    return name.split(separator: " ").first.map(String.init)
}

private func percent(_ precise: Any?, _ rounded: Any?) throws -> Double? {
    for value in [precise, rounded] {
        guard let value, !(value is NSNull) else { continue }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite else {
            throw UsageError("usage utilization is not a number")
        }
        return number.doubleValue
    }
    return nil
}

private let isoFractional: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
}()
private let isoPlain = ISO8601DateFormatter()

private func isoDate(_ value: Any?) throws -> Date? {
    guard let value, !(value is NSNull) else { return nil }
    guard let text = value as? String, let date = isoFractional.date(from: text) ?? isoPlain.date(from: text) else {
        throw UsageError("usage reset is not an ISO timestamp")
    }
    return date
}

func countdown(_ seconds: TimeInterval) -> String {
    let minutes = Int((seconds / 60).rounded(.up))
    if minutes >= 1440 { return "\(minutes / 1440)d \((minutes % 1440) / 60)h" }
    if minutes >= 60 { return "\(minutes / 60)h \(minutes % 60)m" }
    return "\(max(minutes, 0))m"
}

func ago(_ seconds: TimeInterval) -> String {
    if seconds < 5 { return "just now" }
    if seconds < 90 { return "\(Int(seconds))s ago" }
    if seconds < 5400 { return "\(Int(seconds / 60))m ago" }
    return "\(Int(seconds / 3600))h ago"
}
