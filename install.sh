#!/bin/zsh
# Installs Fonem, free dictation that stays on your Mac: https://fonem.app
#
#   curl -fsSL https://fonem.app/install.sh | zsh
#
# Downloads the latest Fonem from GitHub Releases (built from the open source
# code at https://github.com/thirmoen-coder/fonem), checks the checksum and the
# signature, puts it in Applications and opens it. Run it again to update; your
# dictionary, snippets and history are kept.
#
# fonem.app keeps a count of downloads: how many, per day and per country. No IP
# addresses and nothing about you. To leave a Mac out of the count:
#   mkdir -p ~/.config/fonem && touch ~/.config/fonem/dont-count
set -euo pipefail

ADRESSE="${FONEM_ADRESSE:-https://fonem.app/download/app}"
SUM="${FONEM_SUM:-https://github.com/thirmoen-coder/fonem/releases/latest/download/Fonem.zip.sha256}"
MAL="${FONEM_MAL:-/Applications}"

feil() {
  print -u2 ""
  print -u2 "✗ $1"
  [[ -n "${2:-}" ]] && print -u2 "  $2"
  exit 1
}

print "Installing Fonem"

[[ "$(uname -m)" == "arm64" ]] || feil "Fonem needs a Mac with Apple Silicon (M1 or later)."
MACOS="$(sw_vers -productVersion)"
(( ${MACOS%%.*} >= 15 )) || feil "Fonem needs macOS 15 or later. This Mac has macOS $MACOS." \
  "Update macOS in System Settings → General → Software Update, then paste the line again."

# New install, update, or not to be counted (a build machine, or a Mac that has opted out).
TYPE="new"
[[ -d "$MAL/Fonem.app" || -d "$HOME/Applications/Fonem.app" || -d "$HOME/Library/Application Support/Fonem" ]] && TYPE="update"
[[ -n "${CI:-}" || -n "${FONEM_DONT_COUNT:-}" || -e "$HOME/.config/fonem/dont-count" ]] && TYPE="uncounted"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

print "▸ Downloading"
curl -fL --progress-bar -A "FonemInstaller/2 ($TYPE)" "$ADRESSE" -o "$TMP/Fonem.zip" \
  || feil "The download failed." "Check your internet connection and paste the line again."
curl -fsSL "$SUM" -o "$TMP/Fonem.zip.sha256" \
  || feil "Could not fetch the checksum." "Check your internet connection and paste the line again."
FORVENTET="$(awk '{print $1}' "$TMP/Fonem.zip.sha256")"
FAKTISK="$(shasum -a 256 "$TMP/Fonem.zip" | awk '{print $1}')"
[[ -n "$FORVENTET" && "$FORVENTET" == "$FAKTISK" ]] \
  || feil "The download was damaged (the checksum does not match)." "Paste the line again."

print "▸ Checking"
ditto -x -k "$TMP/Fonem.zip" "$TMP/ut" || feil "Could not unpack the download." "Paste the line again."
[[ -d "$TMP/ut/Fonem.app" ]] || feil "The download did not contain Fonem.app." "Paste the line again."
codesign --verify --deep --strict "$TMP/ut/Fonem.app" 2>/dev/null \
  || feil "The app's signature did not check out." "Paste the line again."

# Quit a running Fonem before it is replaced.
if [[ "$MAL" == "/Applications" ]] && pgrep -x Fonem >/dev/null; then
  print "▸ Quitting the Fonem that is running"
  osascript -e 'quit app "Fonem"' >/dev/null 2>&1 || true
  for i in {1..40}; do pgrep -x Fonem >/dev/null || break; sleep 0.25; done
fi

# Without permission to write to /Applications, use the Applications folder in your home folder.
if [[ ! -w "$MAL" ]]; then
  MAL="$HOME/Applications"
  mkdir -p "$MAL"
fi

print "▸ Putting Fonem in $MAL"
rm -rf "$MAL/Fonem.app" 2>/dev/null \
  || feil "Could not replace the old Fonem in $MAL." "Drag Fonem from Applications to the Trash, then paste the line again."
ditto "$TMP/ut/Fonem.app" "$MAL/Fonem.app" || feil "Could not copy Fonem to $MAL."

[[ -n "${FONEM_IKKE_APNE:-}" ]] || open "$MAL/Fonem.app"
print ""
print "✓ Fonem is installed. It opens now and walks you through the rest."
