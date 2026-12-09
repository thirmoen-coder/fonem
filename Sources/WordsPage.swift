import SwiftUI

// ============================================================
//  Dictionary, shortcuts and style: what shapes the text.
// ============================================================

/// A row in a list with «endre» (edit) and «fjern» (remove) on the right.
struct ListRow<Content: View>: View {
  let modify: () -> Void
  let onRemove: () -> Void
  @ViewBuilder var content: Content
  @StateObject private var hoverState = HoverTracker()

  var body: some View {
    HStack(alignment: .center, spacing: 12) {
      content
      Spacer(minLength: 8)
      HStack(spacing: 5) {
        IconButton(symbol: "pencil", help: t("Endre"), handling: modify)
        IconButton(symbol: "trash", help: t("Fjern"), handling: onRemove)
      }
      .opacity(hoverState.over ? 1 : 0.55)
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 10)
    .background(
      ConcentricRectangle(corners: .concentric(minimum: 10), isUniform: true)
        .fill(.white.opacity(hoverState.over ? 0.06 : 0))
    )
    .padding(6)
    .contentShape(Rectangle())
    .onHover { hoverState.over = $0 }
  }
}

/// Search field in the toolbar, only when the list is long enough to need it.
struct SearchBar: ViewModifier {
  let active: Bool
  let text: Binding<String>
  let prompt: String

  func body(content: Content) -> some View {
    if active {
      content.searchable(text: text, placement: .toolbar, prompt: prompt)
    } else {
      content
    }
  }
}

/// The fields in a form: label above, field below.
struct FormField<Field: View>: View {
  let name: String
  var help: String = ""
  @ViewBuilder var field: Field

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(name)
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(.secondary)
      field
      if !help.isEmpty {
        Text(help)
          .font(.system(size: 11.5))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

// MARK: - Dictionary

struct DictionaryPage: View {
  @ObservedObject var m: AppModel
  @ObservedObject var schema: WordForm

  init(m: AppModel) {
    self.m = m
    self.schema = m.wordForm
  }

  var body: some View {
    let matches = m.wordMatches
    Side {
      PageHeader(heading: t("Ordbok"), text: t("Navn, merker og faguttrykk Fonem skal kjenne igjen og stave riktig. Ordene brukes både når modellen lytter og når teksten ryddes."))

      if m.dictionary.isEmpty {
        EmptyState(
          symbol: "character.book.closed", heading: t("Ordboka er tom"),
          text: t("Legg inn ord modellen ikke kan fra før: firmanavn, etternavn, produkter. Hører Fonem «klavio», kan du lære den at det skal stå «Klaviyo».")
        ) {
          HStack(spacing: 10) {
            Button(t("Legg til det første ordet")) { m.editWord() }
              .capsuleButton(prominent: true)
              .controlSize(.large)
            Button(t("Importer fra CSV …")) { m.importWords() }
              .capsuleButton()
              .controlSize(.large)
          }
        }
      } else if matches.isEmpty {
        EmptyState(symbol: "magnifyingglass", heading: t("Ingen treff"), text: t("Ingen ord i ordboka passer med «\(m.searchText.trimmingCharacters(in: .whitespaces))»."))
      } else {
        Surface {
          ForEach(Array(matches.enumerated()), id: \.element.id) { n, o in
            if n > 0 { Separator() }
            ListRow(modify: { m.editWord(o) }, onRemove: { m.deleteWord(o) }) {
              VStack(alignment: .leading, spacing: 3) {
                Text(o.word)
                  .font(.system(size: 14, weight: .medium))
                  .foregroundStyle(.white)
                Text(o.replaces.isEmpty ? t("Hjelper modellen med stavingen") : t("Retter: \(o.replaces)"))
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
          Button(t("Importer fra CSV …")) { m.importWords() }
          Button(t("Eksporter til CSV …")) { m.exportWords() }
            .disabled(m.dictionary.isEmpty)
        } label: {
          Label(t("Importer og eksporter"), systemImage: "ellipsis")
        }
        .menuIndicator(.hidden)
        .help(t("Importer og eksporter"))
      }
      ToolbarItem(placement: .primaryAction) {
        Button { m.editWord() } label: { Label(t("Nytt ord"), systemImage: "plus") }
          .help(t("Nytt ord"))
      }
    }
    .modifier(SearchBar(active: m.dictionary.count > 8, text: $m.searchText, prompt: t("Søk i ordboka")))
    .sheet(isPresented: $schema.isPresented) { WordFormView(m: m, s: schema) }
  }
}

struct WordFormView: View {
  @ObservedObject var m: AppModel
  @ObservedObject var s: WordForm
  @FocusState private var focus: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(s.id.isEmpty ? t("Nytt ord") : t("Endre ord"))
        .font(.system(size: 19, weight: .semibold))
      FormField(name: t("Ord")) {
        TextField(t("For eksempel Klaviyo"), text: $s.word)
          .textFieldStyle(.roundedBorder)
          .controlSize(.large)
          .focused($focus)
          .onSubmit { m.saveWord() }
      }
      FormField(name: t("Feilhøringer"), help: t("Valgfritt. Skriv det Fonem pleier å høre i stedet, skilt med komma. Da rettes det hver gang.")) {
        TextField(t("For eksempel klavio, klavijo"), text: $s.replaces)
          .textFieldStyle(.roundedBorder)
          .controlSize(.large)
          .onSubmit { m.saveWord() }
      }
      if !s.failure.isEmpty {
        Text(s.failure)
          .font(.system(size: 12.5))
          .foregroundStyle(Palette.warning)
      }
      HStack(spacing: 10) {
        Spacer()
        Button(t("Avbryt")) { s.isPresented = false }
          .keyboardShortcut(.cancelAction)
          .capsuleButton()
          .controlSize(.large)
        Button(t("Lagre")) { m.saveWord() }
          .keyboardShortcut(.defaultAction)
          .capsuleButton(prominent: true)
          .controlSize(.large)
      }
      .padding(.top, 2)
    }
    .padding(24)
    .frame(width: 430)
    .onAppear { focus = true }
    .onChange(of: s.word) { if s.word.count > 60 { s.word = String(s.word.prefix(60)) } }
  }
}

// MARK: - Shortcuts

struct SnippetsPage: View {
  @ObservedObject var m: AppModel
  @ObservedObject var schema: SnippetForm

  init(m: AppModel) {
    self.m = m
    self.schema = m.snippetForm
  }

  var body: some View {
    Side {
      PageHeader(heading: t("Snarveier"), text: t("Si en kort frase, og Fonem skriver hele teksten: adressen din, en lenke, en fast hilsen."))

      if m.snippets.isEmpty {
        EmptyState(
          symbol: "bolt", heading: t("Ingen snarveier ennå"),
          text: t("Lag en for det du skriver ofte. Sier du «min adresse», kan Fonem skrive hele adressen med postnummer og sted.")
        ) {
          Button(t("Lag den første snarveien")) { m.editSnippet() }
            .capsuleButton(prominent: true)
            .controlSize(.large)
        }
      } else {
        Surface {
          ForEach(Array(m.snippets.enumerated()), id: \.element.id) { n, v in
            if n > 0 { Separator() }
            ListRow(modify: { m.editSnippet(v) }, onRemove: { m.deleteSnippet(v) }) {
              Text(t("«\(v.trigger)»"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
                .layoutPriority(1)
              Image(systemName: "arrow.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))
              Text(v.text.replacingOccurrences(of: #"\s*\n\s*"#, with: " ⏎ ", options: .regularExpression))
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
        Button { m.editSnippet() } label: { Label(t("Ny snarvei"), systemImage: "plus") }
          .help(t("Ny snarvei"))
      }
    }
    .sheet(isPresented: $schema.isPresented) { SnippetFormView(m: m, s: schema) }
  }
}

struct SnippetFormView: View {
  @ObservedObject var m: AppModel
  @ObservedObject var s: SnippetForm
  @FocusState private var focus: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text(s.id.isEmpty ? t("Ny snarvei") : t("Endre snarvei"))
        .font(.system(size: 19, weight: .semibold))
      FormField(name: t("Når du sier")) {
        TextField(t("For eksempel min adresse"), text: $s.trigger)
          .textFieldStyle(.roundedBorder)
          .controlSize(.large)
          .focused($focus)
      }
      FormField(name: t("skriver Fonem")) {
        TextEditor(text: $s.text)
          .font(.system(size: 13))
          .scrollContentBackground(.hidden)
          .padding(.horizontal, 5)
          .padding(.vertical, 7)
          .frame(height: 118)
          .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.white.opacity(0.07)))
          .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.6))
          .overlay(alignment: .topLeading) {
            if s.text.isEmpty {
              Text(t("For eksempel Storgata 1, 0155 Oslo"))
                .font(.system(size: 13))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .allowsHitTesting(false)
            }
          }
      }
      if !s.failure.isEmpty {
        Text(s.failure)
          .font(.system(size: 12.5))
          .foregroundStyle(Palette.warning)
      }
      HStack(spacing: 10) {
        Spacer()
        Button(t("Avbryt")) { s.isPresented = false }
          .keyboardShortcut(.cancelAction)
          .capsuleButton()
          .controlSize(.large)
        Button(t("Lagre")) { m.saveSnippet() }
          .keyboardShortcut(.defaultAction)
          .capsuleButton(prominent: true)
          .controlSize(.large)
      }
      .padding(.top, 2)
    }
    .padding(24)
    .frame(width: 460)
    .onAppear { focus = true }
    .onChange(of: s.trigger) { if s.trigger.count > 60 { s.trigger = String(s.trigger.prefix(60)) } }
    .onChange(of: s.text) { if s.text.count > 4000 { s.text = String(s.text.prefix(4000)) } }
  }
}

// MARK: - Style

struct StyleCategory: Identifiable {
  let id: String
  let name: String
  let field: WritableKeyPath<Settings, WritingStyle>
  let apps: String
  let example: String
  let isMail: Bool

  static let all = [
    StyleCategory(
      id: "personlig", name: t("Personlig"), field: \.stylePersonal,
      apps: t("Meldinger, WhatsApp, Messenger, Telegram, Signal, Discord, Snapchat og Instagram"),
      example: t("Hei! Er du ledig til lunsj i morgen? Jeg kan klokka tolv."), isMail: false),
    StyleCategory(
      id: "jobb", name: t("Jobb"), field: \.styleWork, apps: t("Slack, Teams og LinkedIn"),
      example: t("Jeg har sett over kalkylen. Frakten ser riktig ut, men vi bør dobbeltsjekke tollen."), isMail: false),
    StyleCategory(
      id: "epost", name: t("E-post"), field: \.styleEmail, apps: t("Mail, Outlook, Gmail, Spark, Superhuman og andre e-postprogrammer"),
      example: t("Takk for rask levering. Vi tar gjerne en ny prøve i mørk navy før vi bestiller."), isMail: true),
    StyleCategory(
      id: "annet", name: t("Alt annet"), field: \.styleOther, apps: t("Notater, dokumenter, nettsider og alle andre apper"),
      example: t("Husk å ringe regnskapsføreren om innførselsmoms. Lagerfila sendes til Andreas på fredag."), isMail: true),
  ]
}

struct StylePage: View {
  @ObservedObject var m: AppModel

  private static let styles: [(WritingStyle, String, String)] = [
    (.formal, t("Formell"), t("Stor forbokstav og full tegnsetting")),
    (.casual, t("Uformell"), t("Uten punktum til slutt")),
    (.veryCasual, t("Veldig uformell"), t("Små bokstaver, uten punktum til slutt")),
  ]

  var body: some View {
    let k = StyleCategory.all.first { $0.id == m.styleCategory } ?? StyleCategory.all[0]
    let selected = m.i[keyPath: k.field]
    Side {
      PageHeader(
        heading: t("Stil"),
        text: t("Du skriver ikke likt til en venn og til en kunde. Velg tonen for hver type app, så tilpasser Fonem teksten etter hvor markøren står."))

      HelpText(t("Gjelder \(k.apps)."))
        .padding(.bottom, 12)

      GlassEffectContainer(spacing: Metrics.airGap) {
        HStack(alignment: .top, spacing: Metrics.airGap) {
          ForEach(Self.styles, id: \.0) { style, name, subtitle in
            StyleCard(
              name: name, subtitle: subtitle, example: Cleanup.applyStyle(k.example, style, dictionary: m.dictionary), isMail: k.isMail, selected: style == selected
            ) {
              m.store { $0[keyPath: k.field] = style }
            }
          }
        }
        .fixedSize(horizontal: false, vertical: true)
      }
      .accessibilityElement(children: .contain)
      .accessibilityLabel(t("Stil for \(k.name)"))

      HelpText(t("I KI-apper og kodeverktøy som Claude, ChatGPT, Cursor og Terminal skriver Fonem alltid med full tegnsetting, så modellen i den andre enden forstår deg best mulig."))
        .padding(.top, 18)
    }
    .navigationTitle(t("Stil"))
    .toolbar {
      ToolbarItem(placement: .principal) {
        Picker(t("Type app"), selection: $m.styleCategory) {
          ForEach(StyleCategory.all) { Text($0.name).tag($0.id) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
      }
    }
  }
}

/// One style option, with an example of how the text turns out.
struct StyleCard: View {
  let name: String
  let subtitle: String
  let example: String
  let isMail: Bool
  let selected: Bool
  let choose: () -> Void

  var body: some View {
    Button(action: choose) {
      VStack(alignment: .leading, spacing: 0) {
        HStack {
          Text(name)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
          Spacer()
          Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(selected ? Palette.accent : .white.opacity(0.3))
        }
        Text(subtitle)
          .font(.system(size: 12))
          .foregroundStyle(.white.opacity(0.66))
          .fixedSize(horizontal: false, vertical: true)
          .padding(.top, 4)
        Text(example)
          .font(.system(size: 13.5))
          .lineSpacing(3)
          .foregroundStyle(.white.opacity(0.94))
          .fixedSize(horizontal: false, vertical: true)
          .padding(.horizontal, 13)
          .padding(.vertical, 11)
          .frame(maxWidth: .infinity, alignment: .leading)
          .background(
            ConcentricRectangle(corners: .concentric(minimum: 10), isUniform: true)
              .fill(isMail ? Color.white.opacity(0.08) : Palette.accent.opacity(selected ? 0.34 : 0.2))
          )
          .padding(.top, 16)
        Spacer(minLength: 0)
      }
      .padding(Metrics.input)
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .contentShape(RoundedRectangle(cornerRadius: Metrics.surfaceRadius, style: .continuous))
      .glassSurface(tone: selected ? Palette.accent.opacity(0.2) : nil, pressable: true)
      .overlay(
        RoundedRectangle(cornerRadius: Metrics.surfaceRadius, style: .continuous)
          .strokeBorder(Palette.accent.opacity(selected ? 0.85 : 0), lineWidth: 1.5)
      )
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selected ? [.isSelected] : [])
    .accessibilityLabel("\(name). \(subtitle)")
  }
}
