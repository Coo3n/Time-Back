import Foundation
func check(_ value: @autoclosure () -> Bool) { precondition(value()) }
let message: [String: Any] = ["schema":1,"focused":true,"tabs":[["host":"www.youtube.com","active":true,"audible":true],["host":"bank.test","active":true]]]
let result = try SafariPulse.sanitize(message, domains:["youtube.com"], now:100)
check(result["browser"] as? String == "safari")
check(result["updated"] as? Double == 100)
check((result["tabs"] as? [[String:Any]])?.count == 1)
check(result["audioSupported"] as? Bool == false)
let first = (result["tabs"] as! [[String:Any]])[0]
check(first["host"] as? String == "youtube.com" && first["audible"] as? Bool == false)
var supported = message
supported["audioSupported"] = true
let wildcard = try SafariPulse.sanitize(supported, domains:["*"], now:100)
check((wildcard["tabs"] as! [[String:Any]])[0]["host"] as? String == "*")
check((wildcard["tabs"] as! [[String:Any]])[0]["audible"] as? Bool == true)
let legacy = try SafariPulse.sanitize(message, domains:["*","*.youtube.com"], now:100)
check((legacy["tabs"] as! [[String:Any]])[0]["host"] as? String == "youtube.com")
check(!SafariPulse.boolean(1)); check(SafariPulse.boolean(true))
check(SafariPulse.fresh(100.0, now:102));check(!SafariPulse.fresh(100.0, now:104));check(!SafariPulse.fresh(101.0, now:100))
do { _ = try SafariPulse.sanitize(["schema":1,"tabs":Array(repeating:["host":"x"],count:501)], domains:["*"],now:1); fatalError("oversize accepted") } catch {}
print("PASS: Safari protocol bounds, host filtering, strict booleans and expiry")

let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: root) }
let shared = root.appendingPathComponent("group")
let inbox = shared.appendingPathComponent("pulses")
let worker = root.appendingPathComponent("worker")
try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
let bridge = SafariGroupBridge(directory: shared, workerFolder: worker)
let pulse: [String: Any] = ["browser":"safari", "updated":100.0,"focused":true,"tabs":[["host":"video.test","active":true,"audible":true],["host":"private.test","active":true]]]
try JSONSerialization.data(withJSONObject:pulse).write(to:inbox.appendingPathComponent("default.json"))
try bridge.tick(targets:[["domain":"video.test","blocked":false]],healthy:true,now:102)
let forwardedURL = worker.appendingPathComponent("browsers/safari-default.json")
let forwarded = try JSONSerialization.jsonObject(with:Data(contentsOf:forwardedURL)) as! [String:Any]
check(forwarded["updated"] as? Double == 100.0)
check((forwarded["tabs"] as? [[String:Any]])?.count == 1)
try FileManager.default.removeItem(at:forwardedURL)
try bridge.tick(targets:[["domain":"video.test","blocked":false]],healthy:true,now:104)
check(!FileManager.default.fileExists(atPath:forwardedURL.path))
print("PASS: Safari App Group adapter filters hosts and never refreshes stale pulses")
