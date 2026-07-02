import Foundation

enum JSONHelpers {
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
            value.intValue
        case let value as String:
            Int(value)
        default:
            nil
        }
    }

    static func parseJSONLine(_ line: String) -> [String: Any]? {
        guard let data = line.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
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

    static func findFirstString(in value: Any, matching keys: Set<String>) -> String? {
        if let dictionary = value as? [String: Any] {
            for key in keys {
                if let string = stringValue(dictionary[key]) {
                    return string
                }
            }
            for child in dictionary.values {
                if let string = findFirstString(in: child, matching: keys) {
                    return string
                }
            }
        } else if let array = value as? [Any] {
            for child in array {
                if let string = findFirstString(in: child, matching: keys) {
                    return string
                }
            }
        }
        return nil
    }

    static func findFirstInt(in value: Any, matching keys: Set<String>) -> Int? {
        if let dictionary = value as? [String: Any] {
            for key in keys {
                if let int = intValue(dictionary[key]) {
                    return int
                }
            }
            for child in dictionary.values {
                if let int = findFirstInt(in: child, matching: keys) {
                    return int
                }
            }
        } else if let array = value as? [Any] {
            for child in array {
                if let int = findFirstInt(in: child, matching: keys) {
                    return int
                }
            }
        }
        return nil
    }
}
