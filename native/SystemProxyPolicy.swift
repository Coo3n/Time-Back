import Foundation

enum SystemProxyPolicy {
    static let keys = ["HTTPEnable", "HTTPProxy", "HTTPPort", "HTTPSEnable", "HTTPSProxy", "HTTPSPort", "ExceptionsList", "ExcludeSimpleHostnames"]
    static func enabled(_ config: [String: Any], _ key: String) -> Bool { (config[key] as? NSNumber)?.boolValue == true }
    static func isOurs(_ config: [String: Any]) -> Bool {
        ["HTTP", "HTTPS"].allSatisfy { enabled(config, $0 + "Enable") && config[$0 + "Proxy"] as? String == "127.0.0.1" && (config[$0 + "Port"] as? NSNumber)?.intValue == 8876 }
    }
    static func hasOwnedEndpoint(_ config: [String: Any]) -> Bool {
        ["HTTP", "HTTPS"].contains { enabled(config, $0 + "Enable") && config[$0 + "Proxy"] as? String == "127.0.0.1" && (config[$0 + "Port"] as? NSNumber)?.intValue == 8876 }
    }
    static func tunnelOverrides(primaryInterface:String, effective:[String:Any]) -> Bool {
        (primaryInterface.hasPrefix("utun") || primaryInterface.hasPrefix("ppp")) && !isOurs(effective)
    }
    static func shouldInstall(_ config: [String: Any]) -> Bool { !isOurs(config) }
    static func hasForeignProxy(_ config: [String: Any]) -> Bool {
        if ["SOCKSEnable", "ProxyAutoConfigEnable", "ProxyAutoDiscoveryEnable"].contains(where: { enabled(config, $0) }) { return true }
        return ["HTTP", "HTTPS"].contains { enabled(config, $0 + "Enable") && (config[$0 + "Proxy"] as? String != "127.0.0.1" || (config[$0 + "Port"] as? NSNumber)?.intValue != 8876) }
    }
    static func install(_ original: [String: Any]) -> [String: Any] {
        var value=original
        for prefix in ["HTTP", "HTTPS"] { value[prefix + "Enable"]=1; value[prefix + "Proxy"]="127.0.0.1"; value[prefix + "Port"]=8876 }
        // Preserve local development and local-network services. No arbitrary
        // previous website bypasses: they would silently evade site rules.
        value["ExceptionsList"]=["localhost", "127.0.0.1", "::1", "*.local"]
        value["ExcludeSimpleHostnames"]=1
        return value
    }
    static func canRestore(_ current: [String: Any], installed: [String: Any]) -> Bool {
        let a=current.filter { keys.contains($0.key) }, b=installed.filter { keys.contains($0.key) }
        return NSDictionary(dictionary:a).isEqual(to:b)
    }
    static func restore(_ current: [String: Any], original: [String: Any], installed: [String: Any]) -> [String: Any]? {
        guard canRestore(current, installed:installed) else { return nil }
        var result=current
        for key in keys { result[key]=original[key] }
        return result
    }
}
