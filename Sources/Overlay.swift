import AppKit
import SwiftUI

// ============================================================
//  The pill on screen — in real Liquid Glass. It sits at the bottom,
//  the top, or the middle of the left or right edge (Settings).
//
//    idle         a small glass drop that grows as the pointer approaches
//    recording    waves that follow the voice
//    hands-free   ✕ · waves · ■
//    processing   a calm wave while the text is being made
//
//  Next to the pill, short messages (cards) appear when something needs saying:
//  above it, or below when the pill is at the top.
//  The panel never takes focus from the app you are typing in.
// ============================================================

final class PillModel: ObservableObject {
  @Published var phase: Dictation.Phase = .idle
  @Published var command = false
  @Published var hovering = false
  @Published var card: Card?
  @Published var showWhenIdle = true
  @Published var keyStroke = "fn"
  @Published var cardHeight: CGFloat = 0
  @Published var placement: PillPosition = .bottom
  /// The pill is being dragged to another edge right now (so the release must not count as a click).
  @Published var isDragged = false

  var level: () -> Float = { 0 }
  let waveHistory = WaveHistory()
  let flatWaveMemory = WaveHistory()
  var onPillClick: () -> Void = {}
  var onStop: () -> Void = {}
  var onCancel: () -> Void = {}
  var onCardButton: (String) -> Void = { _ in }
  var onCloseCard: () -> Void = {}

  static let panel = CGSize(width: 460, height: 250)
  static let bottomInset: CGFloat = 8
  static let airGap: CGFloat = 10
  static let page: CGFloat = 8
  /// On the side, the pill rests as an upright drop.
  static let upright = CGSize(width: 9, height: 44)

  var pill: CGSize {
    switch phase {
    case .idle: return hovering ? CGSize(width: 118, height: 30) : (placement.isSide ? Self.upright : CGSize(width: 44, height: 9))
    case .recording: return CGSize(width: command ? 104 : 88, height: 32)
    case .handsFree: return CGSize(width: 146, height: 36)
    case .processing: return CGSize(width: 88, height: 32)
    }
  }

  var pillVisible: Bool { phase != .idle || showWhenIdle }
}

// MARK: - The waves

/// Whether the pointer is over a button. (A separate class instead of @State: the app is built
/// without Xcode, and then the macro behind @State does not exist.)
final class HoverTracker: ObservableObject {
  @Published var over = false
}

/// Remembers each bar's height between frames, so the motion is smooth.
final class WaveHistory {
  var values = [Double](repeating: 0, count: 16)
  var lastTime: Double = 0
}

struct Waveform: View {
  enum Mode { case flat, isListening, processing }
  let mode: Mode
  let level: () -> Float
  var total = 11
  var color: Color = .white
  let memory: WaveHistory

  var body: some View {
    TimelineView(.animation(minimumInterval: 1.0 / 60, paused: mode == .flat)) { timestamp in
      Canvas { ctx, size in
        let t = timestamp.date.timeIntervalSinceReferenceDate
        let dt = min(0.1, max(0.001, t - memory.lastTime))
        memory.lastTime = t
        let width: CGFloat = 2.6
        let mellom = (size.width - CGFloat(total) * width) / CGFloat(max(1, total - 1))
        let maximum = size.height
        let audio = Double(level())
        for i in 0..<total {
          let middle = Double(total - 1) / 2
          let distance = abs(Double(i) - middle) / middle
          var target: Double
          switch mode {
          case .flat:
            target = 0
          case .isListening:
            // Tallest in the middle, and each bar with its own rhythm.
            let form = 0.38 + 0.62 * cos(distance * .pi / 2)
            let pulse = 0.62 + 0.38 * sin(t * (7.5 + Double(i % 4) * 1.7) + Double(i) * 1.9)
            target = min(1, pow(audio, 0.7) * form * pulse * 1.5)
          case .processing:
            target = 0.16 + 0.3 * (0.5 + 0.5 * sin(t * 5.2 - Double(i) * 0.62))
          }
          // Quick up, slower down.
          let speed = target > memory.values[i] ? 26.0 : 11.0
          memory.values[i] += (target - memory.values[i]) * min(1, dt * speed)
          let h = max(3, CGFloat(memory.values[i]) * maximum)
          let x = CGFloat(i) * (width + mellom)
          let rect = CGRect(x: x, y: (maximum - h) / 2, width: width, height: h)
          ctx.fill(Path(roundedRect: rect, cornerRadius: width / 2), with: .color(color.opacity(mode == .flat ? 0.55 : 0.96)))
        }
      }
    }
  }
}

// MARK: - The pill

struct RoundButton: View {
  let symbol: String
  var backdrop: Color = .white.opacity(0.16)
  var size: CGFloat = 9.5
  let handling: () -> Void
  @StateObject private var hoverState = HoverTracker()

  var body: some View {
    Button(action: handling) {
      Image(systemName: symbol)
        .font(.system(size: size, weight: .bold))
        .foregroundStyle(.white)
        .frame(width: 24, height: 24)
        .background(Circle().fill(backdrop).brightness(hoverState.over ? 0.12 : 0))
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .onHover { hoverState.over = $0 }
  }
}

struct Pill: View {
  @ObservedObject var m: PillModel

  /// Clear glass: what lies behind the pill shows through and bends at the edge. The dark
  /// dimming lets the white waves be read even over a white document. The edge,
  /// the sheen and the shadow are drawn by the system itself. When idle the pill can be clicked, and then
  /// the glass responds to the pointer.
  private var glass: Glass {
    let g = Glass.clear.tint(.black.opacity(0.58))
    return m.phase == .idle ? g.interactive() : g
  }

  var body: some View {
    let s = m.pill
    ZStack {
      switch m.phase {
      case .idle:
        if m.hovering {
          Waveform(mode: .flat, level: m.level, total: 13, memory: m.flatWaveMemory)
            .frame(width: 74, height: 14)
            .transition(.opacity)
        }
      case .recording:
        HStack(spacing: 7) {
          if m.command {
            Image(systemName: "sparkles")
              .font(.system(size: 10.5, weight: .semibold))
              .foregroundStyle(Color(red: 0.72, green: 0.78, blue: 1))
          }
          Waveform(mode: .isListening, level: m.level, color: m.command ? Color(red: 0.8, green: 0.85, blue: 1) : .white, memory: m.waveHistory)
            .frame(width: 56, height: 20)
        }
        .transition(.opacity)
      case .handsFree:
        HStack(spacing: 9) {
          RoundButton(symbol: "xmark", handling: m.onCancel)
          Waveform(mode: .isListening, level: m.level, memory: m.waveHistory)
            .frame(width: 56, height: 20)
          RoundButton(symbol: "stop.fill", backdrop: Color(red: 1, green: 0.27, blue: 0.23), size: 8.5, handling: m.onStop)
        }
        .transition(.opacity)
      case .processing:
        Waveform(mode: .processing, level: m.level, memory: m.waveHistory)
          .frame(width: 56, height: 20)
          .transition(.opacity)
      }
    }
    .frame(width: s.width, height: s.height)
    .glassEffect(glass, in: Capsule())
    .contentShape(Capsule().inset(by: -6))
    .onTapGesture { if m.phase == .idle, !m.isDragged { m.onPillClick() } }
    .opacity(m.pillVisible ? 1 : 0)
  }
}

// MARK: - Cards

struct CardHeight: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct CardView: View {
  let card: Card
  let onButton: (String) -> Void
  let onClose: () -> Void
  @StateObject private var hoverState = HoverTracker()

  private var symbol: (String, Color) {
    switch card.kind {
    case .info: return ("checkmark.circle.fill", Color(red: 0.42, green: 0.86, blue: 0.56))
    case .failure: return ("exclamationmark.triangle.fill", Color(red: 1, green: 0.62, blue: 0.26))
    case .hint: return ("lightbulb.fill", Color(red: 1, green: 0.84, blue: 0.4))
    }
  }

  var body: some View {
    HStack(alignment: .center, spacing: 10) {
      Image(systemName: symbol.0)
        .font(.system(size: 14, weight: .semibold))
        .foregroundStyle(symbol.1)
      VStack(alignment: .leading, spacing: 2) {
        Text(card.heading)
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.white)
          .fixedSize(horizontal: false, vertical: true)
        if !card.text.isEmpty {
          Text(card.text)
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.74))
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 4)
      if let button = card.button, let handling = card.handling {
        Button {
          onButton(handling)
        } label: {
          Text(button)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 11)
            .frame(height: 26)
            .background(Capsule().fill(.white.opacity(hoverState.over ? 0.28 : 0.18)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hoverState.over = $0 }
      }
      Button(action: onClose) {
        Image(systemName: "xmark")
          .font(.system(size: 8.5, weight: .bold))
          .foregroundStyle(.white.opacity(0.6))
          .frame(width: 20, height: 20)
          .contentShape(Circle())
      }
      .buttonStyle(.plain)
    }
    .padding(.leading, 14)
    .padding(.trailing, 8)
    .padding(.vertical, 11)
    .frame(width: card.text.isEmpty ? nil : 372)
    .fixedSize(horizontal: card.text.isEmpty, vertical: false)
    // Cards have text to be read: regular glass, which frosts what lies behind.
    // The radius is the button's capsule (13) plus the inset (11), so the corners are concentric;
    // a card with one line thus becomes a capsule itself.
    .glassEffect(.regular.tint(.black.opacity(0.36)), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    .background(GeometryReader { g in Color.clear.preference(key: CardHeight.self, value: g.size.height) })
  }
}

struct PillSurface: View {
  @ObservedObject var m: PillModel

  var body: some View {
    // One container: the glass surfaces are drawn together, and flow into each other as a card
    // or the hint grows out of the pill.
    // The pill sits at the edge it is set to, and cards and hints grow out from it, inward on the screen.
    let top = m.placement == .top
    let horizontal: HorizontalAlignment = m.placement == .left ? .leading : m.placement == .right ? .trailing : .center
    let anchor: UnitPoint = top ? .top : m.placement == .left ? .bottomLeading : m.placement == .right ? .bottomTrailing : .bottom
    GlassEffectContainer(spacing: 6) {
      VStack(alignment: horizontal, spacing: PillModel.airGap) {
        if top { Pill(m: m) } else { Spacer(minLength: 0) }
        if let card = m.card {
          CardView(card: card, onButton: m.onCardButton, onClose: m.onCloseCard)
            .id(card.id)
            .transition(.asymmetric(insertion: .scale(scale: 0.92, anchor: anchor).combined(with: .opacity), removal: .opacity))
        } else if m.phase == .idle, m.hovering, m.pillVisible, !m.isDragged {
          Text(t("Klikk eller hold \(m.keyStroke) for å diktere"))
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.94))
            .padding(.horizontal, 12)
            .frame(height: 26)
            .glassEffect(.regular.tint(.black.opacity(0.36)), in: Capsule())
            .transition(.scale(scale: 0.94, anchor: anchor).combined(with: .opacity))
        }
        if top { Spacer(minLength: 0) } else { Pill(m: m) }
      }
      .padding(top ? .top : .bottom, PillModel.bottomInset)
      .padding(.horizontal, m.placement.isSide ? PillModel.page : 0)
      .frame(
        width: PillModel.panel.width, height: PillModel.panel.height,
        alignment: Alignment(horizontal: horizontal, vertical: top ? .top : .bottom))
    }
    .onPreferenceChange(CardHeight.self) { h in
      if m.cardHeight != h { m.cardHeight = h }
    }
    .animation(.spring(response: 0.3, dampingFraction: 0.74), value: m.phase)
    .animation(.spring(response: 0.26, dampingFraction: 0.78), value: m.hovering)
    .animation(.spring(response: 0.32, dampingFraction: 0.8), value: m.card?.id)
    .animation(.easeOut(duration: 0.18), value: m.command)
    .environment(\.colorScheme, .dark)
  }
}

final class PillHostingView: NSHostingView<PillSurface> {
  // The first click should hit the button, not just “wake” the panel.
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
  override var mouseDownCanMoveWindow: Bool { false }
}

final class PillPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }

  /// macOS draws Liquid Glass matte and without refraction in windows it considers
  /// inactive, and this panel is never active: it must never take focus from the app
  /// you are typing in. AppKit asks the window whether it “has active appearance”. Here
  /// the panel always answers yes, so the pill gets the same live glass as an active window.
  /// The hook is AppKit's own and undocumented. Should it disappear, the glass simply
  /// falls back to the matte variant, and everything else works as before.
  @objc func _hasActiveAppearance() -> Bool { true }
}

// MARK: - Control

final class Overlay: NSObject {
  static let shared = Overlay()

  let model = PillModel()
  private var panel: PillPanel!
  private var observers: [Any] = []
  private var cardTimer: DispatchWorkItem?
  private var placementTimer: Timer?
  private var hiddenUntil: Date?
  private var screen: NSScreen?
  private var lastScreenCheck = Date.distantPast

  /// During development: the pill stays still in the state it is set to.
  var isDemo = false

  /// Builds the menu on right-click (set by the app, which knows the microphones).
  var buildMenu: (() -> NSMenu)?

  func start() {
    let blockSize = NSRect(origin: .zero, size: PillModel.panel)
    panel = PillPanel(contentRect: blockSize, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isMovable = false
    panel.isReleasedWhenClosed = false
    panel.ignoresMouseEvents = true
    panel.acceptsMouseMovedEvents = true
    panel.animationBehavior = .none
    panel.appearance = NSAppearance(named: .darkAqua)
    panel.isExcludedFromWindowsMenu = true

    let hostingView = PillHostingView(rootView: PillSurface(m: model))
    hostingView.frame = blockSize
    hostingView.autoresizingMask = [.width, .height]
    panel.contentView = hostingView

    model.level = { Dictation.shared.recorder.audioLevel }
    model.onPillClick = { Dictation.shared.toggleHandsFree() }
    model.onStop = { Dictation.shared.toggleHandsFree() }
    model.onCancel = { Dictation.shared.cancelFromPill() }
    model.onCardButton = { [weak self] handling in
      self?.showCard(nil)
      Dictation.shared.perform(handling)
    }
    model.onCloseCard = { [weak self] in self?.showCard(nil) }

    let migrate: (NSEvent) -> Void = { [weak self] _ in self?.pointerMoved() }
    if let g = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: migrate) { observers.append(g) }
    if let l = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: { e in migrate(e); return e }) {
      observers.append(l)
    }
    if let h = NSEvent.addLocalMonitorForEvents(
      matching: .rightMouseDown,
      handler: { [weak self] e in
        guard let self, e.window === self.panel, self.model.phase == .idle, let menu = self.buildMenu?() else { return e }
        NSMenu.popUpContextMenu(menu, with: e, for: self.panel.contentView!)
        return nil
      })
    {
      observers.append(h)
    }

    // The pill can be dragged to another edge: it follows the pointer and snaps to the nearest edge.
    if let d = NSEvent.addLocalMonitorForEvents(
      matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp],
      handler: { [weak self] e in
        guard let self else { return e }
        let p = NSEvent.mouseLocation
        switch e.type {
        case .leftMouseDown: if e.window === self.panel { self.dragPress(p) }
        case .leftMouseDragged: self.dragMove(p)
        default: self.dragRelease(p)
        }
        return e
      })
    {
      observers.append(d)
    }

    NotificationCenter.default.addObserver(self, selector: #selector(positions), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(positions), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    // A Dock that hides or moves changes where “right above the Dock” is.
    placementTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in self?.positions() }

    refresh()
    positions()
  }

  /// Follows the dictation and the settings.
  func refresh() {
    let d = Dictation.shared
    let i = Store.settings.value
    if model.phase != d.phase { model.phase = d.phase }
    if model.command != d.commandMode { model.command = d.commandMode }
    if model.showWhenIdle != i.alwaysShowPill { model.showWhenIdle = i.alwaysShowPill }
    if model.placement != i.pillPlacement {
      model.placement = i.pillPlacement
      positions()
    }
    let keyStroke = Hotkey.shortcutLabel(i)
    if model.keyStroke != keyStroke { model.keyStroke = keyStroke }
    if d.phase != .idle, model.hovering { model.hovering = false }
    updateVisibility()
    pointerMoved()
  }

  func showCard(_ k: Card?) {
    cardTimer?.cancel()
    cardTimer = nil
    model.card = k
    if k == nil { model.cardHeight = 0 }
    updateVisibility()
    if let k {
      let dismiss = DispatchWorkItem { [weak self] in
        guard let self, self.model.card?.id == k.id else { return }
        self.showCard(nil)
      }
      cardTimer = dismiss
      DispatchQueue.main.asyncAfter(deadline: .now() + k.seconds, execute: dismiss)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.pointerMoved() }
  }

  func hideForAnHour() {
    hiddenUntil = Date().addingTimeInterval(3600)
    updateVisibility()
    DispatchQueue.main.asyncAfter(deadline: .now() + 3601) { [weak self] in self?.updateVisibility() }
  }

  func showAgain() {
    hiddenUntil = nil
    updateVisibility()
  }

  var isPillHidden: Bool { (hiddenUntil ?? .distantPast) > Date() }

  private func updateVisibility() {
    guard panel != nil else { return }
    let effectivelyHidden = isPillHidden && model.phase == .idle && model.card == nil
    let isBlank = model.phase == .idle && !model.showWhenIdle && model.card == nil
    if effectivelyHidden || isBlank {
      if panel.isVisible { panel.orderOut(nil) }
    } else if !panel.isVisible {
      positions()
      panel.orderFrontRegardless()
    }
  }

  // MARK: Placement

  private func screenWithPointer() -> NSScreen? {
    let p = NSEvent.mouseLocation
    return NSScreen.screens.first { NSMouseInRect(p, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens.first
  }

  // MARK: Drag the pill to another edge

  private var dragStart: NSPoint?
  private var dragOrigin = NSPoint.zero
  private(set) var dragging = false
  var panelFrame: NSRect { panel?.frame ?? .zero }

  /// The edge nearest to a point on the screen.
  static func nearestEdge(_ p: NSPoint, screen s: NSRect) -> PillPosition {
    let distances: [(PillPosition, CGFloat)] = [(.bottom, p.y - s.minY), (.top, s.maxY - p.y), (.left, p.x - s.minX), (.right, s.maxX - p.x)]
    return distances.min { $0.1 < $1.1 }!.0
  }

  /// The mouse button went down in the panel. Only a press on the pill itself, while idle, can become a move.
  func dragPress(_ p: NSPoint) {
    dragStart = nil
    guard panel != nil, model.phase == .idle, model.pillVisible, model.card == nil,
      let pill = hotAreas().first, NSMouseInRect(p, pill, false)
    else { return }
    dragStart = p
    dragOrigin = panel.frame.origin
  }

  func dragMove(_ p: NSPoint) {
    guard let s = dragStart else { return }
    if !dragging {
      // Small movements are a click, not a move.
      guard hypot(p.x - s.x, p.y - s.y) > 8 else { return }
      dragging = true
      model.isDragged = true
    }
    panel.setFrameOrigin(NSPoint(x: (dragOrigin.x + p.x - s.x).rounded(), y: (dragOrigin.y + p.y - s.y).rounded()))
  }

  func dragRelease(_ p: NSPoint) {
    guard dragStart != nil else { return }
    dragStart = nil
    guard dragging else { return }
    dragging = false
    if let s = NSScreen.screens.first(where: { NSMouseInRect(p, $0.frame, false) }) ?? screen ?? NSScreen.main {
      let new = Self.nearestEdge(p, screen: s.frame)
      let old = Store.settings.value
      if old.pillPlacement != new {
        let i = Store.settings.modify { $0.pillPlacement = new }
        model.placement = new
        AppCore.settingsChanged(from: old, to: i)
      }
      screen = s
      let blockSize = Self.blockSize(new, screen: s.frame, visibleArea: s.visibleFrame)
      NSAnimationContext.runAnimationGroup { c in
        c.duration = 0.26
        c.timingFunction = CAMediaTimingFunction(name: .easeOut)
        panel.animator().setFrame(blockSize, display: true)
      }
    }
    // The release after a move must not start a dictation.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.model.isDragged = false }
  }

  @objc private func positions() {
    guard panel != nil, !dragging, let s = screenWithPointer() else { return }
    screen = s
    let blockSize = Self.blockSize(model.placement, screen: s.frame, visibleArea: s.visibleFrame)
    if panel.frame != blockSize { panel.setFrame(blockSize, display: true) }
  }

  // MARK: Pointer

  /// Where the panel sits for a given placement. `screen` is the whole screen, `visibleArea` is
  /// what remains once the menu bar and the Dock are subtracted.
  static func blockSize(_ placement: PillPosition, screen: NSRect, visibleArea: NSRect) -> NSRect {
    let b = PillModel.panel
    let x: CGFloat
    let y: CGFloat
    switch placement {
    case .bottom:
      // Right above the Dock (or above the screen edge when the Dock is hidden or on the side).
      x = screen.midX - b.width / 2
      y = max(visibleArea.minY, screen.minY)
    case .top:
      // Right below the menu bar.
      x = screen.midX - b.width / 2
      y = min(visibleArea.maxY, screen.maxY) - b.height
    case .left, .right:
      // Middle of the edge, inside the Dock when it is on the same side. The upright drop sits in the middle.
      x = placement == .left ? max(visibleArea.minX, screen.minX) : min(visibleArea.maxX, screen.maxX) - b.width
      y = visibleArea.midY - PillModel.bottomInset - PillModel.upright.height / 2
    }
    return NSRect(x: x.rounded(), y: y.rounded(), width: b.width, height: b.height)
  }

  /// The surfaces that should receive clicks when the panel is at `f`: first the pill, then the card.
  static func hitAreas(
    _ placement: PillPosition, panel f: NSRect, pill s: CGSize, pillVisible: Bool, idle: Bool, hovering: Bool, cardHeight: CGFloat
  ) -> [NSRect] {
    var hitAreas: [NSRect] = []
    if pillVisible {
      // A little roomier than the pill itself, so it is easy to hit and does not flicker at the edge.
      var b = max(s.width, idle ? 118 : s.width) + 20
      var h = PillModel.bottomInset + max(s.height, idle ? (hovering ? 30 : 16) : s.height) + 8
      if placement.isSide {
        // The upright drop is narrow: the zone is narrow until the pointer is over it, and equally tall the whole time.
        b = PillModel.page + (idle && !hovering ? s.width + 14 : max(s.width, idle ? 118 : s.width) + 12)
        if idle { h = PillModel.bottomInset + PillModel.upright.height + 8 }
      }
      switch placement {
      case .bottom: hitAreas.append(NSRect(x: f.midX - b / 2, y: f.minY, width: b, height: h))
      case .top: hitAreas.append(NSRect(x: f.midX - b / 2, y: f.maxY - h, width: b, height: h))
      case .left: hitAreas.append(NSRect(x: f.minX, y: f.minY, width: b, height: h))
      case .right: hitAreas.append(NSRect(x: f.maxX - b, y: f.minY, width: b, height: h))
      }
    }
    if cardHeight > 0 {
      let pillClearance = PillModel.bottomInset + (pillVisible ? s.height : 0) + PillModel.airGap
      let y = placement == .top ? f.maxY - pillClearance - cardHeight - 4 : f.minY + pillClearance - 4
      let x: CGFloat
      switch placement {
      case .bottom, .top: x = f.midX - 190
      case .left: x = f.minX + PillModel.page - 4
      case .right: x = f.maxX - PillModel.page - 376
      }
      hitAreas.append(NSRect(x: x, y: y, width: 380, height: cardHeight + 8))
    }
    return hitAreas
  }

  /// The surfaces that should receive clicks, in screen coordinates.
  private func hotAreas() -> [NSRect] {
    guard panel != nil, panel.isVisible else { return [] }
    return Self.hitAreas(
      model.placement, panel: panel.frame, pill: model.pill, pillVisible: model.pillVisible, idle: model.phase == .idle,
      hovering: model.hovering, cardHeight: model.card != nil ? model.cardHeight : 0)
  }

  private func pointerMoved() {
    guard panel != nil else { return }
    let p = NSEvent.mouseLocation
    // The pill follows the screen the pointer is on.
    if Date().timeIntervalSince(lastScreenCheck) > 0.3 {
      lastScreenCheck = Date()
      if let s = screenWithPointer(), s != screen { positions() }
    }
    guard !dragging else { return }
    let hitAreas = hotAreas()
    let inside = hitAreas.contains { NSMouseInRect(p, $0, false) }
    if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
    let overPill = model.phase == .idle && model.pillVisible && (hitAreas.first.map { NSMouseInRect(p, $0, false) } ?? false)
    // (The pill's surface always comes first when the pill is visible.)
    if !isDemo, model.hovering != overPill { model.hovering = overPill }
  }
}
