import SpeakeyCore
import SwiftUI

struct Lexicon: View {
  @Bindable var s: Session
  let wide: Bool
  @State private var showingAdd = false
  @State private var saved: SaveBatchResult?
  @State var order = Order.hot
  var p: Palette { s.palette }
  private func reportSaved() {
    guard let saved else { return }
    self.saved = nil
    if saved.added == 0 {
      s.notice = "词条已存在，未重复添加"
    } else if saved.skipped == 0 {
      s.notice = "已添加 \(saved.added) 条词条"
    } else {
      s.notice = "已添加 \(saved.added) 条，跳过 \(saved.skipped) 条重复"
    }
  }
  var body: some View {
    let rows = order.sorted(s.terms)
    let peak = max(1, rows.map(\.hits).max() ?? 1)
    HStack {
      ForEach(Order.allCases, id: \.self) { item in
        Button(item.rawValue) { order = item }.chip(p, item == order)
      }
      Spacer()
      Text("\(rows.count) 条").foregroundStyle(p.sub)
      Button("＋ 添加词条") { showingAdd = true }.chip(p, true).disabled(!s.ready)
    }.sheet(isPresented: $showingAdd, onDismiss: reportSaved) {
      ManualTermSheet(s: s) { result in
        saved = result
        order = .latest
      }
    }
    if rows.isEmpty {
      EmptyGuide(
        title: order == .pending ? "暂无待确认候选" : "从第一个专词开始",
        detail: order == .pending ? "听写后手动改过的词，会在这里等你确认。" : "点击右上角「＋ 添加词条」，添加人名、产品名或常用术语。", p: p)
    } else {
      LazyVGrid(
        columns: Array(repeating: GridItem(.flexible(), spacing: 20), count: wide ? 2 : 1),
        spacing: 0
      ) {
        ForEach(Array(rows.enumerated()), id: \.element.id) { i, term in
          HStack(spacing: 6) {
            Text(String(format: "%02d", i + 1)).font(.system(.caption, design: .monospaced).bold())
              .foregroundStyle(i < 3 && order == .hot ? p.accentInk : p.sub).frame(
                width: 25, height: 22
              )
              .background(
                i < 3 && order == .hot ? p.accent : Color.clear,
                in: RoundedRectangle(cornerRadius: 3)
              )
            Text(term.label).lineLimit(1).help(term.label)
            Spacer()
            Text(term.scope.rawValue).font(.system(size: 10, weight: .medium, design: .monospaced))
              .foregroundStyle(p.sub).padding(4).background(
                p.raised, in: RoundedRectangle(cornerRadius: 4))
            if term.pending {
              Button("确认") {
                s.resolve(term, confirm: true)
                order = .latest
              }.chip(p, true)
            }
            if !term.pending {
              Meter(ratio: Double(term.hits) / Double(peak), p: p)
                .frame(width: 42)
              Text("\(term.hits)次").monospacedDigit().font(.caption).foregroundStyle(p.sub)
            }
            Button {
              s.resolve(term, confirm: false)
            } label: {
              Image(systemName: "trash").font(.system(size: 12, weight: .semibold)).frame(
                width: 24, height: 26
              ).contentShape(Rectangle())
            }.disabled(!s.idle).help("删除词条").accessibilityLabel("删除 " + term.label)
          }.frame(height: 36).overlay(alignment: .bottom) {
            Rectangle().fill(p.line.opacity(0.52)).frame(height: 1)
          }
        }
      }.card(p)
    }
    DisclosureGroup("场景风格") {
      HStack {
        ForEach(s.styles, id: \.scope) { item in
          StyleEditor(s: s, style: item).id(
            item.deepContextEnabled.description + item.scope.rawValue)
        }
      }.padding(.top, 10)
    }.card(p)
  }
}
struct ManualTermSheet: View {
  let s: Session
  @State var correct = ""
  @State var wrong = ""
  let onSaved: (SaveBatchResult) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var saving = false
  @State private var failure = ""
  private var p: Palette { s.palette }

  var body: some View {
    let entries = Term.manualEntries(correct: correct, wrong: wrong)
    VStack(alignment: .leading, spacing: 18) {
      HStack(spacing: 12) {
        Text("添加词条").font(.system(size: 23, weight: .black))
        InkStamp(title: "LEXICON", p: p)
      }
      VStack(alignment: .leading, spacing: 8) {
        Text("正确的词").bold()
        TextField("例如：SwiftUI、Claude、快语", text: $correct).speakeyInput(p).accessibilityLabel("正确的词")
      }
      VStack(alignment: .leading, spacing: 8) {
        Text("错误的词（选填，支持逗号分隔）").bold()
        TextField("例如：思微夫特, 思威夫特，斯威夫特", text: $wrong).speakeyInput(p).accessibilityLabel("错误的词，选填")
        Text("留空则作为专词加入；填写多个错词时用中英文逗号分隔，将分别生成替换规则。")
          .font(.callout).foregroundStyle(p.sub).lineSpacing(3).fixedSize(
            horizontal: false, vertical: true)
      }
      VStack(alignment: .leading, spacing: 9) {
        HStack {
          Text("词条预览").bold()
          Spacer()
          Text("\(entries.count) 条").font(.caption.bold()).foregroundStyle(p.sub)
        }
        if entries.isEmpty {
          Text("填写正确的词后，在这里查看预览").foregroundStyle(p.sub).frame(height: 72)
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
              ForEach(entries.indices, id: \.self) { i in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                  if let source = entries[i].source {
                    Text(source).foregroundStyle(p.sub)
                    Image(systemName: "arrow.right").font(.caption.bold())
                  }
                  Text(entries[i].word).bold()
                }.fixedSize(horizontal: false, vertical: true)
              }
            }.frame(maxWidth: .infinity, alignment: .leading)
          }.frame(height: 72)
        }
      }.card(p)
      if !failure.isEmpty { Text(failure).font(.callout.bold()) }
      HStack(spacing: 12) {
        Spacer()
        Button("取消") { dismiss() }.chip(p).keyboardShortcut(.cancelAction)
        Button(saving ? "添加中…" : "确认添加") { submit() }
          .chip(p, true).keyboardShortcut(.defaultAction).disabled(entries.isEmpty)
      }
    }.onSubmit { submit() }
      .disabled(saving).interactiveDismissDisabled(saving)
      .padding(26).frame(width: 464)
      .background { ThemePaper(p: p).ignoresSafeArea() }
      .foregroundStyle(p.ink).tint(p.accent).focusEffectDisabled()
      .preferredColorScheme(s.prefs.lightAppearance ? .light : .dark)
  }

  private func submit() {
    let entries = Term.manualEntries(correct: correct, wrong: wrong)
    guard !saving, !entries.isEmpty else { return }
    saving = true
    failure = ""
    Task {
      do {
        let result = try await s.saveManual(entries)
        onSaved(result)
        dismiss()
      } catch {
        failure = error.localizedDescription
        saving = false
      }
    }
  }
}

private struct EmptyGuide: View {
  let title: String, detail: String, p: Palette
  var body: some View {
    VStack(spacing: 14) {
      InkStamp(title: "START!", p: p)
      Text(title).font(.title3.bold())
      Text(detail).foregroundStyle(p.sub)
    }.frame(maxWidth: .infinity).padding(.vertical, 36).card(p)
  }
}

private enum HistoryFilter: Hashable {
  case all, corrected
  case app(String)
  var name: String {
    switch self {
    case .all: "全部"
    case .corrected: "已纠偏"
    case .app(let name): name
    }
  }
  var application: String? { if case .app(let name) = self { name } else { nil } }
}

struct History: View {
  let s: Session
  @State private var query = ""
  @State private var filter = HistoryFilter.all
  @State private var names = [String]()
  @State private var loaded = [Record]()
  @State private var limit = 50
  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if names.isEmpty {
        let action = s.prefs.effectiveTriggerMode == .toggle ? "按一下 " : "按住 "
        EmptyGuide(
          title: "还没有语音记录", detail: action + s.prefs.keyName + " 说出第一句，或在首屏点击麦克风试说。", p: s.palette)
      } else {
        HStack {
          Image(systemName: "magnifyingglass")
          TextField("搜索原话或纠偏结果", text: $query).speakeyInput(s.palette)
          Text("本地记录").foregroundStyle(s.palette.sub)
        }.card(s.palette)
        ScrollView(.horizontal, showsIndicators: false) {
          HStack {
            ForEach([HistoryFilter.all, .corrected] + names.map(HistoryFilter.app), id: \.self) {
              item in
              Button(item.name) { filter = item }.chip(s.palette, filter == item)
            }
          }.padding(4)
        }
        if loaded.isEmpty { Text("没有符合条件的记录").card(s.palette) }
        LazyVStack(spacing: 14) {
          ForEach(loaded.prefix(limit)) { record in HistoryRow(s: s, item: record) }
          if loaded.count > limit { Button("加载更多") { limit += 50 }.chip(s.palette) }
        }
      }
    }.onChange(of: query) { limit = 50 }.onChange(of: filter) { limit = 50 }
      .task(id: s.recordVersion) {
        do {
          let apps = try await s.database?.applicationNames() ?? []
          if !Task.isCancelled { names = apps }
        } catch { s.notice = error.localizedDescription }
      }
      .task(id: HistoryQuery(query: query, filter: filter, limit: limit, version: s.recordVersion))
    {
      do {
        let values =
          try await s.database?.history(
            query: query, appName: filter.application, corrected: filter == .corrected,
            limit: limit + 1) ?? []
        if !Task.isCancelled { loaded = values }
      } catch { s.notice = error.localizedDescription }
    }
  }
}
private struct HistoryQuery: Equatable {
  let query: String, filter: HistoryFilter, limit: Int, version: Int
}
struct HistoryRow: View {
  let s: Session, item: Record
  @State var hover = false
  @State var diff = false
  @State var hasAudio = false
  var body: some View {
    let busyRetry = s.retranscribing.contains(item.id)
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(item.appName + "  ·  " + item.date.formatted(date: .omitted, time: .shortened))
          .font(.caption.monospaced()).foregroundStyle(s.palette.sub)
        if item.pendingAudio {
          Text("已保全录音").font(.caption2.bold()).padding(.horizontal, 6).padding(.vertical, 2)
            .background(s.palette.highlight.opacity(0.25), in: RoundedRectangle(cornerRadius: 4))
        }
        Spacer()
        if item.pendingAudio {
          Button(busyRetry ? "转写中…" : "重新转写") {
            s.retryTranscribe(item)
          }.chip(s.palette, true).disabled(busyRetry)
        } else if hover {
          Button("复制") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.result, forType: .string)
            s.notice = "已复制"
          }
          Button("对比") { diff.toggle() }
          if hasAudio {
            Button(busyRetry ? "转写中…" : "重转音频") {
              s.retryTranscribe(item)
            }.disabled(busyRetry)
          }
          Button("重润色") { s.repolish(item) }.disabled(s.repolishing.contains(item.id))
          Button("错词入库") {
            let pair = item.fixes.first(where: { fix in
              !s.terms.contains(where: { $0.id == fix.id })
            }).flatMap {
              Term($0.source + " -> " + $0.word, item.scope, pending: true)
            }
            guard
              var term = pair
                ?? PassiveLearner.candidate(item.raw, item.result, scope: item.scope)
            else {
              s.notice = "没有可提取的局部替换词"
              return
            }
            term.origin = .manual
            let candidate = term
            s.mutate { try await $0.save(candidate) }
          }
        }
      }.frame(height: 24)
      if !item.fixes.isEmpty {
        Text(item.fixes.map { $0.source + " → " + $0.word }.joined(separator: " · ")).font(.caption)
          .foregroundStyle(s.palette.ink)
      }
      if diff { Text(item.raw).strikethrough().foregroundStyle(s.palette.sub) }
      Text(item.result).textSelection(.enabled)
    }.card(s.palette).onHover { hover = $0 }
      .task(id: item.id) {
        hasAudio = await s.archive.exists(id: item.id)
      }
  }
}
