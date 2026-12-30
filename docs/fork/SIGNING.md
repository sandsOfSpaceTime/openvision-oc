# Signing and TestFlight

How `testflight.yml` signs and uploads the app without a Mac, and what you set up for it once
(PLAN.md section 4; DECISIONS.md, decisions 58 to 67). Everything here happens in Git Bash on
the ThinkPad, in a folder **outside the repo**, for example `~/openvision-signing`. The repo's
`.gitignore` also ignores `*.p8`, `*.p12`, `*.cer`, `*.key` and profiles, in case one strays in.

Never paste a key, password or id into a terminal command or a chat: each command below reads it
from a file.

## What signs what

| Thing | Used for | Where it lives |
| --- | --- | --- |
| App Store Connect API key (Team key, Admin role) | Lets `xcodebuild` fetch the development profile and sign with Apple's cloud-managed distribution certificate, and lets `altool` upload | Secrets `ASC_KEY_P8`, `ASC_KEY_ID`, `ASC_ISSUER_ID` |
| Your Team ID | The team everything is signed for | Secret `APPLE_TEAM_ID` |
| Your Apple Development certificate (part A) | Signs the archive. Archiving with automatic signing needs a development identity and profile; the profile needs your registered iPhone | Secrets `DEV_CERT_P12_BASE64`, `DEV_CERT_PASSWORD` |
| Apple's cloud-managed distribution certificate | Re-signs the app when the .ipa is exported. Its key never leaves Apple | Apple |
| Your Apple Distribution certificate and App Store profile (part B) | The manual-signing fallback, only if cloud signing fails | Secrets `DIST_CERT_P12_BASE64`, `DIST_CERT_PASSWORD`, `PROFILE_BASE64` |
| Meta's app id and client token | The glasses toolkit. Until they exist, builds use the glasses' Developer Mode | Secrets `META_APP_ID`, `META_CLIENT_TOKEN` |

**Why a development certificate of your own.** A GitHub runner starts with an empty keychain. Given
no identity, `xcodebuild -allowProvisioningUpdates` creates a new "Apple Development: Created via
API" certificate on every run, and its private key dies with the runner. Apple allows only a few
development certificates per account, so after about 10 runs archiving fails until you revoke some,
and revoking each one would email you. With one certificate of your own in the secrets, every run
reuses it and nothing piles up. The workflow checks before archiving that this identity is the one
Xcode will find, and after archiving that it is the one that signed. A run that quietly made a new
certificate fails instead of passing.

## Part A: the development certificate (required)

1. Make a private key and a certificate signing request. Apple ignores the request's name and
   writes its own into the certificate.

   ```bash
   mkdir -p ~/openvision-signing && cd ~/openvision-signing
   openssl genrsa -out dev.key 2048
   MSYS_NO_PATHCONV=1 openssl req -new -key dev.key -out dev.csr -subj "/CN=OpenVision OC CI"
   ```

   `MSYS_NO_PATHCONV=1` stops Git Bash turning `/CN=...` into a Windows path.

2. On developer.apple.com, open Certificates, Identifiers & Profiles → Certificates → +. Choose
   **Apple Development**, upload `dev.csr` and download the certificate, `development.cer`, into
   the same folder.

3. Turn it into a `.p12` with Apple's intermediate certificate and a random password:

   ```bash
   openssl x509 -inform DER -in development.cer -out dev.pem
   curl -fsSLO https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer
   openssl x509 -inform DER -in AppleWWDRCAG3.cer -out wwdr.pem
   openssl verify -ignore_critical -partial_chain -CAfile wwdr.pem dev.pem > /dev/null 2>&1 &&
     echo "chain OK" || echo "chain check failed"
   openssl rand -base64 24 | tr -d '\r\n' > dev-p12-password.txt
   openssl pkcs12 -export -inkey dev.key -in dev.pem -certfile wwdr.pem \
     -name "OpenVision OC development" \
     -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
     -passout file:dev-p12-password.txt -out dev.p12
   P12_PASSWORD=$(tr -d '\r\n' < dev-p12-password.txt) openssl pkcs12 -in dev.p12 \
     -passin env:P12_PASSWORD -nokeys -clcerts | openssl x509 -noout -enddate
   ```

   The check should print `chain OK`, and the last command the expiry date. It checks only that
   Apple's intermediate issued your certificate, so the `.p12` carries the right one.
   - **Why `tr -d '\r\n'`:** Git for Windows' `openssl` is a native Windows program, so its output
     ends in `\r\n`. With only `\n` removed, the password file keeps a `\r`, and OpenSSL makes it
     part of the `.p12`'s password. `gh secret set` drops it, so the secret no longer matches. The
     Mac then refuses the `.p12`: "The user name or passphrase you entered is not correct". The last
     command reads the password the way the secret will hold it, so a mismatch shows here instead.
   - **Why `-ignore_critical`:** Apple marks its own extension in the certificate critical. OpenSSL
     doesn't know that extension, so a plain `openssl verify` fails with "error 34 at 0 depth lookup:
     unhandled critical extension". The option skips only that test; the signature, the dates and
     the chain are still checked.
   - **Why the output is hidden:** when `openssl verify` fails it prints the certificate's subject,
     which holds your name and Team ID.

   If it prints `chain check failed`, run `openssl x509 -in dev.pem -noout -issuer`. It prints only
   Apple's name for the intermediate that issued your certificate. Download that one from
   apple.com/certificateauthority instead.

   **Why these `-keypbe`, `-certpbe` and `-macalg` options.** OpenSSL 3 encrypts a `.p12` with AES
   by default. macOS 15 and later read that (Apple developer forums, thread 810723), and the
   runners are on macOS 26, but older Macs refuse it ("MAC verification failed"). 3DES with a
   SHA-1 MAC imports on those too. The often-quoted `-legacy` would also suit older Macs, but it
   encrypts the certificate with RC2, which OpenSSL 3 reads only with its legacy provider, and the
   monthly certificate check reads this file with plain OpenSSL 3 on Linux. It reads 3DES without
   the legacy provider.

4. Store it in the environment (see [the commands](#the-environment-and-its-secrets)):
   `DEV_CERT_P12_BASE64` and `DEV_CERT_PASSWORD`.

5. Keep `dev.key`, `dev.p12` and `dev-p12-password.txt` in your password manager, then delete the
   folder's copies if you like. With `dev.p12` and its password you can set the two secrets again
   without rebuilding the `.p12`; renewing the certificate reuses the key.

## Part B: the distribution certificate and App Store profile (only for the fallback)

Do this only if the cloud-signed run fails and you decide to switch (PLAN.md section 4, step 2).

1. As in part A, but name the files `dist.*` and choose **Apple Distribution** in step 2. Its
   password goes in `dist-p12-password.txt`.
2. Certificates, Identifiers & Profiles → Profiles → +. Choose **App Store Connect** under
   Distribution, the app's App ID (`io.github.sandsofspacetime.openvision.oc`) and the new
   distribution certificate. Name it "OpenVision OC App Store" and download it as
   `appstore.mobileprovision`.
3. Store `DIST_CERT_P12_BASE64`, `DIST_CERT_PASSWORD` and `PROFILE_BASE64`, then run
   `gh workflow run testflight.yml --ref main -f signing=manual`.

## The environment and its secrets

Run these in your own Git Bash, in the signing folder. They print no secret, and none of them
reaches this repo or a chat. First the environment, which only `main`
and the branches `s*` and `fix-*` can use:

```bash
R=sandsOfSpaceTime/openvision-oc
gh api -X PUT "repos/$R/environments/testflight" --input - <<'EOF'
{"deployment_branch_policy": {"protected_branches": false, "custom_branch_policies": true}}
EOF
for name in main "s*" "fix-*"; do
  gh api -X POST "repos/$R/environments/testflight/deployment-branch-policies" -f name="$name" -f type=branch
done
gh api "repos/$R/environments/testflight/deployment-branch-policies" --jq '.branch_policies[].name'
```

The last command should print `main`, `s*` and `fix-*`, and nothing else.

### Before you build a branch

`gh workflow run testflight.yml --ref <branch>` puts a pull request on the phone before it is merged
(decision 124). It runs **that branch's own** `testflight.yml`, scripts and packages, with the signing
secrets. So start it only after you have read what the pull request changes in:

- `.github/`: workflows, actions and scripts
- `project.yml`, `Package.resolved` and `Packages/OVCore/Package*`: packages and build scripts
- `Vendor/`: the vendored packages

Then the secrets. Put the Issuer ID and the Team ID into `issuer-id.txt` and `team-id.txt` with a
text editor first; the key id comes from the `.p8` file's name.

```bash
R=sandsOfSpaceTime/openvision-oc
gh secret set ASC_KEY_P8 --env testflight -R "$R" < AuthKey_*.p8
ls AuthKey_*.p8 | sed -e 's/^AuthKey_//' -e 's/\.p8$//' | gh secret set ASC_KEY_ID --env testflight -R "$R"
gh secret set ASC_ISSUER_ID --env testflight -R "$R" < issuer-id.txt
gh secret set APPLE_TEAM_ID --env testflight -R "$R" < team-id.txt
base64 -w 0 dev.p12 | gh secret set DEV_CERT_P12_BASE64 --env testflight -R "$R"
gh secret set DEV_CERT_PASSWORD --env testflight -R "$R" < dev-p12-password.txt
gh secret list --env testflight -R "$R"
```

`gh secret list` shows only names and dates.

Keep the `AuthKey_*.p8` file in your password manager too: Apple lets you download it only once.
Without it, setting `ASC_KEY_P8` again means revoking the key and making a new one.

Later, once Meta's Wearables Developer Center gives the app its id and client token (the token in
its full `AR|<app id>|<token>` form), put each into a file the same way:

```bash
gh secret set META_APP_ID --env testflight -R "$R" < meta-app-id.txt
gh secret set META_CLIENT_TOKEN --env testflight -R "$R" < meta-client-token.txt
```

Set both or neither: with neither, builds use the glasses' Developer Mode (app id 0, no token).

The fallback's three secrets, only after part B:

```bash
base64 -w 0 dist.p12 | gh secret set DIST_CERT_P12_BASE64 --env testflight -R "$R"
gh secret set DIST_CERT_PASSWORD --env testflight -R "$R" < dist-p12-password.txt
base64 -w 0 appstore.mobileprovision | gh secret set PROFILE_BASE64 --env testflight -R "$R"
```

## What a run does

1. The contract test runs first; nothing uploads unless it passes (decision 42).
2. The API key and `Config.xcconfig` are written from the secrets; `Config.swift` comes from its
   example, which has no defaults.
3. Your development identity goes into a temporary keychain, and the run checks it is the only
   valid identity there and on the search list Xcode uses.
4. `xcodebuild archive` builds Release for any iOS device. The build number is the run number and
   attempt, for example 57.2; Settings → About shows it with the version and the commit.
5. The run checks the archive was signed by your certificate, then exports the .ipa, which Apple's
   cloud-managed distribution certificate signs.
6. `check_ipa.sh` checks the .ipa: bundle id, build and commit; no App Transport Security
   exception; Meta's analytics off; no export-compliance question; the privacy manifest covers
   every required-reason API the binary uses; no mock-glasses framework; no default URL, token or
   key in `Config.swift`; the signature verifies and carries the entitlements, with
   `get-task-allow` off.
7. `altool` uploads it. Success is "UPLOAD SUCCEEDED" in its output, not its exit status.
8. The last step deletes the key, the keychain, the profiles, the config files and the build, even
   after a failure.

The monthly run also checks every certificate and profile in the environment, and fails when one
expires within 60 days, so GitHub emails you (GitHub → Settings → Notifications → Actions: email on
failed workflows). The checks are a month apart, so 60 days always leaves about a month's notice.
With 30, a certificate expiring on 31 March would pass the 1 March check and next be seen on 1
April, already expired.

## Renewing

Certificates and profiles last a year. When the monthly run says one expires within 60 days:

1. Make a new request from the same key:
   `MSYS_NO_PATHCONV=1 openssl req -new -key dev.key -out dev.csr -subj "/CN=OpenVision OC CI"`.
2. Repeat part A from step 2 (part B for the fallback's, and a new App Store profile for the new
   certificate), and set the two secrets again.
3. Run `gh workflow run testflight.yml --ref main`. Once it passes, revoke the old certificate.

Xcode adds the new development certificate to the development profile by itself.

## Troubleshooting

| The run says | What to do |
| --- | --- |
| The keychain refused the .p12: "The user name or passphrase you entered is not correct" | The password secret doesn't match the `.p12`. A password file made in Git Bash with `tr -d '\n'` ends in a `\r`, which the `.p12`'s password kept and the secret lost. Run `tr -d '\r\n' < dev-p12-password.txt > p.txt && mv p.txt dev-p12-password.txt`, repeat part A step 3 from `openssl pkcs12 -export`, then set both secrets again |
| The temporary keychain holds 0 valid identities | The certificate expired or was revoked, or the `.p12` lacks the WWDR G3 intermediate (`-certfile wwdr.pem`) |
| The archive wasn't signed by the imported certificate | Xcode made its own certificate. Revoke every "Created via API" development certificate on developer.apple.com, then check `APPLE_TEAM_ID` matches the certificate's team |
| Archiving fails: no profile, or the device limit | Register the iPhone's UDID, and check the App ID has Increased Memory Limit (PLAN.md section 13, session 1.2) |
| You already have the maximum number of certificates | Revoke the "Created via API" development certificates you don't use |
| App Store Connect refused the build (ITMS lines) | Read them: another upload tool won't change the answer (decision 64) |
| altool failed without an ITMS line | Re-run it once; if it fails again, switch to `xcrun altool --upload-package` (decision 64) |
