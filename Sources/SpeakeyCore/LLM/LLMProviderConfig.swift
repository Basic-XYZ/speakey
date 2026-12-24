import Foundation

public enum Wire: String, Codable, CaseIterable, Sendable {
  case openAI = "OpenAI-Compatible"
  case anthropic = "Anthropic-Compatible"
}
public struct LLMProviderConfig: Sendable, Codable, Identifiable, Equatable {
  public let id: String
  public var base: String, model: String, wire: Wire
  public init(_ id: String, _ base: String, _ model: String, _ wire: Wire = .openAI) {
    self.id = id
    self.base = base
    self.model = model
    self.wire = wire
  }
  public var endpoint: URL? {
    guard let root = URL(string: base), let host = root.host, !host.isEmpty, root.user == nil,
      root.password == nil, root.query == nil, root.fragment == nil,
      root.scheme == "https"
        || (root.scheme == "http" && ["127.0.0.1", "localhost", "[::1]"].contains(host))
    else { return nil }
    return root.appending(path: wire == .openAI ? "chat/completions" : "messages")
  }
  public var account: String { "llm." + id + "." + base }
  public static let presets: [Self] = [
    .init("DeepSeek", "https://api.deepseek.com/v1", "deepseek-chat"),
    .init("豆包 Seed", "https://ark.cn-beijing.volces.com/api/v3", ""),
    .init("通义 Qwen", "https://dashscope.aliyuncs.com/compatible-mode/v1", "qwen-plus"),
    .init("智谱 GLM", "https://open.bigmodel.cn/api/paas/v4", "glm-4-plus"),
    .init("Kimi", "https://api.moonshot.cn/v1", "moonshot-v1-8k"),
    .init("OpenAI", "https://api.openai.com/v1", "gpt-4o-mini"),
    .init("Claude", "https://api.anthropic.com/v1", "claude-sonnet-4-5", .anthropic),
    .init("Gemini", "https://generativelanguage.googleapis.com/v1beta/openai", "gemini-2.5-flash"),
    .init("Ollama", "http://127.0.0.1:11434/v1", "qwen3:8b"),
    .init("LM Studio", "http://127.0.0.1:1234/v1", ""),
    .init("自定义中转站", "", ""),
  ]
}
