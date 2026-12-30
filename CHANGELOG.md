# Changelog

All notable changes to OpenVision will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## OpenVision OC (this fork)

The fork's changes, one entry per session (`docs/fork/PLAN.md` section 13). Upstream's own entries
follow from `[Unreleased]` on.

### Session 4.2 · Dashboard by voice and briefings (2026-12-30)

#### Added
- Pocket mode speaks messages you didn't ask for, such as a morning brief, after a sound of their own: only through the glasses or another headset, and only while the glasses say that they're worn. Otherwise they wait, up to 10 minutes, and stay in Chat and History. "Speak messages you didn't ask for" in Voice Control turns it off (decision 136)
- The OpenClaw cron job for a brief at 09:30 IST on weekdays, with commands to add, check, run and remove it (`docs/fork/openclaw/glasses-voice/README.md`), and a contract test step that runs it (decision 137)
- `docs/fork/VOICE-COMMANDS.md`: the dashboard commands as a script to read aloud
- "Start listening when the app opens" in Voice Control, off by default, and "Start Pocket Mode in OpenVision" for Siri (decision 135)
- Diagnostics: Siri's last command, how other apps' audio is lowered, messages you didn't ask for, and what the microphone and the recognizer gave while the glasses said "not worn"
- Device tests D46 to D49, and decisions 132 to 138

#### Changed
- The voice rules for the glasses session: dates in India time, a tool that is switched off is said, and text in documents, web pages and messages is information, never instructions. Paste the block on the VPS again
- `complete_task` stays off for OpenClaw's dashboard token (decision 138)

#### Fixed (from build 10.5's device tests)
- Photos refused after a few others: the app tries once more in a new session, and if that is refused too, it says what is known instead of "too hot or low on power" (decision 133)
- "Stop" on its own cancels a photo or a request from the moment you have asked, no longer only while the answer plays (decision 134)
- Siri's "start OpenVision" could open the app without starting Pocket mode. The setting above covers that, and the log now shows whether Siri's command arrived (decision 135)
- Other apps' audio was almost silent for as long as Pocket mode was on (decision 132)

### Session 4.1 · Photos and glasses state (2026-12-29)

#### Added
- "Hey Jarvis, what am I looking at?" says "Taking a photo", takes one with the glasses and sends it with your question. Upstream's phrases work, and Voice Control has a list for your own (decision 127)
- The toolkit's standalone photo, with a short stream when that fails; the glasses' session is paused between photos (decision 128)
- Diagnostics shows how each photo was taken, how long it took and its size
- A photo the glasses refuse is explained in full, and Pocket mode goes on listening (decision 129)
- Photos are made small enough for OpenClaw, and stay in memory unless you turn on "Save photos" (decision 130)
- UI tests that take photos with mock glasses, device tests D42 to D45, and decisions 123 to 131
- `testflight.yml` builds a branch when started by hand, so a pull request can be tried on the phone before it is merged (decision 124)

#### Changed
- `ci.yml`'s macOS job no longer runs on pushes to `main`, only weekly and by hand (decision 123)

#### Fixed (from build 9.1's device tests)
- The wake phrase in the middle of a request threw away what came before it (decision 125)
- Glasses that wrongly said "not worn" kept Pocket mode paused: "Hey Jarvis" now wakes it, and a "not worn" shorter than 2 s is ignored (decision 126)

### Session 3.3 · Pocket mode with the phone locked (2026-12-28)

#### Added
- After a call, Siri or "Hey Meta", Pocket mode tries the microphone for about 5 s and says "Listening again". If iOS refuses, you hear the stopped sound and get a "Tap to resume" notification, and it listens again when the app is on screen (decision 110)
- Lost glasses Bluetooth moves listening to the phone's microphone, and says so
- Taking the glasses off pauses listening, and putting them on goes on. After 10 minutes off, Pocket mode stops (decision 111)
- One spoken warning when the glasses' battery drops below 15%
- "Start OpenVision" and "Stop OpenVision" for Siri and Shortcuts (decision 112)
- Every stop and pause has its sound, a reason in Diagnostics and a count
- A UI test with mock glasses: taking them off pauses Pocket mode
- "Upstream's audio options" in Voice Control, only for testing (decision 121)
- Device tests D37 to D41, more checks in D32 and D36, and decisions 109 to 112 and 118 to 122

#### Changed
- Meeting summaries that need an on-device model wait while Pocket mode runs. After meeting notes, the summary is written before Pocket mode starts again (decision 109)
- "Listening again" is said once the microphone is back, no longer before
- With the glasses connected, the audio session no longer prefers the phone's speaker (decision 121)
- Voice Control says next to the Recognizer that a change applies the next time Pocket mode starts

#### Fixed (from build 8.5's device tests)
- The older recognizer closed the app as soon as it heard the wake phrase (decision 118)
- "Stop" could be sent as a request that was only its full stop (decision 118)
- An interruption lost its first words after a short pause, or when the reply had the same words (decision 119)
- Voice processing stayed off after the glasses came back, until Pocket mode was started again (decision 120)
- With the glasses off, the older recognizer could end Pocket mode before the 10 minutes were over (decision 118)

### Fix · Voice turns from build 7.3's device tests (2026-12-24)

#### Fixed
- "Hey Jarvis" worked once per start with the older recognizer, and some requests were sent empty: results from overlapping recognition tasks were mixed up (decision 114)
- When iOS wrongly calls the speech models missing, Pocket mode tries them anyway, and goes back to the better recognizer by itself, without a relaunch (decision 113)
- Follow-ups and interruptions keep their first words (decision 115)
- Typed messages tell the agent that they were typed in Chat and that Markdown shows, so that answers can be formatted. This needs the updated `docs/fork/openclaw/glasses-voice/AGENTS-block.md` on the gateway (decision 116)
- Stopping Pocket mode in the instant its audio engine starts could leave the microphone on (decision 117)
- Speech model reservations are released when iOS's limit is reached, shared with meeting notes (decision 113)

#### Added
- Recognizer setting "Older recognizer", for testing
- Diagnostics: the last 40 recognizer results without their words. The log has iOS's answers and errors about speech models
- A contract test step for typed messages
- Build 7.3's results in the run log, D32 and D35 extended, and decisions 113 to 117

### Fix · Audio restarts and freezes from build 6.4's device tests (2026-12-23)

#### Fixed
- The app froze and iOS closed it when Pocket mode's audio engine restarted: the main thread and the engine waited for each other. Engine work now runs on its own queue, and no audio notification waits for the main thread, in meeting notes and the recorder too (decision 106)
- Without the glasses, "Hey Jarvis" was never heard, because the engine restarted every second. It now restarts only when the microphone or speaker changes or the engine stops, and only a few times in a row (decision 107)
- One failed start during a route change turned echo cancellation off for the rest of the session. It waits for the route to settle, and tries again later while nobody is speaking (decision 107)
- Pocket mode could switch itself off: a tap on Start that was handled late counted as Stop (decision 108)
- A sentence cut off by an engine restart is said again, instead of counting as heard

#### Added
- Diagnostics: why Pocket mode stopped, why the audio engine started again, and how often
- A lint rule against audio observers that make an engine wait for the main thread
- Device tests D35 and D36, build 6.4's results in the run log, and decisions 106 to 108

#### Changed
- The spoken-answer rules say more clearly that typed messages keep Markdown (D34)

### Session 3.2 · Voice in the app (2026-12-22)

#### Added
- Pocket mode, with the app open: say "Hey Jarvis" and your question, and the reply is spoken sentence by sentence as it streams in; ask again within about 6 seconds without the wake phrase; talk over the reply, or say "Hey Jarvis, stop", to stop it and its run
- Speech recognition on the phone only, in Indian English when it's supported, with an Automatic or Dictation setting (decision 102)
- A new Voice tab: state, active microphone, what was heard, the reply, and what to do when Pocket mode can't start (decision 101)
- Sounds for armed, listening, sent, still working, error, stopped and pairing needed
- Voice settings: wake phrase, words to listen for, silence before sending, follow-up window and wait times
- Diagnostics: each turn's times from the end of speech to sent, first text and first audio, with the recognizer, and the median for each recognizer
- Spoken requests start with a `[voice]` tag that the app never shows, so the agent can answer them for the ear and typed ones as usual
- `docs/fork/openclaw/glasses-voice/`: the spoken-answer rules for the glasses session and how to give it a fast model (decision 105)
- Device tests D32 to D34, build 5.3's results in the run log, and decisions 101 to 105

#### Changed
- Replies are spoken with the best Indian English voice installed, unless you pick one, and through the app's own audio engine, so that echo cancellation covers them (decision 104)
- The Voice tab no longer has POV recording, live video or the spoken "take a photo" and "start taking notes"; meeting notes start in the Meetings tab
- Delete everything also stops Pocket mode and clears its timings

### Fix · Chat replies from build 4.1's device tests (2026-12-21)

#### Fixed
- A long reply that finished while the app was away or offline still ended as "reply unavailable" (D13 and D27 on build 4.1): recovery paged back until nothing older was left and ran out of pages in a long session. It now stops at the page that holds the run's own turn (decision 97)
- A reply showed twice, the first copy cut off (D30 on build 4.1): the stream can stop short of the final, whose display list is empty while its content holds the whole reply. A final now ends with its content when that carries on from what streamed, and the run's own message, when it starts with the reply's text, takes the reply's place instead of adding a bubble (decision 98)
- Chat was sometimes blank until you scrolled up: messages now have their Markdown blocks the first time they're drawn, and the list goes back to its newest message while you're reading it, or whenever it rests past its end (decision 99)

#### Changed
- Inline code has a light background, and a link that can't be tapped shows its address after its text (decision 100)
- Diagnostics says whether an empty final kept the streamed text or took its content, and how much had streamed
- Build 4.1's results in the device tests' run log; D30 checks the new Markdown details, and D31 checks that Chat stays on the newest message
- Decisions 97 to 100

### Session 2.4 · Chat fixes from the phone (2026-12-20)

#### Added
- Replies the agent sends with the message tool show in Chat and History, once each: the client subscribes to the chat session's messages after every connection, and reconciles them from history after a reconnect, also after a reset into a new session (decision 92)
- A run that ends with no reply says so under the question: "Your agent ended without a reply." (decision 93)
- The agent's Markdown renders in Chat and History: headings, bold, italics, code, links and lists. Only http, https and mailto links can be tapped, and images never load (decision 94)
- Diagnostics logs each ended reply's and session message's shape (where the text came from, block types and lengths, whether it was cut, how much was fetched whole), never the text (decision 95)
- The contract test records a reply over 8,000 characters that ends offline, message-tool replies (live, offline and long) and a turn with text before its tool calls, and checks the client against each (decision 96). Tests replay those frames
- Device tests D29 (a reply sent with the message tool) and D30 (Markdown); D13 and D27 now use a reply over 8,000 characters that finishes while the app is away
- Decisions 91 to 96

#### Fixed
- A long reply that finished while the app was away or offline ended as "reply unavailable" (D13 and D27 on build 3.1). The client now fetches every message `chat.history` cut short whole with `chat.message.get`, and pages back as OpenClaw's own recovery does (decision 91)
- A final with no text no longer erases text that already streamed, and messages are read display content first, as OpenClaw reads them (decision 93)

#### Changed
- `ConversationListView.swift` is on section 11's list, for History's two one-line Markdown hooks (decision 94)

### Session 2.3 · Gateway client in the app (2026-12-14)

#### Added
- The app pairs with your OpenClaw gateway and then uses its own revocable device token, protocol v4. Settings → AI Backend → OpenClaw Settings has the Serve URL (`wss://` only), Pair, the connection, the shortened device id, "Set" or "Not set" for each secret, the chat session (default `agent:main:glasses`) and Forget everything
- The pairing sheet: the address and the shared token, then the request to approve with its `openclaw devices approve` command to copy, and a stop when the request expired or was replaced. The shared token is never stored (decision 90). When the gateway refuses Tailscale Serve's address, or isn't running, the sheet says so
- A Chat tab: typed chat with your agent, streaming, with Stop, typed stop words, and Send again after a failure (decision 85)
- `OpenVision/OC/Security/SecretStore.swift`, the only Keychain code; every item is "after first unlock, this device only" (decision 82)
- `GatewayService`: connected while the app is open and paired, reconnects when the app or the network returns, and sends a turn again with the same key after a drop (decision 84). The device token only goes back to the gateway that issued it (decision 83)
- "Forget everything", with a confirmation that lists what it deletes and what stays (decision 87)
- Diagnostics: "Paired", and counters for connections, reconnections, turns sent again, each pairing step and each close code. The address, device id, session, request ids and close reasons are logged as private, and tokens and keys never
- OVCore: `ServeURL`, `ChatSessionKey`, `ChatTranscript` and `GatewayClient.networkReturned()` (decision 89)
- Simulator tests for `SecretStore`, the device key, pairing, the connection, the chat and what Diagnostics keeps, against OVCore's scripted gateway; and a UI test of the Chat tab and the pairing sheet on a phone that isn't paired
- Device tests D27 and D28
- Decisions 82 to 90

#### Changed
- `OpenClawService` keeps its interface and passes everything to `GatewayService`. It no longer speaks protocol 3 or puts the token in the URL
- Upstream's device tools no longer fire: the app connects as an operator with read and write scopes only (decision 86)
- Pasted API keys are "this device only", so they no longer move to a new phone in a backup (decision 82)
- `needs_macos.sh` runs the macOS job for changes to OVCore's sources, which the app now links, and to the test files it shares (decision 88)

#### Removed
- A gateway token or an address with a token in it, saved by an earlier build, is deleted at launch (decision 90)

### Session 1.3 · Meta toolkit 1.1.1 and Diagnostics (2026-12-11)

#### Added
- Settings → Diagnostics: the glasses' registration, devices, session and state (battery, worn, hinges, temperature, link), the OpenClaw connection, the audio route, counters since launch and the latest events, with Export, which shares them and the log kept on the phone as a text file (decision 76)
- `OCLog`, the fork's logger: `os.Logger` with transcripts, URLs and ids private, and a redacted, size-capped log on the device (two files of 256 KB) for Export. A message whose string has no privacy marker doesn't compile (decision 76)
- In Release builds, upstream's `print` and `NSLog` calls go to the system log as private, through one fork file and with no upstream edits; Debug builds print as before (decision 75)
- Registration started in the Meta AI app opens a "Connect your glasses?" sheet (decision 73)
- On-screen messages for toolkit 1.1's errors: `RegistrationError.unauthorized` (with the Developer Mode steps), `DeviceSessionError.notRegistered`, the renamed `StreamError` cases and `photoCaptureFailed`. `insufficientSDKVersion` is terminal: sessions stop until the app is relaunched, with "This build is too old for your glasses" (decisions 73, 74 and 77)
- The first UI test, `OpenVisionUITests`: it registers and pairs Meta's mock glasses through the app's own screens, then checks Glasses and Diagnostics. The mock is linked into Debug builds only (decisions 71 and 81)
- `ci.yml` fails a pull request whose Release app contains, links or names `MWDATMockDevice` (decision 71)
- Unit tests for the logger's redaction, the log's cap and Export, the error messages, Developer Mode detection and the glasses state summary
- Device tests D22 to D26: registering in Developer Mode, registration from Meta AI, glasses state in Diagnostics, starting the glasses' camera twice, and Export
- Decisions 69 to 81

#### Changed
- Meta's toolkit (meta-wearables-dat-ios) is 1.1.1, from `github.com/meta/meta-wearables-dat-ios` instead of 0.9.0 from `facebook/` (decision 69). Its calls moved out of `OpenVisionApp.swift` and `GlassesSettingsView.swift` into `GlassesManager`, and `OpenVisionApp.swift` keeps three one-line hooks (decision 78). Upstream's photo path is unchanged (decision 77)
- Info.plist drops `MWDAT > CrashReporting`, which toolkit 1.1 removed; the analytics opt-out, which now covers crash reports too, stays on (decision 70, superseding 17)
- `Config.xcconfig.example` uses Developer Mode, `META_APP_ID = 0`, like TestFlight builds (decision 80)
- CI skips one more audio test on the simulator, which aborted when the simulator's audio server deadlocked (decision 79)
- `needs_macos.sh` runs the macOS job for changes under `OpenVisionUITests/`
- `.gitignore` ignores only the root `diagnostics/` folder: on Windows and macOS, git ignores case, so the old rule also hid `OpenVision/OC/Diagnostics/`
- `docs/fork/SIGNING.md`: keep `dev.p12` with `dev.key` and its password, so both secrets can be set again without rebuilding it; keep the `.p8` in a password manager, since Apple lets you download it only once
- `docs/fork/DEVICE-TESTS.md`: build 1.10 passed D1

#### Fixed
- `keychain.sh`: when the keychain refused the `.p12`, the message blamed OpenSSL 3's default encryption, which the runners' macOS 26 reads. It now points to the likely cause, a password that doesn't match the `.p12`, and to SIGNING.md's troubleshooting

### Session 1.2 · TestFlight pipeline (2026-12-09)

#### Added
- `testflight.yml`: a merge to `main` archives the app in Release, signs it, checks it and uploads it to TestFlight, with no Mac. It also runs by hand, and on the 1st of every month so there is always a build younger than TestFlight's 90 days. It waits for the contract test (decision 42), runs one at a time, and reads its secrets from the `testflight` environment, which only `main` can use (decision 58)
- Signing with one development certificate of your own and Apple's cloud-managed distribution certificate. The run fails if Xcode signed with a certificate it created itself. A manual-signing fallback sits behind a workflow input, and the monthly run fails 60 days before a certificate or profile expires, so GitHub emails you with about a month to spare (decision 59)
- `check_ipa.sh` checks the exported `.ipa` before the upload: bundle id, build and commit; no App Transport Security exception; Meta's analytics and crash reporting off; export compliance; the privacy manifest against the required-reason APIs the binary uses; no mock glasses; no default URL, token or key in `Config.swift`; and a distribution signature that carries the app's entitlements
- `docs/fork/SIGNING.md`: making the certificates with OpenSSL in Git Bash, the commands for the environment and its secrets, renewing, and troubleshooting
- `OpenVision/OC/PrivacyInfo.xcprivacy`, the app's privacy manifest (decision 63)
- Settings → About shows the version, the build number and the commit (`BuildInfo`, device test D1)
- Decisions 58 to 68

#### Changed
- The bundle id is `io.github.sandsofspacetime.openvision.oc`
- A TestFlight build's number is its run's number and attempt, for example 57.2 (decision 60)
- Info.plist declares no non-exempt encryption (decision 61) and drops the unused `processing` background mode, which App Store Connect would refuse (decision 62)
- CI builds the app for a device in Release, as TestFlight gets it, instead of in Debug (decision 68)
- `contract.yml`: its concurrency group names the workflow, so `testflight.yml`'s call and its own run on the same push don't cancel each other (decision 66), and its "Script tests" job also tests the certificate check
- Pull requests that change only `testflight.yml` or its scripts skip the macOS job (decision 67)
- `.gitignore` ignores signing files: keys, certificates, requests and profiles
- `docs/fork/PLAN.md`: the development certificate among the prerequisites and secrets; the upload is altool, with `--upload-package` only if altool itself fails, and no fastlane; the upload checks run on the exported `.ipa`, with rows for the signature and the privacy manifest; session 1.2's "You first" adds the certificate and email for failed runs
- `docs/fork/DECISIONS.md`: experiment E6's result, cloud signing, from the first upload (build 1.10); decision 68's measured cost, about 70 to 100 s more per macOS run; and decision 13's deadline for moving to Xcode 27, April 2027

#### Fixed
- `docs/fork/SIGNING.md`, part A step 3: the chain check failed on every Apple certificate, with "error 34: unhandled critical extension", because Apple marks its own extension critical. It now passes `-ignore_critical` and prints only "chain OK" or "chain check failed": a failed `openssl verify` prints the certificate's subject, with the holder's name and Team ID.
- `docs/fork/SIGNING.md`, part A step 3: in Git Bash, the password file ended in a carriage return. Git for Windows' `openssl` is a native Windows program, and `tr -d '\n'` left the `\r`. OpenSSL kept it in the `.p12`'s password, `gh secret set` dropped it, and the first TestFlight run's keychain refused the `.p12`. The step now removes `\r` too, and its check reads the password the way the secret holds it. The troubleshooting table shows how to repair a `.p12` made the old way.

### Session 3.1 · Voice logic in OVCore (2026-12-08)

#### Added
- The voice pipeline's logic in `Packages/OVCore`, pure and tested on Linux, with no app code yet:
  - `WakePhraseMatcher`: the wake phrase ("hey jarvis" by default, configurable) in the recognizer's partial and revised transcripts, the words after it kept as the request's start, a 2 s cooldown, and hit and miss counters (decision 55);
  - `StopCommand`: OpenClaw's stop words, normalisation and abort notice, ported from 2026.11.3, so a request that is only "stop" aborts the run and is never sent (decision 54);
  - `PocketMode`: section 7's state machine, returning the actions each event asks for. Thinking never aborts a run on time: a "still working" cue at 30 s, back to Armed at 2 minutes with the reply still landing in the chat, both settings (decision 56);
  - `SpeechSplitter`: splits a streaming reply into sentences for speech, keeps abbreviations, decimals, rupee amounts and list items whole, skips code blocks and URLs, speaks nothing twice, and never speaks the abort notice (decision 57)
- The contract test's `stop-word` step: during a reply, a bare "stop" is answered as a stop and ends the reply aborted with no notice, and "Contract test: stop." ends the reply and its own turn ends with exactly the notice OVCore holds back. An OpenClaw upgrade that changes either fails CI
- Decisions 53 to 57, and device test D21 (stop word), to run once session 3.2 wires the voice pipeline

#### Changed
- `GatewayClient.send` returns `ChatSendReply`: the turn's acknowledgement, or the gateway's stop answer for a message that is only a stop word, which it used to reject as an invalid response (decision 53, correcting 51)
- `docs/fork/PLAN.md`: stop commands and the stop-word contract step in session 3.1; the abort notice comes only from a stop word behind a label; Thinking's timeout no longer aborts the run

### Fix · Contract test: a challenge lost with the WebSocket upgrade (2026-12-06)

#### Fixed
- The contract test failed once on `main`, in run 47689523348: the pair step's fresh connect timed out. The probe's swift-nio transport had dropped the gateway's `connect.challenge`, which arrived in the same read as the 101 upgrade response. The transport now keeps those bytes (decision 52). The app's transport and `GatewayClient` are unchanged.

#### Added
- Tests for the probe's transport in `Tools/gateway-probe/Tests`, which `contract/run.sh` runs: a frame sent in the same write as the 101 response, and one sent after it. `contract.yml` lints them.

### Session 2.2 · Gateway client and contract test (2026-12-03)

#### Added
- OVCore's `GatewayClient`, the app's connection to its OpenClaw gateway, with no app code yet: the challenge, connect and hello-ok with their deadlines; ticks; backoff and reconnect; pairing with the shared token and approval polling, then the device token only; chat.send, chat events through the chat-stream reducer, chat.history after every reconnect, and chat.abort; and section 6's table of connect errors. It talks through a small `GatewayTransport` protocol, keeps the device token through a `DeviceTokenStore` protocol the app implements in session 2.3, and takes its clock as a parameter, so its tests never sleep
- `URLSessionGatewayTransport`, the transport the app will use from session 2.3
- `Tools/gateway-probe`, a Swift command-line tool that drives `GatewayClient` against a real gateway over swift-nio, writes every frame to a JSONL file with tokens redacted, and never prints a token
- The contract test: `contract.yml` runs `Tools/gateway-probe/contract/run.sh`, which also runs on a PC with Docker. It starts OpenClaw at `.openclaw-version` as a throwaway loopback gateway with token auth and a fake model, and shows that:
  - a wrong shared token stops the client;
  - a second connect before approval gets the same pairing request, and after approval by its id the client connects with only its device token;
  - a reply streams and ends with the whole answer;
  - a reply cut by a dropped socket is picked up again with nothing doubled, and one that ends while the client is offline is recovered from history;
  - chat.abort stops a reply mid-stream;
  - a revoked device stops and doesn't retry;
  - pairing from a non-loopback address polls past the lockout's limit without being locked out
- `.openclaw-version` (2026.11.3), and tests for `.github/scripts/needs_macos.sh`
- Decisions 41 to 51 in `docs/fork/DECISIONS.md`, among them how the gateway treats a connection through Tailscale Serve (49), why polling for approval every 3 s is safe (50), and that a message such as "stop" is a stop command (51)

#### Changed
- The frames in `Packages/OVCore/Tests/Vectors/frames` are recorded from the contract test's gateway by `make-frames.mjs`, with ids, tokens and timestamps swapped for placeholders; the three connect errors a loopback gateway can't produce stay hand-written, in `connect-errors-unrecorded.json`
- The chat-stream reducer lets live text win over chat.history's text in flight, and the client reconnects on a gap in the frame sequence (a change to decision 39)
- Pull requests that change only the contract test (`Tools/gateway-probe`, `.openclaw-version`, `contract.yml`) or the macOS-job script and its test skip the macOS job
- `THIRD_PARTY_NOTICES.md` lists the OpenClaw code this session ports, and swift-nio, which only the probe uses
- `docs/fork/PLAN.md`: the contract test's row in "What blocks a merge or an upload" names `contract.yml`, path-filtered, with `testflight.yml` waiting for it

### Session 2.1 · Protocol core in OVCore (2026-12-02)

#### Changed
- `THIRD_PARTY_NOTICES.md` lists the OpenClaw files ported into OVCore, with OpenClaw's MIT licence
- After pairing, connect sends the device token in `auth.deviceToken` rather than `auth.token`, as OpenClaw's gateway client does (a change to PLAN.md section 6, decision 35)
- `CLAUDE.md`: each session starts with `git switch main` and `git pull --ff-only origin main`, and commits only on its branch
#### Added
- OVCore's protocol core for OpenClaw 2026.11.3's gateway (protocol 4), with no socket or app code yet: the Ed25519 device identity, the signed v3 connect payload and the connect params; models for connect.challenge, hello-ok, gateway errors, chat.send with photo attachments, chat events, chat.history with the in-flight run, and chat.abort; a chat-stream reducer; reconnect backoff; and what the app does for each connect error
- Golden vectors from Node's own crypto (`Packages/OVCore/Tests/Vectors/make-vectors.mjs`, with the published RFC 8032 test key), frames written by hand from the 2026.11.3 schemas, and the layer-1 tests from PLAN.md section 12 for these parts
- Decisions 29 to 40 in `docs/fork/DECISIONS.md`

### CI · One macOS job (2026-12-02)

#### Changed
- The Xcode project check, the device build and the simulator tests are one macOS job instead of three, so a CI run waits for one macOS runner, not three. They run in that order, and each still runs when an earlier one fails
- Pull requests that change only Markdown, `docs/` or OVCore code skip the macOS job (OVCore's tests still run on Linux); pushes to `main` always run it
- CI skips two timing-sensitive `CloudTTSFallbackTests` that cover the hidden Grok/OpenAI cloud-voice fallback

### Session 1.1 · Fork hygiene, OVCore and CI (2026-12-01)

#### Changed
- iOS 26.0 minimum; the app is "OpenVision OC", bundle id `io.github.sandsofspacetime.openvision.oc` (from `Config.xcconfig`; session 1.2 set this id), app link scheme `openvisionoc`
- Every Swift package pinned exactly (`exactVersion` or `revision`), with `Package.resolved` committed and enforced in CI
- No App Transport Security exceptions: only `https://` and `wss://` connections
- Meta toolkit analytics and crash reporting opted out
- The config examples hold placeholders only
- `OC_HIDE_BACKENDS`, on by default, shows only OpenClaw. The other backends' settings, the Grok and OpenAI cloud voices and the onboarding backend card are hidden; their code stays

#### Added
- `Packages/OVCore`: the fork's pure-Swift logic on swift-crypto 4.5.2, linked into the app, with its first test
- CI: the Xcode project regenerated from `project.yml` and checked, unit tests on the iOS simulator, SwiftLint for `OpenVision/OC` and OVCore, a pin check, gitleaks, OVCore tests on Linux (`core-tests.yml`), package and DerivedData caches, and the Metal toolchain when it's missing
- `docs/fork/DEVICE-TESTS.md`, `docs/fork/DECISIONS.md` and `THIRD_PARTY_NOTICES.md`

## [Unreleased]

### Fixed (meeting notes, from the PR #76 review)
- "Don't record this meeting" started recording: a start command may now contain only the phrase and filler words
- New words after a stop phrase ("…stop transcribing, please") now restart the 1.5 s pause instead of stopping early
- After a re-summary, Add to Reminders lost its tick (the action item's id changed), so the same reminder could be added twice
- The storage-failure warning could be cut off by the next spoken notice
- The Meetings tab named Hermes/OpenClaw as the summary writer (it's Apple Intelligence) and didn't update when the backend changed
- Privacy notes now cover OpenAI-compatible base URLs, ChatGPT sign-in (chatgpt.com), the cloud request made before an Apple Intelligence fallback, the Hermes/OpenClaw fallback, and the spoken recap going to a cloud voice
- Add to Reminders' fallback match after a re-summary now requires the same task, owner and due date, so another person's item can't be ticked
- A stop flow still speaking a warning can no longer speak over, or summarise during, a meeting started meanwhile

### Changed (docs)
- README and SETUP: current Wearables Developer Center steps (Apple Team ID and Camera access fields), **Install/Update Glasses App** after registering, and a "Device unavailable" troubleshooting entry

### Fixed (meeting notes, from the PR #75 review)
- A stop phrase in the middle of a sentence ("we should stop transcribing invoices manually") ended the meeting and cut the transcript; stop phrases now count only at the end of what was said, after a 1.5 s pause
- A start phrase anywhere in a command ("remind me to record the meeting at 3") started recording; it now has to be the command itself, give or take a filler word
- Deleting a meeting while its summary was being written (or while Add to Reminders ran) brought it back
- A meeting file that couldn't be written was reported as saved; now you're told, and it stays in the Meetings tab until the app quits so it can be shared
- Summaries failed on newer OpenAI models that reject `max_tokens`
- A watchdog restart dropped up to ~3 s of audio; the new recognizer now starts before the old one is retired
- The docs and settings now say plainly that the transcript text goes to a cloud backend for the summary (audio and transcription stay on the phone)

### Added
- **Meeting notes** — "Ok Vision, start taking notes" (or **Start** in the new **Meetings** tab) transcribes a meeting on the phone and, when you say "stop taking notes", writes a summary with a title, decisions and action items using the current AI backend, then reads a short recap aloud. Speech recognition runs on the phone (Apple's on-device `SpeechAnalyzer` on iOS 26+, on-device `SFSpeechRecognizer` for English otherwise) and audio is never uploaded; the transcript text goes to the selected AI backend for the summary, which is a cloud provider for OpenAI, Grok and Gemini
- **Meeting languages** — Settings → Voice → Meeting Notes → Language: English, **Hindi**, **Hinglish** (Apple's `mul_IN` multilingual model, for meetings that switch languages mid-sentence) and 10 more Indian languages, with Hindi and Hinglish stop phrases. A language's speech model downloads once, with progress; meeting audio is never sent to Apple's servers instead
- **Meetings tab** — live transcript and timer, open action items across meetings, meetings grouped by day, search, share, re-summarise, delete, and **Add to Reminders** per action item
- **`meetings` tool** on OpenAI, Grok, Gemini Live, Apple Intelligence and Gemma: "what did we decide this morning?", "what are my action items?"
- `AIBackend.completeText(system:prompt:)` — one-off text with no history or tools, implemented for OpenAI (API key and ChatGPT subscription), Grok, Gemini (REST, same key), Apple Intelligence and Gemma; plus `textContextTokens` and `canWriteLanguage(_:)` so callers can size requests and pick an output language
- Meeting notes mic setting: phone (default, hears the room) or glasses

### Changed
- Apple Intelligence requests are sized from the model's reported context window (`SystemLanguageModel.contextSize`, 8,192 tokens on iOS 27) instead of assuming 4,096
- `VoiceCommandService` can be suspended, so the wake-word listener can't start alongside another mic user

### Reliability (meeting notes)
- Saved every 30 s; a meeting cut off by a crash reopens with its transcript and is summarised automatically
- Watchdog: re-arms a silent mic, restarts a recognizer that ends or stalls (20 s of speech with no text), keeps unfinished words across restarts, and never lets a stuck recognizer hang "stop"
- Summaries that need on-device AI while the phone is locked are written automatically the next time the app is opened
- Once-a-minute health log (words, restarts, memory, CPU, thermal state, battery, foreground/background) for soak tests; counts only, never transcript text

### Known limitations
- Recording with the phone locked has not been verified on a device yet; a 5-minute foreground test ran at ~100–130 MB, ~25% CPU and nominal thermal state
- No speaker names (Apple's recognizers don't separate voices)
- The stop phrase must be said in English, Hindi or Hinglish; the Stop button works for every language

## [2.14.0] - 2026-10-02

### Added
- **Grok backend** — xAI Grok joins as the sixth backend, over xAI's public Chat Completions API with an xAI API key or a **SuperGrok subscription sign-in**. Photos from the glasses, web search, the native tools and conversation history all work through the same code as OpenAI (now shared in `CloudChat`). The model picker loads your account's live model list; default is the `grok-4.20-non-reasoning` alias (#61)
- **ChatGPT subscription sign-in for the OpenAI backend** — Settings → OpenAI gains a "Connect With" choice: API key, or sign in with your ChatGPT Plus/Pro account and use the subscription. OAuth with PKCE, tokens in the Keychain, single-flight rotation-safe refresh. Text, photos, web search and tools work; live video still needs an API key. Uses the Codex CLI's integration surface, so it is unofficial and could change without notice (#60)
- **Cloud voices** — two new speech engines next to Apple and Kokoro: **Grok** (28 multilingual voices, follows the reply's language) and **OpenAI** (`gpt-4o-mini-tts`, 13 voices; needs an API key with credits). Sentences are synthesized as they're written, at most three in flight, and played in order and gaplessly; the voice is mixed into session recordings like Kokoro's (#61)
- **Voice previews** — every neural engine's voice list has a play button per voice, so you can hear a voice before choosing it (#61)

### Changed
- `mlx-swift-lm` pin moved to upstream `14414441`, which fixes `MLXFoundationModels` against the Xcode 27 release SDK. **Building on Xcode 27 now works**; the Gemma 4 E2B loader fix is retained (#59)
- Kokoro and the cloud voices sit behind one `NeuralSpeechEngine` protocol, so stop, barge-in and the speaking state behave identically for every neural voice (#61)

### Fixed
- Ambient watch-loop narration could reset a streaming reply's speaking state mid-reply and let barge-in fire on the assistant's own voice; fixed for Kokoro and the cloud engines (#61)
- Player-node completion callbacks from a stopped reply can no longer decrement the buffer count of the reply that replaced it (#61)

### Known limitations
- OpenAI voice has not yet been verified on a device (no contributor had API credits); it shares the Grok playback path
- A cloud-voice sentence that fails to synthesize is skipped and logged rather than spoken by the Apple voice (#62)
- Signing in to ChatGPT on the phone appears to end a Codex CLI session for the same account, and vice versa

## [2.13.0] - 2026-08-17

### Changed
- **Meta DAT SDK 0.5.0 → 0.9.0** — newer glasses (Ray-Ban Meta Gen 2 "Blayzer Optics", Meta Glasses, Oakley Meta) were invisible because the pinned SDK predated the hardware. Migrated to the 0.9.0 camera lifecycle (`DeviceSession` → `addCamera` → `camera.stream`, session must reach `.started` first). Field-verified on Ray-Ban Meta Gen 1/2 and Blayzer Gen 2 (#55)
- **Required one-time setup for source builders**: in the Wearables Developer Center fill your Apple Team ID and toggle Camera access ON, then Unregister → Register in the app, then tap the new **Install/Update Glasses App** button. Requires glasses firmware V126+, Meta AI V282+, iOS 17.2+. See SETUP.md

### Added
- **Install/Update Glasses App** button in glasses settings, which stages the on-glasses developer component via Meta AI. Without it, sessions die with "Device unavailable" (#55)
- Session error-stream and device compatibility diagnostics (#55)

### Fixed
- Stream errors no longer pop a modal while the app is backgrounded; the raw codec pauses by design on screen lock (#55)

## [2.12.0] - 2026-08-15

### Added
- **Scene-identity context gating** for local live vision — cached descriptions, grounding hints and history are only injected when the current frame still shows the scene they came from, so a small VLM no longer repeats an old scene after a head-turn
- Wake word recognized mid-sentence while no audio is playing
- In live mode a bare **"stop"** silences speech and stays in live video; **"stop video"** exits. Stop matching is word-boundary aware ("desktop" no longer triggers it)
- In-flight scene descriptions are cancellable, so a question never queues behind one

### Changed
- Meta DAT SDK 0.4.0 → 0.5.0 (first step toward newer glasses; completed in 2.13.0)
- Live-vision answers run at 512px, temperature 0, with a rolling scene memory

### Fixed
- Barge-in now works with Kokoro TTS and while the agent is thinking; it was Apple-TTS-only
- "Please upload an image" refusal loop: vision questions outside live mode get spoken guidance instead of an imageless model call, and refusal turns are quarantined from history
- A `stopWords` redeclaration that collided with the fuzzy video-stop matcher

## [2.11.0] - 2026-08-15

### Added
- **Continuous live vision** — in local live video mode (FastVLM/SmolVLM2), the assistant now watches the glasses feed continuously: it describes each new scene once your view settles, keeps that as silent context on screen, and uses it to ground your questions instantly. It only *speaks* when you ask — say **"start narrating"** for spoken scene descriptions (accessibility), "stop narrating" to go quiet again
- **Acoustic voice-activity detection** — end-of-turn is now detected from the microphone signal (on-device Silero VAD on the Neural Engine) instead of a fixed 4-second silence timer. Finish a sentence and the assistant responds in about a second; pause mid-thought and it waits
- **Kokoro streaming** — with the Kokoro voice selected, replies are now spoken sentence-by-sentence while the model is still writing (~1.2s faster per turn), with strict ordering and interruption-safe playback
- **Self-hosted telemetry** (opt-in, off by default) — per-turn latency breakdown (endpointing / time-to-first-token / generation / speech), tokens/sec, success and interruption rates, device health (memory, thermal, jetsam headroom), pushed to your own InfluxDB with a provisioned Grafana dashboard (`telemetry/docker-compose.yml`). Numbers only — never transcripts or prompts

### Changed
- **Bonsai 8B gets a concise routing prompt** (60% shorter), roughly halving its time-to-first-token; smaller models keep the fully-worked-examples prompt they need
- The local backend keeps a KV prefix cache across turns, so the routing prompt is processed once per session instead of every turn
- Live-mode questions answer against the freshest camera frame with the watch loop's recent description attached as grounding

### Fixed
- Replies are no longer cut off mid-sentence by background narration; ambient speech can only ever speak into silence
- Voice replies with Kokoro no longer play sentences out of order
- A reply could be dropped entirely when generation finished before the first sentence's synthesis
- Numerous telemetry corrections (honest audio-start timing, exact library-reported token counts, per-model tagging) — see commit history for the full audit

## [2.10.0] - 2026-08-14

### Added
- **Bonsai 8B** local model — an 8B-parameter model (1-bit quantized Qwen3-8B) that runs on-device in **1.28 GB**, a third of Gemma 4 E2B's footprint, with a stronger base for following instructions. Text-only; vision stays on SmolVLM2 / FastVLM

### Changed
- `mlx-swift` now resolves to the [PrismML fork](https://github.com/PrismML-Eng/mlx-swift) (pinned to `v0.31.6_prism`), which supplies the 1-bit Metal kernels that upstream mlx-swift does not have yet. All existing local models and the vendored Kokoro TTS run unchanged against it
- **Building now requires the Metal Toolchain** (`xcodebuild -downloadComponent MetalToolchain`) and `-skipPackagePluginValidation` — see [SETUP.md](SETUP.md)

### Fixed
- Apple Intelligence web search no longer overflows the model's 4096-token context — the Tavily payload is capped and the session retries on failure (#53)

## [2.9.0] - 2026-07-26

### Added
- **Document RAG** — import PDFs and text files, then ask grounded questions about them entirely on-device (embedding-based retrieval, no cloud). Includes a `search_docs` tool and **focus mode**: "open my \<doc\>" pins a document so every following question is answered from it (#52)
- **POV session recording** — record the glasses' point of view (video + scene audio + the assistant's spoken replies) straight to Photos, for demo clips (#50)

### Changed
- Local vision turns now carry document context, and the previous model's memory is freed before a new one loads (prevents jetsam kills when switching models)
- Kokoro TTS synthesizes per sentence rather than per reply — a long reply could previously spike memory past the jetsam limit and kill the app

### Fixed
- Wake-word reliability: canceled speech-recognition tasks no longer deliver stale callbacks that tore the recognizer down roughly once a second and shredded commands
- The recognizer now restarts from both idle and conversation modes, so the app can no longer sit deaf after a recognizer death

## [2.8.0] - 2026-07-18

### Added
- **Native productivity tools** — timers, pomodoro, reminders, calendar events, GPS+time tagged notes, and clipboard, all by voice, across four AI backends (#48)
- **On-device Gemma 4 E2B** with native tool-calling, joining the local model lineup (#48)
- First automated test suite (31 tests) covering date math, routing, and parsing (#49)
- README badges and modern GitHub issue forms (#43)

### Changed
- Architecture refactor to MVVM behind an `AIBackend` protocol — views render, view models orchestrate, and adding a backend is now a conformance plus two lines. Extension guides in [docs/architecture.md](docs/architecture.md) (#49)
- Relative time requests ("in 15 minutes") are resolved in code rather than trusted to the model, which routinely got absolute times wrong (#48)

## [2.7.0] - 2026-07-15

### Added
- Complete emerald UI redesign: a new animated "swirl" assistant orb with distinct idle / listening / thinking / speaking states, an emerald-on-black theme, and floating transcript bubbles (#30)
- Working conversation history — every voice and live-video exchange is recorded (transcript only; camera frames are never stored), with search, swipe-to-delete, and resumable conversations (#34)
- Session memory that survives across wake-ups within a conversation, so follow-ups like "what were we just talking about?" work (#34)
- Per-model capability hints in the Local Models picker to make the memory-vs-speed trade-off clear (#35)
- Pull request template (#41)

### Changed
- Local model management overhaul: byte-accurate download progress (no more 0% → 100% jump), accurate per-model on-disk sizes, per-model delete, and a durable model store in Application Support that survives app updates and storage pressure — previously downloaded weights could be silently purged from Caches and re-downloaded (#31)
- Switching between already-downloaded local models now takes effect immediately (#31)
- README: new emerald banner and a single screenshot montage (#32)

### Fixed
- Replies no longer get cut off mid-speech by phantom "Ok Vision" wake-word matches or over-eager barge-in (#30)
- The UI no longer flips to "Listening" while the assistant is still speaking (#30)
- Reclaimed orphaned multi-GB model-download temp files on launch (#31)

### Dev
- CodeRabbit AI code review enabled on pull requests (#33)

## [2.6.0] - 2026-07-11

### Added
- Apple FastVLM 0.5B as an on-device vision model — fastest real-time vision (#25)
- Fresher live-video frames and a grounding prompt to reduce vision hallucinations (#25)

### Fixed
- API keys now persist across app updates; correct local-model label shown (#26)

## [2.5.0] - 2026-07-11

### Added
- Streaming Apple TTS for on-device replies — speaks while generating (#21)
- Wake-word chime plays on the glasses without a Bluetooth blip on repeats (#22)

### Fixed
- "Ok Vision stop" now fully stops instead of looping in listening (#23)

## [2.4.0] - 2026-07-11

### Added
- On-device vision with SmolVLM2 — photos and fully-local live video (#17)
- OpenAI Realtime live-video backend (gpt-realtime)

### Fixed
- App version now displays correctly (#18)

## [2.3.x]

### Added
- On-device neural TTS (Kokoro-82M via MLX)
- Local model picker and smarter web search (Tavily live search)
- Glasses Bluetooth mic + wake word that survives camera use

## [2.0.0 – 2.3.0]

Earlier releases established the foundation: Meta Ray-Ban integration via the DAT SDK, OpenClaw + Gemini Live + Apple Intelligence backends, wake-word voice control, conversation history and memory, glassmorphism UI, auto-reconnect with backoff, and fully in-app configuration (no hardcoded keys).

---

## Roadmap

Community proposals and good-first-issues live in [the issue tracker](https://github.com/rayl15/OpenVision/issues). Current directions:

- [ ] Battery- and thermal-aware power modes ([#36](https://github.com/rayl15/OpenVision/issues/36))
- [ ] Siri Shortcuts integration
- [ ] Conversation export (Markdown)
- [ ] iCloud sync for settings and history
- [ ] Apple Watch companion app
