#!/usr/bin/env bash
# OpenVision OC: checks the exported .ipa before it is uploaded (PLAN.md section 12, "What blocks a
# merge or an upload"; decisions 58 and 61 to 63). It prints one "ok:" or "::error::" line per
# check and fails if any check failed. It prints no secret and no certificate name.
#   check_ipa.sh IPA
# Environment: BUNDLE_ID, BUILD_NUMBER, COMMIT and SIGNING. With manual signing it also checks the
# app was signed by the imported certificate (keychain.sh check-signer).
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../.." && pwd)
ipa=${1:?usage: check_ipa.sh IPA}
: "${BUNDLE_ID:?}" "${BUILD_NUMBER:?}" "${COMMIT:?}" "${SIGNING:?}"

failures=0
ok() { printf 'ok: %s\n' "$1"; }
problem() { printf '::error::%s\n' "$1"; failures=$((failures + 1)); }
abort() { printf '::error::%s\n' "$1"; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unzip -q "$ipa" -d "$work/ipa"
app=""
for candidate in "$work"/ipa/Payload/*.app; do
  if [ -d "$candidate" ]; then app=$candidate; fi
done
[ -n "$app" ] || abort "The .ipa holds no app."
plutil -convert json -o "$work/info.json" "$app/Info.plist" 2> /dev/null ||
  abort "The app's Info.plist can't be read."
info() { jq -r "$1" "$work/info.json"; }
exe=$(info '.CFBundleExecutable')
version=$(info '.CFBundleShortVersionString')
if [ -n "${GITHUB_ENV:-}" ]; then echo "VERSION=$version" >> "$GITHUB_ENV"; fi
echo "Checking ${app##*/} $version ($BUILD_NUMBER)"

# expect NAME FILTER VALUE: the Info.plist value FILTER selects is VALUE.
expect() {
  local actual
  actual=$(info "$2")
  if [ "$actual" = "$3" ]; then ok "$1"; else problem "$1: expected $3, found $actual"; fi
}

# 1. Which app, which build.
expect "the bundle id is $BUNDLE_ID" '.CFBundleIdentifier' "$BUNDLE_ID"
expect "the build number is $BUILD_NUMBER" '.CFBundleVersion' "$BUILD_NUMBER"
expect "the commit is $COMMIT" '.OCCommit' "$COMMIT"

# 2. Only https:// and wss:// (PLAN.md section 10).
ats=" $(info '(.NSAppTransportSecurity // {}) | keys | join(" ")') "
ats_ok=1
for key in NSAllowsArbitraryLoads NSAllowsArbitraryLoadsInWebContent NSAllowsArbitraryLoadsForMedia \
    NSAllowsLocalNetworking NSExceptionDomains; do
  case "$ats" in
    *" $key "*) problem "App Transport Security sets $key: only https:// and wss:// are allowed"; ats_ok=0 ;;
  esac
done
if [ "$ats_ok" -eq 1 ]; then ok "no App Transport Security exception, NSAllowsArbitraryLoads included"; fi

# 3. Nothing to Meta.
expect "MWDAT > Analytics > OptOut is YES" '.MWDAT.Analytics.OptOut' true
if [ "$(info '(.MWDAT // {}) | has("CrashReporting")')" = true ]; then
  expect "MWDAT > CrashReporting > OptOut is YES" '.MWDAT.CrashReporting.OptOut' true
fi

# 4. Export compliance (decision 61) and background modes (decision 62).
expect "ITSAppUsesNonExemptEncryption is NO" '.ITSAppUsesNonExemptEncryption' false
if [ "$(info '(.UIBackgroundModes // []) | index("processing") != null')" = true ] &&
    [ "$(info '(.BGTaskSchedulerPermittedIdentifiers // []) | length')" = 0 ]; then
  problem "UIBackgroundModes has processing but no BGTaskSchedulerPermittedIdentifiers (ITMS-90771)"
else
  ok "no background mode needs BGTaskSchedulerPermittedIdentifiers"
fi

# 5. The privacy manifest covers the required-reason APIs the app binary uses (decision 63).
# Apple's scan reads a binary's imported symbols and Objective-C method names; so does this.
categories="FileTimestamp SystemBootTime DiskSpace ActiveKeyboards UserDefaults"
# shellcheck disable=SC2016 # NSUserDefaults's class symbol holds a literal $
symbols_for() {
  case $1 in
    FileTimestamp) echo "_stat _fstat _fstatat _lstat _getattrlist _getattrlistbulk _fgetattrlist _getattrlistat _NSFileCreationDate _NSFileModificationDate _NSURLContentModificationDateKey _NSURLCreationDateKey" ;;
    SystemBootTime) echo "_mach_absolute_time" ;;
    DiskSpace) echo "_statfs _statvfs _fstatfs _fstatvfs _NSFileSystemFreeSize _NSFileSystemSize _NSURLVolumeAvailableCapacityKey _NSURLVolumeAvailableCapacityForImportantUsageKey _NSURLVolumeAvailableCapacityForOpportunisticUsageKey _NSURLVolumeTotalCapacityKey" ;;
    UserDefaults) echo '_OBJC_CLASS_$_NSUserDefaults' ;;
  esac
}
methods_for() {
  case $1 in
    FileTimestamp) echo "fileModificationDate fileCreationDate" ;;
    SystemBootTime) echo "systemUptime" ;;
    ActiveKeyboards) echo "activeInputModes" ;;
  esac
}
# uses BINARY: the categories BINARY uses, space-separated.
uses() {
  local imports methods category name used=""
  imports=$(nm -u -j "$1" 2> /dev/null || true)
  methods=$(otool -v -s __TEXT __objc_methname "$1" 2> /dev/null || true)
  for category in $categories; do
    for name in $(symbols_for "$category"); do
      if grep -qxF "$name" <<< "$imports"; then used="$used $category"; continue 2; fi
    done
    for name in $(methods_for "$category"); do
      if grep -qwF "$name" <<< "$methods"; then used="$used $category"; continue 2; fi
    done
  done
  echo "${used# }"
}

manifest="$app/PrivacyInfo.xcprivacy"
if [ -f "$manifest" ] && plutil -convert json -o "$work/privacy.json" "$manifest" 2> /dev/null; then
  declared=" $(jq -r '[(.NSPrivacyAccessedAPITypes // [])[]
    | select((.NSPrivacyAccessedAPITypeReasons // []) | length > 0)
    | .NSPrivacyAccessedAPIType | sub("^NSPrivacyAccessedAPICategory"; "")] | join(" ")' "$work/privacy.json") "
  ok "PrivacyInfo.xcprivacy is in the app and declares:${declared% }"
  used=$(uses "$app/$exe")
  privacy_ok=1
  for category in $used; do
    case "$declared" in
      *" $category "*) ;;
      *) problem "the app binary uses $category APIs, which PrivacyInfo.xcprivacy doesn't declare (ITMS-91053)"; privacy_ok=0 ;;
    esac
  done
  if [ "$privacy_ok" -eq 1 ]; then ok "the app binary's required-reason APIs are all declared: ${used:-none}"; fi
else
  problem "PrivacyInfo.xcprivacy is missing from the app, or isn't a property list"
fi
# Frameworks bring their own manifests, which only their makers can fix: reported, not failed.
for framework in "$app"/Frameworks/*.framework; do
  if [ ! -d "$framework" ]; then continue; fi
  name=${framework##*/}
  binary=$(plutil -extract CFBundleExecutable raw -o - "$framework/Info.plist" 2> /dev/null || echo "${name%.framework}")
  used=$(uses "$framework/$binary")
  if [ -n "$used" ] && [ ! -f "$framework/PrivacyInfo.xcprivacy" ]; then
    printf '::notice::%s uses %s APIs and has no privacy manifest of its own.\n' "$name" "$used"
  fi
done

# 6. No mock glasses in a build for the phone (PLAN.md section 12).
mock_ok=1
found=$(find "$app" -iname '*MWDATMockDevice*')
if [ -n "$found" ]; then problem "MWDATMockDevice is in the app"; mock_ok=0; fi
while IFS= read -r -d '' file; do
  links=$(otool -L "$file" 2> /dev/null || true)
  if grep -q MWDATMockDevice <<< "$links"; then
    problem "${file#"$app"/} links MWDATMockDevice"
    mock_ok=0
  fi
done < <(find "$app" -type f -perm -0100 -print0)
if grep -qa MWDATMockDevice "$app/$exe"; then problem "the app binary names MWDATMockDevice"; mock_ok=0; fi
if [ "$mock_ok" -eq 1 ]; then ok "MWDATMockDevice is neither in the app nor linked"; fi

# 7. No default URL, token or key compiled in (PLAN.md section 10). The .ipa holds only the
# binary, so this reads the Config.swift that was compiled; it prints no value.
config="$root/OpenVision/Config/Config.swift"
if [ ! -f "$config" ]; then
  problem "OpenVision/Config/Config.swift, the copy that was compiled, is missing"
else
  config_ok=1
  while IFS= read -r line; do
    name=$(sed -E 's/.*static let (default[A-Za-z0-9_]*).*/\1/' <<< "$line")
    if ! grep -Eq '=[[:space:]]*""[[:space:]]*(//.*)?$' <<< "$line"; then
      problem "Config.swift: $name isn't empty"
      config_ok=0
    fi
  done < <(grep -E 'static let default' "$config" | tr -d '\r')
  while IFS= read -r match; do
    number=${match%%:*}
    literal=${match#*:}
    literal=${literal#\"}
    literal=${literal%\"}
    if [[ $literal == *://* ]] ||
        { [[ $literal =~ ^[A-Za-z0-9_+/=.-]{20,}$ ]] && [[ $literal =~ [0-9] ]] && [[ $literal =~ [A-Za-z] ]]; }; then
      problem "Config.swift, line $number: a URL or a token-shaped string"
      config_ok=0
    fi
  done < <(grep -noE '"[^"]*"' "$config" | tr -d '\r')
  if [ "$config_ok" -eq 1 ]; then ok "Config.swift holds no default URL, token or key"; fi
fi

# 8. The signature verifies, and carries the entitlements the app asks for.
if codesign --verify --deep --strict "$app" 2> "$work/verify.log"; then
  ok "the signature verifies (codesign --verify --deep --strict)"
else
  problem "the signature doesn't verify: $(tr '\n' ' ' < "$work/verify.log" | cut -c 1-300)"
fi
if codesign -d --entitlements - --xml "$app" > "$work/signed.plist" 2> /dev/null &&
    plutil -convert json -o "$work/signed.json" "$work/signed.plist" 2> /dev/null; then
  plutil -convert json -o "$work/expected.json" "$root/OpenVision/OpenVision.entitlements"
  missing=$(jq -r --slurpfile signed "$work/signed.json" \
    'to_entries[] | select($signed[0][.key] != .value) | .key' "$work/expected.json")
  if [ -z "$missing" ]; then
    ok "the signature carries every entitlement in OpenVision.entitlements"
  else
    for key in $missing; do problem "the signature lacks the entitlement $key, or gives it another value"; done
  fi
  if [ "$(jq -r '.["get-task-allow"] // false' "$work/signed.json")" = false ]; then
    ok "get-task-allow is off: a distribution signature"
  else
    problem "get-task-allow is on: the app is signed for development, not distribution"
  fi
else
  problem "the app's signed entitlements can't be read"
fi
if [ "$SIGNING" = manual ]; then
  bash "$here/keychain.sh" check-signer "$app" || failures=$((failures + 1))
fi

if [ "$failures" -ne 0 ]; then
  printf '%d check(s) failed, so nothing is uploaded.\n' "$failures"
  exit 1
fi
echo "Every check passed."
