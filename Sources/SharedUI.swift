import AppKit
import SwiftUI

// ============================================================
//  Components that recur on several pages.
//
//  The shapes are Apple's: capsules on buttons and badges, circles
//  on icon buttons, rounded rectangles with a smooth (continuous)
//  curve on surfaces, and concentric corners on whatever sits
//  inside a surface (radius = the surface's radius minus the inset).
// ============================================================

enum Metrics {
  static let surfaceRadius: CGFloat = 22       // corner radius on surfaces
  static let airGap: CGFloat = 12        // between surfaces
  static let input: CGFloat = 18         // padding inside a surface
  static let row: CGFloat = Look.isPaper ? 0 : input   // the sides of a row: on paper it goes all the way out
  static let page: CGFloat = 32        // padding around the content of a page
}

// MARK: - The background

/// The image behind the content. The glass on top bends and frosts it.
struct Backdrop: View {
  let name: String
  private static var storage: [String: NSImage] = [:]
  static let known = ["dis", "natt", "skifer", "grafitt", "indigo"]

  static func image(_ name: String, small: Bool = false) -> NSImage? {
    let n = known.contains(name) ? name : "dis"
    let file = "bak-\(n)\(small ? "-liten" : "").jpg"
    if let b = storage[file] { return b }
    guard let b = NSImage(contentsOf: Paths.resources.appendingPathComponent(file)) else { return nil }
    storage[file] = b
    return b
  }

  var body: some View {
    if let b = Self.image(name) {
      Image(nsImage: b)
        .resizable()
        .scaledToFill()
        .continuesUnderSidebar()
        .ignoresSafeArea()
    } else {
      LinearGradient(colors: [Color(red: 0.17, green: 0.21, blue: 0.3), Color(red: 0.05, green: 0.06, blue: 0.09)], startPoint: .top, endPoint: .bottom)
        .ignoresSafeArea()
    }
  }
}

// MARK: - Glass surfaces

/// A surface of clear glass with a hint of frost, so the text on it can always be read.
struct GlassSurface: ViewModifier {
  var radius: CGFloat = Metrics.surfaceRadius
  var tone: Color? = nil
  var pressable = false

  func body(content: Content) -> some View {
    content.glassContainer(radius: radius, tint: tone ?? Color.black.opacity(0.22), interactive: pressable)
  }
}

extension View {
  /// Places the content on a surface of glass.
  func glassSurface(radius: CGFloat = Metrics.surfaceRadius, tone: Color? = nil, pressable: Bool = false) -> some View {
    modifier(GlassSurface(radius: radius, tone: tone, pressable: pressable))
  }
}

/// Rows stacked vertically, separated by thin lines. On paper there is no box around them.
struct Surface<Content: View>: View {
  @ViewBuilder var content: Content

  var body: some View {
    if Look.isPaper {
      VStack(alignment: .leading, spacing: 0) {
        Separator()
        content
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      VStack(alignment: .leading, spacing: 0) { content }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface()
    }
  }
}

struct Separator: View {
  var body: some View {
    if #available(macOS 26.0, *) {
      GlassRule()
    } else {
      Rectangle()
        .fill(.white.opacity(0.09))
        .frame(height: 1)
        .padding(.horizontal, Metrics.input)
    }
  }
}

// MARK: - The page

/// The frame around a page: the content scrolls under the toolbar.
struct Side<Content: View>: View {
  var width: CGFloat = 800
  @ViewBuilder var content: Content

  var body: some View {
    if Look.isPaper {
      // The same column as the other pages in GlassShell.
      ScrollView {
        VStack(alignment: .leading, spacing: 0) { content }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.top, 18).padding(.horizontal, 38).frame(maxWidth: 850).padding(.bottom, 40)
          .frame(maxWidth: .infinity)
      }
    } else {
      ScrollView {
        VStack(alignment: .leading, spacing: 0) { content }
          .frame(maxWidth: width, alignment: .leading)
          .padding(.horizontal, Metrics.page)
          .padding(.top, 14)
          .padding(.bottom, 44)
          .frame(maxWidth: .infinity)
      }
      .softTopEdge()
    }
  }
}

struct PageHeader<Under: View>: View {
  let heading: String
  @ViewBuilder var under: Under

  var body: some View {
    VStack(alignment: .leading, spacing: Look.isPaper ? 14 : 7) {
      Text(heading)
        .font(.system(size: 30, weight: Look.isPaper ? .semibold : .bold))
        .tracking(Look.isPaper ? -0.85 : 0)
        .foregroundStyle(Look.text)
        .accessibilityAddTraits(.isHeader)
      under
        .font(.system(size: 14))
        .foregroundStyle(Look.quiet(0.74))
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.top, Look.isPaper ? 13 : 0)
    .padding(.bottom, Look.isPaper ? 26 : 22)
  }
}

extension PageHeader where Under == Text {
  init(heading: String, text: String) {
    self.heading = heading
    self.under = Text(text)
  }
}

/// Small heading above a surface.
struct Caption: View {
  let text: String
  init(_ text: String) { self.text = text }

  var body: some View {
    if #available(macOS 26.0, *) {
      GlassSectionHeading(text).padding(.top, 13).padding(.bottom, 3)
    } else {
      Text(text)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(.white.opacity(0.62))
        .padding(.leading, 6)
        .padding(.top, 24)
        .padding(.bottom, 9)
    }
  }
}

struct HelpText: View {
  let text: String
  init(_ text: String) { self.text = text }

  var body: some View {
    Text(text)
      .font(.system(size: Look.isPaper ? 13 : 12))
      .lineSpacing(Look.isPaper ? 2 : 0)
      .foregroundStyle(Look.quiet(0.62))
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, Look.isPaper ? 0 : 6)
  }
}

// MARK: - Rows

/// A row in a surface: name and explanation on the left, the control on the right.
struct Row<Control: View>: View {
  let heading: String
  var help: String = ""
  @ViewBuilder var control: Control

  var body: some View {
    HStack(alignment: .center, spacing: 16) {
      VStack(alignment: .leading, spacing: Look.isPaper ? 4 : 3) {
        Text(heading)
          .font(.system(size: Look.isPaper ? 15 : 13.5, weight: .medium))
          .foregroundStyle(Look.text)
        if !help.isEmpty {
          Text(help)
            .font(.system(size: Look.isPaper ? 13 : 12))
            .lineSpacing(Look.isPaper ? 2 : 0)
            .foregroundStyle(Look.quiet(0.62))
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: Look.isPaper ? 540 : nil, alignment: .leading)
      Spacer(minLength: 12)
      HStack(spacing: 8) { control }
        .fixedSize()
    }
    .padding(.horizontal, Metrics.row)
    .padding(.vertical, Look.isPaper ? 14 : 13)
    .frame(minHeight: 52)
  }
}

// MARK: - Keys

/// A key, drawn as on the keyboard.
struct Keycap: View {
  let text: String
  var large = false
  init(_ text: String, large: Bool = false) {
    self.text = text
    self.large = large
  }

  var body: some View {
    Text(text)
      .font(.system(size: large ? 17 : 11.5, weight: .medium, design: .rounded))
      .foregroundStyle(Look.body(0.95))
      .padding(.horizontal, large ? 13 : 6)
      .frame(minWidth: large ? 44 : 22, minHeight: large ? 40 : 20)
      .background(RoundedRectangle(cornerRadius: large ? 11 : 6, style: .continuous).fill(Look.fill(0.055, glass: 0.13)))
      .overlay(RoundedRectangle(cornerRadius: large ? 11 : 6, style: .continuous).strokeBorder(Look.fill(0.16, glass: 0.2), lineWidth: 0.6))
  }
}

/// The hotkey as the app shows it (“fn”, “⌃ ⌥”), one key per part.
struct KeyCombo: View {
  let shortcutLabel: String
  var large = false
  init(_ shortcutLabel: String, large: Bool = false) {
    self.shortcutLabel = shortcutLabel
    self.large = large
  }

  private var keys: [String] { Self.divide(shortcutLabel) }

  /// “⌃ ⌥ F5” → three keys, «høyre ⌥» (right ⌥) and «museknapp 5» (mouse button 5) → one.
  nonisolated static func divide(_ shortcutLabel: String) -> [String] {
    let parts = shortcutLabel.split(separator: " ").map(String.init)
    var out: [String] = []
    var n = 0
    while n < parts.count {
      // A name of several words is one key: «høyre ⌥», «museknapp 5», «ikke valgt» (not set). The symbols (⌃ ⌥ ⇧ ⌘) each stand on their own.
      var keyStroke = parts[n]
      while n + 1 < parts.count, parts[n].count >= 2, parts[n].first?.isLetter == true {
        n += 1
        keyStroke += " " + parts[n]
      }
      out.append(keyStroke)
      n += 1
    }
    return out
  }

  var body: some View {
    HStack(spacing: large ? 6 : 3) {
      ForEach(Array(keys.enumerated()), id: \.offset) { _, t in Keycap(t, large: large) }
    }
  }
}

// MARK: - Tiles, alerts and empty pages

/// A key figure.
struct Tile: View {
  let name: String
  let numbers: String
  var unit: String = ""
  var under: String = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(name)
        .font(.system(size: Look.isPaper ? 13 : 12, weight: .medium))
        .foregroundStyle(Look.quiet(0.7))
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Text(numbers)
          .font(.system(size: Look.isPaper ? 30 : 32, weight: .semibold))
          .monospacedDigit()
          .tracking(Look.isPaper ? -0.85 : 0)
          .foregroundStyle(Look.text)
          .contentTransition(.numericText())
          .lineLimit(1)
          .minimumScaleFactor(0.6)
        if !unit.isEmpty {
          Text(unit)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(Look.quiet(0.7))
        }
      }
      .frame(height: 38, alignment: .bottomLeading)
      .padding(.top, 9)
      Text(under.isEmpty ? " " : under)
        .font(.system(size: Look.isPaper ? 13 : 12))
        .foregroundStyle(Look.quiet(0.62))
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .padding(.top, 5)
    }
    .modifier(TileGround())
  }
}

private struct TileGround: ViewModifier {
  func body(content: Content) -> some View {
    if Look.isPaper {
      content.padding(.vertical, 18).padding(.trailing, 10).frame(maxWidth: .infinity, alignment: .leading)
    } else {
      content.padding(Metrics.input).frame(maxWidth: .infinity, alignment: .leading).glassSurface()
    }
  }
}

/// Something that must be sorted out before the app works as it should.
struct Banner<Buttons: View>: View {
  let heading: String
  let text: String
  @ViewBuilder var buttons: Buttons

  var body: some View {
    HStack(alignment: .center, spacing: 13) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(Look.warning)
        .frame(width: 22)
      VStack(alignment: .leading, spacing: 2) {
        Text(heading)
          .font(.system(size: Look.isPaper ? 14 : 13.5, weight: .semibold))
          .foregroundStyle(Look.text)
        Text(text)
          .font(.system(size: Look.isPaper ? 13 : 12.5))
          .foregroundStyle(Look.quiet(0.72))
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 10)
      HStack(spacing: 8) { buttons }
        .fixedSize()
    }
    .padding(.horizontal, Look.isPaper ? 14 : Metrics.input)
    .padding(.vertical, 13)
    .frame(maxWidth: .infinity, alignment: .leading)
    .modifier(BannerGround())
    .padding(.bottom, Metrics.airGap)
  }
}

private struct BannerGround: ViewModifier {
  func body(content: Content) -> some View {
    if Look.isPaper {
      content.background(Look.warning.opacity(0.1), in: .rect(cornerRadius: 15))
    } else {
      content.glassSurface(tone: Palette.warning.opacity(0.16))
    }
  }
}

extension Banner where Buttons == EmptyView {
  init(heading: String, text: String) {
    self.heading = heading
    self.text = text
    self.buttons = EmptyView()
  }
}

/// Shown where there is no content yet.
struct EmptyState<Handling: View>: View {
  let symbol: String
  let heading: String
  let text: String
  @ViewBuilder var handling: Handling

  var body: some View {
    VStack(spacing: 0) {
      Image(systemName: symbol)
        .font(.system(size: 26, weight: .regular))
        .foregroundStyle(Look.quiet(0.55))
        .padding(.bottom, 12)
      Text(heading)
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(Look.text)
      Text(text)
        .font(.system(size: Look.isPaper ? 14 : 13))
        .foregroundStyle(Look.quiet(0.7))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 440)
        .padding(.top, 5)
      handling
        .padding(.top, 16)
    }
    .padding(.horizontal, 28)
    .padding(.vertical, Look.isPaper ? 70 : 38)
    .frame(maxWidth: .infinity)
    .modifier(EmptyGround())
  }
}

private struct EmptyGround: ViewModifier {
  func body(content: Content) -> some View {
    if Look.isPaper { content } else { content.glassSurface() }
  }
}

extension EmptyState where Handling == EmptyView {
  init(symbol: String, heading: String, text: String) {
    self.symbol = symbol
    self.heading = heading
    self.text = text
    self.handling = EmptyView()
  }
}

/// A small badge («Anbefalt» / Recommended, «I bruk» / In use).
struct Badge: View {
  let text: String
  var tone: Color? = nil
  init(_ text: String, tone: Color? = nil) {
    self.text = text
    self.tone = tone
  }

  var body: some View {
    Text(text)
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(tone ?? Look.quiet(0.8))
      .padding(.horizontal, 8)
      .frame(height: 20)
      .background(Capsule().fill((tone ?? Look.text).opacity(tone == nil ? (Look.isPaper ? 0.06 : 0.12) : (Look.isPaper ? 0.12 : 0.18))))
  }
}

// MARK: - Buttons

/// A small round button with just a symbol, for use inside a surface.
struct IconButton: View {
  let symbol: String
  let help: String
  var active = false
  var isBusy = false
  let handling: () -> Void
  @StateObject private var hoverState = HoverTracker()

  var body: some View {
    Button(action: handling) {
      ZStack {
        if isBusy {
          ProgressView().controlSize(.small)
        } else {
          Image(systemName: symbol)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(active ? Look.accent : Look.body(hoverState.over ? 1 : 0.86))
        }
      }
      .frame(width: 28, height: 28)
      .background(Circle().fill(Look.fill(hoverState.over ? 0.1 : 0.045, glass: hoverState.over ? 0.2 : 0.1)))
      .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .onHover { hoverState.over = $0 }
    .help(help)
    .accessibilityLabel(help)
    .disabled(isBusy)
  }
}

extension View {
  /// Button inside a surface: the system's own capsule.
  /// Only the main action carries the app's color. The rest are neutral, and whatever deletes is red.
  /// On paper the main action is filled with ink instead, as on the other pages.
  @ViewBuilder func capsuleButton(prominent: Bool = false, destructive: Bool = false) -> some View {
    if #available(macOS 26.0, *) {
      if destructive {
        self.buttonStyle(GlassInkButton()).foregroundStyle(Look.danger)
      } else {
        self.buttonStyle(GlassInkButton(prominent: prominent))
      }
    } else {
      Group {
        if prominent {
          self.buttonStyle(.borderedProminent)
        } else {
          self.buttonStyle(.bordered).tint(destructive ? Palette.audioRecording : Color.white)
        }
      }
      .buttonBorderShape(.capsule)
      .controlSize(.regular)
    }
  }
}

// MARK: - Messages

/// Short messages at the bottom of the window («Kopiert», Copied). They float above the content, so they are glass.
struct NoticeView: View {
  let notice: Notice

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: notice.failure ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(notice.failure ? Look.warning : Look.success)
      Text(notice.text)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(Look.text)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 16)
    .frame(minHeight: 38)
    .glass(.regular, in: Capsule())
    .frame(maxWidth: 520)
    .padding(.bottom, 22)
    .accessibilityElement(children: .combine)
  }
}
