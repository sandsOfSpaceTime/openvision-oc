#!/usr/bin/env bash
# OpenVision OC: does a pull request need ci.yml's macOS job (the Xcode project check, the device
# build and the simulator tests)? Reads the paths the pull request changes, one per line, on
# stdin. Prints "true" or "false" on stdout, and the reason on stderr (decisions 27 and 44).
# needs_macos_test.sh tests it.
#
# The job is skipped when every path is Markdown, under docs/, or OVCore's own tests, which run on
# Linux in core-tests.yml. It is also skipped for the gateway contract test, which
# runs on Linux in contract.yml and never reaches the app: Tools/gateway-probe/ (not in
# project.yml, so not in the app's package graph), .openclaw-version, contract.yml, and this
# script and its test, which contract.yml runs. And for testflight.yml and its scripts, which run
# only by hand or on main and which ci.yml does not use (decision 67). Three exceptions still run it:
#   - any file under OpenVision/, OpenVisionTests/ or OpenVisionUITests/, Markdown included: XcodeGen
#     lists every file there in the generated project, so adding or removing one makes the
#     committed project stale;
#   - OVCore's manifests and Package.resolved: OVCore's dependencies are part of the app's package
#     graph, so changing them can leave the app's Package.resolved stale or unresolvable;
#   - OVCore's sources, which the app links since session 2.3, and the four test files the app's
#     tests compile too (project.yml): a change there can break the app's build (decision 88).
set -euo pipefail

needed=()
while IFS= read -r path || [ -n "$path" ]; do
  case "$path" in
    "") ;;
    OpenVision/* | OpenVisionTests/* | OpenVisionUITests/*) needed+=("$path") ;;
    Packages/OVCore/Package*.swift | Packages/OVCore/Package.resolved) needed+=("$path") ;;
    Packages/OVCore/Sources/*) needed+=("$path") ;;
    Packages/OVCore/Tests/OVCoreTests/Scripted*.swift) needed+=("$path") ;;
    Packages/OVCore/Tests/OVCoreTests/JSONValue.swift | Packages/OVCore/Tests/OVCoreTests/TestClock.swift) needed+=("$path") ;;
    docs/* | Packages/OVCore/* | *.md | *.markdown) ;;
    Tools/gateway-probe/* | .openclaw-version | .github/workflows/contract.yml) ;;
    .github/scripts/needs_macos.sh | .github/scripts/needs_macos_test.sh) ;;
    .github/workflows/testflight.yml | .github/scripts/testflight/*) ;;
    *) needed+=("$path") ;;
  esac
done

if [ "${#needed[@]}" -eq 0 ]; then
  echo "Skipping the macOS job: only Markdown, docs/, OVCore's tests, the contract test or the TestFlight workflow changed." >&2
  echo false
else
  echo "Running the macOS job: ${#needed[@]} changed file(s) can affect the app, such as:" >&2
  printf '  %s\n' "${needed[@]:0:20}" >&2
  echo true
fi
