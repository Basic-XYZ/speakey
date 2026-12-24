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
    content.focusEffectDisabled().font(.system(size: 12, weight: selected ? .semibold : .medium))
      .foregroundStyle(selected ? p.accentInk : p.sub)
      .padding(.horizontal, 13).padding(.vertical, 8)
      .background(selected ? p.accent : p.raised, in: Capsule())
      .overlay(Capsule().strokeBorder(selected ? .clear : p.line))
      .opacity(enabled ? 1 : 0.46).contentShape(Capsule())
  }
}

private struct InputSurface: ViewModifier {
  let p: Palette
  @FocusState private var focused: Bool
  @Environment(\.displayScale) var scale
  func body(content: Content) -> some View {
    content.textFieldStyle(.plain).focusEffectDisabled().focused($focused)
      .font(.system(size: 13)).foregroundStyle(p.ink).tint(p.accent)
      .padding(.horizontal, 12).padding(.vertical, 8).frame(minHeight: 38)
      .background(p.input, in: RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10).strokeBorder(
          focused ? p.accent : p.sub.opacity(0.36), lineWidth: focused ? 1.5 : 1 / scale
        ).allowsHitTesting(false)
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
        Capsule().fill(configuration.isOn ? p.accent : p.sub.opacity(0.34)).frame(
          width: 34, height: 20
        )
        .overlay(alignment: configuration.isOn ? .trailing : .leading) {
          Circle().fill(configuration.isOn ? p.accentInk : Color.white).frame(width: 16, height: 16)
            .padding(2)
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
        .background(p.accent, in: Capsule()).contentShape(Capsule())
    }.buttonStyle(.plain).focusEffectDisabled().accessibilityHint("点击关闭")
      .shadow(color: .black.opacity(0.18), radius: 10, y: 5).padding(.horizontal, 24).padding(
        .top, 26)
  }
}
