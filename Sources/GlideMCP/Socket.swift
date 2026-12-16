import Foundation

/// One request to the Glide app: connect, send one JSON line, read one JSON line back.
/// Returns the reply line, or a JSON error line when the app cannot be reached.
public func askApp(_ socketPath: String, _ command: [String: Any], timeout: Int = 0) -> String {
    func fail(_ why: String) -> String {
        let obj = ["status": "error", "detail": why]
        return String(data: try! JSONSerialization.data(withJSONObject: obj), encoding: .utf8)!
    }
    guard var body = try? JSONSerialization.data(withJSONObject: command) else { return fail("bad command") }
    body.append(0x0A)

    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return fail("socket() failed") }
    defer { close(fd) }
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    if timeout > 0 {
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
    }

    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = Array(socketPath.utf8)
    guard pathBytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return fail("socket path too long") }
    withUnsafeMutableBytes(of: &addr.sun_path) { buf in
        buf.copyBytes(from: pathBytes)
        buf[pathBytes.count] = 0
    }
    let connected = withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
    guard connected == 0 else { return fail("Glide app is not running (no socket at \(socketPath))") }

    let sent = body.withUnsafeBytes { send(fd, $0.baseAddress, $0.count, 0) }
    guard sent == body.count else { return fail("could not send to Glide app") }

    var reply = Data()
    var chunk = [UInt8](repeating: 0, count: 65536)
    while true {
        let n = recv(fd, &chunk, chunk.count, 0)
        if n <= 0 { break }
        reply.append(contentsOf: chunk[0..<n])
        if chunk[n - 1] == 0x0A { break }
    }
    let line = String(decoding: reply, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    return line.isEmpty ? fail("no reply from Glide app") : line
}
