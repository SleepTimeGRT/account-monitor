import Foundation
import Darwin

/// Native Unix-only transport. A single monotonic deadline bounds connect, write and all reads.
/// The peer's kernel-reported UID and PID must match the protected discovery record.
enum OrcaLocalSocket {
    static func verify(endpoint: URL, pid: pid_t, executable: URL, timeout: TimeInterval) throws {
        let fd = try connect(endpoint: endpoint, pid: pid, executable: executable, deadline: deadline(timeout))
        close(fd)
    }

    static func exchange(endpoint: URL, pid: pid_t, executable: URL, request: Data, timeout: TimeInterval) throws -> Data {
        let until = deadline(timeout)
        let fd = try connect(endpoint: endpoint, pid: pid, executable: executable, deadline: until)
        defer { close(fd) }
        try request.withUnsafeBytes { bytes in
            var sent = 0
            while sent < bytes.count {
                try ready(fd, event: Int16(POLLOUT), deadline: until)
                let n = write(fd, bytes.baseAddress!.advanced(by: sent), bytes.count - sent)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw OrcaRPCError.transport }
                sent += n
            }
        }
        var result = Data(), frame = Data(), buffer = [UInt8](repeating: 0, count: 8192)
        var totalBytes = 0
        while true {
            try ready(fd, event: Int16(POLLIN), deadline: until)
            let n = read(fd, &buffer, buffer.count)
            if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
            guard n > 0, totalBytes + n <= 1_048_576 else { throw OrcaRPCError.transport }
            totalBytes += n
            for byte in buffer.prefix(n) {
                if byte == 10 {
                    if frame.isEmpty { continue }
                    if let json = try? JSONSerialization.jsonObject(with: frame) as? [String: Any], json["_keepalive"] as? Bool == true { frame.removeAll(keepingCapacity: true); continue }
                    result = frame
                    return result
                }
                frame.append(byte)
            }
        }
    }

    static func processStartTime(pid: pid_t) throws -> TimeInterval {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { throw OrcaRPCError.validation }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
    }

    static func processExecutable(pid: pid_t) throws -> String {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { throw OrcaRPCError.validation }
        return String(decoding: buffer.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func deadline(_ timeout: TimeInterval) -> UInt64 {
        DispatchTime.now().uptimeNanoseconds + UInt64(max(0.001, min(timeout, 60)) * 1_000_000_000)
    }

    private static func connect(endpoint: URL, pid: pid_t, executable: URL, deadline: UInt64) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(endpoint.path.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { throw OrcaRPCError.validation }
        withUnsafeMutableBytes(of: &address.sun_path) { bytes in bytes.copyBytes(from: path); bytes[path.count] = 0 }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw OrcaRPCError.transport }
        do {
            guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0 else { throw OrcaRPCError.transport }
            var one: Int32 = 1
            guard setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size)) == 0 else { throw OrcaRPCError.transport }
            let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
            guard connected == 0 || errno == EINPROGRESS else { throw OrcaRPCError.transport }
            try ready(fd, event: Int16(POLLOUT), deadline: deadline)
            var socketError: Int32 = 0, size = socklen_t(MemoryLayout<Int32>.size)
            guard getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &size) == 0, socketError == 0 else { throw OrcaRPCError.transport }
            var uid: uid_t = 0, gid: gid_t = 0, peerPID: pid_t = 0
            size = socklen_t(MemoryLayout<pid_t>.size)
            guard getpeereid(fd, &uid, &gid) == 0, OrcaLocalRPCClient.isTrustedOwner(uid, allowRoot: false),
                  getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &peerPID, &size) == 0, peerPID == pid,
                  try processExecutable(pid: peerPID) == executable.path else { throw OrcaRPCError.validation }
            return fd
        } catch { close(fd); throw error }
    }

    private static func ready(_ fd: Int32, event: Int16, deadline: UInt64) throws {
        while true {
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { throw OrcaRPCError.transport }
            let remaining = Int32(max(1, min((deadline - now) / 1_000_000, UInt64(Int32.max))))
            var descriptor = pollfd(fd: fd, events: event, revents: 0)
            let outcome = poll(&descriptor, 1, remaining)
            if outcome < 0 && errno == EINTR { continue }
            guard outcome > 0, descriptor.revents & event != 0 else { throw OrcaRPCError.transport }
            return
        }
    }
}
