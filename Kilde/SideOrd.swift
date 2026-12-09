import SwiftUI

// ============================================================
//  Ordbok, snarveier og stil: det som former teksten.
// ============================================================

/// En rad i en liste med «endre» og «fjern» til høyre.
struct Listerad<Innhold: View>: View {
  let endre: () -> Void
  let fjern: () -> Void
  @ViewBuilder var innhold: Innhold
  @StateObject private var sveving = Sveving()

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      innhold
      Spacer(minLength: 8)
      HStack(spacing: 5) {
        Ikonknapp(symbol: "pencil", hjelp: t("Endre"), handling: endre)
        Ikonknapp(symbol: "trash", hjelp: t("Fjern"), handling: fjern)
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
    .contentShape(Rectangle())
    .onHover { sveving.over = $0 }
  }
}

/// Søkefelt i verktøylinja, bare når lista er lang nok til at det trengs.
struct Sokbar: ViewModifier {
  let aktiv: Bool
  let tekst: Binding<String>
  let ledetekst: String

  func body(content: Content) -> some View {
    if aktiv {
      content.searchable(text: tekst, placement: .toolbar, prompt: ledetekst)
    } else {
      content
    }
  }
}

/// Feltene i et skjema: navn over, felt under.
struct Skjemafelt<Felt: View>: View {
  let navn: String
  var hjelp: String = ""
  @ViewBuilder var felt: Felt

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(navn)
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(.secondary)
      felt
      if !hjelp.isEmpty {
        Text(hjelp)
          .font(.system(size: 11.5))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

// MARK: - Ordbok

struct Ordbokside: View {
  @ObservedObject var m: Appmodell
  @ObservedObject var skjema: Ordskjema

  init(m: Appmodell) {
    self.m = m
    self.skjema = m.ordskjema
  }

  var body: some View {
    let treff = m.ordtreff
    Side {
      Sidehode(tittel: t("Ordbok"), tekst: t("Navn, merker og faguttrykk Fonem skal kjenne igjen og stave riktig. Ordene brukes både når modellen lytter og når teksten ryddes."))

      if m.ordbok.isEmpty {
        Tom(
          symbol: "character.book.closed", tittel: t("Ordboka er tom"),
          tekst: t("Legg inn ord modellen ikke kan fra før: firmanavn, etternavn, produkter. Hører Fonem «klavio», kan du lære den at det skal stå «Klaviyo».")
        ) {
          HStack(spacing: 10) {
            Button(t("Legg til det første ordet")) { m.apneOrd() }
              .kapselknapp(framhevet: true)
              .controlSize(.large)
            Button(t("Importer fra CSV …")) { m.importerOrd() }
              .kapselknapp()
              .controlSize(.large)
          }
        }
      } else if treff.isEmpty {
        Tom(symbol: "magnifyingglass", tittel: t("Ingen treff"), tekst: t("Ingen ord i ordboka passer med «\(m.sok.trimmingCharacters(in: .whitespaces))»."))
      } else {
        Flate {
          ForEach(Array(treff.enumerated()), id: \.element.id) { n, o in
            if n > 0 { Skille() }
            Listerad(endre: { m.apneOrd(o) }, fjern: { m.slettOrd(o) }) {
              VStack(alignment: .leading, spacing: 3) {
                Text(o.ord)
                  .font(.system(size: 14, weight: .medium))
                  .foregroundStyle(.white)
                Text(o.erstatter.isEmpty ? t("Hjelper modellen med stavingen") : t("Retter: \(o.erstatter)"))
                  .font(.system(size: 12))
                  .foregroundStyle(.white.opacity(0.62))
                  .lineLimit(2)
              }
            }
          }
        }
      }
    }
    .navigationTitle(t("Ordbok"))
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          Button(t("Importer fra CSV …")) { m.importerOrd() }
          Button(t("Eksporter til CSV …")) { m.eksporterOrd() }
            .disabled(m.ordbok.isEmpty)
        } label: {
          Label(t("Importer og eksporter"), systemImage: "ellipsis")
        }
        .menuIndicator(.hidden)
        .help(t("Importer og eksporter"))
      }
      ToolbarItem(placement: .primaryAction) {
        Button { m.apneOrd() } label: { Label(t("Nytt ord"), systemImage: "plus") }
          .help(t("Nytt ord"))
      }
    }
    .modifier(Sokbar(aktiv: m.ordbok.count > 8, tekst: $m.sok, ledetekst: t("Søk i ordboka")))
    .sheet(isPresented: $skjema.apent) { Ordskjemavisning(m: m, s: skjema) }
  }
}

struct Ordskjemavisning: View {
  @ObservedObject var m: Appmodell
  @ObservedObject var s: Ordskjema
  @FocusState private var fokus: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(s.id.isEmpty ? t("Nytt ord") : t("Endre ord"))
        .font(.system(size: 19, weight: .semibold))
      Skjemafelt(navn: t("Ord")) {
        TextField(t("For eksempel Klaviyo"), text: $s.ord)
          .textFieldStyle(.roundedBorder)
          .controlSize(.large)
          .focused($fokus)
          .onSubmit { m.lagreOrd() }
      }
      Skjemafelt(navn: t("Feilhøringer"), hjelp: t("Valgfritt. Skriv det Fonem pleier å høre i stedet, skilt med komma. Da rettes det hver gang.")) {
        TextField(t("For eksempel klavio, klavijo"), text: $s.erstatter)
          .textFieldStyle(.roundedBorder)
          .controlSize(.large)
          .onSubmit { m.lagreOrd() }
      }
      if !s.feil.isEmpty {
        Text(s.feil)
          .font(.system(size: 12.5))
          .foregroundStyle(Farger.varsel)
      }
      HStack(spacing: 10) {
        Spacer()
        Button(t("Avbryt")) { s.apent = false }
          .keyboardShortcut(.cancelAction)
          .kapselknapp()
          .controlSize(.large)
        Button(t("Lagre")) { m.lagreOrd() }
          .keyboardShortcut(.defaultAction)
          .kapselknapp(framhevet: true)
          .controlSize(.large)
      }
      .padding(.top, 2)
    }
    .padding(24)
    .frame(width: 430)
    .onAppear { fokus = true }
    .onChange(of: s.ord) { if s.ord.count > 60 { s.ord = String(s.ord.prefix(60)) } }
  }
}

// MARK: - Snarveier

struct Snarveiside: View {
  @ObservedObject var m: Appmodell
  @ObservedObject var skjema: Snarveiskjema

  init(m: Appmodell) {
    self.m = m
    self.skjema = m.snarveiskjema
  }

  var body: some View {
    Side {
      Sidehode(tittel: t("Snarveier"), tekst: t("Si en kort frase, og Fonem skriver hele teksten: adressen din, en lenke, en fast hilsen."))

      if m.snarveier.isEmpty {
        Tom(
          symbol: "bolt", tittel: t("Ingen snarveier ennå"),
          tekst: t("Lag en for det du skriver ofte. Sier du «min adresse», kan Fonem skrive hele adressen med postnummer og sted.")
        ) {
          Button(t("Lag den første snarveien")) { m.apneSnarvei() }
            .kapselknapp(framhevet: true)
            .controlSize(.large)
        }
      } else {
        Flate {
          ForEach(Array(m.snarveier.enumerated()), id: \.element.id) { n, v in
            if n > 0 { Skille() }
            Listerad(endre: { m.apneSnarvei(v) }, fjern: { m.slettSnarvei(v) }) {
              Text(t("«\(v.utloser)»"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .layoutPriority(1)
              Image(systemName: "arrow.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))
              Text(v.tekst.replacingOccurrences(of: #"\s*\n\s*"#, with: " ⏎ ", options: .regularExpression))
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.74))
                .lineLimit(1)
                .truncationMode(.tail)
            }
          }
        }
      }
    }
    .navigationTitle(t("Snarveier"))
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button { m.apneSnarvei() } label: { Label(t("Ny snarvei"), systemImage: "plus") }
          .help(t("Ny snarvei"))
      }
    }
    .sheet(isPresented: $skjema.apent) { Snarveiskjemavisning(m: m, s: skjema) }
  }
}

struct Snarveiskjemavisning: View {
  @ObservedObject var m: Appmodell
  @ObservedObject var s: Snarveiskjema
  @FocusState private var fokus: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(s.id.isEmpty ? t("Ny snarvei") : t("Endre snarvei"))
        .font(.system(size: 19, weight: .semibold))
      Skjemafelt(navn: t("Når du sier")) {
        TextField(t("For eksempel min adresse"), text: $s.utloser)
          .textFieldStyle(.roundedBorder)
          .controlSize(.large)
          .focused($fokus)
      }
      Skjemafelt(navn: t("skriver Fonem")) {
        TextEditor(text: $s.tekst)
          .font(.system(size: 13))
          .scrollContentBackground(.hidden)
          .padding(.horizontal, 5)
          .padding(.vertical, 7)
          .frame(height: 118)
          .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.07)))
          .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.6))
          .overlay(alignment: .topLeading) {
            if s.tekst.isEmpty {
              Text(t("For eksempel Storgata 1, 0155 Oslo"))
                .font(.system(size: 13))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .allowsHitTesting(false)
            }
          }
      }
      if !s.feil.isEmpty {
        Text(s.feil)
          .font(.system(size: 12.5))
          .foregroundStyle(Farger.varsel)
      }
      HStack(spacing: 10) {
        Spacer()
        Button(t("Avbryt")) { s.apent = false }
          .keyboardShortcut(.cancelAction)
          .kapselknapp()
          .controlSize(.large)
        Button(t("Lagre")) { m.lagreSnarvei() }
          .keyboardShortcut(.defaultAction)
          .kapselknapp(framhevet: true)
          .controlSize(.large)
      }
      .padding(.top, 2)
    }
    .padding(24)
    .frame(width: 460)
    .onAppear { fokus = true }
    .onChange(of: s.utloser) { if s.utloser.count > 60 { s.utloser = String(s.utloser.prefix(60)) } }
    .onChange(of: s.tekst) { if s.tekst.count > 4000 { s.tekst = String(s.tekst.prefix(4000)) } }
  }
}

// MARK: - Stil

struct Stilkategori: Identifiable {
  let id: String
  let navn: String
  let felt: WritableKeyPath<Innstillinger, Stil>
  let apper: String
  let eksempel: String
  let brev: Bool

  static let alle = [
    Stilkategori(
      id: "personlig", navn: t("Personlig"), felt: \.stilPersonlig,
      apper: t("Meldinger, WhatsApp, Messenger, Telegram, Signal, Discord, Snapchat og Instagram"),
      eksempel: t("Hei! Er du ledig til lunsj i morgen? Jeg kan klokka tolv."), brev: false),
    Stilkategori(
      id: "jobb", navn: t("Jobb"), felt: \.stilJobb, apper: t("Slack, Teams og LinkedIn"),
      eksempel: t("Jeg har sett over kalkylen. Frakten ser riktig ut, men vi bør dobbeltsjekke tollen."), brev: false),
    Stilkategori(
      id: "epost", navn: t("E-post"), felt: \.stilEpost, apper: t("Mail, Outlook, Gmail, Spark, Superhuman og andre e-postprogrammer"),
      eksempel: t("Takk for rask levering. Vi tar gjerne en ny prøve i mørk navy før vi bestiller."), brev: true),
    Stilkategori(
      id: "annet", navn: t("Alt annet"), felt: \.stilAnnet, apper: t("Notater, dokumenter, nettsider og alle andre apper"),
      eksempel: t("Husk å ringe regnskapsføreren om innførselsmoms. Lagerfila sendes til Andreas på fredag."), brev: true),
  ]
}

struct Stilside: View {
  @ObservedObject var m: Appmodell

  private static let stiler: [(Stil, String, String)] = [
    (.formell, t("Formell"), t("Stor forbokstav og full tegnsetting")),
    (.uformell, t("Uformell"), t("Uten punktum til slutt")),
    (.veldigUformell, t("Veldig uformell"), t("Små bokstaver, uten punktum til slutt")),
  ]

  var body: some View {
    let k = Stilkategori.alle.first { $0.id == m.stilkategori } ?? Stilkategori.alle[0]
    let valgt = m.i[keyPath: k.felt]
    Side {
      Sidehode(
        tittel: t("Stil"),
        tekst: t("Du skriver ikke likt til en venn og til en kunde. Velg tonen for hver type app, så tilpasser Fonem teksten etter hvor markøren står."))

      Hjelpetekst(t("Gjelder \(k.apper)."))
        .padding(.bottom, 12)

      GlassEffectContainer(spacing: Maal.luft) {
        HStack(alignment: .top, spacing: Maal.luft) {
          ForEach(Self.stiler, id: \.0) { stil, navn, hva in
            Stilkort(
              navn: navn, hva: hva, eksempel: Rydding.brukStil(k.eksempel, stil, ordbok: m.ordbok), brev: k.brev, valgt: stil == valgt
            ) {
              m.sett { $0[keyPath: k.felt] = stil }
            }
          }
        }
        .fixedSize(horizontal: false, vertical: true)
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(t("Stil for \(k.navn)"))

      Hjelpetekst(t("I KI-apper og kodeverktøy som Claude, ChatGPT, Cursor og Terminal skriver Fonem alltid med full tegnsetting, så modellen i den andre enden forstår deg best mulig."))
        .padding(.top, 18)
    }
    .navigationTitle(t("Stil"))
    .toolbar {
      ToolbarItem(placement: .principal) {
        Picker(t("Type app"), selection: $m.stilkategori) {
          ForEach(Stilkategori.alle) { Text($0.navn).tag($0.id) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
      }
    }
  }
}

/// Ett stilvalg, med et eksempel på hvordan teksten blir.
struct Stilkort: View {
  let navn: String
  let hva: String
  let eksempel: String
  let brev: Bool
  let valgt: Bool
  let velg: () -> Void

  var body: some View {
    Button(action: velg) {
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          Text(navn)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
          Spacer()
          Image(systemName: valgt ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(valgt ? Farger.aksent : .white.opacity(0.3))
        }
        Text(hva)
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.66))
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, 4)
        Text(eksempel)
          .font(.system(size: 13.5))
          .lineSpacing(3)
          .foregroundStyle(.white.opacity(0.94))
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, 13)
          .padding(.vertical, 11)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            ConcentricRectangle(corners: .concentric(minimum: 10), isUniform: true)
              .fill(brev ? Color.white.opacity(0.08) : Farger.aksent.opacity(valgt ? 0.34 : 0.2))
          )
          .padding(.top, 16)
        Spacer(minLength: 0)
      }
      .padding(Maal.inn)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .contentShape(RoundedRectangle(cornerRadius: Maal.flate, style: .continuous))
      .glassflate(tone: valgt ? Farger.aksent.opacity(0.2) : nil, trykkbar: true)
      .overlay(
        RoundedRectangle(cornerRadius: Maal.flate, style: .continuous)
          .strokeBorder(Farger.aksent.opacity(valgt ? 0.85 : 0), lineWidth: 1.5)
      )
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(valgt ? [.isSelected] : [])
    .accessibilityLabel("\(navn). \(hva)")
  }
}
