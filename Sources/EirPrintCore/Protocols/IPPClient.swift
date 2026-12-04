import Foundation

public enum IPPError: LocalizedError, Sendable {
    case invalidURL(String)
    case httpError(Int, String)
    case ippError(UInt16, String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url): return "Invalid IPP printer URI: \(url)"
        case .httpError(let code, let body): return "IPP HTTP error \(code): \(body)"
        case .ippError(let status, let msg): return String(format: "IPP error 0x%04X: %@", status, msg)
        }
    }
}

/// Handles HTTP Basic, NTLM, and Negotiate authentication challenges (e.g., Windows IIS Internet Printing).
private final class IPPAuthDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let authUser: String
    private let password: String
    private var attemptCount = 0

    init(authUser: String, password: String) {
        self.authUser = authUser
        self.password = password
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let method = challenge.protectionSpace.authenticationMethod
        if method == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }

        if (method == NSURLAuthenticationMethodNTLM ||
            method == NSURLAuthenticationMethodNegotiate ||
            method == NSURLAuthenticationMethodHTTPBasic ||
            method == NSURLAuthenticationMethodDefault),
           !authUser.isEmpty,
           !password.isEmpty,
           attemptCount < 2 {
            attemptCount += 1
            let cred = URLCredential(user: authUser, password: password, persistence: .forSession)
            completionHandler(.useCredential, cred)
            return
        }

        completionHandler(.performDefaultHandling, nil)
    }
}

/// Pure-Swift RFC 8011 IPP/IPPS Print-Job client with Windows identity attributes and NTLM/Basic auth.
public enum IPPClient {
    /// Returns candidate IPP URL paths for a queue name (supporting both CUPS `/printers/<q>` and Windows IIS `/printers/<q>/.printer`).
    public static func candidatePaths(for queue: String) -> [String] {
        let trimmed = queue.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return ["/ipp/print"]
        }
        if trimmed.hasPrefix("/") {
            return [trimmed]
        }
        if trimmed.hasSuffix("/.printer") {
            return ["/printers/\(trimmed)"]
        }
        // Try Windows IIS Internet Printing endpoint first, then standard CUPS/IPP endpoint
        return ["/printers/\(trimmed)/.printer", "/printers/\(trimmed)"]
    }

    /// Encodes an IPP 2.0 `Print-Job` (0x0002) request packet.
    public static func encodePrintJobRequest(
        printerURI: String,
        username: String,
        hostname: String,
        jobTitle: String,
        documentFormat: String,
        payload: Data,
        requestId: Int32 = 1
    ) -> Data {
        var data = Data()

        // Version 2.0
        data.append(0x02)
        data.append(0x00)
        // Operation: Print-Job (0x0002)
        data.append(contentsOf: UInt16(0x0002).bigEndianBytes)
        // Request ID
        data.append(contentsOf: UInt32(bitPattern: requestId).bigEndianBytes)

        // Operation Attributes Tag (0x01)
        data.append(0x01)
        appendAttribute(&data, tag: 0x47, name: "attributes-charset", value: "utf-8")
        appendAttribute(&data, tag: 0x48, name: "attributes-natural-language", value: "en")
        appendAttribute(&data, tag: 0x45, name: "printer-uri", value: printerURI)
        if !username.isEmpty {
            appendAttribute(&data, tag: 0x42, name: "requesting-user-name", value: username)
        }
        if !jobTitle.isEmpty {
            appendAttribute(&data, tag: 0x42, name: "job-name", value: jobTitle)
        }
        appendAttribute(&data, tag: 0x49, name: "document-format", value: documentFormat)

        // Job Attributes Tag (0x02)
        if !hostname.isEmpty {
            data.append(0x02)
            appendAttribute(&data, tag: 0x42, name: "job-originating-host-name", value: hostname)
        }

        // End of Attributes Tag (0x03)
        data.append(0x03)
        data.append(payload)
        return data
    }

    public static func sendJob(
        host: String,
        port: Int,
        queue: String,
        useTLS: Bool,
        username: String,
        authUser: String,
        password: String?,
        hostname: String,
        jobTitle: String,
        payload: Data
    ) async throws {
        let paths = candidatePaths(for: queue)
        var lastError: Error?

        for path in paths {
            do {
                try await sendSingleAttempt(
                    host: host,
                    port: port,
                    path: path,
                    useTLS: useTLS,
                    username: username,
                    authUser: authUser,
                    password: password,
                    hostname: hostname,
                    jobTitle: jobTitle,
                    payload: payload
                )
                return
            } catch let error as IPPError {
                lastError = error
                if case .httpError(404, _) = error {
                    continue
                }
                throw error
            }
        }

        if let lastError {
            throw lastError
        }
    }

    private static func sendSingleAttempt(
        host: String,
        port: Int,
        path: String,
        useTLS: Bool,
        username: String,
        authUser: String,
        password: String?,
        hostname: String,
        jobTitle: String,
        payload: Data
    ) async throws {
        let scheme = useTLS ? "https" : "http"
        let ippScheme = useTLS ? "ipps" : "ipp"

        guard let httpURL = URL(string: "\(scheme)://\(host):\(port)\(path)") else {
            throw IPPError.invalidURL("\(scheme)://\(host):\(port)\(path)")
        }
        let printerURI = "\(ippScheme)://\(host):\(port)\(path)"

        let docFormat = payload.starts(with: Data("%PDF".utf8)) ? "application/pdf" : "application/octet-stream"
        let body = encodePrintJobRequest(
            printerURI: printerURI,
            username: username,
            hostname: hostname,
            jobTitle: jobTitle,
            documentFormat: docFormat,
            payload: payload
        )

        var request = URLRequest(url: httpURL)
        request.httpMethod = "POST"
        request.setValue("application/ipp", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 20

        let delegate = IPPAuthDelegate(authUser: authUser, password: password ?? "")
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        let (respData, response) = try await session.data(for: request)
        guard let httpResp = response as? HTTPURLResponse else {
            throw IPPError.httpError(0, "Non-HTTP response")
        }
        guard (200...299).contains(httpResp.statusCode) else {
            let text = String(data: respData, encoding: .utf8) ?? ""
            throw IPPError.httpError(httpResp.statusCode, text)
        }

        if respData.count >= 4 {
            let statusCode = (UInt16(respData[2]) << 8) | UInt16(respData[3])
            if statusCode >= 0x0100 {
                throw IPPError.ippError(statusCode, "Server returned IPP error status")
            }
        }
    }

    private static func appendAttribute(_ data: inout Data, tag: UInt8, name: String, value: String) {
        let nameBytes = Data(name.utf8)
        let valueBytes = Data(value.utf8)
        data.append(tag)
        data.append(contentsOf: UInt16(nameBytes.count).bigEndianBytes)
        data.append(nameBytes)
        data.append(contentsOf: UInt16(valueBytes.count).bigEndianBytes)
        data.append(valueBytes)
    }
}

private extension UInt16 {
    var bigEndianBytes: [UInt8] {
        [UInt8((self >> 8) & 0xFF), UInt8(self & 0xFF)]
    }
}

private extension UInt32 {
    var bigEndianBytes: [UInt8] {
        [
            UInt8((self >> 24) & 0xFF),
            UInt8((self >> 16) & 0xFF),
            UInt8((self >> 8) & 0xFF),
            UInt8(self & 0xFF)
        ]
    }
}
