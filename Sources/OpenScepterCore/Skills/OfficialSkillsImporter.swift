import Foundation

public struct OfficialSkillsImportResult: Equatable, Sendable {
    public let skills: [VoiceSkill]
    public let globalRule: String?
    public let globalEnabled: Bool?
    public let importedCount: Int

    public init(
        skills: [VoiceSkill],
        globalRule: String?,
        globalEnabled: Bool?,
        importedCount: Int
    ) {
        self.skills = skills
        self.globalRule = globalRule
        self.globalEnabled = globalEnabled
        self.importedCount = importedCount
    }
}

/// Read-only lossless importer for official WhisPrompt `skills.json`.
public enum OfficialSkillsImporter {
    public static func defaultSkillsFileURL(
        supportDirectory: URL = VocabularyCorrector.defaultWhisPromptSupportDirectory
    ) -> URL {
        supportDirectory.appendingPathComponent("skills.json")
    }

    public static func importSkills(
        from fileURL: URL = defaultSkillsFileURL(),
        mergingInto existingSkills: [VoiceSkill] = VoiceSkill.defaultPresets,
        existingGlobalRule: String = "",
        fileManager: FileManager = .default
    ) -> OfficialSkillsImportResult? {
        guard fileManager.isReadableFile(atPath: fileURL.path),
              let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        return importSkills(
            from: data,
            mergingInto: existingSkills,
            existingGlobalRule: existingGlobalRule
        )
    }

    public static func importSkills(
        from data: Data,
        mergingInto existingSkills: [VoiceSkill] = VoiceSkill.defaultPresets,
        existingGlobalRule: String = ""
    ) -> OfficialSkillsImportResult? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let document = (root["document"] as? [String: Any]) ?? root
        guard let rawSkills = document["skills"] as? [[String: Any]] else {
            return nil
        }

        let globalObj = document["global"] as? [String: Any]
        let officialGlobalEnabled = globalObj?["enabled"] as? Bool
        let officialGlobalRule = (globalObj?["rule"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let importedGlobalRule: String?
        if existingGlobalRule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let rule = officialGlobalRule, !rule.isEmpty {
            importedGlobalRule = rule
        } else {
            importedGlobalRule = nil
        }

        var mergedSkills = existingSkills.isEmpty ? VoiceSkill.defaultPresets : existingSkills
        var importedCount = 0

        for raw in rawSkills {
            let rawID = (raw["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let rawPreset = (raw["preset"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawName = (raw["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawTone = (raw["tone"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let rawIcon = (raw["icon"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let enabled = (raw["enabled"] as? Bool) ?? false

            let rawApps = (raw["apps"] as? [[String: Any]]) ?? []
            let parsedApps: [SkillBoundApp] = rawApps.compactMap { appObj in
                let bundleID = ((appObj["bundleId"] as? String) ?? (appObj["bundleIdentifier"] as? String) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !bundleID.isEmpty else { return nil }
                let appName = (appObj["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let isOn = (appObj["on"] as? Bool) ?? (appObj["isEnabled"] as? Bool) ?? true
                return SkillBoundApp(
                    bundleIdentifier: bundleID,
                    name: (appName?.isEmpty == false) ? appName! : defaultAppDisplayName(for: bundleID),
                    isEnabled: isOn
                )
            }

            let matchedIndex = mergedSkills.firstIndex { skill in
                if let preset = rawPreset, !preset.isEmpty,
                   let skillPreset = skill.presetID,
                   skillPreset.caseInsensitiveCompare(preset) == .orderedSame {
                    return true
                }
                if !rawID.isEmpty && skill.id.caseInsensitiveCompare(rawID) == .orderedSame {
                    return true
                }
                if !rawID.isEmpty,
                   let skillPreset = skill.presetID,
                   skillPreset.caseInsensitiveCompare(rawID) == .orderedSame {
                    return true
                }
                return false
            }

            if let idx = matchedIndex {
                var updated = mergedSkills[idx]
                updated.isEnabled = enabled
                updated.boundApps = mergeBoundApps(existing: updated.boundApps, incoming: parsedApps)

                if let customName = rawName, !customName.isEmpty {
                    updated.name = customName
                }

                if let customTone = rawTone, !customTone.isEmpty {
                    updated.systemPrompt = customTone
                    updated.importedFromOfficial = true
                } else if !parsedApps.isEmpty || enabled {
                    updated.importedFromOfficial = true
                }

                mergedSkills[idx] = updated
                importedCount += 1
            } else {
                // User-created custom skill in official WhisPrompt
                let skillID = rawID.isEmpty ? UUID().uuidString : rawID
                let skillName = (rawName?.isEmpty == false) ? rawName! : "原版自定义技能"
                let prompt = (rawTone?.isEmpty == false) ? rawTone! : "请将用户的语音转写原话整理为自然流畅、清晰得体的纯文本。"
                let customSkill = VoiceSkill(
                    id: skillID,
                    presetID: nil,
                    name: skillName,
                    subtitle: "从原版 WhisPrompt 导入的自定义技能",
                    iconName: mapOfficialIconToSFSymbol(rawIcon),
                    systemPrompt: prompt,
                    isEnabled: enabled,
                    boundApps: parsedApps,
                    bypassShortUtterances: true,
                    minCharacterCountForRewrite: 10,
                    importedFromOfficial: true
                )
                mergedSkills.append(customSkill)
                importedCount += 1
            }
        }

        return OfficialSkillsImportResult(
            skills: mergedSkills,
            globalRule: importedGlobalRule,
            globalEnabled: officialGlobalEnabled,
            importedCount: importedCount
        )
    }

    private static func mergeBoundApps(
        existing: [SkillBoundApp],
        incoming: [SkillBoundApp]
    ) -> [SkillBoundApp] {
        var result = existing
        for app in incoming {
            if let idx = result.firstIndex(where: { $0.bundleIdentifier.caseInsensitiveCompare(app.bundleIdentifier) == .orderedSame }) {
                result[idx].isEnabled = app.isEnabled
                if !app.name.isEmpty {
                    result[idx].name = app.name
                }
            } else {
                result.append(app)
            }
        }
        return result
    }

    private static func mapOfficialIconToSFSymbol(_ icon: String?) -> String {
        switch icon?.lowercased() {
        case "msg", "chat", "message": return "bubble.left.and.bubble.right"
        case "lang", "translate", "globe": return "globe"
        case "spark", "sparkles", "prompt": return "sparkles"
        case "code", "terminal", "coding": return "terminal"
        case "case", "report", "work": return "briefcase"
        case "mail", "email", "envelope": return "envelope"
        case "memo", "note", "notes": return "note.text"
        default: return "wand.and.stars"
        }
    }

    private static func defaultAppDisplayName(for bundleID: String) -> String {
        switch bundleID.lowercased() {
        case "com.dichat.desktop": return "D-Chat"
        case "com.tencent.xinwechat": return "微信"
        case "com.electron.lark": return "飞书"
        case "com.google.antigravity": return "Antigravity"
        case "com.apple.mail": return "邮件"
        default:
            return bundleID.split(separator: ".").last.map(String.init) ?? bundleID
        }
    }
}
