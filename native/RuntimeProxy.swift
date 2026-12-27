import Foundation

// A small transactional reconciler; never touches routes, DNS or VPN configuration.
final class RuntimeProxy {
    private(set) var records:[String:[String:Any]]
    let read:(String)->[String:Any]?
    let write:(String,[String:Any]?)->Bool
    let persist:([String:[String:Any]]) throws -> Void
    init(records:[String:[String:Any]],read:@escaping(String)->[String:Any]?,write:@escaping(String,[String:Any]?)->Bool,persist:@escaping([String:[String:Any]]) throws -> Void){
        self.records=records;self.read=read;self.write=write;self.persist=persist
    }
    func error(_ text:String)->NSError{NSError(domain:"TimeBack.RuntimeProxy",code:1,userInfo:[NSLocalizedDescriptionKey:text])}
    func save(_ next:[String:[String:Any]]) throws {try persist(next);records=next}
    func reconcile(activeKeys:Set<String>,enabled:Bool) throws {
        var issues=[String]()
        for key in Array(records.keys) where !enabled || !activeKeys.contains(key) {
            guard let record=records[key],let original=record["original"] as? [String:Any],let installed=record["installed"] as? [String:Any] else {throw error("Повреждена резервная копия сети")}
            if let current=read(key) {
                var previous=current
                for prefix in ["HTTP","HTTPS"] where SystemProxyPolicy.enabled(current,prefix+"Enable") && current[prefix+"Proxy"] as? String == "127.0.0.1" && (current[prefix+"Port"] as? NSNumber)?.intValue == 8876 {
                    for suffix in ["Enable","Proxy","Port"] {previous[prefix+suffix]=original[prefix+suffix]}
                }
                for field in ["ExceptionsList","ExcludeSimpleHostnames"] {
                    let a=current[field].map{[field:$0]} ?? [:],b=installed[field].map{[field:$0]} ?? [:]
                    if NSDictionary(dictionary:a).isEqual(to:b){previous[field]=original[field]}
                }
                let target:[String:Any]? = (record["existed"] as? Bool == false && previous.isEmpty) ? nil : previous
                guard write(key,target) else {issues.append("Не удалось восстановить сеть");continue}
            }
            var next=records;next.removeValue(forKey:key);try save(next)
        }
        if enabled {
            for key in activeKeys {
                let existing=read(key),current=existing ?? [:]
                if SystemProxyPolicy.isOurs(current) {continue}
                if SystemProxyPolicy.hasForeignProxy(current) || (SystemProxyPolicy.hasOwnedEndpoint(current) && records[key] != nil) {
                    issues.append("Другой прокси управляет активным подключением");continue
                }
                let installed=SystemProxyPolicy.install(current)
                var next=records;next[key]=["original":current,"installed":installed,"existed":existing != nil]
                try save(next)
                if !write(key,installed){issues.append("macOS не разрешила настроить активное подключение")}
            }
        }
        if !issues.isEmpty{throw error(issues.joined(separator:". "))}
    }
}
