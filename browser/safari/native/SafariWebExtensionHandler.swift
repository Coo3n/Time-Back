import Foundation
import SafariServices

final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        func reply(_ data: [String: Any]) {
            let response = NSExtensionItem()
            response.userInfo = [SFExtensionMessageKey: data]
            context.completeRequest(returningItems: [response], completionHandler: nil)
        }
        do {
            guard let group = Bundle.main.object(forInfoDictionaryKey: "TimeBackAppGroup") as? String,
                  let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group),
                  let item = context.inputItems.first as? NSExtensionItem,
                  let message = item.userInfo?[SFExtensionMessageKey] as? [String: Any] else {
                reply(["healthy": false, "error": "Safari bridge is not configured"]); return
            }
            let directory = root.appendingPathComponent("TimeBackSafari", isDirectory: true)
            let data = try Data(contentsOf: directory.appendingPathComponent("rules.json"))
            guard data.count <= 262144,
                  let state = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let targets = state["targets"] as? [[String: Any]] else { throw SafariPulseError.malformed }
            let now = Date().timeIntervalSince1970
            guard SafariPulse.fresh(state["updated"], now: now) else { reply(["healthy": false, "targets": []]); return }
            let domains = targets.compactMap { $0["domain"] as? String }
            guard SafariPulse.boolean(message["audioSupported"]) else {
                reply(["healthy": false, "targets": targets, "error": "Safari does not expose reliable per-tab audio state"]); return
            }
            let pulse = try SafariPulse.sanitize(message, domains: domains, now: now)
            // Profile identity comes from Safari, never JavaScript.
            let profile = (item.userInfo?[SFExtensionProfileKey] as? UUID)?.uuidString ?? "default"
            let inbox = directory.appendingPathComponent("pulses", isDirectory: true)
            try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
            try JSONSerialization.data(withJSONObject: pulse).write(to: inbox.appendingPathComponent(profile + ".json"), options: .atomic)
            reply(["healthy": SafariPulse.boolean(state["healthy"]), "targets": targets])
        } catch { reply(["healthy": false, "error": "Safari bridge is unavailable"] ) }
    }
}
