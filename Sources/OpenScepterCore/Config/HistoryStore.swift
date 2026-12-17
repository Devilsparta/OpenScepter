import Foundation

public enum HistoryRecordKind: String, Codable, Equatable, Sendable {
    case dictation
    case mouthpiece
}

public struct HistoryRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let kind: HistoryRecordKind
    public let appName: String
    public let sourceText: String?
    public let voiceInstruction: String?
    public let resultText: String
    public let appliedSkillName: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        kind: HistoryRecordKind,
        appName: String,
        sourceText: String? = nil,
        voiceInstruction: String? = nil,
        resultText: String,
        appliedSkillName: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.appName = appName
        self.sourceText = sourceText
        self.voiceInstruction = voiceInstruction
        self.resultText = resultText
        self.appliedSkillName = appliedSkillName
    }

    public var characterCount: Int {
        resultText.count
    }
}

/// Persists dictation & mouthpiece history records in `~/Library/Application Support/OpenScepter/history.json`
/// and computes live efficiency metrics for the Home dashboard.
public final class HistoryStore: ObservableObject {
    @Published public private(set) var records: [HistoryRecord] = []

    public let fileURL: URL
    private let maxRecords: Int
    private let fileManager: FileManager

    public init(
        baseDirectory: URL? = nil,
        maxRecords: Int = 500,
        fileManager: FileManager = .default
    ) {
        self.maxRecords = max(10, maxRecords)
        self.fileManager = fileManager

        let dir: URL
        if let baseDirectory {
            dir = baseDirectory
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            dir = appSupport.appendingPathComponent("OpenScepter", isDirectory: true)
        }
        self.fileURL = dir.appendingPathComponent("history.json")
        load()
    }

    public func load() {
        guard let data = try? Data(contentsOf: fileURL) else {
            records = []
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let decoded = try? decoder.decode([HistoryRecord].self, from: data) {
            records = decoded
        }
    }

    public func append(_ record: HistoryRecord) {
        records.insert(record, at: 0)
        if records.count > maxRecords {
            records = Array(records.prefix(maxRecords))
        }
        saveSilently()
    }

    public func delete(id: UUID) {
        records.removeAll { $0.id == id }
        saveSilently()
    }

    public func clearAll() {
        records.removeAll()
        saveSilently()
    }

    public func save() throws {
        let dir = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(records)
        try data.write(to: fileURL, options: [.atomic])
    }

    public func saveSilently() {
        try? save()
    }

    // MARK: - Dashboard Statistics

    public func todayDictationCharacters(now: Date = Date(), calendar: Calendar = .current) -> Int {
        records
            .filter { $0.kind == .dictation && calendar.isDate($0.timestamp, inSameDayAs: now) }
            .reduce(0) { $0 + $1.characterCount }
    }

    public func todayMouthpieceCount(now: Date = Date(), calendar: Calendar = .current) -> Int {
        records.filter { $0.kind == .mouthpiece && calendar.isDate($0.timestamp, inSameDayAs: now) }.count
    }

    public var totalMouthpieceCount: Int {
        records.filter { $0.kind == .mouthpiece }.count
    }

    /// Estimates cumulative saved minutes based on voice input speed (~180 chars/min vs typing ~45 chars/min)
    /// plus ~0.45 minutes saved per smart mouthpiece rewrite.
    public var totalSavedMinutes: Double {
        let dictationChars = records
            .filter { $0.kind == .dictation }
            .reduce(0) { $0 + $1.characterCount }
        let dictationSaved = Double(dictationChars) * (1.0 / 45.0 - 1.0 / 180.0)
        let mouthpieceSaved = Double(totalMouthpieceCount) * 0.45
        return dictationSaved + mouthpieceSaved
    }
}
