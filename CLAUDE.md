# OpenVision OC: rules for Claude Code

My personal fork of rayl15/OpenVision: a hands-free voice and camera front
end for my OpenClaw agent, on Ray-Ban Meta Gen 2 glasses and an iPhone 14.
The plan is docs/fork/PLAN.md. Read the sections a task names before
changing code.

This repo is a public GitHub fork: everything pushed to it is published.

## Never
- Commit secrets, tokens, keys, Serve URLs, tailnet names, IP addresses or
  device ids. Config.xcconfig and Config.swift are gitignored; CI writes them.
- Ask me to paste tokens, IP addresses, tailnet names or device ids. When you
  need something from my VPS or phone, give me a command that prints only the
  answer you need, such as "route present" or "no route".
- Allow plain HTTP (no NSAllowsArbitraryLoads), turn Meta's analytics back on
  (MWDAT > Analytics > OptOut stays YES), or float a package version.
- Touch the Keychain outside OpenVision/OC/Security/SecretStore.swift, use
  print in new code, or log transcripts, URLs or ids without privacy: .private.
- Copy code from Avenkin.
- Open pull requests or issues on rayl15/OpenVision; everything targets my fork.
- Push to main or merge pull requests. I review and merge every PR.

## Where code goes
- New app code: OpenVision/OC/. Pure logic: Packages/OVCore (swift-crypto,
  no Apple-only frameworks, so it tests on Linux).
- Upstream files change only where PLAN.md section 11 allows, in small diffs.
- Meta toolkit calls stay in GlassesManager and OpenVision/OC/Glasses.

## How to work
- One session = the branch the prompt names = one pull request.
- Show a short plan first, and ask before deviating from PLAN.md.
- OVCore: swift test (WSL). The app and UI tests run in CI on macos-26 with
  Xcode 26.6. Push, watch with gh run watch, and fix until green. A task with
  a red check is not done.
- OpenClaw: target .openclaw-version, and read its docs and schema at that
  version instead of guessing. Meta toolkit: the mwdat-ios plugin's docs and
  Meta's CameraAccess sample.
- End every session with a CHANGELOG.md entry, any new lines in
  docs/fork/DECISIONS.md, new or changed tests in docs/fork/DEVICE-TESTS.md,
  and a short list of what I should test on the phone.
- Licences: OpenVision and OpenClawKit are MIT. Keep their notices and
  attribute ported code in THIRD_PARTY_NOTICES.md.
