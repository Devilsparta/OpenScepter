import Cocoa
import OpenScepterCore
import SwiftUI

private enum HistoryFilterTab: String, CaseIterable, Identifiable {
    case all = "全部记录"
    case dictation = "语音输入"
    case mouthpiece = "智能嘴替"
    case vocabulary = "个人热词库"

    var id: String { rawValue }
}

struct HistoryAndVocabPageView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var configStore: ConfigStore
    @ObservedObject var historyStore: HistoryStore

    @State private var selectedTab: HistoryFilterTab = .all
    @State private var searchQuery: String = ""
    @State private var newWordInput: String = ""
    @State private var expandedRecordIDs: Set<UUID> = []
    @State private var copiedRecordID: UUID?
    @State private var hoveredRecordID: UUID?

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        self.configStore = coordinator.configStore
        self.historyStore = coordinator.historyStore
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            PageHeaderView(
                title: "历史与词库",
                subtitle: "回顾语音直输与智能嘴替改写轨迹，管理专有名词热词库"
            )
            .padding(.horizontal, 28)
            .padding(.top, 28)

            // Segmented capsule tabs + search bar
            HStack(spacing: 12) {
                HStack(spacing: 4) {
                    ForEach(HistoryFilterTab.allCases) { tab in
                        let active = selectedTab == tab
                        Button(tab.rawValue) {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                selectedTab = tab
                            }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12.5, weight: active ? .semibold : .medium))
                        .foregroundStyle(active ? OSTheme.inkPrimary : OSTheme.inkSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            Capsule().fill(active ? Color.white : Color.clear)
                        )
                        .shadow(color: active ? Color.black.opacity(0.06) : .clear, radius: 4, y: 1)
                    }
                }
                .padding(4)
                .background(OSTheme.windowBg, in: Capsule())

                Spacer()

                if selectedTab != .vocabulary {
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
    }

    // MARK: - History List

    private var filteredRecords: [HistoryRecord] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return historyStore.records.filter { rec in
            switch selectedTab {
            case .dictation:
                guard rec.kind == .dictation else { return false }
            case .mouthpiece:
                guard rec.kind == .mouthpiece else { return false }
            case .all, .vocabulary:
                break
            }
            guard !query.isEmpty else { return true }
            return rec.resultText.lowercased().contains(query)
                || (rec.sourceText?.lowercased().contains(query) ?? false)
                || (rec.voiceInstruction?.lowercased().contains(query) ?? false)
                || rec.appName.lowercased().contains(query)
        }
    }

    private var historyListContent: some View {
        ScrollView {
            VStack(spacing: 12) {
                if filteredRecords.isEmpty {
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
                    ForEach(filteredRecords) { record in
                        historyCard(record)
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

    private func historyCard(_ record: HistoryRecord) -> some View {
        let isExpanded = expandedRecordIDs.contains(record.id)
        let isHovered = hoveredRecordID == record.id
        let isCopied = copiedRecordID == record.id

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

                    Text(record.appName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(OSTheme.inkSecondary)

                    Text("· \(Self.timeFormatter.string(from: record.timestamp))")
                        .font(.system(size: 11.5))
                        .foregroundStyle(OSTheme.inkMuted)

                    Spacer()

                    if record.kind == .mouthpiece {
                        Button(isExpanded ? "收起过程" : "查看改写过程") {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                if isExpanded {
                                    expandedRecordIDs.remove(record.id)
                                } else {
                                    expandedRecordIDs.insert(record.id)
                                }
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
                            copiedRecordID = record.id
                            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                                if copiedRecordID == record.id {
                                    copiedRecordID = nil
                                }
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

                if record.kind == .mouthpiece && isExpanded {
                    VStack(alignment: .leading, spacing: 8) {
                        if let src = record.sourceText, !src.isEmpty {
                            detailBlock(title: "修改前原文", content: src)
                        }
                        if let instr = record.voiceInstruction, !instr.isEmpty {
                            detailBlock(title: "口述指令", content: instr)
                        }
                    }
                    .padding(.top, 4)
                }
            }
        }
        .onHover { hovering in
            hoveredRecordID = hovering ? record.id : (hoveredRecordID == record.id ? nil : hoveredRecordID)
        }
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

    // MARK: - Personal Vocabulary Pill Cloud

    private var vocabularyContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                PorcelainCard(background: .white, borderColor: OSTheme.cardBorder, padding: 20) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("添加专有名词与个人热词")
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(OSTheme.inkPrimary)
                        Text("词库会自动同步注入火山引擎豆包 ASR（corpus.context 热词）与 DeepSeek 智能嘴替（<custom_vocabulary>），显著提升英文产品名、人名、代码术语准确度。")
                            .font(.system(size: 12))
                            .foregroundStyle(OSTheme.inkSecondary)

                        HStack(spacing: 10) {
                            PorcelainTextField("输入词汇（支持逗号批量添加），如 Antigravity, OpenScepter", text: $newWordInput)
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

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()
}
