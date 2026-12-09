import SwiftUI

// ============================================================
//  Home: greeting, key figures and everything that has been dictated.
// ============================================================

struct DayGroup: Identifiable {
  let id: String
  var rows: [HistoryEntry]
}

struct HomePage: View {
  @ObservedObject var m: AppModel

  private var searchText: Binding<String> {
    Binding(get: { m.searchText }, set: { m.searchText = $0; m.visibleCount = 60 })
  }

  private var confirmDelete: Binding<Bool> {
    Binding(get: { m.rowToDelete != nil }, set: { if !$0 { m.rowToDelete = nil } })
  }

  private func groupByDay(_ matches: [HistoryEntry]) -> [DayGroup] {
    var out: [DayGroup] = []
    for r in matches.prefix(m.visibleCount) {
      let name = Formatting.dayName(r.timestamp)
      if let isLast = out.indices.last, out[isLast].id == name {
        out[isLast].rows.append(r)
      } else {
        out.append(DayGroup(id: name, rows: [r]))
      }
    }
    return out
  }

  var body: some View {
    let matches = m.matches
    Side {
      PageHeader(heading: Formatting.greeting(m.firstName)) {
        HStack(spacing: 6) {
          Text(t("Hold"))
          KeyCombo(m.hotkey)
          Text(t("og snakk. Teksten lander der markøren står."))
        }
      }

      HomeBanners(m: m)

      GlassEffectContainer(spacing: Metrics.airGap) {
        HStack(spacing: Metrics.airGap) {
          let n = m.numbers
          Tile(
            name: t("Ord i dag"), numbers: Formatting.numbers(n.todayWords),
            under: n.todayCount == 0 ? t("Ingen ennå") : "\(Formatting.numbers(n.todayCount)) \(n.todayCount == 1 ? t("diktering") : t("dikteringer"))")
          Tile(name: t("Ord totalt"), numbers: Formatting.numbers(n.word), under: "\(Formatting.numbers(n.total)) \(n.total == 1 ? t("diktering") : t("dikteringer"))")
          Tile(name: t("Tempo"), numbers: n.wordsPerMinute > 0 ? Formatting.numbers(n.wordsPerMinute) : "–", unit: n.wordsPerMinute > 0 ? t("ord/min") : "", under: t("Tastatur: rundt 40"))
          Tile(name: t("På rad"), numbers: Formatting.numbers(n.streak), unit: n.streak == 1 ? t("dag") : t("dager"), under: n.streak > 1 ? t("Hold den gående") : t("Dikter hver dag"))
        }
      }

      Text(t("Historikk"))
        .font(.system(size: 19, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.top, 30)
        .padding(.leading, 4)

      if m.rows.isEmpty {
        EmptyState(
          symbol: m.i.saveHistory ? "waveform" : "eye.slash",
          heading: m.i.saveHistory ? t("Ingen dikteringer ennå") : t("Historikken er slått av"),
          text: m.i.saveHistory
            ? t("Sett markøren i et tekstfelt, hold \(m.hotkey) og si noe. Det du dikterer, havner her.")
            : t("Det du dikterer, lagres ikke. Du kan slå på historikken under Personvern i innstillingene.")
        )
        .padding(.top, 14)
      } else if matches.isEmpty {
        EmptyState(symbol: "magnifyingglass", heading: t("Ingen treff"), text: t("Ingenting i historikken inneholder «\(m.searchText.trimmingCharacters(in: .whitespaces))»."))
          .padding(.top, 14)
      } else {
        ForEach(groupByDay(matches)) { g in
          Caption(g.id)
            .padding(.top, -8)
          Surface {
            ForEach(Array(g.rows.enumerated()), id: \.element.id) { n, r in
              if n > 0 { Separator() }
              HistoryEntryView(m: m, r: r)
            }
          }
        }
        if matches.count > m.visibleCount {
          HStack {
            Spacer()
            Button(t("Vis flere")) { m.visibleCount += 60 }
              .buttonStyle(.glass)
              .buttonBorderShape(.capsule)
              .controlSize(.large)
            Spacer()
          }
          .padding(.top, 20)
        }
      }
    }
    .navigationTitle(t("Hjem"))
    .searchable(text: searchText, placement: .toolbar, prompt: t("Søk i historikken"))
    .confirmationDialog(t("Slette denne dikteringen?"), isPresented: confirmDelete, titleVisibility: .visible) {
      Button(t("Slett"), role: .destructive) {
        if let r = m.rowToDelete { m.delete(r) }
        m.rowToDelete = nil
      }
      Button(t("Avbryt"), role: .cancel) { m.rowToDelete = nil }
    } message: {
      Text(t("Teksten og opptaket fjernes fra Macen. Det kan ikke angres."))
    }
  }
}

/// What needs fixing before dictation works as it should.
struct HomeBanners: View {
  @ObservedObject var m: AppModel

  var body: some View {
    if m.missingMicrophone {
      Banner(heading: t("Fonem har ikke tilgang til mikrofonen"), text: t("Uten den kan ingenting tas opp.")) {
        if m.microphone == "ikke-spurt" {
          Button(t("Gi tilgang")) { m.requestMicrophone() }.capsuleButton(prominent: true)
        } else {
          Button(t("Åpne Systeminnstillinger")) { Permissions.reveal(.microphone) }.capsuleButton(prominent: true)
        }
      }
    }
    if !m.accessibility {
      Banner(
        heading: t("Fonem mangler Tilgjengelighet"),
        text: !m.otherCopies.isEmpty
          ? t("Det finnes flere kopier av Fonem på Macen (\(m.otherCopies.joined(separator: ", "))). Bryteren du slo på kan høre til en annen kopi. Slett de andre, trykk Rett opp og slå den på igjen.")
          : m.accessAttempted
          ? t("Står bryteren på uten at det virker? Da husker macOS en eldre utgave av Fonem. Trykk Rett opp, og slå den på igjen.")
          : t("Den trengs for å høre hurtigtasten og lime inn teksten der du skriver.")
      ) {
        Button(t("Rett opp")) { m.fixAccessibility() }.capsuleButton()
        Button(t("Slå på")) { m.requestAccessibility() }.capsuleButton(prominent: true)
      }
    } else if !m.isListening {
      Banner(heading: t("Hurtigtasten lytter ikke"), text: t("Avslutt Fonem fra menylinja og åpne appen på nytt.")) {
        Button(t("Åpne Tilgjengelighet")) { Permissions.reveal(.accessibility) }.capsuleButton()
      }
    }
    if !m.modelReady {
      Banner(heading: t("Talemodellen er ikke lastet ned"), text: t("Den gjør tale om til tekst her på Macen.")) {
        Button(t("Åpne innstillinger")) {
          m.selectedTab = "modell"
          m.goTo("innstillinger")
        }
        .capsuleButton(prominent: true)
      }
    }
    ForEach(m.competitors, id: \.self) { name in
      Banner(heading: t("\(name) kjører også"), text: t("To dikteringsapper på samme tast starter samtidig. Avslutt den andre, eller bytt tast i innstillingene.")) {
        Button(t("Avslutt \(name)")) { m.shutDown(app: name) }.capsuleButton()
      }
    }
    if m.fnWarning, m.accessibility {
      Banner(heading: t("macOS gjør også noe når du trykker fn"), text: t("Sett «Trykk 🌐-tasten for å» til «Ikke gjør noe» i Tastatur, ellers kan emojivelgeren dukke opp.")) {
        Button(t("Åpne Tastatur")) { Permissions.reveal(.keyboard) }.capsuleButton()
      }
    }
    if m.pillHidden {
      Banner(heading: t("Pillen er skjult"), text: t("Den kommer tilbake av seg selv om en time.")) {
        Button(t("Vis nå")) { m.showPill() }.capsuleButton()
      }
    }
  }
}

/// One dictation in the history. The actions appear when the pointer is over the row.
struct HistoryEntryView: View {
  @ObservedObject var m: AppModel
  let r: HistoryEntry
  @StateObject private var hoverState = HoverTracker()

  private var meta: String {
    var parts: [String] = []
    if !r.app.isEmpty { parts.append(Formatting.appName(r.app)) }
    parts.append(t("\(Formatting.numbers(r.word)) ord"))
    if r.seconds >= 1 { parts.append("\(Int(r.seconds.rounded())) s") }
    return parts.joined(separator: " · ")
  }

  var body: some View {
    let raw = r.raw.trimmingCharacters(in: .whitespacesAndNewlines)
    let hasRaw = !raw.isEmpty && raw != r.text.trimmingCharacters(in: .whitespacesAndNewlines)
    let player = m.player == r.id
    let busy = m.busy == r.id
    let revealed = hoverState.over || player || busy

    HStack(alignment: .top, spacing: 14) {
      Text(Formatting.clockFormatter.string(from: r.timestamp))
        .font(.system(size: 12))
        .monospacedDigit()
        .foregroundStyle(.white.opacity(0.55))
        .frame(width: 38, alignment: .leading)
        .padding(.top, 2)

      VStack(alignment: .leading, spacing: 6) {
        Text(r.text)
          .font(.system(size: 14))
          .lineSpacing(3)
          .foregroundStyle(.white.opacity(busy ? 0.5 : 1))
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        if m.rawShown.contains(r.id) {
          VStack(alignment: .leading, spacing: 3) {
            Text(t("Det modellen hørte"))
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.white.opacity(0.6))
            Text(r.raw)
              .font(.system(size: 13))
              .foregroundStyle(.white.opacity(0.82))
              .textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
          }
          .padding(.horizontal, 11)
          .padding(.vertical, 9)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(ConcentricRectangle(corners: .concentric(minimum: 9), isUniform: true).fill(.white.opacity(0.07)))
        }
        Text(meta)
          .font(.system(size: 11.5))
          .foregroundStyle(.white.opacity(0.55))
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      HStack(spacing: 5) {
        IconButton(symbol: "doc.on.doc", help: t("Kopier")) { m.copy(r) }
        if hasRaw {
          IconButton(symbol: "text.alignleft", help: t("Vis det modellen hørte"), active: m.rawShown.contains(r.id)) { m.toggleRaw(r.id) }
        }
        if r.hasAudio {
          IconButton(symbol: player ? "stop.fill" : "play.fill", help: player ? t("Stopp avspilling") : t("Spill av opptaket"), active: player) { m.play(r) }
          IconButton(symbol: "arrow.counterclockwise", help: t("Transkriber på nytt"), isBusy: busy) { m.retry(r) }
        }
        IconButton(symbol: "trash", help: t("Slett")) { m.rowToDelete = r }
      }
      .opacity(revealed ? 1 : 0)
      .allowsHitTesting(revealed)
      .animation(.easeOut(duration: 0.14), value: revealed)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 11)
    .background(
      ConcentricRectangle(corners: .concentric(minimum: 10), isUniform: true)
        .fill(.white.opacity(hoverState.over ? 0.06 : 0))
    )
    .padding(6)
    .contentShape(Rectangle())
    .onHover { hoverState.over = $0 }
  }
}
