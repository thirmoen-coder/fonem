import SwiftUI

// ============================================================
//  Meetings: the note in progress, and the saved ones.
// ============================================================

struct MeetingsPage: View {
  @ObservedObject var m: AppModel

  private var confirmingDelete: Binding<Bool> {
    Binding(get: { m.meetingToDelete != nil }, set: { if !$0 { m.meetingToDelete = nil } })
  }

  var body: some View {
    let isActive = m.meetings.first { $0.id == m.activeMeeting }
    let finishedMeetings = m.meetings.filter { $0.id != m.activeMeeting }
    Side {
      PageHeader(
        heading: t("Møter"),
        text: t("Fonem skriver ned det som blir sagt i samtalene dine: mikrofonen din som «Meg», lyden fra Macen som «Andre». Lyden lagres ikke, og teksten blir på Macen."))

      Surface {
        Row(heading: t("Oppdag samtaler"), help: t("Når Zoom, Teams, Meet, FaceTime, WhatsApp eller en nettleser bruker mikrofonen, spør Fonem om du vil ta møtenotat.")) {
          ToggleRow(name: t("Oppdag samtaler"), isOn: m.field(\.detectCalls))
        }
      }

      if let n = isActive {
        Caption(t("Pågår nå"))
        Surface {
          HStack(spacing: 12) {
            Circle()
              .fill(Palette.audioRecording)
              .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 3) {
              Text(m.meetingEnding ? t("Gjør ferdig teksten …") : t("Tar møtenotat") + (n.app.isEmpty ? "" : " · \(n.app)"))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
              Text(Meetings.timestamp(Double(m.meetingSeconds)) + (m.meetingHearsOthers ? t(" · hører deg og de andre") : t(" · hører mikrofonen din")))
                .font(.system(size: 12))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.62))
            }
            Spacer(minLength: 8)
            if m.meetingEnding {
              ProgressView().controlSize(.small)
            } else {
              Button(t("Stopp")) { m.stopMeeting() }
                .capsuleButton(destructive: true)
            }
          }
          .padding(.horizontal, Metrics.input)
          .padding(.vertical, 14)
          if !n.lines.isEmpty {
            Separator()
            MeetingLinesView(lines: Array(n.lines.suffix(6)))
          }
        }
      }

      if finishedMeetings.isEmpty, isActive == nil {
        EmptyState(
          symbol: "person.2.wave.2", heading: t("Ingen møtenotater ennå"),
          text: t("Start et notat når du er i en samtale, eller la Fonem spørre når den merker at en samtale starter. Si fra til de andre at du tar notat.")
        ) {
          Button(t("Start møtenotat")) { m.startMeeting() }
            .capsuleButton(prominent: true)
            .controlSize(.large)
        }
        .padding(.top, 22)
      } else if !finishedMeetings.isEmpty {
        Caption(t("Notater"))
        Surface {
          ForEach(Array(finishedMeetings.enumerated()), id: \.element.id) { number, n in
            if number > 0 { Separator() }
            MeetingRow(m: m, note: n, isOpen: m.openMeeting == n.id)
          }
        }
      }
    }
    .navigationTitle(t("Møter"))
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        if m.activeMeeting == nil {
          Button { m.startMeeting() } label: { Label(t("Start møtenotat"), systemImage: "record.circle") }
            .help(t("Start møtenotat"))
        } else {
          Button { m.stopMeeting() } label: { Label(t("Stopp møtenotat"), systemImage: "stop.circle") }
            .help(t("Stopp møtenotat"))
            .disabled(m.meetingEnding)
        }
      }
    }
    .confirmationDialog(t("Slette møtenotatet?"), isPresented: confirmingDelete, titleVisibility: .visible) {
      Button(t("Slett"), role: .destructive) {
        if let n = m.meetingToDelete { m.delete(n) }
        m.meetingToDelete = nil
      }
      Button(t("Avbryt"), role: .cancel) { m.meetingToDelete = nil }
    } message: {
      Text(t("Teksten fra møtet fjernes fra Macen. Det kan ikke angres."))
    }
  }
}

/// One saved note: title and length, and the full text when the row is expanded.
struct MeetingRow: View {
  @ObservedObject var m: AppModel
  let note: MeetingNote
  let isOpen: Bool
  @StateObject private var hoverState = HoverTracker()

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(alignment: .center, spacing: 12) {
        Button {
          m.openMeeting = isOpen ? nil : note.id
        } label: {
          HStack(spacing: 10) {
            Image(systemName: "chevron.right")
              .font(.system(size: 11, weight: .semibold))
              .foregroundStyle(.white.opacity(0.6))
              .rotationEffect(.degrees(isOpen ? 90 : 0))
              .frame(width: 12)
            VStack(alignment: .leading, spacing: 3) {
              Text(Meetings.heading(note))
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.white)
              Text(Meetings.duration(note.seconds) + " · " + (note.lines.first?.text ?? ""))
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.62))
                .lineLimit(1)
            }
            Spacer(minLength: 8)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Meetings.heading(note))
        HStack(spacing: 5) {
          IconButton(symbol: "doc.on.doc", help: t("Kopier hele notatet")) { m.copy(note) }
          IconButton(symbol: "trash", help: t("Slett")) { m.meetingToDelete = note }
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
      .onHover { hoverState.over = $0 }

      if isOpen {
        Separator()
        SummaryBlock(m: m, note: note)
        Separator()
        MeetingLinesView(lines: note.lines)
      }
    }
  }
}

/// The key points at the top of an open note: the most important lines, verbatim, or the button that finds them.
struct SummaryBlock: View {
  @ObservedObject var m: AppModel
  let note: MeetingNote

  /// «- Andre [00:12]: teksten» → (who, time, text)
  private func parts(_ l: String) -> (String, String, String) {
    let bodyText = String(l.dropFirst(2))
    guard let colon = bodyText.range(of: "]: "), let bracket = bodyText.range(of: " [") else { return ("", "", bodyText) }
    return (String(bodyText[..<bracket.lowerBound]), String(bodyText[bracket.upperBound..<colon.lowerBound]), String(bodyText[colon.upperBound...]))
  }

  var body: some View {
    let isSummarizing = m.summarizingID == note.id
    let lines = Meetings.summaryForDisplay(note.summary ?? "").components(separatedBy: "\n").filter { !$0.isEmpty }
    let tooShort = !MeetingSummary.canSummarize(note)
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 8) {
        Text(t("Hovedpunkter"))
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(.white.opacity(0.62))
        Spacer(minLength: 8)
        if isSummarizing {
          ProgressView().controlSize(.small)
          Text(t("Leser utskriften …"))
            .font(.system(size: 12))
            .foregroundStyle(.white.opacity(0.62))
        } else if !tooShort {
          Button(lines.isEmpty ? t("Finn hovedpunkter") : t("Finn på nytt")) { m.summarize(note) }
            .capsuleButton()
            .controlSize(.small)
            .disabled(m.summarizingID != nil)
        }
      }
      if lines.isEmpty {
        Text(tooShort ? t("Møtet er for kort til å plukke ut hovedpunkter.") : t("Språkmodellen på Macen plukker ut de viktigste replikkene og det som ble avtalt. Ordene gjengis slik de ble sagt."))
          .font(.system(size: 12.5))
          .foregroundStyle(.white.opacity(0.62))
          .fixedSize(horizontal: false, vertical: true)
      } else {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
            if l.hasPrefix("- ") {
              let (speaker, timestamp, text) = parts(l)
              HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(timestamp)
                  .font(.system(size: 11.5))
                  .monospacedDigit()
                  .foregroundStyle(.white.opacity(0.5))
                  .frame(width: 46, alignment: .leading)
                Text(speaker)
                  .font(.system(size: 12.5, weight: .semibold))
                  .foregroundStyle(speaker == t("Meg") ? Palette.accent : .white.opacity(0.86))
                  .frame(width: 46, alignment: .leading)
                Text(text)
                  .font(.system(size: 13.5))
                  .foregroundStyle(.white.opacity(0.94))
                  .lineSpacing(3)
                  .textSelection(.enabled)
                  .fixedSize(horizontal: false, vertical: true)
                  .frame(maxWidth: .infinity, alignment: .leading)
              }
            } else {
              Text(l.hasSuffix(":") ? String(l.dropLast()) : l)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.62))
                .padding(.top, 6)
            }
          }
        }
        Text(t("Plukket ut på Macen. Replikkene står ordrett, hele utskriften følger under."))
          .font(.system(size: 11.5))
          .foregroundStyle(.white.opacity(0.46))
          .padding(.top, 2)
      }
    }
    .padding(.horizontal, Metrics.input)
    .padding(.vertical, 14)
  }
}

/// The lines: time, who and text.
struct MeetingLinesView: View {
  let lines: [MeetingLine]

  var body: some View {
    LazyVStack(alignment: .leading, spacing: 10) {
      ForEach(lines) { l in
        HStack(alignment: .firstTextBaseline, spacing: 10) {
          Text(Meetings.timestamp(l.t))
            .font(.system(size: 11.5))
            .monospacedDigit()
            .foregroundStyle(.white.opacity(0.5))
            .frame(width: 46, alignment: .leading)
          Text(l.speaker == "meg" ? t("Meg") : t("Andre"))
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(l.speaker == "meg" ? Palette.accent : .white.opacity(0.86))
            .frame(width: 46, alignment: .leading)
          Text(l.text)
            .font(.system(size: 13.5))
            .foregroundStyle(.white.opacity(0.94))
            .lineSpacing(3)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
    }
    .padding(.horizontal, Metrics.input)
    .padding(.vertical, 14)
  }
}
