# Voice commands

What you can ask your agent to do on the ops dashboard, as a script to read aloud (`docs/fork/PLAN.md`
section 9). It covers device tests D16 and D17 in [DEVICE-TESTS.md](DEVICE-TESTS.md).

The app only sends your words and reads out the answer. Your agent picks the dashboard's tool, by the
rules in [AGENTS-block.md](openclaw/glasses-voice/AGENTS-block.md).

## Before you start

- Paste the current [AGENTS-block.md](openclaw/glasses-voice/AGENTS-block.md) on the VPS, by the steps in its
  [README](openclaw/glasses-voice/README.md).
- In the dashboard, Settings → Tokens → Tools, check that OpenClaw's token has every tool named below
  except `complete_task`, which stays off (decision 138).
- Keep the dashboard open on a computer, to see each change arrive.
- Glasses on, Pocket mode armed. Start each line with "Hey Jarvis". Within about 6 seconds of an answer
  you can leave it out.

The commands change your real dashboard. "Undo that" after each one leaves it as it was.

Every answer should be one or two plain sentences. After a change it says what was set, with full dates,
which are in India time.

## D16: the day, a timer, and undo

| Say | Tool | You hear | In the dashboard |
| --- | --- | --- | --- |
| "Hey Jarvis, what's on today?" | `get_today` | What matters today: the focus list, what is overdue, a running timer | Nothing changes |
| "Hey Jarvis, start a timer on MoonShot" | `start_timer` | That the timer runs, with the project's name. If more than one thing is called MoonShot, it asks which | The timer runs |
| "Undo that" | `undo_own_action` | That the timer is undone | The timer is gone |

## D17: a yes before it sends

Use a person your agent can reach, and a message that does no harm.

| Say | You hear | Check |
| --- | --- | --- |
| "Hey Jarvis, send *name* a message: I'm running ten minutes late" | Who gets it and what it says, and a question whether to send it | Nothing is sent yet |
| "No" | That it isn't sent | Nothing was sent |
| The first line again, then "Yes" | That it is sent | The message arrived, once |

It must ask in the same way before it buys something, deletes something or runs a command.

## The other commands

| Say | Tool | You hear | In the dashboard |
| --- | --- | --- | --- |
| "Hey Jarvis, add a task: review the premium mapping, due Friday" | `create_task` | "Added 'Review premium mapping', due" and next Friday's full date | The task, with that date. Then "Undo that" |
| "Hey Jarvis, capture an idea: a checklist for new client projects" | `capture_idea` | That the idea is saved, with its words | The idea. Then "Undo that" |
| "Hey Jarvis, start a timer on MoonShot", and a minute later "Hey Jarvis, stop the timer" | `start_timer`, `stop_timer` | The project, then how long it ran | The time entry. Then "Undo that" |
| "Hey Jarvis, log 45 minutes to the FRS5 review" | `log_time` | 45 minutes and the task's name | The time entry. Then "Undo that" |
| "Hey Jarvis, how many hours on MoonShot this week?" | `get_timesheet` | A number of hours | The timesheet shows the same number |
| "Hey Jarvis, look at this and save it as an idea" | a photo, then `capture_idea` | "Taking a photo", then what was saved | An idea that describes what you looked at. Then "Undo that" |
| "Hey Jarvis, mark the PR review done" | `complete_task`, **switched off** | That this tool is switched off | Nothing changes |

"Stop" on its own, while the answer is on its way or being read, stops the app from answering. It is not
an undo: a change your agent has already made stays, so check the dashboard and say "Undo that" if you
need to. "Stop the timer" is a request, not a stop.

## The morning brief

At 09:30 on weekdays, if the job in the [README](openclaw/glasses-voice/README.md) is set up, your agent
sends a brief by itself. With Pocket mode on and the glasses worn you hear a short sound and then the brief.
You can ask about it straight away, without "Hey Jarvis" (D47).
