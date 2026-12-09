import SwiftUI

// ============================================================
//  Hjem: hilsen, nøkkeltall og alt som er diktert.
// ============================================================

struct Daggruppe: Identifiable {
  let id: String
  var rader: [Historikkrad]
}

struct Hjemside: View {
  @ObservedObject var m: Appmodell

  private var sok: Binding<String> {
    Binding(get: { m.sok }, set: { m.sok = $0; m.antallVist = 60 })
  }

  private var sporSlett: Binding<Bool> {
    Binding(get: { m.slettRad != nil }, set: { if !$0 { m.slettRad = nil } })
  }

  private func grupper(_ treff: [Historikkrad]) -> [Daggruppe] {
    var ut: [Daggruppe] = []
    for r in treff.prefix(m.antallVist) {
      let navn = Tekst.dagnavn(r.tid)
      if let siste = ut.indices.last, ut[siste].id == navn {
        ut[siste].rader.append(r)
      } else {
        ut.append(Daggruppe(id: navn, rader: [r]))
      }
    }
    return ut
  }

  var body: some View {
    let treff = m.treff
    Side {
      Sidehode(tittel: Tekst.hilsen(m.fornavn)) {
        HStack(spacing: 6) {
          Text(t("Hold"))
          Tastvisning(m.hurtigtast)
          Text(t("og snakk. Teksten lander der markøren står."))
        }
      }

      Hjemvarsler(m: m)

      GlassEffectContainer(spacing: Maal.luft) {
        HStack(spacing: Maal.luft) {
          let n = m.tall
          Flis(
            navn: t("Ord i dag"), tall: Tekst.tall(n.idagOrd),
            under: n.idagAntall == 0 ? t("Ingen ennå") : "\(Tekst.tall(n.idagAntall)) \(n.idagAntall == 1 ? t("diktering") : t("dikteringer"))")
          Flis(navn: t("Ord totalt"), tall: Tekst.tall(n.ord), under: "\(Tekst.tall(n.antall)) \(n.antall == 1 ? t("diktering") : t("dikteringer"))")
          Flis(navn: t("Tempo"), tall: n.ordPerMin > 0 ? Tekst.tall(n.ordPerMin) : "–", enhet: n.ordPerMin > 0 ? t("ord/min") : "", under: t("Tastatur: rundt 40"))
          Flis(navn: t("På rad"), tall: Tekst.tall(n.rekke), enhet: n.rekke == 1 ? t("dag") : t("dager"), under: n.rekke > 1 ? t("Hold den gående") : t("Dikter hver dag"))
        }
      }

      Text(t("Historikk"))
        .font(.system(size: 19, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.top, 30)
        .padding(.leading, 4)

      if m.rader.isEmpty {
        Tom(
          symbol: m.i.lagreHistorikk ? "waveform" : "eye.slash",
          tittel: m.i.lagreHistorikk ? t("Ingen dikteringer ennå") : t("Historikken er slått av"),
          tekst: m.i.lagreHistorikk
            ? t("Sett markøren i et tekstfelt, hold \(m.hurtigtast) og si noe. Det du dikterer, havner her.")
            : t("Det du dikterer, lagres ikke. Du kan slå på historikken under Personvern i innstillingene.")
        )
        .padding(.top, 14)
      } else if treff.isEmpty {
        Tom(symbol: "magnifyingglass", tittel: t("Ingen treff"), tekst: t("Ingenting i historikken inneholder «\(m.sok.trimmingCharacters(in: .whitespaces))»."))
          .padding(.top, 14)
      } else {
        ForEach(grupper(treff)) { g in
          Etikett(g.id)
            .padding(.top, -8)
          Flate {
            ForEach(Array(g.rader.enumerated()), id: \.element.id) { n, r in
              if n > 0 { Skille() }
              Historikkvisning(m: m, r: r)
            }
          }
        }
        if treff.count > m.antallVist {
          HStack {
            Spacer()
            Button(t("Vis flere")) { m.antallVist += 60 }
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
    .searchable(text: sok, placement: .toolbar, prompt: t("Søk i historikken"))
    .confirmationDialog(t("Slette denne dikteringen?"), isPresented: sporSlett, titleVisibility: .visible) {
      Button(t("Slett"), role: .destructive) {
        if let r = m.slettRad { m.slett(r) }
        m.slettRad = nil
      }
      Button(t("Avbryt"), role: .cancel) { m.slettRad = nil }
    } message: {
      Text(t("Teksten og opptaket fjernes fra Macen. Det kan ikke angres."))
    }
  }
}

/// Det som må ordnes før dikteringen virker som den skal.
struct Hjemvarsler: View {
  @ObservedObject var m: Appmodell

  var body: some View {
    if m.manglerMikrofon {
      Varsel(tittel: t("Fonem har ikke tilgang til mikrofonen"), tekst: t("Uten den kan ingenting tas opp.")) {
        if m.mikrofon == "ikke-spurt" {
          Button(t("Gi tilgang")) { m.beOmMikrofon() }.kapselknapp(framhevet: true)
        } else {
          Button(t("Åpne Systeminnstillinger")) { Tillatelser.apne(.mikrofon) }.kapselknapp(framhevet: true)
        }
      }
    }
    if !m.tilgjengelighet {
      Varsel(
        tittel: t("Fonem mangler Tilgjengelighet"),
        tekst: m.tilgangForsokt
          ? t("Står bryteren på uten at det virker? Da husker macOS en eldre utgave av Fonem. Trykk Rett opp, og slå den på igjen.")
          : t("Den trengs for å høre hurtigtasten og lime inn teksten der du skriver.")
      ) {
        if m.tilgangForsokt { Button(t("Rett opp")) { m.rettOppTilgjengelighet() }.kapselknapp() }
        Button(t("Slå på")) { m.beOmTilgjengelighet() }.kapselknapp(framhevet: true)
      }
    } else if !m.lytter {
      Varsel(tittel: t("Hurtigtasten lytter ikke"), tekst: t("Avslutt Fonem fra menylinja og åpne appen på nytt.")) {
        Button(t("Åpne Tilgjengelighet")) { Tillatelser.apne(.tilgjengelighet) }.kapselknapp()
      }
    }
    if !m.modellKlar {
      Varsel(tittel: t("Talemodellen er ikke lastet ned"), tekst: t("Den gjør tale om til tekst her på Macen.")) {
        Button(t("Åpne innstillinger")) {
          m.fane = "modell"
          m.gaTil("innstillinger")
        }
        .kapselknapp(framhevet: true)
      }
    }
    ForEach(m.konkurrenter, id: \.self) { navn in
      Varsel(tittel: t("\(navn) kjører også"), tekst: t("To dikteringsapper på samme tast starter samtidig. Avslutt den andre, eller bytt tast i innstillingene.")) {
        Button(t("Avslutt \(navn)")) { m.avslutt(app: navn) }.kapselknapp()
      }
    }
    if m.fnVarsel, m.tilgjengelighet {
      Varsel(tittel: t("macOS gjør også noe når du trykker fn"), tekst: t("Sett «Trykk 🌐-tasten for å» til «Ikke gjør noe» i Tastatur, ellers kan emojivelgeren dukke opp.")) {
        Button(t("Åpne Tastatur")) { Tillatelser.apne(.tastatur) }.kapselknapp()
      }
    }
    if m.pilleSkjult {
      Varsel(tittel: t("Pillen er skjult"), tekst: t("Den kommer tilbake av seg selv om en time.")) {
        Button(t("Vis nå")) { m.visPille() }.kapselknapp()
      }
    }
  }
}

/// Én diktering i historikken. Handlingene kommer fram når pekeren er over raden.
struct Historikkvisning: View {
  @ObservedObject var m: Appmodell
  let r: Historikkrad
  @StateObject private var sveving = Sveving()

  private var meta: String {
    var deler: [String] = []
    if !r.app.isEmpty { deler.append(Tekst.appnavn(r.app)) }
    deler.append(t("\(Tekst.tall(r.ord)) ord"))
    if r.sekunder >= 1 { deler.append("\(Int(r.sekunder.rounded())) s") }
    return deler.joined(separator: " · ")
  }

  var body: some View {
    let raa = r.raa.trimmingCharacters(in: .whitespacesAndNewlines)
    let harRaa = !raa.isEmpty && raa != r.tekst.trimmingCharacters(in: .whitespacesAndNewlines)
    let spiller = m.spiller == r.id
    let opptatt = m.opptatt == r.id
    let framme = sveving.over || spiller || opptatt

    HStack(alignment: .top, spacing: 14) {
      Text(Tekst.klokke.string(from: r.tid))
        .font(.system(size: 12))
        .monospacedDigit()
        .foregroundStyle(.white.opacity(0.55))
        .frame(width: 38, alignment: .leading)
        .padding(.top, 2)

      VStack(alignment: .leading, spacing: 6) {
        Text(r.tekst)
          .font(.system(size: 14))
          .lineSpacing(3)
          .foregroundStyle(.white.opacity(opptatt ? 0.5 : 1))
          .textSelection(.enabled)
          .fixedSize(horizontal: false, vertical: true)
        if m.raaVist.contains(r.id) {
          VStack(alignment: .leading, spacing: 3) {
            Text(t("Det modellen hørte"))
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.white.opacity(0.6))
            Text(r.raa)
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
        Ikonknapp(symbol: "doc.on.doc", hjelp: t("Kopier")) { m.kopier(r) }
        if harRaa {
          Ikonknapp(symbol: "text.alignleft", hjelp: t("Vis det modellen hørte"), aktiv: m.raaVist.contains(r.id)) { m.vekslRaa(r.id) }
        }
        if r.harLyd {
          Ikonknapp(symbol: spiller ? "stop.fill" : "play.fill", hjelp: spiller ? t("Stopp avspilling") : t("Spill av opptaket"), aktiv: spiller) { m.spill(r) }
          Ikonknapp(symbol: "arrow.counterclockwise", hjelp: t("Transkriber på nytt"), arbeider: opptatt) { m.provIgjen(r) }
        }
        Ikonknapp(symbol: "trash", hjelp: t("Slett")) { m.slettRad = r }
      }
      .opacity(framme ? 1 : 0)
      .allowsHitTesting(framme)
      .animation(.easeOut(duration: 0.14), value: framme)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 11)
    .background(
      ConcentricRectangle(corners: .concentric(minimum: 10), isUniform: true)
        .fill(.white.opacity(sveving.over ? 0.06 : 0))
    )
    .padding(6)
    .contentShape(Rectangle())
    .onHover { sveving.over = $0 }
  }
}
