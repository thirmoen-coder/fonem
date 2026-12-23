import AppKit
import SwiftUI

// ============================================================
//  One look for everything in the window.
//
//  From macOS 26 every page is ink on paper, like the start page:
//  no boxes, thin rules between the rows, and it follows light and
//  dark. On macOS 15 the same components are white on glass over
//  the chosen background, as they always were there.
// ============================================================

enum Look {
  static let isPaper: Bool = {
    if #available(macOS 26.0, *) { return true }
    return false
  }()

  private static func either(_ paper: @autoclosure () -> Color, _ glass: Color) -> Color {
    isPaper ? paper() : glass
  }

  private static func pair(_ dark: Int, _ light: Int, _ glass: Color) -> Color {
    if #available(macOS 26.0, *) { return GlassInk.pair(dark, light) }
    return glass
  }

  static let text: Color = {
    if #available(macOS 26.0, *) { return GlassInk.text }
    return .white
  }()

  static let accent: Color = {
    if #available(macOS 26.0, *) { return GlassInk.accent }
    return Palette.accent
  }()

  /// Bars and squares: the orange of the wave. The accent is made for text and is too brown for large areas on white.
  static let chart = pair(0xffa26d, 0xe3591c, Palette.accent)
  /// Switches and sliders. The knob is white, so the dark version needs a deeper orange than the text has.
  static let control = pair(0xd9652c, 0xa83705, Palette.accent)
  // The three below also carry text, so in the light version each has at least 4.5:1 against the paper.
  static let success = pair(0x6bdb8f, 0x1f7a45, Palette.success)
  static let warning = pair(0xffb84d, 0x8f5400, Palette.warning)
  static let danger = pair(0xff7a6c, 0xb3261e, Palette.audioRecording)

  /// Explanations and other secondary text. `glass` is how strong the white is on macOS 15.
  static func quiet(_ glass: Double) -> Color {
    if #available(macOS 26.0, *) { return GlassInk.grey }
    return .white.opacity(glass)
  }

  /// Main text that is slightly dimmed on glass, but plain ink on paper.
  static func body(_ glass: Double) -> Color { either(text, .white.opacity(glass)) }

  /// Fills behind keys, fields and bars.
  static func fill(_ paper: Double, glass: Double) -> Color {
    either(text.opacity(paper), .white.opacity(glass))
  }

  /// Secondary text in the sheets, which use the system's own grey on macOS 15.
  static var secondary: AnyShapeStyle { isPaper ? AnyShapeStyle(quiet(0)) : AnyShapeStyle(.secondary) }

  /// Example text in empty fields.
  static var placeholder: AnyShapeStyle { isPaper ? AnyShapeStyle(quiet(0)) : AnyShapeStyle(.tertiary) }
}

// MARK: - Choices

/// A few alternatives side by side. On paper it is the same capsule as the tabs at the top of the window.
struct ChoiceBar<Value: Hashable>: View {
  let name: String
  let options: [(Value, String)]
  @Binding var selection: Value
  var large = false

  init(_ name: String, _ options: [(Value, String)], selection: Binding<Value>, large: Bool = false) {
    self.name = name
    self.options = options
    self._selection = selection
    self.large = large
  }

  var body: some View {
    if #available(macOS 26.0, *) {
      GlassChoiceBar(name: name, options: options, selection: $selection, large: large)
    } else {
      Picker(name, selection: $selection) {
        ForEach(options, id: \.0) { Text($0.1).tag($0.0) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
    }
  }
}

@available(macOS 26.0, *)
private struct GlassChoiceBar<Value: Hashable>: View {
  let name: String
  let options: [(Value, String)]
  @Binding var selection: Value
  let large: Bool
  @Namespace private var space
  @Environment(\.accessibilityReduceMotion) private var reduce

  var body: some View {
    HStack(spacing: 1) {
      ForEach(options, id: \.0) { value, title in
        let isOn = value == selection
        Button {
          selection = value
        } label: {
          Text(title)
            .font(.system(size: large ? 14 : 13, weight: .medium))
            .lineLimit(1)
            .foregroundStyle(isOn ? GlassInk.text : GlassInk.grey)
            .padding(.horizontal, large ? 15 : 12)
            .frame(height: large ? 32 : 26)
            .background {
              if isOn {
                Capsule().fill(GlassInk.text.opacity(0.1)).matchedGeometryEffect(id: "selected", in: space)
              }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
      }
    }
    .padding(3)
    .background(GlassInk.text.opacity(0.045), in: Capsule())
    .animation(reduce ? nil : .spring(duration: 0.32, bounce: 0.1), value: selection)
    .fixedSize()
    .accessibilityElement(children: .contain)
    .accessibilityLabel(name)
  }
}

// MARK: - Fields and sheets

/// A field to write in. On paper it is a soft area that gets a line in the accent colour while you write.
private struct InkField: ViewModifier {
  let area: Bool
  @FocusState private var writing: Bool

  func body(content: Content) -> some View {
    content
      .focused($writing)
      .padding(.horizontal, area ? 8 : 12)
      .padding(.vertical, area ? 10 : 9)
      .background(Look.text.opacity(0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
      .overlay {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
          .strokeBorder(Look.accent.opacity(writing ? 1 : 0), lineWidth: 1.2)
      }
  }
}

extension View {
  @ViewBuilder func textFieldLook() -> some View {
    if Look.isPaper {
      textFieldStyle(.plain).font(.system(size: 14)).modifier(InkField(area: false))
    } else {
      textFieldStyle(.roundedBorder).controlSize(.large)
    }
  }

  /// The same for a field of several lines, with an example in it when `example` is given (while it is empty).
  @ViewBuilder func textAreaLook(height: CGFloat, example: String?) -> some View {
    let field = scrollContentBackground(.hidden)
    if Look.isPaper {
      field.font(.system(size: 14)).lineSpacing(2).frame(height: height - 14).modifier(InkField(area: true))
        .overlay(alignment: .topLeading) { if let example { ExampleText(example, size: 14, x: 13, y: 10) } }
    } else {
      field.font(.system(size: 13)).padding(.horizontal, 5).padding(.vertical, 7).frame(height: height)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.07)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.6))
        .overlay(alignment: .topLeading) { if let example { ExampleText(example, size: 13, x: 10, y: 7) } }
    }
  }

  /// A menu with one of several choices. On paper it is a capsule like the buttons beside it.
  @ViewBuilder func menuLook() -> some View {
    if Look.isPaper { labelsHidden().controlSize(.large).buttonBorderShape(.capsule).tint(Look.text) } else { labelsHidden() }
  }

  /// The ground a sheet lies on. macOS 15 has only the dark version.
  @ViewBuilder func sheetLook() -> some View {
    if Look.isPaper {
      background { Rectangle().fill(Look.paper).ignoresSafeArea() }.foregroundStyle(Look.text).tint(Look.accent)
    } else {
      preferredColorScheme(.dark)
    }
  }

  /// A part of the page: a glass surface on macOS 15, and straight on the paper from macOS 26.
  /// `fills`: as tall as its neighbour.
  @ViewBuilder func panel(fills: Bool = false) -> some View {
    if Look.isPaper {
      padding(.top, 23).padding(.bottom, 4).frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading)
    } else {
      padding(Metrics.input).frame(maxWidth: .infinity, maxHeight: fills ? .infinity : nil, alignment: .topLeading).glassSurface()
    }
  }

  /// The heading of such a part.
  func panelHeading() -> some View {
    font(.system(size: Look.isPaper ? 16 : 15, weight: .semibold)).tracking(Look.isPaper ? -0.2 : 0)
      .foregroundStyle(Look.text).accessibilityAddTraits(.isHeader)
  }

  /// The title of a sheet.
  func sheetTitle() -> some View {
    font(.system(size: Look.isPaper ? 20 : 19, weight: .semibold)).tracking(Look.isPaper ? -0.35 : 0)
      .accessibilityAddTraits(.isHeader)
  }
}

extension Look {
  static let stone: Color = {
    if #available(macOS 26.0, *) { return GlassInk.stone }
    return .black
  }()
  static let paper: Color = {
    if #available(macOS 26.0, *) { return GlassInk.paper }
    return .black
  }()
}

private struct ExampleText: View {
  let text: String
  let size, x, y: CGFloat
  init(_ text: String, size: CGFloat, x: CGFloat, y: CGFloat) {
    self.text = text
    self.size = size
    self.x = x
    self.y = y
  }

  var body: some View {
    Text(text)
      .font(.system(size: size))
      .foregroundStyle(Look.placeholder)
      .padding(.horizontal, x)
      .padding(.vertical, y)
      .allowsHitTesting(false)
  }
}
