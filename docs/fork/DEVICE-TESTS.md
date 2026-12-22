# Device tests

The checklist from `docs/fork/PLAN.md` section 12 (layer 5). Run it on the iPhone 14 with the
glasses for each build that changes voice, glasses or gateway code, and run the full list before
a phase is called done. Record every run in the log below. A failed test becomes the first task
of the next session, together with the exported diagnostics log (`diagnostics/`, ignored by git).

## Checklist

| # | Test | How | Pass when |
| --- | --- | --- | --- |
| D1 | Install | Install from TestFlight, open About | Version, build number and commit shown |
| D2 | Pair | Fresh install, pair, approve on the VPS | Connected within 10 s of approval; `openclaw devices list` shows OpenVision OC with `operator.read` and `operator.write` only |
| D3 | Restart and update | Force-quit and reopen; later, install the next build | Connects without pairing again |
| D4 | Revoke | Revoke the device on the VPS | Within a minute the app stops retrying and asks you to pair again |
| D5 | Audio route | Glasses on, start Pocket mode | The glasses show as the input on screen; earcons play in the glasses |
| D6 | Wake word | "Hey Jarvis, what time is it?" 10 times, phone unlocked | At least 9 of 10 trigger, and the reply plays in the glasses |
| D7 | Latency | 10 short questions; read the timings in Diagnostics | Median from end of speech to first audio is 4 s or less |
| D8 | Pocket mode | Phone locked in a pocket; ask something every 5 minutes for 30 minutes | Every request answered |
| D9 | False wakes | One hour of normal conversation or a podcast while armed | 1 false wake or fewer on the Diagnostics counter |
| D10 | Barge-in | Ask for a long answer, then talk over it | Playback stops within about half a second; the new request runs; the old run shows as aborted |
| D11 | Follow-up | Ask, then ask again within 6 s without the wake phrase | The second question is handled |
| D12 | Photo | "Hey Jarvis, what am I looking at?" | "Taking a photo" plays first; the answer describes the scene; the camera LED is on only briefly |
| D13 | Network drop, long reply (from session 2.4) | In Chat, send "Write a detailed guide to planning two weeks in Kerala, in 12 numbered sections with headings and several paragraphs each. Answer directly in this chat; don't use any tools." When the first words appear, turn on Airplane mode; wait 2 minutes, long enough for the reply to finish, then turn it off | The whole guide shows once, all 12 sections, with no "reply unavailable". In an exported Diagnostics (D26), its line reads "Reply ended: final" with over 8,000 characters and "fetched whole 1" or more. If it shows fewer than 8,000 characters, the reply was too short to test this: ask again with four paragraphs per section. OpenClaw shows one run |
| D14 | Interruptions | A phone call, Siri, then "Hey Meta", each while armed | After each, either "listening again" and the wake word works, or within a few seconds a "Tap to resume" notification that restores listening when tapped; record which |
| D15 | Glasses off and on | Take the glasses off, then put them back on | Listening pauses, then resumes |
| D16 | Dashboard | "What's on today?", "Start a timer on MoonShot", "Undo that" | The brief is spoken; the timer appears in the dashboard, then disappears |
| D17 | Confirmation | Ask the agent to send a message to someone | It asks for a spoken yes before sending |
| D18 | Network and telemetry | Turn on [App Privacy Report](https://support.apple.com/102188) (Settings → Privacy & Security), use the app for a day | The app's network activity shows only your tailnet host and any model download you started; no Meta domains |
| D19 | Battery | One hour of Pocket mode from full charge | Phone and glasses percentage used, recorded in section 14 |
| D20 | Forget everything | Tap it and reopen the app | First-run screen and pairing needed; then remove the old device on the VPS |
| D21 | Stop word (from session 3.2) | Ask for a long answer and say "Hey Jarvis, stop" while it plays; ask something slow and say "Hey Jarvis, please stop" before the answer starts; say "stop" alone while armed | Both times playback stops or never starts, and the run shows as aborted in the chat; no "stop" message appears in the chat, and "Agent was aborted" is never spoken; "stop" alone while armed does nothing |
| D22 | Register in Developer Mode (from session 1.3) | Developer Mode on in Meta AI (Settings → App Info, tap the version 5 times); in the app, Settings → Glasses → Register App, approve in Meta AI | Back in the app, Glasses shows "Registered" and 1 connected device. If it shows "Meta didn't let this app register", follow the steps in the message |
| D23 | Registration started in Meta AI (from session 1.3) | Unregister in the app, then start the connection from Meta AI's list of apps | The app opens with "Connect your glasses?"; Connect registers it, and Not now returns to Meta AI without registering |
| D24 | Glasses state (from session 1.3) | Settings → Diagnostics with the glasses on, then fold them, then take them off | Diagnostics shows the battery, "worn", "open" and "connected", then "folded", then "not worn", within a few seconds of each change |
| D25 | Glasses camera, twice (from session 1.3) | Settings → Glasses: Start Camera Stream, Capture Photo, Stop Camera Stream, then Start Camera Stream and Stop Camera Stream again | Streaming shows Active and the glasses' camera light comes on both times; Diagnostics shows 2 glasses sessions started and none that didn't start. Note whether Capture Photo gave a photo (Photos from the glasses: 1) or "Couldn't take a photo", for session 4.1 |
| D26 | Diagnostics export (from session 1.3) | Settings → Diagnostics → Export, save to Files, open the file | A text file named `OpenVisionOC-diagnostics-…txt`: build, glasses, connection and counters, then the log. No transcript, URL, tailnet name or device id in it |
| D27 | Leave during a long reply (from session 2.4) | In Chat, send "Write a detailed guide to planning two weeks in Kerala, in 12 numbered sections with headings and several paragraphs each. Answer directly in this chat; don't use any tools." When the first words appear, go to the Home Screen; wait 2 minutes, long enough for the reply to finish, then come back | The whole guide shows once, all 12 sections, with no "reply unavailable". In an exported Diagnostics (D26), its line reads "Reply ended: final" with over 8,000 characters and "fetched whole 1" or more. If it shows fewer than 8,000 characters, the reply was too short to test this: ask again with four paragraphs per section |
| D28 | Stop a reply (from session 2.3) | In Chat, ask for a long answer and tap Stop; ask again and send "stop" | Both replies end as "Stopped", and the next question is answered |
| D29 | A reply sent with the message tool (from session 2.4) | In Chat, send "Use the message tool to send me a three-line haiku about the monsoon, then end your turn without any other reply." with the app open. Send it again, go to the Home Screen as soon as it's sent, wait 30 s and come back | Both times the haiku shows once in Chat and once in History, with no "reply unavailable", no empty bubble and no "Your agent ended without a reply." In Diagnostics, a "Session message" line for each |
| D30 | Markdown (from session 2.4) | In Chat, send "Show me a Markdown sample: a heading, a sentence with bold, italics and inline code, a link to https://example.com, a link to tel:+10000000000, an image from https://example.com/a.png, a bulleted list and a numbered list. Answer directly in this chat; don't use any tools." Then open the conversation in History | In Chat and History the heading, bold, italics, code and both lists render, and no `**`, `#` or backtick shows. The reply shows once, whole. Inline code sits on a light background. Tapping the https link opens it; the tel link shows as plain text with its address after it, as in "phone link (tel:+10000000000)", and can't be tapped; no image loads |
| D31 | Chat stays on the newest message (from fix-chat-replies) | In Chat, send the D30 prompt, then the D13 prompt with the app open. While the guide streams, tap the message field so the keyboard opens, then close it. When it ends, send "Thanks". Scroll up to an earlier reply, then back down | The newest message stays in view while replies grow and the keyboard opens and closes, and Chat is never blank; you can scroll up to read, and back at the bottom the newest message shows |
| D32 | Recognizer switch (from session 3.2) | In Settings, Voice Control, set Recognizer to Dictation, start Pocket mode and ask "Hey Jarvis, what time is it?"; stop, set it back to Automatic and ask again | Each time you hear an answer, and Diagnostics, Voice names DictationTranscriber for the first turn and the recognizer Automatic picked for the second |
| D33 | Spoken message-tool reply (from session 3.2) | Start Pocket mode and say "Hey Jarvis, use your message tool to send the reply: the tests passed" | You hear the message once, and it shows once in Chat |
| D34 | Spoken and typed styles (from session 3.2; needs `docs/fork/openclaw/glasses-voice` set up) | Say "Hey Jarvis, give me three tips for a rainy day", then type "Give me three tips for a rainy day as a bulleted list. Answer directly in this chat; don't use any tools." in Chat. Open both in History | The spoken answer is one or two plain sentences; the typed one is a formatted list. "[voice]" shows nowhere in Chat, History or the Voice tab, and is never spoken |

## Run log

| Build | Date | Tests run | Result | Notes |
| --- | --- | --- | --- | --- |
| 1.10 | 2026-12-11 | D1 | Pass | The first TestFlight build (session 1.2, toolkit 0.9.0): About shows the version, build number and commit |
| 2.4 | 2026-12-14 | D1, D22, D23, D24, D25, D26 | Pass | Session 1.3's build, toolkit 1.1.1, commit `b8d80be`. D25: Capture Photo gave a photo, for session 4.1 |
| 3.1 | 2026-12-18 to 2026-12-20 | D1, D2, D3 (restart), D4, D20, D26, D28 | Pass | Session 2.3's build 2.14.0 (3.1), commit `320936d`. D3's second half, installing the next build, waits for session 2.4's build |
| 3.1 | 2026-12-18 to 2026-12-20 | D13, D27 | Fail | Both ended as "reply unavailable" instead of the reply. D27 passed only when you came back while the reply was still streaming. Fixed in session 2.4 |
| 4.1 | 2026-12-21 | D3 (update), D29 | Pass | Session 2.4's build 2.14.0 (4.1), commit `7baa3d0`. D3: installed over 3.1 and connected without pairing again |
| 4.1 | 2026-12-21 | D13, D27, D30 | Fail | D13 and D27 still ended as "reply unavailable": Diagnostics showed "unavailable: history-limit-reached" for every recovery, because the session's history runs past 10 pages. D30 showed the reply twice, the first copy cut off. Also, after some replies the Chat tab was blank until you scrolled up. Fixed on the fix-chat-replies branch |
| 5.3 | 2026-12-22 | D1, D2, D3 (update), D4, D13, D20, D26, D27, D28, D29, D30 | Pass | The fix-chat-replies build 2.14.0 (5.3), commit `2be6895`. Gate 2 passed |
| 5.3 | 2026-12-22 | D31 | Fail | One step failed: in a long chat, opening the keyboard left Chat blank until you scrolled up. Carried over (PLAN.md section 13), so session 3.2 doesn't fix it |
