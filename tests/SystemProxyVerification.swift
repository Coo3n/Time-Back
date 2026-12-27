import Foundation
@main struct VerifySystemProxy {
 static func main(){
  let original:[String:Any] = ["HTTPEnable":0,"ExceptionsList":["*.local"],"Unrelated":"keep"]
  let installed=SystemProxyPolicy.install(original)
  precondition(SystemProxyPolicy.isOurs(installed))
  precondition(installed["Unrelated"] as? String == "keep")
  precondition(!SystemProxyPolicy.hasForeignProxy(original))
  precondition(SystemProxyPolicy.hasForeignProxy(["SOCKSEnable":1,"SOCKSProxy":"127.0.0.1"]))
  precondition(SystemProxyPolicy.hasForeignProxy(["ProxyAutoConfigEnable":1]))
  precondition(!SystemProxyPolicy.hasForeignProxy(installed))
  var changed=installed;changed["HTTPProxy"]="other-proxy"
  precondition(!SystemProxyPolicy.canRestore(changed,installed:installed))
  var unrelated=installed;unrelated["Unrelated"]="new"
  precondition(!SystemProxyPolicy.shouldInstall(unrelated), "Reconnect must not overwrite newer settings on an owned service")
  precondition(SystemProxyPolicy.hasOwnedEndpoint(changed), "A remaining HTTPS proxy must be visible")
  let restored=SystemProxyPolicy.restore(unrelated,original:original,installed:installed)!
  precondition(restored["HTTPEnable"] as? Int == 0 && restored["Unrelated"] as? String == "new")
  precondition(SystemProxyPolicy.tunnelOverrides(primaryInterface:"utun6", effective:["HTTPEnable":0]))
  precondition(!SystemProxyPolicy.tunnelOverrides(primaryInterface:"utun6", effective:installed))
  precondition(!SystemProxyPolicy.tunnelOverrides(primaryInterface:"en0", effective:[:]))
  print("PASS: system proxy policy preserves original settings and refuses conflicts")
 }
}
