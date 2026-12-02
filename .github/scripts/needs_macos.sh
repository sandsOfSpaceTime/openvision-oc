#!/usr/bin/env bash
# OpenVision OC: does a pull request need ci.yml's macOS job (the Xcode project check, the device
# build and the simulator tests)? Reads the paths the pull request changes, one per line, on
# stdin. Prints "true" or "false" on stdout, and the reason on stderr (decision 27).
#
# The job is skipped when every path is Markdown, under docs/ or under Packages/OVCore/; OVCore's
# tests run on Linux in core-tests.yml. Two exceptions still run it:
#   - any file under OpenVision/ or OpenVisionTests/, Markdown included: XcodeGen lists every file
#     there in the generated project, so adding or removing one makes the committed project stale;
#   - OVCore's manifests and Package.resolved: OVCore's dependencies are part of the app's package
#     graph, so changing them can leave the app's Package.resolved stale or unresolvable.
set -euo pipefail

needed=()
while IFS= read -r path || [ -n "$path" ]; do
  case "$path" in
    "") ;;
    OpenVision/* | OpenVisionTests/*) needed+=("$path") ;;
    Packages/OVCore/Package*.swift | Packages/OVCore/Package.resolved) needed+=("$path") ;;
    docs/* | Packages/OVCore/* | *.md | *.markdown) ;;
    *) needed+=("$path") ;;
  esac
done

if [ "${#needed[@]}" -eq 0 ]; then
  echo "Skipping the macOS job: only Markdown, docs/ or OVCore code changed." >&2
  echo false
else
  echo "Running the macOS job: ${#needed[@]} changed file(s) can affect the app, such as:" >&2
  printf '  %s\n' "${needed[@]:0:20}" >&2
  echo true
fi
