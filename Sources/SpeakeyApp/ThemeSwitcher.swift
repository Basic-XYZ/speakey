import SpeakeyCore
import SwiftUI

struct ThemeSwitcher: View {
  let s: Session
  @State private var showing = false
  var body: some View {
    let p = s.palette
    Button {
      showing.toggle()
    } label: {
      HStack(spacing: 4) {
        SpeakeyBrandMark(id: p.id, size: 29)
        Text(p.id.name).font(.system(size: 12, weight: .bold)).lineLimit(1).minimumScaleFactor(0.88)
        Spacer(minLength: 0)
        Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .bold))
      }.padding(.horizontal, 8).frame(height: 41).inkPanel(
        p, fill: p.card, radius: 10, width: 1.8, offset: 2
      ).contentShape(Rectangle())
    }.focusEffectDisabled().accessibilityLabel("选择主题，当前为" + p.id.name)
      .popover(isPresented: $showing, arrowEdge: .trailing) {
        ThemeGallery(session: s) { showing = false }
      }
  }
}
struct ThemeGallery: View {
  let session: Session
  let dismiss: () -> Void
  var body: some View {
    let p = session.palette
    VStack(alignment: .leading, spacing: 13) {
      HStack {
        Text("手绘主题").font(.system(size: 17, weight: .black))
        Spacer()
        Button(action: dismiss) {
          Image(systemName: "xmark").font(.system(size: 12, weight: .bold)).padding(6)
        }
      }
      Grid(horizontalSpacing: 12, verticalSpacing: 12) {
        ForEach(0..<3, id: \.self) { row in
          GridRow {
            ForEach(0..<2, id: \.self) { column in
              let id = ThemeID.allCases[row * 2 + column]
              Button {
                session.prefs.themeID = id
                dismiss()
              } label: {
                ThemeTile(id: id, light: session.prefs.light, selected: p.id == id)
              }.accessibilityAddTraits(p.id == id ? .isSelected : [])
            }
          }
        }
      }
    }.frame(width: 300).padding(18).background { ThemePaper(p: p) }.foregroundStyle(p.ink)
      .buttonStyle(.plain)
      .focusEffectDisabled()
      .preferredColorScheme(session.prefs.lightAppearance ? .light : .dark)
  }
}
private struct ThemeTile: View {
  let id: ThemeID, light: Bool, selected: Bool
  var body: some View {
    let p = Palette(id, light: light)
    VStack(spacing: 5) {
      SpeakeyBrandMark(id: id, size: 51)
      Text(id.name).font(.system(size: 12, weight: .bold)).foregroundStyle(p.ink)
      HStack(spacing: 5) {
        let colors = swatches(p)
        ForEach(colors.indices, id: \.self) { i in
          Circle().fill(colors[i]).frame(width: 9, height: 9).overlay(
            Circle().stroke(p.ink.opacity(0.18), lineWidth: 0.7))
        }
      }
    }.frame(width: 144, height: 110)
      .inkPanel(p, fill: p.card, radius: 12, width: selected ? 3 : 1.3, offset: selected ? 4 : 2)
      .overlay(alignment: .topTrailing) {
        if selected {
          Image(systemName: "checkmark").font(.system(size: 10, weight: .black)).foregroundStyle(
            p.accentInk
          ).frame(width: 19, height: 19).background(p.accent, in: Circle()).padding(7)
        }
      }.contentShape(Rectangle())
  }
  private func swatches(_ p: Palette) -> [Color] {
    switch id {
    case .inkManga: [p.ink, p.sub, p.base]
    case .risograph, .gouache: [p.accent, p.stamp, p.base]
    case .warmInk, .coloredPencil: [p.accent, p.stamp, p.peak]
    case .softVinyl: [p.ink, p.base, p.peak]
    }
  }
}
