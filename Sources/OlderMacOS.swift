import AppKit
import SwiftUI

// ============================================================
//  Fonem runs on macOS 15 and later. Liquid Glass arrived in
//  macOS 26, so everything that has to do with glass goes through
//  here: on macOS 26 and later it is the system's own glass, and
//  on macOS 15 it is frosted glass made of what that system has.
// ============================================================

/// How much of what lies behind shows through.
enum GlassKind { case clear, regular }

extension View {
  /// Places the content on glass.
  /// `floating`: the glass lies over other apps (the pill, its cards and the notepad), not over something in Fonem's own window.
  @ViewBuilder func glass<S: InsettableShape>(_ kind: GlassKind, tint: Color? = nil, interactive: Bool = false, floating: Bool = false, in form: S) -> some View {
    if #available(macOS 26.0, *) {
      glassEffect((kind == .clear ? Glass.clear : Glass.regular).tint(tint).interactive(interactive), in: form)
    } else {
      background(FrostedGlass(form: form, tint: tint, floating: floating))
    }
  }

  /// The same for a surface with rounded corners, where what lies on it gets corners that follow its own.
  @ViewBuilder func glassContainer(radius: CGFloat, tint: Color, interactive: Bool) -> some View {
    let form = RoundedRectangle(cornerRadius: radius, style: .continuous)
    if #available(macOS 26.0, *) {
      containerShape(form).glass(.clear, tint: tint, interactive: interactive, in: form)
    } else {
      glass(.clear, tint: tint, in: form)
    }
  }

  /// The background picture continues underneath the sidebar.
  @ViewBuilder func continuesUnderSidebar() -> some View {
    if #available(macOS 26.0, *) { backgroundExtensionEffect() } else { self }
  }

  /// The content fades softly out under the toolbar.
  @ViewBuilder func softTopEdge() -> some View {
    if #available(macOS 26.0, *) { scrollEdgeEffectStyle(.soft, for: .top) } else { self }
  }

  /// A button of glass.
  @ViewBuilder func glassButton() -> some View {
    if #available(macOS 26.0, *) { buttonStyle(.glass) } else { buttonStyle(.bordered) }
  }
}

/// Glass surfaces that are drawn together and can flow into each other.
struct GlassGroup<Content: View>: View {
  let spacing: CGFloat
  @ViewBuilder var content: Content

  var body: some View {
    if #available(macOS 26.0, *) {
      GlassEffectContainer(spacing: spacing) { content }
    } else {
      content
    }
  }
}

/// A filled shape on a surface. Its corners follow the corners of the surface, but never get sharper than `minimum`.
struct ConcentricFill: View {
  let minimum: CGFloat
  let color: Color

  init(_ color: Color, minimum: CGFloat) {
    self.color = color
    self.minimum = minimum
  }

  var body: some View {
    if #available(macOS 26.0, *) {
      ConcentricRectangle(corners: .concentric(minimum: .fixed(minimum)), isUniform: true).fill(color)
    } else {
      RoundedRectangle(cornerRadius: minimum + 2, style: .continuous).fill(color)
    }
  }
}

// MARK: - Frosted glass for macOS 15

private struct FrostedGlass<S: InsettableShape>: View {
  let form: S
  let tint: Color?
  let floating: Bool

  var body: some View {
    ZStack {
      if floating {
        BlurOfDesktop()
      } else {
        Rectangle().fill(.ultraThinMaterial)
      }
      // A little more dimming than on macOS 26: frosted glass is lighter than Liquid Glass, and white text must be readable over a white document.
      if floating { Color.black.opacity(0.18) }
      if let tint { tint }
    }
    .environment(\.colorScheme, .dark)
    .clipShape(form)
    .overlay(form.strokeBorder(LinearGradient(colors: [.white.opacity(0.26), .white.opacity(0.08)], startPoint: .top, endPoint: .bottom), lineWidth: 1))
    .background {
      if floating { form.fill(.black.opacity(0.3)).shadow(color: .black.opacity(0.32), radius: 9, y: 3) }
    }
    .allowsHitTesting(false)
  }
}

/// Frosts what lies behind the window.
private struct BlurOfDesktop: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let v = NSVisualEffectView()
    v.material = .hudWindow
    v.blendingMode = .behindWindow
    // The pill and its cards are never the active window, but should not look switched off.
    v.state = .active
    v.appearance = NSAppearance(named: .darkAqua)
    return v
  }

  func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}
