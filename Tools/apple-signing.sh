#!/bin/zsh
# Sourced by build.sh and release.sh. Only the profile name goes in the environment.

fonem_developer_id() {
  local requested="${FONEM_SIGNER:-}" entry fingerprint label
  local -a matches=()
  local identities
  identities="$(security find-identity -v -p codesigning)" || return 1
  for entry in "${(@f)identities}"; do
    [[ "$entry" == *'"Developer ID Application: '* ]] || continue
    fingerprint="$(awk '{print $2}' <<< "$entry")"
    label="$(cut -d '"' -f 2 <<< "$entry")"
    [[ "$fingerprint" =~ '^[[:xdigit:]]{40}$' ]] || continue
    if [[ -z "$requested" || "$requested" == "$label" || "${(U)requested}" == "${(U)fingerprint}" ]]; then
      matches+=("$fingerprint")
    fi
  done
  case ${#matches} in
    1) print -r -- "$matches[1]" ;;
    0) echo "✗ No matching Developer ID Application certificate with a private key. Check Xcode → Settings → Apple Accounts → Manage Certificates." >&2; return 1 ;;
    *) echo "✗ Multiple Developer ID Application certificates. Set FONEM_SIGNER to one certificate's SHA-1 fingerprint." >&2; return 1 ;;
  esac
}

fonem_check_profile() {
  [[ -n "${FONEM_NOTAR:-}" ]] || { echo "✗ FONEM_NOTAR must name a notarytool keychain profile." >&2; return 1; }
  xcrun --find stapler >/dev/null || return 1
  xcrun notarytool history --keychain-profile "$FONEM_NOTAR" --output-format json >/dev/null
}

fonem_verify_developer_id() {
  local requirement="anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf = H\"$2\""
  [[ "$1" != *.app ]] || requirement+=" and identifier \"app.fonem.Fonem\""
  codesign --verify --strict --deep -R="$requirement" "$1"
}

fonem_verify_ticket() {
  xcrun stapler validate "$1" || return 1
  if [[ "$1" == *.app ]]; then
    syspolicy_check distribution "$1"
  else
    spctl --assess --type open --context context:primary-signature --verbose=2 "$1"
  fi
}

fonem_verify_archive() (
  set -euo pipefail
  local work app
  work="$(mktemp -d)" || return 1
  trap 'rm -rf "$work"' EXIT
  ditto -x -k "$1" "$work" || return 1
  app="$work/Fonem.app"
  [[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" == "$3" ]] ||
    { echo "✗ Wrong version in $1." >&2; return 1; }
  fonem_verify_developer_id "$app/Contents/Frameworks/whisper.framework/Versions/A" "$2" || return 1
  fonem_verify_developer_id "$app" "$2" || return 1
  fonem_verify_ticket "$app"
)

# Apple accepts a ZIP for upload but the ticket belongs on the app inside it.
# A subshell keeps temp files and EXIT cleanup separate from the release keychain.
fonem_notarize() (
  set -euo pipefail
  local target="$1" upload="$1" work result submission
  work="$(mktemp -d)" || return 1
  trap 'rm -rf "$work"' EXIT
  if [[ "$target" == *.app ]]; then
    upload="$work/Fonem.zip"
    ditto -c -k --keepParent "$target" "$upload" || return 1
  fi
  echo "▸ Submitting $target to Apple"
  local rc=0
  xcrun notarytool submit "$upload" --keychain-profile "$FONEM_NOTAR" --wait \
    --output-format json > "$work/response.json" || rc=$?
  result="$(plutil -extract status raw -o - "$work/response.json" 2>/dev/null || true)"
  submission="$(plutil -extract id raw -o - "$work/response.json" 2>/dev/null || true)"
  echo "  Apple submission ${submission:-unknown} — ${result:-no status}"
  if (( rc != 0 )) || [[ "$result" != Accepted || -z "$submission" ]]; then
    echo "✗ Notarization did not succeed. Check the submission with xcrun notarytool log." >&2
    return 1
  fi
  xcrun stapler staple "$target" || return 1
  fonem_verify_ticket "$target"
)
