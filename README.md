# Fonem

Dictation that stays on your Mac. Hold a key, speak, let go: Fonem turns what
you say into clean text in any app. Free, open source, no account, and fully
local. Your voice never leaves the Mac.

Website: https://fonem.app

## Requirements

- A Mac with Apple Silicon (M1 or later)
- macOS 15 (Sequoia) or later. Smart cleanup needs macOS 26, where Apple's
  on-device language model arrived
- About 1 GB of free space for the speech model
- Xcode Command Line Tools (the full Xcode app is not needed)

## Install

Open Terminal (⌘ Space, type Terminal, press Return), paste this line and
press Return:

```sh
curl -fsSL https://fonem.app/install.sh | zsh
```

It downloads the latest [release](https://github.com/thirmoen-coder/fonem/releases/latest),
checks its checksum and signature, puts Fonem in Applications and opens it.
Fonem then walks you through microphone and Accessibility access and downloads
the speech model once. Fonem tells you when there is
a new version, and updates with one click. You can read what
the line does in [install.sh](install.sh).

Fonem is not yet notarized by Apple. Installed this way, macOS opens it without
a warning. A Fonem.zip downloaded in a browser would get the "could not verify"
warning instead.

## Install from source

1. Install the Command Line Tools if you do not have them. macOS shows a small
   installer window; it takes a few minutes.

   ```sh
   xcode-select --install
   ```

2. Get the code.

   ```sh
   git clone https://github.com/thirmoen-coder/fonem.git
   cd fonem
   ```

3. Build Fonem and put it in Applications.

   ```sh
   zsh build.sh installer
   ```

4. Open Fonem from Applications. It walks you through microphone and
   Accessibility access, then downloads the speech model once.

Because you build the app on your own Mac, macOS opens it without the
"could not verify" warning.

### If the build fails

- **`no such module 'FoundationModels'`** or **Command Line Tools are too old**:
  the tools on your Mac are from before macOS 26, and `xcode-select --install`
  does not update tools that are already installed. Update them in System
  Settings → General → Software Update, or reinstall them:

  ```sh
  sudo rm -rf /Library/Developer/CommandLineTools
  xcode-select --install
  ```

  Then run `zsh build.sh installer` again. `xcrun --show-sdk-version` should
  say 26 or higher. `build.sh` picks a newer set of tools by itself when one is
  installed next to an old Xcode, and with Xcode you can also update it in the
  App Store.
- **Fonem needs macOS 15**: update macOS first.

### Updating

```sh
cd fonem
git pull
zsh build.sh installer
```

Your dictionary, snippets and history stay where they are. A self-built app
gets a new local signature on every build, so macOS may ask you to allow
Accessibility again after an update: open System Settings → Privacy &
Security → Accessibility, remove Fonem with the minus button and add it again.

## Build options

| Command | Result |
| --- | --- |
| `zsh build.sh installer` | Builds the app and installs it in `/Applications` |
| `zsh build.sh app` | Builds only the app, in `build/` |
| `zsh build.sh` | Builds the app and a `Fonem.dmg` in `build/` |
| `zsh build-test.sh` | Builds the engine without windows, for quick tests |

Signing is chosen with `FONEM_SIGNER` (see the top of `build.sh`). Without a
certificate the app is signed ad hoc, which is all a local build needs.

## Tests

The app runs its own tests. `FONEM_DATA` points it at a scratch folder, so
your real data is never touched.

```sh
export FONEM_DATA="$(mktemp -d)"
APP=build/Fonem.app/Contents/MacOS/Fonem
$APP --test-logikk
$APP --test-rydding
$APP --test-avsnitt
FONEM_SPRAK=en $APP --test-sprak
```

`python3 Tools/l10n-lint.py` checks that every user-facing string in the
code has an English translation.

## Layout

| Path | Contents |
| --- | --- |
| `Sources/` | The source (Swift, SwiftUI and AppKit) |
| `Localization/en/` | The English translation, one `.strings` file per source file ([how it works](Localization/README.md)) |
| `Resources/` | Backgrounds and the voice activity model |
| `Frameworks/` | `whisper.framework` from whisper.cpp |
| `Tools/` | Build tools: icon, DMG background, language check |

The code, comments and build tools are in English. The user interface is
written in Norwegian in the source, inside `t("…")`, and translated to English
in `Localization/en/`, so both languages ship in the same app. Norwegian word
lists, test sentences and voice commands stay in Norwegian because they are
data the app works on.

## License

Fonem is released under the [MIT License](LICENSE). It builds on whisper.cpp,
Silero VAD and other open-source work; their notices are in
[NOTICE.md](NOTICE.md).
