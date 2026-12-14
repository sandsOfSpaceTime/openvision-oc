#!/usr/bin/env bash
# OpenVision OC: tests for needs_macos.sh (decisions 27 and 44). Each case feeds it a list of
# changed paths, exactly as given (no newline is added), and checks that it prints "true" (run the
# macOS job) or "false" (skip it). contract.yml runs it; locally, on an LF checkout:
#   bash .github/scripts/needs_macos_test.sh
set -euo pipefail

script="$(dirname "$0")/needs_macos.sh"
count=0
failures=0

# check EXPECTED NAME PATHS
check() {
  local expected=$1 name=$2 paths=$3 actual
  count=$((count + 1))
  if ! actual=$(printf '%s' "$paths" | bash "$script" 2>/dev/null); then
    actual="(exited non-zero)"
  fi
  if [ "$actual" != "$expected" ]; then
    printf 'FAIL: %s: expected %s, got %s\n' "$name" "$expected" "$actual" >&2
    failures=$((failures + 1))
  fi
}

# Skipped before this session.
check false "Markdown at the root" $'README.md\n'
check false "Markdown anywhere" $'Some/Dir/notes.markdown\n'
check false "docs/" $'docs/fork/PLAN.md\ndocs/images/diagram.png\n'
check false "OVCore's own tests" $'Packages/OVCore/Tests/OVCoreTests/GatewayClientTests.swift\nPackages/OVCore/Tests/OVCoreTests/ClientHarness.swift\n'
check false "OVCore test vectors" $'Packages/OVCore/Tests/Vectors/frames/hello-ok.json\n'
check false "a path with a space" $'docs/My Notes.txt\n'

# Run before this session, and still.
check true "app code" $'OpenVision/OC/Gateway/Link.swift\n'
check true "Markdown under OpenVision/" $'OpenVision/README.md\n'
check true "app tests" $'OpenVisionTests/LinkTests.swift\n'
check true "UI tests (from session 1.3)" $'OpenVisionUITests/GlassesPairingUITests.swift\n'
check true "Markdown under OpenVisionUITests/" $'OpenVisionUITests/README.md\n'
check true "OVCore's manifest" $'Packages/OVCore/Package.swift\n'
check true "OVCore's versioned manifest" $'Packages/OVCore/Package@swift-6.0.swift\n'
check true "OVCore's pins" $'Packages/OVCore/Package.resolved\n'
check true "project.yml" $'project.yml\n'
check true "ci.yml" $'.github/workflows/ci.yml\n'
check true "core-tests.yml" $'.github/workflows/core-tests.yml\n'
check true "check_pins.py" $'.github/scripts/check_pins.py\n'
check true ".swiftlint.yml" $'.swiftlint.yml\n'
check true ".gitignore" $'.gitignore\n'
check true "one app file among docs" $'docs/a.md\nOpenVision/App.swift\nREADME.md\n'
check true "an app path with a space" $'OpenVision/Some File.swift\n'

# Skipped from session 2.2: the contract test.
check false "probe sources" $'Tools/gateway-probe/Sources/GatewayProbe/Probe.swift\n'
check false "probe manifest and pins" $'Tools/gateway-probe/Package.swift\nTools/gateway-probe/Package.resolved\n'
check false "probe contract files" $'Tools/gateway-probe/contract/run.sh\nTools/gateway-probe/contract/Dockerfile\n'
check false "probe dotfiles" $'Tools/gateway-probe/.gitignore\nTools/gateway-probe/.gitattributes\n'
check false ".openclaw-version" $'.openclaw-version\n'
check false "contract.yml" $'.github/workflows/contract.yml\n'
check false "needs_macos.sh" $'.github/scripts/needs_macos.sh\n'
check false "needs_macos_test.sh" $'.github/scripts/needs_macos_test.sh\n'
check false "session 2.2 without OVCore's sources" $'.openclaw-version\n.github/scripts/needs_macos.sh\n.github/scripts/needs_macos_test.sh\n.github/workflows/contract.yml\nCHANGELOG.md\nTHIRD_PARTY_NOTICES.md\ndocs/fork/DECISIONS.md\nPackages/OVCore/Tests/Vectors/frames/chat-run.json\nTools/gateway-probe/Package.swift\nTools/gateway-probe/contract/run.sh\n'

# Run from session 2.3: the app links OVCore, and its tests compile four of OVCore's test files.
check true "OVCore's sources" $'Packages/OVCore/Sources/OVCore/GatewayClient.swift\n'
check true "OVCore's sources among its tests" $'Packages/OVCore/Tests/OVCoreTests/GatewayClientTests.swift\nPackages/OVCore/Sources/OVCore/Backoff.swift\n'
check true "the scripted gateway" $'Packages/OVCore/Tests/OVCoreTests/ScriptedTransport.swift\n'
check true "the test clock" $'Packages/OVCore/Tests/OVCoreTests/TestClock.swift\n'
check true "the test frames" $'Packages/OVCore/Tests/OVCoreTests/ScriptedFrames.swift\n'
check true "the test JSON helper" $'Packages/OVCore/Tests/OVCoreTests/JSONValue.swift\n'

# Skipped from session 1.2: the TestFlight workflow and its scripts, which ci.yml doesn't use.
check false "testflight.yml" $'.github/workflows/testflight.yml\n'
check false "testflight scripts" $'.github/scripts/testflight/check_ipa.sh\n.github/scripts/testflight/lib.sh\n'
check false "testflight script tests" $'.github/scripts/testflight/check_certificates_test.sh\n'
check false "all of session 1.2's workflow files" $'.github/workflows/testflight.yml\n.github/workflows/contract.yml\n.github/scripts/needs_macos.sh\n.github/scripts/needs_macos_test.sh\n.github/scripts/testflight/keychain.sh\ndocs/fork/SIGNING.md\n'
check true "ci.yml with testflight.yml" $'.github/workflows/testflight.yml\n.github/workflows/ci.yml\n'
check true "the Xcode project action testflight.yml uses" $'.github/actions/xcode-project/action.yml\n'

# Near misses: they look like a skipped path and aren't.
check true "another tool" $'Tools/other/main.swift\n'
check true "a sibling of the probe" $'Tools/gateway-probe-extra/main.swift\n'
check true "a file named like the probe" $'Tools/gateway-probe\n'
check true "a copy of .openclaw-version" $'.openclaw-version.bak\n'
check true "a nested .openclaw-version" $'Tools/.openclaw-version\n'
check true "another workflow" $'.github/workflows/contract-extra.yml\n'
check true "another script" $'.github/scripts/needs_macos_other.sh\n'
check true "a sibling of testflight.yml" $'.github/workflows/testflight-extra.yml\n'
check true "a script named like the testflight folder" $'.github/scripts/testflight.sh\n'
check true "a testflight folder elsewhere" $'.github/testflight/check_ipa.sh\n'
check true "the probe among app files" $'Tools/gateway-probe/Package.swift\nOpenVision/App.swift\n'

# Input shapes.
check false "empty input" ''
check false "only blank lines" $'\n\n\n'
check false "blank lines around a docs path" $'\n\ndocs/a.md\n\n'
check true "last line without a newline, needed" $'docs/a.md\nOpenVision/App.swift'
check false "last line without a newline, skipped" $'OpenVision.md\ndocs/a.md'
check true "one line without a newline, needed" 'project.yml'

if [ "$failures" -ne 0 ]; then
  printf '%d of %d cases failed.\n' "$failures" "$count" >&2
  exit 1
fi
printf 'All %d cases passed.\n' "$count"
