import Foundation

// Call from the existing per-user agent. It only adapts the existing worker's
// protocol; the extension never receives the complete app rules or usage DB.
final class SafariGroupBridge {
    private let directory: URL
    private let browserDirectory: URL
    init?(group: String, workerFolder: URL) {
        guard let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        directory = root.appendingPathComponent("TimeBackSafari", isDirectory: true)
        browserDirectory = workerFolder.appendingPathComponent("browsers", isDirectory: true)
    }
    // Injection point for isolated filesystem tests; production uses the group initializer.
    init(directory: URL, workerFolder: URL) {
        self.directory = directory
        browserDirectory = workerFolder.appendingPathComponent("browsers", isDirectory: true)
    }
    func tick(targets: [[String: Any]], healthy: Bool, now: TimeInterval = Date().timeIntervalSince1970) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        try fm.createDirectory(at: browserDirectory, withIntermediateDirectories: true)
        let snapshot: [String: Any] = ["updated": now, "healthy": healthy, "targets": targets]
        try JSONSerialization.data(withJSONObject: snapshot).write(to: directory.appendingPathComponent("rules.json"), options: .atomic)
        let inbox = directory.appendingPathComponent("pulses", isDirectory: true)
        let domains = targets.compactMap { $0["domain"] as? String }
        for file in (try? fm.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil)) ?? [] {
            let name = file.deletingPathExtension().lastPathComponent
            guard file.pathExtension == "json", name == "default" || UUID(uuidString: name) != nil else { continue }
            guard let data = try? Data(contentsOf: file), data.count <= 262144,
                  var pulse = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  SafariPulse.fresh(pulse["updated"], now: now) else { continue }
            // Preserve native extension timestamp: copying never refreshes stale activity.
            let timestamp = pulse["updated"] as! Double
            pulse["schema"] = 1
            guard let safe = try? SafariPulse.sanitize(pulse, domains: domains, now: timestamp) else { continue }
            try JSONSerialization.data(withJSONObject: safe).write(to: browserDirectory.appendingPathComponent("safari-" + name + ".json"), options: .atomic)
        }
    }
}
