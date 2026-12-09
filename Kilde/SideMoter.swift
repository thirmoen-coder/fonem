import SwiftUI

// ============================================================
//  Møter: notatet som pågår, og de som er lagret.
// ============================================================

struct Moteside: View {
  @ObservedObject var m: Appmodell

  private var sletter: Binding<Bool> {
    Binding(get: { m.slettMote != nil }, set: { if !$0 { m.slettMote = nil } })
  }

  var body: some View {
    let aktivt = m.moter.first { $0.id == m.moteAktivt }
    let ferdige = m.moter.filter { $0.id != m.moteAktivt }
    Side {
      Sidehode(
        tittel: t("Møter"),
        tekst: t("Fonem skriver ned det som blir sagt i samtalene dine: mikrofonen din som «Meg», lyden fra Macen som «Andre». Lyden lagres ikke, og teksten blir på Macen."))

      Flate {
        Rad(tittel: t("Oppdag samtaler"), hjelp: t("Når Zoom, Teams, Meet, FaceTime, WhatsApp eller en nettleser bruker mikrofonen, spør Fonem om du vil ta møtenotat.")) {
          Bryter(navn: t("Oppdag samtaler"), paa: m.felt(\.oppdagSamtaler))
        }
      }

      if let n = aktivt {
        Etikett(t("Pågår nå"))
        Flate {
          HStack(spacing: 12) {
            Circle()
              .fill(Farger.opptak)
              .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 3) {
              Text(m.moteAvslutter ? t("Gjør ferdig teksten …") : t("Tar møtenotat") + (n.app.isEmpty ? "" : " · \(n.app)"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
              Text(Moter.tid(Double(m.moteSekunder)) + (m.moteHorerAndre ? t(" · hører deg og de andre") : t(" · hører mikrofonen din")))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.62))
            }
            Spacer(minLength: 8)
            if m.moteAvslutter {
              ProgressView().controlSize(.small)
            } else {
              Button(t("Stopp")) { m.stoppMote() }
                .kapselknapp(farlig: true)
            }
          }
          .padding(.horizontal, Maal.inn)
          .padding(.vertical, 14)
          if !n.linjer.isEmpty {
            Skille()
            Motelinjer(linjer: Array(n.linjer.suffix(6)))
          }
        }
      }

      if ferdige.isEmpty, aktivt == nil {
        Tom(
          symbol: "person.2.wave.2", tittel: t("Ingen møtenotater ennå"),
          tekst: t("Start et notat når du er i en samtale, eller la Fonem spørre når den merker at en samtale starter. Si fra til de andre at du tar notat.")
        ) {
          Button(t("Start møtenotat")) { m.startMote() }
            .kapselknapp(framhevet: true)
            .controlSize(.large)
        }
        .padding(.top, 22)
      } else if !ferdige.isEmpty {
        Etikett(t("Notater"))
        Flate {
          ForEach(Array(ferdige.enumerated()), id: \.element.id) { nr, n in
            if nr > 0 { Skille() }
            Moterad(m: m, notat: n, apen: m.apentMote == n.id)
          }
        }
      }
    }
    .navigationTitle(t("Møter"))
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        if m.moteAktivt == nil {
          Button { m.startMote() } label: { Label(t("Start møtenotat"), systemImage: "record.circle") }
            .help(t("Start møtenotat"))
        } else {
          Button { m.stoppMote() } label: { Label(t("Stopp møtenotat"), systemImage: "stop.circle") }
            .help(t("Stopp møtenotat"))
            .disabled(m.moteAvslutter)
        }
      }
    }
    .confirmationDialog(t("Slette møtenotatet?"), isPresented: sletter, titleVisibility: .visible) {
      Button(t("Slett"), role: .destructive) {
        if let n = m.slettMote { m.slett(n) }
        m.slettMote = nil
      }
      Button(t("Avbryt"), role: .cancel) { m.slettMote = nil }
    } message: {
      Text(t("Teksten fra møtet fjernes fra Macen. Det kan ikke angres."))
    }
  }
}

/// Ett lagret notat: tittel og lengde, og hele teksten når raden er åpnet.
struct Moterad: View {
  @ObservedObject var m: Appmodell
  let notat: Motenotat
  let apen: Bool
  @StateObject private var sveving = Sveving()

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 12) {
        Button {
          m.apentMote = apen ? nil : notat.id
        } label: {
          HStack(spacing: 10) {
            Image(systemName: "chevron.right")
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.white.opacity(0.6))
              .rotationEffect(.degrees(apen ? 90 : 0))
              .frame(width: 12)
            VStack(alignment: .leading, spacing: 3) {
              Text(Moter.tittel(notat))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
              Text(Moter.varighet(notat.sekunder) + " · " + (notat.linjer.first?.tekst ?? ""))
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.62))
                .lineLimit(1)
            }
            Spacer(minLength: 8)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Moter.tittel(notat))
        HStack(spacing: 5) {
          Ikonknapp(symbol: "doc.on.doc", hjelp: t("Kopier hele notatet")) { m.kopier(notat) }
          Ikonknapp(symbol: "trash", hjelp: t("Slett")) { m.slettMote = notat }
        }
        .opacity(sveving.over ? 1 : 0.55)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 10)
      .background(
        ConcentricRectangle(corners: .concentric(minimum: 10), isUniform: true)
          .fill(.white.opacity(sveving.over ? 0.06 : 0))
      )
      .padding(6)
      .onHover { sveving.over = $0 }

      if apen {
        Skille()
        Sammendragsblokk(m: m, notat: notat)
        Skille()
        Motelinjer(linjer: notat.linjer)
      }
    }
  }
}

/// Hovedpunktene øverst i et åpent notat: de viktigste replikkene, ordrett, eller knappen som finner dem.
struct Sammendragsblokk: View {
  @ObservedObject var m: Appmodell
  let notat: Motenotat

  /// «- Andre [00:12]: teksten» → (hvem, tid, tekst)
  private func deler(_ l: String) -> (String, String, String) {
    let kropp = String(l.dropFirst(2))
    guard let kolon = kropp.range(of: "]: "), let klamme = kropp.range(of: " [") else { return ("", "", kropp) }
    return (String(kropp[..<klamme.lowerBound]), String(kropp[klamme.upperBound..<kolon.lowerBound]), String(kropp[kolon.upperBound...]))
  }

  var body: some View {
    let skriver = m.skriverSammendrag == notat.id
    let linjer = Moter.visSammendrag(notat.sammendrag ?? "").components(separatedBy: "\n").filter { !$0.isEmpty }
    let forKort = !Motesammendrag.kanLages(notat)
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Text(t("Hovedpunkter"))
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.white.opacity(0.62))
        Spacer(minLength: 8)
        if skriver {
          ProgressView().controlSize(.small)
          Text(t("Leser utskriften …"))
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.62))
        } else if !forKort {
          Button(linjer.isEmpty ? t("Finn hovedpunkter") : t("Finn på nytt")) { m.lagSammendrag(notat) }
            .kapselknapp()
            .controlSize(.small)
            .disabled(m.skriverSammendrag != nil)
        }
      }
      if linjer.isEmpty {
        Text(forKort ? t("Møtet er for kort til å plukke ut hovedpunkter.") : t("Språkmodellen på Macen plukker ut de viktigste replikkene og det som ble avtalt. Ordene gjengis slik de ble sagt."))
          .font(.system(size: 12.5))
          .foregroundStyle(.white.opacity(0.62))
          .fixedSize(horizontal: false, vertical: true)
      } else {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(Array(linjer.enumerated()), id: \.offset) { _, l in
            if l.hasPrefix("- ") {
              let (hvem, tid, tekst) = deler(l)
              HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(tid)
                  .font(.system(size: 11.5))
                  .monospacedDigit()
                  .foregroundStyle(.white.opacity(0.5))
                  .frame(width: 46, alignment: .leading)
                Text(hvem)
                  .font(.system(size: 12.5, weight: .semibold))
                  .foregroundStyle(hvem == t("Meg") ? Farger.aksent : .white.opacity(0.86))
                  .frame(width: 46, alignment: .leading)
                Text(tekst)
                  .font(.system(size: 13.5))
                  .foregroundStyle(.white.opacity(0.94))
                  .lineSpacing(3)
                  .textSelection(.enabled)
                  .fixedSize(horizontal: false, vertical: true)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
            } else {
              Text(l.hasSuffix(":") ? String(l.dropLast()) : l)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.62))
                .padding(.top, 6)
            }
          }
        }
        Text(t("Plukket ut på Macen. Replikkene står ordrett, hele utskriften følger under."))
          .font(.system(size: 11.5))
          .foregroundStyle(.white.opacity(0.46))
          .padding(.top, 2)
      }
    }
    .padding(.horizontal, Maal.inn)
    .padding(.vertical, 14)
  }
}

/// Replikkene: tid, hvem og tekst.
struct Motelinjer: View {
  let linjer: [Motelinje]

  var body: some View {
    LazyVStack(alignment: .leading, spacing: 10) {
      ForEach(linjer) { l in
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          Text(Moter.tid(l.t))
            .font(.system(size: 11.5))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.5))
            .frame(width: 46, alignment: .leading)
          Text(l.hvem == "meg" ? t("Meg") : t("Andre"))
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(l.hvem == "meg" ? Farger.aksent : .white.opacity(0.86))
            .frame(width: 46, alignment: .leading)
          Text(l.tekst)
            .font(.system(size: 13.5))
            .foregroundStyle(.white.opacity(0.94))
            .lineSpacing(3)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .padding(.horizontal, Maal.inn)
    .padding(.vertical, 14)
  }
}
