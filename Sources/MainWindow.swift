import AppKit
import SwiftUI

// ============================================================
//  The main window.
//
//  An ordinary macOS window that shows the SwiftUI interface.
//  The sidebar, toolbar, buttons and search field are the system's
//  own, so they get Liquid Glass the way Apple draws it: the glass
//  sits in the layer for navigation and controls, above the content.
//
//  The app lives in the menu bar. It gets a place in the Dock only while the window
//  is open.
// ============================================================

/// Is the user in another app in full screen right now? Then Fonem should not bring up a window unprompted.
/// Asks the frontmost app for its focused window (requires Accessibility; without it the answer is no).
enum FullScreen {
  /// For debugging: what each lookup answered.
  static func explain() -> String {
    let ws = NSWorkspace.shared
    var lines = ["har Tilgjengelighet: \(AXIsProcessTrusted())", "menylinjeeier: \(ws.menuBarOwningApplication?.localizedName ?? "-")", "foran: \(ws.frontmostApplication?.localizedName ?? "-")"]  // Debugging only. lang: ok
    if let app = ws.menuBarOwningApplication ?? ws.frontmostApplication {
      let el = AXUIElementCreateApplication(app.processIdentifier)
      for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute, kAXWindowsAttribute] {
        var v: CFTypeRef?
        let code = AXUIElementCopyAttributeValue(el, name as CFString, &v)
        var extra = ""
        if code == .success, let v {
          let allWindows: [AXUIElement] = CFGetTypeID(v) == AXUIElementGetTypeID() ? [v as! AXUIElement] : ((v as? [AXUIElement]) ?? [])
          extra = allWindows.map { w -> String in
            var f: CFTypeRef?
            let k = AXUIElementCopyAttributeValue(w, "AXFullScreen" as CFString, &f)
            return "fullskjerm=\((f as? Bool).map { "\($0)" } ?? "feil \(k.rawValue)")"
          }.joined(separator: ", ")
        }
        lines.append("\(name): kode \(code.rawValue) \(extra)")
      }
    }
    lines.append("svar: \(before())")
    return lines.joined(separator: "\n")
  }

  static func before() -> Bool {
    // The app that owns the menu bar, not the “frontmost app”: with the screen locked it is the login window.
    let ws = NSWorkspace.shared
    guard let app = ws.menuBarOwningApplication ?? ws.frontmostApplication, app.processIdentifier != getpid() else { return false }
    let el = AXUIElementCreateApplication(app.processIdentifier)
    func isFullScreen(_ win: AXUIElement) -> Bool {
      var f: CFTypeRef?
      guard AXUIElementCopyAttributeValue(win, "AXFullScreen" as CFString, &f) == .success else { return false }
      return (f as? Bool) ?? false
    }
    // The focused window, otherwise the main window (with the screen locked no window has focus).
    for name in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
      var v: CFTypeRef?
      if AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success, let v, CFGetTypeID(v) == AXUIElementGetTypeID() {
        return isFullScreen(v as! AXUIElement)
      }
    }
    return false
  }
}

final class MainWindow: NSObject, NSWindowDelegate {
  static let shared = MainWindow()

  private(set) var win: NSWindow?
  private var statusTimer: Timer?
  private let model = AppModel.shared

  var isShown: Bool { win?.isVisible ?? false }

  // MARK: Show and hide

  /// Brings up the window. `activate: false` shows it without taking focus from the app the user is in.
  func present(page: String? = nil, activate: Bool = true) {
    if let page { model.goTo(page) }
    model.refresh()
    // As long as the app only lives in the menu bar, macOS puts its windows on top of whatever is in front,
    // including another app in full screen, and there they stay in front. The app must be a regular app
    // BEFORE the window is created and shown (measured: a window created while the app lives in the menu bar ends up in
    // the full-screen space regardless). Then it opens on the desktop like every other window.
    // The switch takes a moment to kick in.
    if NSApp.activationPolicy() != .regular {
      NSApp.setActivationPolicy(.regular)
      DispatchQueue.main.asyncAfter(deadline: .now() + Self.dockDelay) { self.bringForward(activate: activate) }
    } else {
      bringForward(activate: activate)
    }
  }

  static let dockDelay: TimeInterval = 0.3

  /// The window with the feedback form open. The form waits until the window is there to show it on.
  func giveFeedback() {
    let open = isShown
    present()
    DispatchQueue.main.asyncAfter(deadline: .now() + (open ? 0 : Self.dockDelay + 0.4)) { self.model.giveFeedback() }
  }

  /// The window with the question about updating open.
  func showUpdate() {
    let open = isShown
    present()
    DispatchQueue.main.asyncAfter(deadline: .now() + (open ? 0 : Self.dockDelay + 0.4)) {
      if Updates.shared.available != nil { Updates.shared.isPresented = true }
    }
  }

  private func bringForward(activate: Bool) {
    if win == nil { build() }
    guard let win else { return }
    if win.isMiniaturized { win.deminiaturize(nil) }
    if activate {
      win.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
    } else {
      win.orderFront(nil)
    }
    startStatusTimer()
  }

  func dismiss() { win?.performClose(nil) }

  private func build() {
    let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
    let size = NSSize(width: min(1080, screen.width - 60), height: min(740, screen.height - 60))
    let v = NSWindow(
      contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    v.title = App.name
    v.titlebarAppearsTransparent = true
    v.minSize = NSSize(width: 900, height: 600)
    v.isReleasedWhenClosed = false
    v.collectionBehavior = [.fullScreenPrimary, .managed]
    v.tabbingMode = .disallowed
    v.delegate = self

    // The toolbar, title and search field from SwiftUI are attached to the window.
    let hostingView = NSHostingController(rootView: RootView(m: model))
    hostingView.sceneBridgingOptions = [.all]
    v.contentViewController = hostingView
    v.setContentSize(size)
    v.center()
    v.setFrameAutosaveName("TaleVindu")
    win = v
  }

  // MARK: The window

  func windowWillClose(_ notification: Notification) {
    statusTimer?.invalidate()
    statusTimer = nil
    model.windowClosed()
    // Back to the menu bar: no icon in the Dock when the window is closed. The window is released,
    // so the next opening creates a new one after the app has become a regular app again (see `present`).
    DispatchQueue.main.async {
      if !(self.win?.isVisible ?? false) {
        NSApp.setActivationPolicy(.accessory)
        self.win?.delegate = nil
        self.win?.contentViewController = nil
        self.win = nil
      }
    }
  }

  // MARK: Updates from the app

  /// Something in the app has changed (settings, model, permissions).
  func sendState() {
    guard isShown else { return }
    model.refresh()
  }

  func phaseChanged() {
    guard isShown else { return }
    model.phaseChanged()
  }

  func rowAdded(_ row: HistoryEntry) {
    guard isShown else { return }
    model.rowAdded(row)
  }

  func captured(_ h: Hotkey.Event) { model.captured(h) }

  func testLevel(_ n: Float) { model.testLevel(n) }

  /// Permissions and other apps can change outside the app: check while the window is open.
  private func startStatusTimer() {
    statusTimer?.invalidate()
    statusTimer = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: true) { [weak self] _ in
      guard let self, self.isShown else { return }
      self.model.refreshStatus()
    }
  }
}
