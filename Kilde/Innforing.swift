import SwiftUI

// ============================================================
//  Innføringen: det som må på plass før første diktering.
//  Fem steg på ett kort av glass, midt i vinduet.
// ============================================================

struct Innforing: View {
  @ObservedObject var m: Appmodell

  private static let steg = ["velkommen", "tillatelser", "modell", "hurtigtast", "prov"]

  /// Modellen innføringen laster ned: den valgte, ellers den anbefalte.
  private var modell: Modellstatus? {
    m.valgtModell ?? m.modeller.first { $0.info.id == Talesprak.anbefaltModell(m.i.sprak) } ?? m.modeller.first
  }

  var body: some View {
    let n = min(max(0, m.innforingssteg), Self.steg.count - 1)
    let steg = Self.steg[n]
    let modellKlar = modell?.installert ?? false
    let kanVidere = steg == "tillatelser" ? (!m.manglerMikrofon && m.tilgjengelighet) : steg == "modell" ? modellKlar : true
    let siste = n == Self.steg.count - 1

    VStack(alignment: .leading, spacing: 0) {
      Group {
        switch steg {
        case "tillatelser": Tillatelsessteg(m: m)
        case "modell": Modellsteg(m: m, modell: modell)
        case "hurtigtast": Tastesteg(m: m)
        case "prov": Provesteg(m: m)
        default: Velkomststeg()
        }
      }
      .frame(maxWidth: .infinity, minHeight: 318, alignment: .topLeading)
      .id(steg)
      .transition(.opacity)

      HStack(spacing: 10) {
        HStack(spacing: 6) {
          ForEach(0..<Self.steg.count, id: \.self) { i in
            Capsule()
              .fill(.white.opacity(i == n ? 0.95 : 0.26))
              .frame(width: i == n ? 18 : 6, height: 6)
          }
        }
        .accessibilityElement()
        .accessibilityLabel(t("Steg \(n + 1) av \(Self.steg.count)"))
        Spacer()
        if n > 0 {
          Button(t("Tilbake")) { ga(til: n - 1) }
            .kapselknapp()
            .controlSize(.large)
        }
        if !siste, !kanVidere {
          Button(t("Hopp over")) { ga(til: n + 1) }
            .kapselknapp()
            .controlSize(.large)
        }
        if siste {
          Button(t("Ferdig")) { m.innforingFerdig() }
            .keyboardShortcut(.defaultAction)
            .kapselknapp(framhevet: true)
            .controlSize(.large)
        } else {
          Button(n == 0 ? t("Kom i gang") : t("Fortsett")) { ga(til: n + 1) }
            .keyboardShortcut(steg == "hurtigtast" && m.fangerTast ? nil : .defaultAction)
            .kapselknapp(framhevet: true)
            .controlSize(.large)
            .disabled(!kanVidere)
        }
      }
      .padding(.top, 26)
    }
    .padding(34)
    .frame(width: 600)
    .glassflate(radius: 32, tone: Color.black.opacity(0.3))
    .padding(40)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background { Bakgrunn(navn: m.i.bakgrunn) }
    .navigationTitle("Fonem")
  }

  private func ga(til n: Int) {
    m.avbrytFangst()
    withAnimation(.easeInOut(duration: 0.22)) { m.innforingssteg = n }
  }
}

struct Stegtittel: View {
  let tittel: String
  let ingress: String

  var body: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text(tittel)
        .font(.system(size: 27, weight: .bold))
        .foregroundStyle(.white)
      Text(ingress)
        .font(.system(size: 14.5))
        .lineSpacing(3)
        .foregroundStyle(.white.opacity(0.78))
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.bottom, 22)
  }
}

/// Én ting som må ordnes: forklaring til venstre, knapp eller hake til høyre.
struct Krav<Kontroll: View>: View {
  let tittel: String
  let tekst: String
  var varsel = false
  @ViewBuilder var kontroll: Kontroll

  var body: some View {
    HStack(alignment: .center, spacing: 14) {
      VStack(alignment: .leading, spacing: 3) {
        Text(tittel)
          .font(.system(size: 14, weight: .semibold))
          .foregroundStyle(.white)
        Text(tekst)
          .font(.system(size: 12.5))
          .foregroundStyle(.white.opacity(0.7))
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 8)
      HStack(spacing: 8) { kontroll }.fixedSize()
    }
    .padding(.horizontal, 15)
    .padding(.vertical, 13)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      ConcentricRectangle(corners: .concentric(minimum: 14), isUniform: true)
        .fill(varsel ? Farger.varsel.opacity(0.14) : Color.white.opacity(0.07))
    )
    .padding(.bottom, 10)
  }
}

struct Gitt: View {
  let tekst: String

  var body: some View {
    Label(tekst, systemImage: "checkmark.circle.fill")
      .font(.system(size: 13, weight: .semibold))
      .foregroundStyle(Farger.god)
  }
}

// MARK: - Stegene

struct Velkomststeg: View {
  /// Det midterste punktet følger språket det skal dikteres på: norsk har sin egen modell.
  private static var punkter: [(String, String, String)] {
    let norsk = Talesprak.erNorsk(Lager.innstillinger.verdi.sprak)
    return [
      ("lock.fill", t("Alt skjer på Macen"), t("Lyden forlater aldri maskinen. Ingen konto, ingen sky, ingen kostnad.")),
      norsk
        ? ("waveform", t("Trent på norsk"), t("Modellen fra Nasjonalbiblioteket forstår dialekter, navn og fagord."))
        : ("waveform", t("Forstår språket ditt"), t("Talemodellen kjenner 99 språk, fra engelsk til japansk.")),
      ("wand.and.sparkles", t("Ryddet tekst"), t("Nøling og fyllord tas bort, og tonen tilpasses appen du skriver i.")),
    ]
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Stegtittel(tittel: t("Snakk i stedet for å skrive"), ingress: t("Fonem gjør det du sier om til ferdig tekst, i alle apper. Hold en tast, snakk, slipp."))
      VStack(alignment: .leading, spacing: 17) {
        ForEach(Self.punkter, id: \.0) { symbol, tittel, tekst in
          HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
              .font(.system(size: 15, weight: .semibold))
              .foregroundStyle(Farger.aksent)
              .frame(width: 38, height: 38)
              .background(Circle().fill(.white.opacity(0.09)))
            VStack(alignment: .leading, spacing: 2) {
              Text(tittel)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
              Text(tekst)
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

struct Tillatelsessteg: View {
  @ObservedObject var m: Appmodell

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Stegtittel(tittel: t("To tillatelser"), ingress: t("macOS spør før en app får lytte eller skrive. Fonem trenger begge for å virke."))
      Krav(tittel: t("Mikrofon"), tekst: t("For å ta opp det du sier mens du holder hurtigtasten.")) {
        if m.mikrofon == "gitt" {
          Gitt(tekst: t("Gitt"))
        } else if m.mikrofon == "ikke-spurt" {
          Button(t("Gi tilgang")) { m.beOmMikrofon() }.kapselknapp(framhevet: true)
        } else {
          Button(t("Åpne Systeminnstillinger")) { Tillatelser.apne(.mikrofon) }.kapselknapp()
        }
      }
      Krav(
        tittel: t("Tilgjengelighet"),
        tekst: !m.tilgjengelighet && m.tilgangForsokt
          ? t("Står bryteren på uten at det virker? Da husker macOS en eldre utgave av Fonem. Trykk Rett opp, og slå den på igjen.")
          : t("For å høre hurtigtasten og lime inn teksten der du skriver. Slå på Fonem i lista som åpnes, så merker appen det selv.")
      ) {
        if m.tilgjengelighet {
          Gitt(tekst: t("Gitt"))
        } else {
          if m.tilgangForsokt { Button(t("Rett opp")) { m.rettOppTilgjengelighet() }.kapselknapp() }
          Button(t("Slå på")) { m.beOmTilgjengelighet() }.kapselknapp(framhevet: m.mikrofon == "gitt")
        }
      }
    }
  }
}

struct Modellsteg: View {
  @ObservedObject var m: Appmodell
  let modell: Modellstatus?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Stegtittel(tittel: t("Talemodellen"), ingress: t("Det er den som gjør tale om til tekst. Den ligger på Macen og virker uten nett, så den må lastes ned én gang."))
      HStack(spacing: 10) {
        Text(t("Språket du snakker"))
          .font(.system(size: 13.5, weight: .medium))
          .foregroundStyle(.white)
        Spacer(minLength: 12)
        Picker(t("Språket du snakker"), selection: Binding(get: { m.i.sprak }, set: { m.velgTalesprak($0) })) {
          Text(Talesprak.navn(Talesprak.auto)).tag(Talesprak.auto)
          Divider()
          ForEach(Talesprak.forst, id: \.self) { k in Text(Talesprak.navn(k)).tag(k) }
          Divider()
          ForEach(Talesprak.ovrige, id: \.self) { k in Text(Talesprak.navn(k)).tag(k) }
        }
        .labelsHidden()
        .fixedSize()
        .disabled(m.nedlasting != nil)
      }
      .padding(.bottom, 14)
      if let s = modell {
        Modellrad(m: m, s: s)
          .padding(.horizontal, -3)
          .background(ConcentricRectangle(corners: .concentric(minimum: 14), isUniform: true).fill(.white.opacity(0.07)))
        if s.installert {
          Gitt(tekst: t("Modellen er på plass."))
            .padding(.top, 14)
        } else if let feil = m.nedlastingsfeil {
          Text(feil)
            .font(.system(size: 12.5))
            .foregroundStyle(Farger.varsel)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 12)
        }
      }
    }
  }
}

struct Tastesteg: View {
  @ObservedObject var m: Appmodell

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Stegtittel(tittel: t("Velg hurtigtast"), ingress: t("Tasten du holder inne mens du snakker. Velg en du ikke bruker til noe annet."))
      HStack(spacing: 14) {
        Tastvisning(m.hurtigtast, stor: true)
        Spacer(minLength: 8)
        HStack(spacing: 8) { Hurtigtastvelger(m: m) }.fixedSize()
      }
      .padding(.horizontal, 15)
      .padding(.vertical, 13)
      .background(ConcentricRectangle(corners: .concentric(minimum: 14), isUniform: true).fill(.white.opacity(0.07)))
      .padding(.bottom, 10)

      ForEach(m.konkurrenter, id: \.self) { navn in
        Krav(tittel: t("\(navn) kjører også"), tekst: t("Lytter den på samme tast, starter begge samtidig. Avslutt den, eller velg en annen tast over."), varsel: true) {
          Button(t("Avslutt \(navn)")) { m.avslutt(app: navn) }.kapselknapp()
        }
      }
      if m.fnSperret {
        Krav(
          tittel: t("Emojivelgeren på fn er slått av"),
          tekst: t("Fonem har satt «Trykk 🌐-tasten for å» til «Ikke gjør noe» i macOS, så fn bare styrer dikteringen. Du kan slå det på igjen under Innstillinger.")
        ) { EmptyView() }
      }
      if m.fnVarsel {
        Krav(
          tittel: t("macOS gjør også noe når du trykker fn"),
          tekst: t("Sett «Trykk 🌐-tasten for å» til «Ikke gjør noe» i Tastatur, ellers kan emojivelgeren dukke opp."), varsel: true
        ) {
          Button(t("Åpne Tastatur")) { Tillatelser.apne(.tastatur) }.kapselknapp()
        }
      }
    }
  }
}

struct Provesteg: View {
  @ObservedObject var m: Appmodell
  @FocusState private var fokus: Bool

  var body: some View {
    let mangler = m.manglerMikrofon || !m.tilgjengelighet || !m.modellKlar
    let lytter = m.fase == .tarOpp || m.fase == .handsfri
    VStack(alignment: .leading, spacing: 0) {
      Stegtittel(tittel: t("Prøv selv"), ingress: t("Klikk i feltet, hold \(m.hurtigtast) og si en setning eller to. Slipp når du er ferdig."))
      TextEditor(text: $m.provetekst)
        .font(.system(size: 14))
        .lineSpacing(3)
        .scrollContentBackground(.hidden)
        .focused($fokus)
        .padding(.horizontal, 9)
        .padding(.vertical, 11)
        .frame(height: 128)
        .background(ConcentricRectangle(corners: .concentric(minimum: 14), isUniform: true).fill(.white.opacity(0.08)))
        .overlay(alignment: .topLeading) {
          if m.provetekst.isEmpty {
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
        if mangler {
          Text(t("Noe mangler fortsatt. Gå tilbake og fullfør stegene, så virker dikteringen."))
        } else if lytter {
          HStack(spacing: 7) {
            Circle().fill(Farger.opptak).frame(width: 7, height: 7)
            Text(t("Lytter …"))
          }
        } else if m.fase == .behandler {
          Text(t("Skriver …"))
        } else if m.proveVirket {
          Label(t("Det virker. Sånn dikterer du i alle apper."), systemImage: "checkmark.circle.fill")
            .foregroundStyle(Farger.god)
        } else {
          Text(t("Tips: dobbelttrykk \(m.hurtigtast) for å diktere uten å holde."))
        }
      }
      .font(.system(size: 12.5, weight: .medium))
      .foregroundStyle(.white.opacity(0.72))
      .padding(.top, 13)
    }
    .onAppear { fokus = true }
  }
}
