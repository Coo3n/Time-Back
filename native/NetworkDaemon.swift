import Foundation
import SystemConfiguration
import Darwin

private var stopping=false
@main struct NetworkDaemon {
    static let directory=URL(fileURLWithPath:"/Library/Application Support/TimeBackNetwork",isDirectory:true)
    static func activated(_ store:SCDynamicStore)->Bool {
        var uid:uid_t=0,gid:gid_t=0
        guard let user=SCDynamicStoreCopyConsoleUser(store,&uid,&gid) as String?,user != "loginwindow",uid>=501,let entry=getpwuid(uid) else{return false}
        let home=String(cString:entry.pointee.pw_dir)
        let path=home+"/Library/Application Support/FocusWindow/network-enabled.json"
        return NetworkControl.enabled(path:path,uid:uid)
    }
    // Unlike CopyValue, CopyMultiple distinguishes an absent key (empty
    // dictionary) from a failed read (nil), including while waking from sleep.
    static func snapshot(_ store: SCDynamicStore, _ keys: [String]) throws -> [String: Any] {
        guard let values = SCDynamicStoreCopyMultiple(store, keys as CFArray, nil) as? [String: Any] else {
            throw NSError(domain: "TimeBack.Network", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Нет ответа от сетевой службы macOS"])
        }
        return values
    }

    static func activeKeys(_ store:SCDynamicStore) throws -> Set<String> {
        var keys=Set<String>()
        let routes = try snapshot(store, ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"])
        for value in routes.values {
            if let route = value as? [String: Any], let id=route["PrimaryService"] as? String,UUID(uuidString:id) != nil {
                let setup="Setup:/Network/Service/\(id)/Proxies"
                // configd prefers a Setup proxy entity over the State entity.
                keys.insert(try snapshot(store, [setup])[setup] != nil ? setup : "State:/Network/Service/\(id)/Proxies")
            }
        }
        return keys
    }
    static func main() throws {
        guard geteuid()==0 else{throw NSError(domain:"TimeBack requires root service",code:1)}
        umask(0o077)
        let fm=FileManager.default
        try fm.createDirectory(at:directory,withIntermediateDirectories:true,attributes:[.posixPermissions:0o755])
        var dirInfo=stat();guard lstat(directory.path,&dirInfo)==0,dirInfo.st_uid==0,(dirInfo.st_mode&S_IFMT)==S_IFDIR,(dirInfo.st_mode&0o022)==0 else{throw NSError(domain:"Unsafe network state directory",code:1)}
        chmod(directory.path,0o755)
        guard let store=SCDynamicStoreCreate(nil,"Time Back Network" as CFString,nil,nil) else{return}
        var boot=timeval(),size=MemoryLayout<timeval>.size
        guard sysctlbyname("kern.boottime",&boot,&size,nil,0)==0 else{return}
        let bootID=Int(boot.tv_sec),backup=directory.appendingPathComponent("backup.plist")
        var saved=[String:[String:Any]]()
        if let data=try? Data(contentsOf:backup) {
            guard let document=try PropertyListSerialization.propertyList(from:data,format:nil) as? [String:Any] else{throw NSError(domain:"Invalid network backup",code:1)}
            if document["boot"] as? Int==bootID {saved=document["records"] as? [String:[String:Any]] ?? [:]}
        }
        let runtime=RuntimeProxy(records:saved,read:{SCDynamicStoreCopyValue(store,$0 as CFString) as? [String:Any]},confirmedAbsent:{key in
            (try? snapshot(store, [key]).isEmpty) == true
        },write:{key,value in
            if let value{return SCDynamicStoreSetValue(store,key as CFString,value as CFDictionary)}
            return SCDynamicStoreRemoveValue(store,key as CFString)
        },persist:{records in
            let data=try PropertyListSerialization.data(fromPropertyList:["boot":bootID,"records":records],format:.binary,options:0)
            try data.write(to:backup,options:.atomic);guard chmod(backup.path,0o600)==0 else{throw NSError(domain:"Backup permissions",code:1)}
        })
        signal(SIGTERM){_ in stopping=true};signal(SIGINT){_ in stopping=true}
        while !stopping {
            let enabled=activated(store),ready=enabled && NetworkControl.healthy();var error:String?
            do{try runtime.reconcile(activeKeys:ready ? activeKeys(store):[],enabled:ready)}catch let issue{error=issue.localizedDescription}
            var status:[String:Any]=["revision":NetworkControl.revision,"updated":Date().timeIntervalSince1970,"enabled":enabled,"proxyReady":ready,"owned":runtime.records.count]
            if let error{status["error"]=error}
            if let data=try? JSONSerialization.data(withJSONObject:status){let file=directory.appendingPathComponent("status.json");try? data.write(to:file,options:.atomic);chmod(file.path,0o644)}
            usleep(750_000)
        }
        try runtime.reconcile(activeKeys:[],enabled:false)
    }
}
