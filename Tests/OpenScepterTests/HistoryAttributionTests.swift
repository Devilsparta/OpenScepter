import Foundation
import Testing
@testable import OpenScepterCore

@Suite("Local history attribution")
struct HistoryAttributionTests {
    @Test func legacyAndAttributedRecordsShareOneFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let legacy = """
        [{"id":"0477109B-9D96-4B27-B18F-EBF3A5CB9906","timestamp":"2025-12-31T00:00:00Z",
          "kind":"dictation","appName":"Notes","resultText":"旧记录"}]
        """
        try Data(legacy.utf8).write(to: root.appendingPathComponent("history.json"))
        let store = HistoryStore(baseDirectory: root)
        let old = try #require(store.records.first)
        #expect(old.resultText == "旧记录")
        #expect(old.llmRoute == nil && old.llmModel == nil)
        #expect(old.llmLatencyMs == nil && old.llmFailoverReason == nil)
        #expect(!old.hasLLMAttribution && old.llmAttributionDisplayText == nil)

        let record = HistoryRecord(timestamp: Date(timeIntervalSince1970: 1234), kind: .mouthpiece,
                                   appName: "Notes", sourceText: "原文", resultText: "改写",
                                   llmRoute: "backup", llmModel: "qwen4-max", llmLatencyMs: 234,
                                   llmFailoverReason: "timeout")
        store.append(record)
        try store.save()
        let reloaded = HistoryStore(baseDirectory: root)
        #expect(reloaded.records == [record, old])
        #expect(reloaded.records.first?.llmAttributionDisplayText == "备路接管 · qwen4-max · 234ms（主路超时）")
    }

    @Test func reloadingRejectsFreeFormAttribution() throws {
        let json = """
        {"id":"0477109B-9D96-4B27-B18F-EBF3A5CB9906","timestamp":123,"kind":"dictation",
         "appName":"Test","resultText":"保留","llmRoute":"PRIVATE_SPEECH_SENTINEL_XYZ",
         "llmModel":"Authorization: Bearer sk-secret-do-not-log-99999","llmFailoverReason":"http_502 RAW_BODY_SECRET_ABC"}
        """
        let record = try JSONDecoder().decode(HistoryRecord.self, from: Data(json.utf8))
        #expect(record.resultText == "保留" && record.llmAttributionDisplayText == nil)
        #expect(record.llmRoute == nil && record.llmModel == nil && record.llmFailoverReason == "unknown_error")
    }

    @Test func labelsOmitAbsentPiecesAndPreserveFallbackAttribution() {
        func label(_ route: String, model: String? = nil, ms: Int? = nil, reason: String? = nil) -> String? {
            let record = HistoryRecord(kind: .dictation, appName: "Test", resultText: "原话",
                                       llmRoute: route, llmModel: model, llmLatencyMs: ms, llmFailoverReason: reason)
            #expect(record.hasLLMAttribution && record.sourceText == nil)
            return record.llmAttributionDisplayText
        }
        #expect(label("primary", model: "deepseek-flash", ms: 100) == "主路 · deepseek-flash · 100ms")
        #expect(label("primary", model: " ") == "主路")
        #expect(label("primary", ms: 0) == "主路 · 0ms")
        #expect(label("backup", model: "qwen4-max", reason: "http_429") == "备路接管 · qwen4-max（主路限流 429）")
        #expect(label("backup", ms: 32, reason: "circuit_open") == "备路接管 · 32ms（主路熔断）")
        #expect(label("backup", reason: "primary_unconfigured") == "备路接管（主路未配置）")
        #expect(label("backup", reason: "network_error") == "备路接管（主路断网）")
        #expect(label("backup", reason: "http_502") == "备路接管（主路 HTTP 502）")
        #expect(label("backup", reason: "empty_response") == "备路接管（主路空响应）")
        #expect(label("fallback_raw", ms: 12000, reason: "timeout") == "原声兜底（主路超时）")
        #expect(label("fallback_raw") == "原声兜底")
        #expect(label("fallback_raw", reason: "http_502 SECRET") == "原声兜底")
    }
}

@Suite("History pagination and search")
struct HistoryPaginationTests {
    @Test(arguments: [0, 1, 39, 40, 41])
    func firstPageBoundaries(total: Int) {
        var pagination = HistoryPagination()
        let items = Array(0..<total)
        let count = min(total, 40)
        #expect(pagination.pageSize == 40)
        #expect(pagination.visibleLimit == 40)
        #expect(pagination.visibleCount(total: total) == count)
        #expect(pagination.visibleSlice(of: items) == items.prefix(count))
        #expect(pagination.remainingCount(total: total) == total - count)
        #expect(pagination.hasMore(total: total) == (total > 40))
        pagination.loadMore(total: total)
        #expect(pagination.visibleLimit == max(40, total))
        #expect(pagination.visibleCount(total: total) == total)
        #expect(pagination.remainingCount(total: total) == 0)
        #expect(!pagination.hasMore(total: total))
    }

    @Test func fullHistoryLoadsInOrderAndStopsAtLastPartialPage() {
        var pagination = HistoryPagination()
        let items = Array(0..<500)
        for expected in Array(stride(from: 40, through: 480, by: 40)) + [500] {
            #expect(pagination.visibleLimit == expected)
            #expect(pagination.visibleCount(total: items.count) == expected)
            #expect(pagination.visibleSlice(of: items) == items.prefix(expected))
            #expect(pagination.remainingCount(total: items.count) == 500 - expected)
            #expect(pagination.hasMore(total: items.count) == (expected < 500))
            pagination.loadMore(total: items.count)
        }
        #expect(pagination.visibleLimit == 500)
        pagination.reset()
        #expect(pagination == HistoryPagination())
        #expect(pagination.visibleLimit == 40)
    }

    @Test(arguments: [0, -1, Int.min])
    func invalidSizesAndTotalsAreSafe(pageSize: Int) {
        var pagination = HistoryPagination(pageSize: pageSize)
        #expect(pagination.pageSize == 1)
        #expect(pagination.visibleLimit == 1)
        #expect(pagination.visibleCount(total: -1) == 0)
        #expect(pagination.remainingCount(total: Int.min) == 0)
        #expect(!pagination.hasMore(total: -1))
        pagination.loadMore(total: 2)
        #expect(pagination.visibleLimit == 2)
        pagination.reset()
        #expect(pagination.visibleLimit == 1)
    }

    @Test func searchCoversEveryFieldBeforePagination() {
        var records = (0..<499).map { HistoryRecord(kind: .dictation, appName: "Notes", resultText: "\($0)") }
        let last = HistoryRecord(kind: .mouthpiece, appName: "Mail", sourceText: "原文",
                                 voiceInstruction: "更简短", resultText: "Hello", appliedSkillName: "Polish")
        records.append(last)
        for query in [" MAIL\n", "原文", "简短", "heLLo", "polish"] {
            let matches = HistoryRecord.filtered(records, kind: nil, query: query)
            #expect(Array(HistoryPagination().visibleSlice(of: matches)) == [last])
        }
        #expect(HistoryRecord.filtered(records, kind: .dictation, query: "Hello").isEmpty)
        #expect(HistoryRecord.filtered(records, kind: .mouthpiece, query: "  ") == [last])
        #expect(HistoryRecord.filtered(records, kind: nil, query: "") == records)
    }
}
