#!/usr/bin/env bash
# OpenVision OC: uploads the checked .ipa to App Store Connect with the API key (decision 64).
#   upload.sh IPA
# Xcode 26's altool can exit 0 after a failure, so success is "UPLOAD SUCCEEDED" in its output, not
# its exit status. An ITMS error means App Store Connect itself refused the build, which another
# upload tool wouldn't change: stop and read it. Any other failure is altool's; if it repeats, try
# altool --upload-package before anything else.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

ipa=${1:?usage: upload.sh IPA}
: "${BUILD_NUMBER:?}"
log="$WORK/altool.log"
mkdir -p "$WORK"
status=0
API_PRIVATE_KEYS_DIR="$KEYS_DIR" xcrun altool --upload-app --file "$ipa" --type ios \
  --apiKey "$(key_id)" --apiIssuer "$(issuer_id)" > "$log" 2>&1 || status=$?
cat "$log"

if grep -Eq 'UPLOAD SUCCEEDED|No errors uploading' "$log"; then
  echo "ok: App Store Connect accepted build $BUILD_NUMBER (altool exited $status). TestFlight shows it once Apple has processed it."
  exit 0
fi
if grep -Eq 'ITMS-[0-9]+|\(-19[0-9]{3}\)' "$log"; then
  fail "App Store Connect refused build $BUILD_NUMBER: read the ITMS lines above. Another upload tool won't change that."
fi
fail "altool didn't upload build $BUILD_NUMBER (it exited $status). If this repeats, try xcrun altool --upload-package (decision 64)."
