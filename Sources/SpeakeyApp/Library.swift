import SpeakeyCore
import SwiftUI

struct Lexicon: View {
  @Bindable var s: Session
  let wide: Bool
  @State var input = ""
  @State var order = Order.hot
  var p: Palette { s.palette }
  func add() {
    guard let term = Term(input, .ALL) else {
      s.notice = "请填写词条，或输入 错词 -> 正词"
      return
    }
    s.mutate { try await $0.save(term) }
    input = ""
    order = .latest
    s.notice = ""
  }
  var body: some View {
    let rows = order.sorted(s.terms)
    let peak = max(1, rows.map(\.hits).max() ?? 1)
    HStack {
      TextField("常用词，或 错词 -> 正词", text: $input).speakeyInput(p).onSubmit(add)
      Button("＋ 添加", action: add).chip(p, true)
    }.card(p)
    HStack {
      ForEach(Order.allCases, id: \.self) { item in
        Button(item.rawValue) { order = item }.chip(p, item == order)
      }
      Spacer()
      Text("\(rows.count) 条").foregroundStyle(p.sub)
    }
    if rows.isEmpty {
      EmptyGuide(
        title: order == .pending ? "暂无待确认候选" : "从第一个专词开始",
        detail: order == .pending ? "听写后手动改过的词，会在这里等你确认。" : "在上方添加人名、产品名或常用术语，所有应用都能用。", p: p)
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
        EmptyGuide(
          title: "还没有语音记录", detail: "按住 " + s.prefs.keyName + " 说出第一句，或在首屏点击麦克风试说。", p: s.palette)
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
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(item.appName + "  ·  " + item.date.formatted(date: .omitted, time: .shortened))
          .font(.caption.monospaced()).foregroundStyle(s.palette.sub)
        Spacer()
        if hover {
          Button("复制") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.result, forType: .string)
            s.notice = "已复制"
          }
          Button("对比") { diff.toggle() }
          Button("重润色") { s.repolish(item) }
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
      }.frame(height: 20)
      if !item.fixes.isEmpty {
        Text(item.fixes.map { $0.source + " → " + $0.word }.joined(separator: " · ")).font(.caption)
          .foregroundStyle(s.palette.ink)
      }
      if diff { Text(item.raw).strikethrough().foregroundStyle(s.palette.sub) }
      Text(item.result).textSelection(.enabled)
    }.card(s.palette).onHover { hover = $0 }
  }
}
