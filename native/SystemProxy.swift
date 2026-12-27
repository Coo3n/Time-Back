import Foundation
import SystemConfiguration
import Security

// Uses normal macOS network-preference authorization; no developer entitlement.
// Browser traffic remains encrypted through HTTPS CONNECT.
enum SystemProxy {
    static let backup = FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0].appendingPathComponent("FocusWindow/system-proxy-backup.plist")
    static func failure(_ message:String) -> NSError { NSError(domain:"TimeBack.Network",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
    static func records() -> [String:[String:Any]] {
        guard let data=try? Data(contentsOf:backup),let value=try? PropertyListSerialization.propertyList(from:data,format:nil) as? [String:[String:Any]] else { return [:] }
        return value
    }
    static func services(_ preferences:SCPreferences) -> [SCNetworkService] {
        (SCNetworkServiceCopyAll(preferences) as? [SCNetworkService] ?? []).filter { service in
            guard SCNetworkServiceGetEnabled(service),let interface=SCNetworkServiceGetInterface(service),let type=SCNetworkInterfaceGetInterfaceType(interface) else { return false }
            return type == kSCNetworkInterfaceTypeEthernet || type == kSCNetworkInterfaceTypeIEEE80211
        }
    }
    static func configuration(_ service:SCNetworkService) -> [String:Any] {
        guard let proxy=SCNetworkServiceCopyProtocol(service,kSCNetworkProtocolTypeProxies) else { return [:] }
        return SCNetworkProtocolGetConfiguration(proxy) as? [String:Any] ?? [:]
    }
    static func globalConfiguration() -> [String:Any] { SCDynamicStoreCopyProxies(nil) as? [String:Any] ?? [:] }
    static func tunnelOverrides(_ config:[String:Any]) -> Bool {
        guard let store=SCDynamicStoreCreate(nil,"Time Back route" as CFString,nil,nil) else { return false }
        return ["IPv4","IPv6"].contains { family in
            let route=SCDynamicStoreCopyValue(store,"State:/Network/Global/\(family)" as CFString) as? [String:Any] ?? [:]
            return SystemProxyPolicy.tunnelOverrides(primaryInterface:route["PrimaryInterface"] as? String ?? "",effective:config)
        }
    }
    static func foreignConfiguration(_ config:[String:Any]) -> Bool {
        if SystemProxyPolicy.hasForeignProxy(config) { return true }
        if let scoped=config["__SCOPED__"] as? [String:[String:Any]],scoped.values.contains(where:SystemProxyPolicy.hasForeignProxy) { return true }
        return false
    }
    static func status() -> [String:Any] {
        guard let prefs=SCPreferencesCreate(nil,"Time Back status" as CFString,nil) else { return ["connected":false,"message":"Не удалось прочитать настройки сети"] }
        let list=services(prefs), configs=list.map(configuration)
        let count=configs.filter(SystemProxyPolicy.isOurs).count
        let anyOwned=configs.contains(where:SystemProxyPolicy.hasOwnedEndpoint)
        let global=globalConfiguration()
        let active=SystemProxyPolicy.isOurs(global) && !foreignConfiguration(global)
        return ["connected":active,"tunnelOverride":tunnelOverrides(global),"configured":anyOwned,"partial":anyOwned && (count<list.count || !active),
                "canDisconnect":!records().isEmpty,"services":list.filter{SystemProxyPolicy.isOurs(configuration($0))}.map{SCNetworkServiceGetName($0) as String? ?? "Сеть"},
                "conflict":foreignConfiguration(global) || configs.contains(where:SystemProxyPolicy.hasForeignProxy)]
    }
    static func change(enable:Bool) throws -> [String:Any] {
        if enable && tunnelOverrides(globalConfiguration()) {
            throw failure("VPN обходит системную блокировку. Отключи VPN, затем подключи сайты снова.")
        }
        var auth:AuthorizationRef?
        guard AuthorizationCreate(nil,nil,[],&auth)==errAuthorizationSuccess,let auth else { throw failure("Не удалось запросить разрешение macOS") }
        defer { AuthorizationFree(auth,[]) }
        let right=strdup("system.preferences.network")!
        defer { free(right) }
        var item=AuthorizationItem(name:UnsafePointer(right),valueLength:0,value:nil,flags:0)
        let result=withUnsafeMutablePointer(to:&item) { pointer in
            var rights=AuthorizationRights(count:1,items:pointer)
            return AuthorizationCopyRights(auth,&rights,nil,[.interactionAllowed,.extendRights,.preAuthorize],nil)
        }
        guard result==errAuthorizationSuccess else { throw failure("Изменение сети не разрешено. Настройки не изменены.") }
        guard let prefs=SCPreferencesCreateWithAuthorization(nil,"Time Back" as CFString,nil,auth),SCPreferencesLock(prefs,true) else { throw failure("Не удалось открыть настройки сети") }
        defer { SCPreferencesUnlock(prefs) }
        let list=enable ? services(prefs) : (SCNetworkServiceCopyAll(prefs) as? [SCNetworkService] ?? [])
        guard !list.isEmpty else { throw failure("Нет доступного подключения Wi-Fi или Ethernet") }
        var saved=records()
        if enable {
            guard !foreignConfiguration(globalConfiguration()),!list.contains(where:{SystemProxyPolicy.hasForeignProxy(configuration($0))}) else {
                throw failure("Уже включён другой прокси или автоконфигурация сети. Time Back не будет заменять настройки VPN или другого приложения.")
            }
            for service in list {
                guard let id=SCNetworkServiceGetServiceID(service) as String? else { continue }
                let original=configuration(service)
                if SystemProxyPolicy.isOurs(original) { continue }
                if SystemProxyPolicy.hasOwnedEndpoint(original),saved[id] != nil {
                    throw failure("Часть настроек сети изменена другим приложением. Time Back не будет их перезаписывать.")
                }
                saved[id] = ["original":original,"installed":SystemProxyPolicy.install(original),"name":SCNetworkServiceGetName(service) as String? ?? "Сеть"]
            }
            // Durable recovery record is written before changing the OS.
            try FileManager.default.createDirectory(at:backup.deletingLastPathComponent(),withIntermediateDirectories:true)
            try PropertyListSerialization.data(fromPropertyList:saved,format:.xml,options:0).write(to:backup,options:.atomic)
        }
        var restored=[String]()
        for service in list {
            guard let id=SCNetworkServiceGetServiceID(service) as String? else { continue }
            guard let record=saved[id],let original=record["original"] as? [String:Any],let installed=record["installed"] as? [String:Any] else { continue }
            let config:[String:Any]
            if enable {
                guard SystemProxyPolicy.shouldInstall(configuration(service)) else { continue }
                config=installed
            }
            else {
                guard let previous=SystemProxyPolicy.restore(configuration(service),original:original,installed:installed) else { continue }
                config=previous;restored.append(id)
            }
            if SCNetworkServiceCopyProtocol(service,kSCNetworkProtocolTypeProxies)==nil { guard SCNetworkServiceAddProtocolType(service,kSCNetworkProtocolTypeProxies) else { throw failure("Не удалось настроить прокси") } }
            guard let proxy=SCNetworkServiceCopyProtocol(service,kSCNetworkProtocolTypeProxies),SCNetworkProtocolSetConfiguration(proxy,config as CFDictionary) else { throw failure("Не удалось сохранить настройки прокси") }
        }
        guard SCPreferencesCommitChanges(prefs),SCPreferencesApplyChanges(prefs) else { throw failure("macOS не применила настройки. Резервная копия сохранена; попробуй восстановление ещё раз.") }
        if !enable {
            for id in restored { saved.removeValue(forKey:id) }
            if saved.isEmpty { try? FileManager.default.removeItem(at:backup) }
            else { try PropertyListSerialization.data(fromPropertyList:saved,format:.xml,options:0).write(to:backup,options:.atomic) }
        }
        return ["ok":true,"remaining":saved.count]
    }
}
