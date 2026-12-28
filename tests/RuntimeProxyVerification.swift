import Foundation
@main struct VerifyRuntimeProxy {
 static func main() throws {
  var values:[String:[String:Any]]=["vpn":["HTTPEnable":0,"Other":"keep"]]
  var durable=[String:[String:Any]]();var writes=0
  let runtime=RuntimeProxy(records:[:],read:{values[$0]},confirmedAbsent:{values[$0] == nil},write:{key,value in
   precondition(durable[key] != nil,"Backup must exist before network mutation")
   values[key]=value;writes += 1;return true
  },persist:{durable=$0})
  try runtime.reconcile(activeKeys:["vpn"],enabled:true)
  precondition(SystemProxyPolicy.isOurs(values["vpn"]!))
  try runtime.reconcile(activeKeys:["vpn"],enabled:true);precondition(writes==1)
  values["vpn"]?["Other"]="new"
  try runtime.reconcile(activeKeys:[],enabled:false)
  precondition(values["vpn"]?["HTTPEnable"] as? Int == 0 && values["vpn"]?["Other"] as? String == "new")
  precondition(durable.isEmpty)
  values["vpn"]=["HTTPEnable":0]
  try runtime.reconcile(activeKeys:["vpn"],enabled:true)
  values.removeValue(forKey:"vpn")
  try runtime.reconcile(activeKeys:[],enabled:false)
  precondition(values["vpn"] == nil && durable["vpn"] != nil, "Allow a removed service one cycle to reappear")
  try runtime.reconcile(activeKeys:[],enabled:false)
  precondition(values["vpn"]==nil && durable.isEmpty,"Removed VPN must never be resurrected")
  values["vpn"]=["SOCKSEnable":1]
  do{try runtime.reconcile(activeKeys:["vpn"],enabled:true);preconditionFailure("Foreign proxy overwritten")}catch{}
  precondition(durable.isEmpty && values["vpn"]?["SOCKSEnable"] as? Int == 1)
  values["vpn"]=["HTTPEnable":0]
  try runtime.reconcile(activeKeys:["vpn"],enabled:true)
  let recovered=RuntimeProxy(records:durable,read:{values[$0]},write:{values[$0]=$1;return true},persist:{durable=$0})
  try recovered.reconcile(activeKeys:[],enabled:false)
  precondition(values["vpn"]?["HTTPEnable"] as? Int == 0 && durable.isEmpty)
  values["vpn"]=["HTTPEnable":0]
  try runtime.reconcile(activeKeys:["vpn"],enabled:true)
  values["vpn"]?["ExceptionsList"]=["new.example"]
  values["vpn"]?["HTTPProxy"]="foreign.proxy"
  do {try runtime.reconcile(activeKeys:[],enabled:false)}catch{}
  precondition(!SystemProxyPolicy.hasOwnedEndpoint(values["vpn"]!),"Worker death must remove our HTTPS endpoint despite foreign HTTP/bypass changes")
  precondition(values["vpn"]?["HTTPProxy"] as? String == "foreign.proxy")
  precondition(values["vpn"]?["ExceptionsList"] as? [String] == ["new.example"])
  var changed=false
  let failed=RuntimeProxy(records:[:],read:{_ in [:]},write:{_,_ in changed=true;return true},persist:{_ in throw NSError(domain:"disk",code:1)})
  do{try failed.reconcile(activeKeys:["vpn"],enabled:true);preconditionFailure()}catch{}
  precondition(!changed,"Disk failure must not mutate network")
  try checkRecovery()
  print("PASS: runtime proxy backup, restore, reconnect, conflict, missing route and recovery")
 }

 static func checkRecovery() throws {
    typealias Config = RuntimeProxy.Config
    let original: Config = ["HTTPEnable": 0, "Other": "keep", "ExceptionsList": ["intranet"]]
    var config = ["wifi": original, "other": original]
    var saved = [String: Config]()
    var unavailable = Set<String>(), writeFails = false, writeIgnored = false, writes = 0
    func controller() -> RuntimeProxy {
        RuntimeProxy(records: saved, read: { unavailable.contains($0) ? nil : config[$0] },
                     confirmedAbsent: { !unavailable.contains($0) && config[$0] == nil },
                     write: { key, value in
            writes += 1
            guard !writeFails else { return false }
            if !writeIgnored { config[key] = value }
            return true
        }, persist: { saved = $0 })
    }
    func mustFail(_ action: () throws -> Void) {
        do { try action(); preconditionFailure("An unconfirmed change must not be reported as a success") }
        catch {}
    }

    var runtime = controller()
    unavailable.insert("wifi")
    mustFail { try runtime.reconcile(activeKeys: ["wifi"], enabled: true) }
    precondition(writes == 0 && saved.isEmpty, "A failed read must never become an empty installation")
    unavailable.removeAll()
    try runtime.reconcile(activeKeys: ["wifi", "other"], enabled: true)
    unavailable.insert("wifi")
    mustFail { try runtime.reconcile(activeKeys: [], enabled: false) }
    precondition(saved["wifi"] != nil && saved["other"] == nil && !SystemProxyPolicy.hasOwnedEndpoint(config["other"]!))
    runtime = controller()
    mustFail { try runtime.reconcile(activeKeys: ["wifi"], enabled: true) }
    precondition(runtime.records.count == 1 && writes == 3)
    unavailable.removeAll()
    let installed = config.removeValue(forKey: "wifi")
    try runtime.reconcile(activeKeys: [], enabled: false)
    precondition(saved["wifi"] != nil && writes == 3)
    config["wifi"] = installed
    writeFails = true
    mustFail { try runtime.reconcile(activeKeys: [], enabled: false) }
    writeFails = false
    writeIgnored = true
    mustFail { try runtime.reconcile(activeKeys: [], enabled: false) }
    precondition(saved["wifi"] != nil && SystemProxyPolicy.isOurs(config["wifi"]!))
    writeIgnored = false
    try runtime.reconcile(activeKeys: [], enabled: false)
    precondition(saved.isEmpty && NSDictionary(dictionary: original).isEqual(to: config["wifi"]!))

    try runtime.reconcile(activeKeys: ["new"], enabled: true)
    precondition(SystemProxyPolicy.isOurs(config["new"]!))
    try runtime.reconcile(activeKeys: [], enabled: false)
    precondition(config["new"] == nil && saved.isEmpty, "Remove only our newly created entity")

    try runtime.reconcile(activeKeys: ["wifi"], enabled: true)
    config["wifi"]?["HTTPProxy"] = "foreign.proxy"
    config["wifi"]?["HTTPSProxy"] = "foreign.proxy"
    let replacement = config["wifi"]!, count = writes
    mustFail { try runtime.reconcile(activeKeys: ["wifi"], enabled: true) }
    try runtime.reconcile(activeKeys: [], enabled: false)
    precondition(writes == count && saved.isEmpty && NSDictionary(dictionary: replacement).isEqual(to: config["wifi"]!))
    print("PASS: transient reads, independent services, readback, retries and external proxy ownership")
 }
}
