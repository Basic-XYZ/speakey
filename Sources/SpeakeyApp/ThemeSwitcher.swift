import SpeakeyCore
import SwiftUI

struct ThemeGalleryPage: View {
  @Bindable var s: Session
  private var p: Palette { s.palette }
  private let handDrawn: [ThemeID] = [
    .inkManga, .risograph, .warmInk, .coloredPencil, .gouache, .softVinyl,
  ]

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      currentPreview
      section(title: "简约风格", subtitle: "去掉纸纹、倾斜与漫画尖尾，专注纯净原生桌面体验") {
        Button {
          s.prefs.themeID = .minimal
        } label: {
          FeaturedThemeTile(id: .minimal, light: s.prefs.light, selected: p.id == .minimal)
        }.buttonStyle(.plain).focusEffectDisabled()
          .accessibilityAddTraits(p.id == .minimal ? .isSelected : [])
      }
      section(title: "手绘风格", subtitle: "六套纸面肌理、漫画气泡与手绘印戳") {
        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3),
          spacing: 12
        ) {
          ForEach(handDrawn, id: \.self) { id in
            Button {
              s.prefs.themeID = id
            } label: {
              ThemeTile(id: id, light: s.prefs.light, selected: p.id == id)
            }.buttonStyle(.plain).focusEffectDisabled()
              .accessibilityAddTraits(p.id == id ? .isSelected : [])
          }
        }
      }
    }
  }

  private var currentPreview: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 12) {
        SpeakeyBrandMark(id: p.id, size: 46)
        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 8) {
            Text(p.id.name).font(.system(size: 16, weight: p.isMinimal ? .bold : .black))
            Text("当前使用").font(.system(size: 10.5, weight: .semibold))
              .foregroundStyle(p.accentInk)
              .padding(.horizontal, 7).padding(.vertical, 2.5)
              .background(p.accent, in: Capsule(style: .continuous))
          }
          Text(subtitle(for: p.id)).font(.caption).foregroundStyle(p.sub)
        }
        Spacer(minLength: 8)
        if p.id.supportsAppearanceToggle {
          let darkLabel = p.isMinimal ? "深色" : "暗墨"
          let lightLabel = p.isMinimal ? "浅色" : "白纸"
          HStack(spacing: 4) {
            ForEach([false, true], id: \.self) { light in
              Button {
                s.prefs.light = light
              } label: {
                Label(light ? lightLabel : darkLabel, systemImage: light ? "sun.max" : "moon")
                  .font(.caption.weight(p.isMinimal ? .semibold : .bold))
                  .foregroundStyle(s.prefs.light == light ? p.accentInk : p.sub)
                  .padding(.horizontal, 10).padding(.vertical, 6)
                  .background(
                    s.prefs.light == light ? p.accent : Color.clear,
                    in: RoundedRectangle(cornerRadius: p.isMinimal ? 7 : 8)
                  )
                  .contentShape(Rectangle())
              }.buttonStyle(.plain).focusEffectDisabled()
                .accessibilityAddTraits(s.prefs.light == light ? .isSelected : [])
            }
          }.padding(4).inkPanel(
            p, fill: p.raised, radius: 10, width: p.isMinimal ? 1 : 1.5, offset: 0)
        }
      }
      ZStack {
        if p.isMinimal {
          RoundedRectangle(cornerRadius: 10, style: .continuous).fill(p.raised.opacity(0.65))
        } else {
          ThemePaper(p: p, preview: true).clipShape(RoundedRectangle(cornerRadius: 9))
        }
        SpeechBubble(session: s)
      }.frame(height: 88).overlay(
        RoundedRectangle(cornerRadius: p.isMinimal ? 10 : 9).strokeBorder(
          p.isMinimal ? p.line : p.line.opacity(0.6),
          style: p.isMinimal ? StrokeStyle(lineWidth: 1) : StrokeStyle(lineWidth: 1.4, dash: [5, 4])))
    }.card(p)
  }

  private func section<Content: View>(
    title: String, subtitle: String, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        Text(title).font(.system(size: 15, weight: p.isMinimal ? .bold : .black))
        Text(subtitle).font(.caption).foregroundStyle(p.sub)
      }
      content()
    }
  }
}

private func subtitle(for id: ThemeID) -> String {
  switch id {
  case .minimal: "1px 极细边与纯胶囊微岛 · 支持浅色 / 深色"
  case .inkManga: "高对比网点与硬切墨影 · 支持暗墨 / 白纸"
  case .risograph: "象牙纸纹与红蓝错位套印"
  case .warmInk: "暖白纸面、排线影与芥末黄印戳"
  case .coloredPencil: "横格笔记本、石墨复线与彩铅声浪"
  case .gouache: "奶油底、粉蓝聚光与干刷哑光"
  case .softVinyl: "蜜桃棚拍底、圆润大圆角与软接触影"
  }
}

private func themeSwatches(_ id: ThemeID, _ p: Palette) -> [Color] {
  switch id {
  case .minimal: [p.base, p.card, p.ink]
  case .inkManga: [p.ink, p.sub, p.base]
  case .risograph, .gouache: [p.accent, p.stamp, p.base]
  case .warmInk, .coloredPencil: [p.accent, p.stamp, p.peak]
  case .softVinyl: [p.ink, p.base, p.peak]
  }
}

private struct FeaturedThemeTile: View {
  let id: ThemeID, light: Bool, selected: Bool
  var body: some View {
    let p = Palette(id, light: light)
    HStack(spacing: 14) {
      SpeakeyBrandMark(id: id, size: 52)
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 7) {
          Text(id.name).font(.system(size: 15, weight: .bold)).foregroundStyle(p.ink)
          Text("浅色 / 深色").font(.system(size: 10, weight: .semibold))
            .foregroundStyle(p.stampInk)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(p.stamp, in: Capsule(style: .continuous))
        }
        Text(subtitle(for: id)).font(.caption).foregroundStyle(p.sub)
      }
      Spacer(minLength: 8)
      HStack(spacing: 6) {
        let colors = themeSwatches(id, p)
        ForEach(colors.indices, id: \.self) { i in
          Circle().fill(colors[i]).frame(width: 11, height: 11).overlay(
            Circle().stroke(p.ink.opacity(0.22), lineWidth: 0.8))
        }
      }
      if selected {
        Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(
          p.accentInk
        ).frame(width: 22, height: 22).background(p.accent, in: Circle())
      }
    }.padding(.horizontal, 16).padding(.vertical, 14)
      .frame(maxWidth: .infinity, alignment: .leading)
      .inkPanel(
        p, fill: p.card, radius: 12,
        width: selected ? 1.5 : 1,
        offset: selected ? 2 : 1,
        stroke: selected ? p.accent.opacity(0.72) : p.line
      )
      .contentShape(Rectangle())
  }
}

private struct ThemeTile: View {
  let id: ThemeID, light: Bool, selected: Bool
  var body: some View {
    let p = Palette(id, light: light)
    VStack(spacing: 7) {
      SpeakeyBrandMark(id: id, size: 52)
      Text(id.name).font(.system(size: 13, weight: .bold)).foregroundStyle(p.ink)
      Text(subtitle(for: id)).font(.system(size: 10.5)).foregroundStyle(p.sub)
        .lineLimit(1).minimumScaleFactor(0.82)
      HStack(spacing: 5) {
        let colors = themeSwatches(id, p)
        ForEach(colors.indices, id: \.self) { i in
          Circle().fill(colors[i]).frame(width: 9, height: 9).overlay(
            Circle().stroke(p.ink.opacity(0.18), lineWidth: 0.7))
        }
      }
    }.padding(.horizontal, 10).padding(.vertical, 12)
      .frame(maxWidth: .infinity, minHeight: 132)
      .inkPanel(p, fill: p.card, radius: 12, width: selected ? 3 : 1.3, offset: selected ? 4 : 2)
      .overlay(alignment: .topTrailing) {
        if selected {
          Image(systemName: "checkmark").font(.system(size: 10, weight: .black)).foregroundStyle(
            p.accentInk
          ).frame(width: 19, height: 19).background(p.accent, in: Circle()).padding(8)
        }
      }.contentShape(Rectangle())
  }
}
