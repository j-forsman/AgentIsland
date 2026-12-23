import Foundation

/// Shared 429 handling for the usage clients: parses `Retry-After` and persists
/// the backoff, with every value bounded. A server (or anything in the middle)
/// sending `Retry-After: 1e19` or `inf` used to be stored as-is and then crash
/// `Int(...)` in UsageReader on every launch.
enum RateLimitBackoff {
    /// The longest backoff AgentIsland will honor, whatever the server says.
    static let maxBackoff: TimeInterval = 3600

    /// When to retry after a 429. Accepts `Retry-After` as delta-seconds or an
    /// HTTP-date. Missing, zero, past, non-finite or unparseable values fall back
    /// to `defaultCooldown`; anything longer than `maxBackoff` is capped.
    static func retryAt(header raw: String?, now: Date, defaultCooldown: TimeInterval) -> Date {
        let fallback = now.addingTimeInterval(min(defaultCooldown, maxBackoff))
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return fallback }
        let requested: Date?
        if let seconds = TimeInterval(raw) {
            requested = seconds.isFinite && seconds > 0 ? now.addingTimeInterval(min(seconds, maxBackoff)) : nil
        } else {
            requested = httpDate(raw)
        }
        guard let target = requested, target > now else { return fallback }
        return min(target, now.addingTimeInterval(maxBackoff))
    }

    /// The persisted backoff, ignoring anything non-finite or further out than
    /// `maxBackoff` (e.g. a value written by an older build before the cap existed).
    static func load(key: String, now: Date, defaults: UserDefaults = .standard) -> Date? {
        let raw = defaults.double(forKey: key)
        guard raw.isFinite, raw > 0 else { return nil }
        let date = Date(timeIntervalSince1970: raw)
        guard date <= now.addingTimeInterval(maxBackoff) else { return nil }
        return date
    }

    static func store(_ date: Date?, key: String, defaults: UserDefaults = .standard) {
        if let date {
            defaults.set(date.timeIntervalSince1970, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private static func httpDate(_ raw: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        return formatter.date(from: raw)
    }
}
