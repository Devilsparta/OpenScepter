import Cocoa
import OpenScepterCore
import UniformTypeIdentifiers

extension AppCoordinator {
    func exportProfileWithPanel() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "OpenScepter-Profile-\(VocabularyMemoryStore.dateKey()).json"
        panel.title = "导出配置"
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let protectedFiles = [configStore.configFileURL, configStore.credentialsFileURL,
                              historyStore.fileURL, vocabMemoryStore.fileURL]
        guard !protectedFiles.contains(where: {
            $0.resolvingSymlinksInPath().path.caseInsensitiveCompare(url.resolvingSymlinksInPath().path) == .orderedSame
        }) else {
            showProfileMessage("无法导出", "请选择其他文件，避免覆盖本机数据。", failed: true)
            return
        }

        do {
            let config = configStore.config
            let pending = vocabMemoryStore.pendingCandidates
            let data = try ProfileTransferService.exportData(
                config: config, candidates: pending, appVersion: String(AppVersionInfo.displayBadge.dropFirst())
            )
            try ProfileTransferService.checkForSavedKeys(in: data, credentials: configStore.credentials)
            try data.write(to: url, options: .atomic)
            showProfileMessage("已导出配置", """
            \(config.customVocabulary.count) 条热词、\(config.voiceSkills.count) 个场景技能、\(pending.count) 条待确认词条。
            已排除 API Key 与听写历史。
            """)
        } catch {
            showProfileMessage("导出失败", error.localizedDescription, failed: true)
        }
    }

    func importProfileWithPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.title = "导入配置"
        panel.prompt = "选择"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let package = try ProfileTransferService.decodePackage(from: Data(contentsOf: url))
            let alert = NSAlert()
            alert.messageText = "如何导入配置？"
            alert.informativeText = """
            智能合并会保留本机热词，去重后加入新词，并保留本机独有的场景技能。
            完整覆盖会用文件中的非密钥配置、热词和待确认词条替换本机内容。
            两种方式均保留本机 API Key 与听写历史。
            """
            alert.addButton(withTitle: "智能合并（推荐）")
            alert.addButton(withTitle: "完整覆盖").hasDestructiveAction = true
            alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
            let mode: ProfileImportMode
            switch alert.runModal() {
            case .alertFirstButtonReturn: mode = .merge
            case .alertSecondButtonReturn: mode = .replace
            default: return
            }

            guard confirmEndpointChanges(package.config) else { return }
            let summary = try ProfileTransferService.importProfile(
                package, mode: mode, into: configStore, memory: vocabMemoryStore
            )
            llmBreaker.configure(.init(config: configStore.config, credentials: configStore.credentials))
            applyConfiguration()
            let words = mode == .merge
                ? "新增 \(summary.addedVocabularyCount) 条热词（共 \(summary.totalVocabularyCount) 条）"
                : "共 \(summary.totalVocabularyCount) 条热词"
            showProfileMessage(mode == .merge ? "已智能合并" : "已完整覆盖", """
            \(words)、同步 \(summary.mergedSkillCount) 个场景技能、导入 \(summary.addedCandidateCount) 条待确认词条。
            API Key 与听写历史保持不变。
            """)
        } catch {
            showProfileMessage("导入失败", error.localizedDescription, failed: true)
        }
    }

    // Never silently redirect an existing credential to an endpoint supplied by a file.
    private func confirmEndpointChanges(_ incoming: PortableConfig) -> Bool {
        let current = configStore.config
        let keys = configStore.credentials
        var changes = [String]()
        func check(_ title: String, _ old: String, _ new: String, hasKey: Bool) {
            if hasKey && old != new { changes.append("\(title) → \(new)") }
        }
        check("主云端", current.llmBaseURL, incoming.llmBaseURL, hasKey: !keys.llmAPIKey.isEmpty)
        check("备用云端", current.backupLLMBaseURL, incoming.backupLLMBaseURL, hasKey: !keys.backupLLMAPIKey.isEmpty)
        check("百炼语音", current.dashscopeEndpoint, incoming.dashscopeEndpoint, hasKey: !keys.dashscopeAPIKey.isEmpty)
        check("火山语音", current.volcengineEndpoint, incoming.volcengineEndpoint,
              hasKey: !keys.volcengineAppKey.isEmpty || !keys.volcengineAccessKey.isEmpty)
        guard !changes.isEmpty else { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "允许新地址使用本机密钥？"
        alert.informativeText = "导入后，以下服务将向新地址发送已保存的密钥。请确认地址可信。\n\n" + changes.joined(separator: "\n")
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "信任并导入")
        return alert.runModal() == .alertSecondButtonReturn
    }

    private func showProfileMessage(_ title: String, _ detail: String, failed: Bool = false) {
        let alert = NSAlert()
        alert.alertStyle = failed ? .warning : .informational
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "好")
        alert.runModal()
    }
}
