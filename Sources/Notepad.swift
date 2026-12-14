import AppKit
import SwiftUI

// ============================================================
//  The notepad: a small floating note you bring up with ⌥ S,
//  whichever app you are in. Type in it, or hold
//  the hotkey and speak: the text goes straight into the note.
//  The content is saved on the Mac and stays until you clear it.
// ============================================================

final class NotepadModel: ObservableObject {
  @Published var word = 0
  @Published var isBlank = true
  @Published var copied = false
  @Published var hotkey = "fn"
}

/// The panel can get the keyboard without Fonem becoming the frontmost app, so the app you came from
/// keeps its place and gets focus back when the note closes.
final class NotepadPanel: NSPanel {
  override var canBecomeKey: Bool { true }
  override var canBecomeMain: Bool { false }

  /// Same hook as the pill panel: the glass should be live even when Fonem is not the frontmost app.
  @objc func _hasActiveAppearance() -> Bool { true }

  override func cancelOperation(_ sender: Any?) { Notepad.shared.conceal() }

  // Fonem is not the frontmost app when the note is open, so the editing shortcuts are handled here.
  override func performKeyEquivalent(with e: NSEvent) -> Bool {
    let mod = e.modifierFlags.intersection([.command, .shift, .option, .control])
    let chars = e.charactersIgnoringModifiers?.lowercased() ?? ""
    if mod == .command {
      switch chars {
      case "v": return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
      case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
      case "x": return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
      case "a": return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
      case "z":
        firstResponder?.undoManager?.undo()
        return true
      case "w":
        Notepad.shared.conceal()
        return true
      default: break
      }
    } else if mod == [.command, .shift], chars == "z" {
      firstResponder?.undoManager?.redo()
      return true
    }
    return super.performKeyEquivalent(with: e)
  }
}

final class Notepad: NSObject, NSTextViewDelegate {
  static let shared = Notepad()

  static let size = NSSize(width: 420, height: 320)
  static let margin: CGFloat = 20
  /// Space around the glass inside the panel, so the glass's own shadow fits. It is transparent, and clicks there go to the app behind.
  static let edge: CGFloat = 16

  let model = NotepadModel()
  private var panel: NotepadPanel?
  private var scrollView: NSScrollView?
  private var textView: NSTextView?
  private let storage = FileStore<String>("notatblokk.json", standard: "")
  private var pendingSave: DispatchWorkItem?
  private var wasMoved = false
  private var isBuilt = false   // set once; also read off the main thread

  var isShown: Bool { panel?.isVisible ?? false }
  /// The note has the keyboard: then dictation should go in here and not to the app behind.
  var hasFocus: Bool { (panel?.isVisible ?? false) && (panel?.isKeyWindow ?? false) }
  var text: String { textView?.string ?? storage.value }

  // MARK: Show and hide

  func toggle() {
    if hasFocus { conceal() } else { present() }
  }

  /// `takeFocus: false` shows the note without taking the keyboard (for images during development).
  func present(takeFocus: Bool = true) {
    guard storage.ready() else { return }
    build()
    guard let panel, let textView else { return }
    model.hotkey = Hotkey.shortcutLabel(Store.settings.value)
    if !panel.isVisible, !wasMoved { panel.setFrame(Self.blockSize(screen: screenWithPointer()), display: false) }
    guard takeFocus else {
      panel.orderFrontRegardless()
      return
    }
    panel.makeKeyAndOrderFront(nil)
    panel.makeFirstResponder(textView)
    // Cursor at the end, so you can just keep typing.
    let end = (textView.string as NSString).length
    if textView.selectedRange().length == 0 { textView.setSelectedRange(NSRange(location: end, length: 0)) }
    textView.scrollRangeToVisible(textView.selectedRange())
  }

  func conceal() {
    saveNow()
    panel?.orderOut(nil)
  }

  /// Top right of the screen, below the menu bar.
  static func blockSize(screen visibleArea: NSRect) -> NSRect {
    NSRect(
      x: visibleArea.maxX - size.width - margin - edge, y: visibleArea.maxY - size.height - margin - edge,
      width: size.width + 2 * edge, height: size.height + 2 * edge)
  }

  private func screenWithPointer() -> NSRect {
    let p = NSEvent.mouseLocation
    let screen = NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
    return screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
  }

  // MARK: The content

  /// Inserts the text at the cursor (replacing what is selected). Can be undone with ⌘Z.
  func insert(_ new: String) {
    build()
    guard let textView else { return }
    textView.insertText(new, replacementRange: textView.selectedRange())
    textView.scrollRangeToVisible(textView.selectedRange())
    changed()
  }

  /// For tests: replaces the whole content, as if you had typed it yourself.
  func setText(_ new: String) {
    build()
    textView?.string = new
    changed()
  }

  func copyAll() {
    let t = text
    guard !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    Paster.copy(t)
    model.copied = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in self?.model.copied = false }
  }

  /// Clears the note. ⌘Z brings it back.
  func isBlank() {
    guard let textView else { return }
    let alt = NSRange(location: 0, length: (textView.string as NSString).length)
    guard alt.length > 0 else { return }
    textView.insertText("", replacementRange: alt)
    changed()
    panel?.makeFirstResponder(textView)
  }

  /// What dictation needs to know about where the text goes: the text around the cursor and what is selected.
  func focus() -> FocusInfo? {
    guard isBuilt else { return nil }
    if !Thread.isMainThread { return DispatchQueue.main.sync { focus() } }
    guard hasFocus, let textView else { return nil }
    return Self.focus(text: textView.string, selection: textView.selectedRange())
  }

  static func focus(text: String, selection r: NSRange) -> FocusInfo {
    var f = FocusInfo()
    f.bundleID = Bundle.main.bundleIdentifier ?? App.bundleID
    f.appName = "Notatblokk"  // Stored in the history and statistics. lang: ok
    f.notepad = true
    f.isKnownTextField = true
    let ns = text as NSString
    let location = min(max(0, r.location), ns.length)
    let end = min(ns.length, location + max(0, r.length))
    let start = max(0, location - 120)
    f.before = ns.substring(with: NSRange(location: start, length: location - start))
    f.after = ns.substring(with: NSRange(location: end, length: min(60, ns.length - end)))
    if end > location { f.selectedText = ns.substring(with: NSRange(location: location, length: min(end - location, 6000))) }
    return f
  }

  static func wordCount(_ t: String) -> Int {
    Cleanup.wordCount(t)
  }

  func textDidChange(_ notification: Notification) { changed() }

  private func changed() {
    let t = text
    model.word = Self.wordCount(t)
    model.isBlank = t.isEmpty
    pendingSave?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.saveNow() }
    pendingSave = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
  }

  func saveNow() {
    pendingSave?.cancel()
    pendingSave = nil
    guard let textView else { return }
    let t = textView.string
    if t != storage.value { storage.commit(keepingDraft: true) { $0 = t } }
  }

  func flush() -> Bool {
    saveNow()
    return storage.flush()
  }

  // MARK: Building

  private func build() {
    guard panel == nil else { return }

    let scrollView = NSTextView.scrollableTextView()
    scrollView.drawsBackground = false
    scrollView.borderType = .noBorder
    scrollView.hasVerticalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.scrollerStyle = .overlay
    scrollView.appearance = NSAppearance(named: .darkAqua)
    guard let t = scrollView.documentView as? NSTextView else { return }
    t.delegate = self
    t.isRichText = false
    t.importsGraphics = false
    t.allowsUndo = true
    t.drawsBackground = false
    t.font = .systemFont(ofSize: 14)
    t.textColor = NSColor.white.withAlphaComponent(0.94)
    t.insertionPointColor = .white
    t.textContainerInset = NSSize(width: 13, height: 6)
    t.isAutomaticQuoteSubstitutionEnabled = false
    t.isAutomaticDashSubstitutionEnabled = false
    t.isAutomaticSpellingCorrectionEnabled = false
    t.isAutomaticTextReplacementEnabled = false
    t.isContinuousSpellCheckingEnabled = false
    t.isGrammarCheckingEnabled = false
    t.selectedTextAttributes = [.backgroundColor: NSColor.white.withAlphaComponent(0.26)]
    let paragraphs = NSMutableParagraphStyle()
    paragraphs.lineSpacing = 3
    t.defaultParagraphStyle = paragraphs
    t.typingAttributes = [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.white.withAlphaComponent(0.94), .paragraphStyle: paragraphs]
    t.string = storage.value
    self.scrollView = scrollView
    textView = t
    model.word = Self.wordCount(t.string)
    model.isBlank = t.string.isEmpty

    let p = NotepadPanel(
      contentRect: Self.blockSize(screen: NSRect(x: 0, y: 0, width: 1440, height: 900)),
      styleMask: [.borderless, .nonactivatingPanel, .resizable], backing: .buffered, defer: false)
    p.isFloatingPanel = true
    p.level = .floating
    p.hidesOnDeactivate = false
    p.becomesKeyOnlyIfNeeded = false
    p.isOpaque = false
    p.backgroundColor = .clear
    p.hasShadow = false
    p.isReleasedWhenClosed = false
    p.animationBehavior = .utilityWindow
    p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    p.minSize = NSSize(width: 300 + 2 * Self.edge, height: 200 + 2 * Self.edge)
    p.maxSize = NSSize(width: 760 + 2 * Self.edge, height: 820 + 2 * Self.edge)
    let hostingView = NSHostingView(rootView: NotepadSurface(m: model, scrollView: scrollView))
    hostingView.frame = NSRect(origin: .zero, size: p.frame.size)
    hostingView.autoresizingMask = [.width, .height]
    p.contentView = hostingView
    panel = p
    isBuilt = true
    NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: p, queue: .main) { [weak self] _ in
      if self?.panel?.isVisible == true { self?.wasMoved = true }
    }
  }
}

// MARK: - Appearance

/// The text field (AppKit), so dictation can insert text exactly at the cursor.
private struct NotepadTextView: NSViewRepresentable {
  let scrollView: NSScrollView
  func makeNSView(context: Context) -> NSScrollView { scrollView }
  func updateNSView(_ v: NSScrollView, context: Context) {}
}

/// The top of the note is the handle: drag it to move the note.
private struct DragHandle: NSViewRepresentable {
  final class Surface: NSView {
    override func mouseDown(with e: NSEvent) { window?.performDrag(with: e) }
  }
  func makeNSView(context: Context) -> Surface { Surface() }
  func updateNSView(_ v: Surface, context: Context) {}
}

private struct NotepadButton: View {
  let symbol: String
  let help: String
  let handling: () -> Void
  @StateObject private var hoverState = HoverTracker()

  var body: some View {
    Button(action: handling) {
      Image(systemName: symbol)
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.white.opacity(hoverState.over ? 0.95 : 0.66))
        .frame(width: 26, height: 26)
        .background(Circle().fill(.white.opacity(hoverState.over ? 0.18 : 0.08)))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .onHover { hoverState.over = $0 }
    .help(help)
  }
}

struct NotepadSurface: View {
  @ObservedObject var m: NotepadModel
  let scrollView: NSScrollView

  private var form: RoundedRectangle { RoundedRectangle(cornerRadius: 26, style: .continuous) }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 7) {
        Image(systemName: "note.text")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.white.opacity(0.7))
        Text(t("Notatblokk"))
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.white)
        if m.word > 0 {
          Text(m.word == 1 ? t("1 ord") : t("\(Formatting.numbers(m.word)) ord"))
            .font(.system(size: 11).monospacedDigit())
            .foregroundStyle(.white.opacity(0.46))
        }
        Spacer(minLength: 8)
        NotepadButton(symbol: m.copied ? "checkmark" : "doc.on.doc", help: t("Kopier alt")) { Notepad.shared.copyAll() }
        NotepadButton(symbol: "trash", help: t("Tøm notatet (⌘Z angrer)")) { Notepad.shared.isBlank() }
        NotepadButton(symbol: "xmark", help: t("Lukk (esc eller ⌥ S)")) { Notepad.shared.conceal() }
      }
      .padding(.leading, 16)
      .padding(.trailing, 11)
      .frame(height: 46)
      .background(DragHandle())

      Rectangle().fill(.white.opacity(0.09)).frame(height: 1).padding(.horizontal, 14)

      ZStack(alignment: .topLeading) {
        NotepadTextView(scrollView: scrollView)
        if m.isBlank {
          Text(t("Skriv her, eller hold \(m.hotkey) og snakk."))
            .font(.system(size: 14))
            .foregroundStyle(.white.opacity(0.36))
            .padding(.leading, 18)
            .padding(.top, 6)
            .allowsHitTesting(false)
        }
      }
      .padding(.top, 8)
      .padding(.bottom, 12)
      .padding(.horizontal, 2)
    }
    .glass(.regular, tint: .black.opacity(0.4), floating: true, in: form)
    .padding(Notepad.edge)
    .preferredColorScheme(.dark)
  }
}
