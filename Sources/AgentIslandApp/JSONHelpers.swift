import Foundation

enum JSONHelpers {
    /// Deepest `{`/`[` nesting accepted in a JSONL line and followed by the
    /// recursive key searches. Real agent lines nest a handful of levels; a cap
    /// keeps model- or tool-written content from exhausting the stack.
    static let maxNestingDepth = 64

    /// `Int(Double)` traps on NaN, ±infinity and anything outside Int's range;
    /// every number from a file or server goes through this instead.
    static func clampedInt(_ value: Double) -> Int {
        guard !value.isNaN else { return 0 }
        if value >= Double(Int.max) { return Int.max }
        if value <= Double(Int.min) { return Int.min }
        return Int(value)
    }

    /// Sums without trapping on overflow (plain `+` crashes the app).
    static func saturatingSum<S: Sequence>(_ values: S) -> Int where S.Element == Int {
        values.reduce(0) { partial, next in
            let (sum, overflow) = partial.addingReportingOverflow(next)
            return overflow ? (next > 0 ? Int.max : Int.min) : sum
        }
    }

    static func dateValue(_ value: Any?) -> Date? {
        guard let string = stringValue(value) else { return nil }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: string) {
            return date
        }

        let fallbackFormatter = ISO8601DateFormatter()
        fallbackFormatter.formatOptions = [.withInternetDateTime]
        return fallbackFormatter.date(from: string)
    }

    static func stringValue(_ value: Any?) -> String? {
        switch value {
        case let value as String:
            value.isEmpty ? nil : value
        case let value as NSNumber:
            value.stringValue
        default:
            nil
        }
    }

    static func intValue(_ value: Any?) -> Int? {
        switch value {
        case let value as Int:
            value
        case let value as NSNumber:
            // Not exactly an Int (fractional or out of range): clamp rather than
            // trust NSNumber.intValue's undefined result for huge doubles.
            clampedInt(value.doubleValue)
        case let value as String:
            Int(value)
        default:
            nil
        }
    }

    static func parseJSONLine(_ line: String) -> [String: Any]? {
        guard nestingDepth(of: line.utf8, exceeds: maxNestingDepth) == false,
              let data = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// Byte scan for `{`/`[` nesting outside strings, so an absurdly deep line is
    /// rejected before Foundation's parser or our recursive searches see it.
    static func nestingDepth<C: Collection>(of bytes: C, exceeds limit: Int) -> Bool where C.Element == UInt8 {
        var depth = 0
        var inString = false
        var escaped = false
        for byte in bytes {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
                continue
            }
            switch byte {
            case UInt8(ascii: "\""):
                inString = true
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
                if depth > limit { return true }
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth -= 1
            default:
                break
            }
        }
        return false
    }

    static func nestedDictionary(_ object: [String: Any], keys: [String]) -> [String: Any]? {
        var current: Any = object
        for key in keys {
            guard let dictionary = current as? [String: Any],
                  let next = dictionary[key] else {
                return nil
            }
            current = next
        }
        return current as? [String: Any]
    }

    static func nestedString(_ object: [String: Any], paths: [[String]]) -> String? {
        for path in paths {
            var current: Any = object
            var failed = false
            for key in path {
                guard let dictionary = current as? [String: Any],
                      let next = dictionary[key] else {
                    failed = true
                    break
                }
                current = next
            }
            if !failed, let string = stringValue(current) {
                return string
            }
        }
        return nil
    }

    static func findFirstString(in value: Any, matching keys: Set<String>, depth: Int = 0) -> String? {
        guard depth < maxNestingDepth else { return nil }
        if let dictionary = value as? [String: Any] {
            for key in keys {
                if let string = stringValue(dictionary[key]) {
                    return string
                }
            }
            for child in dictionary.values {
                if let string = findFirstString(in: child, matching: keys, depth: depth + 1) {
                    return string
                }
            }
        } else if let array = value as? [Any] {
            for child in array {
                if let string = findFirstString(in: child, matching: keys, depth: depth + 1) {
                    return string
                }
            }
        }
        return nil
    }

    static func findFirstInt(in value: Any, matching keys: Set<String>, depth: Int = 0) -> Int? {
        guard depth < maxNestingDepth else { return nil }
        if let dictionary = value as? [String: Any] {
            for key in keys {
                if let int = intValue(dictionary[key]) {
                    return int
                }
            }
            for child in dictionary.values {
                if let int = findFirstInt(in: child, matching: keys, depth: depth + 1) {
                    return int
                }
            }
        } else if let array = value as? [Any] {
            for child in array {
                if let int = findFirstInt(in: child, matching: keys, depth: depth + 1) {
                    return int
                }
            }
        }
        return nil
    }
}
