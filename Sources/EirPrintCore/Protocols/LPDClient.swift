import Foundation
import Darwin

public enum LPDError: LocalizedError, Sendable {
    case invalidHost(String)
    case connectionFailed(String)
    case protocolError(String)
    case serverRejected(code: UInt8, context: String)

    public var errorDescription: String? {
        switch self {
        case .invalidHost(let h): return "Could not resolve LPD host '\(h)'."
        case .connectionFailed(let msg): return "LPD connection failed: \(msg)"
        case .protocolError(let msg): return "LPD protocol error: \(msg)"
        case .serverRejected(let code, let ctx): return "LPD server rejected \(ctx) with code \(code)."
        }
    }
}

/// Pure-Swift RFC 1179 Line Printer Daemon (LPD) client with Windows identity spoofing.
public enum LPDClient {
    /// Builds an RFC 1179 control file (`cfA...`) with spoofed Windows hostname and domain username.
    public static func buildControlFile(
        jobNumber: Int,
        hostname: String,
        username: String,
        jobTitle: String
    ) -> Data {
        let numStr = String(format: "%03d", abs(jobNumber) % 1000)
        let dataFileName = "dfA\(numStr)\(hostname)"
        let cleanTitle = jobTitle
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
        let safeTitle = cleanTitle.isEmpty ? "EirPrint Job" : String(cleanTitle.prefix(99))

        let lines = [
            "H\(hostname)",
            "P\(username)",
            "J\(safeTitle)",
            "l\(dataFileName)",
            "U\(dataFileName)",
            "N\(safeTitle)"
        ]
        return Data((lines.joined(separator: "\n") + "\n").utf8)
    }

    public static func sendJob(
        host: String,
        port: Int,
        queue: String,
        hostname: String,
        username: String,
        jobTitle: String,
        jobNumber: Int,
        payload: Data,
        usePrivilegedPort: Bool
    ) throws {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanHost.isEmpty else { throw LPDError.invalidHost(host) }

        let cleanQueue = queue.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetQueue = cleanQueue.isEmpty ? "lp" : cleanQueue

        let fd = try connectSocket(host: cleanHost, port: port, usePrivilegedPort: usePrivilegedPort)
        defer { close(fd) }

        let numStr = String(format: "%03d", abs(jobNumber) % 1000)
        let controlFileName = "cfA\(numStr)\(hostname)"
        let dataFileName = "dfA\(numStr)\(hostname)"

        let controlData = buildControlFile(
            jobNumber: jobNumber,
            hostname: hostname,
            username: username,
            jobTitle: jobTitle
        )

        // 1. Receive a printer job: 0x02 <queue>\n
        var receiveCmd = Data([0x02])
        receiveCmd.append(Data("\(targetQueue)\n".utf8))
        try sendAll(fd: fd, data: receiveCmd)
        try expectAck(fd: fd, context: "Receive Job (queue '\(targetQueue)')")

        // 2. Receive control file: 0x02 <size> <cfName>\n
        var ctrlCmd = Data([0x02])
        ctrlCmd.append(Data("\(controlData.count) \(controlFileName)\n".utf8))
        try sendAll(fd: fd, data: ctrlCmd)
        try expectAck(fd: fd, context: "Control File Header")

        try sendAll(fd: fd, data: controlData)
        try sendAll(fd: fd, data: Data([0x00]))
        try expectAck(fd: fd, context: "Control File Data")

        // 3. Receive data file: 0x03 <size> <dfName>\n
        var dataCmd = Data([0x03])
        dataCmd.append(Data("\(payload.count) \(dataFileName)\n".utf8))
        try sendAll(fd: fd, data: dataCmd)
        try expectAck(fd: fd, context: "Data File Header")

        try sendAll(fd: fd, data: payload)
        try sendAll(fd: fd, data: Data([0x00]))
        try expectAck(fd: fd, context: "Data File Payload")
    }

    private static func connectSocket(host: String, port: Int, usePrivilegedPort: Bool) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM

        var res: UnsafeMutablePointer<addrinfo>?
        let status = getaddrinfo(host, String(port), &hints, &res)
        guard status == 0, let firstAddr = res else {
            let msg = String(cString: gai_strerror(status))
            throw LPDError.connectionFailed("DNS lookup failed for \(host): \(msg)")
        }
        defer { freeaddrinfo(res) }

        var lastError = "Unknown error"
        var ptr: UnsafeMutablePointer<addrinfo>? = firstAddr
        while let addr = ptr {
            let fd = socket(addr.pointee.ai_family, addr.pointee.ai_socktype, addr.pointee.ai_protocol)
            if fd >= 0 {
                var timeout = timeval(tv_sec: 15, tv_usec: 0)
                setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
                setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

                if usePrivilegedPort && geteuid() == 0 && addr.pointee.ai_family == AF_INET {
                    _ = bindPrivilegedIPv4Port(fd: fd)
                }

                if connect(fd, addr.pointee.ai_addr, addr.pointee.ai_addrlen) == 0 {
                    return fd
                }
                lastError = String(cString: strerror(errno))
                close(fd)
            } else {
                lastError = String(cString: strerror(errno))
            }
            ptr = addr.pointee.ai_next
        }

        throw LPDError.connectionFailed(lastError)
    }

    private static func bindPrivilegedIPv4Port(fd: Int32) -> Bool {
        for candidatePort in UInt16(721)...UInt16(731) {
            var localAddr = sockaddr_in()
            localAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            localAddr.sin_family = sa_family_t(AF_INET)
            localAddr.sin_port = candidatePort.bigEndian
            localAddr.sin_addr.s_addr = INADDR_ANY.bigEndian

            let bindResult = withUnsafePointer(to: &localAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if bindResult == 0 {
                return true
            }
        }
        return false
    }

    private static func sendAll(fd: Int32, data: Data) throws {
        try data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return }
            var totalSent = 0
            while totalSent < data.count {
                let n = Darwin.send(fd, base.advanced(by: totalSent), data.count - totalSent, 0)
                if n <= 0 {
                    throw LPDError.protocolError("Socket send failed: \(String(cString: strerror(errno)))")
                }
                totalSent += n
            }
        }
    }

    private static func expectAck(fd: Int32, context: String) throws {
        var byte: UInt8 = 0
        let n = Darwin.recv(fd, &byte, 1, 0)
        if n <= 0 {
            let err = n == 0 ? "Connection closed by server" : String(cString: strerror(errno))
            throw LPDError.protocolError("No ACK for \(context): \(err)")
        }
        if byte != 0x00 {
            throw LPDError.serverRejected(code: byte, context: context)
        }
    }
}
