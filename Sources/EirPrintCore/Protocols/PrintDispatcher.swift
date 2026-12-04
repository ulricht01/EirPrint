import Foundation

/// Central dispatcher used by both `eirprint-backend` (CUPS) and `EirPrint.app` (direct file/test print).
public enum PrintDispatcher {
    public static func dispatch(
        profile: PrintProfile,
        password: String?,
        jobId: String,
        jobTitle: String,
        rawPayload: Data
    ) async throws -> PrintJobRecord {
        let spoofedUser = profile.formattedUsername
        let spoofedHost = profile.sanitizedHostname

        let finalPayload = PJLWrapper.wrapIfNeeded(
            data: rawPayload,
            username: spoofedUser,
            hostname: spoofedHost,
            jobTitle: jobTitle,
            enabled: profile.injectPJLHeaders
        )

        let numericJobId = Int(jobId) ?? Int.random(in: 1...999)

        do {
            switch profile.protocolType {
            case .lpd:
                try LPDClient.sendJob(
                    host: profile.serverHost,
                    port: profile.serverPort,
                    queue: profile.queueName,
                    hostname: spoofedHost,
                    username: spoofedUser,
                    jobTitle: jobTitle,
                    jobNumber: numericJobId,
                    payload: finalPayload,
                    usePrivilegedPort: profile.usePrivilegedLPDPort
                )
            case .ipp, .ipps:
                let authUser = profile.domain.isEmpty ? profile.username : "\(profile.domain)\\\(profile.username)"
                try await IPPClient.sendJob(
                    host: profile.serverHost,
                    port: profile.serverPort,
                    queue: profile.queueName,
                    useTLS: profile.protocolType == .ipps,
                    username: spoofedUser,
                    authUser: authUser,
                    password: password,
                    hostname: spoofedHost,
                    jobTitle: jobTitle,
                    payload: finalPayload
                )
            case .smb:
                try SMBClient.sendJob(
                    host: profile.serverHost,
                    queue: profile.queueName,
                    domain: profile.domain,
                    username: profile.username,
                    password: password,
                    jobId: jobId,
                    jobTitle: jobTitle,
                    payload: finalPayload
                )
            }

            let record = PrintJobRecord(
                jobId: jobId,
                title: jobTitle,
                spoofedUser: spoofedUser,
                spoofedHost: spoofedHost,
                protocolName: profile.protocolType.rawValue,
                server: "\(profile.serverHost):\(profile.serverPort)",
                queue: profile.queueName,
                byteCount: finalPayload.count,
                success: true,
                message: "Sent successfully"
            )
            JobLogger.append(record)
            return record
        } catch {
            let record = PrintJobRecord(
                jobId: jobId,
                title: jobTitle,
                spoofedUser: spoofedUser,
                spoofedHost: spoofedHost,
                protocolName: profile.protocolType.rawValue,
                server: "\(profile.serverHost):\(profile.serverPort)",
                queue: profile.queueName,
                byteCount: finalPayload.count,
                success: false,
                message: error.localizedDescription
            )
            JobLogger.append(record)
            throw error
        }
    }
}
