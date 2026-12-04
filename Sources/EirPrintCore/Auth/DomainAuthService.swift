import Foundation

public struct AuthResult: Sendable {
    public let success: Bool
    public let message: String

    public init(success: Bool, message: String) {
        self.success = success
        self.message = message
    }
}

/// Verifies Active Directory / LDAP credentials and optionally acquires a Kerberos TGT.
public enum DomainAuthService {
    /// Tests domain login via `/usr/bin/ldapsearch` simple bind against the configured AD/LDAP server.
    public static func testLDAPLogin(profile: PrintProfile, password: String) async -> AuthResult {
        let host = profile.ldapServer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty else {
            return AuthResult(success: false, message: "LDAP / AD Server host is empty.")
        }
        guard !profile.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return AuthResult(success: false, message: "Username is empty.")
        }

        let scheme = profile.useLDAPS ? "ldaps" : "ldap"
        let port = profile.useLDAPS ? 636 : 389
        let uri = "\(scheme)://\(host):\(port)"

        // AD accepts UPN (user@domain) or Down-Level Logon Name (DOMAIN\user) for simple bind.
        let bindDN: String
        if !profile.domain.isEmpty {
            if profile.domain.contains(".") {
                bindDN = "\(profile.username)@\(profile.domain)"
            } else {
                bindDN = "\(profile.domain)\\\(profile.username)"
            }
        } else {
            bindDN = profile.username
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/ldapsearch")
                process.arguments = [
                    "-x",
                    "-H", uri,
                    "-D", bindDN,
                    "-w", password,
                    "-s", "base",
                    "-b", "",
                    "(objectClass=*)",
                    "defaultNamingContext"
                ]

                var env = ProcessInfo.processInfo.environment
                if profile.allowSelfSignedTLS {
                    env["LDAPTLS_REQCERT"] = "never"
                }
                process.environment = env

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                    process.waitUntilExit()
                    let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    let outStr = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                    if process.terminationStatus == 0 {
                        continuation.resume(returning: AuthResult(
                            success: true,
                            message: "LDAP bind succeeded as \(bindDN)."
                        ))
                    } else {
                        let detail = errStr.isEmpty ? outStr : errStr
                        continuation.resume(returning: AuthResult(
                            success: false,
                            message: "LDAP bind failed (exit \(process.terminationStatus)): \(detail)"
                        ))
                    }
                } catch {
                    continuation.resume(returning: AuthResult(
                        success: false,
                        message: "Failed to run ldapsearch: \(error.localizedDescription)"
                    ))
                }
            }
        }
    }

    /// Acquires a Kerberos Ticket Granting Ticket (TGT) via `/usr/bin/kinit`.
    public static func acquireKerberosTicket(username: String, domain: String, password: String) async -> AuthResult {
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let realm = domain.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !cleanUser.isEmpty, !realm.isEmpty else {
            return AuthResult(success: false, message: "Username and Realm/Domain are required for Kerberos.")
        }

        let principal = "\(cleanUser)@\(realm)"
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/kinit")
                process.arguments = ["--password-file=STDIN", principal]

                let inPipe = Pipe()
                let errPipe = Pipe()
                process.standardInput = inPipe
                process.standardError = errPipe

                do {
                    try process.run()
                    if let pwData = (password + "\n").data(using: .utf8) {
                        inPipe.fileHandleForWriting.write(pwData)
                    }
                    inPipe.fileHandleForWriting.closeFile()
                    process.waitUntilExit()

                    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                    let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                    if process.terminationStatus == 0 {
                        continuation.resume(returning: AuthResult(
                            success: true,
                            message: "Kerberos ticket acquired for \(principal)."
                        ))
                    } else {
                        continuation.resume(returning: AuthResult(
                            success: false,
                            message: "kinit failed (exit \(process.terminationStatus)): \(errStr)"
                        ))
                    }
                } catch {
                    continuation.resume(returning: AuthResult(
                        success: false,
                        message: "Failed to run kinit: \(error.localizedDescription)"
                    ))
                }
            }
        }
    }
}
