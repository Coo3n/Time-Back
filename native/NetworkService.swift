import Foundation
import ServiceManagement

enum NetworkService {
    static let service=SMAppService.daemon(plistName:"local.timeback.network.plist")
    static let control=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("FocusWindow/network-enabled.json")
    static func requested()->Bool {
        guard let data=try? Data(contentsOf:control),let value=try? JSONSerialization.jsonObject(with:data) as? [String:Any] else{return false}
        return value["enabled"] as? Bool == true
    }
    static var automatic: Bool {
        guard let data = try? Data(contentsOf: control),
              let value = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return value["automatic"] as? Bool == true
    }
    static func setEnabled(_ value:Bool, automatic: Bool = false) throws {
        try FileManager.default.createDirectory(at:control.deletingLastPathComponent(),withIntermediateDirectories:true)
        try JSONSerialization.data(withJSONObject:["enabled":value,"automatic":automatic]).write(to:control,options:.atomic)
    }
    static func enable(automatic: Bool = false) async throws -> [String:Any] {
        let build=Bundle.main.object(forInfoDictionaryKey:"CFBundleVersion") as? String ?? "0"
        try setEnabled(true, automatic: automatic)
        do {
            if service.status == .enabled && status()["running"] as? Bool != true && UserDefaults.standard.string(forKey:"networkServiceBuild") != build {
                try await service.unregister()
            }
            if service.status == .notRegistered || service.status == .notFound {try service.register()}
        } catch {
            if service.status != .requiresApproval {try? setEnabled(false);throw error}
        }
        if service.status == .enabled {UserDefaults.standard.set(build,forKey:"networkServiceBuild")}
        return ["ok":true,"requiresApproval":service.status == .requiresApproval]
    }
    static func status()->[String:Any] {
        var value:[String:Any]=["requested":requested(),"requiresApproval":service.status == .requiresApproval,"registered":service.status == .enabled]
        let file=URL(fileURLWithPath:"/Library/Application Support/TimeBackNetwork/status.json")
        if let data=try? Data(contentsOf:file),let runtime=try? JSONSerialization.jsonObject(with:data) as? [String:Any],let updated=runtime["updated"] as? Double,Date().timeIntervalSince1970-updated<5 {
            value.merge(runtime){_,new in new};value["running"]=true
        }else{value["running"]=false}
        return value
    }
    static func openApproval(){SMAppService.openSystemSettingsLoginItems()}
}
