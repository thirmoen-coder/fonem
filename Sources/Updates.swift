import AppKit
import CryptoKit
import Security
import SwiftUI

// ============================================================
//  New versions. Once a day Fonem asks GitHub which release is the
//  latest. Nothing about the user is sent, and the check can be turned
//  off under Settings → About. When there is a newer one, Fonem says
//  so, and can replace itself: the file is downloaded, checked against
//  the checksum on GitHub, and put where the old app was. If anything
//  fails on the way, the old app stays as it was.
// ============================================================

struct AppRelease: Equatable {
  var version: String
  var page: URL

  /// “1.10” is newer than “1.9”, and “1.2” is the same as “1.2.0”.
  static func isNewer(_ a: String, than b: String) -> Bool {
    let x = numbers(a), y = numbers(b)
    guard !x.isEmpty, !y.isEmpty else { return false }
    for n in 0..<max(x.count, y.count) {
      let p = n < x.count ? x[n] : 0, q = n < y.count ? y[n] : 0
      if p != q { return p > q }
    }
    return false
  }

  /// “v1.2” → [1, 2]. Anything else than numbers and dots gives nothing.
  static func numbers(_ s: String) -> [Int] {
    let parts = (s.hasPrefix("v") ? String(s.dropFirst()) : s).split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
    return parts.contains { $0 == nil || $0! < 0 } ? [] : parts.compactMap { $0 }
  }

  /// “v1.3” on a page on GitHub, when it is a version number.
  init?(tag: String) {
    let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    guard !Self.numbers(version).isEmpty else { return nil }
    self.version = version
    guard let page = URL(string: "https://github.com/thirmoen-coder/fonem/releases/tag/v\(version)") else { return nil }
    self.page = page
  }
}

final class Updates: ObservableObject {
  static let shared = Updates()

  enum Step: Equatable { case idle, downloading, installing, restarting }

  /// The newer version, when there is one.
  @Published private(set) var available: AppRelease?
  @Published private(set) var step: Step = .idle
  @Published private(set) var isChecking = false
  @Published private(set) var percent: Int?
  @Published var failure = ""
  private var operation: Task<Void, Never>?
  private var deadline: Task<Void, Never>?
  private var attempt: UUID?
  private let installTimeout: Duration

  init(installTimeout: Duration = .seconds(90)) {
    self.installTimeout = installTimeout
  }
  /// What the last “Check Now” said.
  @Published var answer = ""
  @Published var isPresented = false
  @Published var reviewAccess = false

  static let installLine = "curl -fsSL https://fonem.app/install.sh | zsh"
  private static let repo = "thirmoen-coder/fonem"
  private static let day: TimeInterval = 24 * 3600

  private var timer: Timer?

  /// In test runs with their own data nothing is fetched, unless the test gives an address of its own.
  static let testAddress: String? = {
    let environment = ProcessInfo.processInfo.environment
    return environment["FONEM_DATA"] != nil ? environment["FONEM_OPPDATERING"] : nil
  }()
  private static var isTest: Bool { ProcessInfo.processInfo.environment["FONEM_DATA"] != nil }

  // MARK: What is remembered between launches

  private enum Key { static let checked = "oppdateringSjekket", found = "oppdateringFunnet", told = "oppdateringVarslet", toldWhen = "oppdateringVarsletNaar", from = "oppdatertFra", target = "oppdatertTil", lastRun = "sistKjorteVersjon" }
  private var memory: UserDefaults { .standard }

  // MARK: When

  // Older versions only recorded in-app updates. Also cover a manual installation
  // over an existing copy, but let onboarding handle a new installation.
  static func shouldReviewAccess(from previous: String?, to current: String, onboarded: Bool,
                                 microphone: Bool, accessibility: Bool) -> Bool {
    guard onboarded, !microphone || !accessibility else { return false }
    return previous.map { AppRelease.isNewer(current, than: $0) } ?? true
  }

  static func reachedTarget(from old: String, current: String, target: String?) -> Bool {
    AppRelease.isNewer(current, than: old) && !(target.map { AppRelease.isNewer($0, than: current) } ?? false)
  }

  /// Called once when the app has started.
  func start() {
    guard !Self.isTest else { return }
    let previous = memory.string(forKey: Key.from) ?? memory.string(forKey: Key.lastRun)
    reviewAccess = Self.shouldReviewAccess(from: previous, to: App.version, onboarded: Store.settings.value.onboardingDone,
                                           microphone: Permissions.hasMicrophone, accessibility: Permissions.hasAccessibility)
    // A login launch may never show the window. Keep the reminder pending
    // until access is restored or the user dismisses it.
    if !reviewAccess { memory.set(App.version, forKey: Key.lastRun) }
    if let found = memory.string(forKey: Key.found), let r = AppRelease(tag: found), AppRelease.isNewer(r.version, than: App.version) { available = r }
    if let old = memory.string(forKey: Key.from) {
      let target = memory.string(forKey: Key.target)
      memory.removeObject(forKey: Key.from)
      memory.removeObject(forKey: Key.target)
      if Self.reachedTarget(from: old, current: App.version, target: target) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { AppModel.shared.si(t("Fonem er oppdatert til \(App.version)")) }
      } else {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
          AppModel.shared.si(t("En eldre versjon av Fonem startet. Åpne den oppdaterte appen fra Programmer."), failure: true)
        }
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 20) { self.tick() }
    timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { [weak self] _ in self?.tick() }
  }

  func finishAccessReview() {
    guard reviewAccess else { return }
    reviewAccess = false
    if !Self.isTest { memory.set(App.version, forKey: Key.lastRun) }
  }

  private func tick() {
    guard Store.settings.value.checkUpdates else { return }
    let last = memory.object(forKey: Key.checked) as? Date ?? .distantPast
    // A clock that has been set back must not stop the check for good.
    let age = Date().timeIntervalSince(last)
    if age > Self.day || age < 0 { check() } else { tell() }
  }

  // MARK: The check

  /// `done` gets true when GitHub answered.
  func check(_ done: ((Bool) -> Void)? = nil) {
    guard !isChecking else { return }
    isChecking = true
    Task {
      let latest = await Self.latest()
      await MainActor.run {
        self.isChecking = false
        if let latest {
          if !Self.isTest { self.memory.set(Date(), forKey: Key.checked) }
          let isNew = AppRelease.isNewer(latest.version, than: App.version)
          self.available = isNew ? latest : nil
          if !Self.isTest { if isNew { self.memory.set(latest.version, forKey: Key.found) } else { self.memory.removeObject(forKey: Key.found) } }
          MenuBar.shared.refresh()
          if done == nil { self.tell() }
        }
        done?(latest != nil)
      }
    }
  }

  static func latest() async -> AppRelease? {
    if isTest && testAddress == nil { return nil }
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForResource = 20
    let session = URLSession(configuration: config)
    defer { session.finishTasksAndInvalidate() }
    func request(_ address: String) -> URLRequest? {
      guard let url = URL(string: address) else { return nil }
      var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
      r.setValue("Fonem/\(App.version)", forHTTPHeaderField: "User-Agent")
      return r
    }
    if var r = request(testAddress.map { $0 + "/latest.json" } ?? "https://api.github.com/repos/\(repo)/releases/latest") {
      r.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
      if let (data, response) = try? await session.data(for: r), (response as? HTTPURLResponse)?.statusCode == 200 { return parse(data) }
    }
    if testAddress != nil { return nil }
    // Many people behind one address (an office) can use up GitHub's allowance of 60 an hour. The web page has no such limit:
    // it redirects to …/releases/tag/v1.2.
    guard var r = request("https://github.com/\(repo)/releases/latest") else { return nil }
    r.httpMethod = "HEAD"
    guard let (_, response) = try? await session.data(for: r), let url = response.url, url.path.contains("/releases/tag/") else { return nil }
    return AppRelease(tag: url.lastPathComponent)
  }

  /// GitHub's answer. A release without the app in it does not count.
  static func parse(_ data: Data) -> AppRelease? {
    guard let d = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      d["draft"] as? Bool != true, d["prerelease"] as? Bool != true,
      let tag = d["tag_name"] as? String
    else { return nil }
    let files = (d["assets"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
    guard files.contains("Fonem.zip"), files.contains("Fonem.zip.sha256") else { return nil }
    return AppRelease(tag: tag)
  }

  // MARK: Saying so

  /// A card by the pill: once for each version, and again after a week. Never in the middle of something.
  private func tell() {
    guard let available, Store.settings.value.onboardingDone, Store.settings.value.checkUpdates else { return }
    guard Dictation.shared.phase == .idle, !MeetingRecorder.shared.isRecording, !Permissions.isScreenLocked, !FullScreen.before(), Overlay.shared.model.card == nil else { return }
    let when = memory.object(forKey: Key.toldWhen) as? Date ?? .distantPast
    if memory.string(forKey: Key.told) == available.version, Date().timeIntervalSince(when) < 7 * Self.day { return }
    memory.set(available.version, forKey: Key.told)
    memory.set(Date(), forKey: Key.toldWhen)
    Dictation.shared.showCard(Self.card(available))
  }

  static func card(_ r: AppRelease) -> Card {
    Card(kind: .update, heading: t("Fonem \(r.version) er ute"), text: t("Du har \(App.version)."), button: t("Oppdater"), handling: "oppdater", seconds: 25)
  }

  // MARK: Installing

  enum Failure: Error { case download, damaged, place, system, busy }

  @MainActor private static var busy: Bool {
    if #available(macOS 26, *), GlassState.shared.working || AppModel.shared.busy != nil { return true }
    return AppCore.quitting || Dictation.shared.hasWork || MeetingRecorder.shared.isRecording
      || MeetingRecorder.shared.finishing || Meetings.summarizingID != nil
  }

  @MainActor func cancelInstall() {
    guard step == .downloading || step == .installing else { return }
    operation?.cancel()
    clearAttempt()
  }

  @MainActor private func clearAttempt() {
    deadline?.cancel()
    deadline = nil
    attempt = nil
    operation = nil
    percent = nil
    step = .idle
  }

  @MainActor func install() {
    guard step == .idle else { return }
    failure = ""
    guard !Self.busy else { failure = Self.explain(.busy); return }
    let id = UUID()
    let requested = available?.version
    attempt = id
    step = .downloading
    // A request timeout alone resets every time another byte arrives.
    deadline = Task {
      try? await Task.sleep(for: self.installTimeout)
      guard !Task.isCancelled, attempt == id, step != .restarting else { return }
      cancelInstall()
      failure = t("Oppdateringen tok for lang tid. Du kan prøve igjen eller fortsette med denne versjonen.")
    }
    operation = Task { [self] in
      do {
        _ = try await Self.replace(Bundle.main.bundleURL, minimum: requested, progress: { [weak self] value in
          Task { @MainActor in
            guard let self, self.attempt == id, self.step == .downloading else { return }
            self.percent = value
          }
        }, beforeSwap: {
          guard self.attempt == id, !Task.isCancelled else { throw CancellationError() }
          guard !Self.busy else { throw Failure.busy }
        }, didSwap: { version in
          if !Self.isTest {
            self.memory.set(App.version, forKey: Key.from)
            self.memory.set(version, forKey: Key.target)
          }
          self.step = .restarting
          self.isPresented = false
        }) { phase in
          await MainActor.run { if self.attempt == id { self.step = phase } }
        }
        guard attempt == id else { return }
        clearAttempt()
        AppCore.relaunch()
      } catch {
        guard attempt == id else { return }
        clearAttempt()
        failure = Self.explain(error as? Failure ?? .download)
      }
    }
  }

  private static func explain(_ f: Failure) -> String {
    switch f {
    case .download: return t("Fikk ikke lastet ned. Sjekk at Macen er på nett, og prøv igjen.")
    case .damaged: return t("Fila kom ikke hel fram. Prøv igjen om litt.")
    case .place: return t("Fonem fikk ikke byttet ut seg selv. Lim inn denne linja i Terminal i stedet:")
    case .system: return t("Den nye utgaven krever et nyere macOS enn du har.")
    case .busy: return t("Fonem er opptatt med et opptak. Prøv igjen når det er ferdig.")
    }
  }

  /// Downloads the latest version, checks it and puts it where `app` is. True when macOS will see the new one
  /// as the same app, so it keeps the access it has been given.
  static func replace(_ app: URL, minimum: String? = nil, progress: @escaping @Sendable (Int) -> Void = { _ in },
                      beforeSwap: @escaping @MainActor () throws -> Void = {},
                      didSwap: @escaping @MainActor (String) -> Void = { _ in }, step: @escaping (Step) async -> Void) async throws -> Bool {
    let files = FileManager.default
    let folder = app.deletingLastPathComponent()
    guard app.pathExtension == "app", files.isWritableFile(atPath: folder.path), files.isWritableFile(atPath: app.path),
      !app.path.contains("/AppTranslocation/"), !app.path.hasPrefix("/Volumes/")
    else { throw Failure.place }

    let temp = files.temporaryDirectory.appendingPathComponent("fonem-oppdatering-\(UUID().uuidString)", isDirectory: true)
    try files.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: temp) }

    // The checksum comes straight from GitHub, so the file is the one that was published there no matter which way it came.
    let github = "https://github.com/\(repo)/releases/latest/download"
    let zip = temp.appendingPathComponent("Fonem.zip")
    let sums = temp.appendingPathComponent("Fonem.zip.sha256")
    try await fetch((testAddress ?? github) + "/Fonem.zip.sha256", to: sums)
    guard let expected = String(data: try Data(contentsOf: sums), encoding: .utf8)?.split(whereSeparator: \.isWhitespace).first.map(String.init), expected.count == 64
    else { throw Failure.damaged }
    try Task.checkCancellation()
    if let testAddress {
      try await fetch(testAddress + "/Fonem.zip", to: zip, progress: progress)
    } else {
      // By way of fonem.app, which counts updates. If it is down, straight from GitHub.
      do { try await fetch("https://fonem.app/download/app", to: zip, agent: installerAgent, progress: progress) }
      catch {
        try Task.checkCancellation()
        try await fetch(github + "/Fonem.zip", to: zip, progress: progress)
      }
    }
    try Task.checkCancellation()
    await step(.installing)
    let sum = SHA256.hash(data: try Data(contentsOf: zip, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
    guard sum == expected.lowercased() else { throw Failure.damaged }

    let out = temp.appendingPathComponent("ut", isDirectory: true)
    let new = out.appendingPathComponent("Fonem.app", isDirectory: true)
    guard try await run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path]), try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", new.path]) else { throw Failure.damaged }
    guard let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
      info["CFBundleIdentifier"] as? String == App.bundleID, let version = info["CFBundleShortVersionString"] as? String,
      reachedTarget(from: App.version, current: version, target: minimum)
    else { throw Failure.damaged }
    if let least = info["LSMinimumSystemVersion"] as? String, AppRelease.isNewer(least, than: Feedback.macOS) { throw Failure.system }
    try Task.checkCancellation()
    let keepsAccess = isSameApp(new)

    // Stage on the destination volume. One atomic exchange leaves a launchable
    // bundle at the original path even if the process exits during the swap.
    try Task.checkCancellation()
    let stage = folder.appendingPathComponent(".fonem-oppdatering-\(UUID().uuidString)", isDirectory: true)
    let staged = stage.appendingPathComponent("Fonem.app", isDirectory: true)
    do { try files.createDirectory(at: stage, withIntermediateDirectories: false) }
    catch { throw Failure.place }
    defer { try? files.removeItem(at: stage) }
    guard try await run("/usr/bin/ditto", [new.path, staged.path]),
      try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", staged.path]) else { throw Failure.place }
    // Serialize the last cancellation check and exchange with Cancel and Quit.
    try await MainActor.run {
      try Task.checkCancellation()
      try beforeSwap()
      guard renamex_np(staged.path, app.path, UInt32(RENAME_SWAP)) == 0 else { throw Failure.place }
      didSwap(version)
    }
    return keepsAccess
  }

  /// How macOS recognizes this app: by its certificate, or without one by the exact build.
  private static let own: (code: SecStaticCode, requirement: SecRequirement)? = {
    var code: SecCode?, still: SecStaticCode?, requirement: SecRequirement?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code, SecCodeCopyStaticCode(code, [], &still) == errSecSuccess, let still,
      SecCodeCopyDesignatedRequirement(still, [], &requirement) == errSecSuccess, let requirement
    else { return nil }
    return (still, requirement)
  }()

  private static func isSameApp(_ app: URL) -> Bool {
    var code: SecStaticCode?
    guard let own, SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code else { return false }
    return SecStaticCodeCheckValidity(code, [], own.requirement) == errSecSuccess
  }

  /// Local builds can use a self-signed certificate as well as an ad hoc signature.
  /// Neither has the Apple team identifier that the distribution build will use.
  static let hasSigningTeam: Bool = {
    var info: CFDictionary?
    guard let own, SecCodeCopySigningInformation(own.code, [], &info) == errSecSuccess,
      let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String else { return false }
    return !team.isEmpty
  }()

  /// The same name the install line uses, so the download counter knows this is an update.
  private static var installerAgent: String {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let skip = FileManager.default.fileExists(atPath: home.appendingPathComponent(".config/fonem/dont-count").path)
    return "FonemInstaller/2 (\(skip ? "uncounted" : "update"))"
  }

  private static func fetch(_ address: String, to file: URL, agent: String = "Fonem/\(App.version)", progress: (@Sendable (Int) -> Void)? = nil) async throws {
    guard let url = URL(string: address) else { throw Failure.download }
    var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    r.setValue(agent, forHTTPHeaderField: "User-Agent")
    try Task.checkCancellation()
    let config = URLSessionConfiguration.ephemeral
    config.timeoutIntervalForResource = progress == nil ? 15 : 60
    let transfer = DownloadProgress(file: file, report: progress)
    try await transfer.download(r, config: config)
  }

  // Each transfer has its own serial delegate queue. Install the continuation
  // before allowing even an early cancellation callback to run.
  private final class DownloadProgress: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let file: URL
    let report: (@Sendable (Int) -> Void)?
    private var last = -1
    private var saved = false
    private var completion: CheckedContinuation<Void, Error>?

    init(file: URL, report: (@Sendable (Int) -> Void)?) {
      self.file = file
      self.report = report
    }

    func download(_ request: URLRequest, config: URLSessionConfiguration) async throws {
      let queue = OperationQueue()
      queue.maxConcurrentOperationCount = 1
      queue.isSuspended = true
      let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
      defer { session.finishTasksAndInvalidate() }
      let task = session.downloadTask(with: request)
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          completion = continuation
          task.resume()
          queue.isSuspended = false
        }
      } onCancel: { task.cancel() }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
      guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200 else { return }
      do {
        try FileManager.default.moveItem(at: location, to: file)
        saved = true
      } catch { saved = false }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      if saved && error == nil { completion?.resume() }
      else { completion?.resume(throwing: Failure.download) }
      completion = nil
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytes: Int64,
                    totalBytesWritten written: Int64, totalBytesExpectedToWrite total: Int64) {
      guard let report, total > 0 else { return }
      let value = min(100, Int(100 * Double(written) / Double(total)))
      if last != value { last = value; report(value) }
    }
  }

  private static func run(_ tool: String, _ arguments: [String]) async throws -> Bool {
    try Task.checkCancellation()
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = arguments
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return false }
    let limit = ContinuousClock.now + .seconds(25)
    while p.isRunning {
      if Task.isCancelled || ContinuousClock.now >= limit {
        p.terminate()
        // Sleep outside the cancelled task so the child gets time to exit.
        await Task.detached { try? await Task.sleep(for: .milliseconds(300)) }.value
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        try Task.checkCancellation()
        return false
      }
      try? await Task.sleep(for: .milliseconds(50))
    }
    return p.terminationStatus == 0
  }

  /// Only for pictures during development.
  func pretend(_ version: String) { available = AppRelease(tag: version) }
}

// MARK: - In the window

/// In the sidebar, above the status, when there is a new version.
struct UpdateButton: View {
  let release: AppRelease
  let handling: () -> Void
  @StateObject private var hoverState = HoverTracker()

  var body: some View {
    let form = RoundedRectangle(cornerRadius: 8, style: .continuous)
    Button(action: handling) {
      HStack(spacing: 8) {
        Image(systemName: "arrow.down.circle.fill")
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(Palette.accent)
          .frame(width: 22)
        Text(t("Oppdater til \(release.version)"))
          .font(.system(size: 13, weight: .medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 7)
      .frame(height: 34)
      .background(form.fill(Palette.accent.opacity(hoverState.over ? 0.28 : 0.18)))
      .contentShape(form)
    }
    .buttonStyle(.plain)
    .onHover { hoverState.over = $0 }
    .animation(.easeOut(duration: 0.12), value: hoverState.over)
  }
}

/// Keep the tabs usable while the window polls macOS for changes to access.
struct UpdateAccessBar: View {
  @ObservedObject var m: AppModel
  let close: () -> Void

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: "checkmark.shield").font(.title2).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(t("Sjekk tilgang etter oppdateringen")).font(.headline)
        Text(m.accessAttempted && !m.accessibility
             ? t("Er Tilgjengelighet allerede slått på? Velg Rett opp for å nullstille Fonems tilgang og slå den på igjen.")
             : t("Velg det som mangler for å bruke diktering igjen."))
          .font(.callout).foregroundStyle(Look.secondary).fixedSize(horizontal: false, vertical: true)
      }
      // The split view measures its minimum height with a very narrow proposal.
      // Keep the explanation from wrapping into a column one character wide.
      .frame(minWidth: 300, alignment: .leading)
      Spacer(minLength: 4)
      if m.missingMicrophone {
        Button(t("Mikrofon")) { m.requestMicrophone() }.barButton()
      }
      if !m.accessibility {
        if m.accessAttempted { Button(t("Rett opp")) { m.fixAccessibility() }.barButton() }
        Button(t("Tilgjengelighet")) { m.requestAccessibility() }.barButton()
      }
      Button(action: close) { Image(systemName: "xmark") }
        .buttonStyle(.plain).accessibilityLabel(t("Lukk")).help(t("Lukk"))
    }
    .padding(.horizontal, 20).padding(.vertical, 12)
    .background(Look.isPaper ? AnyShapeStyle(Look.stone) : AnyShapeStyle(.regularMaterial))
    .overlay(alignment: .top) { if Look.isPaper { Separator() } }
    .foregroundStyle(Look.isPaper ? AnyShapeStyle(Look.text) : AnyShapeStyle(.primary))
  }
}

private extension View {
  @ViewBuilder func barButton() -> some View {
    if Look.isPaper { capsuleButton() } else { buttonStyle(.bordered) }
  }
}

/// AppKit silently refuses to quit while a sheet is open, also while it slides away.
/// The update must be able to restart Fonem, and the user must always be able to quit.
private struct QuitWhileOpen: NSViewRepresentable {
  final class Probe: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      window?.preventsApplicationTerminationWhenModal = false
    }
  }
  func makeNSView(context: Context) -> Probe { Probe() }
  func updateNSView(_ view: Probe, context: Context) {}
}

struct UpdateView: View {
  @ObservedObject var u: Updates

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      HStack(spacing: 14) {
        Image(nsImage: NSApp?.applicationIconImage ?? NSImage())
          .resizable()
          .frame(width: 56, height: 56)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(t("Fonem \(u.available?.version ?? "") er ute"))
            .sheetTitle()
          Text(t("Du har \(App.version)."))
            .font(.system(size: 13))
            .foregroundStyle(Look.secondary)
        }
      }
      Text(t("Den nye utgaven hentes fra GitHub, og Fonem starter på nytt. Ordboka, snarveiene, historikken og innstillingene dine blir med videre."))
        .font(.system(size: 13))
        .fixedSize(horizontal: false, vertical: true)
      if !Updates.hasSigningTeam {
        Text(t("Etter oppdateringen kan macOS be om tilgang til mikrofonen eller Tilgjengelighet på nytt. Fonem viser hvilke tillatelser som mangler."))
          .font(.system(size: 13))
          .foregroundStyle(Look.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      if !u.failure.isEmpty {
        VStack(alignment: .leading, spacing: 9) {
          Text(u.failure)
            .font(.system(size: 12.5))
            .foregroundStyle(Look.warning)
            .fixedSize(horizontal: false, vertical: true)
          HStack(spacing: 10) {
            Text(Updates.installLine)
              .font(.system(size: 11.5, design: .monospaced))
              .textSelection(.enabled)
              .fixedSize()
            Spacer(minLength: 0)
            Button(t("Kopier linja")) { Paster.copy(Updates.installLine) }
              .capsuleButton()
              .controlSize(.small)
          }
        }
      }

      HStack(spacing: 10) {
        if u.step == .idle {
          if let page = u.available?.page {
            Button(t("Se hva som er nytt")) { NSWorkspace.shared.open(page) }
              .capsuleButton()
              .controlSize(.large)
          }
        } else {
          if u.step == .downloading, let percent = u.percent {
            ProgressView(value: Double(percent), total: 100).frame(width: 84)
            Text("\(percent)%").monospacedDigit()
          } else {
            ProgressView().controlSize(.small)
            Text(u.step == .downloading ? t("Laster ned …") : t("Installerer …"))
              .font(.system(size: 13))
              .foregroundStyle(Look.secondary)
          }
        }
        Spacer()
        if u.step != .idle {
          Button(t("Avbryt")) { u.cancelInstall(); u.isPresented = false }
            .keyboardShortcut(.cancelAction)
            .capsuleButton()
            .controlSize(.large)
            .disabled(u.step == .restarting)
        } else {
          Button(t("Senere")) { u.isPresented = false }
            .keyboardShortcut(.cancelAction)
            .capsuleButton()
            .controlSize(.large)
          Button(u.failure.isEmpty ? t("Oppdater nå") : t("Prøv igjen")) { u.install() }
            .keyboardShortcut(.defaultAction)
            .capsuleButton(prominent: true)
            .controlSize(.large)
        }
      }
      .padding(.top, 2)
    }
    .padding(24)
    .frame(width: 470)
    .sheetLook()
    .interactiveDismissDisabled(u.step == .restarting)
    .background(QuitWhileOpen())
    .onAppear { u.failure = "" }
  }
}

/// Settings → About: which version this is, and whether there is a newer one.
struct UpdateRows: View {
  @ObservedObject var m: AppModel
  @ObservedObject var u = Updates.shared

  var body: some View {
    Row(heading: "Fonem \(m.version)", help: u.available.map { t("Fonem \($0.version) er ute.") } ?? (u.answer.isEmpty ? t("Se om det finnes en nyere utgave på GitHub.") : u.answer)) {
      if u.available != nil {
        Button(t("Oppdater …")) { u.isPresented = true }.capsuleButton(prominent: true)
      } else {
        Button(u.isChecking ? t("Sjekker …") : t("Sjekk nå")) {
          u.check { ok in u.answer = ok ? (u.available == nil ? t("Du har den nyeste utgaven.") : "") : t("Fikk ikke svar fra GitHub. Prøv igjen om litt.") }
        }
        .capsuleButton()
        .disabled(u.isChecking)
      }
    }
    Separator()
    Row(heading: t("Si fra om nye utgaver"), help: t("Spør GitHub én gang i døgnet. Ingenting om deg blir sendt.")) {
      ToggleRow(name: t("Si fra om nye utgaver"), isOn: m.field(\.checkUpdates))
    }
  }
}
