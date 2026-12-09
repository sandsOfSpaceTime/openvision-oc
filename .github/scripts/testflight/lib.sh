# shellcheck shell=bash disable=SC2034 # sourced: the scripts that source it use its variables
# OpenVision OC: helpers for testflight.yml's scripts (docs/fork/DECISIONS.md, decisions 58 to 65).
# Sourced, not run. The scripts that source it run on macOS, so they keep to bash 3.2.

# Everything a run writes outside the checkout: the API key, the keychain, the archive, the .ipa
# and DerivedData. testflight.yml's last step deletes the folder, even after a failure.
WORK="${RUNNER_TEMP:?RUNNER_TEMP is not set}/testflight"
KEYS_DIR="$WORK/private_keys"
ARCHIVE="$WORK/OpenVision.xcarchive"
EXPORT_DIR="$WORK/export"

# clean VALUE: VALUE without whitespace or a byte-order mark, which a secret set from a file can
# carry.
clean() {
  local value=${1#$'\xEF\xBB\xBF'}
  printf '%s' "${value//[[:space:]]/}"
}

# fail MESSAGE: an error annotation, then exit 1.
fail() {
  printf '::error::%s\n' "$1"
  exit 1
}

# The App Store Connect API key, from the step's environment.
key_id() { clean "${ASC_KEY_ID:-}"; }
issuer_id() { clean "${ASC_ISSUER_ID:-}"; }
key_path() { printf '%s/AuthKey_%s.p8' "$KEYS_DIR" "$(key_id)"; }
team_id() { clean "${APPLE_TEAM_ID:-}"; }
