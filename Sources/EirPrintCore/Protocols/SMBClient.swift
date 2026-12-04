import Foundation
import Darwin

public enum SMBError: LocalizedError, Sendable {
    case backendMissing
    case missingPassword
    case timedOut(String)
    case failed(Int32, String)

    public var errorDescription: String? {
        switch self {
        case .backendMissing:
            return "macOS CUPS SMB backend (/usr/libexec/cups/backend/smb) not found."
        case .missingPassword:
            return "No domain password saved for SMB. Enter your password in EirPrint and click Save."
        case .timedOut(let msg):
            return "SMB print timed out after 15s\(msg.isEmpty ? "" : ": \(msg)")."
        case .failed(let code, let msg):
            return "SMB print failed (exit \(code)): \(msg)"
        }
    }
}

/// Submits print jobs to a Windows SMB printer share using macOS's built-in CUPS SMB backend.
public enum SMBClient {
    private static let smbBackendPath = "/usr/libexec/cups/backend/smb"

    public static func sendJob(
        host: String,
        queue: String,
        domain: String,
        username: String,
        password: String?,
        jobId: String,
        jobTitle: String,
        payload: Data
    ) throws {
        guard FileManager.default.isExecutableFile(atPath: smbBackendPath) else {
            throw SMBError.backendMissing
        }
        guard let password, !password.isEmpty else {
            throw SMBError.missingPassword
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("eirprint-\(UUID().uuidString).pdf")
        let errURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("eirprint-smb-\(UUID().uuidString).log")

        try payload.write(to: tempURL)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: tempURL)
            try? FileManager.default.removeItem(at: errURL)
        }

        let encodedUser = username.addingPercentEncoding(withAllowedCharacters: .urlUserAllowed) ?? username
        let encodedPass = password.addingPercentEncoding(withAllowedCharacters: .urlPasswordAllowed) ?? password
        let encodedQueue = queue.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? queue

        let domainPrefix = domain.isEmpty ? "" : "\(domain);"
        let deviceURI = "smb://\(domainPrefix)\(encodedUser):\(encodedPass)@\(host)/\(encodedQueue)"

        let process = Process()
        process.executableURL = URL(fileURLWithPath: smbBackendPath)
        process.arguments = [jobId, username, jobTitle, "1", "", tempURL.path]
        process.standardInput = FileHandle.nullDevice

        let errHandle = try FileHandle(forWritingTo: errURL)
        process.standardOutput = errHandle
        process.standardError = errHandle

        var env = ProcessInfo.processInfo.environment
        env["DEVICE_URI"] = deviceURI
        env["AUTH_USERNAME"] = domain.isEmpty ? username : "\(domain)\\\(username)"
        env["AUTH_PASSWORD"] = password
        process.environment = env

        let doneSem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            doneSem.signal()
        }

        try process.run()

        if doneSem.wait(timeout: .now() + 15) == .timedOut {
            process.terminate()
            if doneSem.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
            }
            try? errHandle.close()
            let errStr = (try? String(contentsOf: errURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw SMBError.timedOut(errStr)
        }

        try? errHandle.close()
        if process.terminationStatus != 0 {
            let errStr = (try? String(contentsOf: errURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw SMBError.failed(process.terminationStatus, errStr)
        }
    }
}
