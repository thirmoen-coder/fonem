import AppKit
import SwiftUI

// ============================================================
//  Feedback: the button at the bottom of the sidebar, and the form
//  behind it. Fonem runs on the Mac and sends nothing by itself.
//  What is written here goes to fonem.app when the user presses
//  Send, and only then: the message, a contact if one is given,
//  and the details shown in the form if the switch is on. Never
//  sound, dictations, dictionary or history.
// ============================================================

/// What the feedback is about. The raw values are what the server receives.
enum FeedbackKind: String, CaseIterable {
  case bug = "feil", wish = "onske", other = "annet"

  var name: String {
    switch self {
    case .bug: return t("Feil")
    case .wish: return t("Ønske")
    case .other: return t("Annet")
    }
  }

  var question: String {
    switch self {
    case .bug: return t("Hva gikk galt?")
    case .wish: return t("Hva savner du?")
    case .other: return t("Hva vil du si?")
    }
  }

  var example: String {
    switch self {
    case .bug: return t("Hva gjorde du, hva skjedde, og hva hadde du ventet?")
    case .wish: return t("Hva skulle du ønske at Fonem kunne gjøre?")
    case .other: return t("Ris, ros eller et spørsmål.")
    }
  }
}

final class FeedbackForm: ObservableObject {
  @Published var isPresented = false
  @Published var kind: FeedbackKind = .bug
  @Published var message = ""
  @Published var contact = ""
  @Published var includeDetails = true
  @Published var isSending = false
  @Published var failure = ""

  static let maxLength = 5000

  // feedback.js uses JavaScript string lengths. Keep the entire draft visible
  // instead of silently cutting pasted text or splitting a surrogate pair.
  var validationError: String? {
    let text = Feedback.cleaned(message)
    if text.utf16.count > Self.maxLength {
      return t("Meldingen er for lang. Kort den ned til 5000 tegn eller mindre. Enkelte tegn teller dobbelt.")
    }
    if Feedback.cleaned(contact).utf16.count > 200 { return t("E-postadressen er for lang. Bruk maks 200 tegn.") }
    if text.count == 1 { return t("Skriv minst to tegn.") }
    return nil
  }

  var canSend: Bool { !isSending && !Feedback.cleaned(message).isEmpty && validationError == nil }
}

enum Feedback {
  enum Failure: Error, Equatable { case offline, busy, server }

  /// Where the feedback goes. In test runs with their own data nothing is sent,
  /// unless the test gives an address of its own.
  static var address: URL? {
    let environment = ProcessInfo.processInfo.environment
    if environment["FONEM_DATA"] != nil { return environment["FONEM_TILBAKEMELDING"].flatMap { URL(string: $0) } }
    return URL(string: "https://fonem.app/api/feedback")
  }

  /// “26.1”, “15.7.2”
  static let macOS: String = {
    let v = ProcessInfo.processInfo.operatingSystemVersion
    return "\(v.majorVersion).\(v.minorVersion)" + (v.patchVersion > 0 ? ".\(v.patchVersion)" : "")
  }()

  /// “Apple M3 Pro, Mac15,6”
  static let mac: String = [system("machdep.cpu.brand_string"), system("hw.model")].filter { !$0.isEmpty }.joined(separator: ", ")

  private static func system(_ name: String) -> String {
    var size = 0
    guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1 else { return "" }
    var buffer = [CChar](repeating: 0, count: size)
    guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return "" }
    return String(cString: buffer)
  }

  /// The details exactly as they are shown in the form.
  static var details: String { "Fonem \(App.version) · macOS \(macOS) · \(mac) · \(Localization.code)" }

  // The receiver removes NUL before trimming, and JS trim includes a BOM.
  static func cleaned(_ value: String) -> String {
    value.replacingOccurrences(of: "\0", with: "")
      .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
  }

  /// Everything that is sent.
  static func payload(kind: FeedbackKind, message: String, contact: String, includeDetails: Bool) -> [String: String] {
    var p = ["type": kind.rawValue, "tekst": cleaned(message)]
    let contact = cleaned(contact)
    if !contact.isEmpty { p["kontakt"] = contact }
    if includeDetails {
      p["app"] = App.version
      p["macos"] = macOS
      p["mac"] = mac
      p["sprak"] = Localization.code
    }
    return p
  }

  /// Calls back on the main thread, with nil when it went well.
  static func send(_ payload: [String: String], done: @escaping (Failure?) -> Void) {
    func finish(_ f: Failure?) { DispatchQueue.main.async { done(f) } }
    guard let address, let body = try? JSONSerialization.data(withJSONObject: payload) else { return finish(.server) }
    var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("Fonem/\(payload["app"] ?? "anonymous")", forHTTPHeaderField: "User-Agent")
    request.httpBody = body
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForResource = request.timeoutInterval
    let session = URLSession(configuration: configuration)
    session.dataTask(with: request) { data, response, error in
      if error != nil { return finish(.offline) }
      switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
      case 200:
        struct Receipt: Decodable { let ok: Bool }
        guard let data, (try? JSONDecoder().decode(Receipt.self, from: data))?.ok == true else {
          return finish(.server)
        }
        finish(nil)
      case 429: finish(.busy)
      default: finish(.server)
      }
    }.resume()
    session.finishTasksAndInvalidate()
  }
}

// MARK: - The button

/// At the very bottom of the sidebar, in the left corner.
struct FeedbackButton: View {
  let handling: () -> Void
  @StateObject private var hoverState = HoverTracker()

  var body: some View {
    let form = RoundedRectangle(cornerRadius: 8, style: .continuous)
    Button(action: handling) {
      HStack(spacing: 8) {
        Image(systemName: "bubble.left.and.text.bubble.right")
          .font(.system(size: 12.5, weight: .medium))
          .frame(width: 22)
        Text(t("Gi tilbakemelding"))
          .font(.system(size: 12.5))
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .foregroundStyle(hoverState.over ? .primary : .secondary)
      .padding(.horizontal, 7)
      .frame(height: 30)
      .background(form.fill(.white.opacity(hoverState.over ? 0.07 : 0)))
      .contentShape(form)
    }
    .buttonStyle(.plain)
    .onHover { hoverState.over = $0 }
    .animation(.easeOut(duration: 0.12), value: hoverState.over)
    .help(t("Meld fra om en feil, eller fortell hva du savner."))
  }
}

// MARK: - The form

struct FeedbackFormView: View {
  @ObservedObject var m: AppModel
  @ObservedObject var s: FeedbackForm
  @FocusState private var focus: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      VStack(alignment: .leading, spacing: 5) {
        Text(t("Gi tilbakemelding"))
          .font(.system(size: 19, weight: .semibold))
        Text(t("Fant du en feil, eller savner du noe? Alt blir lest, og det er slik Fonem blir bedre."))
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }

      Picker(t("Hva det gjelder"), selection: $s.kind) {
        ForEach(FeedbackKind.allCases, id: \.self) { Text($0.name).tag($0) }
      }
      .pickerStyle(.segmented)
      .labelsHidden()

      FormField(name: s.kind.question) {
        TextEditor(text: $s.message)
          .font(.system(size: 13))
          .scrollContentBackground(.hidden)
          .focused($focus)
          .padding(.horizontal, 5)
          .padding(.vertical, 7)
          .frame(height: 132)
          .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.07)))
          .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.6))
          .overlay(alignment: .topLeading) {
            if s.message.isEmpty {
              Text(s.kind.example)
                .font(.system(size: 13))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .allowsHitTesting(false)
            }
          }
          .accessibilityLabel(s.kind.question)
      }

      FormField(name: t("E-post"), help: t("Valgfritt. Bare hvis du vil ha svar.")) {
        TextField(t("navn@eksempel.no"), text: $s.contact)
          .textFieldStyle(.roundedBorder)
          .controlSize(.large)
      }

      VStack(alignment: .leading, spacing: 4) {
        Toggle(t("Ta med versjoner, Mac-modell og appspråk"), isOn: $s.includeDetails)
          .toggleStyle(.checkbox)
          .font(.system(size: 13))
        Text(Feedback.details)
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .opacity(s.includeDetails ? 1 : 0.4)
          .padding(.leading, 20)
          .fixedSize(horizontal: false, vertical: true)
      }

      let warning = s.validationError ?? s.failure
      if warning.isEmpty {
        Text(t("Sendes først når du trykker Send. Lyd, dikteringer og historikk blir aldri med."))
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      } else {
        Text(warning)
          .font(.system(size: 12.5))
          .foregroundStyle(Palette.warning)
          .fixedSize(horizontal: false, vertical: true)
      }

      HStack(spacing: 10) {
        if !s.failure.isEmpty {
          Button(t("Kopier teksten")) { Paster.copy(s.message) }
            .capsuleButton()
            .controlSize(.large)
        }
        Spacer()
        Button(t("Avbryt")) { s.isPresented = false }
          .keyboardShortcut(.cancelAction)
          .capsuleButton()
          .controlSize(.large)
        Button(s.isSending ? t("Sender …") : t("Send")) { m.sendFeedback() }
          .keyboardShortcut(.defaultAction)
          .capsuleButton(prominent: true)
          .controlSize(.large)
          .disabled(!s.canSend)
      }
      .padding(.top, 2)
    }
    .padding(24)
    .frame(width: 470)
    .onAppear { focus = true }
    .disabled(s.isSending)
    .interactiveDismissDisabled(s.isSending)
  }
}

extension AppModel {
  /// Opens the form. A message that was started on and not sent is still there.
  func giveFeedback(_ kind: FeedbackKind? = nil) {
    guard !feedbackForm.isSending else { return }
    if let kind { feedbackForm.kind = kind }
    feedbackForm.failure = ""
    feedbackForm.isPresented = true
  }

  func sendFeedback() {
    let s = feedbackForm
    guard s.canSend else { return }
    s.isSending = true
    s.failure = ""
    Feedback.send(Feedback.payload(kind: s.kind, message: s.message, contact: s.contact, includeDetails: s.includeDetails)) { failure in
      s.isSending = false
      switch failure {
      case nil:
        s.message = ""
        s.contact = ""
        s.kind = .bug
        s.isPresented = false
        self.si(t("Takk! Meldingen er sendt."))
      case .offline: s.failure = t("Fikk ikke sendt meldingen. Sjekk at Macen er på nett, og prøv igjen.")
      case .busy: s.failure = t("Det har kommet mange meldinger. Prøv igjen senere.")
      case .server: s.failure = t("Meldingen kom ikke fram akkurat nå. Prøv igjen om litt.")
      }
    }
  }
}
