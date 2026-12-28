import Foundation
import Darwin

enum NetworkControl {
    static let revision = 2

    // One deadline for connect, write and all fragments of the response.
    // A trickle of bytes must never stall recovery of the system proxy.
    static func healthy(port: UInt16 = 8876) -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + 300_000_000
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var one: Int32 = 1
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else { return false }

        func ready(_ event: Int32) -> Bool {
            var item = pollfd(fd: fd, events: Int16(event), revents: 0)
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { return false }
            let milliseconds = Int32((deadline - now + 999_999) / 1_000_000)
            return poll(&item, 1, milliseconds) == 1 && (item.revents & item.events) != 0 &&
                DispatchTime.now().uptimeNanoseconds <= deadline
        }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = UInt32(INADDR_LOOPBACK).bigEndian
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result != 0 {
            var failure: Int32 = 0
            var size = socklen_t(MemoryLayout<Int32>.size)
            guard errno == EINPROGRESS, ready(POLLOUT),
                  getsockopt(fd, SOL_SOCKET, SO_ERROR, &failure, &size) == 0, failure == 0 else { return false }
        }
        let request = Array("GET /_timeback/health HTTP/1.0\r\nHost: 127.0.0.1\r\n\r\n".utf8)
        guard request.withUnsafeBytes({ Darwin.write(fd, $0.baseAddress, request.count) }) == request.count else { return false }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 512)
        let end = Data("\r\n\r\n".utf8)
        while data.count < 2048 && ready(POLLIN) {
            let count = Darwin.read(fd, &buffer, min(buffer.count, 2048 - data.count))
            guard count > 0 else { return false }
            data.append(contentsOf: buffer.prefix(count))
            guard let boundary = data.range(of: end) else { continue }
            let headers = String(decoding: data[..<boundary.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            return headers.first?.hasPrefix("HTTP/1.0 200 ") == true && headers.dropFirst().contains("X-TimeBack-Proxy: 1")
        }
        return false
    }

    static func enabled(path:String,uid:uid_t)->Bool {
        let fd=open(path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)
        guard fd>=0 else{return false};defer{close(fd)}
        var info=stat()
        guard fstat(fd,&info)==0,info.st_uid==uid,(info.st_mode&S_IFMT)==S_IFREG,info.st_size>0,info.st_size<1024 else{return false}
        var bytes=[UInt8](repeating:0,count:Int(info.st_size))
        guard Darwin.read(fd,&bytes,bytes.count)==bytes.count else{return false}
        let value=(try? JSONSerialization.jsonObject(with:Data(bytes))) as? [String:Any]
        return value?["enabled"] as? Bool == true
    }
    static func restored(_ status:[String:Any],since:Double)->Bool {
        guard status["running"] as? Bool == true, status["error"] == nil,
              let updated=status["updated"] as? Double,updated>=since else{return false}
        return status["enabled"] as? Bool == false && status["owned"] as? Int == 0
    }
}
