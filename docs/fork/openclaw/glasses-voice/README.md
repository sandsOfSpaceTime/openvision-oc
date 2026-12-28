# Voice rules and a fast model for the glasses session

What to set up on the VPS so that `agent:main:glasses` answers spoken requests briefly, in sentences
that sound right read aloud. Checked against OpenClaw's docs and source at `v2026.11.3`
(`.openclaw-version`).

Chat and voice share that session. The app starts every spoken request with `[voice]` and never shows
the tag; OpenClaw's own web interface does. The rules apply only to messages with the tag.

What you type in the Chat tab goes with a work context instead: page "OpenVision Chat", display
"Markdown". OpenClaw adds it to the message the model sees, and shows only your text. The block tells the
agent to answer those messages in its usual formatted style (decision 116). If you pasted an earlier
version of the block, replace it with this one.

The rules are a block in the main agent's `AGENTS.md`, not a skill: `AGENTS.md` is in the prompt of
every turn, while a skill costs a tool call to read (decision 105).

OpenClaw runs in Docker, so every command goes through `docker exec`. In one VPS shell, set these first
(PLAN.md section 3). The commands print only their answer, never a token, an address or an id.

```bash
OC=<the name docker ps shows>
PORT=<the gateway's port>
```

## 1. The rules

1. Find the main agent's workspace. The path is inside the container:

   ```bash
   WORKSPACE=$(docker exec "$OC" openclaw agents list --json 2>/dev/null | docker exec -i "$OC" node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const v=JSON.parse(s);console.log((v.agents??v).find(a=>a.id==="main").workspace)})')
   docker exec "$OC" test -f "$WORKSPACE/AGENTS.md" && echo "found" || echo "not found"
   ```

   Go on only if it says `found`.

2. Copy the file out, and keep a backup:

   ```bash
   mkdir -p ~/glasses-voice && cd ~/glasses-voice
   docker cp "$OC:$WORKSPACE/AGENTS.md" AGENTS.md
   cp AGENTS.md AGENTS.md.before-glasses
   ```

3. Find the message-tool rule you added earlier. The block replaces it:

   ```bash
   grep -n -i "message tool\|glasses" AGENTS.md
   ```

4. Open `AGENTS.md` in an editor (`nano AGENTS.md`). Delete that rule, and paste the whole of
   [AGENTS-block.md](AGENTS-block.md) at the end, its two comment lines included.

5. Check that the block is there once, and that the file is under OpenClaw's limit of 20,000 characters:

   ```bash
   grep -c "glasses-voice: start" AGENTS.md   # 1
   wc -m < AGENTS.md                          # less than 20000
   ```

6. Copy it back. `docker cp` makes root the file's owner, so give it back to the workspace's owner, or
   your agent can't edit it any more:

   ```bash
   docker cp AGENTS.md "$OC:$WORKSPACE/AGENTS.md"
   docker exec -u 0 "$OC" chown --reference="$WORKSPACE" "$WORKSPACE/AGENTS.md"
   docker exec "$OC" grep -c "glasses-voice: start" "$WORKSPACE/AGENTS.md"   # 1
   docker exec "$OC" test -w "$WORKSPACE/AGENTS.md" && echo "writable" || echo "not writable"
   ```

The next turn uses it.

## 2. A fast model and low thinking

`sessions.patch` changes this one session. **It also applies to what you type in the Chat tab**, because
Chat and voice share the session: typed questions get the fast model and low thinking too. Your main
session and every other one keep theirs.

Pick a model, in the form `provider/model`, then set it:

```bash
docker exec "$OC" openclaw models list
MODEL=provider/model
docker exec "$OC" openclaw gateway call sessions.patch --port "$PORT" \
  --params "{\"key\":\"agent:main:glasses\",\"model\":\"$MODEL\",\"thinkingLevel\":\"low\"}" \
  > /dev/null 2>&1 && echo "set" || echo "not set"
```

If it says `not set`, run it again without `> /dev/null 2>&1` to read why, and don't paste that output
anywhere public.

Check it from the app's Chat tab: send `/status`. It names the model and the thinking level. If the
model can't do `low`, OpenClaw uses the nearest level it has. After a reset of the session (`/new`),
check again: it may drop these.

## 3. Undo

The model and thinking:

```bash
docker exec "$OC" openclaw gateway call sessions.patch --port "$PORT" \
  --params '{"key":"agent:main:glasses","model":null,"thinkingLevel":null}' \
  > /dev/null 2>&1 && echo "cleared" || echo "not cleared"
```

The rules: copy `AGENTS.md` out again (step 2, without the backup line), delete the block between its two
comment lines, and copy it back (step 6). The agent may have edited the file since, so don't put the old
backup back over it.

## If replies are still slow

Only if D7 misses its 4 seconds and Diagnostics shows most of the time between "sent" and "first
text": the main agent's larger context may be the reason. Then make a dedicated agent with its own
small workspace, holding only this block with its session key changed, and set the app's session key in
Settings, AI Backend, OpenClaw Settings to `agent:<its id>:glasses`. Read OpenClaw's multi-agent docs
first: a second agent also changes who owns the default agent's settings. The app needs no other change,
but the new agent has its own memory and tools.

A session can also turn on a skill that the agent's list leaves out (`toolOverrides.skills` in
`sessions.patch`), at the cost of a tool call per read.
