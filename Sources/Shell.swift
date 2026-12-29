import SwiftUI

// ============================================================
//  The shell: sidebar on the left, the page on the right.
//
//  NavigationSplitView provides the system's own sidebar and tool-
//  bar. From macOS 26 both are Liquid Glass floating over
//  the content, and the background continues underneath them.
// ============================================================

struct SidebarItem: Identifiable {
  let id: String
  let name: String
  let symbol: String

  static let all = [
    SidebarItem(id: "hjem", name: t("Hjem"), symbol: "house"),
    SidebarItem(id: "moter", name: t("Møter"), symbol: "person.2.wave.2"),
    SidebarItem(id: "innsikt", name: t("Innsikt"), symbol: "chart.bar"),
    SidebarItem(id: "ordbok", name: t("Ordbok"), symbol: "character.book.closed"),
    SidebarItem(id: "snarveier", name: t("Snarveier"), symbol: "bolt"),
    SidebarItem(id: "stil", name: t("Stil"), symbol: "pencil.line"),
  ]
  static let settings = SidebarItem(id: "innstillinger", name: t("Innstillinger"), symbol: "gearshape")
}

struct RootView: View {
  @ObservedObject var m: AppModel
  @ObservedObject var feedback: FeedbackForm = AppModel.shared.feedbackForm
  @ObservedObject var updates = Updates.shared

  /// GlassShell shows its own notices.
  private var usesGlass: Bool {
    if #available(macOS 26.0, *) { return m.i.onboardingDone && !m.forceOnboarding }
    return false
  }

  var body: some View {
    VStack(spacing: 0) {
      if m.i.onboardingDone && !m.forceOnboarding {
        if #available(macOS 26.0, *) {
          GlassShell(m: m, state: .shared)
        } else {
          Shell(m: m)
        }
        if updates.reviewAccess && (m.missingMicrophone || !m.accessibility) {
          UpdateAccessBar(m: m) { updates.finishAccessReview() }
        }
      } else {
        // The ones who get stuck here are the ones who need to say so.
        // On paper the button is at the top, where it is on every other page.
        Onboarding(m: m)
          .overlay(alignment: .bottomLeading) {
            if !Look.isPaper {
              FeedbackButton { m.giveFeedback() }
                .fixedSize()
                .padding(12)
            }
          }
      }
    }
    .onChange(of: !m.missingMicrophone && m.accessibility, initial: true) {
      if !m.missingMicrophone && m.accessibility { updates.finishAccessReview() }
    }
    .sheet(isPresented: $feedback.isPresented) { FeedbackFormView(m: m, s: feedback) }
    .sheet(isPresented: Binding(get: { updates.isPresented }, set: { shown in
      if !shown { updates.cancelInstall() }
      updates.isPresented = shown
    })) { UpdateView(u: updates) }
    .overlay(alignment: .bottom) {
      if !usesGlass, let b = m.notice {
        NoticeView(notice: b)
          .id(b.id)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .tint(Look.accent)
    .preferredColorScheme(Look.isPaper ? nil : .dark)
  }
}

struct Shell: View {
  @ObservedObject var m: AppModel
  @ObservedObject var updates = Updates.shared

  var body: some View {
    NavigationSplitView {
      ScrollView {
        VStack(spacing: 0) {
          ForEach(SidebarItem.all) { s in
            SidebarRow(choice: s, selected: m.page == s.id) { m.goTo(s.id) }
          }
          SidebarRow(choice: SidebarItem.settings, selected: m.page == SidebarItem.settings.id) { m.goTo(SidebarItem.settings.id) }
            .padding(.top, 14)
        }
        .padding(.horizontal, 10)
        .padding(.top, 4)
      }
      .navigationSplitViewColumnWidth(min: 190, ideal: 212, max: 260)
      .safeAreaInset(edge: .bottom, spacing: 0) {
        VStack(alignment: .leading, spacing: 0) {
          if let new = updates.available {
            UpdateButton(release: new) { updates.isPresented = true }
              .padding(.horizontal, 10)
              .padding(.top, 8)
          }
          StatusBar(m: m)
          FeedbackButton { m.giveFeedback() }
            .padding(.horizontal, 10)
            .padding(.bottom, 10)
        }
      }
    } detail: {
      Group {
        switch m.page ?? "hjem" {
        case "moter": MeetingsPage(m: m)
        case "innsikt": InsightsPage(m: m)
        case "ordbok": DictionaryPage(m: m)
        case "snarveier": SnippetsPage(m: m)
        case "stil": StylePage(m: m)
        case "innstillinger": SettingsPage(m: m)
        default: HomePage(m: m)
        }
      }
      .background { Backdrop(name: m.i.backdrop) }
    }
    // ⌘1–⌘5 switch pages, as in Finder and Mail.
    .background {
      ForEach(Array(SidebarItem.all.enumerated()), id: \.offset) { n, s in
        Button("") { m.goTo(s.id) }
          .keyboardShortcut(KeyEquivalent(Character("\(n + 1)")), modifiers: .command)
          .opacity(0)
          .accessibilityHidden(true)
      }
    }
  }
}

/// A row in the sidebar. As in Finder and Notes: the selected row gets a neutral,
/// rounded highlight, and the symbol carries the app's colour. The highlight never turns
/// system blue, wherever keyboard focus is.
struct SidebarRow: View {
  let choice: SidebarItem
  let selected: Bool
  let handling: () -> Void
  @StateObject private var hoverState = HoverTracker()

  var body: some View {
    let form = RoundedRectangle(cornerRadius: 8, style: .continuous)
    Button(action: handling) {
      HStack(spacing: 8) {
        Image(systemName: choice.symbol)
          .font(.system(size: 14, weight: .medium))
          .foregroundStyle(Palette.accent)
          .frame(width: 22)
        Text(choice.name)
          .font(.system(size: 13, weight: selected ? .medium : .regular))
          .foregroundStyle(.primary)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 7)
      .frame(height: 32)
      .background(form.fill(.white.opacity(selected ? 0.15 : (hoverState.over ? 0.07 : 0))))
      .contentShape(form)
    }
    .buttonStyle(.plain)
    .onHover { hoverState.over = $0 }
    .animation(.easeOut(duration: 0.12), value: hoverState.over)
    .accessibilityLabel(choice.name)
    .accessibilityAddTraits(selected ? [.isSelected] : [])
  }
}

/// Near the bottom of the sidebar: is the app ready, is it listening, is something missing?
struct StatusBar: View {
  @ObservedObject var m: AppModel

  var body: some View {
    let s = m.status
    HStack(spacing: 8) {
      Circle()
        .fill(s.tone)
        .frame(width: 7, height: 7)
        .shadow(color: s.tone.opacity(Look.isPaper ? 0 : 0.7), radius: 4)
        .frame(width: Look.isPaper ? 14 : 22)
      Text(s.text)
        .font(.system(size: Look.isPaper ? 15 : 12, weight: Look.isPaper ? .medium : .regular))
        .foregroundStyle(Look.isPaper ? AnyShapeStyle(Look.text) : AnyShapeStyle(.secondary))
        .lineLimit(1)
      if s.keyStroke { KeyCombo(m.hotkey) }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Look.isPaper ? 0 : 17)
    .padding(.top, Look.isPaper ? 0 : 14)
    .padding(.bottom, Look.isPaper ? 0 : 8)
    .accessibilityElement(children: .combine)
  }
}
