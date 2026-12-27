import AppKit
import Carbon

typealias Desc = NSAppleEventDescriptor
final class SelectionFixture: NSObject {
    var reads = 0
    var windows = 0
    @objc func handle(_ event: Desc, reply: Desc) {
        let spec = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))!
        func property(_ descriptor: Desc) -> UInt32 {
            descriptor.forKeyword(AEKeyword(keyAEKeyData))!.typeCodeValue
        }
        func answer(_ result: Desc) { reply.setParam(result, forKeyword: AEKeyword(keyDirectObject)) }
        let code = BrowserEvents.code
        if property(spec) == code("pmnd") {
            windows += 1
            answer(Desc(boolean: windows == 2 || windows == 5))
        } else if property(spec) == code("pvis") {
            answer(Desc(boolean: windows != 3 && windows != 6))
        } else {
            let tab = spec.forKeyword(AEKeyword(keyAEContainer))!
            precondition(windows == 1 || windows == 4 || windows == 7)
            precondition(property(tab) == code(windows == 1 ? "acTa" : "cTab"))
            precondition(property(spec) == code(windows == 1 ? "URL " : "pURL"))
            reads += 1
            answer(Desc(string:windows == 7 ? "https://other.test/" : "https://sub.youtube.com/secret?q=private"))
        }
    }
}

@main struct ActivityVerification {
    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let fixture = SelectionFixture()
        NSAppleEventManager.shared().setEventHandler(fixture, andSelector:#selector(SelectionFixture.handle(_:reply:)),
                                                     forEventClass:kAECoreSuite, andEventID:kAEGetData)
        let domains = ["youtube.com", "sub.youtube.com", "*"]
        precondition(BrowserActivity.target("chrome://newtab", domains) == nil)
        precondition(BrowserActivity.target("https://youtu.be/", domains) == "domain:youtube.com")
        precondition(BrowserActivity.target("https://unrelated.example/", domains) == "domain:*")
        precondition(BrowserActivity.target("https://sub.youtube.com/", domains) == "domain:sub.youtube.com")
        precondition(BrowserActivity.names["ru.yandex.desktop.yandex-browser"] == "yandex")
        precondition(BrowserActivity.windowID(pid: 8, windows: []) == nil)
        let window: [String:Any] = [kCGWindowOwnerPID as String:8, kCGWindowNumber as String:112,
                                   kCGWindowLayer as String:0, kCGWindowAlpha as String:1.0,
                                   kCGWindowBounds as String:CGRect(x:0,y:0,width:400,height:200).dictionaryRepresentation]
        precondition(BrowserActivity.windowID(pid: 8, windows: [window]) == 112)
        precondition(BrowserActivity.windowID(pid: 9, windows: [window]) == nil)
        let token = BrowserActivity.Request(pid:8, window:112, generation:2)
        precondition(!token.matches(pid:9, window:112, generation:2))
        precondition(!token.matches(pid:8, window:113, generation:2))
        precondition(!token.matches(pid:8, window:112, generation:3))
        precondition(token.matches(pid:8, window:112, generation:2))
        var access = BrowserActivity.Access()
        let now=Date()
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try! FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: false)
        let request = tmp.appendingPathComponent("request-safari-access")
        precondition(!BrowserActivity.takeSafariRequest(in: tmp, now: now))
        try! Data().write(to: request)
        precondition(!BrowserActivity.takeSafariRequest(in: tmp, now: now.addingTimeInterval(60)))
        try! Data().write(to: request)
        precondition(!BrowserActivity.takeSafariRequest(in: tmp, now: now.addingTimeInterval(-0.2)))
        precondition(FileManager.default.fileExists(atPath: request.path),"request created after tick must survive")
        precondition(BrowserActivity.takeSafariRequest(in: tmp, now: Date()))
        precondition(!BrowserActivity.takeSafariRequest(in: tmp, now: Date()))
        try! FileManager.default.removeItem(at: tmp)
        access.record("ok", browser:"chrome", current:true, now:now)
        access.record("denied", browser:"chrome", current:false, now:now)
        precondition(access.status["chrome"] == "denied")
        precondition(!access.shouldRequest("chrome", at:now.addingTimeInterval(10)))
        access.record("ok", browser:"chrome", current:false, now:now)
        precondition(access.status["chrome"] == "denied")
        precondition(access.shouldRequest("chrome", at:now.addingTimeInterval(31)))
        access.record("ok", browser:"chrome", current:true, now:now.addingTimeInterval(32))
        precondition(access.status["chrome"] == "ok")
        DispatchQueue.global().async {
            do {
                for n in 1...7 {
                    let url = try BrowserEvents(pid:getpid(), safari:n >= 4).selectedTab()
                    precondition((url != nil) == [1,4,7].contains(n))
                    let key = url.flatMap { BrowserActivity.target($0, ["youtube.com"]) }
                    precondition(key == ([1,4].contains(n) ? "domain:youtube.com" : nil))
                }
                DispatchQueue.main.async {
                    precondition(fixture.reads == 3)
                    print("PASS: active tab, hidden and minimized windows, PID, generation, privacy")
                    exit(0)
                }
            } catch { print(error); exit(1) }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(6))
        exit(1)
    }
}
