import Foundation

public enum ClientError: Error, CustomStringConvertible {
    case daemonNotRunning(String)
    case permissionDenied(String)
    case io(String)
    case daemon(String)

    public var description: String {
        switch self {
        case .daemonNotRunning(let path):
            return "chargecapd is not running (no socket at \(path)). Install it with scripts/install.sh."
        case .permissionDenied(let path):
            return "permission denied on \(path): only admin users can talk to chargecapd"
        case .io(let message):
            return "talking to chargecapd failed: \(message)"
        case .daemon(let message):
            return message
        }
    }
}

/// Sends one request to chargecapd over its Unix socket and returns the status it replies with.
public enum Client {
    public static func send(_ request: Request, socketPath: String = Paths.socket) throws -> Status {
        // [Step] Connect to the daemon's socket
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ClientError.io(String(cString: strerror(errno))) }
        defer { close(fd) }
        // [Step] Report a daemon that closes early as an error, rather than dying from SIGPIPE
        disableSigpipe(fd)
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = try unixAddress(socketPath)
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        // [Case] Connection refused: say why in terms the user can act on
        if connected != 0 {
            switch errno {
            case ENOENT, ECONNREFUSED: throw ClientError.daemonNotRunning(socketPath)
            case EACCES, EPERM: throw ClientError.permissionDenied(socketPath)
            default: throw ClientError.io(String(cString: strerror(errno)))
            }
        }

        // [Step] Send the request as one JSON line
        var line = try JSONEncoder().encode(request)
        line.append(0x0a)
        try line.withUnsafeBytes { buf in
            var sent = 0
            while sent < buf.count {
                let n = write(fd, buf.baseAddress! + sent, buf.count - sent)
                guard n > 0 else { throw ClientError.io(String(cString: strerror(errno))) }
                sent += n
            }
        }

        // [Step] Read the reply until the daemon closes the connection
        var reply = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = read(fd, &chunk, chunk.count)
            // [Case] Error or timeout
            if n < 0 { throw ClientError.io(String(cString: strerror(errno))) }
            // [Case] Daemon closed the connection: reply complete
            if n == 0 { break }
            reply.append(contentsOf: chunk[0..<n])
        }

        // [Step] Decode the reply
        let response = try JSONDecoder().decode(Response.self, from: reply)
        // [Case] The daemon rejected the request
        if let error = response.error { throw ClientError.daemon(error) }
        guard let status = response.status else { throw ClientError.io("empty reply") }
        return status
    }

    /// Makes a write to a socket whose other end has closed fail with EPIPE, instead of killing
    /// the whole process with SIGPIPE.
    public static func disableSigpipe(_ fd: Int32) {
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    /// Builds a sockaddr_un for a filesystem path.
    public static func unixAddress(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        guard bytes.count < capacity else { throw ClientError.io("socket path too long: \(path)") }
        withUnsafeMutableBytes(of: &addr.sun_path) { buf in
            buf.copyBytes(from: bytes)
            buf[bytes.count] = 0
        }
        return addr
    }
}
