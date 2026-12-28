import Foundation

@main struct NetworkUpgradeVerification {
    static func main() {
        var old: [String: Any] = ["running": true, "requested": false, "updated": 100.0,
                                  "enabled": false, "owned": 0]
        precondition(NetworkUpgrade.action(old) == .replace)
        old["owned"] = 1
        precondition(NetworkUpgrade.action(old) == .waitForRestore)
        old["requested"] = true
        old["enabled"] = true
        precondition(NetworkUpgrade.action(old) == .keep, "Never stop a working active filter")
        var new = old
        new["revision"] = NetworkControl.revision
        new["enabled"] = false
        new["requested"] = false
        new["owned"] = 0
        precondition(NetworkUpgrade.action(new) == .keep)
        precondition(!NetworkUpgrade.current(new, since: 101))
        precondition(NetworkUpgrade.current(new, since: 100))
        new["running"] = false
        precondition(!NetworkUpgrade.current(new))
        precondition(NetworkUpgrade.action(new) == .replace)
        print("PASS: upgrade idle legacy service, wait for restore, require fresh revision")
    }
}
