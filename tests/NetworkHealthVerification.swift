import Foundation
import Darwin

// Use only ephemeral loopback sockets. No system proxy, installed service or live port.
@main struct NetworkHealthVerification {
    static func probe(_ parts: [String], delay: useconds_t = 0, expected: Bool) {
        let server = socket(AF_INET, SOCK_STREAM, 0)
        precondition(server >= 0)
        defer { close(server) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = UInt32(INADDR_LOOPBACK).bigEndian
        let port = withUnsafeMutablePointer(to: &address) { pointer -> UInt16 in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                var length = socklen_t(MemoryLayout<sockaddr_in>.size)
                precondition(bind(server, $0, length) == 0 && listen(server, 1) == 0)
                precondition(getsockname(server, $0, &length) == 0)
            }
            return UInt16(bigEndian: pointer.pointee.sin_port)
        }
        precondition(port != 0 && port != 8876)
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            defer { done.signal() }
            let peer = accept(server, nil, nil)
            guard peer >= 0 else { return }
            defer { close(peer) }
            var one: Int32 = 1
            setsockopt(peer, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            var request = [UInt8](repeating: 0, count: 256)
            guard Darwin.read(peer, &request, request.count) > 0 else { return }
            for part in parts {
                if delay > 0 { usleep(delay) }
                let bytes = Array(part.utf8)
                if bytes.withUnsafeBytes({ Darwin.write(peer, $0.baseAddress, bytes.count) }) < 0 { return }
            }
        }
        let start = DispatchTime.now()
        let healthy = NetworkControl.healthy(port: port)
        let elapsed = (DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1_000_000
        precondition(healthy == expected && elapsed < 550, "Unexpected health response after \(elapsed) ms")
        precondition(done.wait(timeout: .now() + 2) == .success)
    }

    static func main() {
        let status = "HTTP/1.0 200 OK\r\n"
        let marker = "X-TimeBack-Proxy: 1\r\n"
        probe([status, marker, "\r\n"], delay: 1_000, expected: true)
        probe([status + marker], expected: false)
        probe([status + "\r\n" + marker], expected: false)
        probe(["HTTP/1.0 503 Unavailable\r\n" + marker + "\r\n"], expected: false)
        probe([status, "X-TimeBack-", "Proxy: 1\r\n", "\r\n"], delay: 160_000, expected: false)
        print("PASS: loopback status, complete headers, marker position and total response deadline")
    }
}
