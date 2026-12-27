import Foundation
@main struct UsageSnapshotVerification {
 static func main() {
  let date = ISO8601DateFormatter().date(from: "2026-11-11T12:00:00Z")!
  let calendar = Calendar(identifier: .gregorian)
  let d=calendar.dateComponents([.year,.month,.day],from:date)
  let today=String(format:"%04d-%02d-%02d",d.year!,d.month!,d.day!)
  let stale=UsageState(updated:date.timeIntervalSince1970,date:"2026-11-10",seconds:["app:test":60])
  precondition(stale.secondsForDay(date).isEmpty, "Yesterday's usage must not block today's allowance")
  let fresh=UsageState(updated:date.timeIntervalSince1970,date:today,seconds:["app:test":60])
  precondition(fresh.secondsForDay(date)["app:test"] == 60)
  var sample=fresh
  sample.proxyRunning=true
  precondition(sample.proxyReady(at:date))
  precondition(!sample.proxyReady(at:date.addingTimeInterval(5)))
  precondition(!sample.proxyReady(at:date.addingTimeInterval(-1)))
  sample.proxyRunning=false
  precondition(!sample.proxyReady(at:date))
  print("PASS: native quota snapshot respects local calendar day")
 }
}
