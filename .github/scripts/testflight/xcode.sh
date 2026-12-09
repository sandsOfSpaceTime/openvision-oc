#!/usr/bin/env bash
# OpenVision OC: testflight.yml's archive and export (decisions 58 to 60).
#   xcode.sh archive  Release, for any iOS device. Cloud signing signs it with the imported
#                     development identity and lets Xcode fetch the development profile with the
#                     API key; manual signing uses the distribution identity and App Store profile.
#   xcode.sh export   the App Store Connect .ipa, re-signed by Apple's cloud-managed distribution
#                     certificate (cloud) or the imported distribution certificate (manual). Sets
#                     IPA for the steps after it.
# The build number is BUILD_NUMBER (run number and attempt, decision 60), and Info.plist's OCCommit
# is COMMIT, so Settings → About shows both.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

: "${SIGNING:?}" "${BUILD_NUMBER:?}" "${COMMIT:?}" "${BUNDLE_ID:?}"

archive() {
  # The xcode-project action only warns when Package.resolved is missing and lets packages
  # resolve freely; an upload never builds with floating versions (CLAUDE.md).
  [ "${PACKAGE_RESOLUTION_FLAGS:-}" = -disableAutomaticPackageResolution ] ||
    fail "Package.resolved isn't committed, so packages would resolve freely. No upload without the pins."
  # mlx-swift ships a build plugin and mlx-swift-lm uses macros: the two -skip flags, as in ci.yml.
  local args=(
    archive
    -project OpenVision.xcodeproj
    -scheme OpenVision
    -configuration Release
    -destination 'generic/platform=iOS'
    -archivePath "$ARCHIVE"
    -clonedSourcePackagesDirPath .spm
    -derivedDataPath "$WORK/DerivedData"
    -skipPackagePluginValidation
    -skipMacroValidation
    -disableAutomaticPackageResolution
  )
  if [ "$SIGNING" = cloud ]; then
    args+=(
      -allowProvisioningUpdates
      -authenticationKeyPath "$(key_path)"
      -authenticationKeyID "$(key_id)"
      -authenticationKeyIssuerID "$(issuer_id)"
    )
  else
    # Manual signing for the app target only. SwiftPM's targets refuse a provisioning profile, so
    # each setting names a variable that only the app's WRAPPER_EXTENSION ("app") defines, as in
    # ci.yml's simulator tests. Package targets get no identity and stay unsigned. The single
    # quotes keep bash from expanding the $(...) build-setting references.
    # shellcheck disable=SC2016 # xcodebuild expands them, not bash
    args+=(
      'CODE_SIGN_STYLE=$(OC_SIGN_STYLE_$(WRAPPER_EXTENSION))'
      OC_SIGN_STYLE_app=Manual
      'CODE_SIGN_IDENTITY=$(OC_SIGN_IDENTITY_$(WRAPPER_EXTENSION))'
      'OC_SIGN_IDENTITY_app=Apple Distribution'
      'PROVISIONING_PROFILE_SPECIFIER=$(OC_PROFILE_$(WRAPPER_EXTENSION))'
      "OC_PROFILE_app=$(<"$WORK/profile.uuid")"
    )
  fi
  # The team also comes from Config.xcconfig; on the command line it can't be shadowed.
  args+=(
    "DEVELOPMENT_TEAM=$(team_id)"
    "CURRENT_PROJECT_VERSION=$BUILD_NUMBER"
    "OC_COMMIT=$COMMIT"
  )
  xcodebuild "${args[@]}" | xcbeautify --renderer github-actions
  echo "ok: archived build $BUILD_NUMBER"
}

export_ipa() {
  local options="$WORK/ExportOptions.plist" style=automatic extra=""
  if [ "$SIGNING" = manual ]; then
    style=manual
    extra="  <key>signingCertificate</key>
  <string>Apple Distribution</string>
  <key>provisioningProfiles</key>
  <dict>
    <key>$BUNDLE_ID</key>
    <string>$(<"$WORK/profile.uuid")</string>
  </dict>"
  fi
  cat > "$options" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>method</key>
  <string>app-store-connect</string>
  <key>destination</key>
  <string>export</string>
  <key>teamID</key>
  <string>$(team_id)</string>
  <key>signingStyle</key>
  <string>$style</string>
  <key>uploadSymbols</key>
  <true/>
  <key>manageAppVersionAndBuildNumber</key>
  <false/>
$extra
</dict>
</plist>
PLIST
  plutil -lint "$options" > /dev/null || fail "ExportOptions.plist isn't a valid property list."

  local args=(
    -exportArchive
    -archivePath "$ARCHIVE"
    -exportPath "$EXPORT_DIR"
    -exportOptionsPlist "$options"
  )
  if [ "$SIGNING" = cloud ]; then
    args+=(
      -allowProvisioningUpdates
      -authenticationKeyPath "$(key_path)"
      -authenticationKeyID "$(key_id)"
      -authenticationKeyIssuerID "$(issuer_id)"
    )
  fi
  xcodebuild "${args[@]}" | xcbeautify --renderer github-actions

  local ipa="" candidate count=0
  for candidate in "$EXPORT_DIR"/*.ipa; do
    if [ -f "$candidate" ]; then ipa=$candidate; count=$((count + 1)); fi
  done
  [ "$count" -eq 1 ] || fail "The export made $count .ipa files, not 1."
  echo "IPA=$ipa" >> "$GITHUB_ENV"
  echo "ok: exported ${ipa##*/}"
}

case "${1:-}" in
  archive) archive ;;
  export) export_ipa ;;
  *) fail "usage: xcode.sh archive | export" ;;
esac
