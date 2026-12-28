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
}

@MainActor
enum NetworkService {
    private static let plist = "local.timeback.network.plist"
    private static var service = SMAppService.daemon(plistName: plist)
    private static var activation: (id: UUID, automatic: Bool)?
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
        if !value { activation = nil }
        try FileManager.default.createDirectory(at:control.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONSerialization.data(withJSONObject:["enabled":value,"automatic":automatic]).write(to:control,options:.atomic)
    }
    static func enable(automatic: Bool = false) async throws -> [String:Any] {
        func failure(_ message: String) -> NSError {
            NSError(domain: "TimeBack.Network", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        guard activation == nil else { throw failure("Служба уже подключается.") }
        let id = UUID()
        activation = (id, automatic)
        defer { if activation?.id == id { activation = nil } }
        var registeredAt: Double?
        do {
            if service.status == .enabled {
                var previous = status()
                // Allow a fresh heartbeat after wake or a recent disconnect.
                for _ in 0..<8 {
                    if previous["running"] as? Bool == true && NetworkUpgrade.action(previous) != .waitForRestore { break }
                    try await Task.sleep(nanoseconds: 250_000_000)
                    guard activation?.id == id else { throw CancellationError() }
                    previous = status()
                }
                switch NetworkUpgrade.action(previous) {
                case .keep: break
                case .waitForRestore:
                    throw failure("Дождись восстановления сети и повтори подключение.")
                case .replace:
                    try await service.unregister()
                    registeredAt = Date().timeIntervalSince1970
                    service = SMAppService.daemon(plistName: plist)
                }
            }
            if service.status == .notRegistered || service.status == .notFound {
                registeredAt = Date().timeIntervalSince1970
                try service.register()
            }
        } catch {
            if service.status != .requiresApproval { throw error }
        }
        if let since = registeredAt {
            for _ in 0..<24 {
                if service.status == .requiresApproval || NetworkUpgrade.current(status(), since: since) { break }
                try await Task.sleep(nanoseconds: 250_000_000)
                guard activation?.id == id else { throw CancellationError() }
            }
            guard service.status == .requiresApproval || NetworkUpgrade.current(status(), since: since) else {
                throw failure("Сетевая служба не ответила. Повтори подключение.")
            }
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
        return value
    }
    static func openApproval(){SMAppService.openSystemSettingsLoginItems()}
}
