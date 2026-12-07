// SPDX-License-Identifier: GPL-2.0-or-later
// A minimal QMP client: the power button, waking a sleeping machine, and asking whether it sleeps.
import Foundation

enum QMP {
    /// Send one command on the machine's QMP socket (capabilities handshake first) and return QEMU's reply line,
    /// skipping asynchronous event lines. nil when QEMU cannot be reached.
    static func request(_ command: String, socket path: String) -> String? {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            for (i, b) in bytes.enumerated() { buf[i] = b }
            buf[bytes.count] = 0
        }
        var tv = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
            }
        }
        guard ok else { return nil }
        func readLine() -> String? {
            var line = [UInt8]()
            var c: UInt8 = 0
            while read(fd, &c, 1) == 1 {
                if c == 10 { return String(decoding: line, as: UTF8.self) }
                line.append(c)
            }
            return nil
        }
        func reply() -> String? {
            while let l = readLine() { if !l.contains("\"event\"") { return l } }
            return nil
        }
        func write(_ s: String) -> Bool {
            let d = Array((s + "\n").utf8)
            return d.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, d.count) == d.count }
        }
        guard readLine() != nil,                                                  // greeting
              write(#"{"execute":"qmp_capabilities"}"#), reply() != nil,
              write(#"{"execute":"\#(command)"}"#) else { return nil }
        return reply()
    }

    @discardableResult
    static func send(_ command: String, socket path: String) -> Bool {
        request(command, socket: path)?.contains("\"return\"") ?? false
    }

    /// The guest put itself to sleep (ACPI S3): QEMU keeps running, the screen stays dark until a wake-up.
    static func isSuspended(socket path: String) -> Bool {
        request("query-status", socket: path)?.contains("\"suspended\"") ?? false
    }
}
