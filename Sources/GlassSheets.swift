import SwiftUI

@available(macOS 26.0, *)
struct GlassEntrySheets: ViewModifier {
  @ObservedObject var m: AppModel
  @ObservedObject var state: GlassState
  func body(content: Content) -> some View {
    content
      .alert(item: $state.removal) { action in
        Alert(
          title: Text(action.title),
          message: Text(action.message),
          primaryButton: .destructive(Text(action.confirm)) { action.perform(m, state: state) },
          secondaryButton: .cancel(Text(t("Avbryt"))))
      }
      .sheet(item: $state.editing, onDismiss: { state.cancelEdit() }) { row in
        EntryEditor(row: row, m: m, state: state)
      }
  }
}

@available(macOS 26.0, *)
private struct EntryEditor: View {
  let row: HistoryEntry
  @ObservedObject var m: AppModel
  @ObservedObject var state: GlassState
  @FocusState var focus: Bool
  var body: some View {
    let draft = state.isDraft(row)
    let height = state.window?.frame.height ?? 744
    let large = max(row.raw.count, row.text.count) > 150
    let editorHeight = large ? max(192, min(580, height - (row.hasAudio ? 296 : 246))) : 154
    VStack(alignment: .leading, spacing: 17) {
      HStack {
        Image(systemName: "pencil.line").font(.title2)
        Text(draft ? t("Rediger utkast") : t("Rediger diktering"))
          .font(.system(size: 20, weight: .semibold))
        Spacer()
        if draft { Text(t("Kun i minnet")).foregroundStyle(GlassInk.grey) }
        if m.rawShown.contains(row.id) { Text(t("Originalen beholdes")).foregroundStyle(GlassInk.grey) }
      }
      TextEditor(text: $state.revised).font(.system(size: 17)).lineSpacing(4)
        .scrollContentBackground(.hidden).padding(12).frame(height: editorHeight)
        .background(GlassInk.text.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
        .focused($focus).accessibilityLabel(draft ? t("Utkast") : t("Diktering"))
      if row.hasAudio { GlassAudioControl(row: row, state: state) }
      if let error = state.editingError { Text(error).foregroundStyle(GlassInk.accent) }
      HStack {
        Button(t("Bruk originaltekst")) {
          state.revised = row.raw
          focus = true
        }
        .disabled(row.raw.isEmpty).buttonStyle(GlassTactile()).foregroundStyle(GlassInk.accent)
        Spacer()
        Button(t("Avbryt")) { state.cancelEdit() }.keyboardShortcut(.cancelAction)
          .buttonStyle(GlassInkButton())
        Button {
          state.save(row, in: m)
        } label: {
          HStack(spacing: 8) {
            Text(t("Lagre"))
            Text("⌘↩").font(.system(size: 12)).opacity(0.8).accessibilityHidden(true)
          }
        }.keyboardShortcut(.return, modifiers: .command).buttonStyle(GlassInkButton(prominent: true))
          .disabled(state.revised.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }.padding(25).frame(width: large ? 670 : 548).background(GlassInk.paper).foregroundStyle(GlassInk.text)
      .onAppear { focus = true }
  }
}
