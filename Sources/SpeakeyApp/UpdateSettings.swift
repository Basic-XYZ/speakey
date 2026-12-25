import AppKit
import SpeakeyCore
import SwiftUI

extension Session {
  var currentAppVersion: SemanticVersion { UpdateRepository.currentVersion() }

  var effectiveUpdateRepo: String? {
    UpdateRepository.normalized(prefs.updateRepo) ?? UpdateRepository.bundled()
  }

  var hasActionableUpdate: Bool {
    switch updateState {
    case .available, .readyToInstall, .downloading, .verifying:
      return true
    default:
      return false
    }
  }

  var updateMenuTitle: String {
    switch updateState {
    case .readyToInstall(let m, _): "重启更新至 v\(m.version)"
    case .available(let m): "发现新版本 v\(m.version)…"
    case .downloading(let m, let p): "正在下载 v\(m.version)（\(Int(p * 100))%）"
    case .verifying(let m): "正在校验 v\(m.version)…"
    case .checking: "正在检查更新…"
    default: "检查更新…"
    }
  }

  func startAutoUpdateSchedulerIfNeeded() {
    guard NSApp.activationPolicy() != .prohibited else { return }
    updateScheduleTask?.cancel()
    updateScheduleTask = Task { @MainActor [weak self] in
      // Wait briefly after launch so dictation startup stays instant.
      do { try await Task.sleep(for: .seconds(4)) } catch { return }
      while !Task.isCancelled {
        guard let self else { return }
        if self.prefs.effectiveAutoUpdate, self.effectiveUpdateRepo != nil {
          await self.checkForUpdates(manual: false)
        }
        do { try await Task.sleep(for: .seconds(12 * 3600)) } catch { return }
      }
    }
  }

  func checkForUpdates(manual: Bool) async {
    guard let repo = effectiveUpdateRepo else {
      updateState = .unconfigured
      if manual {
        notice = "尚未配置 GitHub 发布仓库，请在「引擎与模型 → 软件更新」填入 owner/repo"
      }
      return
    }
    if case .checking = updateState { return }
    if case .downloading = updateState { return }
    if case .verifying = updateState { return }
    if case .installing = updateState { return }

    updateTask?.cancel()
    updateState = .checking

    let current = currentAppVersion
    let service = updater
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let manifest = try await service.fetchLatestRelease(repo: repo, currentVersion: current)
        guard !Task.isCancelled else { return }
        if manifest.version <= current {
          self.updateState = .upToDate(Date())
          if manual { self.notice = "当前已是最新版本 v\(current)" }
          return
        }
        if !manual, self.prefs.skippedVersion == manifest.version.description {
          self.updateState = .upToDate(Date())
          return
        }
        self.updateState = .available(manifest)
        if manual {
          self.notice = "发现新版本 v\(manifest.version)"
        }
        if self.prefs.effectiveAutoUpdate, manifest.canAutoDownload {
          await self.downloadUpdate(manifest, manual: manual)
        }
      } catch is CancellationError {
        return
      } catch {
        self.updateState = .failed(error.localizedDescription)
        if manual { self.notice = error.localizedDescription }
      }
    }
    updateTask = task
    await task.value
  }

  func downloadUpdate(_ manifest: ReleaseManifest, manual: Bool) async {
    guard manifest.canAutoDownload else {
      NSWorkspace.shared.open(manifest.htmlURL)
      return
    }
    updateState = .downloading(manifest, progress: 0)
    let service = updater
    do {
      let staged = try await service.downloadAndVerify(manifest: manifest) { [weak self] progress in
        Task { @MainActor [weak self] in
          guard let self else { return }
          if progress >= 1.0 {
            self.updateState = .verifying(manifest)
          } else {
            self.updateState = .downloading(manifest, progress: progress)
          }
        }
      }
      guard !Task.isCancelled else { return }
      updateState = .readyToInstall(manifest, stagedDMG: staged)
      if manual {
        notice = "v\(manifest.version) 已校验就绪，可随时点击重启更新"
      }
    } catch is CancellationError {
      return
    } catch {
      updateState = .failed(error.localizedDescription)
      if manual { notice = error.localizedDescription }
    }
  }

  func installReadyUpdate() {
    guard case .readyToInstall(let manifest, let stagedDMG) = updateState else { return }
    guard idle else {
      notice = "请等待当前听写完成后再重启更新"
      return
    }
    updateState = .installing(manifest)
    do {
      try UpdateService.launchAtomicReplaceHelper(
        stagedDMG: stagedDMG,
        targetBundleURL: Bundle.main.bundleURL,
        currentPID: ProcessInfo.processInfo.processIdentifier
      )
      shutdownSafely()
      NSApp.terminate(nil)
    } catch {
      updateState = .failed(error.localizedDescription)
      notice = error.localizedDescription
    }
  }

  func skipUpdate(_ manifest: ReleaseManifest) {
    prefs.skippedVersion = manifest.version.description
    updateState = .upToDate(Date())
    notice = "已忽略 v\(manifest.version)，仍可随时手动检查更新"
  }
}

struct UpdateBanner: View {
  let s: Session
  private var p: Palette { s.palette }

  var body: some View {
    switch s.updateState {
    case .readyToInstall(let m, let dmg):
      HStack(spacing: 10) {
        Image(systemName: "arrow.down.circle.fill").font(.headline)
        VStack(alignment: .leading, spacing: 2) {
          Text("新版本 v\(m.version.description) 已下载并校验完成").font(.subheadline.bold())
          Text("点击立即重启覆盖安装，现有设置、词库与历史记录保持不变").font(.caption).foregroundStyle(p.sub)
        }
        Spacer()
        Button("立即重启更新") { s.installReadyUpdate() }.chip(p, true).disabled(!s.idle)
        Button("安装包") { NSWorkspace.shared.activateFileViewerSelecting([dmg]) }.chip(p)
        Button("稍后") { s.skipUpdate(m) }.chip(p)
      }.card(p)
    case .available(let m):
      HStack(spacing: 10) {
        Image(systemName: "sparkles").font(.headline)
        VStack(alignment: .leading, spacing: 2) {
          Text("发现新版本 v\(m.version.description)").font(.subheadline.bold())
          Text(m.notes.isEmpty ? "发布页包含新版安装包与更新说明" : m.notes)
            .font(.caption).foregroundStyle(p.sub).lineLimit(1)
        }
        Spacer()
        if m.canAutoDownload {
          Button("下载并校验") { Task { await s.downloadUpdate(m, manual: true) } }.chip(p, true)
        } else {
          Button("打开发布页 ↗") { NSWorkspace.shared.open(m.htmlURL) }.chip(p, true)
        }
        Button("忽略") { s.skipUpdate(m) }.chip(p)
      }.card(p)
    case .downloading(let m, let progress):
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          Label("正在下载新版本 v\(m.version.description)", systemImage: "arrow.down.circle").font(.subheadline.bold())
          Spacer()
          Text("\(Int(progress * 100))%").font(.caption.bold()).monospacedDigit()
        }
        Meter(ratio: progress, p: p, height: 8)
      }.card(p)
    case .verifying(let m):
      HStack(spacing: 10) {
        Image(systemName: "checkmark.shield").font(.headline)
        Text("正在校验 v\(m.version.description) 的 SHA-256 与应用签名…").font(.subheadline.bold())
        Spacer()
      }.card(p)
    default:
      EmptyView()
    }
  }
}

struct UpdateSettings: View {
  @Bindable var s: Session
  @State private var repoDraft: String?
  @State private var showRepoConfig = false
  private var p: Palette { s.palette }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("软件更新").font(.headline)
        Spacer()
        Text("当前版本 v\(s.currentAppVersion.description)").font(.caption).foregroundStyle(p.sub)
      }

      Toggle(
        "自动检查并后台下载更新",
        isOn: Binding(
          get: { s.prefs.effectiveAutoUpdate },
          set: { enabled in
            s.prefs.autoUpdateEnabled = enabled
            if enabled {
              s.startAutoUpdateSchedulerIfNeeded()
              s.notice = "已开启自动更新检查"
            } else {
              s.notice = "已关闭自动更新，可随时手动点击检查"
            }
          }
        )
      )
      Text("开启后每 12 小时静默检查 GitHub Releases；发现新版且通过 SHA-256 与签名校验后，提示你一键重启覆盖安装。")
        .font(.caption).foregroundStyle(p.sub)

      HStack(spacing: 10) {
        statusText
        Spacer()
        actionButtons
      }

      if case .downloading(_, let progress) = s.updateState {
        Meter(ratio: progress, p: p, height: 8)
      }

      if let notes = releaseNotes, !notes.isEmpty {
        Text(notes)
          .font(.caption)
          .foregroundStyle(p.sub)
          .lineLimit(4)
          .padding(10)
          .frame(maxWidth: .infinity, alignment: .leading)
          .inkPanel(p, fill: p.raised, radius: 8, width: 1, offset: 0)
      }

      DisclosureGroup(
        s.effectiveUpdateRepo.map { "发布源 · \($0)" } ?? "发布源 · 尚未配置 GitHub 仓库",
        isExpanded: $showRepoConfig
      ) {
        VStack(alignment: .leading, spacing: 8) {
          FormRow(title: "GitHub 仓库") {
            TextField(
              "例如：yourname/Speakey",
              text: Binding(
                get: { repoDraft ?? s.prefs.updateRepo ?? UpdateRepository.bundled() ?? "" },
                set: { repoDraft = $0 }
              )
            ).speakeyInput(p)
          }
          HStack {
            Text("支持填写 owner/repo 或完整 GitHub 仓库链接，留空则恢复构建内置源。")
              .font(.caption).foregroundStyle(p.sub)
            Spacer()
            Button("保存发布源") {
              let raw = (repoDraft ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
              if raw.isEmpty {
                s.prefs.updateRepo = nil
                repoDraft = nil
                s.notice = "已恢复默认发布源"
              } else if let clean = UpdateRepository.normalized(raw) {
                s.prefs.updateRepo = clean
                repoDraft = nil
                s.notice = "已保存更新源：\(clean)"
                Task { await s.checkForUpdates(manual: true) }
              } else {
                s.notice = "仓库格式应为 owner/repo"
              }
            }.chip(p, true)
          }
        }.padding(.top, 8)
      }.font(.caption.bold())
    }.card(p)
  }

  private var releaseNotes: String? {
    switch s.updateState {
    case .available(let m), .downloading(let m, _), .verifying(let m), .readyToInstall(let m, _):
      return m.notes
    default:
      return nil
    }
  }

  @ViewBuilder private var statusText: some View {
    switch s.updateState {
    case .idle:
      Text(s.effectiveUpdateRepo == nil ? "尚未配置发布源仓库" : "点击检查是否有新版本").font(.caption).foregroundStyle(p.sub)
    case .unconfigured:
      Text("尚未配置 GitHub 仓库（owner/repo）").font(.caption).foregroundStyle(p.sub)
    case .checking:
      Text("正在连接 GitHub Releases 检查更新…").font(.caption).foregroundStyle(p.sub)
    case .upToDate(let at):
      Text("已是最新版本 · 检查于 \(at.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(p.sub)
    case .available(let m):
      Text("发现新版本 v\(m.version.description)").font(.caption.bold())
    case .downloading(let m, let progress):
      Text("正在下载 v\(m.version.description)（\(Int(progress * 100))%）").font(.caption.bold()).monospacedDigit()
    case .verifying(let m):
      Text("正在校验 v\(m.version.description) 的 SHA-256 与签名…").font(.caption.bold())
    case .readyToInstall(let m, _):
      Text("v\(m.version.description) 已校验就绪，可重启安装").font(.caption.bold())
    case .installing(let m):
      Text("正在重启并安装 v\(m.version.description)…").font(.caption.bold())
    case .failed(let message):
      Text(message).font(.caption).foregroundStyle(p.sub).lineLimit(2)
    }
  }

  @ViewBuilder private var actionButtons: some View {
    switch s.updateState {
    case .readyToInstall(let m, _):
      Button("查看说明 ↗") { NSWorkspace.shared.open(m.htmlURL) }.chip(p)
      Button("立即重启更新") { s.installReadyUpdate() }.chip(p, true).disabled(!s.idle)
    case .available(let m):
      Button("打开发布页 ↗") { NSWorkspace.shared.open(m.htmlURL) }.chip(p)
      if m.canAutoDownload {
        Button("下载并校验") { Task { await s.downloadUpdate(m, manual: true) } }.chip(p, true)
      }
    case .checking, .downloading, .verifying, .installing:
      Button("检查中…") {}.chip(p).disabled(true)
    default:
      Button("立即检查更新") { Task { await s.checkForUpdates(manual: true) } }.chip(p, true)
    }
  }
}
