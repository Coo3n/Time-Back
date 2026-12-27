import Foundation
import SystemConfiguration
import Darwin

private var stopping=false
@main struct NetworkDaemon {
    static let directory=URL(fileURLWithPath:"/Library/Application Support/TimeBackNetwork",isDirectory:true)
    static func healthy()->Bool {
        let fd=socket(AF_INET,SOCK_STREAM,0);guard fd>=0 else{return false};defer{close(fd)}
        var timeout=timeval(tv_sec:0,tv_usec:300_000),one:Int32=1
        setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd,SOL_SOCKET,SO_SNDTIMEO,&timeout,socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&one,socklen_t(MemoryLayout<Int32>.size))
        var address=sockaddr_in();address.sin_len=UInt8(MemoryLayout<sockaddr_in>.size);address.sin_family=sa_family_t(AF_INET);address.sin_port=UInt16(8876).bigEndian;inet_pton(AF_INET,"127.0.0.1",&address.sin_addr)
        let connected=withUnsafePointer(to:&address){$0.withMemoryRebound(to:sockaddr.self,capacity:1){Darwin.connect(fd,$0,socklen_t(MemoryLayout<sockaddr_in>.size))}}
        guard connected==0 else{return false}
        let request=Array("GET /_timeback/health HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n".utf8)
        guard request.withUnsafeBytes({Darwin.write(fd,$0.baseAddress,request.count)})==request.count else{return false}
        var data=[UInt8](),buffer=[UInt8](repeating:0,count:512)
        while data.count<2048 {
            let n=Darwin.read(fd,&buffer,buffer.count);if n<=0{break};data.append(contentsOf:buffer.prefix(n))
            if String(decoding:data,as:UTF8.self).contains("\r\n\r\n"){break}
        }
        let response=String(decoding:data,as:UTF8.self)
        return response.hasPrefix("HTTP/1.0 200 ") && response.contains("\r\nX-TimeBack-Proxy: 1\r\n")
    }
    static func activated(_ store:SCDynamicStore)->Bool {
        var uid:uid_t=0,gid:gid_t=0
        guard let user=SCDynamicStoreCopyConsoleUser(store,&uid,&gid) as String?,user != "loginwindow",uid>=501,let entry=getpwuid(uid) else{return false}
        let home=String(cString:entry.pointee.pw_dir)
        let path=home+"/Library/Application Support/FocusWindow/network-enabled.json"
        return NetworkControl.enabled(path:path,uid:uid)
    }
    static func activeKeys(_ store:SCDynamicStore)->Set<String> {
        var keys=Set<String>()
        for family in ["IPv4","IPv6"] {
            let route=SCDynamicStoreCopyValue(store,"State:/Network/Global/\(family)" as CFString) as? [String:Any] ?? [:]
            if let id=route["PrimaryService"] as? String,UUID(uuidString:id) != nil {
                let setup="Setup:/Network/Service/\(id)/Proxies"
                // configd prefers a Setup proxy entity over the State entity.
                keys.insert(SCDynamicStoreCopyValue(store,setup as CFString) != nil ? setup : "State:/Network/Service/\(id)/Proxies")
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
        let runtime=RuntimeProxy(records:saved,read:{SCDynamicStoreCopyValue(store,$0 as CFString) as? [String:Any]},write:{key,value in
            if let value{return SCDynamicStoreSetValue(store,key as CFString,value as CFDictionary)}
            return SCDynamicStoreRemoveValue(store,key as CFString)
        },persist:{records in
            let data=try PropertyListSerialization.data(fromPropertyList:["boot":bootID,"records":records],format:.binary,options:0)
            try data.write(to:backup,options:.atomic);guard chmod(backup.path,0o600)==0 else{throw NSError(domain:"Backup permissions",code:1)}
        })
        signal(SIGTERM){_ in stopping=true};signal(SIGINT){_ in stopping=true}
        while !stopping {
            let enabled=activated(store),ready=enabled && healthy();var error:String?
            do{try runtime.reconcile(activeKeys:ready ? activeKeys(store):[],enabled:ready)}catch let issue{error=issue.localizedDescription}
            var status:[String:Any]=["updated":Date().timeIntervalSince1970,"enabled":enabled,"proxyReady":ready,"owned":runtime.records.count]
            if let error{status["error"]=error}
            if let data=try? JSONSerialization.data(withJSONObject:status){let file=directory.appendingPathComponent("status.json");try? data.write(to:file,options:.atomic);chmod(file.path,0o644)}
            usleep(750_000)
        }
        try runtime.reconcile(activeKeys:[],enabled:false)
    }
}
