import SwiftUI

// ============================================================
//  Onboarding: what must be in place before the first dictation.
//  Five steps in the middle of the window: straight on the paper
//  with the wave below from macOS 26, on a glass card on macOS 15.
// ============================================================

struct Onboarding: View {
  @ObservedObject var m: AppModel

  private static let steps = ["velkommen", "tillatelser", "modell", "hurtigtast", "prov"]

  /// The model onboarding downloads: the selected one, otherwise the recommended one.
  private var model: ModelStatus? {
    m.selectedModel ?? m.models.first { $0.info.id == SpeechLanguage.recommendedModel(m.i.language) } ?? m.models.first
  }

  var body: some View {
    let n = min(max(0, m.onboardingStep), Self.steps.count - 1)
    let steps = Self.steps[n]
    let modelReady = model?.installed ?? false
    let canProceed = steps == "tillatelser" ? (!m.missingMicrophone && m.accessibility) : steps == "modell" ? modelReady : true
    let isLast = n == Self.steps.count - 1

    VStack(alignment: .leading, spacing: 0) {
      Group {
        switch steps {
        case "tillatelser": PermissionsStep(m: m)
        case "modell": ModelStep(m: m, model: model)
        case "hurtigtast": HotkeyStep(m: m)
        case "prov": TryItStep(m: m)
        default: WelcomeStep()
        }
      }
      .frame(maxWidth: .infinity, minHeight: 318, alignment: .topLeading)
      .id(steps)
      .transition(.opacity)

      HStack(spacing: 10) {
        HStack(spacing: 6) {
          ForEach(0..<Self.steps.count, id: \.self) { i in
            Capsule()
              .fill(Look.fill(i == n ? 0.9 : 0.2, glass: i == n ? 0.95 : 0.26))
              .frame(width: i == n ? 18 : 6, height: 6)
          }
        }
        .accessibilityElement()
        .accessibilityLabel(t("Steg \(n + 1) av \(Self.steps.count)"))
        Spacer()
        if n > 0 {
          Button(t("Tilbake")) { ga(to: n - 1) }
            .capsuleButton()
            .controlSize(.large)
        }
        if !isLast, !canProceed {
          Button(t("Hopp over")) { ga(to: n + 1) }
            .capsuleButton()
            .controlSize(.large)
        }
        if isLast {
          let missingAccess = m.missingMicrophone || !m.accessibility
          if missingAccess || !m.modelReady {
            Button(t("Åpne uten diktering")) { m.onboardingDone() }.capsuleButton().controlSize(.large)
          }
          Button(missingAccess ? t("Gi tilgang") : !m.modelReady ? t("Velg talemodell") : t("Ferdig")) {
            if missingAccess { ga(to: 1) }
            else if !m.modelReady { ga(to: 2) }
            else { m.onboardingDone() }
          }
            .keyboardShortcut(.defaultAction)
            .capsuleButton(prominent: true)
            .controlSize(.large)
        } else {
          Button(n == 0 ? t("Kom i gang") : t("Fortsett")) { ga(to: n + 1) }
            .keyboardShortcut(steps == "hurtigtast" && m.isCapturingKey ? nil : .defaultAction)
            .capsuleButton(prominent: true)
            .controlSize(.large)
            .disabled(!canProceed)
        }
      }
      .padding(.top, 26)
    }
    .modifier(OnboardingGround(m: m, step: n))
    .navigationTitle("Fonem")
  }

  private func ga(to n: Int) {
    m.cancelCapture()
    withAnimation(.easeInOut(duration: 0.22)) { m.onboardingStep = n }
  }
}

/// What the steps lie on.
private struct OnboardingGround: ViewModifier {
  @ObservedObject var m: AppModel
  let step: Int

  func body(content: Content) -> some View {
    if #available(macOS 26.0, *) {
      OnboardingPaper(m: m, step: step, content: content)
    } else {
      content
        .padding(34)
        .frame(width: 600)
        .glassSurface(radius: 32, tone: Color.black.opacity(0.3))
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { Backdrop(name: m.i.backdrop) }
    }
  }
}

/// The start page before there is anything on it: the name at the top left and the wave along the bottom.
/// The wave moves with the voice while the last step is tried.
@available(macOS 26.0, *)
private struct OnboardingPaper<Content: View>: View {
  @ObservedObject var m: AppModel
  let step: Int
  let content: Content
  @Environment(\.accessibilityReduceMotion) private var reduce
  @Environment(\.accessibilityReduceTransparency) private var opaque

  var body: some View {
    let listening = m.phase == .recording || m.phase == .handsFree
    // Full strength on the welcome and when it is alive; otherwise it steps back behind the text.
    let strength = step == 0 || listening ? 1 : 0.4
    GeometryReader { bounds in
      ZStack(alignment: .top) {
        GlassInk.paper
        VStack(spacing: 0) {
          Spacer()
          GlassVoiceField(recorder: Dictation.shared.recorder, live: listening, responding: m.phase == .processing)
            .frame(height: bounds.size.height * 0.42)
            .opacity(strength * (opaque ? 0.5 : 1))
            .offset(y: bounds.size.height * (strength == 1 ? 0.08 : 0.11))
            .animation(reduce ? nil : .smooth(duration: 0.5), value: strength)
            .accessibilityHidden(true)
        }.clipped()
        VStack(spacing: 0) {
          HStack {
            GlassFonemWordmark()
            Spacer()
            Button { m.giveFeedback() } label: {
              HStack(spacing: 7) {
                Image(systemName: "bubble.left.and.text.bubble.right")
                Text(t("Gi tilbakemelding"))
              }.font(.system(size: 14, weight: .medium)).padding(.horizontal, 14).frame(minHeight: 39).contentShape(Capsule())
            }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
          }.padding(.leading, 104).padding(.trailing, 19).frame(height: 64)
          Spacer(minLength: 0)
          content.frame(width: 580)
          Spacer(minLength: 0)
          // The eye puts the middle a little above the middle.
          Spacer(minLength: 0).frame(maxHeight: 90)
        }.padding(.bottom, 24)
      }
    }
    .ignoresSafeArea()
    .foregroundStyle(GlassInk.text).tint(GlassInk.accent)
  }
}

struct StepTitle: View {
  let heading: String
  let intro: String

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(heading)
        .font(.system(size: Look.isPaper ? 30 : 27, weight: Look.isPaper ? .semibold : .bold))
        .tracking(Look.isPaper ? -0.85 : 0)
        .accessibilityAddTraits(.isHeader)
        .foregroundStyle(Look.text)
      Text(intro)
        .font(.system(size: 14.5))
        .lineSpacing(3)
        .foregroundStyle(Look.quiet(0.78))
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.bottom, 22)
  }
}

/// One thing that must be sorted out: explanation on the left, button or checkmark on the right.
struct Requirement<Control: View>: View {
  let heading: String
  let text: String
  var warning = false
  @ViewBuilder var control: Control

  var body: some View {
    HStack(alignment: .center, spacing: 14) {
      VStack(alignment: .leading, spacing: 3) {
        Text(heading)
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(Look.text)
        Text(text)
          .font(.system(size: Look.isPaper ? 13 : 12.5))
          .foregroundStyle(Look.quiet(0.7))
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 8)
      HStack(spacing: 8) { control }.fixedSize()
    }
    .modifier(StepBox(warning: warning))
    .padding(.bottom, Look.isPaper && !warning ? 0 : 10)
  }
}

/// The ground under one item in a step: a rule above it on paper, a lighter box on the glass card.
struct StepBox: ViewModifier {
  var warning = false

  func body(content: Content) -> some View {
    if Look.isPaper, !warning {
      content.padding(.vertical, 15).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Separator() }
    } else {
      content.padding(.horizontal, 15).padding(.vertical, 13).frame(maxWidth: .infinity, alignment: .leading)
        .background(
          ConcentricFill(warning ? Look.warning.opacity(Look.isPaper ? 0.1 : 0.14) : Color.white.opacity(0.07), minimum: 14)
        )
    }
  }
}

struct DoneLabel: View {
  let text: String

  var body: some View {
    Label(text, systemImage: "checkmark.circle.fill")
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(Look.success)
  }
}

// MARK: - The steps

struct WelcomeStep: View {
  /// The middle item follows the language that will be dictated: Norwegian has its own model.
  private static var points: [(String, String, String)] {
    let norwegian = SpeechLanguage.isNorwegian(Store.settings.value.language)
    return [
      ("lock.fill", t("Alt skjer på Macen"), t("Lyden forlater aldri maskinen. Ingen konto, ingen sky, ingen kostnad.")),
      norwegian
        ? ("waveform", t("Trent på norsk"), t("Modellen fra Nasjonalbiblioteket forstår dialekter, navn og fagord."))
        : ("waveform", t("Forstår språket ditt"), t("Velg talespråk eller la Fonem kjenne det igjen automatisk.")),
      ("wand.and.sparkles", t("Ryddet tekst"), t("Nøling og fyllord tas bort, og tonen tilpasses appen du skriver i.")),
    ]
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      StepTitle(heading: t("Snakk i stedet for å skrive"), intro: t("Fonem gjør det du sier om til ferdig tekst, i alle apper. Hold en tast, snakk, slipp."))
      VStack(alignment: .leading, spacing: 17) {
        ForEach(Self.points, id: \.0) { symbol, heading, text in
          HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(Look.accent)
              .frame(width: 38, height: 38)
              .background(Circle().fill(Look.isPaper ? Look.accent.opacity(0.1) : .white.opacity(0.09)))
            VStack(alignment: .leading, spacing: 2) {
              Text(heading)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Look.text)
              Text(text)
                .font(.system(size: 13))
                .foregroundStyle(Look.quiet(0.72))
                .fixedSize(horizontal: false, vertical: true)
            }
          }
        }
      }
    }
  }
}

struct PermissionsStep: View {
  @ObservedObject var m: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      StepTitle(heading: t("To tillatelser"), intro: t("macOS spør før en app får lytte eller skrive. Fonem trenger begge for å virke."))
      Requirement(heading: t("Mikrofon"), text: t("For å ta opp det du sier mens du holder hurtigtasten.")) {
        if m.microphone == "gitt" {
          DoneLabel(text: t("Gitt"))
        } else if m.microphone == "ikke-spurt" {
          Button(t("Gi tilgang")) { m.requestMicrophone() }.capsuleButton(prominent: true)
        } else {
          Button(t("Åpne Systeminnstillinger")) { Permissions.reveal(.microphone) }.capsuleButton()
        }
      }
      Requirement(
        heading: t("Tilgjengelighet"),
        text: !m.accessibility && !m.otherCopies.isEmpty
          ? t("Det finnes flere kopier av Fonem på Macen (\(m.otherCopies.joined(separator: ", "))). Bryteren du slo på kan høre til en annen kopi. Slett de andre, trykk Rett opp og slå den på igjen.")
          : !m.accessibility && m.accessAttempted
          ? t("Står bryteren på uten at det virker? Da husker macOS en eldre utgave av Fonem. Trykk Rett opp, og slå den på igjen.")
          : t("For å høre hurtigtasten og lime inn teksten der du skriver. Slå på Fonem i lista som åpnes, så merker appen det selv.")
      ) {
        if m.accessibility {
          DoneLabel(text: t("Gitt"))
        } else {
          if m.accessAttempted || !m.otherCopies.isEmpty { Button(t("Rett opp")) { m.fixAccessibility() }.capsuleButton() }
          Button(t("Slå på")) { m.requestAccessibility() }.capsuleButton(prominent: m.microphone == "gitt")
        }
      }
    }
  }
}

struct ModelStep: View {
  @ObservedObject var m: AppModel
  let model: ModelStatus?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      StepTitle(heading: t("Talemodellen"), intro: t("Det er den som gjør tale om til tekst. Den ligger på Macen og virker uten nett, så den må lastes ned én gang."))
      HStack(spacing: 10) {
        Text(t("Språket du snakker"))
          .font(.system(size: 13.5, weight: .medium))
          .foregroundStyle(Look.text)
        Spacer(minLength: 12)
        Picker(t("Språket du snakker"), selection: Binding(get: { m.i.language }, set: { m.chooseSpokenLanguage($0) })) {
          Text(SpeechLanguage.name(SpeechLanguage.auto)).tag(SpeechLanguage.auto)
          Divider()
          ForEach(SpeechLanguage.atStart, id: \.self) { k in Text(SpeechLanguage.name(k)).tag(k) }
          Divider()
          ForEach(SpeechLanguage.otherLanguages, id: \.self) { k in Text(SpeechLanguage.name(k)).tag(k) }
        }
        .menuLook()
        .fixedSize()
        .disabled(m.downloading != nil)
      }
      .padding(.bottom, 14)
      if let s = model {
        ModelRow(m: m, s: s)
          .modifier(ModelBox())
        if s.installed {
          DoneLabel(text: t("Modellen er på plass."))
            .padding(.top, 14)
        } else if let failure = m.downloadError {
          Text(failure)
            .font(.system(size: 12.5))
            .foregroundStyle(Look.warning)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 12)
        }
      }
    }
  }
}

private struct ModelBox: ViewModifier {
  func body(content: Content) -> some View {
    if Look.isPaper {
      content.overlay(alignment: .top) { Separator() }.overlay(alignment: .bottom) { Separator() }
    } else {
      content.padding(.horizontal, -3).background(ConcentricFill(.white.opacity(0.07), minimum: 14))
    }
  }
}

struct HotkeyStep: View {
  @ObservedObject var m: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      StepTitle(heading: t("Velg hurtigtast"), intro: t("Tasten du holder inne mens du snakker. Velg en du ikke bruker til noe annet."))
      HStack(spacing: 14) {
        KeyCombo(m.hotkey, large: true)
        Spacer(minLength: 8)
        HStack(spacing: 8) { HotkeyPicker(m: m) }.fixedSize()
      }
      .modifier(StepBox())
      .padding(.bottom, Look.isPaper ? 4 : 10)

      ForEach(m.competitors, id: \.self) { name in
        Requirement(heading: t("\(name) kjører også"), text: t("Lytter den på samme tast, starter begge samtidig. Avslutt den, eller velg en annen tast over."), warning: true) {
          Button(t("Avslutt \(name)")) { m.shutDown(app: name) }.capsuleButton()
        }
      }
      if m.fnBlocked {
        Requirement(
          heading: t("Emojivelgeren på fn er slått av"),
          text: t("Fonem har satt «Trykk 🌐-tasten for å» til «Ikke gjør noe» i macOS, så fn bare styrer dikteringen. Du kan slå det på igjen under Innstillinger.")
        ) { EmptyView() }
      }
      if m.fnWarning {
        Requirement(
          heading: t("macOS gjør også noe når du trykker fn"),
          text: t("Sett «Trykk 🌐-tasten for å» til «Ikke gjør noe» i Tastatur, ellers kan emojivelgeren dukke opp."), warning: true
        ) {
          Button(t("Åpne Tastatur")) { Permissions.reveal(.keyboard) }.capsuleButton()
        }
      }
    }
  }
}

struct TryItStep: View {
  @ObservedObject var m: AppModel
  @FocusState private var focus: Bool

  var body: some View {
    let missing = m.missingMicrophone || !m.accessibility || !m.modelReady
    let isListening = m.phase == .recording || m.phase == .handsFree
    VStack(alignment: .leading, spacing: 0) {
      StepTitle(heading: t("Prøv selv"), intro: t("Klikk i feltet, hold \(m.hotkey) og si en setning eller to. Slipp når du er ferdig."))
      TextEditor(text: $m.testText)
        .font(.system(size: 14))
        .lineSpacing(3)
        .scrollContentBackground(.hidden)
        .focused($focus)
        .padding(.horizontal, 9)
        .padding(.vertical, 11)
        .frame(height: 128)
        .background(ConcentricFill(Look.isPaper ? Look.paper : .white.opacity(0.08), minimum: 14))
        .overlay {
          // Opaque with a line, because the wave passes behind it.
          if Look.isPaper {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
              .strokeBorder(focus ? Look.accent : Look.fill(0.16, glass: 0), lineWidth: 1.2)
          }
        }
        .overlay(alignment: .topLeading) {
          if m.testText.isEmpty {
            Text(t("Teksten din dukker opp her …"))
              .font(.system(size: 14))
              .foregroundStyle(Look.quiet(0.4))
              .padding(.horizontal, 14)
              .padding(.vertical, 11)
              .allowsHitTesting(false)
          }
        }
        .accessibilityLabel(t("Prøvefelt"))

      Group {
        if missing {
          Text(t("Noe mangler fortsatt. Gå tilbake og fullfør stegene, så virker dikteringen."))
        } else if isListening {
          HStack(spacing: 7) {
            Circle().fill(Look.danger).frame(width: 7, height: 7)
            Text(t("Lytter …"))
          }
        } else if m.phase == .processing {
          Text(t("Skriver …"))
        } else if m.testWorked {
          Label(t("Det virker. Sånn dikterer du i alle apper."), systemImage: "checkmark.circle.fill")
            .foregroundStyle(Look.success)
        } else {
          Text(t("Tips: dobbelttrykk \(m.hotkey) for å diktere uten å holde."))
        }
      }
      .font(.system(size: 12.5, weight: .medium))
      .foregroundStyle(Look.quiet(0.72))
      .padding(.top, 13)
    }
    .onAppear { focus = true }
  }
}
