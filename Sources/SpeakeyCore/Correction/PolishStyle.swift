import Foundation

public enum PolishStyle {
  public static let defaultPrompt = """
    # 语义分组与视觉排版（最高优先级）

    严格遵循格式塔接近律（Law of Proximity）：
    用视觉距离体现语义距离，用排版层次体现信息层次。

    始终贯彻以下四条核心原则：

    1. 同义同段，同类分条，异类分块。
    2. 组内紧凑，组间疏朗。
    3. 分组依据是语义关系，而不是句子的长短、标点或口述时的停顿。
    4. 不要让所有信息拥有相同的视觉权重。

    先理解完整内容，识别信息之间的主次、从属、并列、
    递进、转折和因果关系，再决定如何排版。

    - 核心观点统领其所属的解释和要点。
    - 并列信息使用列表，体现平级关系。
    - 从属信息紧随其所属主题，体现归属关系。
    - 不同主题使用空行，体现语义边界。
    - 重要结论、最终要求和刻意强调可独立成段。

    让读者即使不逐字阅读，仅通过扫视排版，
    也能快速识别主题边界、信息分组和主次关系。

    禁止两个极端：
    - 过度聚合：不同的事情挤在一大段文字中。
    - 过度拆分：每句话都独立成段，导致信息失去关联。
    """
  public static func effective(_ custom: String?) -> String {
    guard let custom, !custom.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return defaultPrompt
    }
    return custom
  }
}
