import AppKit
import Carbon

// Synthetic Apple events sent to this process only. No user windows or network.
private typealias Desc = NSAppleEventDescriptor
private final class Fixture: NSObject {
    var address = "https://smotrim.ru/video/987"
    var sourceReads = 0
    var writes = 0
    var move = false

    @objc func handle(_ event: Desc, reply: Desc) {
        let code = BrowserEvents.code
        let spec = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))!
        let prop = spec.forKeyword(AEKeyword(keyAEKeyData))!.typeCodeValue
        let container = spec.forKeyword(AEKeyword(keyAEContainer))!
        let tab = container.forKeyword(AEKeyword(keyAEKeyData))!
        func answer(_ result: Desc) { reply.setParam(result, forKeyword: AEKeyword(keyDirectObject)) }
        if prop == code("pmnd") || prop == code("pvis") { return answer(Desc(boolean: prop == code("pvis"))) }
        if prop == code("ID  ") {
            let ids = Desc.list()
            ids.insert(Desc(int32: 7), at: 1)
            return answer(ids)
        }
        if prop == code("conT") {
            precondition(tab.typeCodeValue == code("cTab"))
            sourceReads += 1
            if move { address = "https://smotrim.ru/news/123" }
            return answer(Desc(string: "<html><head><meta property='og:type' content='video.episode'></head><body></body></html>"))
        }
        if event.eventID == kAESetData {
            precondition(tab.typeCodeValue == code("cTab") && prop == code("pURL"))
            precondition(event.paramDescriptor(forKeyword: AEKeyword(keyAEData))?.stringValue == "http://127.0.0.1:8876/_timeback/blocked")
            writes += 1
            return
        }
        let value = Desc(string: prop == code("pnam") ? "Клевер" : address)
        if tab.descriptorType == typeAbsoluteOrdinal {
            let list = Desc.list()
            list.insert(value, at: 1)
            return answer(list)
        }
        answer(value)
    }
}

@main struct SafariMetadataVerification {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let fixture = Fixture()
        for event in [kAEGetData, kAESetData] {
            NSAppleEventManager.shared().setEventHandler(fixture, andSelector: #selector(Fixture.handle(_:reply:)),
                                                         forEventClass: kAECoreSuite, andEventID: event)
        }
        let rules = Rules(enabled: true, days: [], series: true)
        let policy = SiteSnapshot(rules: rules, used: [:], now: Date())
        DispatchQueue.global().async {
            do {
                let events = BrowserEvents(pid: getpid(), safari: true, isForeground: { true })
                let inactive = BrowserEvents(pid: getpid(), safari: true, isForeground: { false })
                _ = try inactive.selectedPage(checkSeries: true)
                var attempts = 0
                try events.enforce(policy, stillActive: { true }) // Background window.
                _ = try events.selectedPage(checkSeries: false)
                _ = try BrowserEvents(pid: getpid(), safari: false).selectedPage(checkSeries: true)
                DispatchQueue.main.sync { precondition(fixture.sourceReads == 0) }
                for _ in 0..<2 {
                    let page = try events.selectedPage(checkSeries: true)
                    precondition(page?.isSeries == true)
                }
                DispatchQueue.main.sync { precondition(fixture.sourceReads == 1) }
                try events.enforce(policy, stillActive: { true }, previous: policy, onAttempt: { attempts += 1 })
                DispatchQueue.main.sync {
                    precondition(fixture.sourceReads == 2 && fixture.writes == 1)
                    fixture.move = true
                }
                try events.enforce(policy, stillActive: { true }, previous: policy, onAttempt: { attempts += 1 })
                precondition(attempts == 1)
                DispatchQueue.main.async {
                    precondition(fixture.sourceReads == 3 && fixture.writes == 1)
                    print("PASS: foreground Safari metadata, quota cache, revalidation, moved page intact")
                    exit(0)
                }
            } catch { print(error); exit(1) }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(10))
        exit(1)
    }
}
