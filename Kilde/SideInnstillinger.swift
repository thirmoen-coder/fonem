import SwiftUI

// ============================================================
//  Innstillinger, delt i seks faner. Fanene ligger i verktøy-
//  linja, som i Systeminnstillinger og Safari.
// ============================================================

struct Innstillingsside: View {
  @ObservedObject var m: Appmodell

  private static let faner = [
    ("generelt", t("Generelt")), ("lyd", t("Lyd")), ("tekst", t("Tekst")), ("modell", t("Modell")), ("personvern", t("Personvern")), ("om", t("Om")),
  ]

  var body: some View {
    Side {
      switch m.fane {
      case "lyd": Lydfane(m: m)
      case "tekst": Tekstfane(m: m)
      case "modell": Modellfane(m: m)
      case "personvern": Personvernfane(m: m)
      case "om": Omfane(m: m)
      default: Generellfane(m: m)
      }
    }
    .navigationTitle(t("Innstillinger"))
    .toolbar {
      ToolbarItem(placement: .principal) {
        Picker(t("Del av innstillingene"), selection: $m.fane) {
          ForEach(Self.faner, id: \.0) { Text($0.1).tag($0.0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
      }
    }
    .confirmationDialog(t("Slette all historikk?"), isPresented: $m.sporSlettAlt, titleVisibility: .visible) {
      Button(t("Slett alt"), role: .destructive) { m.slettHistorikk(ogsaTall: false) }
      Button(t("Slett alt, og nullstill tallene under Innsikt"), role: .destructive) { m.slettHistorikk(ogsaTall: true) }
      Button(t("Avbryt"), role: .cancel) {}
    } message: {
      Text(t("Alle tekster og opptak fjernes fra Macen. Det kan ikke angres."))
    }
    .onChange(of: m.fane) {
      m.avbrytFangst()
      m.stoppMikrofontest()
    }
    .onDisappear {
      m.avbrytFangst()
      m.stoppMikrofontest()
    }
  }
}

/// En bryter uten synlig navn (navnet står i raden), men med navn for VoiceOver.
struct Bryter: View {
  let navn: String
  let paa: Binding<Bool>
  var avslatt = false

  var body: some View {
    Toggle(navn, isOn: paa)
      .toggleStyle(.switch)
      .labelsHidden()
      .disabled(avslatt)
  }
}

// MARK: - Generelt

/// Velger hurtigtast: en av de faste, eller en egen som fanges fra tastaturet.
struct Hurtigtastvelger: View {
  @ObservedObject var m: Appmodell

  private var valg: Binding<Hurtigtastvalg> {
    Binding(get: { m.i.hurtigtast }, set: { ny in m.sett { $0.hurtigtast = ny } })
  }

  var body: some View {
    if m.fangerTast {
      Text(t("Trykk tasten, kombinasjonen eller museknappen …"))
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(Farger.aksent)
      Button(t("Avbryt")) { m.avbrytFangst() }.kapselknapp()
    } else {
      Picker(t("Hurtigtast"), selection: valg) {
        Text("fn (🌐)").tag(Hurtigtastvalg.fn)
        Text(t("Høyre ⌥ option")).tag(Hurtigtastvalg.hoyreOption)
        Text(t("Høyre ⌘ kommando")).tag(Hurtigtastvalg.hoyreKommando)
        Text(t("⌃ kontroll + ⌥ option")).tag(Hurtigtastvalg.kontrollOption)
        if !m.i.egenVisning.isEmpty || m.i.hurtigtast == .egendefinert {
          Text(t("Egen: \(m.i.hurtigtast == .egendefinert ? m.hurtigtast : Hurtigtast.visning(valg: .egendefinert, kode: m.i.egenTastekode, flagg: m.i.egneModifikatorer))")).tag(Hurtigtastvalg.egendefinert)
        }
      }
      .labelsHidden()
      .fixedSize()
      Button(t("Velg egen …")) { m.fangTast() }.kapselknapp()
    }
  }
}

struct Generellfane: View {
  @ObservedObject var m: Appmodell

  private var sprakhjelp: String {
    if !Talesprak.erNorsk(m.i.sprak), m.valgtModell?.info.norsk == true {
      return t("Den valgte modellen er trent på norsk. Velg Whisper Large v3 Turbo under Modell for andre språk.")
    }
    return t("Språket du snakker når du dikterer.")
  }

  /// Den flerspråklige modellen som lytter ved siden av den norske.
  private var stotte: Modellstatus? { m.modeller.first { $0.id == Sprakflett.stottemodell } }

  private func engelskhjelp(_ s: Modellstatus) -> String {
    if s.installert {
      return t("Sier du «landing page» eller «checkout» midt i en norsk setning, skrives det på engelsk. En flerspråklig modell hører på det samme opptaket. De norske ordene dine endres aldri.")
    }
    return t("Skriver engelske ord riktig midt i norske setninger. Krever \(s.info.navn), \(Tekst.storrelse(s.info.megabyte)). Lastes ned én gang og kjører uten nett.")
  }

  var body: some View {
    Flate {
      Rad(tittel: t("Hurtigtast"), hjelp: t("Hold den inne mens du snakker. Slipp, og teksten limes inn.")) {
        Hurtigtastvelger(m: m)
      }
      if m.i.hurtigtast == .fn {
        Skille()
        Rad(
          tittel: t("Sperr emojivelgeren"),
          hjelp: t("Fonem setter «Trykk 🌐-tasten for å» til «Ikke gjør noe» i macOS, så fn bare styrer dikteringen. Slår du av her, settes valget tilbake. Snarveier som fn + pil virker som før.")
        ) {
          Bryter(navn: t("Sperr emojivelgeren"), paa: m.felt(\.sperrEmoji))
        }
      }
      Skille()
      Rad(tittel: t("Språk"), hjelp: sprakhjelp) {
        Picker(t("Språk"), selection: m.felt(\.sprak)) {
          Text(Talesprak.navn(Talesprak.auto)).tag(Talesprak.auto)
          Divider()
          ForEach(Talesprak.forst, id: \.self) { k in Text(Talesprak.navn(k)).tag(k) }
          Divider()
          ForEach(Talesprak.ovrige, id: \.self) { k in Text(Talesprak.navn(k)).tag(k) }
        }
        .labelsHidden()
        .fixedSize()
      }
      if Talesprak.erNorsk(m.i.sprak), m.valgtModell?.info.norsk == true, let s = stotte {
        Skille()
        Rad(tittel: t("Engelske ord i norsk tale"), hjelp: engelskhjelp(s)) {
          if s.installert {
            Bryter(navn: t("Engelske ord i norsk tale"), paa: m.felt(\.engelskeOrd))
          } else if m.nedlasting == s.id {
            Text(t("\(Int((m.nedlastingAndel * 100).rounded())) %"))
              .font(.system(size: 12.5))
              .monospacedDigit()
              .foregroundStyle(.white.opacity(0.7))
            Button(t("Avbryt")) { m.avbrytNedlasting() }.kapselknapp()
          } else {
            Button { m.lastNed(s.id) } label: { Label(t("Last ned"), systemImage: "arrow.down.circle") }
              .kapselknapp()
              .disabled(m.nedlasting != nil)
          }
        }
      }
    }

    Etikett(t("Slik dikterer du"))
    Flate {
      Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 13) {
        GridRow {
          Tastvisning(m.hurtigtast)
          Tasthjelp(t("Hold og snakk. Slipp for å lime inn."))
        }
        GridRow {
          HStack(spacing: 4) { Tastvisning(m.hurtigtast); Tastvisning(m.hurtigtast) }
          Tasthjelp(t("Dobbelttrykk for å diktere uten å holde. Trykk én gang til for å avslutte."))
        }
        GridRow {
          HStack(spacing: 4) { Tastvisning(m.hurtigtast); Tast(t("mellomrom")) }
          Tasthjelp(t("Lås opptaket mens du holder, så kan du slippe."))
        }
        GridRow {
          Tast("esc")
          Tasthjelp(t("Avbryt. Du kan angre i noen sekunder."))
        }
        GridRow {
          HStack(spacing: 3) { Tast("⌃"); Tast("⌘"); Tast("V") }
          Tasthjelp(t("Lim inn den siste dikteringen én gang til."))
        }
        GridRow {
          HStack(spacing: 3) { Tast("⌃"); Tast("⌘"); Tast("C") }
          Tasthjelp(t("Kopier den siste dikteringen."))
        }
        if m.i.notatblokk {
          GridRow {
            HStack(spacing: 3) { Tast("⌥"); Tast("S") }
            Tasthjelp(t("Åpne eller lukk notatblokka."))
          }
        }
        if m.i.finpuss {
          GridRow {
            HStack(spacing: 3) { Tast("⌥"); Tast("1") }
            Tasthjelp(t("Finpuss teksten som er markert."))
          }
        }
      }
      .padding(Maal.inn)
    }

    Etikett(t("Appen"))
    Flate {
      Rad(tittel: t("Språk i appen"), hjelp: t("Språket i menyer og knapper. Et nytt valg gjelder når Fonem starter på nytt.")) {
        if m.onsketAppsprak != Sprak.kode {
          Button(t("Start på nytt")) { m.startPaaNytt() }.kapselknapp()
        }
        Picker(t("Språk i appen"), selection: m.felt(\.appsprak)) {
          Text(t("Som Macen")).tag("system")
          Text("Norsk").tag("nb")
          Text("English").tag("en")
        }
        .labelsHidden()
        .fixedSize()
      }
      Skille()
      Rad(tittel: t("Åpne Fonem ved innlogging"), hjelp: t("Appen starter i bakgrunnen, klar i menylinja.")) {
        Bryter(navn: t("Åpne Fonem ved innlogging"), paa: m.felt(\.startVedInnlogging))
      }
      Skille()
      Rad(tittel: t("Vis pillen hele tiden"), hjelp: t("Den lille pillen på skjermen. Av: den vises bare mens du dikterer.")) {
        Bryter(navn: t("Vis pillen hele tiden"), paa: m.felt(\.visPilleAlltid))
      }
      Skille()
      Rad(tittel: t("Plassering av pillen"), hjelp: t("Nederst over Dock, øverst under menylinja, eller midt på venstre eller høyre kant.")) {
        Picker(t("Plassering av pillen"), selection: m.felt(\.pilleplass)) {
          ForEach(Pilleplass.allCases, id: \.self) { p in Text(p.navn).tag(p) }
        }
        .labelsHidden()
        .fixedSize()
      }
      Skille()
      Rad(tittel: t("Notatblokk"), hjelp: t("⌥ S henter fram et lite flytende notat, uansett hvilken app du står i. Skriv i det eller dikter rett inn.")) {
        Bryter(navn: t("Notatblokk"), paa: m.felt(\.notatblokk))
      }
      Skille()
      Rad(tittel: t("Bakgrunn"), hjelp: t("Bildet bak glasset i dette vinduet.")) {
        ForEach(Bakgrunn.kjente, id: \.self) { navn in
          Bakgrunnsvalg(navn: navn, valgt: m.i.bakgrunn == navn) { m.sett { $0.bakgrunn = navn } }
        }
      }
    }
  }
}

struct Tasthjelp: View {
  let tekst: String
  init(_ tekst: String) { self.tekst = tekst }

  var body: some View {
    Text(tekst)
      .font(.system(size: 13))
      .foregroundStyle(.white.opacity(0.84))
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct Bakgrunnsvalg: View {
  let navn: String
  let valgt: Bool
  let velg: () -> Void

  private static let visningsnavn = ["dis": t("Dis"), "natt": t("Natt"), "skifer": t("Skifer"), "grafitt": t("Grafitt"), "indigo": t("Indigo")]

  var body: some View {
    let tittel = Self.visningsnavn[navn] ?? navn
    Button(action: velg) {
      Group {
        if let b = Bakgrunn.bilde(navn, liten: true) {
          Image(nsImage: b).resizable().scaledToFill()
        } else {
          Color.gray
        }
      }
      .frame(width: 30, height: 30)
      .clipShape(Circle())
      .overlay(Circle().strokeBorder(.white.opacity(valgt ? 0.95 : 0.22), lineWidth: valgt ? 2 : 0.8))
      .padding(3)
      .overlay(Circle().strokeBorder(Farger.aksent.opacity(valgt ? 1 : 0), lineWidth: 1.5))
      .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .help(tittel)
    .accessibilityLabel(t("Bakgrunn: \(tittel)"))
    .accessibilityAddTraits(valgt ? [.isSelected] : [])
  }
}

// MARK: - Lyd

struct Mikrofonvelger: View {
  @ObservedObject var m: Appmodell

  private var valg: Binding<String> {
    Binding(
      get: { m.mikrofoner.contains { $0.uid == m.i.mikrofon } ? m.i.mikrofon : "" },
      set: { ny in m.sett { $0.mikrofon = ny } })
  }

  var body: some View {
    Picker(t("Mikrofon"), selection: valg) {
      Text(t("Systemets valg") + (m.standardMikrofon.isEmpty ? "" : " (\(m.standardMikrofon))")).tag("")
      ForEach(m.mikrofoner, id: \.uid) { e in
        Text(e.navn + (e.innebygd ? t(" · innebygd") : e.blatann ? " · Bluetooth" : "")).tag(e.uid)
      }
    }
    .labelsHidden()
    .frame(maxWidth: 300)
  }
}

/// Viser nivået fra mikrofonen mens den testes.
struct Mikrofontest: View {
  @ObservedObject var m: Appmodell
  @ObservedObject var maler: Lydmaler

  init(m: Appmodell) {
    self.m = m
    self.maler = m.maler
  }

  var body: some View {
    let nivaa = min(1, maler.nivaa)
    HStack(spacing: 14) {
      Button { m.vekslMikrofontest() } label: {
        Label(maler.paa ? t("Stopp testen") : t("Test mikrofonen"), systemImage: maler.paa ? "stop.fill" : "mic.fill")
      }
      .kapselknapp()
      GeometryReader { g in
        ZStack(alignment: .leading) {
          Capsule().fill(.white.opacity(0.1))
          Capsule()
            .fill(Farger.god)
            .frame(width: max(0, g.size.width * nivaa))
            .animation(.linear(duration: 0.06), value: nivaa)
        }
      }
      .frame(height: 6)
      .accessibilityElement()
      .accessibilityLabel(t("Lydnivå"))
      .accessibilityValue(t("\(Int(nivaa * 100)) prosent"))
      Text(maler.paa ? (maler.nivaa > 0.08 ? t("Hører deg") : t("Si noe …")) : "")
        .font(.system(size: 12))
        .foregroundStyle(.white.opacity(0.66))
        .frame(width: 70, alignment: .trailing)
    }
    .padding(.horizontal, Maal.inn)
    .padding(.vertical, 14)
  }
}

struct Lydfane: View {
  @ObservedObject var m: Appmodell

  var body: some View {
    let blatann = m.mikrofoner.first { $0.uid == m.i.mikrofon }?.blatann ?? false
    Flate {
      Rad(
        tittel: t("Mikrofon"),
        hjelp: blatann
          ? t("Bluetooth-mikrofoner gir dårligere lyd og bruker et sekund på å våkne. Den innebygde gir best treff.")
          : t("Den innebygde mikrofonen gir som regel best treff.")
      ) {
        Mikrofonvelger(m: m)
      }
      Skille()
      Mikrofontest(m: m)
    }

    Etikett(t("Lyder"))
    Flate {
      Rad(tittel: t("Lydeffekter"), hjelp: t("Et lite pling når opptaket starter og stopper.")) {
        Bryter(navn: t("Lydeffekter"), paa: m.felt(\.lyder))
      }
      if m.i.lyder {
        Skille()
        Rad(tittel: t("Lydstyrke")) {
          Slider(value: m.lydstyrke, in: 0.05...1)
            .frame(width: 190)
            .accessibilityLabel(t("Lydstyrke"))
          Ikonknapp(symbol: "speaker.wave.2.fill", hjelp: t("Prøv lyden")) { m.provLyd() }
        }
      }
      Skille()
      Rad(tittel: t("Demp lyden fra Macen mens du dikterer"), hjelp: t("Musikk og video blir stille mens opptaket går, og kommer tilbake etterpå.")) {
        Bryter(navn: t("Demp lyden fra Macen mens du dikterer"), paa: m.felt(\.dempMedier))
      }
    }
  }
}

// MARK: - Tekst

struct Tekstfane: View {
  @ObservedObject var m: Appmodell

  private var ryddehjelp: String {
    switch m.i.rydding {
    case .av: return t("Teksten limes inn akkurat slik modellen hørte den.")
    case .lett: return t("Fjerner fyllord og nøling, og retter mellomrom og tegnsetting.")
    case .smart:
      return t("Som Lett, og i tillegg retter språkmodellen i macOS opp når du ombestemmer deg («klokka to, nei tre»), og setter opp lister og avsnitt. Alt skjer på Macen.")
    }
  }

  var body: some View {
    let av = m.i.rydding == .av
    if m.i.rydding == .smart, !m.sprakmodellKlar {
      Varsel(tittel: t("Språkmodellen er ikke klar"), tekst: t("\(Tekst.storForbokstav(m.sprakmodellStatus)). Fonem rydder med Lett til den er på plass."))
    }
    Flate {
      Rad(tittel: t("Rydding"), hjelp: ryddehjelp) {
        Picker(t("Rydding"), selection: m.felt(\.rydding)) {
          Text(t("Av")).tag(Ryddenivaa.av)
          Text(t("Lett")).tag(Ryddenivaa.lett)
          Text(t("Smart")).tag(Ryddenivaa.smart)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
      }
      Skille()
      Rad(tittel: t("Fjern fyllord"), hjelp: t("«Eh», «øh», «hm» og annen nøling tas bort.")) {
        Bryter(
          navn: t("Fjern fyllord"),
          paa: Binding(get: { m.i.fjernFyllord && !av }, set: { ny in m.sett { $0.fjernFyllord = ny } }), avslatt: av)
      }
      Skille()
      Rad(tittel: t("Talekommandoer"), hjelp: t("Si «ny linje» eller «nytt avsnitt», så settes linjeskiftet inn i teksten.")) {
        Bryter(
          navn: t("Talekommandoer"),
          paa: Binding(get: { m.i.talekommandoer && !av }, set: { ny in m.sett { $0.talekommandoer = ny } }), avslatt: av)
      }
      Skille()
      Rad(tittel: t("Del i avsnitt"), hjelp: t("Lange dikteringer deles i avsnitt, og hilsenen i en e-post får egen linje. Ordene dine endres aldri.")) {
        Bryter(
          navn: t("Del i avsnitt"),
          paa: Binding(get: { m.i.avsnitt && !av }, set: { ny in m.sett { $0.avsnitt = ny } }), avslatt: av)
      }
      Skille()
      Rad(tittel: t("Mellomrom etter teksten"), hjelp: t("Så kan du diktere videre uten å trykke mellomrom først.")) {
        Bryter(navn: t("Mellomrom etter teksten"), paa: m.felt(\.mellomromEtter))
      }
      Skille()
      Rad(tittel: t("Lær ord av rettelsene mine"), hjelp: t("Retter du et ord rett etter en diktering, spør Fonem om det skal inn i ordboka. Ingenting legges til uten at du sier ja.")) {
        Bryter(navn: t("Lær ord av rettelsene mine"), paa: m.felt(\.laerOrd))
      }
    }

    Etikett(t("På prøve"))
    Flate {
      Rad(
        tittel: t("Kommandomodus"),
        hjelp: t("Marker en tekst, hold \(m.hurtigtast) sammen med ⌃ og si hva som skal gjøres: «gjør den kortere», «oversett til engelsk». Krever språkmodellen i macOS.")
      ) {
        Bryter(navn: t("Kommandomodus"), paa: m.felt(\.kommandomodus))
      }
      Skille()
      Rad(tittel: t("«Trykk enter»"), hjelp: t("Avslutt med å si «trykk enter», så sendes meldingen med en gang teksten er limt inn.")) {
        Bryter(navn: t("Si trykk enter for å sende"), paa: m.felt(\.trykkEnter))
      }
      Skille()
      Rad(
        tittel: t("Finpuss"),
        hjelp: t("Marker en tekst og trykk ⌥ 1. Skrivefeil, tegnsetting og store bokstaver rettes. Ordene dine blir stående: forslag som skriver om, forkastes. Krever språkmodellen i macOS.")
      ) {
        Bryter(navn: t("Finpuss"), paa: m.felt(\.finpuss))
      }
    }
  }
}

// MARK: - Modell

struct Modellrad: View {
  @ObservedObject var m: Appmodell
  let s: Modellstatus

  var body: some View {
    let laster = m.nedlasting == s.id
    let opptatt = m.nedlasting != nil && !laster
    HStack(alignment: .center, spacing: 16) {
      VStack(alignment: .leading, spacing: 5) {
        HStack(spacing: 7) {
          Text(s.info.navn)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
          if s.valgt, s.installert { Lapp(t("I bruk"), tone: Farger.aksent) }
          if s.info.id == Talesprak.anbefaltModell(m.i.sprak) { Lapp(t("Anbefalt")) }
          Lapp(s.info.norsk ? t("Norsk") : t("Flere språk"))
        }
        Text("\(s.info.beskrivelse) \(Tekst.storrelse(s.info.megabyte)).")
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.64))
          .fixedSize(horizontal: false, vertical: true)
        if laster {
          HStack(spacing: 10) {
            ProgressView(value: m.nedlastingAndel)
              .progressViewStyle(.linear)
              .accessibilityLabel(t("Laster ned \(s.info.navn)"))
            Text(t("\(Int((m.nedlastingAndel * 100).rounded())) % av \(Tekst.storrelse(s.info.megabyte))"))
              .font(.system(size: 11.5))
              .monospacedDigit()
              .foregroundStyle(.white.opacity(0.7))
              .fixedSize()
          }
          .padding(.top, 5)
        }
      }
      Spacer(minLength: 8)
      HStack(spacing: 8) {
        if laster {
          Button(t("Avbryt")) { m.avbrytNedlasting() }.kapselknapp()
        } else if !s.installert {
          Button { m.lastNed(s.id) } label: { Label(t("Last ned"), systemImage: "arrow.down.circle") }
            .kapselknapp(framhevet: s.valgt)
            .disabled(opptatt)
        } else if !s.valgt {
          if s.id == Sprakflett.stottemodell, Sprakflett.stotte(for: m.i) != nil { Lapp(t("Lytter med")) }
          Button(t("Bruk")) { m.sett { $0.modell = s.id } }.kapselknapp()
          Ikonknapp(symbol: "trash", hjelp: t("Slett \(s.info.navn) fra Macen")) { m.slettModell(s.id) }
        }
      }
      .fixedSize()
    }
    .padding(.horizontal, Maal.inn)
    .padding(.vertical, 14)
  }
}

struct Modellfane: View {
  @ObservedObject var m: Appmodell

  private var frigjor: Binding<Int> {
    Binding(
      get: { [5, 20, 60, 0].contains(m.i.frigjorModellEtterMin) ? m.i.frigjorModellEtterMin : 20 },
      set: { ny in m.sett { $0.frigjorModellEtterMin = ny } })
  }

  var body: some View {
    if let feil = m.nedlastingsfeil {
      Varsel(tittel: t("Nedlastingen stoppet"), tekst: feil)
    }
    Flate {
      ForEach(Array(m.modeller.enumerated()), id: \.element.id) { n, s in
        if n > 0 { Skille() }
        Modellrad(m: m, s: s)
      }
    }
    Hjelpetekst(t("Modellene lastes ned én gang fra Hugging Face og kjører deretter helt uten nett. NB-Whisper er laget av Nasjonalbiblioteket."))
      .padding(.top, 10)

    Etikett(t("Minne"))
    Flate {
      Rad(
        tittel: t("Slipp modellen når Fonem ikke brukes"),
        hjelp: t("Modellene opptar én til to gigabyte minne. Første diktering etter en pause tar da et par sekunder ekstra.")
      ) {
        Picker(t("Slipp modellen etter"), selection: frigjor) {
          Text(t("Etter 5 minutter")).tag(5)
          Text(t("Etter 20 minutter")).tag(20)
          Text(t("Etter en time")).tag(60)
          Text(t("Aldri")).tag(0)
        }
        .labelsHidden()
        .fixedSize()
      }
    }
  }
}

// MARK: - Personvern

struct Avsnitt: View {
  let tekst: LocalizedStringKey
  init(_ tekst: String) { self.tekst = LocalizedStringKey(tekst) }

  var body: some View {
    Text(tekst)
      .font(.system(size: 13.5))
      .lineSpacing(3.5)
      .foregroundStyle(.white.opacity(0.86))
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct Personvernfane: View {
  @ObservedObject var m: Appmodell

  var body: some View {
    Flate {
      Avsnitt(t("**Alt skjer på denne Macen.** Lyden gjøres om til tekst av en modell som kjører lokalt, og teksten ryddes av språkmodellen som følger med macOS. Ingenting sendes til noen tjeneste, og Fonem har ingen konto, ingen sporing og ingen kostnad."))
        .padding(Maal.inn)
    }

    Etikett(t("Det som lagres"))
    Flate {
      Rad(tittel: t("Lagre historikk"), hjelp: t("Tekstene du dikterer, vises under Hjem.")) {
        Bryter(navn: t("Lagre historikk"), paa: m.felt(\.lagreHistorikk))
      }
      Skille()
      Rad(tittel: t("Behold opptakene i 14 dager"), hjelp: t("Da kan du spille av en diktering og transkribere den på nytt. Eldre opptak slettes av seg selv.")) {
        Bryter(
          navn: t("Behold opptakene i 14 dager"),
          paa: Binding(get: { m.i.lagreLyd && m.i.lagreHistorikk }, set: { ny in m.sett { $0.lagreLyd = ny } }), avslatt: !m.i.lagreHistorikk)
      }
      Skille()
      Rad(
        tittel: t("Historikken"),
        hjelp: m.antallRader == 0 ? t("Tom.") : t("\(Tekst.tall(m.antallRader)) \(m.antallRader == 1 ? t("diktering") : t("dikteringer")) ligger lagret.")
      ) {
        Button { m.visMappe() } label: { Label(t("Vis mappen"), systemImage: "folder") }.kapselknapp()
        Button(t("Slett alt …"), role: .destructive) { m.sporSlettAlt = true }
          .kapselknapp(farlig: true)
          .disabled(m.antallRader == 0)
      }
    }
  }
}

// MARK: - Om

struct Omfane: View {
  @ObservedObject var m: Appmodell

  var body: some View {
    Flate {
      VStack(alignment: .leading, spacing: 10) {
        Text("Fonem \(m.versjon)")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(.white)
        Avsnitt(t("Diktering som skjer på Macen din. Hold en tast, snakk, slipp, og teksten står der markøren er."))
        Avsnitt(t("Fonem er bygd på **NB-Whisper** fra Nasjonalbiblioteket, **Whisper** fra OpenAI og **whisper.cpp** for talegjenkjenning, **Silero VAD** for å finne tale i lyden, og språkmodellen i **macOS** for rydding. Glasset i vinduet og i pillen er **Liquid Glass**, tegnet av macOS selv."))
      }
      .padding(Maal.inn)
    }

    Etikett(t("Tillatelser"))
    Flate {
      Rad(tittel: t("Mikrofon"), hjelp: t("For å ta opp det du sier.")) {
        Tilgangslapp(ok: m.mikrofon == "gitt")
        Button(t("Åpne")) { Tillatelser.apne(.mikrofon) }.kapselknapp()
      }
      Skille()
      Rad(tittel: t("Tilgjengelighet"), hjelp: t("For å høre hurtigtasten og lime inn teksten der du skriver.")) {
        Tilgangslapp(ok: m.tilgjengelighet)
        if m.tilgjengelighet {
          Button(t("Åpne")) { Tillatelser.apne(.tilgjengelighet) }.kapselknapp()
        } else {
          Button(t("Rett opp")) { m.rettOppTilgjengelighet() }
            .kapselknapp()
            .help(t("Står bryteren på uten at det virker? Da husker macOS en eldre utgave av Fonem. Trykk Rett opp, og slå den på igjen."))
          Button(t("Slå på")) { m.beOmTilgjengelighet() }.kapselknapp(framhevet: true)
        }
      }
      Skille()
      Rad(tittel: t("Språkmodellen i macOS"), hjelp: t("Brukes til Smart rydding og kommandomodus.")) {
        if m.sprakmodellKlar {
          Lapp(t("Klar"), tone: Farger.god)
        } else {
          Lapp(Tekst.storForbokstav(m.sprakmodellStatus))
        }
      }
    }

    Etikett(t("Hjelp"))
    Flate {
      Rad(tittel: t("Vis innføringen på nytt"), hjelp: t("Går gjennom tillatelser, modell og hurtigtast én gang til.")) {
        Button(t("Start")) { m.visInnforing() }.kapselknapp()
      }
    }
  }
}

struct Tilgangslapp: View {
  let ok: Bool

  var body: some View {
    if ok {
      Lapp(t("I orden"), tone: Farger.god)
    } else {
      Lapp(t("Mangler"), tone: Farger.varsel)
    }
  }
}
