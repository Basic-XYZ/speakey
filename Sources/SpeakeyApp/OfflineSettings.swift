import SpeakeyCore
import SwiftUI

enum ModelAction { case restore, download, remove }
extension Session {
  func adapter(_ id: OfflineModelID) -> String? {
    id == .senseVoice ? prefs.adapterPath : prefs.adapters?[id.rawValue]
  }
  func mirror(_ id: OfflineModelID) -> String? {
    id == .senseVoice ? prefs.mirror : prefs.mirrors?[id.rawValue]
  }
  func offlineProvider(
    notify: @escaping @Sendable (LocalMode) async -> Void = { _ in }
  ) -> LocalOfflineASRProvider {
    let id = prefs.offlineID ?? .senseVoice
    return LocalOfflineASRProvider(
      model: installed[id], adapter: adapter(id).map { URL(fileURLWithPath: $0) },
      notify: notify)
  }
  func setLocal(_ mode: LocalMode) {
    localMode = mode
    localMessage = mode.rawValue
    show(.offline)
  }
  func manage(_ action: ModelAction, _ id: OfflineModelID) {
    guard let manager = models[id], managing.insert(id).inserted else { return }
    let source = mirror(id)
    Task {
      let poll = Task {
        while !Task.isCancelled {
          let state = await manager.state
          if !Task.isCancelled { modelStates[id] = state }
          try? await Task.sleep(for: .milliseconds(150))
        }
      }
      do {
        switch action {
        case .restore: try await manager.restore()
        case .download: try await manager.download(from: source)
        case .remove: try await manager.remove()
        }
      } catch is CancellationError { notice = "已取消下载" } catch {
        notice = error.localizedDescription
      }
      poll.cancel()
      modelStates[id] = await manager.state
      installed[id] = await manager.installed
      managing.remove(id)
    }
  }
}
struct OfflineSettings: View {
  @Bindable var s: Session
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("离线识别").font(.headline)
        Spacer()
        Toggle("断网自动接管", isOn: $s.prefs.automatic)
      }
      Text("Apple 系统端侧识别 · 0 MB  /  未安装默认模型或缺少适配器时使用，需系统支持中文识别。")
        .font(.caption).foregroundStyle(s.palette.sub)
      ForEach(OfflineModelID.allCases, id: \.self) { id in
        Divider()
        OfflineRow(s: s, id: id)
      }
    }.card(s.palette)
  }
}
private struct OfflineRow: View {
  let s: Session, id: OfflineModelID
  @State private var deleting = false
  var p: Palette { s.palette }
  var busy: Bool { s.managing.contains(id) }
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Text(id.name).bold()
        Spacer()
        Text(id.summary.tag).font(.caption.bold()).foregroundStyle(p.stampInk)
          .padding(.horizontal, 7).padding(.vertical, 3).background(p.stamp, in: Capsule())
        Text("约 \(Int((Double(id.bytes)/1e6).rounded())) MB").monospacedDigit()
      }
      Text("优点  " + id.summary.benefit)
      Text("局限  " + id.summary.limit).foregroundStyle(p.sub)
      HStack {
        switch s.modelStates[id] ?? .absent {
        case .absent: Text("未下载")
        case .downloading(let progress):
          ProgressView(value: progress).frame(width: 80)
          Text("\(Int(progress * 100))%")
        case .verifying: Text("校验中…")
        case .ready: Text(s.adapter(id) == nil ? "已校验 · 需适配器" : "已校验")
        case .failed(let reason): Text(reason).lineLimit(2).foregroundStyle(p.sub)
        }
        Spacer()
        if busy {
          Button("取消") { Task { await s.models[id]?.cancel() } }.chip(p)
        } else {
          if s.installed[id] == nil {
            Button("下载") { s.manage(.download, id) }.chip(p, true).disabled(!s.idle)
          }
          if s.installed[id] != nil || (s.modelStates[id] ?? .absent) != .absent {
            Button("删除") { deleting = true }.chip(p).disabled(!s.idle)
          }
          if (s.prefs.offlineID ?? .senseVoice) == id {
            Text("离线默认").chip(p, true)
          } else {
            Button("设为离线默认") { s.prefs.offlineID = id }.chip(p)
          }
        }
      }.confirmationDialog("删除本地 \(id.rawValue) 模型？", isPresented: $deleting) {
        Button("删除模型", role: .destructive) { s.manage(.remove, id) }
      }
      DisclosureGroup("下载源与本地适配器") {
        TextField(
          "HTTPS 镜像目录，留空使用固定版本",
          text: Binding(
            get: { s.mirror(id) ?? "" },
            set: { value in
              let url = value.isEmpty ? nil : value
              if id == .senseVoice {
                s.prefs.mirror = url
              } else {
                var mirrors = s.prefs.mirrors ?? [:]
                mirrors[id.rawValue] = url
                s.prefs.mirrors = mirrors
              }
            })
        ).speakeyInput(p).disabled(busy)
        HStack {
          Text(s.adapter(id) ?? "未选择本地适配器").lineLimit(1).truncationMode(.middle)
          Spacer()
          Button("选择可信程序…") {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            if panel.runModal() == .OK, let path = panel.url?.path {
              guard FileManager.default.isExecutableFile(atPath: path) else {
                s.notice = "请选择可执行的本地适配器"
                return
              }
              setAdapter(path)
            }
          }.chip(p)
          if s.adapter(id) != nil { Button("清除") { setAdapter(nil) }.chip(p) }
        }
        Text("适配器会收到录音。只选择可信、仅在本机运行的程序。").font(.caption)
      }
    }.font(.system(size: 12))
  }
  func setAdapter(_ path: String?) {
    if id == .senseVoice {
      s.prefs.adapterPath = path
    } else {
      var adapters = s.prefs.adapters ?? [:]
      adapters[id.rawValue] = path
      s.prefs.adapters = adapters
    }
  }
}

struct AudioSettings: View {
  @Bindable var s: Session
  @State private var all = false
  @State private var confirm = false
  @State private var cleaning = false
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("录音与播放").font(.headline)
      Toggle(
        "录音时自动暂停音乐，说完无缝续播",
        isOn: Binding(
          get: { s.prefs.pauseMusic ?? true }, set: { s.prefs.pauseMusic = $0 }))
      if s.prefs.pauseMusic != false {
        Text("无法确认播放状态或暂停失败时，暂时降低系统音量。").font(.caption).foregroundStyle(s.palette.sub)
      } else {
        Toggle("录音时降低系统音量", isOn: $s.prefs.duck)
      }
      Toggle(
        "精密触感提示音",
        isOn: Binding(
          get: { s.prefs.sounds ?? true },
          set: {
            s.prefs.sounds = $0
            if !$0 { s.sound.silence() }
          }))
      Divider()
      HStack {
        Toggle(
          "保留本地录音缓存",
          isOn: Binding(
            get: { s.prefs.keepRecordings ?? true }, set: { s.prefs.keepRecordings = $0 }))
        Spacer()
        Text("\(s.usage.count) 段 · " + s.usage.size).monospacedDigit()
      }
      Text("成功听写后在本机保留 WAV。关闭仅停止新增，清理不会删除文字、词库或统计。").font(.caption).foregroundStyle(s.palette.sub)
      HStack {
        Button("清理 7 天前录音") {
          all = false
          confirm = true
        }.chip(s.palette)
        Button("清理全部录音") {
          all = true
          confirm = true
        }.chip(s.palette)
      }.disabled(cleaning || !s.idle || s.usage.count == 0)
        .confirmationDialog(all ? "清理全部录音？" : "清理 7 天前录音？", isPresented: $confirm) {
          Button("确认清理", role: .destructive) {
            cleaning = true
            Task {
              defer { cleaning = false }
              do {
                let removed = try await s.archive.clear(
                  before: all ? nil : Date().addingTimeInterval(-604800))
                s.notice = "已清理 \(removed.count) 段录音，释放 " + removed.size
              } catch { s.notice = error.localizedDescription }
              await refresh()
            }
          }
        }
    }.card(s.palette).task { await refresh() }
  }
  func refresh() async {
    do { s.usage = try await s.archive.usage() } catch { s.notice = error.localizedDescription }
  }
}
