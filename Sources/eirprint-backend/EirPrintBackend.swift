import Foundation
import EirPrintCore

private let CUPS_BACKEND_OK: Int32 = 0
private let CUPS_BACKEND_FAILED: Int32 = 1

func logErr(_ msg: String) {
    FileHandle.standardError.write(Data((msg + "\n").utf8))
}

@main
struct EirPrintBackend {
    static func main() async {
        let args = CommandLine.arguments

        // Discovery mode: CUPS runs the backend with no arguments (argc == 1)
        if args.count == 1 {
            print("network eirprint://queue \"EirPrint\" \"EirPrint Windows Domain Virtual Printer\"")
            Foundation.exit(CUPS_BACKEND_OK)
        }

        guard args.count >= 6 else {
            logErr("ERROR: Usage: eirprint job-id user title copies options [file]")
            Foundation.exit(CUPS_BACKEND_FAILED)
        }

        let jobId = args[1]
        let macUser = args[2]
        let title = args[3].isEmpty ? "EirPrint Job \(jobId)" : args[3]
        let filePath = args.count >= 7 ? args[6] : nil

        let payload: Data
        if let filePath {
            do {
                payload = try Data(contentsOf: URL(fileURLWithPath: filePath))
            } catch {
                logErr("ERROR: Failed to read print file \(filePath): \(error.localizedDescription)")
                Foundation.exit(CUPS_BACKEND_FAILED)
            }
        } else {
            payload = FileHandle.standardInput.readDataToEndOfFile()
        }

        let profile = ProfileStore.load()
        if profile.serverHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            logErr("ERROR: EirPrint server host is not configured. Open EirPrint.app to set up your print server.")
            Foundation.exit(CUPS_BACKEND_FAILED)
        }

        if profile.formattedUsername.isEmpty {
            logErr("ERROR: EirPrint domain username is not configured. Open EirPrint.app to set up your domain user.")
            Foundation.exit(CUPS_BACKEND_FAILED)
        }

        logErr("INFO: Sending job \(jobId) (\(title)) as \(profile.formattedUsername) from \(profile.sanitizedHostname) via \(profile.protocolType.rawValue) (local macOS user: \(macUser))")

        let password: String?
        if geteuid() == 0 {
            password = KeychainStore.loadBackendSecret(forAccount: profile.username, macUser: macUser)
        } else {
            password = KeychainStore.loadPassword(account: profile.username)
                ?? KeychainStore.loadBackendSecret(forAccount: profile.username, macUser: macUser)
        }

        do {
            _ = try await PrintDispatcher.dispatch(
                profile: profile,
                password: password,
                jobId: jobId,
                jobTitle: title,
                rawPayload: payload
            )
            logErr("INFO: Job \(jobId) sent successfully to \(profile.serverHost):\(profile.serverPort)/\(profile.queueName)")
            Foundation.exit(CUPS_BACKEND_OK)
        } catch {
            logErr("ERROR: \(error.localizedDescription)")
            Foundation.exit(CUPS_BACKEND_FAILED)
        }
    }
}
