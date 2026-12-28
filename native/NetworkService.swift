import Foundation
import ServiceManagement

// A registered daemon can still be running from an older app bundle.
// Only replace it while the filter is idle, never during an active session.
enum NetworkUpgrade {
    enum Action { case keep, replace, waitForRestore }

    static func current(_ status: [String: Any], since: Double = 0) -> Bool {
        status["running"] as? Bool == true &&
        (status["revision"] as? Int ?? 0) >= NetworkControl.revision &&
        (status["updated"] as? Double ?? 0) >= since
    }

    static func action(_ status: [String: Any]) -> Action {
        if current(status) { return .keep }
        if status["running"] as? Bool != true { return .replace }
        if status["requested"] as? Bool == true { return .keep }
        return NetworkControl.restored(status, since: 0) ? .replace : .waitForRestore
    }

    // macOS may still report a removed launch item for a short time. Even
    // a successful registration can be followed by a failed first launch.
    // Never unregister an active filter or retry a user approval prompt.
    @MainActor static func start(
        state: () -> SMAppService.Status,
        snapshot: () -> [String: Any],
        retire: () async throws -> Void,
        register: () throws -> Void,
        wait: (UInt64) async throws -> Void
    ) async throws {
        for attempt in 0...1 {
            if state() == .requiresApproval { return }
            if state() == .enabled {
                var previous = snapshot()
                for _ in 0..<(attempt == 0 ? 6 : 1) {
                    if previous["running"] as? Bool == true && action(previous) != .waitForRestore { break }
                    try await wait(250)
                    previous = snapshot()
                }
                switch action(previous) {
                case .keep: return
                case .waitForRestore:
                    throw StartupError.restoring
                case .replace:
                    try await retire()
                    try await wait(1_200)
                }
            }
            let since = Date().timeIntervalSince1970
            if state() == .requiresApproval { return }
            if state() != .enabled {
                do { try register() }
                catch {
                    if state() == .requiresApproval { return }
                    guard attempt == 0 else { throw error }
                    try await wait(1_200)
                    continue
                }
            }
            for _ in 0..<(attempt == 0 ? 12 : 18) {
                try await wait(250)
                if state() == .requiresApproval || current(snapshot(), since: since) { return }
            }
        }
        throw StartupError.noHeartbeat
    }

    enum StartupError: LocalizedError {
        case restoring, noHeartbeat
        var errorDescription: String? {
            switch self {
            case .restoring: return "Дождись восстановления сети."
            case .noHeartbeat: return "Служба не ответила."
            }
        }
    }

    static func canAssessTunnel(_ status: [String: Any]) -> Bool {
        status["requested"] as? Bool == true && status["running"] as? Bool == true &&
        status["enabled"] as? Bool == true && status["proxyReady"] as? Bool == true &&
        status["requiresApproval"] as? Bool != true && status["starting"] as? Bool != true &&
        status["error"] == nil
    }
}

@MainActor
enum NetworkService {
    private static let plist = "local.timeback.network.plist"
    private static var service = SMAppService.daemon(plistName: plist)
    private static var activation: (id: UUID, automatic: Bool)?
    private static var startupError: String?
    static let control=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("FocusWindow/network-enabled.json")
    static func requested()->Bool {
        guard let data=try? Data(contentsOf:control),let value=try? JSONSerialization.jsonObject(with:data) as? [String:Any] else{return false}
        return value["enabled"] as? Bool == true
    }
    static var automatic: Bool {
        if let activation { return activation.automatic }
        guard let data = try? Data(contentsOf: control),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return value["automatic"] as? Bool == true
    }
    static func setEnabled(_ value:Bool, automatic: Bool = false) throws {
        if !value { activation = nil; startupError = nil }
        try FileManager.default.createDirectory(at:control.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONSerialization.data(withJSONObject:["enabled":value,"automatic":automatic]).write(to:control,options:.atomic)
    }
    // Called after the agent has checked in. Do not reconnect a filter that the
    // user switched off or start another registration while one is in flight.
    static func resumeIfRequested(hasDomains: Bool) async {
        guard requested(), activation == nil else { return }
        let tiedToRules = automatic
        if tiedToRules && !hasDomains {
            try? setEnabled(false)
            return
        }
        let previous = status()
        guard previous["running"] as? Bool != true, service.status != .requiresApproval else { return }
        _ = try? await enable(automatic: tiedToRules)
    }
    static func enable(automatic: Bool = false) async throws -> [String:Any] {
        func failure(_ message: String) -> NSError {
            NSError(domain: "TimeBack.Network", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        guard activation == nil else { throw failure("Служба уже подключается.") }
        let id = UUID()
        activation = (id, automatic)
        defer { if activation?.id == id { activation = nil } }
        startupError = nil
        do {
            try await NetworkUpgrade.start(
                state: { service.status }, snapshot: { status() },
                retire: {
                    try await service.unregister()
                    service = SMAppService.daemon(plistName: plist)
                },
                register: { try service.register() },
                wait: { milliseconds in
                    try await Task.sleep(nanoseconds: milliseconds * 1_000_000)
                    guard activation?.id == id else { throw CancellationError() }
                }
            )
        } catch {
            guard activation?.id == id else { throw CancellationError() }
            let text = (error as? NetworkUpgrade.StartupError)?.errorDescription ?? "Не удалось запустить сетевую службу."
            startupError = text
            throw failure(text)
        }
        // A disconnect during registration must win over the older request.
        guard activation?.id == id else { throw CancellationError() }
        try setEnabled(true, automatic: automatic)
        return ["ok":true,"requiresApproval":service.status == .requiresApproval]
    }
    static func status()->[String:Any] {
        var value:[String:Any]=["requested":requested(),"requiresApproval":service.status == .requiresApproval,"registered":service.status == .enabled]
        let file=URL(fileURLWithPath:"/Library/Application Support/TimeBackNetwork/status.json")
        if let data=try? Data(contentsOf:file),let runtime=try? JSONSerialization.jsonObject(with:data) as? [String:Any],let updated=runtime["updated"] as? Double,(0..<5).contains(Date().timeIntervalSince1970-updated) {
            value.merge(runtime){_,new in new};value["running"]=true
        }else{value["running"]=false}
        value["starting"] = activation != nil
        if let startupError, value["running"] as? Bool != true { value["error"] = startupError }
        return value
    }
    static func openApproval(){SMAppService.openSystemSettingsLoginItems()}
}
