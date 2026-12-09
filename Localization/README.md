# Translating Fonem

Fonem's code is in English, but its user interface is written in Norwegian first. Every string the user can see is a Norwegian literal wrapped in `t("…")`. In Norwegian the text is shown as written. In English it is looked up in `en.strings`, which `build.sh` builds from the fragments in `Localization/en/*.strings` (one fragment per Swift file, plus `Shared.strings` for words shared by many files).

```swift
Text(t("Ordbok"))                         // key: "Ordbok"
Text(t("\(total) ord i dag"))             // key: "{1} ord i dag"
```

```
"Ordbok" = "Dictionary";
"{1} ord i dag" = "{1} {1|word|words} today";
```

## How keys are formed

The key is the Norwegian literal with every `\( … )` replaced by `{1}`, `{2}` … in order. Escapes in the fragment files are `\"`, `\n` and `\\`.

A translation may reorder placeholders, and may pick a form by number: `{1|word|words}` gives `word` when value 1 equals 1 and `words` otherwise.

## Rules for the code

1. **The Norwegian text never changes.** Wrap it, do not reword it. Norwegian output must stay byte for byte what it was.
2. `t()` takes exactly one string literal. `t(variable)` does not compile, on purpose. For a value chosen at run time, write a `switch` with one literal per case.
3. Keep a sentence in one `t()`. Do not glue translated fragments together; put the values in with `\( … )` instead. A nested `t()` inside an interpolation is fine.
4. A ternary between two literals gets a `t()` on each: `isOn ? t("På") : t("Av")`.
5. SwiftUI: `Text(t("…"))`, `Button(t("…"))`, `Label(t("…"), systemImage: …)`, `.help(t("…"))`, `.accessibilityLabel(t("…"))`, `TextField(t("…"), …)` and so on. `Text(String)` shows the text verbatim. Where the literal contains Markdown (`**bold**`, links) and was rendered through a `LocalizedStringKey`, write `Text(LocalizedStringKey(t("…")))`.
6. `Text("… \(x, specifier: "%.1f")")` becomes `Text(t("… \(String(format: "%.1f", x))"))`.
7. Dates and numbers use `Localization.locale`, never a fixed `Locale(identifier: "nb_NO")`. A hard-coded Norwegian date pattern stays for Norwegian and gets a localized template for English: `Localization.isNorwegian ? fixed : template`.
8. **Do not wrap**: `log(…)` and `print(…)` messages, identifiers, raw values, JSON keys, file names, SF Symbol names, command-line flags, anything stored on disk or compared with stored data (`"meg"`, `"andre"`), prompts for the language model, and the word lists and rules that process dictated text (`Cleanup.swift`, `Paragraphs.swift`, `Paster.swift`, `Polish.swift`, `LanguageBlend.swift`). A string that looks Norwegian but must stay can be marked with a trailing `// lang: ok`.
9. Never compare, store or branch on a translated string.

## Checking

```sh
python3 Tools/l10n-lint.py                  # every key has a translation, placeholders match, nothing unused
python3 Tools/l10n-lint.py Sources/X.swift  # only the keys in these files
python3 Tools/l10n-lint.py --untranslated   # Norwegian-looking strings that are not inside t("…")
```

`FONEM_SPRAK=en` (or `nb`) forces the language for one run.

## English style

US English. Sentence case for titles, labels and buttons (“Open at login”, not “Open At Login”), except standard macOS menu commands (“Select All”, “Hide Others”). Short and plain, the way Apple writes: no exclamation marks, no “please”, no “simply”. Curly apostrophes and quotes (’ “ ”); Norwegian «…» becomes “…”. An ellipsis has no space before it (“Settings…”). Keep symbols and key names as they are (fn, ⌥, ⌃, 🌐, esc).

Use the names macOS uses in English: System Settings, Privacy & Security, Accessibility, Input Monitoring, Microphone, Applications, menu bar, Login Items, “Press 🌐 key to”, “Do Nothing”, “Show Emoji & Symbols”.

## Glossary

| Norwegian | English |
| --- | --- |
| diktering, diktere | dictation, dictate |
| hurtigtast | shortcut |
| snarvei (tekst som utvides) | snippet |
| ordbok | dictionary |
| feilhøring | mishearing |
| pillen | the pill |
| møtenotat, møter | meeting notes, meetings |
| hovedpunkter, utskrift | key points, transcript |
| Meg, Andre | Me, Others |
| innsikt | insights |
| hjem, innstillinger | home, settings |
| rydding, rydde | cleanup, clean up |
| Av, Lett, Smart (rydding) | Off, Light, Smart |
| talemodell | speech model |
| språkmodell | language model |
| fyllord | filler words |
| talekommandoer | voice commands |
| avsnitt | paragraphs |
| opptak | recording |
| håndfri | hands-free |
| notatblokk | notepad |
| finpuss | polish |
| kommandomodus | command mode |
| historikk | history |
| stil: formell, uformell, veldig uformell | style: formal, casual, very casual |
| personlig, jobb, e-post, annet (apptyper) | personal, work, email, other |
| lim inn, innliming | paste, pasting |
| tillatelser | permissions |
| lastes ned, hentes | downloading |
| eksperimentelt | experimental |
| bakgrunn | background |
| lyder, lydstyrke | sounds, volume |
| engelske ord i norsk tale | English words in Norwegian speech |
| flerspråklig modell | multilingual model |
| emojivelgeren | the emoji picker |
| samtale | call |
