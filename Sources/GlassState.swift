import AppKit
import SwiftUI

@available(macOS 26.0, *)
enum GlassInk {
  static func rgb(_ hex: Int) -> NSColor {
    NSColor(
      srgbRed: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
      blue: Double(hex & 255) / 255, alpha: 1)
  }
  static func pair(_ dark: Int, _ light: Int) -> Color {
    Color(
      nsColor: NSColor(name: nil) { appearance in
        rgb(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
      })
  }
  static let paper = pair(0x151516, 0xfcfbf8)
  static let stone = pair(0x222225, 0xf6f4f1)
  static let text = pair(0xf5f4ef, 0x1b1b1b)
  static let grey = pair(0xb5b4b2, 0x686762)
  static let accent = pair(0xffa26d, 0xa83705)
  static let line = text.opacity(0.105)
}

@available(macOS 26.0, *)
enum GlassPage: String, CaseIterable, Identifiable {
  case home = "hjem"
  case meetings = "moter"
  case insights = "innsikt"
  case words = "ordbok"
  case snippets = "snarveier"
  case style = "stil"
  case settings = "innstillinger"
  var id: String { rawValue }
  var title: String {
    switch self {
    case .home: t("Diktering")
    case .meetings: t("Møter")
    case .insights: t("Innsikt")
    case .words: t("Ordbok")
    case .snippets: t("Snarveier")
    case .style: t("Stil")
    case .settings: t("Innstillinger")
    }
  }
  var icon: String {
    switch self {
    case .home: "waveform"
    case .meetings: "person.2"
    case .insights: "chart.xyaxis.line"
    case .words: "book"
    case .snippets: "bolt"
    case .style: "slider.horizontal.3"
    case .settings: "gearshape"
    }
  }
  var search: String? {
    switch self {
    case .home: t("Søk i historikken")
    case .meetings: t("Søk i møter")
    case .words: t("Søk i ordboka")
    case .snippets: t("Søk i snarveier")
    default: nil
    }
  }
}

/// Stays alive when the window closes into the menu bar. Private drafts and
/// failed recordings never enter the preference file.
@available(macOS 26.0, *)
final class GlassState: ObservableObject {
  static let shared = GlassState()

  struct Preferences: Codable {
    var appearance = Appearance.system
    var compact = false
    var bookmarks: Set<String> = []
    init() {}
    init(from decoder: Decoder) throws {
      let c = try decoder.container(keyedBy: CodingKeys.self)
      appearance = try c.decodeIfPresent(Appearance.self, forKey: .appearance) ?? .system
      compact = try c.decodeIfPresent(Bool.self, forKey: .compact) ?? false
      bookmarks = try c.decodeIfPresent(Set<String>.self, forKey: .bookmarks) ?? []
    }
  }
  private let preferences = FileStore("glass.json", standard: Preferences())
  init() {
    let saved = preferences.value
    theme = saved.appearance
    paperMode = saved.compact
    stars = saved.bookmarks
  }
  func reconcile(_ rows: [HistoryEntry]) {
    let ids = Set(rows.map(\.id))
    let all = ids.union(drafts.map(\.id))
    let saved = stars.intersection(ids)
    if preferences.value.bookmarks != saved && Store.history.ready() {
      preferences.commit { $0.bookmarks = saved }
    }
    if !stars.isSubset(of: all) { stars.formIntersection(all) }
    if let selected, !all.contains(selected) { self.selected = nil }
    if let receipt = copyReceipt, !all.contains(receipt.id) { copyReceipt = nil }
    let audio = Set(rows.lazy.filter(\.hasAudio).map(\.id))
    if let id = player.id, !(player.reading ? all : audio).contains(id) { player.stop() }
    if !pendingAudio.isSubset(of: audio) { pendingAudio.formIntersection(audio) }
    if !failedAudio.isSubset(of: audio) { failedAudio.formIntersection(audio) }
    if !Set(amplitudes.keys).isSubset(of: audio) { amplitudes = amplitudes.filter { audio.contains($0.key) } }
  }

  func receive(_ row: HistoryEntry, _ m: AppModel) {
    guard editing == nil, !busy, m.searchText.isEmpty, !onlyStars, !player.playing, !player.reading else { return }
    selected = row.id
    if m.page == "hjem" { preparePlayback(row) }
  }

  @Published var editing: HistoryEntry?
  @Published var revised = ""
  @Published var stage: GlassCaptureStage = .idle
  var recording: Bool { stage == .listening }
  var preparing: Bool { stage == .permission || stage == .starting }
  var transcribing: Bool { stage == .writing }
  var busy: Bool { stage != .idle }
  var recorder = Recorder()
  let input = GlassInputSignal()
  var work: Task<Void, Never>?
  var retainedAudio: [Float]?
  var keepForRetry = false
  var permissionRequest: UUID?
  var captureSettings: Settings?
  var decoding: Session?
  @Published var amplitudes: [String: [CGFloat]] = [:]
  @Published var showStatus = false
  var working: Bool { preparing || recording || transcribing || stage == .cancelling }
  @Published var editingError: String?
  @Published var copyReceipt: CopyReceipt?
  var copyReset: Task<Void, Never>?
  var pasteboard: NSPasteboard = .general
  let player = GlassClipPlayer()
  weak var window: NSWindow?
  @Published var drafts: [HistoryEntry] = []
  let audioIO = DispatchQueue(label: "app.fonem.glass.playback", qos: .userInitiated)
  @Published var pendingAudio: Set<String> = []
  @Published var failedAudio: Set<String> = []
  @Published var selected: String?
  @Published var onlyStars = false
  @Published var stars: Set<String> = []
  @Published var removal: Removal?
  enum Removal: Identifiable {
    case row(HistoryEntry)
    case meeting(MeetingNote)
    case word(DictionaryEntry)
    case snippet(Snippet)
    case draft(HistoryEntry)
    case transcribe(HistoryEntry)
    var id: String { title }
    var title: String {
      switch self {
      case .row: t("Slette dikteringen?")
      case .meeting: t("Slette møtenotatet?")
      case .word: t("Slette ordet?")
      case .snippet: t("Slette snarveien?")
      case .draft: t("Forkaste utkastet?")
      case .transcribe: t("Transkribere på nytt?")
      }
    }
    var message: String {
      switch self {
      case .transcribe: t("Ny tekst erstatter både den redigerte teksten og originalen. Opptaket beholdes.")
      case .draft: t("Dette er den eneste kopien i Fonem. Teksten kan ikke hentes tilbake.")
      case .row: t("Teksten og eventuell lyd fjernes fra historikken. Statistikken beholdes.")
      default: t("Dette kan ikke angres.")
      }
    }
    var confirm: String {
      switch self {
      case .transcribe: t("Transkriber på nytt")
      case .draft: t("Forkast")
      default: t("Slett")
      }
    }
    func perform(_ m: AppModel, state: GlassState) {
      state.player.stop()
      state.copyReceipt = nil
      switch self {
      case .draft(let row): state.drafts.removeAll { $0.id == row.id }
      case .row(let row): m.delete(row)
      case .meeting(let note): m.delete(note)
      case .word(let word): m.deleteWord(word)
      case .snippet(let snippet): m.deleteSnippet(snippet)
      case .transcribe(let row):
        guard state.canPlay(row), m.busy == nil else { return }
        m.rawShown.remove(row.id)
        m.retry(row)
      }
      state.reconcile(m.rows)
      let ids = Set((state.drafts + m.rows).map(\.id))
      m.rawShown.formIntersection(ids)
      if !ids.contains(state.selected ?? "") { state.selected = state.rows(m).first?.id }
    }
  }

  @Published var history = false
  @Published var theme: Appearance = .system {
    didSet {
      window?.appearance = theme.appearance
      preferences.commit { $0.appearance = theme }
    }
  }
  enum Appearance: String, CaseIterable, Codable {
    case system, light, dark
    var title: String {
      switch self {
      case .system: t("Automatisk")
      case .light: t("Lys")
      case .dark: t("Mørk")
      }
    }
    var appearance: NSAppearance? {
      switch self {
      case .system: nil
      case .light: NSAppearance(named: .aqua)
      case .dark: NSAppearance(named: .darkAqua)
      }
    }
  }
  @Published var find = 0
  @Published var paperMode = false {
    didSet { preferences.commit { $0.compact = paperMode } }
  }
  func showAll(_ m: AppModel) {
    onlyStars = false
    m.searchText = ""
  }
  func focus(_ m: AppModel) -> HistoryEntry? {
    let list = rows(m)
    return list.first(where: { $0.id == selected }) ?? list.first
  }
  func step(_ offset: Int, _ m: AppModel) {
    let entries = rows(m)
    guard let current = focus(m), let i = entries.firstIndex(where: { $0.id == current.id }),
      entries.indices.contains(i + offset)
    else { return }
    chooseRow(entries[i + offset])
  }
  func open(_ page: GlassPage, _ m: AppModel) {
    guard !working else { return }
    if m.page == page.rawValue { return }
    window?.makeFirstResponder(nil)
    player.stop()
    if page != .home {
      history = false
      onlyStars = false
    }
    m.goTo(page.rawValue)
  }
  func toggleHistory(_ m: AppModel) {
    guard !busy else { return }
    if m.page != "hjem" { open(.home, m) }
    if history {
      window?.makeFirstResponder(nil)
      selected = focus(m)?.id ?? selected
      showAll(m)
    }
    history.toggle()
  }
  func isDraft(_ row: HistoryEntry) -> Bool { drafts.contains { $0.id == row.id } }
  func remove(_ row: HistoryEntry) { removal = isDraft(row) ? .draft(row) : .row(row) }

  struct CopyReceipt: Equatable {
    let id: String
    let original: Bool
    let text: String
  }
  func version(_ row: HistoryEntry, _ m: AppModel) -> CopyReceipt {
    let raw = m.rawShown.contains(row.id)
    return CopyReceipt(id: row.id, original: raw, text: raw ? row.raw : row.text)
  }
  func copy(_ row: HistoryEntry, _ m: AppModel) {
    // Resolve the current version again when a menu closes.
    guard !busy, let current = (drafts + m.rows).first(where: { $0.id == row.id }) else { return }
    let receipt = version(current, m)
    pasteboard.clearContents()
    guard pasteboard.setString(receipt.text, forType: .string) else {
      m.si(t("Klarte ikke å kopiere. Prøv igjen."), failure: true)
      return
    }
    copyReset?.cancel()
    copyReceipt = receipt
    let feedback = receipt.original ? t("Originaltekst kopiert") : t("Tekst kopiert")
    if current.id != focus(m)?.id { m.si(feedback) } else { announce(feedback) }
    copyReset = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(1.55))
      if !Task.isCancelled { self?.copyReceipt = nil }
    }
  }
  func announce(_ message: String) {
    guard let window else { return }
    NSAccessibility.post(
      element: window, notification: .announcementRequested,
      userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
  }
  func star(_ row: HistoryEntry) {
    if stars.contains(row.id) {
      if onlyStars && focus(.shared)?.id == row.id {
        selected = row.id
        onlyStars = false
      }
      stars.remove(row.id)
    } else {
      stars.insert(row.id)
    }
    guard !isDraft(row) else { return }
    if !preferences.commit({ prefs in
      if stars.contains(row.id) { prefs.bookmarks.insert(row.id) }
      else { prefs.bookmarks.remove(row.id) }
    }) {
      if stars.contains(row.id) { stars.remove(row.id) } else { stars.insert(row.id) }
    }
  }
  func rows(_ m: AppModel) -> [HistoryEntry] {
    let query = m.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    if !onlyStars && query.isEmpty { return drafts.isEmpty ? m.rows : drafts + m.rows }
    return (drafts + m.rows).filter { row in
      (!onlyStars || stars.contains(row.id))
        && (query.isEmpty || Formatting.appName(row.app).localizedCaseInsensitiveContains(query)
          || version(row, m).text.localizedCaseInsensitiveContains(query))
    }
  }
  private func reveal(_ row: HistoryEntry, _ m: AppModel) {
    selected = row.id
    if !rows(m).contains(where: { $0.id == row.id }) {
      m.searchText = ""
      if !stars.contains(row.id) { onlyStars = false }
    }
  }
  func toggleVersion(_ row: HistoryEntry, _ m: AppModel) {
    guard !row.raw.isEmpty else { return }
    if player.reading { player.stop() }
    m.toggleRaw(row.id)
    reveal(row, m)
  }
  func edit(_ row: HistoryEntry, in m: AppModel = .shared) {
    guard !busy, m.busy != row.id else { return }
    window?.makeFirstResponder(nil)
    if player.reading || player.id != row.id { player.stop() }
    preparePlayback(row)
    editingError = nil
    revised = version(row, m).text
    editing = row
  }
  func cancelEdit() {
    editing = nil
    revised = ""
    editingError = nil
  }
  func save(_ row: HistoryEntry, in m: AppModel) {
    let result = revised.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !result.isEmpty else { return }
    guard editing?.id == row.id else { return }
    let inMemory = isDraft(row)
    func update(_ list: inout [HistoryEntry]) {
      guard let index = list.firstIndex(where: { $0.id == row.id }) else { return }
      if list[index].raw.isEmpty { list[index].raw = list[index].text }
      list[index].text = result
      list[index].word = Cleanup.wordCount(result)
    }
    if inMemory {
      update(&drafts)
    } else if !Store.history.value.contains(where: { $0.id == row.id })
      || !Store.history.commit(update)
    {
      editingError = t("Kunne ikke lagre. Kopier teksten eller prøv igjen.")
      announce(editingError!)
      return
    }
    cancelEdit()
    m.rawShown.remove(row.id)
    m.refresh()
    reveal(row, m)
    m.si(inMemory ? t("Utkastet er oppdatert i minnet") : t("Endringen er lagret"))
  }
  func chooseRow(_ row: HistoryEntry) {
    window?.makeFirstResponder(nil)
    if player.id != row.id { player.stop() }
    selected = row.id
    preparePlayback(row)
  }
}

@available(macOS 26.0, *)
struct GlassRule: View {
  @Environment(\.displayScale) var scale
  var body: some View {
    Rectangle().fill(GlassInk.line).frame(height: max(1 / scale, 0.75)).accessibilityHidden(true)
  }
}

@available(macOS 26.0, *)
struct GlassSectionHeading: View {
  let title: String
  init(_ title: String) { self.title = title }
  var body: some View {
    Text(title).font(.system(size: 16, weight: .semibold)).tracking(-0.2)
      .padding(.top, 23).padding(.bottom, 9).accessibilityAddTraits(.isHeader)
  }
}

@available(macOS 26.0, *)
struct GlassInkButton: PrimitiveButtonStyle {
  var prominent = false
  @ViewBuilder func makeBody(configuration: Configuration) -> some View {
    if prominent {
      Button(configuration).buttonStyle(FilledAction())
    } else {
      Button(configuration).buttonStyle(.glass).controlSize(.large).tint(nil)
    }
  }
}

@available(macOS 26.0, *)
private struct FilledAction: ButtonStyle {
  @Environment(\.isEnabled) var enabled
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.font(.system(size: 13, weight: .medium))
      .padding(.horizontal, 15).frame(minHeight: 30)
      .foregroundStyle(GlassInk.paper).background(GlassInk.text, in: Capsule())
      .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.75 : 1)
      .contentShape(Capsule())
  }
}

@available(macOS 26.0, *)
struct GlassTactile: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label.opacity(configuration.isPressed ? 0.65 : 1).contentShape(Rectangle())
  }
}

// Use the property wrapper when building with the standalone Command Line Tools.
// The SDK's same-named State macro requires an Xcode compiler plugin.
@available(macOS 26.0, *)
typealias GlassLocalState<T> = SwiftUI.State<T>

@available(macOS 26.0, *)
extension GlassState {
  func confirmQuit() -> Bool {
    let edited = editing.map { revised != version($0, .shared).text } ?? false
    guard edited || retainedAudio != nil || !drafts.isEmpty else { return true }
    let alert = NSAlert()
    alert.messageText = t("Avslutte Fonem?")
    alert.informativeText = t("Utkast i minnet, ulagrede endringer og opptak som venter på et nytt forsøk, går tapt.")
    alert.addButton(withTitle: t("Fortsett i Fonem"))
    alert.addButton(withTitle: t("Forkast og avslutt")).hasDestructiveAction = true
    if alert.runModal() == .alertSecondButtonReturn { return true }
    AppModel.shared.goTo("hjem")
    MainWindow.shared.present()
    return false
  }
}
