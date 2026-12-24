import SpeakeyCore
import SwiftUI

struct PrivacyView: View {
  @Bindable var s: Session
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("上下文与隐私控制", systemImage: "hand.raised").font(.headline)
      Text(s.global ? "基础层已开启 · 窗口标题和光标前后各 150 字" : "基础层默认开启 · 等待辅助功能授权")
      Text("密码框、密码管理器和排除的 App 禁止采集与上屏。上下文只驻留内存 90 秒。").foregroundStyle(s.palette.sub)
      Text("语境关键词可发送给所选语音服务。启用润色后，语境会随文本发送到主备模型。").foregroundStyle(s.palette.sub)
      ForEach(s.styles.filter { $0.scope != .DOCS }, id: \.scope) { style in
        Toggle(
          style.scope == .CHAT ? "聊天 · 最近可见消息" : "代码 · 文件、工作区与标识符",
          isOn: Binding(
            get: { style.deepContextEnabled },
            set: {
              var copy = style
              copy.deepContextEnabled = $0
              s.saveStyle(copy)
            }))
      }
      Toggle(
        "最近 60 秒纯文本剪贴板 · 最多 400 字",
        isOn: Binding(
          get: { s.prefs.clipboard ?? false },
          set: {
            s.prefs.clipboard = $0
            s.configureContext()
          }))
      TextField(
        "排除 App 的 Bundle ID，逗号分隔",
        text: Binding(
          get: { s.prefs.excluded ?? "" },
          set: {
            s.prefs.excluded = $0
            s.configureContext()
          })
      ).speakeyInput(s.palette)
    }.card(s.palette)
  }
}
struct StyleEditor: View {
  let s: Session
  @State var style: StyleProfile
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(style.apps).bold()
      TextField("风格要求", text: $style.instruction, axis: .vertical).lineLimit(2...4).speakeyInput(
        s.palette)
      Toggle("省略句号", isOn: $style.omitTrailingPeriod)
      Toggle("保留代码", isOn: $style.preserveCodeTokens)
      Button("保存") { s.saveStyle(style) }.chip(s.palette, true)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}
