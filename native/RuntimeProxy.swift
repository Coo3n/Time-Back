import Foundation

// A small transactional reconciler; never touches routes, DNS or VPN configuration.
final class RuntimeProxy {
    typealias Config = [String: Any]
    private(set) var records: [String: Config]
    private var missing = Set<String>()
    private let read: (String) -> Config?
    private let confirmedAbsent: (String) -> Bool
    private let write: (String, Config?) -> Bool
    private let persist: ([String: Config]) throws -> Void

    init(records: [String: Config], read: @escaping (String) -> Config?,
         confirmedAbsent: @escaping (String) -> Bool = { _ in false },
         write: @escaping (String, Config?) -> Bool, persist: @escaping ([String: Config]) throws -> Void) {
        self.records = records
        self.read = read
        self.confirmedAbsent = confirmedAbsent
        self.write = write
        self.persist = persist
    }

    private func error(_ text: String) -> NSError {
        NSError(domain: "TimeBack.RuntimeProxy", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }

    private func save(_ next: [String: Config]) throws {
        try persist(next)
        records = next
    }

    private func forget(_ key: String) throws {
        var next = records
        next.removeValue(forKey: key)
        try save(next)
        missing.remove(key)
    }

    private func restore(_ key: String) throws {
        guard let record = records[key], let original = record["original"] as? Config,
              let installed = record["installed"] as? Config else {
            throw error("Повреждена резервная копия сети")
        }
        guard let current = read(key) else {
            // A nil read can mean a temporary configd error. Never recreate a
            // removed VPN, and allow a missing service one cycle to reappear.
            guard confirmedAbsent(key) else {
                missing.remove(key)
                throw error("Нет ответа от сетевой службы macOS")
            }
            if !missing.insert(key).inserted { try forget(key) }
            return
        }
        missing.remove(key)
        // A replacement proxy owns its own settings, including bypass lists.
        guard SystemProxyPolicy.hasOwnedEndpoint(current) else { return try forget(key) }
        var previous = current
        for prefix in ["HTTP", "HTTPS"] where SystemProxyPolicy.enabled(current, prefix + "Enable") &&
            current[prefix + "Proxy"] as? String == "127.0.0.1" &&
            (current[prefix + "Port"] as? NSNumber)?.intValue == 8876 {
            for suffix in ["Enable", "Proxy", "Port"] { previous[prefix + suffix] = original[prefix + suffix] }
        }
        for field in ["ExceptionsList", "ExcludeSimpleHostnames"] {
            let a = current[field].map { [field: $0] } ?? [:], b = installed[field].map { [field: $0] } ?? [:]
            if NSDictionary(dictionary: a).isEqual(to: b) { previous[field] = original[field] }
        }
        let target = record["existed"] as? Bool == false && previous.isEmpty ? nil : previous
        guard write(key, target) else { throw error("Не удалось восстановить сеть") }
        // Keep the durable copy until configd confirms the endpoint is gone.
        if let updated = read(key) {
            guard !SystemProxyPolicy.hasOwnedEndpoint(updated) else { throw error("Прокси ещё подключён") }
        } else if target != nil || !confirmedAbsent(key) {
            throw error("macOS не подтвердила восстановление сети")
        }
        try forget(key)
    }

    private func install(_ key: String) throws {
        missing.remove(key)
        let existing = read(key)
        guard existing != nil || confirmedAbsent(key) else {
            throw error("Нет ответа от сетевой службы macOS")
        }
        let current = existing ?? [:]
        if SystemProxyPolicy.hasForeignProxy(current) { throw error("Подключением управляет другой прокси") }
        if SystemProxyPolicy.isOurs(current) { return }
        guard !SystemProxyPolicy.hasOwnedEndpoint(current) else {
            throw error("Прокси изменён другим приложением")
        }
        let installed = SystemProxyPolicy.install(current)
        var next = records
        // A disappearing State key must not replace its saved settings with an empty dictionary.
        if existing != nil || records[key] == nil {
            next[key] = ["original": current, "installed": installed, "existed": existing != nil]
            try save(next)
        }
        guard write(key, installed) else { throw error("macOS не разрешила настроить подключение") }
    }

    func reconcile(activeKeys: Set<String>, enabled: Bool) throws {
        var issues = [String]()
        for key in Array(records.keys) where !enabled || !activeKeys.contains(key) {
            do { try restore(key) } catch { issues.append(error.localizedDescription) }
        }
        if enabled {
            for key in activeKeys {
                do { try install(key) } catch { issues.append(error.localizedDescription) }
            }
        }
        if !issues.isEmpty { throw error(issues.joined(separator: ". ")) }
    }
}
