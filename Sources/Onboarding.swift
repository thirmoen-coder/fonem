import SwiftUI

// ============================================================
//  Onboarding: what must be in place before the first dictation.
//  Five steps on one glass card, in the middle of the window.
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
              .fill(.white.opacity(i == n ? 0.95 : 0.26))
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
    .padding(34)
    .frame(width: 600)
    .glassSurface(radius: 32, tone: Color.black.opacity(0.3))
    .padding(40)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background { Backdrop(name: m.i.backdrop) }
    .navigationTitle("Fonem")
  }

  private func ga(to n: Int) {
    m.cancelCapture()
    withAnimation(.easeInOut(duration: 0.22)) { m.onboardingStep = n }
  }
}

struct StepTitle: View {
  let heading: String
  let intro: String

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(heading)
        .font(.system(size: 27, weight: .bold))
        .foregroundStyle(.white)
      Text(intro)
        .font(.system(size: 14.5))
        .lineSpacing(3)
        .foregroundStyle(.white.opacity(0.78))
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
          .foregroundStyle(.white)
        Text(text)
          .font(.system(size: 12.5))
          .foregroundStyle(.white.opacity(0.7))
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 8)
      HStack(spacing: 8) { control }.fixedSize()
    }
    .padding(.horizontal, 15)
    .padding(.vertical, 13)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      ConcentricFill(warning ? Palette.warning.opacity(0.14) : Color.white.opacity(0.07), minimum: 14)
    )
    .padding(.bottom, 10)
  }
}

struct DoneLabel: View {
  let text: String

  var body: some View {
    Label(text, systemImage: "checkmark.circle.fill")
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(Palette.success)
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
              .foregroundStyle(Palette.accent)
              .frame(width: 38, height: 38)
              .background(Circle().fill(.white.opacity(0.09)))
            VStack(alignment: .leading, spacing: 2) {
              Text(heading)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
              Text(text)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.72))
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
          .foregroundStyle(.white)
        Spacer(minLength: 12)
        Picker(t("Språket du snakker"), selection: Binding(get: { m.i.language }, set: { m.chooseSpokenLanguage($0) })) {
          Text(SpeechLanguage.name(SpeechLanguage.auto)).tag(SpeechLanguage.auto)
          Divider()
          ForEach(SpeechLanguage.atStart, id: \.self) { k in Text(SpeechLanguage.name(k)).tag(k) }
          Divider()
          ForEach(SpeechLanguage.otherLanguages, id: \.self) { k in Text(SpeechLanguage.name(k)).tag(k) }
        }
        .labelsHidden()
        .fixedSize()
        .disabled(m.downloading != nil)
      }
      .padding(.bottom, 14)
      if let s = model {
        ModelRow(m: m, s: s)
          .padding(.horizontal, -3)
          .background(ConcentricFill(.white.opacity(0.07), minimum: 14))
        if s.installed {
          DoneLabel(text: t("Modellen er på plass."))
            .padding(.top, 14)
        } else if let failure = m.downloadError {
          Text(failure)
            .font(.system(size: 12.5))
            .foregroundStyle(Palette.warning)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 12)
        }
      }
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
      .padding(.horizontal, 15)
      .padding(.vertical, 13)
      .background(ConcentricFill(.white.opacity(0.07), minimum: 14))
      .padding(.bottom, 10)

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
        .background(ConcentricFill(.white.opacity(0.08), minimum: 14))
        .overlay(alignment: .topLeading) {
          if m.testText.isEmpty {
            Text(t("Teksten din dukker opp her …"))
              .font(.system(size: 14))
              .foregroundStyle(.white.opacity(0.4))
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
            Circle().fill(Palette.audioRecording).frame(width: 7, height: 7)
            Text(t("Lytter …"))
          }
        } else if m.phase == .processing {
          Text(t("Skriver …"))
        } else if m.testWorked {
          Label(t("Det virker. Sånn dikterer du i alle apper."), systemImage: "checkmark.circle.fill")
            .foregroundStyle(Palette.success)
        } else {
          Text(t("Tips: dobbelttrykk \(m.hotkey) for å diktere uten å holde."))
        }
      }
      .font(.system(size: 12.5, weight: .medium))
      .foregroundStyle(.white.opacity(0.72))
      .padding(.top, 13)
    }
    .onAppear { focus = true }
  }
}
