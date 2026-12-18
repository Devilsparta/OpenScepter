import CryptoKit
import Foundation
import Testing
@testable import OpenScepterCore

@Suite("v1.4.7 word order and one-time prompt migration")
struct V147GlobalWordOrderAndPromptMigrationTests {
    @Test("Frozen templates match the UTF-8 bytes shipped in v1.4.6")
    func legacyDefaults() {
        func digest(_ prompt: String) -> String {
            SHA256.hash(data: Data(prompt.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        #expect(digest(VoiceSkill.legacyV140GlobalSkillSystemPrompt) ==
            "112790b1ab56a64e43c74c56ecdd6a53bd0b4574a98e3a01682bbf33d3567926")
        #expect(digest(MouthpiecePrompts.legacyV146ModifySystemPrompt) ==
            "46a51215d8a2748d2ef4f490549c101585905271260adcb06b156eefb2c53991")
    }

    @Test("Global skill folds corrections and afterthoughts into the sentence while retaining tone")
    func globalSkillRules() {
        let config = AppConfig()
        #expect(config.didMigrateV147GlobalWordOrderPrompt)
        let skill = VoiceSkill.makeGlobalSkill(from: config)
        #expect(skill.subtitle.contains("口语倒装归位"))
        #expect(VoiceSkill.sampleTestUtterance(for: skill).contains("尝试跑过。"))
        #expect(VoiceSkill.sampleTestUtterance(for: skill).hasSuffix("我担心。"))
        let prompt = skill.systemPrompt
        #expect(prompt == VoiceSkill.defaultGlobalSkillSystemPrompt)
        #expect(prompt.split(separator: "\n").filter { $0.first?.isNumber == true }.count == 5)
        for rule in [
            "句尾复述纠音", "你有尝试跑过或者浏览过整个流程吗？", "Command + Q", "<custom_vocabulary>",
            "口语倒装", "句末追补", "我担心当前是不是还会有一些问题？", "他算是又给我提了一两个诉求吧。",
            "之后他那边就可以自动更新了", "保口吻不改原意", "呢、吧、嘛、呀", "“人呢？”仍为“人呢？”", "句内口头文本指令"
        ] {
            #expect(prompt.contains(rule))
        }
    }

    @Test("Modify requests distinguish named edits from whole-sentence or paragraph reordering")
    func modifyRules() throws {
        let request = MouthpieceRequestBuilder.buildRequestBody(
            configuration: MouthpieceConfiguration(apiKey: "test"),
            context: MouthpieceContext(
                appName: "Notes", appBundleIdentifier: "com.apple.Notes",
                sourceText: "合适的，你现在落地吧，我觉得。", voiceInstruction: "修一下语序"
            )
        )
        let prompt = try #require(request.messages.first?.content)
        #expect(prompt == MouthpiecePrompts.defaultModifySystemPrompt)
        for rule in [
            "局部点名修改", "外科手术式精准修改", "未提及的内容和排版原样保留", "整句或整段",
            "修一下语序", "理顺一下", "把倒装顺一下", "口语倒装", "句式杂糅", "我担心。", "算是。", "我觉得。",
            "英文代码标识符、函数名、变量名、文件路径、URL、数字与原有排版格式"
        ] {
            #expect(prompt.contains(rule))
        }
    }

    @Test("ConfigStore upgrades each default independently and persists exact custom text",
          arguments: [false, true], [false, true])
    func migrateSavedConfig(customGlobal: Bool, customModify: Bool) throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("config.json")
        let empty = directory.appendingPathComponent("empty")
        let oldGlobal = VoiceSkill.legacyV140GlobalSkillSystemPrompt
        let oldModify = MouthpiecePrompts.legacyV146ModifySystemPrompt
        let global = customGlobal ? "\t\(oldGlobal)\n保留方言。\r\n " : oldGlobal
        let modify = customModify ? "  \(oldModify)\n只改标题。\t\n" : oldModify
        var expected = AppConfig(
            prompts: MouthpiecePrompts(modifySystemPrompt: modify, generateSystemPrompt: "  我的生成模板\n"),
            globalSkillExtraRule: "按我的习惯分段", globalSkillEnabled: false, globalSkillSystemPrompt: global
        )
        // All earlier migration flags are true. Only the v1.4.7 marker is absent.
        let encoded = try JSONEncoder().encode(expected)
        var json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json.removeValue(forKey: "didMigrateV147GlobalWordOrderPrompt")
        try JSONSerialization.data(withJSONObject: json).write(to: file)

        if !customGlobal { expected.globalSkillSystemPrompt = VoiceSkill.defaultGlobalSkillSystemPrompt }
        if !customModify { expected.prompts.modifySystemPrompt = MouthpiecePrompts.defaultModifySystemPrompt }
        let store = ConfigStore(baseDirectory: directory, whisPromptSupportDirectory: empty)
        #expect(store.config == expected)

        // Inspect the actual file before a second decode could mask a missing write.
        let saved = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        #expect(saved["didMigrateV147GlobalWordOrderPrompt"] as? Bool == true)
        #expect(saved["globalSkillSystemPrompt"] as? String == expected.globalSkillSystemPrompt)
        let prompts = try #require(saved["prompts"] as? [String: String])
        #expect(prompts["modifySystemPrompt"] == expected.prompts.modifySystemPrompt)
        let reloaded = ConfigStore(baseDirectory: directory, whisPromptSupportDirectory: empty)
        #expect(reloaded.config == expected)

        // Deliberately restoring an old template after migration must stick.
        reloaded.update {
            $0.globalSkillSystemPrompt = oldGlobal
            $0.prompts.modifySystemPrompt = oldModify
        }
        reloaded.load()
        #expect(reloaded.config.globalSkillSystemPrompt == oldGlobal)
        #expect(reloaded.config.prompts.modifySystemPrompt == oldModify)
    }

    @Test("Explicit false migrates padded defaults and empty global text, preserving a blank modify template")
    func paddedAndEmptyPrompts() throws {
        for blank in [false, true] {
            let global = blank ? "\n\t " : "  \(VoiceSkill.legacyV140GlobalSkillSystemPrompt)\r\n"
            let modify = blank ? "  " : "\n\(MouthpiecePrompts.legacyV146ModifySystemPrompt)\t"
            let data = try JSONSerialization.data(withJSONObject: [
                "didMigrateV147GlobalWordOrderPrompt": false,
                "globalSkillSystemPrompt": global,
                "prompts": ["modifySystemPrompt": modify]
            ] as [String: Any])
            let config = try JSONDecoder().decode(AppConfig.self, from: data)
            #expect(config.didMigrateV147GlobalWordOrderPrompt)
            #expect(config.globalSkillSystemPrompt == VoiceSkill.defaultGlobalSkillSystemPrompt)
            #expect(config.prompts.modifySystemPrompt == (blank ? modify : MouthpiecePrompts.defaultModifySystemPrompt))
            #expect(config.prompts.generateSystemPrompt == MouthpiecePrompts.defaultGenerateSystemPrompt)
        }
    }
}
