import Charts
import SwiftUI

// ============================================================
//  Insights: how much is dictated, when and where.
//
//  One hue for amount (stronger = more), thin bars from
//  the baseline, numbers and names in the text colours. The pointer reads
//  each bar.
// ============================================================

struct BarPoint: Identifiable, Equatable {
  let id: String
  let name: String
  let card: String
  let word: Int
  let total: Int
}

struct HeatmapCell: Identifiable {
  let id: String
  let heading: String
  let tier: Int       // 0 = no dictation, 1–4 = amount
  let isFuture: Bool
}

enum InsightMath {
  static let categoryNames = ["personlig": t("Personlig"), "jobb": t("Jobb"), "epost": t("E-post"), "ki": t("KI og kode"), "annet": t("Alt annet")]

  /// The Monday of the week d falls in.
  static func monday(_ d: Date) -> Date {
    let k = Calendar.current
    let day = k.startOfDay(for: d)
    let weekday = (k.component(.weekday, from: day) + 5) % 7   // Monday = 0
    return k.date(byAdding: .day, value: -weekday, to: day) ?? day
  }

  static func weekNumber(_ d: Date) -> Int {
    Calendar(identifier: .iso8601).component(.weekOfYear, from: d)
  }

  /// A round number for the axis to go up to: 1, 2 or 5 times a power of ten.
  static func niceCeiling(_ v: Int) -> Int {
    if v <= 10 { return 10 }
    let p = pow(10, floor(log10(Double(v))))
    let n = Double(v) / p
    return Int((n <= 1 ? 1 : n <= 2 ? 2 : n <= 5 ? 5 : 10) * p)
  }

  static func points(_ days: [String: Statistics.Day], timeRange: String) -> [BarPoint] {
    let k = Calendar.current
    let today = k.startOfDay(for: Date())
    var out: [BarPoint] = []
    if timeRange == "30d" {
      for n in stride(from: 29, through: 0, by: -1) {
        guard let d = k.date(byAdding: .day, value: -n, to: today) else { continue }
        let key = Statistics.key(d)
        let v = days[key]
        out.append(
          BarPoint(
            id: key, name: Formatting.capitalizeFirst(Formatting.dayLong.string(from: d)),
            card: Formatting.dayShort.string(from: d).replacingOccurrences(of: ".", with: ""), word: v?.word ?? 0, total: v?.total ?? 0))
      }
    } else {
      let initial = monday(today)
      for u in stride(from: 11, through: 0, by: -1) {
        guard let start = k.date(byAdding: .day, value: -u * 7, to: initial) else { continue }
        var word = 0
        var total = 0
        for day in 0..<7 {
          guard let d = k.date(byAdding: .day, value: day, to: start), let v = days[Statistics.key(d)] else { continue }
          word += v.word
          total += v.total
        }
        let week = weekNumber(start)
        out.append(BarPoint(id: Statistics.key(start), name: t("Uke \(week), fra \(Formatting.dayShort.string(from: start))"), card: t("uke \(week)"), word: word, total: total))
      }
    }
    return out
  }

  /// Heat map: 26 weeks, one column per week, Monday at the top.
  static func heatmap(_ days: [String: Statistics.Day]) -> (weeks: [[HeatmapCell]], from: String) {
    let k = Calendar.current
    let na = Date()
    let start = k.date(byAdding: .day, value: -25 * 7, to: monday(na)) ?? na
    var values: [(Date, Int)] = []
    var maximum = 1
    for n in 0..<(26 * 7) {
      guard let d = k.date(byAdding: .day, value: n, to: start) else { continue }
      let word = days[Statistics.key(d)]?.word ?? 0
      maximum = max(maximum, word)
      values.append((d, word))
    }
    var weeks: [[HeatmapCell]] = []
    for (n, v) in values.enumerated() {
      let (d, word) = v
      let day = Formatting.capitalizeFirst(Formatting.dayLong.string(from: d))
      let cell = HeatmapCell(
        id: Statistics.key(d), heading: "\(day): \(word > 0 ? t("\(Formatting.numbers(word)) ord") : t("ingen diktering"))",
        tier: word > 0 ? min(4, Int((Double(word) / Double(maximum) * 4).rounded(.up))) : 0, isFuture: d > na)
      if n % 7 == 0 { weeks.append([cell]) } else { weeks[weeks.count - 1].append(cell) }
    }
    return (weeks, Formatting.dayShort.string(from: start))
  }

  /// The colour for a level: one hue, stronger the more there is.
  static func color(_ tier: Int) -> Color {
    switch tier {
    case 1: return Palette.accent.opacity(0.32)
    case 2: return Palette.accent.opacity(0.54)
    case 3: return Palette.accent.opacity(0.78)
    case 4: return Palette.accent
    default: return .white.opacity(0.08)
    }
  }
}

struct InsightsPage: View {
  @ObservedObject var m: AppModel

  var body: some View {
    let n = m.numbers
    Side {
      PageHeader(heading: t("Innsikt"), text: t("Hvor mye du dikterer, når og hvor. Tallene regnes ut her på Macen."))

      if n.total == 0 {
        EmptyState(symbol: "chart.bar", heading: t("Ingen tall ennå"), text: t("Hold \(m.hotkey) og dikter noe, så begynner tellingen."))
      } else {
        GlassEffectContainer(spacing: Metrics.airGap) {
          HStack(spacing: Metrics.airGap) {
            Tile(name: t("Ord diktert"), numbers: Formatting.numbers(n.word), under: "\(Formatting.numbers(n.total)) \(n.total == 1 ? t("diktering") : t("dikteringer"))")
            Tile(name: t("Tid snakket"), numbers: Formatting.duration(n.seconds), under: n.wordsPerMinute > 0 ? t("\(Formatting.numbers(n.wordsPerMinute)) ord i minuttet") : "")
            Tile(name: t("Tid spart"), numbers: Formatting.duration(n.savedSeconds), under: t("Mot tastatur, 40 ord/min"))
            Tile(name: t("Aktive dager"), numbers: Formatting.numbers(n.activeDays), under: n.streak > 0 ? t("\(Formatting.numbers(n.streak)) på rad nå") : t("Ingen rekke akkurat nå"))
          }
        }

        BarChart(m: m)
          .padding(.top, Metrics.airGap)

        Heatmap(days: m.statistics.days)
          .padding(.top, Metrics.airGap)

        HStack(alignment: .top, spacing: Metrics.airGap) {
          let apps = m.statistics.apps.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(6).map { (Formatting.appName($0.key), $0.value) }
          let categories = m.statistics.categories.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }
            .map { (InsightMath.categoryNames[$0.key] ?? Formatting.capitalizeFirst($0.key), $0.value) }
          BarList(heading: t("Mest brukt i"), rows: Array(apps), emptyMessage: t("Ingen apper ennå."))
          BarList(heading: t("Type tekst"), rows: categories, emptyMessage: t("Ingen tall ennå."))
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, Metrics.airGap)
      }
    }
    .navigationTitle(t("Innsikt"))
  }
}

/// Words per day or week.
struct BarChart: View {
  @ObservedObject var m: AppModel

  var body: some View {
    let points = InsightMath.points(m.statistics.days, timeRange: m.timeRange)
    let peak = InsightMath.niceCeiling(points.map(\.word).max() ?? 0)
    let labelEvery = m.timeRange == "30d" ? 5 : 1
    // The labels are counted from the right, so the last bar (today, this week) always has a name.
    let marked = points.enumerated().filter { (points.count - 1 - $0.offset) % labelEvery == 0 }.map(\.element.id)
    let shortLabels = Dictionary(uniqueKeysWithValues: points.map { ($0.id, $0.card) })
    let selected = points.first { $0.id == m.selectedBar }
    let sum = points.reduce(0) { $0 + $1.word }

    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text(m.timeRange == "30d" ? t("Ord per dag") : t("Ord per uke"))
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(.white)
        Spacer()
        Picker(t("Tidsrom"), selection: $m.timeRange) {
          Text(t("30 dager")).tag("30d")
          Text(t("12 uker")).tag("12u")
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
      }

      Chart(points) { p in
        BarMark(x: .value(t("Tid"), p.id), y: .value(t("Antall ord"), p.word), width: .ratio(0.62))
          .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4, style: .continuous))
          .foregroundStyle(selected == nil || selected?.id == p.id ? Palette.accent : Palette.accent.opacity(0.42))
      }
      .chartYScale(domain: 0...peak)
      .chartXAxis {
        AxisMarks(values: marked) { v in
          AxisValueLabel {
            if let id = v.as(String.self), let card = shortLabels[id] {
              Text(card)
                .font(.system(size: 10.5))
                .foregroundStyle(.white.opacity(0.58))
                .fixedSize()
            }
          }
        }
      }
      .chartYAxis {
        AxisMarks(position: .trailing, values: [0, peak / 2, peak]) { v in
          AxisGridLine().foregroundStyle(.white.opacity(0.1))
          AxisValueLabel {
            if let numbers = v.as(Int.self) {
              Text(Formatting.numbers(numbers))
                .font(.system(size: 10.5))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.58))
            }
          }
        }
      }
      .chartXSelection(value: $m.selectedBar)
      .frame(height: 190)
      .padding(.top, 16)
      .accessibilityLabel(t("Ord per periode, \(Formatting.numbers(sum)) ord i alt"))

      Group {
        if let v = selected {
          let rest = t(" · \(Formatting.numbers(v.word)) ord") + (v.total > 0 ? " · \(Formatting.numbers(v.total)) \(v.total == 1 ? t("diktering") : t("dikteringer"))" : "")
          Text("\(Text(v.name).fontWeight(.semibold).foregroundStyle(.white))\(rest)")
        } else {
          Text(t("Hold pekeren over en søyle for å lese av."))
        }
      }
      .font(.system(size: 12))
      .foregroundStyle(.white.opacity(0.66))
      .frame(height: 18)
      .padding(.top, 10)
    }
    .padding(Metrics.input)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassSurface()
    .onChange(of: m.timeRange) { m.selectedBar = nil }
  }
}

/// Day by day for the last 26 weeks.
struct Heatmap: View {
  let days: [String: Statistics.Day]

  var body: some View {
    let heatmap = InsightMath.heatmap(days)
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
        ForEach(Array(heatmap.weeks.enumerated()), id: \.offset) { _, week in
          VStack(spacing: 4) {
            ForEach(week) { r in
              RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                .fill(InsightMath.color(r.tier))
                .aspectRatio(1, contentMode: .fit)
                .opacity(r.isFuture ? 0 : 1)
                .help(r.isFuture ? "" : r.heading)
            }
          }
        }
      }
      .frame(maxWidth: 640)
      .padding(.top, 16)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(t("Ord per dag de siste 26 ukene"))

      HStack(spacing: 5) {
        Text(t("Fra \(heatmap.from)"))
        Spacer()
        Text(t("Mindre"))
        ForEach(0..<5, id: \.self) { tier in
          RoundedRectangle(cornerRadius: 3.5, style: .continuous)
            .fill(InsightMath.color(tier))
            .frame(width: 11, height: 11)
        }
        Text(t("Mer"))
      }
      .font(.system(size: 11.5))
      .foregroundStyle(.white.opacity(0.6))
      .frame(maxWidth: 640)
      .padding(.top, 12)
    }
    .padding(Metrics.input)
    .frame(maxWidth: .infinity, alignment: .leading)
    .glassSurface()
  }
}

/// A short ranking with horizontal bars.
struct BarList: View {
  let heading: String
  let rows: [(String, Int)]
  let emptyMessage: String

  var body: some View {
    let maximum = max(1, rows.map(\.1).max() ?? 1)
    VStack(alignment: .leading, spacing: 0) {
      Text(heading)
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.white)
        .padding(.bottom, 14)
      if rows.isEmpty {
        Text(emptyMessage)
          .font(.system(size: 12.5))
          .foregroundStyle(.white.opacity(0.62))
      }
      VStack(spacing: 12) {
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
          VStack(spacing: 6) {
            HStack {
              Text(row.0)
                .font(.system(size: 13))
                .foregroundStyle(.white)
                .lineLimit(1)
              Spacer()
              Text(t("\(Formatting.numbers(row.1)) ord"))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.62))
            }
            GeometryReader { g in
              ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.09))
                Capsule()
                  .fill(Palette.accent)
                  .frame(width: max(6, g.size.width * CGFloat(row.1) / CGFloat(maximum)))
              }
            }
            .frame(height: 6)
          }
        }
      }
      Spacer(minLength: 0)
    }
    .padding(Metrics.input)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .glassSurface()
  }
}
