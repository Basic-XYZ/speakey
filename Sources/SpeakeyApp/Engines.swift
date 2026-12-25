import SpeakeyCore
import SwiftUI

extension Session {
  func refreshCredentials() async {
    let revision = credentialRevision
    let accounts =
      prefs.models.filter { $0.endpoint != nil }.map(\.account)
      + ["seed.apikey", "seed.id", "seed.token", "ali"]
    let store = keys
    async let local = LLMCorrectionClient.localModels()
    let found = await Task.detached { Set(accounts.filter(store.configured)) }.value
    let tags = await local
    guard !Task.isCancelled else { return }
    if revision == credentialRevision { configured = found } else { configured.formUnion(found) }
    ollamaModels = tags
  }
  func available(_ config: LLMProviderConfig) -> Bool {
    guard config.endpoint != nil,
      !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return false }
    if config.id == "Ollama" {
      return ollamaModels.contains(config.model) || ollamaModels.contains(config.model + ":latest")
    }
    return configured.contains(config.account)
  }
  func hasASR(_ type: SpeechService) -> Bool {
    type == .seed
      ? configured.contains("seed.apikey")
        || (configured.contains("seed.id") && configured.contains("seed.token"))
      : configured.contains("ali")
  }
}

struct Engines: View {
  @Bindable var s: Session
  var body: some View {
    ASRSettings(s: s).task { await s.refreshCredentials() }
    PolishSettings(s: s)
    PrivacyView(s: s)
    AudioSettings(s: s)
    OfflineSettings(s: s)
    UpdateSettings(s: s)
  }
}

private struct ProviderCard: View {
  let p: Palette, title: String, status: ProviderStatus, editing: Bool
  let action: () -> Void
  var body: some View {
    let active = status == .active
    let missing = status == .missing
    Button(action: action) {
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 4) {
          Text(title).font(.system(size: 13, weight: .bold)).lineLimit(1).minimumScaleFactor(0.78)
          Spacer(minLength: 0)
          if editing { Image(systemName: "pencil").font(.caption.bold()) }
        }
        Text((active ? (p.isMinimal ? "●  " : "★  ") : "") + status.rawValue).font(.caption.weight(.medium))
      }.padding(.horizontal, 11).padding(.vertical, 8)
        .foregroundStyle(active ? p.accentInk : missing ? p.sub : p.ink)
        .inkPanel(
          p, fill: active ? p.accent : p.input, radius: p.isMinimal ? 8 : 9,
          width: p.isMinimal ? (active ? 0 : 1) : (missing ? 1 : 1.8),
          offset: p.isMinimal ? 0 : (active ? 2 : 0),
          stroke: missing ? p.line.opacity(p.isMinimal ? 0.65 : 0.32) : p.line
        )
        .overlay {
          if editing {
            RoundedRectangle(cornerRadius: p.isMinimal ? 11 : 12).inset(by: -3).stroke(
              p.ink.opacity(p.isMinimal ? 0.55 : 1), lineWidth: p.isMinimal ? 1.2 : 1.4)
          }
        }.contentShape(Rectangle())
    }.buttonStyle(.plain).focusEffectDisabled()
  }
}

private struct ASRSettings: View {
  @Bindable var s: Session
  @State private var family: SpeechService?
  @State private var ali: SpeechService?
  var p: Palette { s.palette }
  var body: some View {
    let current = s.prefs.service
    let type: SpeechService =
      (family ?? current) == .seed ? .seed : (ali ?? (current == .qwen ? .qwen : .fun))
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("语音识别").font(.headline)
        Spacer()
        Text("音频发给主用服务 · 测速仅发送静音").font(.caption).foregroundStyle(p.sub)
      }
      HStack(spacing: 12) {
        ForEach([SpeechService.seed, .fun], id: \.self) { item in
          let active = (item == .seed) == (current == .seed)
          ProviderCard(
            p: p, title: item == .seed ? "火山引擎 · Seed-ASR 2.0" : "阿里云通义 · Fun-ASR / Qwen-ASR",
            status: !s.hasASR(item) ? .missing : active ? .active : .configured,
            editing: (item == .seed) == (type == .seed)
          ) { family = item }
        }
      }
      HStack {
        Text("编辑 · " + type.rawValue).bold()
        Spacer()
        if let time = s.asrTime[type] { Text("\(time) ms") }
        Button("测速") { s.probe(type) }.chip(p)
        Button(type == current && s.hasASR(type) ? "使用中" : "设为使用中") {
          s.prefs.service = type
        }.chip(p, type == current && s.hasASR(type)).disabled(!s.hasASR(type))
      }
      if type == .seed {
        SecretField(s: s, label: "API Key", account: VolcSeedASRClient.Slot.apiKey)
        DisclosureGroup("旧版凭据 · App ID + Token（未配置 API Key 时使用）") {
          VStack(spacing: 10) {
            SecretField(s: s, label: "App ID", account: VolcSeedASRClient.Slot.appID)
            SecretField(s: s, label: "Token", account: VolcSeedASRClient.Slot.token)
          }.padding(.top, 8)
        }.font(.caption.bold())
      } else {
        FormRow(title: "识别模型") {
          ForEach([SpeechService.fun, .qwen], id: \.self) { service in
            Button(service.rawValue) { ali = service }.chip(p, type == service)
          }
        }
        SecretField(s: s, label: "API Key", account: "ali")
        FormRow(title: "Workspace") {
          TextField("北京 Workspace ID（经典域名可留空）", text: $s.prefs.workspace).speakeyInput(p)
        }
        if type == .fun {
          FormRow(title: "热词表") {
            TextField("vocabulary_id（可选）", text: $s.prefs.vocabulary).speakeyInput(p)
          }
        }
      }
    }.card(p)
  }
}

private struct PolishSettings: View {
  @Bindable var s: Session
  @State private var selected: String?
  @State private var draft: String?
  var p: Palette { s.palette }
  var body: some View {
    let editing = s.prefs.models.first { $0.id == selected } ?? s.prefs.models[0]
    VStack(alignment: .leading, spacing: 13) {
      HStack {
        Text("纠偏与润色").font(.headline)
        Spacer()
        Toggle(
          "开启 AI 润色",
          isOn: Binding(
            get: { s.prefs.polishing },
            set: { enabled in
              if enabled && s.prefs.main.isEmpty {
                guard s.available(editing) else {
                  s.notice = "请先保存模型和密钥，或选择已配置的主用模型"
                  return
                }
                s.prefs.selectMain(editing.id)
              } else {
                s.prefs.polishEnabled = enabled
              }
            }))
      }
      HStack {
        menu(main: true)
        menu(main: false)
      }
      Text("首次保存完整配置会自动开启润色。识别文字和语境会发给主用，失败时才发给备选。")
        .font(.caption).foregroundStyle(p.sub)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 12)], spacing: 12) {
        ForEach(s.prefs.models) { model in
          ProviderCard(
            p: p, title: model.id, status: s.prefs.status(model.id, configured: s.available(model)),
            editing: model.id == editing.id
          ) { selected = model.id }
        }
      }
      ModelEditor(s: s, config: editing).id(editing.id)
      Divider()
      HStack {
        Toggle(
          "简单短句直接输出",
          isOn: Binding(
            get: { s.prefs.threshold > 0 },
            set: { s.prefs.threshold = $0 ? 25 : 0 }))
        if s.prefs.threshold > 0 {
          Spacer()
          Stepper("最多 \(s.prefs.threshold) 字", value: $s.prefs.threshold, in: 1...100)
        }
      }
      HStack {
        Text("润色排版风格").bold()
        Text(s.prefs.polishPrompt == PolishStyle.defaultPrompt ? "内置默认" : "已自定义覆盖")
          .font(.caption).foregroundStyle(p.sub)
        Spacer()
        Button("恢复内置默认") {
          draft = nil
          s.prefs.customPolishPrompt = nil
          s.notice = "已恢复内置默认"
        }.chip(p)
        Button("保存风格") {
          if let draft {
            let value = PolishStyle.effective(draft)
            s.prefs.customPolishPrompt = value == PolishStyle.defaultPrompt ? nil : value
          }
          draft = nil
          s.notice = "已保存润色风格"
        }.chip(p, true)
      }
      TextEditor(text: Binding(get: { draft ?? s.prefs.polishPrompt }, set: { draft = $0 }))
        .scrollContentBackground(.hidden).frame(height: 125).speakeyInput(p)
    }.card(p)
  }
  func menu(main: Bool) -> some View {
    let id = main ? s.prefs.main : s.prefs.backup
    let model = s.prefs.models.first { $0.id == id }?.model ?? ""
    return Menu {
      Button("未设置") { if main { s.prefs.selectMain("") } else { s.prefs.backup = "" } }
      ForEach(s.prefs.models.filter { main || $0.id != s.prefs.main }) { model in
        Button(model.id + " · " + model.model) {
          if main { s.prefs.selectMain(model.id) } else { s.prefs.backup = model.id }
        }.disabled(!s.available(model))
      }
    } label: {
      HStack {
        Text(main ? "当前主用" : "故障备选").foregroundStyle(p.sub)
        Text(id.isEmpty ? "未设置" : id + (model.isEmpty ? "" : " · " + model))
          .bold().lineLimit(1).truncationMode(.middle).help(id + " " + model)
        Spacer(minLength: 2)
        Image(systemName: "chevron.down")
      }.padding(10).inkPanel(p, fill: p.raised, radius: 9, width: 1.6, offset: 0)
    }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).focusEffectDisabled()
  }
}

private struct ModelEditor: View {
  let s: Session
  @State var config: LLMProviderConfig
  @State private var secret = ""
  var p: Palette { s.palette }
  var valid: Bool {
    config.endpoint != nil && !config.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }
  var body: some View {
    let saved = s.prefs.models.contains(config) && s.available(config)
    VStack(alignment: .leading, spacing: 9) {
      HStack {
        Text("编辑 · " + config.id).bold()
        Spacer()
        if saved, let ms = s.llmTime[config.id] { Text("\(ms) ms") }
        Button("设为使用中") { s.prefs.selectMain(config.id) }.chip(p)
          .disabled(!saved || (s.prefs.polishing && s.prefs.main == config.id))
        Button("设为备选") { s.prefs.backup = config.id }.chip(p).disabled(
          !saved || config.id == s.prefs.main)
        Button("测速") {
          let target = config
          let ticket = s.llmTickets.begin(target.id)
          Task {
            do {
              let time = try await LLMCorrectionClient().probe(target)
              guard s.llmTickets.isCurrent(ticket, for: target.id) else { return }
              if s.prefs.models.contains(target) { s.llmTime[target.id] = time }
              s.notice = "已连接 · " + target.id
              if target.id == "Ollama" { s.ollamaModels.insert(target.model) }
            } catch {
              guard s.llmTickets.isCurrent(ticket, for: target.id) else { return }
              s.llmTime[target.id] = nil
              s.notice = error.localizedDescription
            }
          }
        }.chip(p).disabled(!valid || !secret.isEmpty)
      }
      if config.id == "自定义中转站" {
        FormRow(title: "协议") {
          ForEach(Wire.allCases, id: \.self) { wire in
            Button(wire.rawValue) { config.wire = wire }.chip(p, config.wire == wire)
          }
        }
        FormRow(title: "Base URL") {
          TextField("https://…/v1", text: $config.base).speakeyInput(p).onChange(of: config.base) {
            secret = ""
          }
        }
      }
      FormRow(title: "Model ID") {
        TextField("完整模型或推理接入点 ID", text: $config.model).speakeyInput(p)
      }
      HStack {
        if config.id != "Ollama" {
          FormRow(title: "API Key") {
            SecureField("仅保存在本机专属凭据文件 · 留空保留原值", text: $secret).speakeyInput(p)
          }
        } else {
          Text("本机 Ollama · 仅使用已安装的模型").foregroundStyle(p.sub)
          Spacer()
        }
        Button("保存配置") { save() }.chip(p, true).disabled(!valid)
      }
    }
  }
  func save() {
    let key = secret.trimmingCharacters(in: .whitespacesAndNewlines)
    do {
      if !key.isEmpty {
        try s.keys.set(config.account, key)
        s.credentialRevision += 1
        s.configured.insert(config.account)
        secret = ""
      }
      let ready = s.available(config)
      if !ready && (config.id == s.prefs.main || config.id == s.prefs.backup) {
        s.notice = "当前主备模型仍在使用，请先补全新配置"
        return
      }
      let activate = ready && s.prefs.main.isEmpty
      s.prefs.saved(config, configured: ready)
      s.llmTickets.invalidate()
      s.llmTime[config.id] = nil
      s.notice =
        activate
        ? "已开启 AI 润色 · " + config.id
        : ready ? "配置已保存" : (config.id == "Ollama" ? "已保存，请确认本机模型可用" : "已保存模型，请补充 API Key")
    } catch { s.notice = error.localizedDescription }
  }
}

private struct SecretField: View {
  let s: Session, label: String, account: String
  @State var secret = ""
  var body: some View {
    FormRow(title: label) {
      SecureField("仅保存在本机专属凭据文件 · 留空保留原值", text: $secret).speakeyInput(s.palette)
      Button("保存") {
        do {
          try s.keys.set(account, secret.trimmingCharacters(in: .whitespacesAndNewlines))
          s.credentialRevision += 1
          s.asrTickets.invalidate()
          s.asrTime = [:]
          s.configured.insert(account)
          secret = ""
          s.notice = label + " 已保存"
        } catch { s.notice = error.localizedDescription }
      }.chip(s.palette, true).disabled(
        secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
  }
}
