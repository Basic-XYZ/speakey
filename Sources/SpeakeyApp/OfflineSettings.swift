import SpeakeyCore
import SwiftUI

enum ModelAction { case restore, download, remove }
extension Session {
  var offlineProvider: LocalOfflineASRProvider {
    let path = prefs.adapterPath ?? ""
    return LocalOfflineASRProvider(
      model: model, adapter: path.isEmpty ? nil : URL(fileURLWithPath: path)
    ) { [weak self] mode in await self?.setLocal(mode) }
  }
  func setLocal(_ mode: LocalMode) {
    localMode = mode
    localMessage = mode.rawValue
    show(.offline)
  }
  func manage(_ action: ModelAction) {
    guard !managing else { return }
    managing = true
    let source = prefs.mirror ?? OfflineModelManager.source
    Task {
      let poll = Task {
        while !Task.isCancelled {
          let state = await models.state
          if !Task.isCancelled { modelState = state }
          try? await Task.sleep(for: .milliseconds(150))
        }
      }
      do {
        switch action {
        case .restore: try await models.restore()
        case .download: try await models.download(from: source)
        case .remove: try await models.remove()
        }
      } catch is CancellationError { notice = "已取消下载" } catch {
        notice = error.localizedDescription
      }
      poll.cancel()
      modelState = await models.state
      model = await models.installed
      managing = false
    }
  }
}
struct OfflineSettings: View {
  @Bindable var s: Session
  @State var deleting = false
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("SenseVoice · 本地").bold()
        Spacer()
        switch s.modelState {
        case .absent: Text("未安装 · 约 240 MB")
        case .downloading(let progress):
          ProgressView(value: progress).frame(width: 92)
          Text("\(Int(progress*100))%")
        case .verifying: Text("校验文件中…")
        case .ready: Text("已校验")
        case .failed(let message): Text(message).foregroundStyle(s.palette.sub)
        }
        if s.managing {
          Button("取消") { Task { await s.models.cancel() } }.chip(s.palette)
        } else {
          Button(s.model == nil ? "按需下载" : "重新下载") { s.manage(.download) }.chip(s.palette, true)
            .disabled(!s.idle)
          if s.model != nil || s.modelState != .absent {
            Button("删除") { deleting = true }.chip(s.palette).disabled(!s.idle)
          }
        }
      }.confirmationDialog("删除本地 SenseVoice 模型？", isPresented: $deleting) {
        Button("删除模型", role: .destructive) { s.manage(.remove) }
      }
      DisclosureGroup("下载源与本地适配器") {
        TextField(
          "HTTPS 镜像目录，留空使用固定版本",
          text: Binding(
            get: { s.prefs.mirror ?? "" }, set: { s.prefs.mirror = $0.isEmpty ? nil : $0 })
        ).speakeyInput(s.palette).disabled(s.managing)
        HStack {
          Text(s.prefs.adapterPath ?? "未选择本地适配器").lineLimit(1).truncationMode(.middle)
          Spacer()
          Button("选择可信程序…") {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = false
            if panel.runModal() == .OK, let path = panel.url?.path {
              if FileManager.default.isExecutableFile(atPath: path) {
                s.prefs.adapterPath = path
              } else {
                s.notice = "请选择可执行的本地适配器"
              }
            }
          }.chip(s.palette, true)
          if s.prefs.adapterPath != nil { Button("清除") { s.prefs.adapterPath = nil } }
        }
        Text("适配器会收到本次录音。只选择可信、仅本机运行的程序。").font(.caption)
      }
      Toggle("断网自动接管", isOn: $s.prefs.automatic)
      Text("无识别凭据或网络中断时优先使用已配置的 SenseVoice，否则尝试 Apple 端侧中文识别，跳过联网润色。").foregroundStyle(
        s.palette.sub
      ).font(.caption)
      Toggle("录音时降低系统音量", isOn: $s.prefs.duck)
      Toggle(
        "精密触感提示音",
        isOn: Binding(
          get: { s.prefs.sounds ?? true },
          set: {
            s.prefs.sounds = $0
            if !$0 { s.sound.silence() }
          }))
    }.card(s.palette)
  }
}
