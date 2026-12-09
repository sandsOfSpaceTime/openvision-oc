#!/usr/bin/env bash
# OpenVision OC: testflight.yml's "Write the API key and the config files" step (decisions 58, 65).
#  - The App Store Connect API key goes to $RUNNER_TEMP/testflight/private_keys/AuthKey_<id>.p8,
#    where xcodebuild (-authenticationKeyPath) and altool (API_PRIVATE_KEYS_DIR) find it.
#  - Config.xcconfig is Config.xcconfig.example, which holds the bundle id, with the team id and
#    Meta's app id and client token filled in. Until META_APP_ID and META_CLIENT_TOKEN are set, it
#    gets the values for the glasses' Developer Mode: app id 0 and no client token.
#  - Config.swift is Config.swift.example, which has no default URL, token or key (PLAN.md
#    section 10); check_ipa.sh checks the copy that was compiled.
# It prints no secret. Each value is masked before anything could print it, and checked only for
# its shape; the values go into files through shell variables, never on a command line.
set -euo pipefail
. "$(dirname "$0")/lib.sh"

key=$(key_id)
issuer=$(issuer_id)
team=$(team_id)
meta_id=$(clean "${META_APP_ID:-}")
meta_token=$(clean "${META_CLIENT_TOKEN:-}")
for value in "$key" "$issuer" "$team" "$meta_id" "$meta_token"; do
  if [ -n "$value" ]; then echo "::add-mask::$value"; fi
done

[[ $key =~ ^[A-Z0-9]{10}$ ]] ||
  fail "ASC_KEY_ID isn't set, or isn't a 10-character key id (docs/fork/SIGNING.md)."
[[ $issuer =~ ^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$ ]] ||
  fail "ASC_ISSUER_ID isn't set, or isn't an issuer id (a UUID)."
[[ $team =~ ^[A-Z0-9]{10}$ ]] ||
  fail "APPLE_TEAM_ID isn't set, or isn't a 10-character team id."

if [ -z "$meta_id" ] && [ -z "$meta_token" ]; then
  meta_id=0
  echo "Meta: the glasses' Developer Mode (app id 0, no client token) until META_APP_ID and META_CLIENT_TOKEN are set."
elif [ -n "$meta_id" ] && [ -n "$meta_token" ]; then
  [[ $meta_id =~ ^[0-9]+$ ]] || fail "META_APP_ID isn't a number."
  [[ $meta_token == "AR|$meta_id|"* && ${meta_token#"AR|$meta_id|"} =~ ^[A-Za-z0-9]+$ ]] ||
    fail "META_CLIENT_TOKEN isn't in the form AR|<META_APP_ID>|<token>."
  echo "Meta: the app id and client token from the testflight environment."
else
  fail "Set both META_APP_ID and META_CLIENT_TOKEN, or neither for Developer Mode."
fi

# The API key, as Apple's .p8 file: one PEM block, LF line endings.
p8=${ASC_KEY_P8:-}
p8=${p8#$'\xEF\xBB\xBF'}
p8=${p8//$'\r'/}
[[ $p8 == *"BEGIN PRIVATE KEY"*"END PRIVATE KEY"* ]] ||
  fail "ASC_KEY_P8 isn't the contents of the AuthKey .p8 file."
umask 077
mkdir -p "$KEYS_DIR"
printf '%s\n' "$p8" > "$(key_path)"
openssl pkey -noout -in "$(key_path)" 2>/dev/null || fail "ASC_KEY_P8 isn't a readable private key."
echo "ok: the API key is in place"

# Config.xcconfig: the example, line by line, with three values replaced.
team_lines=0 app_id_lines=0 token_lines=0
while IFS= read -r line || [ -n "$line" ]; do
  line=${line%$'\r'}
  case "$line" in
    "DEVELOPMENT_TEAM = "*) line="DEVELOPMENT_TEAM = $team"; team_lines=$((team_lines + 1)) ;;
    "META_APP_ID = "*) line="META_APP_ID = $meta_id"; app_id_lines=$((app_id_lines + 1)) ;;
    "CLIENT_TOKEN = "*) line="CLIENT_TOKEN = $meta_token"; token_lines=$((token_lines + 1)) ;;
  esac
  printf '%s\n' "$line"
done < Config.xcconfig.example > Config.xcconfig
[ "$team_lines$app_id_lines$token_lines" = 111 ] ||
  fail "Config.xcconfig.example needs exactly one DEVELOPMENT_TEAM, META_APP_ID and CLIENT_TOKEN line."

bundle_id=$(sed -n 's/^PRODUCT_BUNDLE_IDENTIFIER = //p' Config.xcconfig | tr -d '\r')
[[ $bundle_id =~ ^[a-z0-9]+(\.[a-z0-9-]+)+$ ]] ||
  fail "Config.xcconfig.example has no PRODUCT_BUNDLE_IDENTIFIER line with a bundle id."
echo "BUNDLE_ID=$bundle_id" >> "$GITHUB_ENV"
echo "ok: Config.xcconfig written, for $bundle_id"

cp OpenVision/Config/Config.swift.example OpenVision/Config/Config.swift
echo "ok: Config.swift written from its example"
