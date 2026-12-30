#!/usr/bin/env bash
# OpenVision OC: the gateway contract test (docs/fork/PLAN.md section 12, layer 3; decisions 41-53).
# The one script CI calls, and the same on the PC: outside a container it builds contract/Dockerfile
# and runs itself inside it. Inside, it installs OpenClaw at .openclaw-version, builds and tests
# gateway-probe, starts a throwaway gateway on loopback with token auth and a fake model, and runs
# the probe's steps, doing the gateway's side (approve, revoke) with the OpenClaw CLI. Every step
# has a timeout.
#
#   Tools/gateway-probe/contract/run.sh        from Git Bash on Windows, or on Linux
#
# Writes Tools/gateway-probe/contract/out/: frames.jsonl (every frame, tokens redacted), the remote
# pairing's frames-remote.jsonl, and logs. CONTRACT_CACHE names a cache directory for npm, the
# OpenClaw install and the probe build (default contract/.cache); CONTRACT_CACHE_VOLUME names a
# Docker volume to use instead, which builds much faster on Windows. The shared token is random,
# lives only in the environment, and is never printed; the outputs are searched for every token
# before the script passes.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# ---------------------------------------------------------------------------------------------
# Outside: build the image and run this script inside it.
# ---------------------------------------------------------------------------------------------
if [ "${CONTRACT_INSIDE:-}" != 1 ]; then
  repo="$(cd "$here/../../.." && pwd)"
  cache="${CONTRACT_CACHE:-$here/.cache}"
  out="$here/out"
  mkdir -p "$cache" "$out"
  # Docker on Windows wants Windows paths; Git Bash's cygpath gives them.
  host_path() {
    if command -v cygpath > /dev/null; then cygpath -w "$1"; else printf '%s' "$1"; fi
  }
  image=openvision-contract:local
  echo "== Building the contract image"
  timeout 900 docker build --quiet --tag "$image" - < "$here/Dockerfile" > /dev/null
  echo "== Running the contract test in it"
  MSYS_NO_PATHCONV=1 exec timeout --kill-after=30 2400 docker run --rm --init \
    --env CONTRACT_INSIDE=1 \
    --volume "$(host_path "$repo"):/repo:ro" \
    --volume "${CONTRACT_CACHE_VOLUME:-$(host_path "$cache")}:/cache" \
    --volume "$(host_path "$out"):/out" \
    --workdir /repo \
    "$image" bash /repo/Tools/gateway-probe/contract/run.sh
fi

# ---------------------------------------------------------------------------------------------
# Inside the container.
# ---------------------------------------------------------------------------------------------
contract=/repo/Tools/gateway-probe/contract
work=/tmp/contract
gateway_port=18789
model_port=18790
gateway_pid=""
model_pid=""
background_pids=()

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

cleanup() {
  local status=$?
  for pid in "${background_pids[@]}" "$gateway_pid" "$model_pid"; do
    if [ -n "$pid" ]; then kill "$pid" 2> /dev/null || true; fi
  done
  wait 2> /dev/null || true
  # Files made inside are root's; let the runner upload and cache them.
  chmod -R a+rX /out /cache 2> /dev/null || true
  if [ "$status" -eq 0 ]; then echo "== Contract test passed"; else echo "== Contract test failed" >&2; fi
  exit "$status"
}
trap cleanup EXIT

random_hex() {
  node -e 'process.stdout.write(require("node:crypto").randomBytes(32).toString("hex"))'
}

# Waits up to $2 seconds for file $1.
wait_file() {
  local deadline=$((SECONDS + $2))
  until [ -s "$1" ]; do
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 0.2
  done
}

# Waits up to $2 seconds for GET $1 to answer 2xx, while the gateway runs.
wait_ready() {
  local deadline=$((SECONDS + $2))
  until node -e 'fetch(process.argv[1]).then((r) => process.exit(r.ok ? 0 : 1), () => process.exit(1))' "$1"; do
    if [ -n "$gateway_pid" ] && ! kill -0 "$gateway_pid" 2> /dev/null; then
      tail -n 40 /out/gateway.log >&2 || true
      fail "the gateway exited"
    fi
    [ "$SECONDS" -lt "$deadline" ] || return 1
    sleep 0.5
  done
}

start_gateway() {
  local bind=$1
  timeout --kill-after=10 1800 openclaw gateway run --bind "$bind" --port "$gateway_port" --auth token \
    >> /out/gateway.log 2>&1 &
  gateway_pid=$!
  wait_ready "http://127.0.0.1:$gateway_port/readyz" 120 || fail "the gateway wasn't ready in 120 s"
}

stop_gateway() {
  kill "$gateway_pid" 2> /dev/null || true
  wait "$gateway_pid" 2> /dev/null || true
  gateway_pid=""
}

# probe STEP SECONDS STATE_DIR [TOKEN]: runs one probe step with its own timeout.
probe() {
  GATEWAY_PROBE_STATE="$3" GATEWAY_PROBE_TOKEN="${4-}" timeout --kill-after=10 "$2" "$probe_bin" "$1"
}

# Checks that `devices list` shows exactly one pending request: the probe's, for its device.
check_pending() {
  local request_id=$1 device_id=$2
  timeout 60 openclaw devices list --json > "$work/devices.json" || fail "devices list failed"
  node -e '
    const [path, requestId, deviceId] = process.argv.slice(1);
    const list = JSON.parse(require("node:fs").readFileSync(path, "utf8"));
    const pending = Array.isArray(list.pending) ? list.pending : [];
    if (pending.length !== 1) {
      console.error(`expected 1 pending request, found ${pending.length}`);
      process.exit(1);
    }
    if (pending[0].requestId !== requestId || pending[0].deviceId !== deviceId) {
      console.error("the pending request is not the one the probe made");
      process.exit(1);
    }
  ' "$work/devices.json" "$request_id" "$device_id" || fail "devices list doesn't show the probe's request"
  echo "devices list: one pending request, the probe's, for its device"
}

# approve_pairing STATE_DIR: waits for the probe's request, checks it, approves it by id.
approve_pairing() {
  local state=$1
  wait_file "$state/request-id" 90 || fail "the probe wrote no pairing request"
  local request_id device_id
  request_id="$(cat "$state/request-id")"
  device_id="$(cat "$state/device-id")"
  check_pending "$request_id" "$device_id"
  timeout 60 openclaw devices approve "$request_id" --json > "$work/approve.json" || fail "devices approve failed"
  echo "devices approve: approved the probe's request"
}

echo "== Preflight: pins"
grep -q '^FROM .*@sha256:[0-9a-f]\{64\}' "$contract/Dockerfile" || fail "Dockerfile images must be pinned by digest"
if grep '^FROM ' "$contract/Dockerfile" | grep -v -q '@sha256:[0-9a-f]\{64\}'; then
  fail "every Dockerfile image must be pinned by digest"
fi
if grep '\.package(url:' /repo/Tools/gateway-probe/Package.swift | grep -v -q 'exact:'; then
  fail "every gateway-probe package must be pinned with exact:"
fi
[ -s /repo/Tools/gateway-probe/Package.resolved ] || fail "Tools/gateway-probe/Package.resolved must be committed"
version="$(tr -d '\r\n' < /repo/.openclaw-version)"
[[ "$version" =~ ^[0-9]{4}\.[0-9]+\.[0-9]+$ ]] || fail ".openclaw-version must be a version such as 2026.11.3"
echo "OpenClaw $version; images pinned by digest; probe packages exact and resolved"

rm -rf "${work:?}" /out/*
mkdir -p "$work/home" "$work/openclaw" "$work/secrets"
chmod 700 "$work/secrets"
export HOME="$work/home"

echo "== Installing OpenClaw $version"
prefix="/cache/openclaw-$version"
# Drop installs of other versions, so the cache doesn't grow with each bump.
find /cache -maxdepth 1 -name 'openclaw-*' ! -name "openclaw-$version" -exec rm -rf {} +
if ! timeout 60 "$prefix/bin/openclaw" --version 2> /dev/null | grep -q -F "$version"; then
  rm -rf "$prefix"
  # OpenClaw publishes no lockfile: install its dependencies as they were when it was released.
  published="$(timeout 120 npm view "openclaw@$version" time --json --cache /cache/npm |
    node -e 'let s = ""; process.stdin.on("data", (d) => (s += d)).on("end", () => {
      const time = JSON.parse(s)[process.argv[1]];
      if (!time) process.exit(1);
      process.stdout.write(time);
    })' "$version")" || fail "no publish time for openclaw@$version"
  timeout 900 npm install --global --prefix "$prefix" --cache /cache/npm --no-audit --no-fund \
    --allow-scripts=openclaw --before="$published" "openclaw@$version" > "$work/npm.log" 2>&1 ||
    { tail -n 40 "$work/npm.log" >&2; fail "npm install failed"; }
  echo "installed with --before=$published"
fi
export PATH="$prefix/bin:$PATH"
timeout 60 openclaw --version | grep -q -F "$version" || fail "openclaw --version isn't $version"

echo "== Building gateway-probe"
timeout 1500 swift build --package-path /repo/Tools/gateway-probe --scratch-path /cache/probe-build \
  --force-resolved-versions > "$work/build.log" 2>&1 || { tail -n 60 "$work/build.log" >&2; fail "swift build failed"; }
probe_bin="$(swift build --package-path /repo/Tools/gateway-probe --scratch-path /cache/probe-build --show-bin-path)/gateway-probe"
[ -x "$probe_bin" ] || fail "no gateway-probe binary"

echo "== Testing gateway-probe"
# The transport's own tests, such as a frame in the same read as the 101 response (decision 52).
timeout 900 swift test --package-path /repo/Tools/gateway-probe --scratch-path /cache/probe-build \
  --force-resolved-versions > "$work/test.log" 2>&1 ||
  { tail -n 60 "$work/test.log" >&2; fail "gateway-probe tests failed"; }
grep -o 'Test run with .*' "$work/test.log" | tail -n 1 || true

echo "== Starting the fake model and a throwaway gateway"
OPENCLAW_GATEWAY_TOKEN="$(random_hex)"
export OPENCLAW_GATEWAY_TOKEN
printf '%s\n' "$OPENCLAW_GATEWAY_TOKEN" > "$work/secrets/tokens"
export OPENCLAW_STATE_DIR="$work/openclaw"
export OPENCLAW_CONFIG_PATH="$work/openclaw/openclaw.json"
export OPENCLAW_SKIP_CHANNELS=1 OPENCLAW_SKIP_CRON=1 OPENCLAW_SKIP_GMAIL_WATCHER=1
export OPENCLAW_SKIP_CANVAS_HOST=1 OPENCLAW_SKIP_BROWSER_CONTROL_SERVER=1
# Our own config, not `gateway --dev`, which deletes the main agent (decision 43). Pairing is
# never automatic, so the probe sees PAIRING_REQUIRED even on loopback.
cat > "$OPENCLAW_CONFIG_PATH" << EOF
{
  "gateway": {
    "mode": "local",
    "port": $gateway_port,
    "bind": "loopback",
    "auth": { "mode": "token" },
    "controlUi": { "enabled": false },
    "nodes": { "pairing": { "autoApproveLocal": false, "sshVerify": false } }
  },
  "models": {
    "mode": "merge",
    "providers": {
      "fake": {
        "baseUrl": "http://127.0.0.1:$model_port/v1",
        "apiKey": "fake-model-key",
        "api": "openai-completions",
        "models": [
          {
            "id": "fake-model",
            "name": "Fake model",
            "reasoning": false,
            "input": ["text"],
            "cost": { "input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0 },
            "contextWindow": 128000,
            "maxTokens": 4096
          }
        ]
      }
    }
  },
  "agents": {
    "defaults": {
      "model": { "primary": "fake/fake-model" },
      "skipBootstrap": true,
      "heartbeat": { "every": "0m" }
    }
  }
}
EOF
timeout --kill-after=10 1800 node "$contract/fake-model.mjs" "$model_port" > /out/fake-model.log 2>&1 &
model_pid=$!
start_gateway loopback
echo "gateway ready on loopback"

export GATEWAY_PROBE_URL="ws://127.0.0.1:$gateway_port"
export GATEWAY_PROBE_FRAMES=/out/frames.jsonl
GATEWAY_PROBE_ANSWER="$(node "$contract/fake-model.mjs" --answer)"
export GATEWAY_PROBE_ANSWER
main="$work/state-main"

echo "== wrong-token: a wrong shared token stops the client"
wrong_token="$(random_hex)"
printf '%s\n' "$wrong_token" >> "$work/secrets/tokens"
probe wrong-token 90 "$work/state-wrong" "$wrong_token"

echo "== pair: same request id while waiting; approved by id; then device token only"
probe pair 150 "$main" "$OPENCLAW_GATEWAY_TOKEN" &
pair_pid=$!
background_pids+=("$pair_pid")
approve_pairing "$main"
wait "$pair_pid" || fail "the pair step failed"
node -e 'process.stdout.write(JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")).token + "\n")' \
  "$main/device-token.json" >> "$work/secrets/tokens"
device_id="$(cat "$main/device-id")"

echo "== chat: a turn streams deltas and a final"
probe chat 90 "$main"

echo "== drop: the socket drops mid-reply; the client adopts the run in flight"
probe drop 120 "$main"

echo "== finished-offline: the run ends while offline; its reply comes from history"
probe finished-offline 120 "$main"

echo "== abort: chat.abort stops the run"
probe abort 90 "$main"

echo "== stop-word: a message that is only a stop word stops the reply, bare and behind a label"
probe stop-word 120 "$main"

echo "== typed: a typed message's work context reaches the model, and history shows only the text"
probe typed 90 "$main"
[ "$(grep -c 'typed-chat context yes' /out/fake-model.log)" -eq 1 ] ||
  fail "the model should have seen the typed message's work context exactly once"

# Session 2.4's steps (decision 96). exec needs no config: with no sandbox it runs on the gateway
# host without approval, and an unset tool profile offers every core tool. If exec or message is
# missing, the fake model refuses the turn and logs the tools it was offered.
node "$contract/fake-model.mjs" --texts > "$work/texts.json"
export GATEWAY_PROBE_TEXTS="$work/texts.json"

echo "== long-offline: a reply over 8,000 characters ends offline; chat.message.get returns it whole"
probe long-offline 120 "$main"

echo "== message-tool: the agent sends a message with the message tool, then ends with no text or a short one"
probe message-tool 150 "$main"

echo "== message-tool-offline: the message is sent while the probe is away; history holds it"
probe message-tool-offline 120 "$main"

echo "== message-tool-long: the message tool sends 9,500 characters; chat.message.get returns them whole"
probe message-tool-long 120 "$main"

echo "== preamble: text before the tool calls (reports what the final carries)"
probe preamble 120 "$main"

echo "== reset: /new while subscribed (reports sessions.changed and the new session's history); last chat step"
probe reset 120 "$main"

echo "== brief: the cron job of docs/fork/openclaw/glasses-voice, run by hand; its message reaches the app"
# Only this step needs the gateway's scheduler.
stop_gateway
unset OPENCLAW_SKIP_CRON
start_gateway loopback
probe brief 150 "$main" &
brief_pid=$!
background_pids+=("$brief_pid")
wait_file "$main/ready-brief" 60 || fail "the probe didn't connect for the brief"
# The commands are the README's, without docker exec. The job is due at 09:30 IST on weekdays only.
timeout 60 openclaw cron add --port "$gateway_port" --name "Glasses brief" \
  --declaration-key glasses-brief --agent main \
  --cron "30 9 * * 1-5" --tz Asia/Kolkata \
  --session "session:agent:main:glasses" --no-deliver \
  --message "[voice] Morning brief: call get_today, then tell me in two short sentences what matters today. Don't ask me anything." \
  > "$work/cron-add.json" 2> "$work/cron.log" || { tail -n 5 "$work/cron.log" >&2; fail "cron add failed"; }
timeout 60 openclaw cron list --all --json --port "$gateway_port" > "$work/cron-list.json" || fail "cron list failed"
cron_id="$(node "$contract/cron-brief.mjs" id < "$work/cron-list.json")"
[ -n "$cron_id" ] || fail "cron list doesn't show the job"
node "$contract/cron-brief.mjs" check < "$work/cron-list.json"
timeout 100 openclaw cron run "$cron_id" --wait --port "$gateway_port" > "$work/cron-run.log" 2>&1 ||
  { tail -n 5 "$work/cron-run.log" >&2; fail "cron run failed"; }
echo "cron run: finished"
wait "$brief_pid" || fail "the brief step failed"
timeout 60 openclaw cron rm "$cron_id" --port "$gateway_port" > /dev/null 2>&1 || fail "cron rm failed"
echo "cron rm: removed the job"

echo "== revoke: the device is revoked while connected"
probe revoke 150 "$main" &
revoke_pid=$!
background_pids+=("$revoke_pid")
wait_file "$main/ready" 60 || fail "the probe didn't connect for the revoke"
timeout 60 openclaw devices revoke --device "$device_id" --role operator --json > "$work/revoke.json" ||
  fail "devices revoke failed"
echo "devices revoke: revoked the probe's operator token"
wait "$revoke_pid" || fail "the revoke step failed"

echo "== pair-remote: pairing over the container's own address, not loopback"
stop_gateway
start_gateway lan
lan_address="$(hostname -I | awk '{print $1}')"
[ -n "$lan_address" ] || fail "the container has no non-loopback address"
(
  export GATEWAY_PROBE_URL="ws://$lan_address:$gateway_port" GATEWAY_PROBE_FRAMES=/out/frames-remote.jsonl
  probe pair-remote 180 "$work/state-remote" "$OPENCLAW_GATEWAY_TOKEN"
) &
remote_pid=$!
background_pids+=("$remote_pid")
approve_pairing "$work/state-remote"
wait "$remote_pid" || fail "the pair-remote step failed"
node -e 'process.stdout.write(JSON.parse(require("node:fs").readFileSync(process.argv[1], "utf8")).token + "\n")' \
  "$work/state-remote/device-token.json" >> "$work/secrets/tokens"
stop_gateway

echo "== Searching the outputs for tokens"
# An empty pattern would match everything, so keep only real tokens.
grep -E '^[^[:space:]]{16,}$' "$work/secrets/tokens" > "$work/secrets/patterns" || fail "no tokens to search for"
[ "$(wc -l < "$work/secrets/patterns")" -eq 4 ] || fail "expected 4 tokens to search for"
if grep -r -l -F -f "$work/secrets/patterns" /out; then
  fail "a token appears in the files above"
fi
echo "no token in $(find /out -type f | wc -l) output files"
