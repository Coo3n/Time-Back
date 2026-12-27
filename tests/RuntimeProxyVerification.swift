import Foundation
@main struct VerifyRuntimeProxy {
 static func main() throws {
  var values:[String:[String:Any]]=["vpn":["HTTPEnable":0,"Other":"keep"]]
  var durable=[String:[String:Any]]();var writes=0
  let runtime=RuntimeProxy(records:[:],read:{values[$0]},write:{key,value in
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
  print("PASS: runtime proxy backup, restore, reconnect, conflict, missing route and recovery")
 }
}
