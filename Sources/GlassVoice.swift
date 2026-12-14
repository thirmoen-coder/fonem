import AppKit
import SwiftUI

@available(macOS 26.0, *)
struct GlassAudioControl: View {
  let row: HistoryEntry
  @ObservedObject var state: GlassState
  var body: some View {
    PlaybackControls(row: row, state: state, player: state.player)
  }
}

@available(macOS 26.0, *)
private struct PlaybackControls: View {
  let row: HistoryEntry
  @ObservedObject var state: GlassState
  @ObservedObject var player: GlassClipPlayer
  var body: some View {
    if player.reading && player.id == row.id {
      Button {
        player.stop()
      } label: {
        Label(t("Stopp opplesing"), systemImage: "stop.fill")
          .font(.system(size: 14, weight: .medium))
          .padding(.horizontal, 13).frame(height: 36)
          .background(GlassInk.text.opacity(0.075), in: Capsule())
      }.buttonStyle(.plain).help(t("Stopp opplesing (⌘R)"))
    } else if state.pendingAudio.contains(row.id) {
      HStack(spacing: 8) {
        ProgressView().controlSize(.small)
        Text(t("Klargjør lyd …"))
      }.foregroundStyle(GlassInk.grey).frame(height: 40)
    } else if state.failedAudio.contains(row.id) {
      Label(t("Lyd utilgjengelig"), systemImage: "speaker.slash")
        .foregroundStyle(GlassInk.grey).frame(height: 40)
    } else if state.canPlay(row) {
      GlassSoundStrip(row: row, player: state.player, samples: state.amplitudes[row.id] ?? [])
    }
  }
}

@available(macOS 26.0, *)
struct GlassSoundStrip: View {
  let row: HistoryEntry
  @ObservedObject var player: GlassClipPlayer
  @Environment(\.accessibilityReduceMotion) var reduce
  let samples: [CGFloat]
  @Environment(\.colorSchemeContrast) var contrast
  @GlassLocalState var hovered = false
  @GlassLocalState var cursor: CGFloat?
  var body: some View {
    let valid = player.id == row.id
    let live = valid && player.playing
    let ratio: Double = valid ? player.fraction : 0
    HStack(spacing: 13) {
      Button {
        player.toggle(row)
      } label: {
        Image(systemName: live ? "pause.fill" : "play.fill")
          .contentTransition(.symbolEffect(.replace))
          .font(.system(size: 14, weight: .semibold)).frame(width: 34, height: 34)
          .offset(x: live ? 0 : 0.8)
          .background(GlassInk.text.opacity(hovered ? 0.115 : 0.065), in: Circle())
      }.buttonStyle(GlassTactile()).help(live ? t("Pause (⌘L)") : t("Spill av (⌘L)"))
        .accessibilityLabel(live ? t("Pause") : t("Spill av"))
      GeometryReader { frame in
        Canvas { c, size in
          let count = max(1, min(samples.count, Int(size.width / 3.8)))
          let dx = size.width / CGFloat(count)
          for i in 0..<count {
            let region = samples[(i * samples.count / count)..<((i + 1) * samples.count / count)]
            let a = region.reduce(0, +) / CGFloat(max(1, region.count))
            let height = max(2, size.height * pow(a, 1.35))
            let b = CGRect(
              x: CGFloat(i) * dx, y: (size.height - height) / 2, width: dx * 0.60, height: height)
            let passed = Double(i) / Double(count) < ratio
            let hint = cursor.map { b.midX < $0 } ?? false
            c.fill(
              Path(roundedRect: b, cornerRadius: 2),
              with: .color(
                passed ? GlassInk.accent : GlassInk.text.opacity(hint || contrast == .increased ? 0.86 : 0.57)
              ))
          }
          if let cursor {
            let b = CGRect(x: cursor - 0.7, y: 0, width: 1.4, height: size.height)
            c.fill(Path(roundedRect: b, cornerRadius: 1), with: .color(GlassInk.accent))
          }
        }
        .contentShape(Rectangle())
        .onContinuousHover { point in
          if case .active(let location) = point {
            cursor = max(0, min(frame.size.width, location.x))
          } else {
            cursor = nil
          }
        }
        .gesture(
          DragGesture(minimumDistance: 0).onChanged { gesture in
            player.seek(row, position: gesture.location.x / max(1, frame.size.width))
          }
        )
        .accessibilityElement().accessibilityLabel(t("Posisjon i opptaket"))
        .accessibilityValue(t("\(Int(ratio*100)) prosent"))
        .accessibilityAdjustableAction { dir in
          player.seek(row, position: ratio + (dir == .increment ? 0.1 : -0.1))
        }
        .help(t("Dra eller bruk ⌥⌘← og ⌥⌘→ for å spole"))
      }.frame(height: hovered ? 34 : 29)
      Text(glassClock(valid && ratio > 0 ? ratio * row.seconds : row.seconds))
        .font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(GlassInk.grey)
    }.frame(height: 40)
      .onHover { hovered = $0 }
      .animation(reduce ? nil : .smooth(duration: 0.2), value: hovered)
      .animation(reduce ? nil : .smooth(duration: 0.2), value: live)
  }
}

@available(macOS 26.0, *)
struct GlassCaptureStatus: View {
  @ObservedObject var state: GlassState
  let small: Bool
  @Environment(\.accessibilityReduceMotion) var reduce

  private var label: String {
    switch state.stage {
    case .listening: t("Lytter …")
    case .writing: t("Skriver …")
    case .cancelling: t("Avbryter …")
    case .permission: t("Venter på tilgang …")
    default: t("Gjør klar …")
    }
  }
  var body: some View {
    VStack(spacing: 16) {
      if case .failure(let problem) = state.stage {
        Image(systemName: problem == .access ? "mic.slash" : "exclamationmark.circle")
          .font(.system(size: 26, weight: .medium)).foregroundStyle(GlassInk.accent)
          .accessibilityHidden(true)
        Text(problem.title).font(.system(size: small ? 27 : 35, weight: .semibold))
          .tracking(-0.65).accessibilityAddTraits(.isHeader)
        Text(problem.detail).lineSpacing(3).foregroundStyle(GlassInk.grey)
          .frame(maxWidth: 480).fixedSize(horizontal: false, vertical: true)
        if state.retainedAudio != nil {
          Text(t("Lyden ligger i minnet. Velg Prøv igjen eller Forkast."))
            .font(.system(size: 13, weight: .medium)).foregroundStyle(GlassInk.accent)
        }
        if problem == .model {
          Button(t("Åpne innstillinger")) {
            let m = AppModel.shared
            m.selectedTab = "modell"
            if state.retainedAudio == nil { state.discard() }
            state.open(.settings, m)
          }.buttonStyle(GlassInkButton(prominent: true))
        }
        if problem == .access {
          Button(t("Åpne mikrofoninnstillinger")) { Permissions.reveal(.microphone) }
            .buttonStyle(GlassInkButton(prominent: true))
        }
      } else {
        Text(label).font(.system(size: small ? 39 : 51, weight: .medium)).tracking(-1.5)
          .contentTransition(.opacity)
        if state.recording {
          SignalView(input: state.input)
        } else {
          Text(
            state.stage == .cancelling
              ? t("Venter på at opptaket skal avsluttes.")
              : state.stage == .permission
                ? t("Velg Tillat i mikrofonspørsmålet.") : t("Talen behandles på denne Macen.")
          ).foregroundStyle(GlassInk.grey)
        }
      }
    }.multilineTextAlignment(.center).font(.system(size: 15))
      .animation(reduce ? nil : .smooth(duration: 0.23), value: state.stage)
  }
}

@available(macOS 26.0, *)
private struct SignalView: View {
  @ObservedObject var input: GlassInputSignal
  var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 11) {
        Text(input.name).lineLimit(1).truncationMode(.middle)
        HStack(alignment: .bottom, spacing: 2) {
          ForEach(0..<5, id: \.self) { i in
            Capsule().fill(i < input.bars ? GlassInk.accent : GlassInk.text.opacity(0.22))
              .frame(width: 3, height: CGFloat(5 + i * 3))
          }
        }
        .accessibilityElement().accessibilityLabel(t("Inngangsnivå"))
        .accessibilityValue(input.bars == 0 ? t("Ingen lyd") : t("\(input.bars) av 5"))
      }.foregroundStyle(GlassInk.grey)
      Text(input.quiet ? t("Ingen lyd. Sjekk mikrofonen.") : t("Trykk på Stopp når du er ferdig."))
        .font(.system(size: 14, weight: input.quiet ? .semibold : .regular))
        .foregroundStyle(input.quiet ? GlassInk.accent : GlassInk.grey)
    }
  }
}

@available(macOS 26.0, *)
struct GlassVoiceButton: View {
  @ObservedObject var m: AppModel
  @ObservedObject var state: GlassState
  @Namespace private var buttons
  @Environment(\.colorScheme) var scheme
  @Environment(\.accessibilityReduceTransparency) var solid
  @Environment(\.accessibilityReduceMotion) var reduce
  private var failed: Bool { if case .failure = state.stage { true } else { false } }
  private var label: String {
    switch state.stage {
    case .idle: t("Ny diktering")
    case .listening: t("Stopp")
    case .failure: t("Prøv igjen")
    case .cancelling: t("Avbryter")
    default: t("Avbryt")
    }
  }
  private var fill: Color {
    if state.recording { return Color(red: 0.73, green: 0.115, blue: 0.055) }
    return scheme == .dark ? Color(white: 0.97) : Color(white: 0.085)
  }
  private var ink: Color { scheme == .dark && !state.recording ? .black : .white }

  var body: some View {
    GlassEffectContainer(spacing: 16) {
      HStack(spacing: 10) {
        if state.recording {
          TimelineView(.periodic(from: .now, by: 0.25)) { _ in
            HStack(spacing: 9) {
              Circle().fill(Color.red).frame(width: 8, height: 8)
              Text(glassClock(Double(state.recorder.total) / 16000)).monospacedDigit()
            }.font(.system(size: 15, weight: .medium))
          }
          .frame(width: 108, height: 54)
          .glassEffect(.regular, in: .capsule)
          .glassEffectID("elapsed", in: buttons)
          .glassEffectTransition(reduce ? .identity : .matchedGeometry)
        }
        Button {
          if failed {
            state.retry(m)
          } else if state.preparing || state.transcribing {
            state.cancelOperation()
          } else {
            state.record(m)
          }
        } label: {
          HStack(spacing: 10) {
            if state.preparing || state.transcribing || state.stage == .cancelling {
              ProgressView().controlSize(.small).environment(
                \.colorScheme, scheme == .dark ? .light : .dark)
            } else {
              Image(
                systemName: state.recording ? "stop.fill" : failed ? "arrow.clockwise" : "mic.fill"
              )
              .font(.system(size: 17, weight: .semibold)).contentTransition(.symbolEffect(.replace))
            }
            Text(label).font(.system(size: 16, weight: .semibold)).fixedSize()
            if !state.busy {
              Text("⇧⌘D").font(.system(size: 12.5, weight: .medium))
                .padding(.leading, 4).opacity(0.78)
            }
          }
          .frame(width: state.busy ? 162 : 214, height: 54).foregroundStyle(ink)
          .contentShape(Capsule())
        }.buttonStyle(.plain)
          .glassEffect(.clear.tint(fill.opacity(solid ? 1 : 0.82)).interactive(), in: .capsule)
          .glassEffectID("mic", in: buttons)
          .background { Capsule().fill(fill.opacity(solid ? 1 : 0.84)).padding(1) }
          .help(
            state.transcribing || state.preparing
              ? t("Avbryt (Esc)")
              : failed ? t("Prøv igjen (⇧⌘D)") : t("Start eller stopp diktering på denne Macen (⇧⌘D)")
          )
          .disabled(state.stage == .cancelling || ((!state.busy || failed) && (m.phase != .idle || m.busy != nil)))
        if state.recording || failed {
          Button {
            state.discard()
          } label: {
            Text(failed && state.retainedAudio == nil ? t("Tilbake") : t("Forkast"))
              .font(.system(size: 15, weight: .medium))
              .frame(width: 108, height: 54).contentShape(Capsule())
          }.buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .glassEffectID("discard", in: buttons)
            .glassEffectTransition(reduce ? .identity : .matchedGeometry)
            .help(failed && state.retainedAudio == nil ? t("Tilbake (Esc)") : t("Forkast opptaket (Esc)"))
        }
      }
    }
    .animation(reduce ? nil : .spring(duration: 0.42, bounce: 0.12), value: state.recording)
    .animation(reduce ? nil : .smooth(duration: 0.28), value: label)
  }
}
