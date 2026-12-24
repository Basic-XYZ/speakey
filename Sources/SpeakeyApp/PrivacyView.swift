import SpeakeyCore
import SwiftUI

struct PrivacyView: View {
  @Bindable var s: Session
  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text("语境理解（仅本机内存，90 秒自动清空）").font(.headline)
      Text("自动跳过密码框和密码管理器。热词可发送给语音服务，润色时语境随文字发给所选模型。")
        .font(.caption).foregroundStyle(s.palette.sub)
      option("读取输入框上下文", "看光标前后几句话，人名专词更准", \.inputContext, true)
      option(
        "参考当前屏幕内容", "结合当前聊天或文档语境，口吻更自然", \.screenContext,
        s.styles.contains { $0.deepContextEnabled })
      option("参考最近复制文字", "参考 60 秒内刚复制的词句", \.clipboard, false)
      DisclosureGroup("排除应用名单") {
        TextField(
          "应用 Bundle ID，用逗号分隔",
          text: Binding(
            get: { s.prefs.excluded ?? "" },
            set: {
              s.prefs.excluded = $0
              s.configureContext()
            })
        ).speakeyInput(s.palette)
      }.font(.caption.bold())
    }.card(s.palette)
  }
  func option(
    _ title: String, _ detail: String, _ key: WritableKeyPath<Preferences, Bool?>, _ initial: Bool
  ) -> some View {
    Toggle(
      isOn: Binding(
        get: { s.prefs[keyPath: key] ?? initial },
        set: {
          s.prefs[keyPath: key] = $0
          s.configureContext()
        })
    ) {
      Text(title).fontWeight(.semibold)
      Text(detail).font(.caption).foregroundStyle(s.palette.sub)
    }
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
