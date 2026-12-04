import Foundation

/// Wraps print job data with Windows-compatible PJL headers when enabled.
public enum PJLWrapper {
    public enum DetectedFormat: Sendable {
        case pdf
        case postscript
        case pjl
        case unknown
    }

    public static func detectFormat(_ data: Data) -> DetectedFormat {
        if data.starts(with: Data("%PDF".utf8)) {
            return .pdf
        }
        if data.starts(with: Data("%!PS".utf8)) {
            return .postscript
        }
        if data.starts(with: Data("\u{1B}%-12345X".utf8)) {
            return .pjl
        }
        return .unknown
    }

    /// Wraps the payload in PJL headers specifying `USERNAME`, `HOSTNAME`, and `JOB NAME`.
    /// If the payload already starts with PJL (`\e%-12345X`), returns it unchanged.
    public static func wrapIfNeeded(
        data: Data,
        username: String,
        hostname: String,
        jobTitle: String,
        enabled: Bool
    ) -> Data {
        guard enabled else { return data }
        let format = detectFormat(data)
        if format == .pjl {
            return data
        }

        let safeTitle = jobTitle.replacingOccurrences(of: "\"", with: "'")
        let safeUser = username.replacingOccurrences(of: "\"", with: "'")
        let safeHost = hostname.replacingOccurrences(of: "\"", with: "'")

        let language: String
        switch format {
        case .pdf: language = "PDF"
        case .postscript: language = "POSTSCRIPT"
        case .pjl, .unknown: language = "AUTO"
        }

        let header = """
        \u{1B}%-12345X@PJL JOB NAME="\(safeTitle)"
        @PJL SET USERNAME="\(safeUser)"
        @PJL SET HOSTNAME="\(safeHost)"
        @PJL ENTER LANGUAGE=\(language)

        """
        let footer = "\n\u{1B}%-12345X@PJL EOJ\n\u{1B}%-12345X\n"

        var out = Data(header.utf8)
        out.append(data)
        out.append(Data(footer.utf8))
        return out
    }
}
