import SwiftUI

// ============================================================
//  Skallet: sidefelt til venstre, siden til høyre.
//
//  NavigationSplitView gir systemets eget sidefelt og verktøy-
//  linje. På macOS 26 er begge Liquid Glass som svever over
//  innholdet, og bakgrunnen fortsetter inn under dem.
// ============================================================

struct Sidevalg: Identifiable {
  let id: String
  let navn: String
  let symbol: String

  static let alle = [
    Sidevalg(id: "hjem", navn: t("Hjem"), symbol: "house"),
    Sidevalg(id: "moter", navn: t("Møter"), symbol: "person.2.wave.2"),
    Sidevalg(id: "innsikt", navn: t("Innsikt"), symbol: "chart.bar"),
    Sidevalg(id: "ordbok", navn: t("Ordbok"), symbol: "character.book.closed"),
    Sidevalg(id: "snarveier", navn: t("Snarveier"), symbol: "bolt"),
    Sidevalg(id: "stil", navn: t("Stil"), symbol: "pencil.line"),
  ]
  static let innstillinger = Sidevalg(id: "innstillinger", navn: t("Innstillinger"), symbol: "gearshape")
}

struct Rot: View {
  @ObservedObject var m: Appmodell

  var body: some View {
    Group {
      if m.i.innforingFerdig && !m.tvingInnforing {
        Skall(m: m)
      } else {
        Innforing(m: m)
      }
    }
    .overlay(alignment: .bottom) {
      if let b = m.beskjed {
        Beskjedvisning(beskjed: b)
          .id(b.id)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .tint(Farger.aksent)
    .preferredColorScheme(.dark)
  }
}

struct Skall: View {
  @ObservedObject var m: Appmodell

  var body: some View {
    NavigationSplitView {
      ScrollView {
        VStack(spacing: 0) {
          ForEach(Sidevalg.alle) { s in
            Sidefeltrad(valg: s, valgt: m.side == s.id) { m.gaTil(s.id) }
          }
          Sidefeltrad(valg: Sidevalg.innstillinger, valgt: m.side == Sidevalg.innstillinger.id) { m.gaTil(Sidevalg.innstillinger.id) }
            .padding(.top, 14)
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
      }
      .navigationSplitViewColumnWidth(min: 190, ideal: 212, max: 260)
      .safeAreaInset(edge: .bottom, spacing: 0) { Statuslinje(m: m) }
    } detail: {
      Group {
        switch m.side ?? "hjem" {
        case "moter": Moteside(m: m)
        case "innsikt": Innsiktside(m: m)
        case "ordbok": Ordbokside(m: m)
        case "snarveier": Snarveiside(m: m)
        case "stil": Stilside(m: m)
        case "innstillinger": Innstillingsside(m: m)
        default: Hjemside(m: m)
        }
      }
      .background { Bakgrunn(navn: m.i.bakgrunn) }
    }
    // ⌘1–⌘5 bytter side, som i Finder og Mail.
    .background {
      ForEach(Array(Sidevalg.alle.enumerated()), id: \.offset) { n, s in
        Button("") { m.gaTil(s.id) }
          .keyboardShortcut(KeyEquivalent(Character("\(n + 1)")), modifiers: .command)
          .opacity(0)
          .accessibilityHidden(true)
      }
    }
  }
}

/// En rad i sidefeltet. Som i Finder og Notater: den valgte raden får en nøytral,
/// avrundet markering, og symbolet bærer appens farge. Markeringen blir aldri
/// systemblå, uansett hvor tastaturfokus står.
struct Sidefeltrad: View {
  let valg: Sidevalg
  let valgt: Bool
  let handling: () -> Void
  @StateObject private var sveving = Sveving()

  var body: some View {
    let form = RoundedRectangle(cornerRadius: 8, style: .continuous)
    Button(action: handling) {
      HStack(spacing: 8) {
        Image(systemName: valg.symbol)
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(Farger.aksent)
          .frame(width: 22)
        Text(valg.navn)
          .font(.system(size: 13, weight: valgt ? .medium : .regular))
          .foregroundStyle(.primary)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 7)
      .frame(height: 32)
      .background(form.fill(.white.opacity(valgt ? 0.15 : (sveving.over ? 0.07 : 0))))
      .contentShape(form)
    }
    .buttonStyle(.plain)
    .onHover { sveving.over = $0 }
    .animation(.easeOut(duration: 0.12), value: sveving.over)
    .accessibilityLabel(valg.navn)
    .accessibilityAddTraits(valgt ? [.isSelected] : [])
  }
}

/// Nederst i sidefeltet: er appen klar, lytter den, mangler noe?
struct Statuslinje: View {
  @ObservedObject var m: Appmodell

  var body: some View {
    let s = m.status
    HStack(spacing: 7) {
      Circle()
        .fill(s.tone)
        .frame(width: 7, height: 7)
        .shadow(color: s.tone.opacity(0.7), radius: 4)
      Text(s.tekst)
        .font(.system(size: 12))
        .foregroundStyle(.secondary)
        .lineLimit(1)
      if s.tast { Tastvisning(m.hurtigtast) }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 18)
    .padding(.vertical, 14)
    .accessibilityElement(children: .combine)
  }
}
