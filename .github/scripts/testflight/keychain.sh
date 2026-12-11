#!/usr/bin/env bash
# OpenVision OC: the signing identity for testflight.yml (decision 59).
#   keychain.sh install          imports the .p12 for $SIGNING into a temporary keychain: cloud
#                                signing archives with the development certificate, manual signing
#                                with the distribution certificate and the App Store profile
#   keychain.sh check-signer APP fails unless APP (an .app or an .xcarchive) was signed by that
#                                certificate
#   keychain.sh cleanup          deletes the keychain and the profiles and restores the search list
# xcodebuild, allowed to update provisioning, would quietly create an "Apple Development: Created
# via API" certificate if it couldn't find the imported identity, and the run would still pass.
# So install checks the identity is the one xcodebuild will see, and check-signer checks it is
# the one that signed. Nothing here prints a certificate's name, which carries the account
# holder's: identities are compared by SHA-1 fingerprint, and the name is masked when read.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

KEYCHAIN="$WORK/signing.keychain-db"
PROFILE_DIRS=(
  "$HOME/Library/MobileDevice/Provisioning Profiles"
  "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
)

# fingerprints [KEYCHAIN]: the SHA-1 of each valid code-signing identity, one per line. With no
# argument, of the keychains on the search list, which is where xcodebuild looks.
fingerprints() {
  security find-identity -v -p codesigning "$@" | awk '$1 ~ /^[0-9]+\)$/ { print $2 }'
}

install() {
  local p12 password kind
  case "${SIGNING:-}" in
    cloud)
      p12=${DEV_CERT_P12_BASE64:-} password=${DEV_CERT_PASSWORD:-} kind="Apple Development"
      if [ -z "$p12" ] || [ -z "$password" ]; then
        fail "DEV_CERT_P12_BASE64 or DEV_CERT_PASSWORD isn't set: make the development certificate as docs/fork/SIGNING.md, part A, says."
      fi
      ;;
    manual)
      p12=${DIST_CERT_P12_BASE64:-} password=${DIST_CERT_PASSWORD:-} kind="Apple Distribution"
      if [ -z "$p12" ] || [ -z "$password" ] || [ -z "${PROFILE_BASE64:-}" ]; then
        fail "Manual signing needs DIST_CERT_P12_BASE64, DIST_CERT_PASSWORD and PROFILE_BASE64 (docs/fork/SIGNING.md, part B)."
      fi
      ;;
    *) fail "SIGNING is '${SIGNING:-}', not cloud or manual." ;;
  esac

  umask 077
  mkdir -p "$WORK"
  printf '%s' "$p12" | tr -d '[:space:]' | base64 --decode > "$WORK/identity.p12" 2>/dev/null ||
    fail "The .p12 secret isn't valid base64."

  # A keychain with a random password, first on the search list, unlocked for the whole job.
  local keychain_password item
  keychain_password=$(openssl rand -hex 24)
  echo "::add-mask::$keychain_password"
  security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//' > "$WORK/search-list"
  security create-keychain -p "$keychain_password" "$KEYCHAIN"
  security set-keychain-settings -lut 21600 "$KEYCHAIN"
  security unlock-keychain -p "$keychain_password" "$KEYCHAIN"
  set -- "$KEYCHAIN"
  while IFS= read -r item; do
    if [ -n "$item" ]; then set -- "$@" "$item"; fi
  done < "$WORK/search-list"
  security list-keychains -d user -s "$@"

  if ! security import "$WORK/identity.p12" -k "$KEYCHAIN" -f pkcs12 -P "$password" \
      -T /usr/bin/codesign -T /usr/bin/security > /dev/null 2> "$WORK/import.log"; then
    sed 's/^/  /' "$WORK/import.log"
    fail "The keychain refused the .p12. The runner's macOS 26 reads OpenSSL 3's default .p12 as well as 3DES, so the likely cause is a DEV_CERT_PASSWORD that doesn't match the .p12, such as a password file that ended in a carriage return (docs/fork/SIGNING.md, Troubleshooting)."
  fi
  rm -f "$WORK/identity.p12" "$WORK/import.log"
  # Lets codesign use the key without a prompt. It prints the key's attributes, its name among
  # them, so its output goes nowhere.
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$keychain_password" \
    "$KEYCHAIN" > /dev/null 2>&1 ||
    fail "Couldn't let codesign use the imported key (security set-key-partition-list failed)."

  # Exactly one valid identity in the new keychain, of the kind this signing needs.
  local found count sha1 name holder
  found=$(fingerprints "$KEYCHAIN") || fail "security find-identity couldn't read the temporary keychain."
  count=$(printf '%s' "$found" | grep -c . || true)
  [ "$count" -eq 1 ] ||
    fail "The temporary keychain holds $count valid code-signing identities, not 1. With 0, the certificate has expired or been revoked, or its chain is incomplete (docs/fork/SIGNING.md, troubleshooting)."
  sha1=$found
  name=$(security find-identity -v -p codesigning "$KEYCHAIN" |
    awk -v sha1="$sha1" '$2 == sha1 { sub(/^[^"]*"/, ""); sub(/"[^"]*$/, ""); print }')
  if [ -n "$name" ]; then echo "::add-mask::$name"; fi
  holder=${name#*: }
  holder=${holder% (*}
  if [ -n "$holder" ]; then echo "::add-mask::$holder"; fi
  [[ $name == "$kind: "* ]] ||
    fail "The .p12 for $SIGNING signing holds a \"${name%%:*}\" certificate, not \"$kind\"."

  # The identity must also be on the search list, or xcodebuild would never see it.
  found=$(fingerprints)
  grep -qx "$sha1" <<< "$found" ||
    fail "The imported identity isn't on the keychain search list, so xcodebuild wouldn't use it."
  printf '%s\n' "$sha1" > "$WORK/identity.sha1"
  echo "ok: one valid $kind identity, on the keychain search list"

  if [ "$SIGNING" = manual ]; then install_profile "$sha1"; fi
}

# install_profile SHA1: installs PROFILE_BASE64 where Xcode looks, after checking it is an App
# Store profile for this app and team that includes the imported certificate.
install_profile() {
  local sha1=$1 uuid dir
  printf '%s' "$PROFILE_BASE64" | tr -d '[:space:]' | base64 --decode > "$WORK/profile.mobileprovision" 2>/dev/null ||
    fail "PROFILE_BASE64 isn't valid base64."
  security cms -D -i "$WORK/profile.mobileprovision" > "$WORK/profile.plist" 2>/dev/null ||
    fail "PROFILE_BASE64 isn't a provisioning profile."
  python3 - "$WORK/profile.plist" "$sha1" "${BUNDLE_ID:?}" "$(team_id)" "$WORK/profile.uuid" <<'PY'
import datetime, hashlib, plistlib, sys

path, sha1, bundle_id, team, uuid_path = sys.argv[1:6]
with open(path, "rb") as f:
    profile = plistlib.load(f)
entitlements = profile.get("Entitlements", {})
problems = []
if team not in profile.get("TeamIdentifier", []):
    problems.append("isn't for this team")
if entitlements.get("application-identifier") != f"{team}.{bundle_id}":
    problems.append(f"isn't for {bundle_id}")
if entitlements.get("get-task-allow") or "ProvisionedDevices" in profile:
    problems.append("isn't an App Store profile")
now = datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
if profile.get("ExpirationDate", now) <= now:
    problems.append("has expired")
certificates = [hashlib.sha1(c).hexdigest().upper() for c in profile.get("DeveloperCertificates", [])]
if sha1 not in certificates:
    problems.append("doesn't include the imported distribution certificate")
for problem in problems:
    print(f"::error::The provisioning profile {problem}.")
if problems:
    sys.exit(1)
with open(uuid_path, "w") as f:
    f.write(profile["UUID"])
PY
  uuid=$(<"$WORK/profile.uuid")
  for dir in "${PROFILE_DIRS[@]}"; do
    mkdir -p "$dir"
    cp "$WORK/profile.mobileprovision" "$dir/$uuid.mobileprovision"
  done
  echo "ok: the App Store profile is for $BUNDLE_ID and holds the imported certificate"
}

check_signer() {
  local target=${1:?usage: keychain.sh check-signer APP} app dir expected actual candidate
  app=$target
  if [[ $target == *.xcarchive ]]; then
    app=
    for candidate in "$target"/Products/Applications/*.app; do
      if [ -d "$candidate" ]; then app=$candidate; break; fi
    done
    [ -n "$app" ] || fail "The archive holds no app."
  fi
  [ -f "$WORK/identity.sha1" ] || fail "No imported identity to compare with: did install run?"
  expected=$(<"$WORK/identity.sha1")
  dir=$(mktemp -d "$WORK/signer.XXXXXX")
  codesign -d --extract-certificates="$dir/certificate" "$app" > /dev/null 2>&1 ||
    fail "Couldn't read the signature of ${app##*/}."
  [ -f "$dir/certificate0" ] || fail "${app##*/} has no signing certificate."
  actual=$(shasum -a 1 "$dir/certificate0" | awk '{ print toupper($1) }')
  rm -rf "$dir"
  [ "$actual" = "$expected" ] ||
    fail "${app##*/} wasn't signed by the imported certificate. Xcode may have created an \"Apple Development: Created via API\" certificate and signed with it: revoke that certificate in Certificates, Identifiers & Profiles, then find out why the imported identity wasn't used (docs/fork/SIGNING.md, troubleshooting)."
  echo "ok: ${app##*/} is signed by the imported certificate"
}

cleanup() {
  local item dir
  if [ -f "$WORK/search-list" ]; then
    set --
    while IFS= read -r item; do
      if [ -n "$item" ]; then set -- "$@" "$item"; fi
    done < "$WORK/search-list"
    security list-keychains -d user -s "$@" || true
  fi
  security delete-keychain "$KEYCHAIN" > /dev/null 2>&1 || true
  # The runner is new for each job, so every profile here came from this run.
  for dir in "${PROFILE_DIRS[@]}"; do
    rm -f "$dir"/*.mobileprovision "$dir"/*.provisionprofile
  done
  echo "Deleted the temporary keychain and the provisioning profiles."
}

case "${1:-}" in
  install) install ;;
  check-signer) check_signer "${2:-}" ;;
  cleanup) cleanup ;;
  *) fail "usage: keychain.sh install | check-signer APP | cleanup" ;;
esac
