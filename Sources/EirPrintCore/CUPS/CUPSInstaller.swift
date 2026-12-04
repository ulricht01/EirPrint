import Foundation

public enum CUPSInstaller {
    public static let backendInstallPath = "/usr/libexec/cups/backend/eirprint"
    public static let ppdInstallPath = "/Library/Application Support/EirPrint/EirPrint.ppd"
    public static let printerName = "EirPrint"

    public static var isInstalled: Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: backendInstallPath) else { return false }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/lpstat")
        process.arguments = ["-p", printerName]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Installs the CUPS backend, PDF PPD, shared config directory, and registers the `EirPrint` printer
    /// using a single macOS administrator authorization prompt.
    public static func installVirtualPrinter(
        backendSourcePath: String,
        ppdSourcePath: String,
        profile: PrintProfile
    ) async -> AuthResult {
        guard FileManager.default.fileExists(atPath: backendSourcePath) else {
            return AuthResult(success: false, message: "Backend binary not found at \(backendSourcePath)")
        }
        guard FileManager.default.fileExists(atPath: ppdSourcePath) else {
            return AuthResult(success: false, message: "PPD file not found at \(ppdSourcePath)")
        }

        // Write current profile to user config first, then copy to /Library/Application Support/EirPrint/config.json as root
        try? ProfileStore.save(profile)
        let userConfig = ProfileStore.userConfigURL.path
        let userCred = ProfileStore.userDirectory.appendingPathComponent(".cred").path
        let systemCred = ProfileStore.systemDirectory.appendingPathComponent(".cred").path
        let currentUser = NSUserName()

        let credSetup: String
        if FileManager.default.fileExists(atPath: userCred) {
            credSetup = "cp '\(escapeShell(userCred))' '\(systemCred)' && chown '\(escapeShell(currentUser))' '\(systemCred)' && chmod 0600 '\(systemCred)'"
        } else {
            credSetup = "touch '\(systemCred)' && chown '\(escapeShell(currentUser))' '\(systemCred)' && chmod 0600 '\(systemCred)'"
        }

        let shellCmd = """
        mkdir -p '/Library/Application Support/EirPrint' && \
        cp '\(escapeShell(backendSourcePath))' '\(backendInstallPath)' && \
        chown root:wheel '\(backendInstallPath)' && \
        chmod 0700 '\(backendInstallPath)' && \
        cp '\(escapeShell(ppdSourcePath))' '\(ppdInstallPath)' && \
        chmod 0644 '\(ppdInstallPath)' && \
        cp '\(escapeShell(userConfig))' '\(ProfileStore.systemConfigURL.path)' && \
        chmod 0666 '\(ProfileStore.systemConfigURL.path)' && \
        \(credSetup) && \
        touch '/Library/Application Support/EirPrint/jobs.jsonl' && \
        chmod 0666 '/Library/Application Support/EirPrint/jobs.jsonl' && \
        /usr/sbin/lpadmin -p '\(printerName)' -E -v 'eirprint://queue' -P '\(ppdInstallPath)' -D 'EirPrint (Windows Domain PDF)' -L 'On-Premise Print Server' -o printer-error-policy=abort-job
        """

        let appleScript = "do shell script \"\(escapeAppleScript(shellCmd))\" with administrator privileges"

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = ["-e", appleScript]

                let errPipe = Pipe()
                process.standardError = errPipe

                do {
                    try process.run()
                    process.waitUntilExit()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                    if process.terminationStatus == 0 {
                        continuation.resume(returning: AuthResult(
                            success: true,
                            message: "Virtual printer 'EirPrint' installed! You can now select it from Cmd+P in any app."
                        ))
                    } else {
                        continuation.resume(returning: AuthResult(
                            success: false,
                            message: "Installation cancelled or failed: \(errStr)"
                        ))
                    }
                } catch {
                    continuation.resume(returning: AuthResult(
                        success: false,
                        message: "Failed to launch installer: \(error.localizedDescription)"
                    ))
                }
            }
        }
    }

    /// Generates a minimal valid 1-page PDF for testing the print pipeline.
    public static func generateTestPDF(username: String, hostname: String) -> Data {
        let content = """
        BT
        /F1 18 Tf
        72 720 Td
        (EirPrint Test Page) Tj
        0 -28 Td
        /F1 12 Tf
        (Spoofed Domain User: \(username)) Tj
        0 -18 Td
        (Spoofed Windows PC: \(hostname)) Tj
        0 -18 Td
        (Timestamp: \(ISO8601DateFormatter().string(from: Date()))) Tj
        ET
        """
        let streamLen = content.utf8.count
        let pdf = """
        %PDF-1.4
        1 0 obj << /Type /Catalog /Pages 2 0 R >> endobj
        2 0 obj << /Type /Pages /Kids [3 0 R] /Count 1 >> endobj
        3 0 obj << /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >> endobj
        4 0 obj << /Length \(streamLen) >>
        stream
        \(content)
        endstream
        endobj
        5 0 obj << /Type /Font /Subtype /Type1 /BaseFont /Helvetica >> endobj
        xref
        0 6
        0000000000 65535 f 
        0000000009 00000 n 
        0000000058 00000 n 
        0000000115 00000 n 
        0000000241 00000 n 
        0000000490 00000 n 
        trailer << /Size 6 /Root 1 0 R >>
        startxref
        558
        %%EOF
        """
        return Data(pdf.utf8)
    }

    private static func escapeShell(_ str: String) -> String {
        str.replacingOccurrences(of: "'", with: "'\\''")
    }

    private static func escapeAppleScript(_ str: String) -> String {
        str
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
