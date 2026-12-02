# Decisions and experiments

Copied from `docs/fork/PLAN.md` section 14. Record experiment results as they come in, and add
a row to the decisions table for every decision a session takes.

## Experiments

| # | Question | How | Decide | Result |
| --- | --- | --- | --- | --- |
| E1 | Is matching the wake phrase in the transcript good enough? | D6 and D9 over a week of normal use | If more than one false wake an hour, or fewer than 9 in 10 hits, try [openWakeWord](https://github.com/dscripka/openWakeWord)'s ready-made "hey jarvis" model behind the same matcher interface. Its [pre-trained models are licensed CC BY-NC-SA 4.0](https://huggingface.co/davidscripka/openwakeword), fine for personal use; they expect 16 kHz audio, so test with the 8 kHz route resampled | Not run yet |
| E2 | Apple's voice or Kokoro? | Time from first sentence ready to first sound, 20 replies each, on the iPhone 14 | Kokoro becomes the default only if it is within about 300 ms of Apple's voice and you prefer it | Not run yet |
| E3 | Meta's on-device Speech or Apple's recognizer? | The same 20 real requests through each; count wrong words by hand | Switch only if clearly better on your accent and names | Not run yet |
| E4 | Battery per hour of Pocket mode | D19, three runs | If the glasses can't last a working day, add idle auto-off, for example after 20 minutes without a request | Not run yet |
| E5 | Does "Hey Meta, start OpenVision" work on Gen 2 with the phone locked? | After Meta approves voice invocation for the app | Keep it only if it works from a locked phone | Not run yet |
| E6 | Cloud signing or manual signing? | Session 1.2 | Whichever uploads; note it in `DECISIONS.md` | Not run yet |
| E7 | Does `fastMode: "auto"` help? | 10 questions with and without it, on the glasses model | On by default if faster with answers as good | Not run yet |
| E8 | End-of-turn grace period on the 8 kHz route | 0.5, 0.7 and 1.0 s, a day each | The shortest that never cuts you off | Not run yet |
| E9 | Touchpad gesture as push-to-talk | Check which input events Gen 2 reports | Keep it if Meta's own touch actions don't also fire | Not run yet |

## Decisions

| # | Decision | Why | Revisit if |
| --- | --- | --- | --- |
| 1 | Fork OpenVision rather than start fresh or build on VisionClaw or Avenkin | It already has the backend seam, glasses code, voice pipeline and CI, under MIT. VisionClaw is built on toolkit 0.4.0; Avenkin's Business Source License can't be the base of an MIT fork | Upstream stops being maintained |
| 2 | Microphone over standard Bluetooth hands-free, with Apple's on-device recognizer | Works with the phone locked and needs no experimental Meta feature | E3 shows Meta's Speech is clearly better |
| 3 | Operator client `cli`/`cli`, protocol 4, `operator.read` and `operator.write` only | Client ids are a closed list; least privilege | OpenClaw adds a client id meant for third-party apps |
| 4 | One stable session, `agent:main:glasses` | Continuity, plus its own fast model and voice skill | — |
| 5 | Tailnet only, through Tailscale Serve | The gateway never needs to be public for this | — |
| 6 | iOS 26 minimum | On-device SpeechAnalyzer; the iPhone 14 runs it | — |
| 7 | Public fork | Free macOS CI, and environments to fence the signing secrets | The changes themselves must stay private |
| 8 | Apple's voice by default | Fastest to start speaking | E2 |
| 9 | "Hey Jarvis" by default | Two words with clear consonants, and a ready-made keyword model exists if E1 needs it | False wakes in your environment |
| 10 | No dashboard changes; everything through OpenClaw's MCP tools | Audit, undo and the write limit stay in one place | The direct read path in section 9 is needed for speed |
| 11 | CI regenerates `OpenVision.xcodeproj` from `project.yml` with XcodeGen 2.49.0, and the macOS job's project check fails when the committed project differs | There's no Mac in the loop, so `project.yml` is the only source. To update the committed project after changing `project.yml`, adding or removing files, or a merge conflict in it: push, then commit what the failed project check uploads (`gh run download <run id> -n xcodeproj -D OpenVision.xcodeproj`). Never edit it by hand | A Mac joins the loop |
| 12 | `Package.resolved` is committed for the app and for OVCore, and CI builds only with those pins (`-disableAutomaticPackageResolution`, `--force-resolved-versions`) | `project.yml` pins the direct packages; the resolved files pin the transitive ones too | — |
| 13 | OVCore's Linux tests run in the official `swift:6.3.3` image, the Swift that Xcode 26.6 ships; local runs use the same image through Docker Desktop instead of WSL | The same compiler on Linux and iOS, and nothing to install in WSL | CI moves to a newer Xcode: bump both together |
| 14 | MLX stays in simulator builds | With Xcode 26.6 the app, MLX, Kokoro and MisakiSwift build for the iOS 26.5 simulator, and the app launches there as the unit tests' host. MLX models can't run in the simulator, but no unit test loads one | A unit test needs an MLX model |
| 15 | No App Transport Security exceptions: `NSAllowsArbitraryLoads` and `NSAllowsLocalNetworking` both removed | Section 10 allows only `https://` and `wss://`; OpenClaw goes through Tailscale Serve | A backend that needs plain HTTP returns |
| 16 | `OC_HIDE_BACKENDS` (on by default) hides the other backends' settings, the Grok and OpenAI cloud voices, and the onboarding backend card. The code stays | Cloud voices need the hidden backends' accounts and send replies to xAI or OpenAI (D18) | — |
| 17 | Toolkit 0.9.0's crash reporting is opted out too (`MWDAT > CrashReporting > OptOut`), not only analytics | 0.9.0 sends SDK crash reports to Meta by default | Session 1.3: toolkit 1.1 drops the key |
| 18 | gitleaks scans only the fork's own commits (`upstream-main..HEAD`) and the current files, with extra rules for tailnet names, Tailscale addresses and Meta client tokens | rayl15's history can't be changed, so findings there would block CI for good. Update `upstream-main` before merging upstream into `main`, or upstream's new commits count as the fork's | — |
| 19 | Every GitHub Action is pinned to a commit SHA, container images by digest, and CI tools (XcodeGen, gitleaks, SwiftLint) by version and checksum | Section 10's supply-chain row; CLAUDE.md's "never float a version" | — |
| 20 | SwiftLint, the pin check and gitleaks run as Linux jobs inside `ci.yml` | Faster and cheaper than macOS, and SwiftLint isn't on the macOS image | — |
| 21 | The packages upstream left floating are pinned at what they resolve to on 2026-12-02: FluidAudio 0.18.5, swift-huggingface 0.13.0 and swift-transformers 1.4.0 (the newest in upstream's `from:` ranges), and mlx-swift at the head of its `v0.31.6_prism` branch | No manifest in the package graph caps them lower (Swift 6 manifest variants included), so these are what SwiftPM picks. Upstream's CI still builds FluidAudio 0.18.3 from a stale package cache; 0.18.4 and 0.18.5 change none of the VAD code the app uses | A pin is bumped on purpose, in its own commit |
| 22 | OVCore pins swift-crypto 4.5.2, the newest 4.x, not 5.x | OVCore is linked into the app, so one swift-crypto must satisfy it and the app's swift-transformers 1.4.0 and swift-huggingface 0.13.0, which accept only versions below 5.0.0. 4.5.2 is also what the app resolves without OVCore | Both accept swift-crypto 5 |
| 23 | Simulator tests sign only the app and its test bundle, ad hoc (`CODE_SIGN_IDENTITY=-`, no team); package targets stay unsigned, as SwiftPM sets them up | Unsigned, the app has no entitlements, so the simulator's Keychain refuses it (-34018) and `testKeychainRoundTrip` fails. Signing every target fails on MisakiSwift's resource bundle, whose top-level `Resources` folder codesign rejects. Device builds don't sign package targets, so they aren't affected | MisakiSwift's resources leave their `Resources` folder |
| 24 | CI boots the simulator before the build | A freshly booted simulator's first-boot work starves its audio, and `CloudTTSFallbackTests` play real audio and run first: they timed out or crashed until the simulator was booted early. Not earlier than right before the simulator build: booted before the device build instead (decision 26's first run), it slowed that build from about 9 to 14 minutes, and the same tests crashed again | — |
| 25 | When no `Package.resolved` is committed, the project check starts from an empty one for Xcode to fill in | xcodebuild updates an out-of-date `Package.resolved` but never creates a missing one, so deleting it needs this to recover | Xcode creates it again |
| 26 | The project check, the device build and the simulator tests run as steps of one macOS job, in that order. Each runs even when an earlier one failed, and the job fails if any did | GitHub's macOS runners are scarce, and each job waits for its own: in session 1.1, jobs waited hours for one. One job waits once per run instead of three times, but runs the three checks one after another instead of side by side | macOS runners are reliable again. Until then, a new macOS check (such as PLAN.md's contract test) goes into this job as steps, not into a job of its own |
| 27 | Pull requests that change only Markdown, `docs/` or `Packages/OVCore/` skip the macOS job; pushes to `main` always run it. Markdown under `OpenVision/` or `OpenVisionTests/`, and OVCore's manifests and `Package.resolved`, still run it | Markdown and `docs/` don't reach the app, `core-tests.yml` tests OVCore on Linux, and nothing in the app imports OVCore yet. The exceptions: XcodeGen lists every file in the app's folders in the generated project, and OVCore's dependencies are part of the app's package graph. GitHub can't filter one job by path, so a short Linux job (`changes`, with `.github/scripts/needs_macos.sh`) decides | The app imports OVCore: a change to OVCore's sources alone then reaches the iOS build only on `main` |
| 28 | CI skips two `CloudTTSFallbackTests` on the simulator (`-skip-testing`): `testAfterTwoFailuresTheCloudIsNotAskedAgain` and `testFailedSentenceIsSpokenInTheAppleVoiceInOrder` | They test the Grok/OpenAI cloud-voice fallback, which `OC_HIDE_BACKENDS` hides, and they're timing-sensitive on CI's simulator: they play real audio, and crashed or timed out when CoreAudio was overloaded | Cloud voices are ever shown again |

## Open questions

Claude Code uses the default in each row unless you answer differently before the session that
needs it.

| Question | Default | Needed by | Answer |
| --- | --- | --- | --- |
| Bundle id and app name | `in.dinesh.openvision.oc`, "OpenVision OC" | Session 1.1 | Default, used in session 1.1 |
| Public or private fork | Public | Session 1.1 | Public (session 1.1) |
| Fast model for the glasses session, and the vision model for `imageModel` | Your Gemini Flash tier for both | Phase 2 | Open |
| Keep the gateway reachable through Traefik on the public internet? | Your call; the fork never uses it, and closing it shrinks the attack surface | Before phase 2 | Open |
| Wake phrase | "Hey Jarvis" | Phase 3 | Open |
| Switch on `complete_task` for OpenClaw's dashboard token, so "mark it done" works by voice | Off | Phase 4 | Open |
