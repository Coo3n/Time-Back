import AppKit
import Carbon

// Send real Apple events to a local synthetic receiver. Never read the user's browser windows.
typealias Desc = NSAppleEventDescriptor
final class Fixture: NSObject {
    var redirects = 0
    var reads = 0
    @objc func handle(_ event: Desc, reply: Desc) {
        func data(_ object: Desc) -> Desc { object.forKeyword(AEKeyword(keyAEKeyData))! }
        let spec = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))!
        let property = data(spec).typeCodeValue
        let container = spec.forKeyword(AEKeyword(keyAEContainer))!
        let result = Desc.list()
        if property == BrowserEvents.code("ID  ") {
            precondition(data(container).descriptorType == typeAbsoluteOrdinal)
            result.insert(Desc(int32: 42), at: 1)
        } else {
            let tab = data(container)
            let window = container.forKeyword(AEKeyword(keyAEContainer))!
            precondition(data(window).int32Value == 42)
            precondition([BrowserEvents.code("pURL"), BrowserEvents.code("URL ")].contains(property))
            if event.eventID == kAESetData {
                precondition(tab.int32Value == 2)
                precondition(event.paramDescriptor(forKeyword: AEKeyword(keyAEData))?.stringValue == "http://127.0.0.1:8876/_timeback/blocked")
                redirects += 1
                return
            }
            if tab.descriptorType == typeAbsoluteOrdinal {
                for (i, url) in ["https://example.org/", "https://youtube.com/", "https://discord.com/"].enumerated() {
                    result.insert(Desc(string: url), at: i+1)
                }
            } else {
                reads += 1
                // Third tab changed after initial check, so it must not be overwritten.
                reply.setParam(Desc(string: tab.int32Value == 2 ? "https://youtube.com/" : "https://example.org/"),
                               forKeyword: AEKeyword(keyDirectObject))
                return
            }
        }
        reply.setParam(result, forKeyword: AEKeyword(keyDirectObject))
    }
}

@main struct BrowserEventVerification {
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.prohibited)
        let fixture = Fixture()
        for event in [kAEGetData, kAESetData] {
            NSAppleEventManager.shared().setEventHandler(fixture, andSelector: #selector(Fixture.handle(_:reply:)),
                                                        forEventClass: kAECoreSuite, andEventID: event)
        }
        let snapshot = SiteSnapshot(rules: Rules(enabled: true, days: [], domains: ["youtube.com","discord.com"]),
                                    used: [:], now: Date())
        let deadline = Date().addingTimeInterval(5)
        DispatchQueue.global().async {
            do {
                for safari in [false,true] {
                    try BrowserEvents(pid: getpid(), safari: safari).enforce(snapshot, stillActive: { true })
                }
            } catch { print("Apple event test error",error) }
        }
        while Date()<deadline && fixture.reads < 4 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
        guard fixture.redirects == 2 && fixture.reads == 4 else {
            print("FAIL",fixture.redirects,fixture.reads); exit(1)
        }
        print("PASS: Safari and Chromium event forms, redirects, unaffected and moved tabs")
    }
}
