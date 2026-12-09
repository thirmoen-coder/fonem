import AppKit
import SwiftUI

// ============================================================
//  Deler som går igjen på flere sider.
//
//  Formene er Apples: kapsel på knapper og merkelapper, sirkel
//  på ikonknapper, avrundede rektangler med jevn (kontinuerlig)
//  kurve på flater, og konsentriske hjørner på det som ligger
//  inni en flate (radius = flatens radius minus avstanden inn).
// ============================================================

enum Maal {
  static let flate: CGFloat = 22       // hjørneradius på flater
  static let luft: CGFloat = 12        // mellom flater
  static let inn: CGFloat = 18         // luft inni en flate
  static let side: CGFloat = 32        // luft rundt innholdet på en side
}

// MARK: - Bakgrunnen

/// Bildet bak innholdet. Glasset over bøyer og froster det.
struct Bakgrunn: View {
  let navn: String
  private static var lager: [String: NSImage] = [:]
  static let kjente = ["dis", "natt", "skifer", "grafitt", "indigo"]

  static func bilde(_ navn: String, liten: Bool = false) -> NSImage? {
    let n = kjente.contains(navn) ? navn : "dis"
    let fil = "bak-\(n)\(liten ? "-liten" : "").jpg"
    if let b = lager[fil] { return b }
    guard let b = NSImage(contentsOf: Stier.ressurser.appendingPathComponent(fil)) else { return nil }
    lager[fil] = b
    return b
  }

  var body: some View {
    if let b = Self.bilde(navn) {
      Image(nsImage: b)
        .resizable()
        .scaledToFill()
        .backgroundExtensionEffect()
        .ignoresSafeArea()
    } else {
      LinearGradient(colors: [Color(red: 0.17, green: 0.21, blue: 0.3), Color(red: 0.05, green: 0.06, blue: 0.09)], startPoint: .top, endPoint: .bottom)
        .ignoresSafeArea()
    }
  }
}

// MARK: - Flater av glass

/// En flate av klart glass med et hint av frost, slik at teksten på den alltid kan leses.
struct Glassflate: ViewModifier {
  var radius: CGFloat = Maal.flate
  var tone: Color? = nil
  var trykkbar = false

  func body(content: Content) -> some View {
    let form = RoundedRectangle(cornerRadius: radius, style: .continuous)
    content
      .containerShape(form)
      .glassEffect(glass, in: form)
  }

  private var glass: Glass {
    var g = Glass.clear.tint(tone ?? Color.black.opacity(0.22))
    if trykkbar { g = g.interactive() }
    return g
  }
}

extension View {
  /// Legger innholdet på en flate av glass.
  func glassflate(radius: CGFloat = Maal.flate, tone: Color? = nil, trykkbar: Bool = false) -> some View {
    modifier(Glassflate(radius: radius, tone: tone, trykkbar: trykkbar))
  }
}

/// En flate med rader under hverandre, skilt av tynne linjer.
struct Flate<Innhold: View>: View {
  @ViewBuilder var innhold: Innhold

  var body: some View {
    VStack(alignment: .leading, spacing: 0) { innhold }
      .frame(maxWidth: .infinity, alignment: .leading)
      .glassflate()
  }
}

struct Skille: View {
  var body: some View {
    Rectangle()
      .fill(.white.opacity(0.09))
      .frame(height: 1)
      .padding(.horizontal, Maal.inn)
  }
}

// MARK: - Siden

/// Rammen rundt en side: innholdet ruller under verktøylinja.
struct Side<Innhold: View>: View {
  var bredde: CGFloat = 800
  @ViewBuilder var innhold: Innhold

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 0) { innhold }
        .frame(maxWidth: bredde, alignment: .leading)
        .padding(.horizontal, Maal.side)
        .padding(.top, 14)
        .padding(.bottom, 44)
        .frame(maxWidth: .infinity)
    }
    .scrollEdgeEffectStyle(.soft, for: .top)
  }
}

struct Sidehode<Under: View>: View {
  let tittel: String
  @ViewBuilder var under: Under

  var body: some View {
    VStack(alignment: .leading, spacing: 7) {
      Text(tittel)
        .font(.system(size: 30, weight: .bold))
        .foregroundStyle(.white)
      under
        .font(.system(size: 14))
        .foregroundStyle(.white.opacity(0.74))
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.bottom, 22)
  }
}

extension Sidehode where Under == Text {
  init(tittel: String, tekst: String) {
    self.tittel = tittel
    self.under = Text(tekst)
  }
}

/// Liten overskrift over en flate.
struct Etikett: View {
  let tekst: String
  init(_ tekst: String) { self.tekst = tekst }

  var body: some View {
    Text(tekst)
      .font(.system(size: 12, weight: .semibold))
      .foregroundStyle(.white.opacity(0.62))
      .padding(.leading, 6)
      .padding(.top, 24)
      .padding(.bottom, 9)
  }
}

struct Hjelpetekst: View {
  let tekst: String
  init(_ tekst: String) { self.tekst = tekst }

  var body: some View {
    Text(tekst)
      .font(.system(size: 12))
      .foregroundStyle(.white.opacity(0.62))
      .fixedSize(horizontal: false, vertical: true)
      .padding(.horizontal, 6)
  }
}

// MARK: - Rader

/// En rad i en flate: navn og forklaring til venstre, kontrollen til høyre.
struct Rad<Kontroll: View>: View {
  let tittel: String
  var hjelp: String = ""
  @ViewBuilder var kontroll: Kontroll

  var body: some View {
    HStack(alignment: .center, spacing: 16) {
      VStack(alignment: .leading, spacing: 3) {
        Text(tittel)
          .font(.system(size: 13.5, weight: .medium))
          .foregroundStyle(.white)
        if !hjelp.isEmpty {
          Text(hjelp)
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.62))
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      Spacer(minLength: 12)
      HStack(spacing: 8) { kontroll }
        .fixedSize()
    }
    .padding(.horizontal, Maal.inn)
    .padding(.vertical, 13)
    .frame(minHeight: 52)
  }
}

// MARK: - Taster

/// En tast, tegnet som på tastaturet.
struct Tast: View {
  let tekst: String
  var stor = false
  init(_ tekst: String, stor: Bool = false) {
    self.tekst = tekst
    self.stor = stor
  }

  var body: some View {
    Text(tekst)
      .font(.system(size: stor ? 17 : 11.5, weight: .medium, design: .rounded))
      .foregroundStyle(.white.opacity(0.95))
      .padding(.horizontal, stor ? 13 : 6)
      .frame(minWidth: stor ? 44 : 22, minHeight: stor ? 40 : 20)
      .background(RoundedRectangle(cornerRadius: stor ? 11 : 6, style: .continuous).fill(.white.opacity(0.13)))
      .overlay(RoundedRectangle(cornerRadius: stor ? 11 : 6, style: .continuous).strokeBorder(.white.opacity(0.2), lineWidth: 0.6))
  }
}

/// Hurtigtasten slik appen viser den («fn», «⌃ ⌥»), én tast per del.
struct Tastvisning: View {
  let visning: String
  var stor = false
  init(_ visning: String, stor: Bool = false) {
    self.visning = visning
    self.stor = stor
  }

  private var taster: [String] { Self.del(visning) }

  /// «⌃ ⌥ F5» → tre taster, «høyre ⌥» og «museknapp 5» → én.
  nonisolated static func del(_ visning: String) -> [String] {
    let deler = visning.split(separator: " ").map(String.init)
    var ut: [String] = []
    var n = 0
    while n < deler.count {
      // Et navn på flere ord er én tast: «høyre ⌥», «museknapp 5», «ikke valgt». Tegnene (⌃ ⌥ ⇧ ⌘) står hver for seg.
      var tast = deler[n]
      while n + 1 < deler.count, deler[n].count >= 2, deler[n].first?.isLetter == true {
        n += 1
        tast += " " + deler[n]
      }
      ut.append(tast)
      n += 1
    }
    return ut
  }

  var body: some View {
    HStack(spacing: stor ? 6 : 3) {
      ForEach(Array(taster.enumerated()), id: \.offset) { _, t in Tast(t, stor: stor) }
    }
  }
}

// MARK: - Fliser, varsler og tomme sider

/// Et nøkkeltall.
struct Flis: View {
  let navn: String
  let tall: String
  var enhet: String = ""
  var under: String = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(navn)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.white.opacity(0.7))
      HStack(alignment: .firstTextBaseline, spacing: 5) {
        Text(tall)
          .font(.system(size: 32, weight: .semibold))
          .monospacedDigit()
          .foregroundStyle(.white)
          .contentTransition(.numericText())
          .lineLimit(1)
          .minimumScaleFactor(0.6)
        if !enhet.isEmpty {
          Text(enhet)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.7))
        }
      }
      .frame(height: 38, alignment: .bottomLeading)
      .padding(.top, 9)
      Text(under.isEmpty ? " " : under)
        .font(.system(size: 12))
        .foregroundStyle(.white.opacity(0.62))
        .lineLimit(1)
        .padding(.top, 5)
    }
    .padding(Maal.inn)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassflate()
  }
}

/// Noe som må ordnes før appen virker som den skal.
struct Varsel<Knapper: View>: View {
  let tittel: String
  let tekst: String
  @ViewBuilder var knapper: Knapper

  var body: some View {
    HStack(alignment: .center, spacing: 13) {
      Image(systemName: "exclamationmark.triangle.fill")
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(Farger.varsel)
        .frame(width: 22)
      VStack(alignment: .leading, spacing: 2) {
        Text(tittel)
          .font(.system(size: 13.5, weight: .semibold))
          .foregroundStyle(.white)
        Text(tekst)
          .font(.system(size: 12.5))
          .foregroundStyle(.white.opacity(0.72))
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 10)
      HStack(spacing: 8) { knapper }
        .fixedSize()
    }
    .padding(.horizontal, Maal.inn)
    .padding(.vertical, 13)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassflate(tone: Farger.varsel.opacity(0.16))
    .padding(.bottom, Maal.luft)
  }
}

extension Varsel where Knapper == EmptyView {
  init(tittel: String, tekst: String) {
    self.tittel = tittel
    self.tekst = tekst
    self.knapper = EmptyView()
  }
}

/// Vises der det ennå ikke er noe innhold.
struct Tom<Handling: View>: View {
  let symbol: String
  let tittel: String
  let tekst: String
  @ViewBuilder var handling: Handling

  var body: some View {
    VStack(spacing: 0) {
      Image(systemName: symbol)
        .font(.system(size: 26, weight: .regular))
        .foregroundStyle(.white.opacity(0.55))
        .padding(.bottom, 12)
      Text(tittel)
        .font(.system(size: 16, weight: .semibold))
        .foregroundStyle(.white)
      Text(tekst)
        .font(.system(size: 13))
        .foregroundStyle(.white.opacity(0.7))
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 440)
        .padding(.top, 5)
      handling
        .padding(.top, 16)
    }
    .padding(.horizontal, 28)
    .padding(.vertical, 38)
    .frame(maxWidth: .infinity)
    .glassflate()
  }
}

extension Tom where Handling == EmptyView {
  init(symbol: String, tittel: String, tekst: String) {
    self.symbol = symbol
    self.tittel = tittel
    self.tekst = tekst
    self.handling = EmptyView()
  }
}

/// En liten merkelapp («Anbefalt», «I bruk»).
struct Lapp: View {
  let tekst: String
  var tone: Color? = nil
  init(_ tekst: String, tone: Color? = nil) {
    self.tekst = tekst
    self.tone = tone
  }

  var body: some View {
    Text(tekst)
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(tone ?? .white.opacity(0.8))
      .padding(.horizontal, 8)
      .frame(height: 20)
      .background(Capsule().fill((tone ?? .white).opacity(tone == nil ? 0.12 : 0.18)))
  }
}

// MARK: - Knapper

/// En liten rund knapp med bare et symbol, til bruk inni en flate.
struct Ikonknapp: View {
  let symbol: String
  let hjelp: String
  var aktiv = false
  var arbeider = false
  let handling: () -> Void
  @StateObject private var sveving = Sveving()

  var body: some View {
    Button(action: handling) {
      ZStack {
        if arbeider {
          ProgressView().controlSize(.small)
        } else {
          Image(systemName: symbol)
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(aktiv ? Farger.aksent : .white.opacity(sveving.over ? 1 : 0.86))
        }
      }
      .frame(width: 28, height: 28)
      .background(Circle().fill(.white.opacity(sveving.over ? 0.2 : 0.1)))
      .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .onHover { sveving.over = $0 }
    .help(hjelp)
    .accessibilityLabel(hjelp)
    .disabled(arbeider)
  }
}

extension View {
  /// Knapp inni en flate: systemets egen kapsel.
  /// Bare hovedhandlingen bærer appens farge. Resten er nøytrale, og det som sletter er rødt.
  func kapselknapp(framhevet: Bool = false, farlig: Bool = false) -> some View {
    Group {
      if framhevet {
        self.buttonStyle(.borderedProminent)
      } else {
        self.buttonStyle(.bordered).tint(farlig ? Farger.opptak : Color.white)
      }
    }
    .buttonBorderShape(.capsule)
    .controlSize(.regular)
  }
}

// MARK: - Beskjeder

/// Korte beskjeder nederst i vinduet («Kopiert»). Svever over innholdet, altså glass.
struct Beskjedvisning: View {
  let beskjed: Beskjed

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: beskjed.feil ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(beskjed.feil ? Farger.varsel : Farger.god)
      Text(beskjed.tekst)
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(.white)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(.horizontal, 16)
    .frame(minHeight: 38)
    .glassEffect(.regular, in: Capsule())
    .frame(maxWidth: 520)
    .padding(.bottom, 22)
    .accessibilityElement(children: .combine)
  }
}
