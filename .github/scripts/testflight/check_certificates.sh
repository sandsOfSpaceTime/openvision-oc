#!/usr/bin/env bash
# OpenVision OC: fails when a signing certificate or profile in the "testflight" environment
# expires within 60 days, or can't be read, so the monthly TestFlight run warns you in time to
# renew it (docs/fork/SIGNING.md, "Renewing"; decision 59). The checks are a month apart, so 60
# days always leaves about a month's notice; with 30, a certificate with 30 days left on the 1st
# would pass and be caught only after it expired. It runs on Linux with OpenSSL 3, which
# reads a .p12 made as SIGNING.md says (3DES, SHA-1 MAC) without its legacy provider. It prints
# only what it checked and the expiry dates, never a name from a certificate or profile, which
# carry the account holder's. check_certificates_test.sh tests it.
#
# Environment: DEV_CERT_P12_BASE64 and DEV_CERT_PASSWORD, required; DIST_CERT_P12_BASE64,
# DIST_CERT_PASSWORD and PROFILE_BASE64, for the manual-signing fallback, checked when set.
# CHECK_CERTIFICATES_NOW, in seconds since 1970, stands in for the clock in the tests.
set -euo pipefail

min_days=60
now=${CHECK_CERTIFICATES_NOW:-$(date -u +%s)}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
failures=0

problem() {
  printf '::error::%s\n' "$1"
  failures=$((failures + 1))
}

# report WHAT EXPIRY: EXPIRY in seconds since 1970.
report() {
  local what=$1 expiry=$2 days date
  days=$(((expiry - now) / 86400))
  date=$(date -u -d "@$expiry" +%Y-%m-%d)
  if [ "$expiry" -le "$now" ]; then
    problem "The $what expired on $date. Renew it (docs/fork/SIGNING.md, \"Renewing\")."
  elif [ "$days" -lt "$min_days" ]; then
    problem "The $what expires on $date, in $days days. Renew it (docs/fork/SIGNING.md, \"Renewing\")."
  else
    printf 'ok: the %s expires on %s, in %d days\n' "$what" "$date" "$days"
  fi
}

# check_p12 WHAT BASE64 PASSWORD
check_p12() {
  local what=$1 encoded=$2 end
  if ! printf '%s' "$encoded" | tr -d '[:space:]' | base64 -d > "$work/certificate.p12" 2> /dev/null; then
    problem "The $what secret isn't valid base64."
    return
  fi
  # The friendly name and subject that pkcs12 writes stay in the pipe; x509 prints only the date.
  if ! end=$(P12_PASSWORD=$3 openssl pkcs12 -in "$work/certificate.p12" -passin env:P12_PASSWORD \
      -nokeys -clcerts 2> /dev/null | openssl x509 -noout -enddate 2> /dev/null); then
    problem "The $what can't be read: a wrong password, or a .p12 not made as docs/fork/SIGNING.md says."
    return
  fi
  report "$what" "$(date -u -d "${end#notAfter=}" +%s)"
}

# check_profile BASE64: a provisioning profile is a signed property list; only its
# ExpirationDate is read.
check_profile() {
  local expiry
  if ! printf '%s' "$1" | tr -d '[:space:]' | base64 -d > "$work/profile" 2> /dev/null; then
    problem "The App Store profile secret (PROFILE_BASE64) isn't valid base64."
    return
  fi
  if ! expiry=$(python3 - "$work/profile" 2> /dev/null << 'PY'
import calendar, plistlib, sys

data = open(sys.argv[1], "rb").read()
start, end = data.find(b"<?xml"), data.find(b"</plist>")
profile = plistlib.loads(data[start:end + len(b"</plist>")])
print(calendar.timegm(profile["ExpirationDate"].timetuple()))
PY
  ); then
    problem "The App Store profile (PROFILE_BASE64) isn't a provisioning profile."
    return
  fi
  report "App Store provisioning profile" "$expiry"
}

if [ -n "${DEV_CERT_P12_BASE64:-}" ] && [ -n "${DEV_CERT_PASSWORD:-}" ]; then
  check_p12 "development certificate" "$DEV_CERT_P12_BASE64" "$DEV_CERT_PASSWORD"
else
  problem "DEV_CERT_P12_BASE64 and DEV_CERT_PASSWORD must both be set: every build signs with them (docs/fork/SIGNING.md, part A)."
fi

if [ -n "${DIST_CERT_P12_BASE64:-}" ] && [ -n "${DIST_CERT_PASSWORD:-}" ]; then
  check_p12 "distribution certificate" "$DIST_CERT_P12_BASE64" "$DIST_CERT_PASSWORD"
elif [ -n "${DIST_CERT_P12_BASE64:-}${DIST_CERT_PASSWORD:-}" ]; then
  problem "Set both DIST_CERT_P12_BASE64 and DIST_CERT_PASSWORD, or neither."
else
  echo "skip: no distribution certificate, which only manual signing needs"
fi

if [ -n "${PROFILE_BASE64:-}" ]; then
  check_profile "$PROFILE_BASE64"
else
  echo "skip: no App Store profile, which only manual signing needs"
fi

if [ "$failures" -ne 0 ]; then
  printf '%d problem(s).\n' "$failures"
  exit 1
fi
echo "Every certificate and profile lasts at least $min_days more days."
