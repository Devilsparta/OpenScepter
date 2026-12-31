import Cocoa
import OpenScepterCore
import SwiftUI

private enum HistoryFilterTab: String, CaseIterable, Identifiable {
    case all = "全部记录"
    case dictation = "语音输入"
    case mouthpiece = "智能嘴替"
    case vocabulary = "个人热词库"

    var id: String { rawValue }

    var recordKind: HistoryRecordKind? {
        switch self {
        case .all, .vocabulary: nil
        case .dictation: .dictation
        case .mouthpiece: .mouthpiece
        }
    }
}

struct HistoryAndVocabPageView: View {
    let coordinator: AppCoordinator
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var historyStore: HistoryStore
    @ObservedObject var vocabMemoryStore: VocabularyMemoryStore

    @State private var selectedTab: HistoryFilterTab = .all
    @State private var searchQuery: String = ""
    @State private var newWordInput: String = ""
    @State private var pagination = HistoryPagination()

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.configStore = coordinator.configStore
        self.historyStore = coordinator.historyStore
        self.vocabMemoryStore = coordinator.vocabMemoryStore
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeaderView(
                title: "历史与词库",
                subtitle: "回顾语音直输、场景技能与智能嘴替改写轨迹，沉淀每日改词记忆与个人热词库"
            )
            .padding(.horizontal, 28)
            .padding(.top, 28)

            // Segmented capsule tabs + search bar
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    ForEach(HistoryFilterTab.allCases) { tab in
                        let active = selectedTab == tab
                        let pendingCount = vocabMemoryStore.pendingCandidates.count
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                selectedTab = tab
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Text(tab.rawValue)
                                if tab == .vocabulary && pendingCount > 0 {
                                    Text(pendingCount > 99 ? "99+" : "\(pendingCount)")
                                        .font(.system(size: 10, weight: .bold, design: .rounded))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 5)
                                        .frame(minWidth: 16, minHeight: 16)
                                        .background(OSTheme.brandOrange, in: Capsule())
                                }
                            }
                            .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? OSTheme.inkPrimary : OSTheme.inkSecondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(active ? Color.white : Color.clear)
                            )
                            .shadow(color: active ? Color.black.opacity(0.06) : .clear, radius: 4, y: 1)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(OSTheme.windowBg, in: Capsule())

                Spacer()

                if selectedTab == .vocabulary {
                    ProfileTransferButtons(coordinator: coordinator)
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 12))
                            .foregroundStyle(OSTheme.inkMuted)
                        TextField("搜索历史记录…", text: $searchQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12.5))
                            .foregroundStyle(OSTheme.inkPrimary)
                        if !searchQuery.isEmpty {
                            Button {
                                searchQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(OSTheme.inkMuted)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .frame(width: 210)
                    .background(OSTheme.cardSubtleBg, in: Capsule())
                    .overlay(Capsule().strokeBorder(OSTheme.cardBorder, lineWidth: 1))
                }
            }
            .padding(.horizontal, 28)

            if selectedTab == .vocabulary {
                vocabularyContent
            } else {
                historyListContent
            }
        }
        .onChange(of: selectedTab) { pagination.reset() }
        .onChange(of: searchQuery) { pagination.reset() }
        .onChange(of: historyStore.records.isEmpty) { _, isEmpty in
            if isEmpty { pagination.reset() }
        }
        .onAppear {
            vocabMemoryStore.ingestRecords(
                historyStore.records,
                existingVocabulary: configStore.config.customVocabulary
            )
        }
    }

    // MARK: - History List

    private var filteredRecords: [HistoryRecord] {
        HistoryRecord.filtered(historyStore.records, kind: selectedTab.recordKind, query: searchQuery)
    }

    private var historyListContent: some View {
        let matches = filteredRecords
        let visible = pagination.visibleSlice(of: matches)
        let total = matches.count
        return ScrollView {
            LazyVStack(spacing: 12) {
                // Quick orange banner on All / Mouthpiece tabs when pending vocabulary candidates exist
                if (selectedTab == .all || selectedTab == .mouthpiece),
                   !vocabMemoryStore.pendingCandidates.isEmpty {
                    pendingVocabQuickBanner(count: vocabMemoryStore.pendingCandidates.count)
                }

                if matches.isEmpty {
                    PorcelainCard(background: OSTheme.cardSubtleBg, borderColor: OSTheme.cardBorder, padding: 36) {
                        VStack(spacing: 10) {
                            Image(systemName: "tray")
                                .font(.system(size: 28))
                                .foregroundStyle(OSTheme.inkMuted)
                            Text(searchQuery.isEmpty ? "暂无使用记录" : "没有找到匹配的历史记录")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(OSTheme.inkSecondary)
                            Text("按下硬件触发键完成一次语音输入或智能嘴替后，记录会自动出现在这里。")
                                .font(.system(size: 12))
                                .foregroundStyle(OSTheme.inkMuted)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    ForEach(visible) { record in
                        HistoryRecordRowView(record: record)
                    }

                    if pagination.hasMore(total: total) {
                        let remaining = pagination.remainingCount(total: total)
                        // Keep the one-point trigger and button in the same lazy row during fast scrolling.
                        VStack(spacing: 12) {
                            Color.clear
                                .frame(height: 1)
                                .onAppear { pagination.loadMore(total: total) }

                            Button("加载更多（剩余 \(remaining) 条）") {
                                pagination.loadMore(total: total)
                            }
                            .buttonStyle(CoralPillButtonStyle())
                        }
                        .id(visible.count)
                    }

                    HStack {
                        Spacer()
                        Button("清空全部历史") {
                            historyStore.clearAll()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5))
                        .foregroundStyle(OSTheme.inkMuted)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 28)
        }
    }

    private func pendingVocabQuickBanner(count: Int) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(OSTheme.brandOrange)

            Text("嘴替改词记忆已提炼出 \(count) 条待确认词条，确认入库后豆包 2.0 与实时纠错将立即生效")
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(OSTheme.brandOrangeDeep)
                .lineLimit(1)

            Spacer(minLength: 8)

            Button("前往个人热词库确认") {
                withAnimation(.easeInOut(duration: 0.16)) {
                    selectedTab = .vocabulary
                }
            }
            .buttonStyle(CoralPillButtonStyle())
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(OSTheme.brandOrangeSoftBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(OSTheme.coralButtonBorder, lineWidth: 1)
        )
    }
}

private struct HistoryRecordRowView: View {
    let record: HistoryRecord

    @State private var isHovered = false
    @State private var isCopied = false
    @State private var isExpanded = false
    @State private var copyResetTask: Task<Void, Never>?

    var body: some View {
        let hasSkillSource = (record.appliedSkillName != nil && !(record.sourceText?.isEmpty ?? true))
        let canExpand = (record.kind == .mouthpiece) || hasSkillSource || record.hasLLMAttribution

        return PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 16) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    // Kind badge (Orange for Dictation, Purple-Orange gradient for Mouthpiece)
                    if record.kind == .dictation {
                        Text("语音")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(OSTheme.brandOrange, in: Capsule())
                    } else {
                        Text("嘴替")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(OSTheme.mouthpieceGradient, in: Capsule())
                    }

                    if let skillName = record.appliedSkillName, !skillName.isEmpty {
                        Text("⚡ \(skillName)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(OSTheme.brandOrangeDeep)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(OSTheme.brandOrangeSoftBg, in: Capsule())
                            .overlay(Capsule().strokeBorder(OSTheme.coralButtonBorder, lineWidth: 0.8))
                    }

                    Text(record.appName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(OSTheme.inkSecondary)

                    Text("· \(historyTimeFormatter.string(from: record.timestamp))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(OSTheme.inkMuted)

                    Spacer()

                    if canExpand {
                        let expandLabel: String = {
                            if record.kind == .mouthpiece {
                                return isExpanded ? "收起过程" : "查看改写过程"
                            }
                            if record.sourceText?.isEmpty ?? true {
                                return isExpanded ? "收起详情" : "查看详情"
                            }
                            return isExpanded ? "收起原话" : "查看口述原话"
                        }()
                        Button(expandLabel) {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                isExpanded.toggle()
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(OSTheme.brandOrangeDeep)
                    }

                    if isHovered || isCopied {
                        Button {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(record.resultText, forType: .string)
                            copyResetTask?.cancel()
                            isCopied = true
                            copyResetTask = Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(1400))
                                guard !Task.isCancelled else { return }
                                isCopied = false
                                copyResetTask = nil
                            }
                        } label: {
                            Label(isCopied ? "已复制" : "复制", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(CoralPillButtonStyle(isSuccess: isCopied))
                    }
                }

                Text(record.resultText)
                    .font(.system(size: 13.5))
                    .foregroundStyle(OSTheme.inkPrimary)
                    .lineSpacing(3)
                    .textSelection(.enabled)

                if canExpand && isExpanded {
                    VStack(alignment: .leading, spacing: 8) {
                        if let badge = record.llmAttributionDisplayText {
                            attributionPill(badge, route: record.llmRoute)
                        }
                        if let src = record.sourceText, !src.isEmpty {
                            detailBlock(
                                title: record.kind == .mouthpiece ? "修改前原文" : "口述原话",
                                content: src
                            )
                        }
                        if record.kind == .mouthpiece, let instr = record.voiceInstruction, !instr.isEmpty {
                            detailBlock(title: "口述指令", content: instr)
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
        .onHover { isHovered = $0 }
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
            isCopied = false
            isHovered = false
        }
    }

    private func attributionPill(_ badge: String, route: String?) -> some View {
        let backup = route == LLMRouteKind.backup.rawValue
        let symbol = backup ? "arrow.triangle.swap" : (route == LLMRouteKind.fallbackRaw.rawValue ? "waveform" : "cpu")
        return Label(badge, systemImage: symbol)
            .font(.system(size: 10.5, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(backup ? OSTheme.brandOrangeDeep : OSTheme.inkSecondary)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(backup ? OSTheme.brandOrangeSoftBg : OSTheme.cardSubtleBg, in: Capsule())
            .overlay(Capsule().strokeBorder(backup ? OSTheme.coralButtonBorder : OSTheme.cardBorder, lineWidth: 0.8))
    }

    private func detailBlock(title: String, content: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(OSTheme.inkMuted)
            Text(content)
                .font(.system(size: 12))
                .foregroundStyle(OSTheme.inkSecondary)
                .textSelection(.enabled)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(OSTheme.cardSubtleBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Personal Vocabulary Pill Cloud & Daily Memory Summary

private extension HistoryAndVocabPageView {
    var vocabularyContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                vocabDailySummaryCard

                PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 20) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("添加专有名词与个人热词")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(OSTheme.inkPrimary)
                        Text("词库会自动同步注入豆包流式 2.0（热词）、macOS 原生识别及 DeepSeek 智能嘴替，并支持“误识词=>目标词”实时同音纠错。")
                            .font(.system(size: 12))
                            .foregroundStyle(OSTheme.inkSecondary)

                        HStack(spacing: 10) {
                            PorcelainTextField("输入热词或纠错规则（逗号分隔），如 Antigravity, 绘画切换=>会话切换", text: $newWordInput)
                                .onSubmit { addNewWords() }

                            Button("添加热词") {
                                addNewWords()
                            }
                            .buttonStyle(BrandOrangePillButtonStyle())
                            .disabled(newWordInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }

                        // Preset suggestions
                        HStack(spacing: 6) {
                            Text("快捷添加：")
                                .font(.system(size: 11.5))
                                .foregroundStyle(OSTheme.inkMuted)
                            ForEach(["Antigravity", "OpenScepter", "WhisPrompt", "DeepSeek", "SwiftPM"], id: \.self) { sample in
                                if !configStore.config.customVocabulary.contains(sample) {
                                    Button("+ \(sample)") {
                                        appendWord(sample)
                                    }
                                    .buttonStyle(.plain)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(OSTheme.brandOrangeDeep)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(OSTheme.brandOrangeSoftBg, in: Capsule())
                                }
                            }
                        }

                        Divider().overlay(OSTheme.cardBorder)

                        if configStore.config.customVocabulary.isEmpty {
                            Text("尚未添加个人热词")
                                .font(.system(size: 12.5))
                                .foregroundStyle(OSTheme.inkMuted)
                                .padding(.vertical, 8)
                        } else {
                            FlowPillWrap(items: configStore.config.customVocabulary) { word in
                                HStack(spacing: 6) {
                                    Text(word)
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(OSTheme.inkPrimary)
                                    Button {
                                        configStore.config.customVocabulary.removeAll { $0 == word }
                                        coordinator.saveConfiguration()
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.system(size: 12))
                                            .foregroundStyle(OSTheme.inkMuted)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .background(OSTheme.cardSubtleBg, in: Capsule())
                                .overlay(Capsule().strokeBorder(OSTheme.cardBorder, lineWidth: 1))
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.bottom, 28)
        }
    }

    private var vocabDailySummaryCard: some View {
        let pending = vocabMemoryStore.pendingCandidates

        return PorcelainCard(
            background: pending.isEmpty ? .white : OSTheme.warmHintBg,
            borderColor: pending.isEmpty ? OSTheme.cardBorder : OSTheme.coralButtonBorder,
            padding: 20
        ) {
            VStack(alignment: .leading, spacing: 14) {
                // Header row
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(OSTheme.mouthpieceGradient, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text("✨ 嘴替改词每日总结与待确认词条")
                                .font(.system(size: 14.5, weight: .semibold))
                                .foregroundStyle(OSTheme.inkPrimary)
                            if !pending.isEmpty {
                                Text("\(pending.count) 条待确认")
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(OSTheme.brandOrange, in: Capsule())
                            }
                        }
                        Text("自动从智能嘴替改词轨迹中提炼安全短语纠错与专有名词热词（内置防单字误伤与词边界护栏）")
                            .font(.system(size: 11.5))
                            .foregroundStyle(OSTheme.inkSecondary)
                    }

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        Text("自动每日总结")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(OSTheme.inkSecondary)
                        Toggle("", isOn: $configStore.config.autoDailyVocabSummaryEnabled)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .tint(OSTheme.brandOrange)
                            .onChange(of: configStore.config.autoDailyVocabSummaryEnabled) { _, _ in
                                coordinator.saveConfiguration()
                            }
                    }
                }

                // Latest summary report box
                HStack(alignment: .top, spacing: 10) {
                    if vocabMemoryStore.isSummarizing {
                        ProgressView()
                            .controlSize(.small)
                            .tint(OSTheme.brandOrange)
                    } else {
                        Image(systemName: "text.quote")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(OSTheme.brandOrange)
                            .padding(.top, 2)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        if vocabMemoryStore.isSummarizing {
                            Text("正在分析智能嘴替改词规律并提炼高质量词条…")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(OSTheme.inkPrimary)
                        } else if let report = vocabMemoryStore.latestReport {
                            Text(report.summaryText)
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(OSTheme.inkPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("分析 \(report.analyzedCount) 条记录 · 更新于 \(historyTimeFormatter.string(from: report.generatedAt))")
                                .font(.system(size: 11))
                                .foregroundStyle(OSTheme.inkMuted)
                        } else {
                            let mouthpieceCount = historyStore.records.filter { $0.kind == .mouthpiece }.count
                            Text("本地已即时扫描 \(mouthpieceCount) 条嘴替记录，当前待确认 \(pending.count) 条。点击下方按钮可立即触发深度总结。")
                                .font(.system(size: 12.5))
                                .foregroundStyle(OSTheme.inkSecondary)
                        }

                        if let notice = vocabMemoryStore.lastSummaryNotice {
                            Text(notice)
                                .font(.system(size: 11))
                                .foregroundStyle(OSTheme.brandOrangeDeep)
                        }
                    }

                    Spacer(minLength: 0)
                }
                .padding(12)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
                )

                // Action buttons row
                HStack(spacing: 10) {
                    Button {
                        Task {
                            await vocabMemoryStore.runSummary(
                                records: historyStore.records,
                                configStore: configStore,
                                scopeTitle: "今日"
                            )
                        }
                    } label: {
                        Text("✨ 总结今日改词")
                    }
                    .buttonStyle(BrandOrangePillButtonStyle())
                    .disabled(vocabMemoryStore.isSummarizing)

                    Button("扫描近 7 天") {
                        Task {
                            await vocabMemoryStore.runSummary(
                                records: historyStore.records,
                                configStore: configStore,
                                scopeTitle: "近 7 天"
                            )
                        }
                    }
                    .buttonStyle(CoralPillButtonStyle())
                    .disabled(vocabMemoryStore.isSummarizing)

                    Spacer()

                    if !pending.isEmpty {
                        Button("一键全部入库 (\(pending.count))") {
                            vocabMemoryStore.approveAllPending(into: configStore)
                            coordinator.applyConfiguration()
                        }
                        .buttonStyle(CoralPillButtonStyle(isSuccess: true))
                    }
                }

                // Pending candidates list
                if !pending.isEmpty {
                    Divider().overlay(OSTheme.cardBorder)

                    VStack(spacing: 8) {
                        ForEach(pending) { candidate in
                            candidateRow(candidate)
                        }
                    }
                }
            }
        }
    }

    private func candidateRow(_ candidate: VocabularyCandidate) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    if candidate.kind == .replacement, let src = candidate.source, !src.isEmpty {
                        Text(src)
                            .font(.system(size: 13, weight: .medium, design: .monospaced))
                            .foregroundStyle(OSTheme.inkSecondary)
                            .strikethrough(true, color: OSTheme.inkMuted)
                        Image(systemName: "arrow.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(OSTheme.brandOrange)
                        Text(candidate.target)
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(OSTheme.inkPrimary)
                    } else {
                        Text(candidate.target)
                            .font(.system(size: 13, weight: .bold, design: .monospaced))
                            .foregroundStyle(OSTheme.inkPrimary)
                    }

                    // Kind tags
                    if candidate.kind == .replacement {
                        tagPill("纠错规则", bg: OSTheme.brandOrangeSoftBg, fg: OSTheme.brandOrangeDeep)
                        if candidate.alsoAddHotword {
                            tagPill("+豆包热词", bg: OSTheme.statusGreenBg, fg: OSTheme.statusGreenText)
                        }
                    } else {
                        tagPill("+豆包热词", bg: OSTheme.statusGreenBg, fg: OSTheme.statusGreenText)
                    }

                    if candidate.occurrenceCount > 1 {
                        tagPill("×\(candidate.occurrenceCount)", bg: OSTheme.cardSubtleBg, fg: OSTheme.inkSecondary)
                    }
                }

                let subtitleText: String = {
                    var pieces: [String] = []
                    if !candidate.reason.isEmpty { pieces.append(candidate.reason) }
                    if let instr = candidate.sampleInstruction, !instr.isEmpty {
                        pieces.append("指令：「\(String(instr.prefix(36)))」")
                    }
                    if let app = candidate.appName, !app.isEmpty {
                        pieces.append(app)
                    }
                    return pieces.joined(separator: " · ")
                }()

                if !subtitleText.isEmpty {
                    Text(subtitleText)
                        .font(.system(size: 11.5))
                        .foregroundStyle(OSTheme.inkSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Button("入库") {
                    vocabMemoryStore.approve(candidate.id, hotwordOnly: false, into: configStore)
                    coordinator.applyConfiguration()
                }
                .buttonStyle(BrandOrangePillButtonStyle())

                if candidate.kind == .replacement {
                    Button("仅加目标词") {
                        vocabMemoryStore.approve(candidate.id, hotwordOnly: true, into: configStore)
                        coordinator.applyConfiguration()
                    }
                    .buttonStyle(CoralPillButtonStyle())
                }

                Button("忽略") {
                    vocabMemoryStore.dismiss(candidate.id)
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(OSTheme.inkMuted)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
        }
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(OSTheme.cardBorder, lineWidth: 1)
        )
    }

    private func tagPill(_ text: String, bg: Color, fg: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 6.5)
            .padding(.vertical, 2)
            .background(bg, in: Capsule())
    }

    private func addNewWords() {
        let parts = newWordInput
            .components(separatedBy: CharacterSet(charactersIn: ",，\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for word in parts {
            appendWord(word)
        }
        newWordInput = ""
    }

    private func appendWord(_ word: String) {
        guard !configStore.config.customVocabulary.contains(word) else { return }
        configStore.config.customVocabulary.append(word)
        coordinator.saveConfiguration()
    }
}

private let historyTimeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.dateFormat = "MM-dd HH:mm"
    return formatter
}()
