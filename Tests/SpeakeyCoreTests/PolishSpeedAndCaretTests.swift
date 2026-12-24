import AppKit
import Foundation
import Testing

@testable import SpeakeyCore

@Test func deepSeekAndDoubaoDisableThinkingByDefault() throws {
  let client = LLMCorrectionClient(secret: { _ in "test-key" }, transport: { _ in Data() })
  for config in [
    LLMProviderConfig("DeepSeek", "https://api.deepseek.com/v1", "deepseek-flash"),
    LLMProviderConfig(
      "豆包 Seed", "https://ark.cn-beijing.volces.com/api/v3", "doubao-seed-2-1-lite-260915"),
    LLMProviderConfig(
      "自定义中转站", "https://ark.cn-beijing.volces.com/api/v3", "deepseek-v4-1-flash-261017"),
  ] {
    let req = try client.request("今天天气真不错", config, "")
    let body = try JSONSerialization.jsonObject(with: try #require(req.httpBody)) as? [String: Any]
    let thinking = body?["thinking"] as? [String: String]
    #expect(thinking?["type"] == "disabled")
    #expect(body?["temperature"] as? Double == 0.15)
    let maxTokens = try #require(body?["max_tokens"] as? Int)
    #expect(maxTokens >= 128 && maxTokens < 2048)
  }
}

@Test func openAIAndGeminiReasoningParametersAreOptimized() throws {
  let client = LLMCorrectionClient(secret: { _ in "test-key" }, transport: { _ in Data() })

  let gemini = LLMProviderConfig(
    "Gemini", "https://generativelanguage.googleapis.com/v1beta/openai", "gemini-2.5-flash")
  let geminiReq = try client.request("测试句子", gemini, "")
  let geminiBody =
    try JSONSerialization.jsonObject(with: try #require(geminiReq.httpBody)) as? [String: Any]
  #expect(geminiBody?["reasoning_effort"] as? String == "none")

  let gpt5 = LLMProviderConfig("OpenAI", "https://api.openai.com/v1", "gpt-5-mini")
  let gpt5Req = try client.request("测试句子", gpt5, "")
  let gpt5Body =
    try JSONSerialization.jsonObject(with: try #require(gpt5Req.httpBody)) as? [String: Any]
  #expect(gpt5Body?["reasoning_effort"] as? String == "minimal")
  #expect(gpt5Body?["max_completion_tokens"] as? Int != nil)
  let msgs = gpt5Body?["messages"] as? [[String: String]]
  #expect(msgs?.first?["role"] == "developer")
}

@Test func http400RetriesWithoutOptionalThinkingField() async throws {
  actor Counter {
    var payloads = [Data]()
    func record(_ data: Data) -> Int {
      payloads.append(data)
      return payloads.count
    }
  }
  let counter = Counter()
  let client = LLMCorrectionClient(secret: { _ in "test-key" }) { request in
    let n = await counter.record(request.httpBody ?? Data())
    if n == 1 {
      throw LLMHTTPFailure(statusCode: 400)
    }
    return #"{"choices":[{"message":{"content":"修订后文字"},"finish_reason":"stop"}]}"#.data(
      using: .utf8)!
  }
  let config = LLMProviderConfig("DeepSeek", "https://api.deepseek.com/v1", "deepseek-flash")
  let output = try await client.correct("嗯修订前文字", primary: config, threshold: 0)
  #expect(output == "修订后文字")
  let recorded = await counter.payloads.compactMap {
    try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
  }
  #expect(recorded.count == 2)
  #expect((recorded[0]["thinking"] as? [String: String])?["type"] == "disabled")
  #expect(recorded[1]["thinking"] == nil)
}

@Test func domesticEndpointsBypassProxyWhileOverseasKeepProxy() {
  #expect(LLMCorrectionClient.shouldUseDirectConnection(for: "https://api.deepseek.com/v1"))
  #expect(
    LLMCorrectionClient.shouldUseDirectConnection(for: "https://ark.cn-beijing.volces.com/api/v3"))
  #expect(
    LLMCorrectionClient.shouldUseDirectConnection(
      for: "https://dashscope.aliyuncs.com/compatible-mode/v1"))
  #expect(LLMCorrectionClient.shouldUseDirectConnection(for: "http://127.0.0.1:11434/v1"))
  #expect(!LLMCorrectionClient.shouldUseDirectConnection(for: "https://api.openai.com/v1"))
  #expect(!LLMCorrectionClient.shouldUseDirectConnection(for: "https://api.anthropic.com/v1"))
}

@Test func directAXOnlyTrustedForNativeCocoaEditors() {
  #expect(TextInjector.supportsDirectAXInsert("com.apple.TextEdit"))
  #expect(TextInjector.supportsDirectAXInsert("com.apple.Notes"))
  #expect(!TextInjector.supportsDirectAXInsert("com.stablyai.orca"))
  #expect(!TextInjector.supportsDirectAXInsert("com.tencent.xinWeChat"))
  #expect(!TextInjector.supportsDirectAXInsert("com.google.Chrome"))
  #expect(TextInjector.isSlowRichEditor("com.stablyai.orca"))
  #expect(TextInjector.isSlowRichEditor("com.tencent.xinWeChat"))
}

@Test func caretAnchorPlacesBelowCaretAndFlipsAboveNearBottom() {
  let screen = (
    frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
    visibleFrame: CGRect(x: 0, y: 40, width: 1512, height: 904)
  )
  let pill = CGSize(width: 220, height: 80)

  // Mid-screen caret (Quartz y = 300..320 -> Cocoa y = 662..682): pill sits cleanly beneath caret.
  let mid = TextInjector.anchorPillCocoaOrigin(
    forQuartzRect: CGRect(x: 700, y: 300, width: 2, height: 20),
    pillSize: pill,
    screens: [screen],
    gap: 10
  )
  #expect(mid != nil)
  if let mid {
    #expect(abs(mid.x - (701 - 110)) < 1)
    #expect(abs(mid.y - (662 - 80 - 10)) < 1)
  }

  // Bottom-of-screen caret (Quartz y = 900..920 -> Cocoa y = 62..82): flips cleanly ABOVE caret!
  let bottom = TextInjector.anchorPillCocoaOrigin(
    forQuartzRect: CGRect(x: 700, y: 900, width: 2, height: 20),
    pillSize: pill,
    screens: [screen],
    gap: 10
  )
  #expect(bottom != nil)
  if let bottom {
    #expect(bottom.y > 82)
    #expect(abs(bottom.y - (82 + 10)) < 1)
  }

  // Window flush with Dock: tucks neatly near bottom edge instead of jumping to top titlebar.
  let winBottom = TextInjector.anchorWindowBottomCocoaOrigin(
    forWindowQuartzRect: CGRect(x: 100, y: 40, width: 1200, height: 902),
    pillSize: pill,
    primaryScreenHeight: 982,
    visibleFrame: screen.visibleFrame
  )
  #expect(winBottom.y >= screen.visibleFrame.minY + 12)
  #expect(winBottom.y < 140)
}
