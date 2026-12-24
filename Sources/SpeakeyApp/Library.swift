import SpeakeyCore
import SwiftUI

struct Lexicon: View {
  @Bindable var s: Session
  let wide: Bool
  @State var input = ""
  @State var order = Order.hot
  @State var scope = Scope.ALL
  var p: Palette { s.palette }
  func add() {
    guard let term = Term(input, scope) else {
      s.notice = "请填写词条，或输入 错词 -> 正词"
      return
    }
    s.mutate { try await $0.save(term) }
    input = ""
    order = .latest
    s.notice = ""
  }
  var body: some View {
    let sample = s.terms.isEmpty
    let rows = order.sorted(sample ? Examples.words : s.terms)
    let peak = max(1, rows.map(\.hits).max() ?? 1)
    HStack {
      TextField("添加 Speakey 或 思微夫特 -> SwiftUI", text: $input).speakeyInput(p).onSubmit(add)
      Picker("", selection: $scope) { ForEach(Scope.allCases, id: \.self) { Text($0.rawValue) } }
        .frame(width: 100)
      Button("＋ 添加", action: add).chip(p, true)
    }.card(p)
    HStack {
      ForEach(Order.allCases, id: \.self) { item in
        Button(item.rawValue) { order = item }.chip(p, item == order)
      }
      Spacer()
      Text((sample ? "示例 · " : "") + "\(rows.count) 条").foregroundStyle(p.sub)
    }
    LazyVGrid(
      columns: Array(repeating: GridItem(.flexible(), spacing: 20), count: wide ? 2 : 1), spacing: 0
    ) {
      ForEach(Array(rows.enumerated()), id: \.element.id) { i, term in
        HStack(spacing: 6) {
          Text(String(format: "%02d", i + 1)).font(.system(.caption, design: .monospaced).bold())
            .foregroundStyle(i < 3 && order == .hot ? p.accentInk : p.sub).frame(
              width: 25, height: 22
            )
            .background(
              i < 3 && order == .hot ? p.accent : Color.clear, in: RoundedRectangle(cornerRadius: 3)
            )
          Text(term.label).lineLimit(1).help(term.label)
          Spacer()
          Text(term.scope.rawValue).font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(p.sub).padding(4).background(
              p.raised, in: RoundedRectangle(cornerRadius: 4))
          if !sample && term.pending {
            Button("确认") {
              s.resolve(term, confirm: true)
              order = .latest
            }.chip(p, true)
          }
          Meter(ratio: Double(term.hits) / Double(peak), p: p)
            .frame(width: 42)
          Text("\(term.hits)次").monospacedDigit().font(.caption).foregroundStyle(p.sub)
          if !sample {
            Button {
              s.resolve(term, confirm: false)
            } label: {
              Image(systemName: "xmark").font(.caption)
            }.help(term.pending ? "撤销" : "删除")
          }
        }.frame(height: 36).overlay(alignment: .bottom) {
          Rectangle().fill(p.line.opacity(0.52)).frame(height: 1)
        }
      }
    }.card(p)
    Text("场景风格").font(.headline)
    HStack {
      ForEach(s.styles, id: \.scope) { item in
        StyleEditor(s: s, style: item).id(item.deepContextEnabled.description + item.scope.rawValue)
      }
    }.card(p)
  }
}
struct History: View {
  let s: Session
  @State var query = ""
  @State var filter = 0
  let filters = ["全部", "代码", "聊天", "文档", "已纠偏"]
  @State var loaded = [Record]()
  @State var limit = 50
  var body: some View {
    let sample = s.history.isEmpty
    let records =
      sample
      ? Examples.records.filter { item in
        (query.isEmpty || (item.raw + item.result).localizedCaseInsensitiveContains(query))
          && (filter == 0
            || (filter == 4 ? item.raw != item.result : Scope.allCases[filter] == item.scope))
      } : loaded
    HStack {
      Image(systemName: "magnifyingglass")
      TextField("搜索原话或纠偏结果", text: $query).speakeyInput(s.palette)
      Text(sample ? "示例记录" : "本地记录").foregroundStyle(s.palette.sub)
    }.card(s.palette)
    HStack {
      ForEach(filters.indices, id: \.self) { i in
        Button(filters[i]) { filter = i }.chip(s.palette, filter == i)
      }
    }
    if records.isEmpty { Text("没有符合条件的记录").card(s.palette) }
    LazyVStack(spacing: 14) {
      ForEach(records) { record in HistoryRow(sample: sample, s: s, item: record) }
      if !sample && records.count == limit { Button("加载更多") { limit += 50 }.chip(s.palette) }
    }.task(
      id: HistoryQuery(
        query: query, filter: filter, limit: limit,
        version: s.recordVersion)
    ) {
      do {
        let values =
          try await s.database?.history(
            query: query, scope: filter == 4 ? .ALL : Scope.allCases[filter],
            corrected: filter == 4, limit: limit) ?? []
        if !Task.isCancelled { loaded = values }
      } catch { s.notice = error.localizedDescription }
    }
  }
}
private struct HistoryQuery: Equatable {
  let query: String, filter: Int, limit: Int, version: Int
}
struct HistoryRow: View {
  let sample: Bool
  let s: Session, item: Record
  @State var hover = false
  @State var diff = false
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(item.scope.rawValue + "  ·  " + item.date.formatted(date: .omitted, time: .shortened))
          .font(.caption.monospaced()).foregroundStyle(s.palette.sub)
        Spacer()
        if hover {
          Button("复制") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.result, forType: .string)
            s.notice = "已复制"
          }
          Button("对比") { diff.toggle() }
          if !sample {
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
        }
      }.frame(height: 20)
      if !item.fixes.isEmpty {
        Text(item.fixes.map { $0.source + " → " + $0.word }.joined(separator: " · ")).font(.caption)
          .foregroundStyle(s.palette.accent)
      }
      if diff { Text(item.raw).strikethrough().foregroundStyle(s.palette.sub) }
      Text(item.result).textSelection(.enabled)
    }.card(s.palette).onHover { hover = $0 }
  }
}
