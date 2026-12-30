import Foundation

/// Persists mined mouthpiece vocabulary candidates & daily summary reports in
/// `~/Library/Application Support/OpenScepter/vocab-memory.json`.
public final class VocabularyMemoryStore: ObservableObject {
    private struct PersistedState: Codable {
        var candidates: [VocabularyCandidate]
        var latestReport: DailyVocabSummaryReport?
        var processedRecordIDs: [UUID]
        var lastAutoSummaryDateKey: String?
    }

    @Published public private(set) var candidates: [VocabularyCandidate] = []
    @Published public private(set) var latestReport: DailyVocabSummaryReport? = nil
    @Published public private(set) var isSummarizing: Bool = false
    @Published public private(set) var lastSummaryNotice: String? = nil

    public private(set) var processedRecordIDs: Set<UUID> = []
    public private(set) var lastAutoSummaryDateKey: String? = nil

    public let fileURL: URL
    private let fileManager: FileManager

    public init(
        baseDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) {
        self.fileManager = fileManager
        let dir: URL
        if let baseDirectory {
            dir = baseDirectory
        } else {
            let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            dir = appSupport.appendingPathComponent("OpenScepter", isDirectory: true)
        }
        self.fileURL = dir.appendingPathComponent("vocab-memory.json")
        load()
    }

    public var pendingCandidates: [VocabularyCandidate] {
        candidates
            .filter { $0.status == .pending }
            .sorted { lhs, rhs in
                if lhs.occurrenceCount != rhs.occurrenceCount {
                    return lhs.occurrenceCount > rhs.occurrenceCount
                }
                return lhs.lastSeenAt > rhs.lastSeenAt
            }
    }

    public var approvedCandidates: [VocabularyCandidate] {
        candidates.filter { $0.status == .approved }
    }

    public static func dateKey(for date: Date = Date(), calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        let y = comps.year ?? 1970
        let m = comps.month ?? 1
        let d = comps.day ?? 1
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    // MARK: - Persistence

    public func load() {
        guard let data = try? Data(contentsOf: fileURL) else {
            candidates = []
            latestReport = nil
            processedRecordIDs = []
            lastAutoSummaryDateKey = nil
            return
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        if let state = try? decoder.decode(PersistedState.self, from: data) {
            self.candidates = state.candidates
            self.latestReport = state.latestReport
            self.processedRecordIDs = Set(state.processedRecordIDs)
            self.lastAutoSummaryDateKey = state.lastAutoSummaryDateKey
        }
    }

    public func save() throws {
        try writeCandidates(candidates)
    }

    func replaceCandidates(_ updated: [VocabularyCandidate]) throws {
        try writeCandidates(updated)
        candidates = updated
    }

    private func writeCandidates(_ candidates: [VocabularyCandidate]) throws {
        let dir = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: dir.path) {
            try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let state = PersistedState(
            candidates: candidates,
            latestReport: latestReport,
            processedRecordIDs: Array(processedRecordIDs),
            lastAutoSummaryDateKey: lastAutoSummaryDateKey
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(state)
        try data.write(to: fileURL, options: [.atomic])
    }

    public func saveSilently() {
        try? save()
    }

    // MARK: - Local 0ms Ingestion & Deduplication

    /// Scans unprocessed `.mouthpiece` records using deterministic 0ms diff extraction
    /// and merges discovered candidates into the inbox without resurrecting dismissed/approved items.
    @discardableResult
    public func ingestRecords(_ records: [HistoryRecord], existingVocabulary: [String]) -> Int {
        var didChange = false
        var addedOrIncremented = 0

        for record in records where record.kind == .mouthpiece {
            guard !processedRecordIDs.contains(record.id) else { continue }
            processedRecordIDs.insert(record.id)
            didChange = true

            guard let extracted = VocabularyMemoryMiner.extractLocalCandidate(from: record) else {
                continue
            }

            if mergeCandidate(extracted, existingVocabulary: existingVocabulary) {
                addedOrIncremented += 1
            }
        }

        if didChange {
            saveSilently()
        }
        return addedOrIncremented
    }

    @discardableResult
    private func mergeCandidate(
        _ incoming: VocabularyCandidate,
        existingVocabulary: [String]
    ) -> Bool {
        if VocabularyMemoryMiner.isAlreadyCovered(candidate: incoming, in: existingVocabulary) {
            return false
        }

        if let idx = candidates.firstIndex(where: { $0.dedupKey == incoming.dedupKey }) {
            // Never resurrect dismissed or already approved candidates
            if candidates[idx].status != .pending {
                return false
            }
            candidates[idx].occurrenceCount += max(1, incoming.occurrenceCount)
            if incoming.lastSeenAt > candidates[idx].lastSeenAt {
                candidates[idx].lastSeenAt = incoming.lastSeenAt
            }
            if (candidates[idx].sampleInstruction ?? "").isEmpty, let instr = incoming.sampleInstruction {
                candidates[idx].sampleInstruction = instr
            }
            if (candidates[idx].appName ?? "").isEmpty, let app = incoming.appName {
                candidates[idx].appName = app
            }
            if incoming.alsoAddHotword {
                candidates[idx].alsoAddHotword = true
            }
            return true
        }

        candidates.insert(incoming, at: 0)
        return true
    }

    // MARK: - Candidate Review Actions

    public func approve(
        _ candidateID: UUID,
        hotwordOnly: Bool = false,
        into configStore: ConfigStore
    ) {
        guard let idx = candidates.firstIndex(where: { $0.id == candidateID }) else { return }
        let candidate = candidates[idx]
        let entries: [String]
        if hotwordOnly {
            let cleanTarget = candidate.target.trimmingCharacters(in: .whitespacesAndNewlines)
            entries = cleanTarget.isEmpty ? [] : [cleanTarget]
        } else {
            entries = candidate.vocabularyEntriesToInsert
        }

        if !entries.isEmpty {
            configStore.config.customVocabulary = VocabularyCorrector.mergeVocabulary(
                base: configStore.config.customVocabulary,
                extra: entries
            )
            configStore.saveSilently()
        }

        candidates[idx].status = .approved
        saveSilently()
    }

    public func approveAllPending(into configStore: ConfigStore) {
        let pendingIndices = candidates.indices.filter { candidates[$0].status == .pending }
        guard !pendingIndices.isEmpty else { return }

        var allEntries: [String] = []
        for idx in pendingIndices {
            allEntries.append(contentsOf: candidates[idx].vocabularyEntriesToInsert)
            candidates[idx].status = .approved
        }

        if !allEntries.isEmpty {
            configStore.config.customVocabulary = VocabularyCorrector.mergeVocabulary(
                base: configStore.config.customVocabulary,
                extra: allEntries
            )
            configStore.saveSilently()
        }
        saveSilently()
    }

    public func dismiss(_ candidateID: UUID) {
        guard let idx = candidates.firstIndex(where: { $0.id == candidateID }) else { return }
        candidates[idx].status = .dismissed
        saveSilently()
    }

    // MARK: - Daily / 7-Day Vocabulary Summarization

    @MainActor
    public func runSummary(
        records: [HistoryRecord],
        configStore: ConfigStore,
        scopeTitle: String = "今日",
        session: URLSession = .shared
    ) async {
        guard !isSummarizing else { return }
        isSummarizing = true
        lastSummaryNotice = nil
        defer { isSummarizing = false }

        let preferRecentWeek = scopeTitle.contains("7") || scopeTitle.contains("周")
        let selectedRecords = VocabularyMemoryMiner.selectRecordsForSummary(
            from: records,
            preferRecentWeek: preferRecentWeek,
            maxCount: 30
        )

        let existingVocab = configStore.config.customVocabulary
        _ = ingestRecords(selectedRecords, existingVocabulary: existingVocab)

        let todayKey = Self.dateKey()

        guard !selectedRecords.isEmpty else {
            latestReport = DailyVocabSummaryReport(
                dateKey: todayKey,
                generatedAt: Date(),
                analyzedCount: 0,
                summaryText: "\(scopeTitle)暂无可分析的智能嘴替改词记录，使用嘴替纠错后会自动沉淀高频词条。"
            )
            lastAutoSummaryDateKey = todayKey
            saveSilently()
            return
        }

        let apiKey = configStore.credentials.llmAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !apiKey.isEmpty {
            let cfg = configStore.config
            let llmConfig = MouthpieceConfiguration(
                baseURL: cfg.llmBaseURL,
                apiKey: apiKey,
                model: cfg.llmModel,
                disableThinking: cfg.llmDisableThinking,
                temperature: 0.1,
                prompts: cfg.prompts
            )

            do {
                let result = try await VocabularyMemoryMiner.summarizeWithLLM(
                    records: selectedRecords,
                    existingVocabulary: existingVocab,
                    configuration: llmConfig,
                    session: session
                )
                for item in result.candidates {
                    _ = mergeCandidate(item, existingVocabulary: existingVocab)
                }
                latestReport = DailyVocabSummaryReport(
                    dateKey: todayKey,
                    generatedAt: Date(),
                    analyzedCount: selectedRecords.count,
                    summaryText: result.summaryText
                )
                lastAutoSummaryDateKey = todayKey
                saveSilently()
                return
            } catch {
                lastSummaryNotice = "AI 总结暂不可用，已切换为本地词级统计（\(error.localizedDescription)）"
            }
        }

        // Offline / no-API-key fallback: build a crisp local summary report without error or blocking
        let pending = pendingCandidates
        let summaryText: String
        if pending.isEmpty {
            summaryText = "已完成\(scopeTitle) \(selectedRecords.count) 条嘴替记录的本地扫描，暂未发现新的待确认高频改词。"
        } else {
            let samples = pending.prefix(3).map { cand -> String in
                if let src = cand.source, !src.isEmpty {
                    return "「\(src) → \(cand.target)」"
                }
                return "「\(cand.target)」"
            }.joined(separator: "、")
            summaryText = "已本地扫描\(scopeTitle) \(selectedRecords.count) 条嘴替记录，提炼出 \(pending.count) 条待确认词条（如 \(samples)）。"
        }

        latestReport = DailyVocabSummaryReport(
            dateKey: todayKey,
            generatedAt: Date(),
            analyzedCount: selectedRecords.count,
            summaryText: summaryText
        )
        lastAutoSummaryDateKey = todayKey
        saveSilently()
    }
}
