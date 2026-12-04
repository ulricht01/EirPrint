import Foundation

public struct PrintJobRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let jobId: String
    public let title: String
    public let spoofedUser: String
    public let spoofedHost: String
    public let protocolName: String
    public let server: String
    public let queue: String
    public let byteCount: Int
    public let success: Bool
    public let message: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        jobId: String,
        title: String,
        spoofedUser: String,
        spoofedHost: String,
        protocolName: String,
        server: String,
        queue: String,
        byteCount: Int,
        success: Bool,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.jobId = jobId
        self.title = title
        self.spoofedUser = spoofedUser
        self.spoofedHost = spoofedHost
        self.protocolName = protocolName
        self.server = server
        self.queue = queue
        self.byteCount = byteCount
        self.success = success
        self.message = message
    }
}

/// Persists job history as JSON-lines so both the root CUPS backend and user GUI can read/write logs.
public enum JobLogger {
    public static var logFileURL: URL {
        let fm = FileManager.default
        let systemDir = ProfileStore.systemDirectory
        if fm.isWritableFile(atPath: systemDir.path) || fm.fileExists(atPath: systemDir.appendingPathComponent("jobs.jsonl").path) {
            return systemDir.appendingPathComponent("jobs.jsonl")
        }
        return ProfileStore.userDirectory.appendingPathComponent("jobs.jsonl")
    }

    public static func append(_ record: PrintJobRecord) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let json = try? encoder.encode(record),
              var line = String(data: json, encoding: .utf8) else { return }
        line.append("\n")
        guard let lineData = line.data(using: .utf8) else { return }

        let url = logFileURL
        let fm = FileManager.default
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)

        if fm.fileExists(atPath: url.path) {
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: lineData)
            }
        } else {
            try? lineData.write(to: url, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o666], ofItemAtPath: url.path)
        }
    }

    public static func loadAll() -> [PrintJobRecord] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        var records: [PrintJobRecord] = []
        let candidateURLs = [
            ProfileStore.systemDirectory.appendingPathComponent("jobs.jsonl"),
            ProfileStore.userDirectory.appendingPathComponent("jobs.jsonl")
        ]

        var seenIds = Set<UUID>()
        for url in candidateURLs {
            guard let content = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in content.split(separator: "\n") {
                if let data = line.data(using: .utf8),
                   let record = try? decoder.decode(PrintJobRecord.self, from: data),
                   !seenIds.contains(record.id) {
                    seenIds.insert(record.id)
                    records.append(record)
                }
            }
        }
        return records.sorted { $0.timestamp > $1.timestamp }
    }

    public static func clear() {
        let fm = FileManager.default
        for url in [
            ProfileStore.systemDirectory.appendingPathComponent("jobs.jsonl"),
            ProfileStore.userDirectory.appendingPathComponent("jobs.jsonl")
        ] {
            if fm.fileExists(atPath: url.path) {
                if let handle = try? FileHandle(forWritingTo: url) {
                    try? handle.truncate(atOffset: 0)
                    try? handle.closeFile()
                }
            }
        }
    }
}
