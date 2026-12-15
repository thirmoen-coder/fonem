import SwiftUI

@available(macOS 26.0, *)
struct GlassSearchBox: View {
  @ObservedObject var m: AppModel
  @ObservedObject var state: GlassState
  let label: String
  @FocusState var active: Bool
  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
      TextField(label, text: $m.searchText)
        .textFieldStyle(.plain).focused($active).foregroundStyle(GlassInk.text)
        .onSubmit {
          active = false
          if m.page == "hjem", let row = state.focus(m) { state.chooseRow(row) }
        }
        .onExitCommand {
          m.searchText = ""
          active = false
        }
      if !m.searchText.isEmpty {
        Button {
          m.searchText = ""
        } label: {
          Image(systemName: "xmark.circle.fill")
        }
        .buttonStyle(.plain).accessibilityLabel(t("Tøm søk"))
      } else {
        Text("⌘F").font(.system(size: 12))
      }
    }.font(.system(size: 14)).foregroundStyle(GlassInk.grey).padding(.horizontal, 12).frame(height: 35)
      .background(GlassInk.text.opacity(0.06), in: Capsule())
      .overlay { if active { Capsule().strokeBorder(GlassInk.accent, lineWidth: 1.2) } }
      .onChange(of: state.find, initial: true) {
        if state.find > 0 {
          active = true
          state.find = 0
        }
      }
  }
}

@available(macOS 26.0, *)
struct GlassHistoryPanel: View {
  @ObservedObject var m: AppModel
  @ObservedObject var state: GlassState
  @Environment(\.accessibilityReduceMotion) var reduce
  var body: some View {
    let rows = state.rows(m)
    let selected = state.focus(m)?.id
    VStack(spacing: 0) {
      HStack(spacing: 5) {
        Text(t("Historikk")).font(.system(size: 19, weight: .semibold)).tracking(-0.45)
        Spacer()
        Button {
          state.onlyStars.toggle()
        } label: {
          Image(systemName: state.onlyStars ? "bookmark.fill" : "bookmark").foregroundStyle(
            state.onlyStars ? GlassInk.accent : GlassInk.text)
        }.help(state.onlyStars ? t("Vis alle") : t("Vis bare bokmerker")).accessibilityLabel(
          t("Filtrer bokmerker")
        ).accessibilityValue(state.onlyStars ? t("På") : t("Av"))
        Button {
          state.toggleHistory(m)
        } label: {
          Image(systemName: "xmark")
        }
        .help(t("Lukk historikk")).accessibilityLabel(
          t("Lukk historikk"))
      }.buttonStyle(GlassPressIcon()).padding(.leading, 19).padding(.trailing, 10).padding(.top, 13)
      GlassSearchBox(m: m, state: state, label: t("Søk i tekst")).padding(14)
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 3) {
            ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
              let draft = state.isDraft(row)
              if i == 0 || draft != state.isDraft(rows[i - 1])
                || !Calendar.current.isDate(row.timestamp, inSameDayAs: rows[i - 1].timestamp)
              {
                Text(
                  draft
                    ? t("Utkast i minnet")
                    : Calendar.current.isDateInToday(row.timestamp)
                      ? t("I dag")
                      : Calendar.current.isDateInYesterday(row.timestamp)
                        ? t("I går") : Formatting.dayShort.string(from: row.timestamp)
                )
                .font(.system(size: 12.5, weight: .medium)).foregroundStyle(GlassInk.grey)
                .padding(.top, i == 0 ? 3 : 15).padding(.leading, 12).padding(.bottom, 5)
              }
              HistoryItem(m: m, state: state, row: row, current: row.id == selected)
                .id(row.id)
            }
          }.padding(.horizontal, 9).padding(.bottom, 14)
        }.scrollIndicators(.hidden)
          .onChange(of: selected) {
            if let selected {
              withAnimation(reduce ? nil : .smooth(duration: 0.25)) { proxy.scrollTo(selected) }
            }
          }
          .onAppear { if let selected { proxy.scrollTo(selected) } }
      }
    }
    .glassEffect(.regular, in: .rect(cornerRadius: 24))
    .animation(reduce ? nil : .smooth(duration: 0.23), value: state.onlyStars)
  }
}

@available(macOS 26.0, *)
private struct HistoryItem: View {
  @ObservedObject var m: AppModel
  @ObservedObject var state: GlassState
  let row: HistoryEntry
  let current: Bool
  @GlassLocalState private var hover = false
  private func highlight(_ string: String, excerpt: Bool = false) -> Text {
    let q = m.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !q.isEmpty, let match = string.range(of: q, options: .caseInsensitive) else {
      return Text(string)
    }
    var sample = string
    if excerpt && string.distance(from: string.startIndex, to: match.lowerBound) > 20 {
      let edge = string.index(match.lowerBound, offsetBy: -18)
      let start =
        string[edge..<match.lowerBound].firstIndex(of: " ").map { string.index(after: $0) } ?? edge
      sample = "… " + String(string[start...])
    }
    if excerpt {
      sample = String(sample.prefix(130 + q.count)).replacingOccurrences(of: "\n", with: " ")
    }
    var result = AttributedString(sample)
    var start = result.startIndex
    while start < result.endIndex,
      let found = result[start...].range(of: q, options: .caseInsensitive),
      !found.isEmpty
    {
      result[found].backgroundColor = GlassInk.accent.opacity(0.18)
      result[found].foregroundColor = GlassInk.text
      result[found].inlinePresentationIntent = .stronglyEmphasized
      start = found.upperBound
    }
    return Text(result)
  }
  var body: some View {
    Button {
      state.chooseRow(row)
    } label: {
      VStack(alignment: .leading, spacing: 7) {
        HStack(spacing: 6) {
          highlight(state.isDraft(row) ? t("Utkast") : Formatting.appName(row.app)).fontWeight(.medium)
          if m.rawShown.contains(row.id) {
            Image(systemName: "text.quote").accessibilityLabel(t("Original"))
          }
          if state.stars.contains(row.id) {
            Image(systemName: "bookmark.fill").font(.system(size: 10))
          }
          Spacer()
          Text(Formatting.clockFormatter.string(from: row.timestamp)).monospacedDigit()
        }.font(.system(size: 12)).foregroundStyle(current ? GlassInk.accent : GlassInk.grey)
        highlight(state.version(row, m).text, excerpt: true).font(
          .system(size: 14.5, weight: current ? .medium : .regular)
        )
        .multilineTextAlignment(.leading).lineSpacing(2).lineLimit(2)
        .frame(maxWidth: .infinity, alignment: .leading)
      }.padding(12)
        .background(
          current ? GlassInk.accent.opacity(0.115) : GlassInk.text.opacity(hover ? 0.06 : 0),
          in: .rect(cornerRadius: 15)
        )
        .contentShape(Rectangle())
    }.buttonStyle(.plain).onHover { hover = $0 }.accessibilityAddTraits(current ? .isSelected : [])
      .contextMenu {
        Button(
          m.rawShown.contains(row.id) ? t("Kopier originaltekst") : t("Kopier vist tekst"),
          systemImage: "doc.on.doc"
        ) { state.copy(row, m) }
        Button(
          state.stars.contains(row.id) ? t("Fjern bokmerke") : t("Legg til bokmerke"),
          systemImage: "bookmark"
        ) { state.star(row) }
        Button(
          state.isDraft(row) ? t("Forkast utkast …") : t("Slett …"), systemImage: "trash",
          role: .destructive
        ) { state.remove(row) }
      }
  }
}

@available(macOS 26.0, *)
struct GlassMasthead: View {
  @ObservedObject var m: AppModel
  @ObservedObject var state: GlassState
  let page: GlassPage
  let compact: Bool
  let wide: Bool
  @ObservedObject var updates = Updates.shared
  private var needsAttention: Bool {
    m.missingMicrophone || !m.accessibility || !m.isListening || !m.modelReady || m.fnWarning
      || !m.competitors.isEmpty || m.pillHidden
  }
  private var toolActive: Bool { ![GlassPage.home, .meetings, .insights].contains(page) }
  @Namespace var tab
  @Environment(\.accessibilityReduceMotion) var reduce
  var body: some View {
    ZStack {
      HStack {
        GlassFonemWordmark()
        if let release = updates.available {
          Button { updates.isPresented = true } label: {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(GlassInk.accent)
          }.buttonStyle(GlassPressIcon()).help(t("Oppdater til \(release.version)"))
            .accessibilityLabel(t("Oppdater til \(release.version)"))
        }
        Spacer()
        Button {
          state.player.stop()
          m.giveFeedback()
        } label: {
          HStack(spacing: 7) {
            Image(systemName: "bubble.left.and.text.bubble.right")
            if wide { Text(t("Gi tilbakemelding")) }
          }.font(.system(size: 14, weight: .medium))
            .padding(.horizontal, wide ? 14 : 0).frame(minWidth: 39, minHeight: 39)
            .contentShape(Capsule())
        }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
          .accessibilityLabel(t("Gi tilbakemelding")).help(t("Gi tilbakemelding"))
        Button {
          state.toggleHistory(m)
        } label: {
          HStack(spacing: 7) {
            Image(systemName: "clock.arrow.circlepath")
            if !compact { Text(t("Historikk")) }
          }.font(.system(size: 14, weight: .medium)).padding(.horizontal, compact ? 0 : 5)
            .foregroundStyle(state.history ? GlassInk.accent : GlassInk.text)
            .padding(.horizontal, compact ? 0 : 12).frame(minWidth: 39, minHeight: 39).contentShape(
              Capsule())
        }.buttonStyle(.plain).glassEffect(.regular.interactive(), in: .capsule)
          .accessibilityLabel(t("Historikk")).accessibilityValue(state.history ? t("Åpen") : t("Lukket"))
          .help(t("Åpne eller lukk historikken (⇧⌘H)"))
        Menu {
          ForEach([GlassPage.words, .snippets, .style, .settings]) { item in
            Button(item.title, systemImage: item == page ? "checkmark" : item.icon) {
              state.open(item, m)
            }
          }
          Divider()
          Button(t("Status og tillatelser"), systemImage: "checkmark.shield") { state.showStatus = true }
          Button(t("Personvern"), systemImage: "hand.raised") {
            m.selectedTab = "personvern"
            state.open(.settings, m)
          }
          Menu {
            Picker(t("Språk"), selection: Binding(get: { m.i.language }, set: { code in
              m.changeSpokenLanguage(code)
              let selected = Store.settings.value
              if selected.language == code, let info = ModelCatalog.find(selected.model), !ModelCatalog.isInstalled(info) {
                m.selectedTab = "modell"
                state.open(.settings, m)
              }
            })) {
              Text(SpeechLanguage.name(SpeechLanguage.auto)).tag(SpeechLanguage.auto)
              Divider()
              ForEach(SpeechLanguage.atStart, id: \.self) { Text(SpeechLanguage.name($0)).tag($0) }
              Divider()
              ForEach(SpeechLanguage.otherLanguages, id: \.self) { Text(SpeechLanguage.name($0)).tag($0) }
            }.pickerStyle(.inline)
          } label: {
            Label(SpeechLanguage.name(m.i.language), systemImage: "globe")
          }
          Button(m.selectedModel?.info.name ?? m.i.model, systemImage: "waveform") {
            m.selectedTab = "modell"
            state.open(.settings, m)
          }
          Divider()
          Picker(t("Utseende"), selection: $state.theme) {
            ForEach(GlassState.Appearance.allCases, id: \.self) { look in
              Text(look.title).tag(look)
            }
          }
        } label: {
          Image(systemName: toolActive ? page.icon : "slider.horizontal.3").font(
            .system(size: 16, weight: .medium)
          )
          .foregroundStyle(toolActive ? GlassInk.accent : GlassInk.text)
          .contentTransition(.symbolEffect(.replace))
          .frame(width: 37, height: 37).contentShape(Circle())
        }.menuIndicator(.hidden).menuStyle(.borderlessButton).fixedSize().tint(GlassInk.text).frame(
          width: 39, height: 39
        )
        .background(GlassInk.accent.opacity(toolActive ? 0.12 : 0), in: Circle())
        .glassEffect(.regular.interactive(), in: .circle).help(
          t("Ordbok, snarveier, stil og innstillinger")
        )
        .overlay(alignment: .topTrailing) {
          if needsAttention { Circle().fill(GlassInk.accent).frame(width: 8, height: 8).allowsHitTesting(false) }
        }
        .popover(isPresented: $state.showStatus) {
          ScrollView {
            VStack(alignment: .leading, spacing: 12) {
              StatusBar(m: m)
              HomeBanners(m: m)
            }.padding(16)
          }.frame(width: 500, height: needsAttention ? 330 : 85)
            .background { Backdrop(name: m.i.backdrop) }
            .environment(\.colorScheme, .dark)
        }
        .accessibilityLabel(t("Verktøy")).accessibilityValue(toolActive ? page.title : t("Lukket"))
      }.padding(.leading, 104).padding(.trailing, 19)
      HStack(spacing: 1) {
        ForEach([GlassPage.home, .meetings, .insights]) { item in
          let isOn = item == page
          Button {
            state.open(item, m)
          } label: {
            HStack(spacing: 7) {
              Image(systemName: item.icon).font(.system(size: 14, weight: .medium))
              Text(item.title).font(.system(size: 14, weight: .medium))
            }.foregroundStyle(isOn ? GlassInk.text : GlassInk.grey)
              .padding(.horizontal, compact ? 11 : 15).frame(height: 34)
              .background {
                if isOn {
                  Capsule().fill(GlassInk.text.opacity(0.085)).matchedGeometryEffect(
                    id: "active", in: tab)
                }
              }.contentShape(Capsule())
          }.buttonStyle(.plain).accessibilityAddTraits(isOn ? .isSelected : [])
        }
      }.padding(4).glassEffect(.regular, in: .capsule)
        .animation(reduce ? nil : .spring(duration: 0.36, bounce: 0.12), value: page)
        .offset(x: compact ? 24 : 0)
    }.frame(height: 64).disabled(state.working)
  }
}

@available(macOS 26.0, *)
struct GlassShell: View {
  @ObservedObject var m: AppModel
  @ObservedObject var state: GlassState
  private var page: GlassPage { GlassPage(rawValue: m.page ?? "") ?? .home }
  @Environment(\.accessibilityReduceMotion) var reduce
  @Environment(\.colorScheme) var scheme
  @Environment(\.accessibilityReduceTransparency) var opaque
  var body: some View {
    GeometryReader { bounds in
      let screen = bounds.size
      let compact = screen.width < 940
      let length = state.busy ? 0 : state.focus(m).map { state.version($0, m).text.count } ?? 0
      let fade = GlassManuscriptLayout(length: length, size: screen, compact: state.paperMode).density
      let panel = min(325, max(257, screen.width * 0.28))
      ZStack(alignment: .top) {
        GlassInk.paper
        if page == .home {
          VStack(spacing: 0) {
            Spacer()
            GlassVoiceField(
              recorder: state.recording ? state.recorder : Dictation.shared.recorder,
              live: state.recording || m.phase == .recording || m.phase == .handsFree,
              responding: state.transcribing || m.phase == .processing
            )
            .frame(height: screen.height * 0.50)
            .opacity((opaque ? 0.5 : 1) * (1 - 0.77 * fade))
            .offset(y: fade * 0.13 * screen.height)
            .animation(reduce ? nil : .smooth(duration: 0.36), value: fade)
            .accessibilityHidden(true)
          }.clipped()
        }
        VStack(spacing: 0) {
          GlassMasthead(m: m, state: state, page: page, compact: compact, wide: screen.width >= 1080).id(scheme)
            // Page scroll views can extend under the title bar and intercept clicks on the tabs.
            .zIndex(1)
          if page == .home {
            ZStack(alignment: .trailing) {
              GlassWorkspace(size: screen, inset: state.history ? panel + 13 : 0, m: m, state: state)
              if state.history {
                GlassHistoryPanel(m: m, state: state).frame(width: panel)
                  .padding(.trailing, 13).padding(.bottom, 13).padding(.top, 4)
                  .disabled(state.busy)
                  .transition(
                    reduce
                      ? .identity
                      : .asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity).animation(
                          .smooth(duration: 0.32).delay(0.085)),
                        removal: .move(edge: .trailing).combined(with: .opacity).animation(
                          .easeOut(duration: 0.145))))
              }
            }
          } else if page == .settings || page == .insights {
            // These production pages include the full controls and charts.
            // Their components use white type on the user's chosen background.
            VStack(spacing: 0) {
              if page == .settings {
                Text(page.title).font(.title2.bold()).padding(.top, 12).foregroundStyle(.white)
                if m.selectedTab == "personvern" {
                  Text(t("Uten historikk blir dikteringer på skriveflaten bare i minnet. Kopier utkast før du avslutter. Innsikt teller fortsatt ord og tid."))
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.84))
                    .multilineTextAlignment(.center).frame(maxWidth: 680).padding(.top, 5)
                }
                SettingsPage(m: m)
              } else {
                InsightsPage(m: m)
              }
            }
            .background { Backdrop(name: m.i.backdrop) }
            .environment(\.colorScheme, .dark)
            .foregroundStyle(.white)
            .tint(Palette.accent)
            .clipShape(.rect(cornerRadius: 22))
            .padding(.horizontal, 12).padding(.bottom, 12)
          } else {
            ScrollView {
              VStack(alignment: .leading, spacing: 0) {
                if let label = page.search {
                  GlassSearchBox(m: m, state: state, label: label).frame(width: 232).frame(
                    maxWidth: .infinity, alignment: .trailing)
                }
                GlassPages(m: m, state: state, page: page).tint(GlassInk.accent)
              }.padding(.top, 18).padding(.horizontal, 38).frame(maxWidth: 850).padding(.bottom, 40)
                .frame(maxWidth: .infinity)
            }.id(page).transition(reduce ? .identity : .opacity.combined(with: .offset(y: 5)))
          }
        }
      }
      .animation(reduce ? nil : .spring(duration: 0.44, bounce: 0.045), value: state.history)
      .animation(reduce ? nil : .smooth(duration: 0.25), value: page)
    }
    .ignoresSafeArea()
    .font(.system(size: 14)).foregroundStyle(GlassInk.text)
    .overlay(alignment: page == .home ? .top : .bottom) {
      if let message = m.notice {
        HStack(spacing: 8) {
          Image(systemName: message.failure ? "exclamationmark.circle.fill" : "checkmark.circle")
            .foregroundStyle(message.failure ? GlassInk.accent : GlassInk.grey)
          Text(message.text).fontWeight(.medium)
          if message.failure {
            Button {
              m.notice = nil
            } label: {
              Image(systemName: "xmark")
            }
            .buttonStyle(GlassPressIcon(size: 25)).accessibilityLabel(t("Lukk varsel"))
          }
        }
        .padding(.horizontal, 16).padding(.vertical, 9)
        .glassEffect(.regular, in: .capsule).padding(.bottom, 9)
        .padding(.top, page == .home ? 65 : 0)
        .id(message.id)
        .onAppear { state.announce(message.text) }
      }
    }
    .modifier(GlassEntrySheets(m: m, state: state))
    .onAppear { state.window?.appearance = state.theme.appearance }
    .onChange(of: page, initial: true) {
      state.showStatus = false
      state.player.stop()
      if page != .home {
        state.history = false
        state.onlyStars = false
      }
    }
    .onChange(of: page == .home ? state.focus(m)?.id : nil, initial: true) {
      let current = page == .home ? state.focus(m) : nil
      if let id = state.player.id, id != current?.id { state.player.stop() }
      if let current { state.preparePlayback(current) }
    }
    .onChange(of: m.activeMeeting) {
      if m.activeMeeting != nil { state.player.stop() }
    }
  }
}
