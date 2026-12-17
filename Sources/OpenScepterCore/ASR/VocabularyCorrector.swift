import Foundation

/// Hotword manager, official WhisPrompt personal vocabulary importer, and real-time
/// homophone / casing / rule-based post-recognition corrector for streaming & final ASR text.
public enum VocabularyCorrector {
    public struct ReplacementRule: Equatable, Sendable {
        public let source: String
        public let target: String
        public let isASCIIBoundaryMatch: Bool

        public init(source: String, target: String, isASCIIBoundaryMatch: Bool) {
            self.source = source
            self.target = target
            self.isASCIIBoundaryMatch = isASCIIBoundaryMatch
        }
    }

    /// Built-in high-frequency desktop / AI coding context homophone & variant corrections.
    public static let builtInHomophoneReplacements: [(source: String, target: String)] = [
        ("远端的绘画", "远端的会话"),
        ("大模型绘画", "大模型会话"),
        ("绘画切换", "会话切换"),
        ("绘画选择", "会话选择"),
        ("远端绘画", "远端会话"),
        ("切绘画", "切会话"),
        ("实时跳资", "实时跳字"),
        ("实时条字", "实时跳字"),
        ("没有条字", "没有跳字"),
        ("anti-gravity", "Antigravity"),
        ("anti gravity", "Antigravity"),
        ("play-writer", "Playwriter"),
        ("play writer", "Playwriter"),
        ("open-scepter", "OpenScepter"),
        ("open scepter", "OpenScepter"),
        ("whis-prompt", "WhisPrompt"),
        ("whis prompt", "WhisPrompt"),
        ("deep-seek", "DeepSeek"),
        ("deep seek", "DeepSeek"),
        ("claude code", "Claude Code"),
        ("git hub", "GitHub")
    ]

    public static var defaultWhisPromptSupportDirectory: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("ai.whisprompt.desktop", isDirectory: true)
    }

    // MARK: - Rule & Hotword Parsing

    /// Parses a single vocabulary entry. Supports `"误识词=>目标词"` or `"误识词->目标词"`
    /// replacement syntax; returns `nil` if the entry is a pure hotword term.
    public static func parseReplacementEntry(_ entry: String) -> (source: String, target: String)? {
        let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let delimiter: String
        if trimmed.contains("=>") {
            delimiter = "=>"
        } else if trimmed.contains("->") {
            delimiter = "->"
        } else {
            return nil
        }

        guard let range = trimmed.range(of: delimiter) else { return nil }
        let source = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let target = String(trimmed[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !source.isEmpty, !target.isEmpty, source != target else { return nil }
        return (source, target)
    }

    /// Extracts clean deduplicated hotword strings suitable for Volcengine `corpus.context`
    /// and Apple `SFSpeechAudioBufferRecognitionRequest.contextualStrings`.
    /// For `"误识词=>目标词"` entries, extracts `"目标词"`.
    public static func hotwords(from vocabulary: [String]) -> [String] {
        var result: [String] = []
        var seen = Set<String>()

        for raw in vocabulary {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let word = parseReplacementEntry(trimmed)?.target ?? trimmed
            guard !word.isEmpty else { continue }
            let key = word.lowercased()
            if seen.insert(key).inserted {
                result.append(word)
            }
        }
        return result
    }

    /// Merges `extra` vocabulary entries into `base`, preserving order and deduplicating
    /// case-insensitively (with exact rule comparison for `=>` / `->` rules).
    public static func mergeVocabulary(base: [String], extra: [String]) -> [String] {
        var merged: [String] = []
        var seen = Set<String>()

        for item in base + extra {
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                merged.append(trimmed)
            }
        }
        return merged
    }

    // MARK: - Official WhisPrompt Personal Vocabulary Read-Only Importer

    /// Recursively scans `~/Library/Application Support/ai.whisprompt.desktop/**/personal-voice-vocabulary.json`
    /// (read-only) and returns deduplicated approved (`active != false`) entries.
    public static func loadOfficialPersonalVocabulary(
        from rootDirectory: URL = defaultWhisPromptSupportDirectory,
        fileManager: FileManager = .default
    ) -> [String] {
        guard fileManager.fileExists(atPath: rootDirectory.path) else {
            return []
        }

        var candidateFiles: [URL] = []
        let directFile = rootDirectory.appendingPathComponent("personal-voice-vocabulary.json")
        if fileManager.isReadableFile(atPath: directFile.path) {
            candidateFiles.append(directFile)
        }

        if let enumerator = fileManager.enumerator(
            at: rootDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let fileURL as URL in enumerator {
                let relativeComponents = fileURL.pathComponents.count - rootDirectory.pathComponents.count
                if relativeComponents > 4 {
                    enumerator.skipDescendants()
                    continue
                }
                if fileURL.lastPathComponent == "personal-voice-vocabulary.json",
                   fileURL.standardizedFileURL != directFile.standardizedFileURL,
                   fileManager.isReadableFile(atPath: fileURL.path) {
                    candidateFiles.append(fileURL)
                }
            }
        }

        candidateFiles.sort { $0.path < $1.path }

        var imported: [String] = []
        for fileURL in candidateFiles {
            if let data = try? Data(contentsOf: fileURL) {
                imported = mergeVocabulary(base: imported, extra: parseOfficialPersonalVocabulary(data: data))
            }
        }
        return imported
    }

    /// Parses a `personal-voice-vocabulary.json` payload, extracting entries under `"approved"`
    /// whose `"active"` field is not `false`.
    public static func parseOfficialPersonalVocabulary(data: Data) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            return []
        }

        let rawItems: [Any]
        if let dict = json as? [String: Any], let approved = dict["approved"] as? [Any] {
            rawItems = approved
        } else if let arr = json as? [Any] {
            rawItems = arr
        } else {
            return []
        }

        var entries: [String] = []
        for item in rawItems {
            if let str = item as? String {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    entries.append(trimmed)
                }
                continue
            }

            guard let obj = item as? [String: Any] else { continue }
            if let active = obj["active"] as? Bool, active == false {
                continue
            }

            let targetKeys = ["term", "word", "target", "canonical", "text", "replacement", "value", "display"]
            let target = targetKeys
                .compactMap { (obj[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }

            guard let target else { continue }

            // Extract optional explicit misrecognition mappings if present in the entry
            let aliasSingleKeys = ["source", "from", "wrong", "misrecognized", "spoken", "pattern"]
            var explicitSources: [String] = aliasSingleKeys.compactMap {
                let val = (obj[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (val?.isEmpty == false) ? val : nil
            }
            for listKey in ["aliases", "variants", "wrongForms", "misrecognitions"] {
                if let list = obj[listKey] as? [String] {
                    explicitSources.append(contentsOf: list.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
                }
            }

            for src in explicitSources where src.lowercased() != target.lowercased() {
                entries.append("\(src)=>\(target)")
            }
            entries.append(target)
        }

        return mergeVocabulary(base: [], extra: entries)
    }

    // MARK: - Real-Time Correction Engine

    /// Applies custom `"误识词=>目标词"` / `"误识词->目标词"` rules, built-in desktop/AI homophone
    /// fixes, and Latin casing normalization in real time to streaming partial or final ASR text.
    public static func apply(
        to text: String,
        vocabulary: [String] = AppConfig.defaultBuiltInVocabulary
    ) -> String {
        guard !text.isEmpty else { return text }

        var customRules: [ReplacementRule] = []
        var pureLatinTerms: [String] = []

        for raw in vocabulary {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            if let pair = parseReplacementEntry(trimmed) {
                customRules.append(
                    ReplacementRule(
                        source: pair.source,
                        target: pair.target,
                        isASCIIBoundaryMatch: isPurelyASCIIWithLetters(pair.source)
                    )
                )
            } else if containsASCIILetter(trimmed) {
                pureLatinTerms.append(trimmed)
            }
        }

        // 1. Apply user explicit replacement rules first (longest source first).
        customRules.sort { $0.source.count > $1.source.count }
        var output = text
        for rule in customRules {
            output = replaceOccurrences(in: output, rule: rule)
        }

        // 2. Apply built-in homophone & spacing/hyphen variant rules (longest source first).
        let builtInRules = builtInHomophoneReplacements
            .map {
                ReplacementRule(
                    source: $0.source,
                    target: $0.target,
                    isASCIIBoundaryMatch: isPurelyASCIIWithLetters($0.source)
                )
            }
            .sorted { $0.source.count > $1.source.count }

        for rule in builtInRules {
            output = replaceOccurrences(in: output, rule: rule)
        }

        // 3. Apply case normalization for pure Latin/mixed-ASCII vocabulary terms (longest first).
        var seenTerms = Set<String>()
        let dedupedTerms = pureLatinTerms
            .filter { seenTerms.insert($0.lowercased()).inserted }
            .sorted { $0.count > $1.count }

        for term in dedupedTerms {
            let rule = ReplacementRule(
                source: term,
                target: term,
                isASCIIBoundaryMatch: isPurelyASCIIWithLetters(term)
            )
            output = replaceOccurrences(in: output, rule: rule)
        }

        return output
    }

    // MARK: - Replacement Mechanics

    private static func replaceOccurrences(in text: String, rule: ReplacementRule) -> String {
        guard !rule.source.isEmpty, text.count >= rule.source.count else { return text }

        if !rule.isASCIIBoundaryMatch {
            return text.replacingOccurrences(of: rule.source, with: rule.target, options: [.caseInsensitive])
        }

        // Case-insensitive search respecting ASCII alphanumeric word boundaries so that
        // e.g. "antigravity" matches inside "打开antigravity看看" and "use antigravity",
        // while "Agent" does NOT corrupt "agentic" or "subagent".
        var result = ""
        result.reserveCapacity(text.count)

        var searchStart = text.startIndex
        while searchStart < text.endIndex,
              let range = text.range(of: rule.source, options: [.caseInsensitive], range: searchStart..<text.endIndex) {
            let prevOK: Bool
            if range.lowerBound == text.startIndex {
                prevOK = true
            } else {
                let prevChar = text[text.index(before: range.lowerBound)]
                prevOK = !isASCIIAlphanumeric(prevChar)
            }

            let nextOK: Bool
            if range.upperBound == text.endIndex {
                nextOK = true
            } else {
                let nextChar = text[range.upperBound]
                nextOK = !isASCIIAlphanumeric(nextChar)
            }

            if prevOK && nextOK {
                result.append(contentsOf: text[searchStart..<range.lowerBound])
                result.append(rule.target)
                searchStart = range.upperBound
            } else {
                result.append(contentsOf: text[searchStart..<range.upperBound])
                searchStart = range.upperBound
            }
        }

        if searchStart < text.endIndex {
            result.append(contentsOf: text[searchStart..<text.endIndex])
        }
        return result
    }

    private static func containsASCIILetter(_ s: String) -> Bool {
        s.unicodeScalars.contains { ($0.value >= 65 && $0.value <= 90) || ($0.value >= 97 && $0.value <= 122) }
    }

    private static func isPurelyASCIIWithLetters(_ s: String) -> Bool {
        containsASCIILetter(s) && s.unicodeScalars.allSatisfy { $0.isASCII }
    }

    private static func isASCIIAlphanumeric(_ ch: Character) -> Bool {
        guard ch.unicodeScalars.count == 1, let scalar = ch.unicodeScalars.first else {
            return false
        }
        let v = scalar.value
        return (v >= 48 && v <= 57) || (v >= 65 && v <= 90) || (v >= 97 && v <= 122)
    }
}
