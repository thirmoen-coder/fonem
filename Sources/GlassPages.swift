import SwiftUI

@available(macOS 26.0, *)
struct GlassPages: View {
  @ObservedObject var m: AppModel
  @ObservedObject var state: GlassState
  let page: GlassPage
  private var query: String { m.searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
  private func matches(_ text: String) -> Bool {
    query.isEmpty || text.localizedCaseInsensitiveContains(query)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center) {
        Text(page.title).font(.system(size: 30, weight: .semibold)).tracking(-0.85)
          .accessibilityAddTraits(.isHeader)
        Spacer()
        actions
      }.padding(.top, 13).padding(.bottom, 14)
      switch page {
      case .meetings: meetings
      case .insights, .settings: EmptyView()
      case .words, .snippets: vocabulary
      case .style: style
      case .home: EmptyView()
      }
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private var actions: some View {
    switch page {
    case .words:
      Menu {
        Button(t("Importer fra CSV …")) { m.importWords() }
        Button(t("Eksporter til CSV …")) { m.exportWords() }.disabled(m.dictionary.isEmpty)
      } label: {
        Image(systemName: "ellipsis.circle").font(.title2)
      }.menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize()
        .accessibilityLabel(t("Importer og eksporter")).help(t("Importer og eksporter"))
      Button {
        m.editWord()
      } label: {
        Label(t("Nytt ord"), systemImage: "plus")
      }
      .buttonStyle(GlassInkButton(prominent: true)).keyboardShortcut("n")
    case .snippets:
      Button {
        m.editSnippet()
      } label: {
        Label(t("Ny snarvei"), systemImage: "plus")
      }
      .buttonStyle(GlassInkButton(prominent: true)).keyboardShortcut("n")
    case .meetings:
      Button {
        if m.activeMeeting == nil { m.startMeeting() } else { m.stopMeeting() }
      } label: {
        Label(
          m.activeMeeting == nil ? t("Start møtenotat") : t("Stopp møtenotat"),
          systemImage: m.activeMeeting == nil ? "record.circle" : "stop.circle")
      }.buttonStyle(GlassInkButton(prominent: true)).disabled(m.meetingEnding)
    default: EmptyView()
    }
  }

  @ViewBuilder private var meetings: some View {
    let notes = m.meetings.filter {
      $0.id != m.activeMeeting && (query.isEmpty || matches(Meetings.asText($0) + " " + $0.app))
    }
    Text(t("Fonem skriver ned det som blir sagt i samtalene dine: mikrofonen din som «Meg», lyden fra Macen som «Andre». Lyden lagres ikke, og teksten blir på Macen."))
      .foregroundStyle(GlassInk.grey).padding(.bottom, 10)
    Toggle(t("Oppdag samtaler"), isOn: m.field(\.detectCalls)).toggleStyle(.switch).padding(.vertical, 12)
      .help(t("Når Zoom, Teams, Meet, FaceTime, WhatsApp eller en nettleser bruker mikrofonen, spør Fonem om du vil ta møtenotat."))
    GlassRule()
    if let live = m.meetings.first(where: { $0.id == m.activeMeeting }) {
      GlassSectionHeading(m.meetingEnding ? t("Gjør ferdig teksten …") : t("Tar møtenotat") + (live.app.isEmpty ? "" : " · \(live.app)"))
      Text(Meetings.timestamp(Double(m.meetingSeconds)) + (m.meetingHearsOthers ? t(" · hører deg og de andre") : t(" · hører mikrofonen din")))
        .foregroundStyle(GlassInk.grey).monospacedDigit()
      ForEach(live.lines.suffix(6)) { line in transcript(line) }
      GlassRule().padding(.top, 14)
    }
    if notes.isEmpty && m.activeMeeting == nil {
      GlassSectionHeading(query.isEmpty ? t("Ingen møtenotater ennå") : t("Ingen treff"))
      if query.isEmpty {
        Text(t("Start et notat når du er i en samtale, eller la Fonem spørre når den merker at en samtale starter. Si fra til de andre at du tar notat."))
          .foregroundStyle(GlassInk.grey)
      }
    }
    ForEach(Array(notes.enumerated()), id: \.element.id) { index, note in
      if index == 0 || !Calendar.current.isDate(notes[index - 1].started, inSameDayAs: note.started)
      {
        GlassSectionHeading(Formatting.dayName(note.started))
      }
      let open = m.openMeeting == note.id
      HStack(spacing: 14) {
        Button {
          m.openMeeting = open ? nil : note.id
        } label: {
          HStack(spacing: 15) {
            Image(systemName: open ? "chevron.down" : "chevron.right").frame(width: 17).font(
              .system(size: 13, weight: .medium))
            Text((note.done ? "" : t("Avbrutt") + " · ") + Meetings.heading(note)).font(.system(size: 16, weight: .medium))
            Text(
              Meetings.duration(note.seconds)
            )
            .foregroundStyle(GlassInk.grey).font(.system(size: 14)).monospacedDigit()
            Spacer()
          }.contentShape(Rectangle())
        }.buttonStyle(.plain)
        Button {
          m.copy(note)
        } label: {
          Image(systemName: "doc.on.doc")
        }.buttonStyle(GlassPressIcon(size: 36)).help(t("Kopier møtenotat"))
          .accessibilityLabel(t("Kopier møtenotat fra \(note.app)"))
        Button {
          state.removal = .meeting(note)
        } label: {
          Image(systemName: "trash")
        }.buttonStyle(GlassPressIcon(size: 36)).help(t("Slett møtenotat"))
          .accessibilityLabel(t("Slett møtenotat fra \(note.app)"))
      }.padding(.vertical, 14)
      if open {
        VStack(alignment: .leading, spacing: 14) {
          HStack {
            Text(t("Hovedpunkter")).fontWeight(.medium)
            Spacer()
            if m.summarizingID == note.id {
              ProgressView().controlSize(.small)
              Text(t("Leser utskriften …"))
            } else if MeetingSummary.canSummarize(note) {
              Button((note.summary ?? "").isEmpty ? t("Finn hovedpunkter") : t("Finn på nytt")) {
                m.summarize(note)
              }.buttonStyle(GlassInkButton()).disabled(m.summarizingID != nil)
            }
          }
          if let summary = note.summary, !summary.isEmpty {
            Text(Meetings.summaryForDisplay(summary)).font(.system(size: 17)).textSelection(.enabled)
              .padding(.leading, 15).overlay(alignment: .leading) {
                Rectangle().fill(GlassInk.accent).frame(width: 2)
              }
              .padding(.bottom, 6)
          } else {
            Text(MeetingSummary.canSummarize(note)
              ? t("Språkmodellen på Macen plukker ut de viktigste replikkene og det som ble avtalt. Ordene gjengis slik de ble sagt.")
              : t("Møtet er for kort til å plukke ut hovedpunkter.")).foregroundStyle(GlassInk.grey)
          }
          ForEach(note.lines) { line in transcript(line) }
        }.padding(.leading, 32).padding(.vertical, 14).padding(.bottom, 12)
      }
      GlassRule()
    }
  }

  private func transcript(_ line: MeetingLine) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 14) {
      Text(Meetings.timestamp(line.t)).font(.system(size: 13, design: .monospaced)).foregroundStyle(GlassInk.grey)
      Text(line.speaker == "meg" ? t("Meg") : t("Andre")).fontWeight(.medium).frame(width: 62, alignment: .leading)
      Text(line.text).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }.padding(.top, 4)
  }

  @ViewBuilder private var vocabulary: some View {
    let isWord = page == .words
    let snippets = m.snippets.filter { matches($0.trigger + " " + $0.text) }
    let words = m.wordMatches
    VStack(alignment: .leading, spacing: 0) {
      Text(
        isWord
          ? t("Navn og fagord du vil at Fonem skal kjenne igjen.")
          : t("Si en kort frase for å sette inn en lengre tekst.")
      )
      .foregroundStyle(GlassInk.grey).padding(.bottom, 26)
      HStack {
        Text(isWord ? t("Skrivemåte") : t("Når du sier")).frame(width: 190, alignment: .leading)
        Text(isWord ? t("Erstatter") : t("Setter Fonem inn"))
        Spacer()
      }.font(.system(size: 14, weight: .medium)).foregroundStyle(GlassInk.grey).padding(.bottom, 12)
      GlassRule()
      if isWord {
        ForEach(words) { word in
          entry(
            word.word, word.replaces.isEmpty ? "–" : word.replaces, edit: { m.editWord(word) },
            remove: { state.removal = .word(word) })
        }
      } else {
        ForEach(snippets) { snippet in
          entry(
            snippet.trigger, snippet.text, edit: { m.editSnippet(snippet) },
            remove: { state.removal = .snippet(snippet) })
        }
      }
      if isWord ? words.isEmpty : snippets.isEmpty {
        GlassSectionHeading(query.isEmpty ? t("Legg til din første oppføring") : t("Ingen treff"))
      }
    }.background { GlassStudioEditor(m: m, word: m.wordForm, snippet: m.snippetForm) }
  }

  @ViewBuilder private func entry(
    _ name: String, _ value: String, edit: @escaping () -> Void, remove: @escaping () -> Void
  ) -> some View {
    HStack(alignment: .firstTextBaseline) {
      Text(name).font(.system(size: 15, weight: .medium)).frame(width: 190, alignment: .leading)
      Text(value).lineSpacing(3).textSelection(.enabled).frame(
        maxWidth: .infinity, alignment: .leading)
      Button(action: edit) { Image(systemName: "pencil").frame(width: 30, height: 27) }
        .buttonStyle(.plain).help(t("Rediger \(name)")).accessibilityLabel(t("Rediger \(name)"))
      Button(action: remove) { Image(systemName: "trash").frame(width: 30, height: 27) }
        .buttonStyle(.plain).help(t("Slett \(name)")).accessibilityLabel(t("Slett \(name)"))
    }.padding(.vertical, 14)
    GlassRule()
  }

  @ViewBuilder private var style: some View {
    let category = StyleCategory.all.first { $0.id == m.styleCategory } ?? StyleCategory.all[0]
    let selected = m.i[keyPath: category.field]
    Picker(t("Bruk i"), selection: $m.styleCategory) {
      ForEach(StyleCategory.all) { c in Text(c.name).tag(c.id) }
    }.labelsHidden().pickerStyle(.segmented).fixedSize().padding(.bottom, 14)
    Text(t("Skriveflaten bruker «Alt annet». Med hurtigtasten følger stilen appen du dikterer i."))
      .fontWeight(.medium).padding(.bottom, 7)
    Text(t("I KI-apper og kodeverktøy som Claude, ChatGPT, Cursor og Terminal skriver Fonem alltid med full tegnsetting, så modellen i den andre enden forstår deg best mulig."))
      .foregroundStyle(GlassInk.grey).padding(.bottom, 7)
    Text(category.apps).foregroundStyle(GlassInk.grey).padding(.bottom, 20)
    GlassRule()
    let choices: [(WritingStyle, String)] = [
      (.formal, t("Formell")), (.casual, t("Uformell")), (.veryCasual, t("Veldig uformell")),
    ]
    ForEach(choices, id: \.0) { option, name in
      Button {
        m.store { $0[keyPath: category.field] = option }
      } label: {
        HStack(alignment: .firstTextBaseline, spacing: 18) {
          Image(systemName: option == selected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 16)).foregroundStyle(option == selected ? GlassInk.accent : GlassInk.grey)
          VStack(alignment: .leading, spacing: 10) {
            Text(name).font(.system(size: 15, weight: .medium))
            Text(Cleanup.applyStyle(category.example, option, dictionary: m.dictionary))
              .font(.system(size: 17)).lineSpacing(3).multilineTextAlignment(.leading)
              .fixedSize(horizontal: false, vertical: true)
          }
        }.padding(.vertical, 22).frame(maxWidth: .infinity, alignment: .leading).contentShape(
          Rectangle())
      }.buttonStyle(.plain).accessibilityAddTraits(selected == option ? .isSelected : [])
      GlassRule()
    }
  }

}

@available(macOS 26.0, *)
private struct GlassStudioEditor: View {
  let m: AppModel
  @ObservedObject var word: WordForm
  @ObservedObject var snippet: SnippetForm

  var body: some View {
    Color.clear.frame(width: 1, height: 1)
      .sheet(isPresented: $word.isPresented) {
        WordFormView(m: m, s: word).preferredColorScheme(.dark)
      }
      .sheet(isPresented: $snippet.isPresented) {
        SnippetFormView(m: m, s: snippet).preferredColorScheme(.dark)
      }
  }
}
