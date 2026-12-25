import SpeakeyCore
import SwiftUI

extension View {
  func speakeyInput(_ p: Palette) -> some View { modifier(InputSurface(p: p)) }
  func chip(_ p: Palette, _ selected: Bool = false) -> some View {
    modifier(Chip(p: p, selected: selected))
  }
}

// Keep the padding inside the button label so the whole capsule is clickable.
extension Button {
  func chip(_ p: Palette, _ selected: Bool = false) -> some View {
    buttonStyle(CapsuleButton(p: p, selected: selected)).focusEffectDisabled()
  }
}
private struct CapsuleButton: ButtonStyle {
  let p: Palette, selected: Bool
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.modifier(Chip(p: p, selected: selected))
      .opacity(configuration.isPressed ? 0.76 : 1)
  }
}
private struct Chip: ViewModifier {
  let p: Palette, selected: Bool
  @Environment(\.isEnabled) private var enabled
  func body(content: Content) -> some View {
    content.focusEffectDisabled().font(
      .system(size: 12, weight: selected ? (p.isMinimal ? .semibold : .heavy) : .medium))
      .foregroundStyle(selected ? p.accentInk : p.sub)
      .padding(.horizontal, 13).padding(.vertical, p.isMinimal ? 7 : 8)
      .inkPanel(
        p, fill: selected ? p.accent : p.raised,
        radius: p.isMinimal ? 8 : 9,
        width: p.isMinimal ? (selected ? 0 : 1) : (selected ? 2 : 1.4),
        offset: p.isMinimal ? 0 : (selected ? 2.5 : 0)
      )
      .opacity(enabled ? 1 : 0.46).contentShape(Rectangle())
  }
}

private struct InputSurface: ViewModifier {
  let p: Palette
  @FocusState private var focused: Bool
  func body(content: Content) -> some View {
    content.textFieldStyle(.plain).focusEffectDisabled().focused($focused)
      .font(.system(size: 13)).foregroundStyle(p.ink).tint(p.accent)
      .padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 38)
      .inkPanel(
        p, fill: p.input, radius: p.isMinimal ? 8 : 10,
        width: p.isMinimal ? (focused ? 1.5 : 1) : (focused ? 2.4 : 1.8),
        offset: p.isMinimal ? 0 : (focused ? 2.5 : 0),
        stroke: focused ? p.accent : p.line
      )
      .animation(.easeOut(duration: 0.16), value: focused)
      .contentShape(Rectangle()).onTapGesture { focused = true }
  }
}
struct FormRow<Content: View>: View {
  let title: String
  @ViewBuilder var content: () -> Content
  var body: some View {
    HStack(spacing: 12) {
      Text(title).font(.system(size: 13, weight: .medium)).frame(width: 90, alignment: .leading)
      content()
    }
  }
}
struct SpeakeySwitch: ToggleStyle {
  let p: Palette
  func makeBody(configuration: Configuration) -> some View {
    Button {
      configuration.isOn.toggle()
    } label: {
      HStack(spacing: 10) {
        Capsule().fill(configuration.isOn ? p.accent : p.input).overlay(
          Capsule().strokeBorder(p.line, lineWidth: p.isMinimal ? 1 : 1.8)
        ).frame(
          width: 34, height: 20
        )
        .overlay(alignment: configuration.isOn ? .trailing : .leading) {
          Circle().fill(configuration.isOn ? p.accentInk : p.sub).frame(width: 14, height: 14)
            .padding(3)
        }.animation(.easeOut(duration: 0.16), value: configuration.isOn)
        configuration.label
      }.contentShape(Rectangle())
    }.buttonStyle(.plain).focusEffectDisabled().accessibilityRepresentation {
      Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
    }
  }
}
struct FloatingToast: View {
  let message: String, p: Palette, dismiss: () -> Void
  var body: some View {
    Button {
      dismiss()
    } label: {
      HStack(spacing: 10) {
        Image(systemName: "info.circle.fill")
        Text(message).font(.system(size: 13, weight: .semibold)).lineLimit(2)
        Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
      }.padding(.horizontal, 17).padding(.vertical, 11).foregroundStyle(p.accentInk)
        .padding(.bottom, p.isMinimal ? 0 : 8).comicBubble(p, fill: p.accent, tail: 9, width: 2, offset: 3)
        .contentShape(Rectangle())
    }.buttonStyle(.plain).focusEffectDisabled().accessibilityHint("点击关闭")
      .padding(.horizontal, 24).padding(
        .top, 26)
  }
}
