import Foundation

/// The local door for the Claude plugin and `Glide send`: one JSON line in, one JSON line out, per connection.
/// Only this Mac user can reach it: the socket file is private to them and each caller's user is checked.
// shortcut: any program running as this user can still drive Glide through it, the same as it could drive the Mac directly; pin callers by code signature once Glide has a real signing identity
func serve(path: String, handle: @escaping ([String: Any]) -> [String: Any]) throws {
    unlink(path)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8)
    guard fd >= 0, bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw NSError(domain: "Glide", code: 1, userInfo: [NSLocalizedDescriptionKey: "cannot open socket at \(path)"]) }
    withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: bytes) }
    let old = umask(0o177)  // the socket file is born private, with no moment where others could connect
    let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    umask(old)
    guard bound == 0, listen(fd, 16) == 0 else { throw NSError(domain: "Glide", code: 2, userInfo: [NSLocalizedDescriptionKey: "cannot listen at \(path)"]) }

    Thread.detachNewThread {
        while true {
            let c = accept(fd, nil, nil)
            guard c >= 0 else {
                usleep(100_000)
                continue
            }
            Thread.detachNewThread {
                defer { close(c) }
                var uid: uid_t = 0, gid: gid_t = 0
                guard getpeereid(c, &uid, &gid) == 0, uid == getuid() else { return }
                var on: Int32 = 1
                setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
                var wait = timeval(tv_sec: 5, tv_usec: 0)
                setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
                var input = Data()
                var chunk = [UInt8](repeating: 0, count: 65536)
                while input.last != 0x0A, input.count < 1_000_000 {
                    let n = recv(c, &chunk, chunk.count, 0)
                    if n <= 0 { break }
                    input.append(contentsOf: chunk[0..<n])
                }
                let msg = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any]
                let reply = msg.map(handle) ?? ["status": "error", "detail": "send one JSON object per connection"]
                guard var out = try? JSONSerialization.data(withJSONObject: reply) else { return }
                out.append(0x0A)
                out.withUnsafeBytes { buf in
                    var sent = 0
                    while sent < buf.count {
                        let n = send(c, buf.baseAddress! + sent, buf.count - sent, 0)
                        if n <= 0 { break }
                        sent += n
                    }
                }
            }
        }
    }
}
