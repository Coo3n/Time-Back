import Foundation
import ServiceManagement

@main struct NetworkUpgradeVerification {
    @MainActor static func main() async throws {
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
        var tunnel: [String: Any] = ["requested": true, "running": true, "enabled": true, "proxyReady": true]
        precondition(NetworkUpgrade.canAssessTunnel(tunnel))
        for field in ["running", "requested", "enabled", "proxyReady"] {
            var unavailable = tunnel
            unavailable[field] = false
            precondition(!NetworkUpgrade.canAssessTunnel(unavailable))
        }
        tunnel["starting"] = true
        precondition(!NetworkUpgrade.canAssessTunnel(tunnel))
        // Simulate the two Mac failure modes without touching launchd or the network.
        for firstRegistrationFails in [false, true] {
            var state: SMAppService.Status = .enabled
            var registrations = 0, retired = 0, elapsed: UInt64 = 0
            var readyAt: UInt64 = 0
            try await NetworkUpgrade.start(state: { state }, snapshot: {
                if registrations == 2 {
                    return ["running": true, "revision": NetworkControl.revision, "updated": Date().timeIntervalSince1970]
                }
                return ["running": false]
            }, retire: {
                retired += 1
                state = .notRegistered
                readyAt = elapsed + 1_000
            }, register: {
                precondition(elapsed >= readyAt)
                registrations += 1
                if registrations == 1 && firstRegistrationFails { throw CocoaError(.fileWriteUnknown) }
                state = .enabled
            }, wait: { elapsed += $0 })
            precondition(registrations == 2 && retired == (firstRegistrationFails ? 1 : 2))
            precondition(elapsed < 15_000)
        }
        try await NetworkUpgrade.start(state: { .requiresApproval }, snapshot: { [:] },
            retire: { preconditionFailure() }, register: { preconditionFailure() }, wait: { _ in preconditionFailure() })
        do {
            try await NetworkUpgrade.start(state: { .enabled }, snapshot: { ["running":false] },
                retire: { preconditionFailure() }, register: { preconditionFailure() }, wait: { _ in throw CancellationError() })
            preconditionFailure()
        } catch is CancellationError {}
        print("PASS: upgrade, fresh heartbeat, VPN status, retry, approval and cancellation")
    }
}
