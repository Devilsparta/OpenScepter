import Foundation
import Testing
@testable import OpenScepterCore

@Suite("MouthpieceService & DeepSeek Request Builder")
struct MouthpieceServiceTests {
    @Test("Normalize OpenAI / DeepSeek chat completions URL variants")
    func normalizeChatCompletionsURL() {
        #expect(
            MouthpieceRequestBuilder.normalizeChatCompletionsURL("https://api.deepseek.com")?.absoluteString
                == "https://api.deepseek.com/v1/chat/completions"
        )
        #expect(
            MouthpieceRequestBuilder.normalizeChatCompletionsURL("https://api.deepseek.com/")?.absoluteString
                == "https://api.deepseek.com/v1/chat/completions"
        )
        #expect(
            MouthpieceRequestBuilder.normalizeChatCompletionsURL("https://api.deepseek.com/v1")?.absoluteString
                == "https://api.deepseek.com/v1/chat/completions"
        )
        #expect(
            MouthpieceRequestBuilder.normalizeChatCompletionsURL("https://api.deepseek.com/v1/chat/completions")?.absoluteString
                == "https://api.deepseek.com/v1/chat/completions"
        )
        #expect(
            MouthpieceRequestBuilder.normalizeChatCompletionsURL("https://proxy.example.com/chat/completions")?.absoluteString
                == "https://proxy.example.com/chat/completions"
        )
        #expect(MouthpieceRequestBuilder.normalizeChatCompletionsURL("not-a-url") == nil)
    }

    @Test("DeepSeek disableThinking serializes top-level thinking: disabled")
    func deepSeekDisableThinkingRequestSerialization() throws {
        let cfg = MouthpieceConfiguration(
            baseURL: "https://api.deepseek.com",
            apiKey: "sk-placeholder",
            model: "deepseek-flash",
            disableThinking: true,
            temperature: 0.2
        )
        let ctx = MouthpieceContext(
            appName: "Antigravity",
            appBundleIdentifier: "com.google.antigravity",
            customVocabulary: ["OpenScepter", "WhisPrompt"],
            sourceText: "let foo = 1 // TODO",
            voiceInstruction: "把注释改成英文"
        )

        let body = MouthpieceRequestBuilder.buildRequestBody(configuration: cfg, context: ctx, stream: true)
        let jsonData = try MouthpieceRequestBuilder.encodeRequestBody(body)
        let root = try #require(JSONSerialization.jsonObject(with: jsonData) as? [String: Any])

        #expect(root["model"] as? String == "deepseek-flash")
        #expect(root["stream"] as? Bool == true)
        #expect(abs((root["temperature"] as? Double ?? 0) - 0.2) < 0.0001)

        let thinking = try #require(root["thinking"] as? [String: Any])
        #expect(thinking["type"] as? String == "disabled")

        let messages = try #require(root["messages"] as? [[String: Any]])
        #expect(messages.count == 2)
        #expect(messages[0]["role"] as? String == "system")
        #expect(messages[0]["content"] as? String == MouthpiecePrompts.defaultModifySystemPrompt)
        let userContent = try #require(messages[1]["content"] as? String)
        #expect(userContent.contains("<app_context>"))
        #expect(userContent.contains("com.google.antigravity"))
        #expect(userContent.contains("<custom_vocabulary>"))
        #expect(userContent.contains("OpenScepter"))
        #expect(userContent.contains("<source_text>"))
        #expect(userContent.contains("let foo = 1 // TODO"))
        #expect(userContent.contains("<voice_instruction>"))
    }

    @Test("Generate mode omits <source_text> and disableThinking=false omits thinking key")
    func generateModeAndThinkingEnabledOmitsThinkingField() throws {
        let cfg = MouthpieceConfiguration(
            apiKey: "sk-placeholder",
            disableThinking: false
        )
        let ctx = MouthpieceContext(
            appName: "Slack",
            appBundleIdentifier: "com.tinyspeck.slackmacgap",
            sourceText: nil,
            voiceInstruction: "跟大家同步一下今天下午三点发版"
        )

        let body = MouthpieceRequestBuilder.buildRequestBody(configuration: cfg, context: ctx, stream: true)
        let jsonData = try MouthpieceRequestBuilder.encodeRequestBody(body)
        let root = try #require(JSONSerialization.jsonObject(with: jsonData) as? [String: Any])

        #expect(root["thinking"] == nil)
        let messages = try #require(root["messages"] as? [[String: Any]])
        #expect(messages[0]["content"] as? String == MouthpiecePrompts.defaultGenerateSystemPrompt)
        let userContent = try #require(messages[1]["content"] as? String)
        #expect(!userContent.contains("<source_text>"))
        #expect(userContent.contains("<voice_instruction>"))
    }

    @Test("SSE parser extracts delta.content and ignores reasoning_content")
    func sseParserExtractsContentAndIgnoresReasoningContent() {
        let reasoningLine = #"data: {"choices":[{"delta":{"reasoning_content":"let me think..."}}]}"#
        let parsedReasoning = MouthpieceRequestBuilder.parseSSEContentDelta(line: reasoningLine)
        #expect(parsedReasoning.delta == nil)
        #expect(parsedReasoning.isDone == false)

        let contentLine = #"data: {"choices":[{"delta":{"content":"你好，","reasoning_content":"ignored"}}]}"#
        let parsedContent = MouthpieceRequestBuilder.parseSSEContentDelta(line: contentLine)
        #expect(parsedContent.delta == "你好，")
        #expect(parsedContent.isDone == false)

        let doneLine = "data: [DONE]"
        let parsedDone = MouthpieceRequestBuilder.parseSSEContentDelta(line: doneLine)
        #expect(parsedDone.delta == nil)
        #expect(parsedDone.isDone == true)
    }
}
