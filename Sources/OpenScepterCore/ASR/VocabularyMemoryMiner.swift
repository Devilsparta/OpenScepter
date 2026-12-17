import Foundation

public enum VocabularyCandidateKind: String, Codable, Equatable, Sendable {
    case replacement
    case hotword
}

public enum VocabularyCandidateStatus: String, Codable, Equatable, Sendable {
    case pending
    case approved
    case dismissed
}

public struct VocabularyCandidate: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var kind: VocabularyCandidateKind
    public var source: String?
    public var target: String
    public var alsoAddHotword: Bool
    public var reason: String
    public var sampleInstruction: String?
    public var appName: String?
    public var occurrenceCount: Int
    public var lastSeenAt: Date
    public var status: VocabularyCandidateStatus

    public init(
        id: UUID = UUID(),
        kind: VocabularyCandidateKind,
        source: String? = nil,
        target: String,
        alsoAddHotword: Bool = false,
        reason: String = "",
        sampleInstruction: String? = nil,
        appName: String? = nil,
        occurrenceCount: Int = 1,
        lastSeenAt: Date = Date(),
        status: VocabularyCandidateStatus = .pending
    ) {
        self.id = id
        self.kind = kind
        self.source = source
        self.target = target
        self.alsoAddHotword = alsoAddHotword
        self.reason = reason
        self.sampleInstruction = sampleInstruction
        self.appName = appName
        self.occurrenceCount = max(1, occurrenceCount)
        self.lastSeenAt = lastSeenAt
        self.status = status
    }

    /// Entries to append into `AppConfig.customVocabulary` when approved.
    public var vocabularyEntriesToInsert: [String] {
        let cleanTarget = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTarget.isEmpty else { return [] }

        switch kind {
        case .replacement:
            let cleanSource = source?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !cleanSource.isEmpty else {
                return [cleanTarget]
            }
            var entries = ["\(cleanSource)=>\(cleanTarget)"]
            if alsoAddHotword {
                entries.append(cleanTarget)
            }
            return entries
        case .hotword:
            return [cleanTarget]
        }
    }

    public var dedupKey: String {
        let src = source?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let tgt = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return "\(kind.rawValue)|\(src)|\(tgt)"
    }
}

public struct DailyVocabSummaryReport: Codable, Equatable, Sendable {
    public let dateKey: String
    public let generatedAt: Date
    public let analyzedCount: Int
    public let summaryText: String

    public init(
        dateKey: String,
        generatedAt: Date = Date(),
        analyzedCount: Int,
        summaryText: String
    ) {
        self.dateKey = dateKey
        self.generatedAt = generatedAt
        self.analyzedCount = analyzedCount
        self.summaryText = summaryText
    }
}

/// Deterministic 0ms word-level mouthpiece diff miner + optional DeepSeek daily vocabulary summarizer.
public enum VocabularyMemoryMiner {
    private static let maxAlignedSourceLength = 18
    private static let maxAlignedTargetLength = 22
    private static let maxLengthDelta = 18

    // MARK: - Local 0ms Deterministic Word-Level Diff Extractor

    /// Extracts a safe phrase/word-level vocabulary correction candidate from a `.mouthpiece` edit record.
    ///
    /// Safety guardrails:
    /// 1. Never emits a single Chinese character or single-letter ASCII replacement (auto-expands context to >= 2 chars).
    /// 2. Aligns edits inside ASCII words to complete ASCII word boundaries and absorbs an adjacent proper noun token
    ///    when the aligned source token is very short (`<= 3` chars, e.g. `"Melos CI" => "Melos CLI"`).
    /// 3. Filters out large full-sentence rewrites / translations.
    public static func extractLocalCandidate(from record: HistoryRecord) -> VocabularyCandidate? {
        guard record.kind == .mouthpiece,
              let rawSource = record.sourceText else {
            return nil
        }

        let sourceText = rawSource.trimmingCharacters(in: .whitespacesAndNewlines)
        let resultText = record.resultText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceText.isEmpty, !resultText.isEmpty, sourceText != resultText else {
            return nil
        }

        let srcChars = Array(sourceText)
        let dstChars = Array(resultText)
        guard abs(srcChars.count - dstChars.count) <= maxLengthDelta else {
            return nil
        }

        // 1. Longest common prefix & suffix
        var prefixLen = 0
        let minCount = min(srcChars.count, dstChars.count)
        while prefixLen < minCount && srcChars[prefixLen] == dstChars[prefixLen] {
            prefixLen += 1
        }

        var suffixLen = 0
        let maxSuffix = min(srcChars.count - prefixLen, dstChars.count - prefixLen)
        while suffixLen < maxSuffix
                && srcChars[srcChars.count - 1 - suffixLen] == dstChars[dstChars.count - 1 - suffixLen] {
            suffixLen += 1
        }

        var srcStart = prefixLen
        var srcEnd = srcChars.count - suffixLen
        var dstStart = prefixLen
        var dstEnd = dstChars.count - suffixLen

        let initialSourceSpan = String(srcChars[srcStart..<srcEnd])
        let initialTargetSpan = String(dstChars[dstStart..<dstEnd])
        guard !initialSourceSpan.isEmpty || !initialTargetSpan.isEmpty else {
            return nil
        }

        // Ignore punctuation/whitespace-only edits
        if isPunctuationOrWhitespaceOnly(initialSourceSpan) && isPunctuationOrWhitespaceOnly(initialTargetSpan) {
            return nil
        }

        var didExpandSingleCharContext = false

        // 2. Guardrail 2: ASCII word-boundary alignment & adjacent proper-noun phrase absorption
        let touchesASCIIWord = containsASCIIWordChar(initialSourceSpan)
            || containsASCIIWordChar(initialTargetSpan)
            || (srcStart > 0 && isASCIIWordChar(srcChars[srcStart - 1]) && (initialSourceSpan.isEmpty || initialTargetSpan.isEmpty))
            || (srcEnd < srcChars.count && isASCIIWordChar(srcChars[srcEnd]) && (initialSourceSpan.isEmpty || initialTargetSpan.isEmpty))

        if touchesASCIIWord {
            while srcStart > 0 && dstStart > 0 && isASCIIWordChar(srcChars[srcStart - 1]) {
                srcStart -= 1
                dstStart -= 1
            }
            while srcEnd < srcChars.count && dstEnd < dstChars.count && isASCIIWordChar(srcChars[srcEnd]) {
                srcEnd += 1
                dstEnd += 1
            }

            let alignedSource = String(srcChars[srcStart..<srcEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !alignedSource.isEmpty && alignedSource.count <= 3 && isPurelyASCII(alignedSource) {
                if let leftBound = leftAdjacentProperNounStart(in: srcChars, before: srcStart) {
                    let delta = srcStart - leftBound
                    if dstStart >= delta {
                        srcStart -= delta
                        dstStart -= delta
                    }
                } else if let rightBound = rightAdjacentProperNounEnd(in: srcChars, after: srcEnd) {
                    let delta = rightBound - srcEnd
                    if dstEnd + delta <= dstChars.count {
                        srcEnd += delta
                        dstEnd += delta
                    }
                }
            }
        }

        // 3. Guardrail 1: Never allow dangerous single-character CJK/non-ASCII replacements.
        // Auto-expand 1~2 adjacent non-punctuation, non-whitespace Han/CJK characters around the diff.
        var currentSource = String(srcChars[srcStart..<srcEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        var currentTarget = String(dstChars[dstStart..<dstEnd]).trimmingCharacters(in: .whitespacesAndNewlines)

        let needsContextExpansion = currentSource.count < 2
            && (containsHan(currentSource) || containsHan(currentTarget) || (!touchesASCIIWord && !currentTarget.isEmpty))

        if needsContextExpansion {
            var leftExpanded = 0
            while leftExpanded < 2 && srcStart > 0 && dstStart > 0 && isExpandableHanContextChar(srcChars[srcStart - 1]) {
                srcStart -= 1
                dstStart -= 1
                leftExpanded += 1
            }

            let rightLimit = (leftExpanded == 0) ? 2 : 1
            var rightExpanded = 0
            while rightExpanded < rightLimit && srcEnd < srcChars.count && dstEnd < dstChars.count && isExpandableHanContextChar(srcChars[srcEnd]) {
                srcEnd += 1
                dstEnd += 1
                rightExpanded += 1
            }

            if leftExpanded > 0 || rightExpanded > 0 {
                didExpandSingleCharContext = true
            }
            currentSource = String(srcChars[srcStart..<srcEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
            currentTarget = String(dstChars[dstStart..<dstEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        // 4. Filter out full-sentence rewrites and enforce strict safety bounds
        guard !currentSource.isEmpty,
              !currentTarget.isEmpty,
              currentSource != currentTarget,
              currentSource.count <= maxAlignedSourceLength,
              currentTarget.count <= maxAlignedTargetLength,
              isSafeReplacementPair(source: currentSource, target: currentTarget) else {
            return nil
        }

        let addHotword = shouldAlsoAddHotword(target: currentTarget)
        let reason: String
        if didExpandSingleCharContext {
            reason = "嘴替同音字短语纠错（已自动扩展上下文防误伤）"
        } else if addHotword {
            reason = "嘴替专有名词 / 术语纠错，建议同步加入豆包热词"
        } else {
            reason = "嘴替词级纠错：\(currentSource) → \(currentTarget)"
        }

        return VocabularyCandidate(
            kind: .replacement,
            source: currentSource,
            target: currentTarget,
            alsoAddHotword: addHotword,
            reason: reason,
            sampleInstruction: record.voiceInstruction,
            appName: record.appName,
            occurrenceCount: 1,
            lastSeenAt: record.timestamp,
            status: .pending
        )
    }

    // MARK: - Safety Guardrails

    /// Validates that a replacement rule is safe to apply automatically (never single-char CJK or single-letter ASCII).
    public static func isSafeReplacementPair(source: String, target: String) -> Bool {
        let src = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let tgt = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !src.isEmpty, !tgt.isEmpty, src.lowercased() != tgt.lowercased() else {
            return false
        }
        guard !isPunctuationOrWhitespaceOnly(src), !isPunctuationOrWhitespaceOnly(tgt) else {
            return false
        }
        // Strict minimum length >= 2 for both CJK and ASCII/Latin rules
        if containsHan(src) && src.count < 2 {
            return false
        }
        if isPurelyASCII(src) && src.count < 2 {
            return false
        }
        if src.count < 2 {
            return false
        }
        return src.count <= 24 && tgt.count <= 32
    }

    public static func isAlreadyCovered(
        candidate: VocabularyCandidate,
        in existingVocabulary: [String]
    ) -> Bool {
        let entries = candidate.vocabularyEntriesToInsert
        guard !entries.isEmpty else { return true }
        let existingSet = Set(
            existingVocabulary
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.isEmpty }
        )
        return entries.allSatisfy { existingSet.contains($0.lowercased()) }
    }

    // MARK: - DeepSeek Daily Summarizer

    /// Selects today's `.mouthpiece` records; if none today (or when `preferRecentWeek` is true),
    /// returns up to `maxCount` `.mouthpiece` records from the last 7 days.
    public static func selectRecordsForSummary(
        from records: [HistoryRecord],
        now: Date = Date(),
        calendar: Calendar = .current,
        preferRecentWeek: Bool = false,
        maxCount: Int = 30
    ) -> [HistoryRecord] {
        let mouthpieceRecords = records.filter { rec in
            guard rec.kind == .mouthpiece else { return false }
            let src = rec.sourceText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let dst = rec.resultText.trimmingCharacters(in: .whitespacesAndNewlines)
            return !dst.isEmpty && (!src.isEmpty || !(rec.voiceInstruction?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true))
        }

        if !preferRecentWeek {
            let todayRecords = mouthpieceRecords.filter { calendar.isDate($0.timestamp, inSameDayAs: now) }
            if !todayRecords.isEmpty {
                return Array(todayRecords.prefix(maxCount))
            }
        }

        let sevenDaysAgo = calendar.date(byAdding: .day, value: -7, to: now) ?? now.addingTimeInterval(-7 * 86_400)
        let recentWeek = mouthpieceRecords.filter { $0.timestamp >= sevenDaysAgo }
        return Array(recentWeek.prefix(maxCount))
    }

    /// Calls OpenAI-compatible Chat Completions (non-streaming, temperature 0.1) to summarize
    /// recurring vocabulary misrecognitions and propose high-signal replacement rules / hotwords.
    public static func summarizeWithLLM(
        records: [HistoryRecord],
        existingVocabulary: [String],
        configuration: MouthpieceConfiguration,
        session: URLSession = .shared
    ) async throws -> (summaryText: String, candidates: [VocabularyCandidate]) {
        let apiKey = configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !apiKey.isEmpty else {
            throw MouthpieceError.missingAPIKey
        }
        guard let endpointURL = MouthpieceRequestBuilder.normalizeChatCompletionsURL(configuration.baseURL) else {
            throw MouthpieceError.invalidBaseURL(configuration.baseURL)
        }

        let selected = Array(records.filter { $0.kind == .mouthpiece }.prefix(30))
        guard !selected.isEmpty else {
            return ("暂无可分析的智能嘴替改词记录。", [])
        }

        let systemPrompt = """
        你是 OpenScepter 语音词库记忆分析器。你将收到用户在智能嘴替中的改写记录列表（包含修改前原文 sourceText、口述指令 voiceInstruction、修改后结果 resultText 与应用名 appName），以及用户已有词库 existingVocabulary。
        你的任务：
        1. 识别其中的语音识别同音误识纠错（replacement）与高频专有名词/技术术语热词（hotword）。
        2. 严格安全护栏：
           - 严禁输出单个汉字或单个字母的 replacement（如 "毒"=>"读"），必须结合上下文输出长度 >= 2 的安全短语（如 "你有毒吗"=>"你有读吗"）或完整英文术语短语（如 "Melos CI"=>"Melos CLI"）；
           - 忽略整句润色、翻译、语气改写，只提炼真正的误识词纠错与专有名词；
           - 不要重复输出已在 existingVocabulary 中完全存在的词条。
        3. 严格仅输出 JSON（不要附加任何多余说明），格式如下：
        {"summaryText": "一句话总结改词规律", "candidates": [{"kind": "replacement", "source": "误识词", "target": "正确词", "alsoAddHotword": true, "reason": "简短原因"}]}
        其中 kind 只能为 "replacement" 或 "hotword"（hotword 时 source 为 null 或省略）。
        """

        let recordsPayload: [[String: String]] = selected.map { rec in
            [
                "appName": rec.appName,
                "sourceText": String((rec.sourceText ?? "").prefix(260)),
                "voiceInstruction": String((rec.voiceInstruction ?? "").prefix(160)),
                "resultText": String(rec.resultText.prefix(260))
            ]
        }

        let userObj: [String: Any] = [
            "existingVocabulary": Array(existingVocabulary.prefix(120)),
            "records": recordsPayload
        ]
        let userData = try JSONSerialization.data(withJSONObject: userObj, options: [.sortedKeys])
        let userContent = String(data: userData, encoding: .utf8) ?? "{}"

        let body = MouthpieceRequestBuilder.ChatCompletionBody(
            model: configuration.model,
            messages: [
                .init(role: "system", content: systemPrompt),
                .init(role: "user", content: userContent)
            ],
            stream: false,
            temperature: 0.1,
            thinking: configuration.disableThinking ? .init(type: "disabled") : nil,
            maxTokens: 1200
        )
        let jsonBody = try MouthpieceRequestBuilder.encodeRequestBody(body)

        var request = URLRequest(url: endpointURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 35
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = jsonBody

        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw MouthpieceError.emptyResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let errBody = String(data: data, encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: httpResponse.statusCode)
            throw MouthpieceError.httpError(statusCode: httpResponse.statusCode, message: String(errBody.prefix(300)))
        }

        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String else {
            throw MouthpieceError.emptyResponse
        }

        return parseLLMSummaryResponse(content, existingVocabulary: existingVocabulary)
    }

    /// Parses strict JSON (optionally wrapped in ```json ... ``` code fences) from LLM output
    /// and enforces all safety guardrails & deduplication against `existingVocabulary`.
    public static func parseLLMSummaryResponse(
        _ rawContent: String,
        existingVocabulary: [String],
        now: Date = Date()
    ) -> (summaryText: String, candidates: [VocabularyCandidate]) {
        let stripped = stripMarkdownCodeFences(rawContent)
        guard let jsonData = extractJSONObjectData(from: stripped),
              let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            let fallbackText = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
            return (fallbackText.isEmpty ? "已完成改词分析。" : String(fallbackText.prefix(160)), [])
        }

        let summaryText = (root["summaryText"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "已完成改词规律分析。"

        let rawCandidates = root["candidates"] as? [[String: Any]] ?? []
        var valid: [VocabularyCandidate] = []
        var seenKeys = Set<String>()

        for item in rawCandidates {
            let kindRaw = (item["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "hotword"
            let kind: VocabularyCandidateKind = (kindRaw == "replacement") ? .replacement : .hotword
            let target = (item["target"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let source = (item["source"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let alsoAddHotword = (item["alsoAddHotword"] as? Bool) ?? shouldAlsoAddHotword(target: target)
            let reason = (item["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

            guard !target.isEmpty else { continue }

            let candidate: VocabularyCandidate
            switch kind {
            case .replacement:
                guard let src = source, isSafeReplacementPair(source: src, target: target) else {
                    continue
                }
                candidate = VocabularyCandidate(
                    kind: .replacement,
                    source: src,
                    target: target,
                    alsoAddHotword: alsoAddHotword,
                    reason: reason.isEmpty ? "AI 每日总结推荐纠错规则" : reason,
                    occurrenceCount: 1,
                    lastSeenAt: now,
                    status: .pending
                )
            case .hotword:
                guard target.count >= 2, target.count <= 32, !isPunctuationOrWhitespaceOnly(target) else {
                    continue
                }
                candidate = VocabularyCandidate(
                    kind: .hotword,
                    source: nil,
                    target: target,
                    alsoAddHotword: true,
                    reason: reason.isEmpty ? "AI 每日总结推荐专有名词热词" : reason,
                    occurrenceCount: 1,
                    lastSeenAt: now,
                    status: .pending
                )
            }

            guard !isAlreadyCovered(candidate: candidate, in: existingVocabulary) else {
                continue
            }
            if seenKeys.insert(candidate.dedupKey).inserted {
                valid.append(candidate)
            }
        }

        return (summaryText.isEmpty ? "已完成改词规律分析。" : summaryText, valid)
    }

    // MARK: - Character & Token Helpers

    private static func isASCIIWordChar(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first else {
            return false
        }
        let v = scalar.value
        return (v >= 48 && v <= 57) // 0-9
            || (v >= 65 && v <= 90) // A-Z
            || (v >= 97 && v <= 122) // a-z
            || v == 95 // _
            || v == 45 // -
    }

    private static func containsASCIIWordChar(_ s: String) -> Bool {
        s.contains { isASCIIWordChar($0) }
    }

    private static func containsASCIILetter(_ s: String) -> Bool {
        s.unicodeScalars.contains { ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) }
    }

    private static func isPurelyASCII(_ s: String) -> Bool {
        !s.isEmpty && s.unicodeScalars.allSatisfy { $0.isASCII }
    }

    private static func isHanScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        return (v >= 0x4E00 && v <= 0x9FFF)
            || (v >= 0x3400 && v <= 0x4DBF)
            || (v >= 0xF900 && v <= 0xFAFF)
    }

    private static func containsHan(_ s: String) -> Bool {
        s.unicodeScalars.contains { isHanScalar($0) }
    }

    private static func isExpandableHanContextChar(_ ch: Character) -> Bool {
        guard let first = ch.unicodeScalars.first else { return false }
        if CharacterSet.whitespacesAndNewlines.contains(first) || CharacterSet.punctuationCharacters.contains(first) {
            return false
        }
        return isHanScalar(first)
    }

    private static func isPunctuationOrWhitespaceOnly(_ s: String) -> Bool {
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        return trimmed.unicodeScalars.allSatisfy {
            CharacterSet.punctuationCharacters.contains($0)
                || CharacterSet.symbols.contains($0)
                || CharacterSet.whitespacesAndNewlines.contains($0)
        }
    }

    /// Checks whether the token immediately preceding `index` (separated by a single space)
    /// is a capitalized / proper-noun English word such as `"Melos"`.
    private static func leftAdjacentProperNounStart(in chars: [Character], before index: Int) -> Int? {
        guard index >= 2, chars[index - 1] == " " else { return nil }
        var start = index - 1
        while start > 0 && isASCIIWordChar(chars[start - 1]) {
            start -= 1
        }
        let token = String(chars[start..<(index - 1)])
        guard isLikelyEnglishProperNoun(token) else { return nil }
        return start
    }

    /// Checks whether the token immediately following `index` (separated by a single space)
    /// is a capitalized / proper-noun English word.
    private static func rightAdjacentProperNounEnd(in chars: [Character], after index: Int) -> Int? {
        guard index + 2 <= chars.count, chars[index] == " " else { return nil }
        var end = index + 1
        while end < chars.count && isASCIIWordChar(chars[end]) {
            end += 1
        }
        let token = String(chars[(index + 1)..<end])
        guard isLikelyEnglishProperNoun(token) else { return nil }
        return end
    }

    private static func isLikelyEnglishProperNoun(_ token: String) -> Bool {
        guard token.count >= 2, token.count <= 20, containsASCIILetter(token) else { return false }
        // Starts with uppercase ASCII letter (e.g. "Melos", "Claude", "GitHub") or has camelCase uppercase (e.g. "macOS", "iOS")
        let hasUppercase = token.unicodeScalars.contains { $0.value >= 65 && $0.value <= 90 }
        guard hasUppercase else { return false }
        let commonStopWords: Set<String> = ["The", "This", "That", "With", "From", "Into", "Your", "Please"]
        return !commonStopWords.contains(token)
    }

    private static func shouldAlsoAddHotword(target: String) -> Bool {
        let trimmed = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, trimmed.count <= 24 else { return false }
        if containsASCIILetter(trimmed) {
            return true
        }
        // Avoid adding conversational Chinese clauses ending in particles/questions as ASR hotwords
        let sentenceParticles: Set<Character> = ["吗", "呢", "吧", "啊", "呀", "了", "的", "？", "。", "！", "，"]
        if let last = trimmed.last, sentenceParticles.contains(last) {
            return false
        }
        return false
    }

    private static func stripMarkdownCodeFences(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("```") {
            if let newlineIdx = s.firstIndex(of: "\n") {
                s = String(s[s.index(after: newlineIdx)...])
            } else {
                s = s.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
            }
            if let closeRange = s.range(of: "```", options: .backwards) {
                s = String(s[..<closeRange.lowerBound])
            }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractJSONObjectData(from text: String) -> Data? {
        if let direct = text.data(using: .utf8),
           (try? JSONSerialization.jsonObject(with: direct)) is [String: Any] {
            return direct
        }
        guard let firstBrace = text.firstIndex(of: "{"),
              let lastBrace = text.lastIndex(of: "}"),
              firstBrace <= lastBrace else {
            return nil
        }
        let sub = String(text[firstBrace...lastBrace])
        return sub.data(using: .utf8)
    }
}
