# Voice rules and a fast model for the glasses session

What to set up on the VPS so that `agent:main:glasses` answers briefly, in speakable sentences.
Checked against OpenClaw's docs and source at `v2026.11.3` (`.openclaw-version`). The app needs no
change. Run the commands as the user OpenClaw runs as; none prints a token, an address or an id.

The rules are a block in the main agent's `AGENTS.md`, not a skill: `AGENTS.md` is in the prompt of
every turn, while a skill costs a tool call to read (decision 105). They are scoped by session key,
so your other sessions keep their style.

## 1. The rules

1. Find the main agent's workspace. It is `~/.openclaw/workspace` unless this prints another path:

   ```bash
   openclaw config get agents.defaults.workspace
   ```

   Use that path here:

   ```bash
   WORKSPACE=~/.openclaw/workspace
   cp "$WORKSPACE/AGENTS.md" "$WORKSPACE/AGENTS.md.before-glasses"
   ```

2. Find the message-tool rule you added earlier, and delete those lines in an editor. The block
   replaces it.

   ```bash
   grep -n -i "message tool\|glasses" "$WORKSPACE/AGENTS.md"
   ```

3. Add the whole of [AGENTS-block.md](AGENTS-block.md) to the end of `AGENTS.md`, its two comment
   lines included.
4. Check that it's there once, and that the file is under OpenClaw's limit of 20,000 characters:

   ```bash
   grep -c "glasses-voice: start" "$WORKSPACE/AGENTS.md"   # 1
   wc -m < "$WORKSPACE/AGENTS.md"                          # less than 20000
   ```

The next turn uses it.

## 2. A fast model and low thinking

`sessions.patch` changes one session and leaves the main session alone. Pick a model from
`openclaw models list`, in the form `provider/model`:

```bash
MODEL=provider/model
openclaw gateway call sessions.patch \
  --params "{\"key\":\"agent:main:glasses\",\"model\":\"$MODEL\",\"thinkingLevel\":\"low\"}" \
  > /dev/null && echo "set" || echo "not set"
```

Check it from the app's Chat tab, which uses the same session: send `/status`. It names the model and
the thinking level. If the model can't do `low`, OpenClaw uses the nearest level it has.

A reset of the session (`/new`) may drop these: send `/status` again after one.

## 3. Undo

```bash
openclaw gateway call sessions.patch \
  --params '{"key":"agent:main:glasses","model":null,"thinkingLevel":null}' \
  > /dev/null && echo "cleared" || echo "not cleared"
```

For the rules, delete the block between its two comment lines.

## If replies are still slow

Only if D7 misses its 4 seconds and Diagnostics shows most of the time between "sent" and "first
text": the main agent's larger context may be the reason. Then make a dedicated agent with its own
small workspace, holding only this block with its session key changed, and set the app's session key in
Settings, AI Backend, OpenClaw Settings to `agent:<its id>:glasses`. Read OpenClaw's multi-agent docs
first: a second agent also changes who owns the default agent's settings. The app needs no other change,
but the new agent has its own memory and tools.

A session can also turn on a skill that the agent's list leaves out (`toolOverrides.skills` in
`sessions.patch`), at the cost of a tool call per read.
