import SwiftUI

@available(macOS 26.0, *)
struct GlassFonemWordmark: View {
  var body: some View {
    HStack(spacing: 10) {
      HStack(spacing: 1.6) {
        ForEach(0..<5, id: \.self) { i in
          Capsule().frame(width: 3.7, height: CGFloat([8, 17, 25, 16, 8][i]))
            .offset(y: i == 4 ? -1.5 : 0)
        }
      }.rotationEffect(.degrees(13)).foregroundStyle(Color(red: 1, green: 0.365, blue: 0.105))
      Text("Fonem").font(.system(size: 22.5, weight: .bold)).tracking(-0.85)
    }.accessibilityElement(children: .combine)
  }
}

@available(macOS 26.0, *)
struct GlassPressIcon: ButtonStyle {
  @Environment(\.accessibilityReduceMotion) var reduce
  var size: CGFloat = 34
  func makeBody(configuration: Configuration) -> some View {
    IconSurface(
      label: configuration.label, size: size, down: configuration.isPressed, reduce: reduce)
  }
  private struct IconSurface: View {
    let label: ButtonStyle.Configuration.Label
    let size: CGFloat
    let down: Bool
    let reduce: Bool
    @GlassLocalState var hover = false
    var body: some View {
      label.font(.system(size: 16.5, weight: .medium))
        .frame(width: size, height: size)
        .background(GlassInk.text.opacity(down ? 0.14 : hover ? 0.07 : 0), in: Circle())
        .contentShape(Circle())
        .onHover { hover = $0 }
        .scaleEffect(down && !reduce ? 0.91 : 1)
        .animation(reduce ? nil : .easeOut(duration: 0.14), value: hover)
        .animation(reduce ? nil : .smooth(duration: 0.16), value: down)
    }
  }
}

@available(macOS 26.0, *)
struct GlassManuscriptLayout {
  let length: Int
  let size: CGSize
  let compact: Bool
  var tight: Bool { size.width < 590 || size.height < 620 }
  var width: CGFloat { min(742, size.width * 0.86) }
  var density: CGFloat {
    let t = min(1, max(0, CGFloat(length - 115) / 245))
    return t * t * (3 - 2 * t)
  }
  var point: CGFloat {
    if compact { return tight ? 17 : 20 }
    let heading = min(size.height * 0.057, min(width / 16.8, 40.5))
    return heading + ((tight ? 22 : 26) - heading) * density
  }
  var bottom: CGFloat {
    let regular = max(0.235 * size.height, 128)
    return regular + ((tight ? 90 : 106) - regular) * density
  }
}

@available(macOS 26.0, *)
private struct ScrollEdges: Equatable {
  var above = false
  var below = true
}

@available(macOS 26.0, *)
private final class ReadingPosition {
  var page = CGRect.zero
}

@available(macOS 26.0, *)
struct GlassEntryView: View {
  let row: HistoryEntry
  @ObservedObject var m: AppModel
  @ObservedObject var state: GlassState
  let layout: GlassManuscriptLayout
  @Environment(\.accessibilityReduceMotion) var reduce
  @GlassLocalState private var edges = ScrollEdges()
  @GlassLocalState private var position = ScrollPosition(edge: .top)
  @GlassLocalState private var reading = ReadingPosition()
  @GlassLocalState private var scrolling = false
  private var draft: Bool { state.isDraft(row) }
  private var original: Bool { m.rawShown.contains(row.id) }
  private var marked: Bool { state.stars.contains(row.id) }
  private var version: GlassState.CopyReceipt { state.version(row, m) }

  var body: some View {
    let text = version.text
    VStack(alignment: .leading, spacing: 0) {
      metadata(text)
        .padding(.bottom, layout.tight ? 12 : 18)
      ViewThatFits(in: .vertical) {
        manuscript(text).fixedSize(horizontal: false, vertical: true)
          .onAppear { scrolling = false }
        ScrollView {
          manuscript(text).padding(.trailing, 14)
        }
        .scrollIndicators(.visible)
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGRect.self) {
          $0.visibleRect
        } action: { _, rect in
          reading.page = rect
        }
        .onScrollGeometryChange(for: ScrollEdges.self) { geometry in
          ScrollEdges(
            above: geometry.visibleRect.minY > 1,
            below: geometry.contentSize.height - geometry.visibleRect.maxY > 1)
        } action: { _, next in
          edges = next
        }
        .mask {
          VStack(spacing: 0) {
            LinearGradient(
              colors: [edges.above ? .clear : .black, .black],
              startPoint: .top, endPoint: .bottom
            ).frame(height: 17)
            Color.black
            LinearGradient(
              colors: [.black, edges.below ? .clear : .black, edges.below ? .clear : .black],
              startPoint: .top, endPoint: .bottom
            ).frame(height: 37)
          }
        }
        .onAppear { scrolling = true }
        .onChange(of: original) { position.scrollTo(edge: .top) }
        .id(original)
      }
      actions.padding(.top, layout.tight ? 15 : 24)
    }
    .animation(reduce ? nil : .smooth(duration: 0.20), value: state.copyReceipt == version)
  }

  private func metadata(_ text: String) -> some View {
    HStack(spacing: 8) {
      Image(
        systemName: draft
          ? "square.and.pencil"
          : [
            "Mail": "envelope", "Meldinger": "message", "Notater": "note.text",
            "Påminnelser": "checklist", "Messages": "message", "Notes": "note.text", "Reminders": "checklist", // lang: ok
          ][row.app] ?? "waveform"
      )
      .font(.system(size: 14, weight: .medium)).accessibilityHidden(true)
      Text(draft ? t("Utkast") : Formatting.appName(row.app)).foregroundStyle(GlassInk.text).fontWeight(.semibold)
      Text("·")
      if draft {
        Text(t("Kun i minnet"))
      } else {
        Text(
          Calendar.current.isDateInToday(row.timestamp)
            ? t("I dag")
            : Calendar.current.isDateInYesterday(row.timestamp)
              ? t("I går") : Formatting.dayShort.string(from: row.timestamp))
      }
      Text(Formatting.clockFormatter.string(from: row.timestamp)).monospacedDigit()
      if original { Text("·  " + t("Original")).foregroundStyle(GlassInk.accent) }
      Spacer(minLength: 6)
      if layout.length > 150 || scrolling {
        Text(t("\(Cleanup.wordCount(text)) ord")).monospacedDigit()
        if scrolling {
          Button {
            let rect = reading.page
            withAnimation(reduce ? nil : .smooth(duration: 0.32)) {
              if edges.below {
                position.scrollTo(y: max(0, rect.maxY - layout.point * 3))
              } else {
                position.scrollTo(edge: .top)
              }
            }
          } label: {
            HStack(spacing: 4) {
              if layout.width > 500 || !original { Text(edges.below ? t("Les videre") : t("Til toppen")) }
              Image(systemName: edges.below ? "arrow.down" : "arrow.up")
            }.contentShape(Rectangle())
          }.buttonStyle(.plain).foregroundStyle(GlassInk.accent)
            .accessibilityLabel(edges.below ? t("Les videre") : t("Til toppen"))
        }
      } else if draft {
        Text(t("Kopier før du avslutter")).font(.system(size: 13))
      }
    }.font(.system(size: 14)).foregroundStyle(GlassInk.grey).lineLimit(1)
  }

  private var actions: some View {
    let copied = state.copyReceipt == version
    return HStack(spacing: layout.width < 520 ? 5 : 10) {
      GlassAudioControl(row: row, state: state).frame(
        maxWidth: min(356, layout.width * 0.46), alignment: .leading)
      Spacer(minLength: 0)
      Button {
        state.star(row)
      } label: {
        Image(systemName: marked ? "bookmark.fill" : "bookmark")
          .contentTransition(.symbolEffect(.replace))
          .foregroundStyle(marked ? GlassInk.accent : GlassInk.grey)
      }.help(marked ? t("Fjern bokmerke (⌘B)") : t("Legg til bokmerke (⌘B)"))
        .accessibilityLabel(t("Bokmerke")).accessibilityValue(marked ? t("På") : t("Av"))
        .accessibilityAddTraits(marked ? .isSelected : [])
      if m.busy == row.id { ProgressView().controlSize(.small) }
      Button {
        state.edit(row)
      } label: {
        Image(systemName: "pencil")
      }
      .disabled(m.busy == row.id).help(t("Rediger tekst (⌘E)")).accessibilityLabel(t("Rediger tekst"))
      Menu {
        Button(original ? t("Vis bearbeidet tekst") : t("Vis originaltekst"), systemImage: "text.quote") {
          state.toggleVersion(row, m)
        }
        .disabled(row.raw.isEmpty)
        if state.canPlay(row) {
          Button(t("Transkriber på nytt"), systemImage: "arrow.counterclockwise") {
            state.removal = .transcribe(row)
          }.disabled(m.busy != nil)
        }
        ReadCommand(row: row, player: state.player, text: version.text)
        Button(marked ? t("Fjern bokmerke") : t("Legg til bokmerke"), systemImage: "bookmark") {
          state.star(row)
        }
        Button(
          state.paperMode ? t("Bruk stor tekst") : t("Bruk kompakt tekst"),
          systemImage: "textformat.size"
        ) { state.paperMode.toggle() }
        Divider()
        Button(
          draft ? t("Forkast utkast …") : t("Slett diktering …"), systemImage: "trash", role: .destructive
        ) {
          state.remove(row)
        }
      } label: {
        Image(systemName: "ellipsis").font(.system(size: 17, weight: .semibold)).frame(
          width: 29, height: 34)
      }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(GlassInk.grey)
        .accessibilityLabel(t("Flere valg")).help(
          t("Vis original, les opp, endre tekststørrelse eller slett"))
      Button {
        state.copy(row, m)
      } label: {
        HStack(spacing: 6) {
          Image(systemName: copied ? "checkmark" : "doc.on.doc").contentTransition(
            .symbolEffect(.replace)
          )
          .frame(width: 18)
          Text(copied ? t("Kopiert") : t("Kopier")).frame(minWidth: 48)
        }.font(.system(size: 14, weight: .medium))
          .foregroundStyle(copied ? GlassInk.accent : GlassInk.text)
          .padding(.horizontal, layout.width < 520 ? 12 : 17).frame(height: 38)
          .contentShape(Capsule())
      }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
        .help(original ? t("Kopier originaltekst (⇧⌘C)") : t("Kopier vist tekst (⇧⌘C)"))
        .accessibilityLabel(
          copied ? t("Kopiert") : original ? t("Kopier originaltekst") : t("Kopier vist tekst"))
    }.buttonStyle(GlassPressIcon()).foregroundStyle(GlassInk.grey)
  }

  private func manuscript(_ text: String) -> some View {
    let headline = !layout.compact && layout.density < 0.6
    let point = layout.point
    return Text(text)
      .font(.system(size: point, weight: headline ? .medium : .regular))
      .tracking(headline ? -point * 0.016 : -point * 0.01)
      .lineSpacing(point * 0.10).foregroundStyle(GlassInk.text)
      .textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

@available(macOS 26.0, *)
private struct ReadCommand: View {
  let row: HistoryEntry
  @ObservedObject var player: GlassClipPlayer
  let text: String
  var body: some View {
    Button(
      player.reading ? t("Stopp opplesing") : t("Les opp vist tekst"),
      systemImage: player.reading ? "stop" : "speaker.wave.2"
    ) {
      player.read(row, text: text)
    }
  }
}

@available(macOS 26.0, *)
struct GlassWorkspace: View {
  let size: CGSize
  let inset: CGFloat
  @ObservedObject var m: AppModel
  @ObservedObject var state: GlassState
  @Environment(\.accessibilityReduceMotion) var reduce
  var body: some View {
    let entry = state.focus(m)
    let space = CGSize(width: size.width - inset, height: size.height)
    let length = state.busy ? 0 : entry.map { state.version($0, m).text.count } ?? 0
    let layout = GlassManuscriptLayout(length: length, size: space, compact: state.paperMode)
    let pad = size.height < 615 ? 39.0 : 59.0
    ZStack(alignment: .bottomLeading) {
      // The outgoing and incoming text each get their own final width. Only
      // opacity changes while the panel slides. Never interpolate line breaks.
      Group {
        if state.busy {
          GlassCaptureStatus(state: state, small: layout.tight)
        } else if let entry {
          GlassEntryView(row: entry, m: m, state: state, layout: layout)
        } else {
          ContentUnavailableView {
            Label(
              !m.searchText.isEmpty
                ? t("Ingen treff") : state.onlyStars ? t("Ingen bokmerker") : t("Klar for første diktering"),
              systemImage: "waveform")
          } actions: {
            if state.onlyStars || !m.searchText.isEmpty {
              Button(t("Vis alle")) { state.showAll(m) }.buttonStyle(.glass)
            }
          }
        }
      }
      .frame(width: layout.width)
      .frame(maxHeight: max(148, size.height - layout.bottom - 100))
      .frame(width: space.width, height: size.height - layout.bottom - 64)
      .padding(.bottom, layout.bottom)
      .id("\(state.history)-\(state.busy)-\(entry?.id ?? "")")
      .transition(
        reduce
          ? .identity
          : .asymmetric(
            insertion: .opacity.combined(with: .offset(y: 4)).animation(
              .easeOut(duration: 0.21).delay(0.115)),
            removal: .opacity.animation(.easeOut(duration: 0.115))))
      GlassVoiceButton(m: m, state: state)
        .padding(.bottom, pad - layout.density * (pad - 20))
        .frame(width: space.width)
    }
    .frame(width: size.width, height: size.height - 64, alignment: .bottomLeading)
    .animation(reduce ? nil : .smooth(duration: 0.3), value: entry?.id)
    .animation(reduce ? nil : .smooth(duration: 0.28), value: state.busy)
  }
}
