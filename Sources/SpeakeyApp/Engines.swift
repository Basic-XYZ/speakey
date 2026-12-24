import SpeakeyCore
import SwiftUI

struct Engines: View {
  @Bindable var s: Session
  @State var selected = 0
  var p: Palette { s.palette }
  var body: some View {
    PrivacyView(s: s)
    Text("语音识别").font(.headline)
    Text("试说时音频会发送到主用服务。测速发送静音片段，显示完整往返耗时。").font(.caption).foregroundStyle(p.sub)
    ForEach([SpeechService.seed, .fun], id: \.self) { family in
      let type = family == .seed ? family : (s.prefs.service == .qwen ? SpeechService.qwen : .fun)
      VStack(alignment: .leading, spacing: 12) {
        HStack {
          Text(type == .seed ? "火山引擎  Seed-ASR 2.0" : "阿里云通义  Fun-ASR / Qwen-ASR").bold()
          Spacer()
          if let time = s.asrTime[type] { Text("\(time) ms").foregroundStyle(p.sub) }
          Button("测速") { s.probe(type) }.chip(p)
          Button(type == s.prefs.service ? "主用" : "设为主用") { s.prefs.service = type }.chip(
            p, type == s.prefs.service)
        }
        if type == s.prefs.service {
          if type == .seed {
            SecretField(s: s, label: "App ID", account: "seed.id")
            SecretField(s: s, label: "Token", account: "seed.token")
            Text("自动使用已确认的场景词库").font(.caption).foregroundStyle(p.sub)
          } else {
            Picker("识别模型", selection: $s.prefs.service) {
              Text("Fun-ASR").tag(SpeechService.fun)
              Text("Qwen-ASR").tag(SpeechService.qwen)
            }.pickerStyle(.segmented)
            SecretField(s: s, label: "API Key", account: "ali")
            TextField("北京 Workspace ID（经典域名可留空）", text: $s.prefs.workspace)
            if type == .fun {
              TextField("热词表 vocabulary_id（可选）", text: $s.prefs.vocabulary)
            } else {
              Text("识别后在本机应用已确认的错词映射").foregroundStyle(p.sub)
            }
          }
        }
      }.card(p)
    }
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("SenseVoice · 本地").bold()
        Spacer()
        Text(s.prefs.download ? "已登记需求 · M3 开放下载" : "未安装 · M3 开放").foregroundStyle(p.sub)
      }
      Toggle("按需下载", isOn: $s.prefs.download)
      Toggle("断网自动接管（安装后生效）", isOn: $s.prefs.automatic)
      Toggle("录音时降低系统音量", isOn: $s.prefs.duck)
    }.toggleStyle(.switch).card(p)
    Text("纠偏与润色").font(.headline)
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Picker("主用", selection: $s.prefs.main) {
          Text("关闭").tag("")
          ForEach(s.prefs.models) { Text($0.id).tag($0.id) }
        }.onChange(of: s.prefs.main) { if s.prefs.backup == s.prefs.main { s.prefs.backup = "" } }
        Picker("故障转移", selection: $s.prefs.backup) {
          Text("关闭").tag("")
          ForEach(s.prefs.models.filter { $0.id != s.prefs.main }) { Text($0.id).tag($0.id) }
        }
      }
      Text("启用后，识别文本会发给主用模型，失败时发给已选备用模型。").font(.caption).foregroundStyle(p.sub)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 118))], spacing: 10) {
        ForEach(s.prefs.models.indices, id: \.self) { i in
          Button {
            selected = i
          } label: {
            Text(s.prefs.models[i].id).frame(maxWidth: .infinity).padding(10).foregroundStyle(
              i == selected ? p.accent : p.sub
            ).background(p.raised, in: RoundedRectangle(cornerRadius: 9)).overlay(
              RoundedRectangle(cornerRadius: 9).stroke(i == selected ? p.accent : p.line))
          }
        }
      }
      ModelEditor(s: s, config: $s.prefs.models[selected]).id(selected)
      Toggle(
        "短句无口癖时直接输出",
        isOn: Binding(get: { s.prefs.threshold > 0 }, set: { s.prefs.threshold = $0 ? 25 : 0 })
      ).toggleStyle(.switch)
      if s.prefs.threshold > 0 {
        Stepper("最多 \(s.prefs.threshold) 字 · 跳过润色", value: $s.prefs.threshold, in: 1...100)
      }
    }.card(p)
  }
}
struct ModelEditor: View {
  let s: Session
  @Binding var config: LLMProviderConfig
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(config.id).bold()
        Spacer()
        if let ms = s.llmTime[config.id] { Text("\(ms) ms") }
        Button("测速") {
          let target = config
          Task {
            do { s.llmTime[target.id] = try await LLMCorrectionClient().probe(target) } catch {
              s.llmTime[target.id] = nil
              s.notice = error.localizedDescription
            }
          }
        }.chip(s.palette)
      }
      Picker("协议", selection: $config.wire) {
        ForEach(Wire.allCases, id: \.self) { Text($0.rawValue) }
      }.disabled(config.id != "自定义中转站")
      LabeledContent("Base URL") {
        TextField("https://…/v1", text: $config.base).disabled(config.id != "自定义中转站")
      }
      LabeledContent("Model ID") { TextField("传入完整模型或推理接入点 ID", text: $config.model) }
      SecretField(s: s, label: "API Key", account: config.account).id(config.account).disabled(
        config.endpoint == nil)
      if config.endpoint == nil {
        Text("请填入含版本路径的 HTTPS 地址，本机可使用 HTTP。").foregroundStyle(s.palette.sub)
      }
    }
  }
}
struct SecretField: View {
  let s: Session, label: String, account: String
  @State var secret = ""
  var body: some View {
    HStack {
      Text(label).frame(width: 66, alignment: .leading)
      SecureField("仅存入 macOS 钥匙串 · 留空保留原值", text: $secret)
      Button("保存") {
        do {
          try s.keys.set(account, secret)
          secret = ""
          s.notice = label + " 已保存"
        } catch { s.notice = error.localizedDescription }
      }.disabled(secret.isEmpty)
    }
  }
}
