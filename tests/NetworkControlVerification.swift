import Foundation
import Darwin
@main struct VerifyNetworkControl {
 static func main() throws {
  let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
  defer{try? FileManager.default.removeItem(at:dir)}
  let path=dir.appendingPathComponent("control").path
  mkfifo(path,0o600)
  let start=Date();precondition(!NetworkControl.enabled(path:path,uid:getuid()))
  precondition(Date().timeIntervalSince(start)<0.2,"FIFO must not block privileged health loop")
  unlink(path)
  try Data("{\"enabled\":true}".utf8).write(to:URL(fileURLWithPath:path))
  precondition(NetworkControl.enabled(path:path,uid:getuid()))
  precondition(!NetworkControl.restored(["running":false],since:100))
  precondition(!NetworkControl.restored(["running":true,"updated":99.0,"enabled":false,"owned":0],since:100))
  precondition(!NetworkControl.restored(["running":true,"updated":101.0,"enabled":true,"owned":0],since:100))
  precondition(!NetworkControl.restored(["running":true,"updated":101.0,"enabled":false,"owned":1],since:100))
  precondition(!NetworkControl.restored(["running":true,"updated":101.0,"enabled":false,"owned":0,"error":"test"],since:100))
  precondition(NetworkControl.restored(["running":true,"updated":101.0,"enabled":false,"owned":0],since:100))
  print("PASS: control rejects FIFO and restoration requires fresh acknowledgement")
 }
}
