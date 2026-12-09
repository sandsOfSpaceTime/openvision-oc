#!/usr/bin/env bash
# OpenVision OC: tests for check_certificates.sh (decision 59), with throwaway certificates and a
# profile made here by OpenSSL. Each .p12 is made the way docs/fork/SIGNING.md says. Every name in
# them, and every password, holds a sentinel that the script must never print. contract.yml runs
# it on Linux; it needs openssl 3 and python3:
#   bash .github/scripts/testflight/check_certificates_test.sh
set -euo pipefail

script="$(cd "$(dirname "$0")" && pwd)/check_certificates.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
sentinel="Sentinel Holder"
password="pw-Sentinel-$RANDOM"
now=$(date -u +%s)
day=86400
count=0
failures=0

# certificate NAME DAYS: a self-signed certificate valid for DAYS days, with its key.
certificate() {
  MSYS_NO_PATHCONV=1 openssl req -x509 -newkey rsa:2048 -nodes -days "$2" \
    -subj "/CN=Apple Development: $sentinel (SENTINEL01)/OU=TEAMID0001/O=$sentinel/C=US" \
    -keyout "$work/$1.key" -out "$work/$1.pem" 2> /dev/null
}

# p12 NAME: NAME's certificate and key as a base64 .p12, made as SIGNING.md says.
p12() {
  P12_PASSWORD=$password openssl pkcs12 -export -inkey "$work/$1.key" -in "$work/$1.pem" \
    -name "Apple Development: $sentinel" -passout env:P12_PASSWORD \
    -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -out "$work/$1.p12"
  base64 -w 0 "$work/$1.p12"
}

# profile DAYS: a provisioning profile, signed like Apple's, that expires in DAYS days.
profile() {
  local expiry
  expiry=$(date -u -d "@$((now + $1 * day))" +%Y-%m-%dT%H:%M:%SZ)
  cat > "$work/profile.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>ExpirationDate</key>
  <date>$expiry</date>
  <key>Name</key>
  <string>$sentinel App Store</string>
  <key>TeamName</key>
  <string>$sentinel</string>
</dict>
</plist>
EOF
  openssl cms -sign -nodetach -binary -outform DER -signer "$work/signer.pem" \
    -inkey "$work/signer.key" -in "$work/profile.plist" -out "$work/profile.der"
  base64 -w 0 "$work/profile.der"
}

# check EXPECTED_STATUS NAME [VARIABLE=VALUE ...]: runs the script with only those variables set,
# and checks its exit status and that it printed no sentinel.
check() {
  local expected=$1 name=$2 output status=0
  shift 2
  count=$((count + 1))
  output=$(env -i PATH="$PATH" HOME="${HOME:-/tmp}" "$@" bash "$script" 2>&1) || status=$?
  if [ "$status" -ne "$expected" ]; then
    printf 'FAIL: %s: expected exit %d, got %d. Output:\n%s\n' "$name" "$expected" "$status" "$output" >&2
    failures=$((failures + 1))
  elif grep -q Sentinel <<< "$output"; then
    printf 'FAIL: %s: printed a name or a password\n' "$name" >&2
    failures=$((failures + 1))
  fi
}

# The window is 60 days (decision 59). "soon" has 45 days left: inside it, though a 30-day window,
# checked a month apart, would have let it through.
certificate year 365
certificate two_months 61
certificate soon 45
certificate signer 365
year=$(p12 year)
two_months=$(p12 two_months)
soon=$(p12 soon)
profile_year=$(profile 365)
profile_soon=$(profile 45)
dev=(DEV_CERT_P12_BASE64="$year" DEV_CERT_PASSWORD="$password")

check 0 "development certificate for a year" "${dev[@]}"
check 0 "61 days left" DEV_CERT_P12_BASE64="$two_months" DEV_CERT_PASSWORD="$password"
check 1 "45 days left" DEV_CERT_P12_BASE64="$soon" DEV_CERT_PASSWORD="$password"
check 1 "expired" "${dev[@]}" CHECK_CERTIFICATES_NOW=$((now + 400 * day))
check 0 "60 days left, on the edge" "${dev[@]}" CHECK_CERTIFICATES_NOW=$((now + 305 * day))
check 1 "59 days left" "${dev[@]}" CHECK_CERTIFICATES_NOW=$((now + 306 * day))
check 1 "30 days left" "${dev[@]}" CHECK_CERTIFICATES_NOW=$((now + 335 * day))
check 1 "no development certificate"
check 1 "no password" DEV_CERT_P12_BASE64="$year"
check 1 "no certificate, only a password" DEV_CERT_PASSWORD="$password"
check 1 "a wrong password" DEV_CERT_P12_BASE64="$year" DEV_CERT_PASSWORD="not-the-Sentinel-password"
check 1 "not base64" DEV_CERT_P12_BASE64='%%%not base64%%%' DEV_CERT_PASSWORD="$password"
check 1 "base64, not a .p12" DEV_CERT_P12_BASE64="$(printf 'Sentinel text' | base64 -w 0)" DEV_CERT_PASSWORD="$password"
check 0 "base64 split over lines" DEV_CERT_P12_BASE64="$(base64 -w 64 "$work/year.p12")" DEV_CERT_PASSWORD="$password"
check 0 "the fallback's certificate and profile too" "${dev[@]}" \
  DIST_CERT_P12_BASE64="$year" DIST_CERT_PASSWORD="$password" PROFILE_BASE64="$profile_year"
check 1 "a distribution certificate without its password" "${dev[@]}" DIST_CERT_P12_BASE64="$year"
check 1 "a distribution certificate that expires soon" "${dev[@]}" \
  DIST_CERT_P12_BASE64="$soon" DIST_CERT_PASSWORD="$password"
check 1 "a profile that expires soon" "${dev[@]}" PROFILE_BASE64="$profile_soon"
check 1 "a profile that isn't one" "${dev[@]}" PROFILE_BASE64="$year"

if [ "$failures" -ne 0 ]; then
  printf '%d of %d cases failed.\n' "$failures" "$count" >&2
  exit 1
fi
printf 'All %d cases passed.\n' "$count"
