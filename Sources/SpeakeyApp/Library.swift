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
    s.terms.append(term)
    input = ""
    order = .latest
    s.notice = ""
  }
  var body: some View {
    let sample = s.terms.isEmpty
    let rows = order.sorted(sample ? Examples.words : s.terms)
    let peak = max(1, rows.map(\.hits).max() ?? 1)
    HStack {
      TextField("添加 Speakey 或 思微夫特 -> SwiftUI", text: $input).textFieldStyle(.plain).onSubmit(add)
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
        HStack(spacing: 8) {
          Text(String(format: "%02d", i + 1)).font(.system(.caption, design: .monospaced).bold())
            .foregroundStyle(i < 3 && order == .hot ? p.accent : p.sub).frame(width: 25, height: 22)
            .background(
              i < 3 && order == .hot ? p.raised : Color.clear, in: RoundedRectangle(cornerRadius: 5)
            )
          Text(term.label).lineLimit(1).help(term.label)
          Spacer()
          Text(term.scope.rawValue).font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(p.sub).padding(4).background(
              p.raised, in: RoundedRectangle(cornerRadius: 4))
          if term.pending {
            Button("确认") {
              var accepted = term
              accepted.pending = false
              s.terms.removeAll { $0.id == term.id }
              s.terms.append(accepted)
              order = .latest
            }.foregroundStyle(p.accent)
          }
          Meter(ratio: Double(term.hits) / Double(peak), p: p)
            .frame(width: 42)
          Text("\(term.hits)次").monospacedDigit().font(.caption).foregroundStyle(p.sub)
        }.frame(height: 41).overlay(alignment: .bottom) {
          Rectangle().fill(p.line).frame(height: 1)
        }
      }
    }.card(p)
    Text("场景风格").font(.headline)
    HStack {
      ForEach(StyleProfile.defaults, id: \.scope) { item in
        VStack(alignment: .leading, spacing: 6) {
          Text(item.apps).bold()
          Text(item.instruction).font(.caption).foregroundStyle(p.sub)
        }.frame(maxWidth: .infinity, alignment: .leading)
      }
    }.card(p)
  }
}
struct History: View {
  let s: Session
  @State var query = ""
  @State var filter = 0
  let filters = ["全部", "代码", "聊天", "文档", "已纠偏"]
  var body: some View {
    let sample = s.history.isEmpty
    let records = (sample ? Examples.records : s.history).filter { item in
      (query.isEmpty || (item.raw + item.result).localizedCaseInsensitiveContains(query))
        && (filter == 0
          || (filter == 4 ? item.raw != item.result : Scope.allCases[filter] == item.scope))
    }
    HStack {
      Image(systemName: "magnifyingglass")
      TextField("搜索原话或纠偏结果", text: $query).textFieldStyle(.plain)
      Text(sample ? "示例记录" : "本次会话").foregroundStyle(s.palette.sub)
    }.card(s.palette)
    HStack {
      ForEach(filters.indices, id: \.self) { i in
        Button(filters[i]) { filter = i }.chip(s.palette, filter == i)
      }
    }
    if records.isEmpty { Text("没有符合条件的记录").card(s.palette) }
    ForEach(records) { record in HistoryRow(s: s, item: record) }
  }
}
struct HistoryRow: View {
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
          Button("重润色") {
            Task {
              do {
                let result = try await s.polish(item.raw, item.scope, force: true)
                if let i = s.history.firstIndex(where: { $0.id == item.id }) {
                  s.history[i].result = result
                } else {
                  s.history.append(Record(item.raw, result, item.scope))
                }
              } catch { s.notice = error.localizedDescription }
            }
          }
          Button("错词入库") {
            var a = Array(item.raw)
            var b = Array(item.result)
            while !a.isEmpty && a.first == b.first {
              a.removeFirst()
              b.removeFirst()
            }
            while !a.isEmpty && a.last == b.last {
              a.removeLast()
              b.removeLast()
            }
            guard !b.isEmpty,
              let term = Term(
                (a.isEmpty ? "" : String(a) + " -> ") + String(b), item.scope, pending: true)
            else {
              s.notice = "没有可提取的替换词"
              return
            }
            s.terms.append(term)
            s.notice = "已加入待确认候选 · " + term.label
          }
        }
      }.frame(height: 20)
      if diff { Text(item.raw).strikethrough().foregroundStyle(s.palette.sub) }
      Text(item.result).textSelection(.enabled)
    }.card(s.palette).onHover { hover = $0 }
  }
}
