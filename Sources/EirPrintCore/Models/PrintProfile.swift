import Foundation

/// How the Windows domain username is formatted in LPD, IPP, and PJL metadata.
public enum UsernameFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    case domainBackslashUser = "DOMAIN\\user"
    case userAtDomain = "user@domain"
    case usernameOnly = "user"

    public var id: String { rawValue }
}

/// Supported print transport protocols to the on-premise print server.
public enum PrintProtocol: String, Codable, CaseIterable, Sendable, Identifiable {
    case lpd = "LPD"
    case ipp = "IPP"
    case ipps = "IPPS"
    case smb = "SMB"

    public var id: String { rawValue }

    public var defaultPort: Int {
        switch self {
        case .lpd: return 515
        case .ipp: return 631
        case .ipps: return 443
        case .smb: return 445
        }
    }
}

/// Persistent configuration shared between EirPrint.app and the root CUPS backend.
public struct PrintProfile: Codable, Equatable, Sendable {
    public var domain: String
    public var username: String
    public var usernameFormat: UsernameFormat
    public var windowsHostname: String

    public var protocolType: PrintProtocol
    public var serverHost: String
    public var serverPort: Int
    public var queueName: String

    public var ldapServer: String
    public var useLDAPS: Bool
    public var allowSelfSignedTLS: Bool

    public var injectPJLHeaders: Bool
    public var usePrivilegedLPDPort: Bool

    public init(
        domain: String = "CORP",
        username: String = "",
        usernameFormat: UsernameFormat = .domainBackslashUser,
        windowsHostname: String = "WIN-WORKSTATION",
        protocolType: PrintProtocol = .lpd,
        serverHost: String = "",
        serverPort: Int = 515,
        queueName: String = "FollowMe",
        ldapServer: String = "",
        useLDAPS: Bool = false,
        allowSelfSignedTLS: Bool = true,
        injectPJLHeaders: Bool = false,
        usePrivilegedLPDPort: Bool = true
    ) {
        self.domain = domain
        self.username = username
        self.usernameFormat = usernameFormat
        self.windowsHostname = windowsHostname
        self.protocolType = protocolType
        self.serverHost = serverHost
        self.serverPort = serverPort
        self.queueName = queueName
        self.ldapServer = ldapServer
        self.useLDAPS = useLDAPS
        self.allowSelfSignedTLS = allowSelfSignedTLS
        self.injectPJLHeaders = injectPJLHeaders
        self.usePrivilegedLPDPort = usePrivilegedLPDPort
    }

    /// Formats the configured user according to `usernameFormat`.
    public var formattedUsername: String {
        let cleanUser = username.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanUser.isEmpty else { return "" }

        switch usernameFormat {
        case .domainBackslashUser:
            return cleanDomain.isEmpty ? cleanUser : "\(cleanDomain)\\\(cleanUser)"
        case .userAtDomain:
            return cleanDomain.isEmpty ? cleanUser : "\(cleanUser)@\(cleanDomain)"
        case .usernameOnly:
            return cleanUser
        }
    }

    /// Sanitizes the Windows hostname for RFC 1179 LPD control files (no spaces, max 31 chars).
    public var sanitizedHostname: String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let filtered = windowsHostname.unicodeScalars.filter { allowed.contains($0) }
        let result = String(String.UnicodeScalarView(filtered))
        if result.isEmpty { return "WIN-PC" }
        return String(result.prefix(31))
    }
}

/// Manages reading and writing `PrintProfile` from shared system or user support directories.
public enum ProfileStore {
    public static let systemDirectory = URL(fileURLWithPath: "/Library/Application Support/EirPrint", isDirectory: true)
    public static let systemConfigURL = systemDirectory.appendingPathComponent("config.json")

    public static var userDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/EirPrint", isDirectory: true)
    }

    public static var userConfigURL: URL {
        userDirectory.appendingPathComponent("config.json")
    }

    /// Loads from system-wide config first (used by root CUPS backend), falling back to user config.
    public static func load() -> PrintProfile {
        let fm = FileManager.default
        for url in [systemConfigURL, userConfigURL] {
            if fm.fileExists(atPath: url.path),
               let data = try? Data(contentsOf: url),
               let profile = try? JSONDecoder().decode(PrintProfile.self, from: data) {
                return profile
            }
        }
        return PrintProfile()
    }

    /// Saves the profile to the user's Application Support directory and, if writable, the system directory.
    public static func save(_ profile: PrintProfile) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(profile)

        let fm = FileManager.default
        try fm.createDirectory(at: userDirectory, withIntermediateDirectories: true)
        try data.write(to: userConfigURL, options: .atomic)

        if fm.isWritableFile(atPath: systemDirectory.path) || fm.isWritableFile(atPath: systemConfigURL.path) {
            try? fm.createDirectory(at: systemDirectory, withIntermediateDirectories: true)
            try? data.write(to: systemConfigURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: systemConfigURL.path)
        }
    }
}
