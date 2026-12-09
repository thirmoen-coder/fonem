import Charts
import SwiftUI

// ============================================================
//  Innsikt: hvor mye som dikteres, når og hvor.
//
//  Én fargetone for mengde (sterkere = mer), tynne søyler fra
//  grunnlinja, tall og navn i tekstfargene. Pekeren leser av
//  hver søyle.
// ============================================================

struct Soylepunkt: Identifiable, Equatable {
  let id: String
  let navn: String
  let kort: String
  let ord: Int
  let antall: Int
}

struct Kartrute: Identifiable {
  let id: String
  let tittel: String
  let trinn: Int       // 0 = ingen diktering, 1–4 = mengde
  let framtid: Bool
}

enum Innsiktstall {
  static let kategorinavn = ["personlig": t("Personlig"), "jobb": t("Jobb"), "epost": t("E-post"), "ki": t("KI og kode"), "annet": t("Alt annet")]

  /// Mandagen i uka d ligger i.
  static func mandag(_ d: Date) -> Date {
    let k = Calendar.current
    let dag = k.startOfDay(for: d)
    let ukedag = (k.component(.weekday, from: dag) + 5) % 7   // mandag = 0
    return k.date(byAdding: .day, value: -ukedag, to: dag) ?? dag
  }

  static func ukenummer(_ d: Date) -> Int {
    Calendar(identifier: .iso8601).component(.weekOfYear, from: d)
  }

  /// Et rundt tall å la aksen gå til: 1, 2 eller 5 ganger en tierpotens.
  static func rundTopp(_ v: Int) -> Int {
    if v <= 10 { return 10 }
    let p = pow(10, floor(log10(Double(v))))
    let n = Double(v) / p
    return Int((n <= 1 ? 1 : n <= 2 ? 2 : n <= 5 ? 5 : 10) * p)
  }

  static func punkter(_ dager: [String: Statistikk.Dag], spenn: String) -> [Soylepunkt] {
    let k = Calendar.current
    let idag = k.startOfDay(for: Date())
    var ut: [Soylepunkt] = []
    if spenn == "30d" {
      for n in stride(from: 29, through: 0, by: -1) {
        guard let d = k.date(byAdding: .day, value: -n, to: idag) else { continue }
        let nokkel = Statistikk.nokkel(d)
        let v = dager[nokkel]
        ut.append(
          Soylepunkt(
            id: nokkel, navn: Tekst.storForbokstav(Tekst.dagLang.string(from: d)),
            kort: Tekst.dagKort.string(from: d).replacingOccurrences(of: ".", with: ""), ord: v?.ord ?? 0, antall: v?.antall ?? 0))
      }
    } else {
      let forste = mandag(idag)
      for u in stride(from: 11, through: 0, by: -1) {
        guard let start = k.date(byAdding: .day, value: -u * 7, to: forste) else { continue }
        var ord = 0
        var antall = 0
        for dag in 0..<7 {
          guard let d = k.date(byAdding: .day, value: dag, to: start), let v = dager[Statistikk.nokkel(d)] else { continue }
          ord += v.ord
          antall += v.antall
        }
        let uke = ukenummer(start)
        ut.append(Soylepunkt(id: Statistikk.nokkel(start), navn: t("Uke \(uke), fra \(Tekst.dagKort.string(from: start))"), kort: t("uke \(uke)"), ord: ord, antall: antall))
      }
    }
    return ut
  }

  /// Varmekart: 26 uker, én kolonne per uke, mandag øverst.
  static func kart(_ dager: [String: Statistikk.Dag]) -> (uker: [[Kartrute]], fra: String) {
    let k = Calendar.current
    let na = Date()
    let start = k.date(byAdding: .day, value: -25 * 7, to: mandag(na)) ?? na
    var verdier: [(Date, Int)] = []
    var maks = 1
    for n in 0..<(26 * 7) {
      guard let d = k.date(byAdding: .day, value: n, to: start) else { continue }
      let ord = dager[Statistikk.nokkel(d)]?.ord ?? 0
      maks = max(maks, ord)
      verdier.append((d, ord))
    }
    var uker: [[Kartrute]] = []
    for (n, v) in verdier.enumerated() {
      let (d, ord) = v
      let dag = Tekst.storForbokstav(Tekst.dagLang.string(from: d))
      let rute = Kartrute(
        id: Statistikk.nokkel(d), tittel: "\(dag): \(ord > 0 ? t("\(Tekst.tall(ord)) ord") : t("ingen diktering"))",
        trinn: ord > 0 ? min(4, Int((Double(ord) / Double(maks) * 4).rounded(.up))) : 0, framtid: d > na)
      if n % 7 == 0 { uker.append([rute]) } else { uker[uker.count - 1].append(rute) }
    }
    return (uker, Tekst.dagKort.string(from: start))
  }

  /// Fargen for et trinn: én tone, sterkere jo mer.
  static func farge(_ trinn: Int) -> Color {
    switch trinn {
    case 1: return Farger.aksent.opacity(0.32)
    case 2: return Farger.aksent.opacity(0.54)
    case 3: return Farger.aksent.opacity(0.78)
    case 4: return Farger.aksent
    default: return .white.opacity(0.08)
    }
  }
}

struct Innsiktside: View {
  @ObservedObject var m: Appmodell

  var body: some View {
    let n = m.tall
    Side {
      Sidehode(tittel: t("Innsikt"), tekst: t("Hvor mye du dikterer, når og hvor. Tallene regnes ut her på Macen."))

      if n.antall == 0 {
        Tom(symbol: "chart.bar", tittel: t("Ingen tall ennå"), tekst: t("Hold \(m.hurtigtast) og dikter noe, så begynner tellingen."))
      } else {
        GlassEffectContainer(spacing: Maal.luft) {
          HStack(spacing: Maal.luft) {
            Flis(navn: t("Ord diktert"), tall: Tekst.tall(n.ord), under: "\(Tekst.tall(n.antall)) \(n.antall == 1 ? t("diktering") : t("dikteringer"))")
            Flis(navn: t("Tid snakket"), tall: Tekst.varighet(n.sekunder), under: n.ordPerMin > 0 ? t("\(Tekst.tall(n.ordPerMin)) ord i minuttet") : "")
            Flis(navn: t("Tid spart"), tall: Tekst.varighet(n.spartSek), under: t("Mot tastatur, 40 ord/min"))
            Flis(navn: t("Aktive dager"), tall: Tekst.tall(n.aktiveDager), under: n.rekke > 0 ? t("\(Tekst.tall(n.rekke)) på rad nå") : t("Ingen rekke akkurat nå"))
          }
        }

        Soylefigur(m: m)
          .padding(.top, Maal.luft)

        Varmekart(dager: m.statistikk.dager)
          .padding(.top, Maal.luft)

        HStack(alignment: .top, spacing: Maal.luft) {
          let apper = m.statistikk.apper.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(6).map { (Tekst.appnavn($0.key), $0.value) }
          let kategorier = m.statistikk.kategorier.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map { (Innsiktstall.kategorinavn[$0.key] ?? Tekst.storForbokstav($0.key), $0.value) }
          Stolpeliste(tittel: t("Mest brukt i"), rader: Array(apper), tomt: t("Ingen apper ennå."))
          Stolpeliste(tittel: t("Type tekst"), rader: kategorier, tomt: t("Ingen tall ennå."))
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, Maal.luft)
      }
    }
    .navigationTitle(t("Innsikt"))
  }
}

/// Ord per dag eller uke.
struct Soylefigur: View {
  @ObservedObject var m: Appmodell

  var body: some View {
    let punkter = Innsiktstall.punkter(m.statistikk.dager, spenn: m.spenn)
    let topp = Innsiktstall.rundTopp(punkter.map(\.ord).max() ?? 0)
    let hver = m.spenn == "30d" ? 5 : 1
    // Merkene telles fra høyre, så den siste søylen (i dag, denne uka) alltid har navn.
    let merket = punkter.enumerated().filter { (punkter.count - 1 - $0.offset) % hver == 0 }.map(\.element.id)
    let korte = Dictionary(uniqueKeysWithValues: punkter.map { ($0.id, $0.kort) })
    let valgt = punkter.first { $0.id == m.valgtSoyle }
    let sum = punkter.reduce(0) { $0 + $1.ord }

    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(m.spenn == "30d" ? t("Ord per dag") : t("Ord per uke"))
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(.white)
        Spacer()
        Picker(t("Tidsrom"), selection: $m.spenn) {
          Text(t("30 dager")).tag("30d")
          Text(t("12 uker")).tag("12u")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
      }

      Chart(punkter) { p in
        BarMark(x: .value(t("Tid"), p.id), y: .value(t("Antall ord"), p.ord), width: .ratio(0.62))
          .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4, style: .continuous))
          .foregroundStyle(valgt == nil || valgt?.id == p.id ? Farger.aksent : Farger.aksent.opacity(0.42))
      }
      .chartYScale(domain: 0...topp)
      .chartXAxis {
        AxisMarks(values: merket) { v in
          AxisValueLabel {
            if let id = v.as(String.self), let kort = korte[id] {
              Text(kort)
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.58))
                .fixedSize()
            }
          }
        }
      }
      .chartYAxis {
        AxisMarks(position: .trailing, values: [0, topp / 2, topp]) { v in
          AxisGridLine().foregroundStyle(.white.opacity(0.1))
          AxisValueLabel {
            if let tall = v.as(Int.self) {
              Text(Tekst.tall(tall))
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.58))
            }
          }
        }
      }
      .chartXSelection(value: $m.valgtSoyle)
      .frame(height: 190)
      .padding(.top, 16)
      .accessibilityLabel(t("Ord per periode, \(Tekst.tall(sum)) ord i alt"))

      Group {
        if let v = valgt {
          let rest = t(" · \(Tekst.tall(v.ord)) ord") + (v.antall > 0 ? " · \(Tekst.tall(v.antall)) \(v.antall == 1 ? t("diktering") : t("dikteringer"))" : "")
          Text("\(Text(v.navn).fontWeight(.semibold).foregroundStyle(.white))\(rest)")
        } else {
          Text(t("Hold pekeren over en søyle for å lese av."))
        }
      }
      .font(.system(size: 12))
      .foregroundStyle(.white.opacity(0.66))
      .frame(height: 18)
      .padding(.top, 10)
    }
    .padding(Maal.inn)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassflate()
    .onChange(of: m.spenn) { m.valgtSoyle = nil }
  }
}

/// Dag for dag de siste 26 ukene.
struct Varmekart: View {
  let dager: [String: Statistikk.Dag]

  var body: some View {
    let kart = Innsiktstall.kart(dager)
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(t("Dag for dag"))
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(.white)
        Spacer()
        Text(t("Siste 26 uker"))
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.62))
      }

      HStack(spacing: 4) {
        ForEach(Array(kart.uker.enumerated()), id: \.offset) { _, uke in
          VStack(spacing: 4) {
            ForEach(uke) { r in
              RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .fill(Innsiktstall.farge(r.trinn))
                .aspectRatio(1, contentMode: .fit)
                .opacity(r.framtid ? 0 : 1)
                .help(r.framtid ? "" : r.tittel)
            }
          }
        }
      }
      .frame(maxWidth: 640)
      .padding(.top, 16)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(t("Ord per dag de siste 26 ukene"))

      HStack(spacing: 5) {
        Text(t("Fra \(kart.fra)"))
        Spacer()
        Text(t("Mindre"))
        ForEach(0..<5, id: \.self) { trinn in
          RoundedRectangle(cornerRadius: 3.5, style: .continuous)
            .fill(Innsiktstall.farge(trinn))
            .frame(width: 11, height: 11)
        }
        Text(t("Mer"))
      }
      .font(.system(size: 11.5))
      .foregroundStyle(.white.opacity(0.6))
      .frame(maxWidth: 640)
      .padding(.top, 12)
    }
    .padding(Maal.inn)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassflate()
  }
}

/// En kort rangering med vannrette stolper.
struct Stolpeliste: View {
  let tittel: String
  let rader: [(String, Int)]
  let tomt: String

  var body: some View {
    let maks = max(1, rader.map(\.1).max() ?? 1)
    VStack(alignment: .leading, spacing: 0) {
      Text(tittel)
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.bottom, 14)
      if rader.isEmpty {
        Text(tomt)
          .font(.system(size: 12.5))
          .foregroundStyle(.white.opacity(0.62))
      }
      VStack(spacing: 12) {
        ForEach(Array(rader.enumerated()), id: \.offset) { _, rad in
          VStack(spacing: 6) {
            HStack {
              Text(rad.0)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .lineLimit(1)
              Spacer()
              Text(t("\(Tekst.tall(rad.1)) ord"))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.62))
            }
            GeometryReader { g in
              ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.09))
                Capsule()
                  .fill(Farger.aksent)
                  .frame(width: max(6, g.size.width * CGFloat(rad.1) / CGFloat(maks)))
              }
            }
            .frame(height: 6)
          }
        }
      }
      Spacer(minLength: 0)
    }
    .padding(Maal.inn)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .glassflate()
  }
}
