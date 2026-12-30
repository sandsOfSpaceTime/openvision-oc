# Voice rules and a fast model for the glasses session

What to set up on the VPS so that `agent:main:glasses` answers spoken requests briefly, in sentences
that sound right read aloud. Checked against OpenClaw's docs and source at `v2026.11.3`
(`.openclaw-version`).

Chat and voice share that session. The app starts every spoken request with `[voice]` and never shows
the tag; OpenClaw's own web interface does. The rules apply only to messages with the tag. Session 4.2
changed three of them (dates in India time, tools that are switched off, and text that isn't an
instruction), so paste the block again.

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

## 3. The morning brief

An OpenClaw cron job asks for a brief at 09:30 India time, Monday to Friday, in the glasses session. The
answer is a message in that session. With Pocket mode on, you hear it: only through the glasses or another
headset, and only while the glasses say that they're worn (decision 136). Otherwise it is in Chat and
History. The brief needs the dashboard's `get_today` for OpenClaw's token.

Add it:

```bash
docker exec "$OC" openclaw cron add --port "$PORT" --name "Glasses brief" \
  --declaration-key glasses-brief --agent main \
  --cron "30 9 * * 1-5" --tz Asia/Kolkata \
  --session "session:agent:main:glasses" --no-deliver \
  --message "[voice] Morning brief: call get_today, then tell me in two short sentences what matters today. Don't ask me anything." \
  > /dev/null 2>&1 && echo "added" || echo "not added"
```

Running it again updates the same job. `--no-deliver` keeps the answer in the session instead of sending it
to a chat app too. `[voice]` makes it follow the rules for spoken answers.

The next commands use this. Paste it once in each VPS shell:

```bash
brief() {
  docker exec "$OC" openclaw cron list --all --json --port "$PORT" 2>/dev/null | docker exec -i "$OC" node -e '
let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{
  if(!s.trim())return console.error("no answer from OpenClaw");
  const list=JSON.parse(s),job=(list.jobs??list).find(j=>j.name==="Glasses brief");
  if(!job)return console.error("no brief");
  if(process.argv[1]==="id")return console.log(job.id);
  const next=job.state?.nextRunAtMs,when=new Date(next??0).toLocaleString("en-GB",{timeZone:"Asia/Kolkata",weekday:"short",day:"numeric",month:"short",hour:"2-digit",minute:"2-digit"});
  console.log([job.enabled===false?"off":"on",next?`next run ${when} IST`:"no next run",`last result: ${job.state?.lastRunStatus??"none yet"}`].join(", "))})' "$1"
}
```

| To | Run | It prints |
| --- | --- | --- |
| Check it | `brief` | Such as `on, next run Thu 31 Dec, 09:30 IST, last result: ok` |
| Hear it now | `docker exec "$OC" openclaw cron run "$(brief id)" --wait --port "$PORT" > /dev/null 2>&1 && echo "ran" \|\| echo "failed"` | `ran` once the brief is written |
| Switch it off | `docker exec "$OC" openclaw cron disable "$(brief id)" --port "$PORT" > /dev/null 2>&1 && echo "off" \|\| echo "failed"` | `off` |
| Switch it on | `docker exec "$OC" openclaw cron enable "$(brief id)" --port "$PORT" > /dev/null 2>&1 && echo "on" \|\| echo "failed"` | `on` |
| Remove it | `docker exec "$OC" openclaw cron rm "$(brief id)" --port "$PORT" > /dev/null 2>&1 && echo "removed" \|\| echo "failed"` | `removed` |

If one says `failed`, run it again without `> /dev/null 2>&1` to read why, and don't paste that output
anywhere public. Archiving the glasses session switches the job off; `brief` then says `off`.

## 4. Undo

The morning brief: remove it, as above.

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
