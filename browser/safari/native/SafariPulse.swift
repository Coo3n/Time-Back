import Foundation
import CoreFoundation

enum SafariPulseError: Error { case malformed, tooLarge }

// Pure protocol shared by the sandboxed handler and containing app's agent.
// Data only: callers cannot choose files, profiles, timestamps or commands.
enum SafariPulse {
    static func boolean(_ value: Any?) -> Bool {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return false }
        return n.boolValue
    }
    static func sanitize(_ message: [String: Any], domains: [String], now: TimeInterval) throws -> [String: Any] {
        guard JSONSerialization.isValidJSONObject(message),
              let bytes = try? JSONSerialization.data(withJSONObject: message), bytes.count <= 262144 else { throw SafariPulseError.tooLarge }
        guard message["schema"] as? Int == 1, let tabs = message["tabs"] as? [[String: Any]], tabs.count <= 500 else { throw SafariPulseError.malformed }
        var safe = [[String: Any]]()
        let audioSupported = boolean(message["audioSupported"])
        let names = domains.map { $0.hasPrefix("*.") ? String($0.dropFirst(2)) : $0 }
        for tab in tabs {
            guard let raw = tab["host"] as? String else { continue }
            let host = raw.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            guard !host.isEmpty, host.utf8.count <= 253,
                  host == "*" || host.range(of: "^[a-z0-9.-]+$", options: .regularExpression) != nil,
                  let domain = names.filter({ $0 != "*" && (host == $0 || host.hasSuffix("." + $0)) })
                      .max(by: { $0.count < $1.count }) ?? (names.contains("*") ? "*" : nil) else { continue }
            safe.append(["host": domain, "active": boolean(tab["active"]), "audible": audioSupported && boolean(tab["audible"])])
        }
        return ["browser": "safari", "updated": now, "focused": boolean(message["focused"]),
                "audioSupported": audioSupported, "tabs": safe]
    }
    static func fresh(_ value: Any?, now: TimeInterval) -> Bool {
        guard let time = value as? Double else { return false }
        return time.isFinite && now >= time && now - time <= 3
    }
}
