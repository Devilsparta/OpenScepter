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
    public let llmRoute: String?
    public let llmModel: String?
    public let llmLatencyMs: Int?
    public let llmFailoverReason: String?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        kind: HistoryRecordKind,
        appName: String,
        sourceText: String? = nil,
        voiceInstruction: String? = nil,
        resultText: String,
        appliedSkillName: String? = nil,
        llmRoute: String? = nil,
        llmModel: String? = nil,
        llmLatencyMs: Int? = nil,
        llmFailoverReason: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.appName = appName
        self.sourceText = sourceText
        self.voiceInstruction = voiceInstruction
        self.resultText = resultText
        self.appliedSkillName = appliedSkillName
        self.llmRoute = llmRoute.flatMap(LLMRouteKind.init(rawValue:))?.rawValue
        self.llmModel = llmModel.flatMap(DualCloudLLMRouter.sanitizedModel)
        self.llmLatencyMs = llmLatencyMs
        self.llmFailoverReason = llmFailoverReason.map(DualCloudLLMRouter.validatedReason)
    }

    // Apply the same attribution checks when loading older or manually edited local files.
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            id: values.decode(UUID.self, forKey: .id),
            timestamp: values.decode(Date.self, forKey: .timestamp),
            kind: values.decode(HistoryRecordKind.self, forKey: .kind),
            appName: values.decode(String.self, forKey: .appName),
            sourceText: values.decodeIfPresent(String.self, forKey: .sourceText),
            voiceInstruction: values.decodeIfPresent(String.self, forKey: .voiceInstruction),
            resultText: values.decode(String.self, forKey: .resultText),
            appliedSkillName: values.decodeIfPresent(String.self, forKey: .appliedSkillName),
            llmRoute: values.decodeIfPresent(String.self, forKey: .llmRoute),
            llmModel: values.decodeIfPresent(String.self, forKey: .llmModel),
            llmLatencyMs: values.decodeIfPresent(Int.self, forKey: .llmLatencyMs),
            llmFailoverReason: values.decodeIfPresent(String.self, forKey: .llmFailoverReason)
        )
    }

    public init(kind: HistoryRecordKind, appName: String, sourceText: String? = nil,
                voiceInstruction: String? = nil, resultText: String, appliedSkillName: String? = nil,
                execution: LLMExecutionMetadata?) {
        self.init(kind: kind, appName: appName, sourceText: sourceText, voiceInstruction: voiceInstruction,
                  resultText: resultText, appliedSkillName: appliedSkillName, llmRoute: execution?.route.rawValue,
                  llmModel: execution?.route == .fallbackRaw ? nil : execution?.model,
                  llmLatencyMs: execution?.latencyMs, llmFailoverReason: execution?.failoverReason)
    }

    public var hasLLMAttribution: Bool { routeKind != nil }

    private var routeKind: LLMRouteKind? { llmRoute.flatMap(LLMRouteKind.init(rawValue:)) }

    public var llmAttributionDisplayText: String? {
        guard let routeKind else { return nil }
        var pieces = [String]()
        switch routeKind {
        case .primary: pieces.append("主路")
        case .backup: pieces.append("备路接管")
        case .fallbackRaw: pieces.append("原声兜底")
        }
        if routeKind != .fallbackRaw {
            if let model = llmModel, !model.isEmpty { pieces.append(model) }
            if let ms = llmLatencyMs, ms >= 0 { pieces.append("\(ms)ms") }
        }
        var label = pieces.joined(separator: " · ")
        if routeKind != .primary, let reason = humanReason { label += "（\(reason)）" }
        return label
    }

    private var humanReason: String? {
        guard let llmFailoverReason else { return nil }
        switch DualCloudLLMRouter.validatedReason(llmFailoverReason) {
        case "timeout": return "主路超时"
        case "circuit_open": return "主路熔断"
        case "network_error": return "主路断网"
        case "empty_response": return "主路空响应"
        case "primary_unconfigured": return "主路未配置"
        case "missing_api_key": return "未配置密钥"
        case "invalid_base_url": return "接口地址无效"
        case "http_429": return "主路限流 429"
        case let code where code.hasPrefix("http_"): return "主路 HTTP \(code.dropFirst(5))"
        default: return nil
        }
    }

    public var characterCount: Int {
        resultText.count
    }

    public static func filtered(_ records: [HistoryRecord], kind: HistoryRecordKind?, query: String) -> [HistoryRecord] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard kind != nil || !term.isEmpty else { return records }
        return records.filter { record in
            if let kind, record.kind != kind { return false }
            return term.isEmpty
                || record.resultText.lowercased().contains(term)
                || record.sourceText?.lowercased().contains(term) == true
                || record.voiceInstruction?.lowercased().contains(term) == true
                || record.appliedSkillName?.lowercased().contains(term) == true
                || record.appName.lowercased().contains(term)
        }
    }
}

public struct HistoryPagination: Equatable, Sendable {
    public static let defaultPageSize = 40
    public let pageSize: Int
    public private(set) var visibleLimit: Int

    public init(pageSize: Int = Self.defaultPageSize) {
        self.pageSize = max(1, pageSize)
        visibleLimit = self.pageSize
    }

    public func visibleCount(total: Int) -> Int {
        min(max(0, total), visibleLimit)
    }

    public func visibleSlice<T>(of items: [T]) -> ArraySlice<T> {
        items.prefix(visibleCount(total: items.count))
    }

    public func remainingCount(total: Int) -> Int {
        max(0, total - visibleCount(total: total))
    }

    public func hasMore(total: Int) -> Bool {
        remainingCount(total: total) > 0
    }

    public mutating func loadMore(total: Int) {
        let remaining = remainingCount(total: total)
        guard remaining > 0 else { return }
        visibleLimit += min(pageSize, remaining)
    }

    public mutating func reset() {
        visibleLimit = pageSize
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
