// OpenVision OC - make-frames.mjs
// Writes the recorded frame fixtures in this folder from a contract-test recording
// (Tools/gateway-probe/contract/out/frames.jsonl; docs/fork/DECISIONS.md 48). Frames come only
// from the throwaway gateway the contract test starts, never from a real one: a recording with a
// socket that wasn't loopback is refused.
//
// In each file, ids become numbered placeholders by kind (test-run-1, test-session-1, ...), in
// order of appearance, and other UUIDs test-id-N; tokens become test-device-token and the like;
// hashes, cursors and other opaque strings test-<key>-N; timestamps keep their spacing but start
// at 1737264000000; each socket's frame seq counts from 1, and request ids from 1 per method.
// hello-ok's snapshot, the gateway's view of its host, is left out, and so is the session snapshot
// that rides along with each session.message, of which the app reads none. Text is the fake model's
// answers and the probe's fixed prompts. The random part of a message-tool idempotency key becomes
// test-key-N, and the exec tool's working directory test-workspace. An IP address, path, UUID or
// long hex or base64 string left over fails the run. From the repo root:
//
//   node Packages/OVCore/Tests/Vectors/frames/make-frames.mjs Tools/gateway-probe/contract/out/frames.jsonl
//
// connect-errors-unrecorded.json is written by hand: a loopback gateway can't produce its errors.
// final-display-content-synthetic.json and session-reset-synthetic.json are made here from recorded
// frames, changed as little as possible, because the contract test's gateway doesn't send those
// shapes (docs/fork/DECISIONS.md 93 and 92); each says so in its "synthetic" field.

import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));

function fail(message) {
  console.error(`make-frames: ${message}`);
  process.exit(1);
}

const input = process.argv[2];
if (!input) {
  fail("usage: node make-frames.mjs <frames.jsonl>");
}

const lines = readFileSync(input, "utf8")
  .split("\n")
  .filter((line) => line.trim() !== "")
  .map((line, index) => {
    try {
      return JSON.parse(line);
    } catch {
      return fail(`line ${index + 1} isn't JSON`);
    }
  });

// Only ever frames from the contract test's loopback gateway.
const opens = lines.filter((line) => line.event === "open");
if (opens.length === 0) {
  fail("the recording opened no socket");
}
if (opens.some((line) => line.loopback !== true)) {
  fail("a socket in the recording wasn't loopback; frames come only from the contract test's gateway");
}

// MARK: Placeholders

const UUID = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi;
const EPOCH_MS = { min: 1.5e12, max: 2.5e12 };
const BASE_TIME = 1737264000000;

/** Keys whose string values (or array items) are ids of one kind. */
const idKinds = {
  runId: "test-run",
  runIds: "test-run",
  lastRunId: "test-run",
  activeRunIds: "test-run",
  sessionId: "test-session",
  requestId: "test-request",
  deviceId: "test-device",
  connId: "test-conn",
  bootId: "test-boot",
  buildId: "test-build",
  activeLeafEntryId: "test-message",
  messageId: "test-message",
  lifecycleRevision: "test-revision",
};

/** Keys the probe's recorder redacted, and what they become. */
const secrets = {
  token: "test-gateway-token",
  deviceToken: "test-device-token",
  bootstrapToken: "test-bootstrap-token",
  password: "test-password",
  sharedToken: "test-gateway-token",
  refreshToken: "test-refresh-token",
};

const isEpochMs = (value) => typeof value === "number" && value > EPOCH_MS.min && value < EPOCH_MS.max;
const isHex = (value) => /^[0-9a-f]{32,}$/i.test(value);
const isBase64 = (value) =>
  /^[A-Za-z0-9+/_-]{32,}={0,2}$/.test(value) && /[A-Z]/.test(value) && /[a-z]/.test(value) && /\d/.test(value);

/** One fixture's placeholders: every distinct value gets the next number of its kind. */
class Placeholders {
  constructor(frames) {
    this.values = new Map();
    this.counts = new Map();
    const times = [];
    walk(frames, (value) => {
      if (isEpochMs(value)) {
        times.push(value);
      }
    });
    this.firstTime = times.length > 0 ? Math.min(...times) : BASE_TIME;
    // Ids by key first, in order of appearance, so they keep their kind's name wherever they
    // appear later, inside other strings too (an idempotency key is "<run id>:user").
    walk(frames, (value, key, parentKey) => {
      if (typeof value === "string" && value !== "") {
        const kind = parentKey === "__openclaw" && key === "id" ? "test-message" : idKinds[key];
        if (kind) {
          this.id(value, kind);
        }
      }
    });
  }

  id(value, kind) {
    if (!this.values.has(value)) {
      const count = (this.counts.get(kind) ?? 0) + 1;
      this.counts.set(kind, count);
      this.values.set(
        value,
        kind === "nonce" ? `00000000-0000-4000-8000-${String(count).padStart(12, "0")}` : `${kind}-${count}`,
      );
    }
    return this.values.get(value);
  }

  /** Swaps every id already seen inside a string, then any other UUID. */
  text(value) {
    let result = value;
    for (const [original, placeholder] of this.values) {
      if (original.length >= 8) {
        result = result.split(original).join(placeholder);
      }
    }
    return result.replace(UUID, (match) => this.id(match.toLowerCase(), "test-id"));
  }

  clean(value, key, parentKey) {
    if (Array.isArray(value)) {
      // An array's items take the array's key, so runIds: [...] holds run ids.
      return value.map((item) => this.clean(item, key, parentKey));
    }
    if (value && typeof value === "object") {
      return Object.fromEntries(
        Object.entries(value).map(([childKey, childValue]) => [childKey, this.clean(childValue, childKey, key)]),
      );
    }
    if (isEpochMs(value)) {
      return BASE_TIME + (value - this.firstTime);
    }
    if (typeof value !== "string") {
      return value;
    }
    if (value === "<redacted>") {
      return secrets[key] ?? "test-secret";
    }
    if (key === "nonce") {
      return this.id(value, "nonce");
    }
    if (key === "cwd") {
      // The exec tool's working directory, a path in the contract test's container.
      return "test-workspace";
    }
    if (this.values.has(value)) {
      return this.values.get(value);
    }
    if (isHex(value) || isBase64(value)) {
      return this.id(value, `test-${key ?? "value"}`);
    }
    if (key === "idempotencyKey") {
      // <run id>:message-tool:<random>:<tool call id>
      return this.text(value).replace(/(?<=:)[A-Za-z0-9_-]{16,}(?=:)/g, (match) => this.id(match, "test-key"));
    }
    return this.text(value);
  }
}

/** Calls `visit` with every leaf value, its key and its parent's key. */
function walk(value, visit, key, parentKey) {
  if (Array.isArray(value)) {
    value.forEach((item) => walk(item, visit, key, parentKey));
  } else if (value && typeof value === "object") {
    for (const [childKey, childValue] of Object.entries(value)) {
      walk(childValue, visit, childKey, key);
    }
  } else {
    visit(value, key, parentKey);
  }
}

/**
 * Sanitizes groups of frames that share placeholders: one group per socket, whose frame seq
 * counts from 1. Request ids count from 1 per method across the groups.
 */
function sanitize(groups) {
  const copies = groups.map((frames) =>
    frames.map((frame) => {
      const copy = structuredClone(frame);
      if (copy.type === "res" && copy.payload?.type === "hello-ok") {
        delete copy.payload.snapshot;
      }
      if (copy.type === "event" && copy.event === "session.message" && copy.payload) {
        copy.payload = Object.fromEntries(
          Object.entries(copy.payload).filter(([key]) => SESSION_MESSAGE_KEYS.has(key)),
        );
      }
      return copy;
    }),
  );
  const placeholders = new Placeholders(copies);
  const requestIds = new Map();
  const methodCounts = new Map();
  return copies.map((frames) => {
    let seq = 0;
    return frames.map((frame) => {
      const cleaned = placeholders.clean(frame);
      if (typeof cleaned.seq === "number") {
        cleaned.seq = ++seq;
      }
      if (typeof frame.id === "string") {
        if (!requestIds.has(frame.id)) {
          const method = frame.id.replace(/-\d+$/, "");
          const count = (methodCounts.get(method) ?? 0) + 1;
          methodCounts.set(method, count);
          requestIds.set(frame.id, `${method}-${count}`);
        }
        cleaned.id = requestIds.get(frame.id);
      }
      return cleaned;
    });
  });
}

const sanitizeOne = (frame) => sanitize([[frame]])[0][0];

/** The session.message fields the app reads; the session snapshot beside them is left out. */
const SESSION_MESSAGE_KEYS = new Set(["sessionKey", "agentId", "sessionId", "message", "messageId", "messageSeq", "runId"]);

// MARK: Leftovers

const leftovers = [
  [/\b(?:\d{1,3}\.){3}\d{1,3}\b/, "an IP address"],
  [/(?:^|[\s"'(=])\/(?:tmp|root|home|repo|cache|out|usr|var|etc|opt|mnt|Users)\//, "a path"],
  // The nonce placeholders are UUIDs on purpose: 00000000-0000-4000-8000-<n>.
  [/(?!00000000-0000-4000-8000-)[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/i, "a UUID"],
  [/\b[0-9a-f]{24,}\b/i, "a long hex string"],
  [/(?=[A-Za-z0-9+/_-]*[A-Z])(?=[A-Za-z0-9+/_-]*[a-z])(?=[A-Za-z0-9+/_-]*\d)[A-Za-z0-9+/_-]{32,}/, "a long base64 string"],
];

function write(name, json) {
  const text = `${JSON.stringify(json, null, 2)}\n`;
  for (const [pattern, what] of leftovers) {
    const match = text.match(pattern);
    if (match) {
      fail(`${name} still has ${what} near ${JSON.stringify(text.slice(Math.max(0, match.index - 30), match.index))}`);
    }
  }
  writeFileSync(join(here, name), text);
  console.log(`wrote ${name}`);
}

// MARK: Selecting frames

/** The frames a step received, in order, with their socket number. */
function received(step) {
  return lines.filter((line) => line.step === step && line.event === "in" && line.frame);
}

function first(list, what) {
  if (list.length === 0) {
    fail(`no ${what} in the recording`);
  }
  return list[0];
}

const isResponse = (method) => (line) =>
  line.frame.type === "res" && typeof line.frame.id === "string" && line.frame.id.startsWith(`${method}-`);
const isChat = (line) => line.frame.type === "event" && line.frame.event === "chat";
const refusal = (step) =>
  first(
    received(step).filter((line) => isResponse("connect")(line) && line.frame.ok === false),
    `refused connect in the ${step} step`,
  ).frame;

// MARK: The fixtures

// The handshake, from the pair step: its first challenge, and the hello-ok after approval, which
// carries the new device token.
const pair = received("pair");
write("connect-challenge.json", sanitizeOne(first(pair.filter((line) => line.frame.event === "connect.challenge"), "challenge").frame));
write(
  "hello-ok.json",
  sanitizeOne(first(pair.filter((line) => isResponse("connect")(line) && line.frame.ok === true), "hello-ok").frame),
);

// The refusals a loopback gateway gives: pairing, a wrong shared token, a revoked device token.
write("connect-errors.json", sanitize([[refusal("pair")], [refusal("wrong-token")], [refusal("revoke")]]).flat());

// One whole reply, from the chat step: chat.send's ack, then every chat event of its one socket.
const chat = received("chat");
write("chat-send-ack.json", sanitizeOne(first(chat.filter(isResponse("chat.send")), "chat.send ack").frame));
write("chat-run.json", sanitize([chat.filter(isChat).map((line) => line.frame)])[0]);

// The drop step, socket by socket: on each, the chat.history reply that follows hello-ok and the
// chat events, in the order they arrived; the probe cut the first socket mid-reply.
const drop = received("drop").filter((line) => isChat(line) || isResponse("chat.history")(line));
const sockets = [...new Set(drop.map((line) => line.socket))];
if (sockets.length !== 2) {
  fail(`the drop step used ${sockets.length} sockets, not 2`);
}
const [before, after] = sanitize(sockets.map((socket) => drop.filter((line) => line.socket === socket).map((line) => line.frame)));
write("chat-reconnect.json", { before, after });
write(
  "chat-history-inflight.json",
  first(after.filter((frame) => frame.type === "res" && frame.payload?.inFlightRun?.text), "history with text in flight"),
);

// The finished-offline step: the chat.history reply after the reconnect, when the run had ended
// while the socket was down, so its reply is in the messages and nothing is in flight.
const offline = received("finished-offline");
const offlineSockets = [...new Set(offline.map((line) => line.socket))];
const lastSocket = Math.max(...offlineSockets);
write(
  "chat-history-finished.json",
  sanitizeOne(
    first(
      offline.filter((line) => line.socket === lastSocket && isResponse("chat.history")(line)),
      "chat.history after the reconnect in the finished-offline step",
    ).frame,
  ),
);

// chat.abort's result.
write(
  "chat-abort-result.json",
  sanitizeOne(first(received("abort").filter(isResponse("chat.abort")), "chat.abort result").frame),
);

// MARK: Session 2.4 (docs/fork/DECISIONS.md 91 to 93, 96)

const isEvent = (name) => (line) => line.frame.type === "event" && line.frame.event === name;
const lastSocketOf = (list) => Math.max(...list.map((line) => line.socket));
const isAfter = (anchor) => (line) => lines.indexOf(line) > lines.indexOf(anchor);
const isBefore = (anchor) => (line) => !anchor || lines.indexOf(line) < lines.indexOf(anchor);

// long-offline: the reply ended while the probe was away. chat.history after the reconnect holds
// it cut at 8,000 characters and marked truncated; chat.message.get returns all of it.
const longOffline = received("long-offline");
const longSocket = lastSocketOf(longOffline);
const [longHistory, longWhole] = sanitize([
  [
    first(
      longOffline.filter((line) => line.socket === longSocket && isResponse("chat.history")(line)),
      "chat.history after the reconnect in the long-offline step",
    ).frame,
  ],
  [first(longOffline.filter(isResponse("chat.message.get")), "chat.message.get in the long-offline step").frame],
]);
write("chat-history-truncated.json", longHistory[0]);
write("chat-message-get.json", longWhole[0]);

// message-tool: two runs on one subscribed socket, each from chat.send's ack to its last final:
// its chat events and every session.message, in the order they arrived. The first run's message
// tool sends a haiku and the run ends with no text; the second sends the haiku and a short message.
const messageTool = received("message-tool");
const acks = messageTool.filter(isResponse("chat.send"));
if (acks.length !== 2) {
  fail(`the message-tool step sent ${acks.length} turns, not 2`);
}
const runFrames = (list, ack, next) =>
  list
    .filter(isAfter(ack))
    .filter(isBefore(next))
    .filter((line) => isChat(line) || isEvent("session.message")(line))
    .map((line) => line.frame);
const [silentRun, followupRun] = sanitize([
  [acks[0].frame, ...runFrames(messageTool, acks[0], acks[1])],
  [acks[1].frame, ...runFrames(messageTool, acks[1])],
]);
write("message-tool-run.json", { silent: silentRun, followup: followupRun });

// sessions.messages.subscribe's result, from the same step.
write(
  "sessions-subscribe-result.json",
  sanitizeOne(first(messageTool.filter(isResponse("sessions.messages.subscribe")), "sessions.messages.subscribe result").frame),
);

// message-tool-offline: the haiku was sent while the probe was away; chat.history after the
// reconnect holds it, with the run id, id and seq a reconcile reads.
const toolOffline = received("message-tool-offline");
const toolOfflineSocket = lastSocketOf(toolOffline);
const toolOfflineHistory = sanitizeOne(
  first(
    toolOffline.filter((line) => line.socket === toolOfflineSocket && isResponse("chat.history")(line)),
    "chat.history after the reconnect in the message-tool-offline step",
  ).frame,
);
write("message-tool-history.json", toolOfflineHistory);

// message-tool-long: the message tool sent about 9,500 characters. The session.message is cut and
// marked truncated; chat.message.get returns all of it.
const toolLong = received("message-tool-long");
const longMessage = first(
  toolLong.filter(
    (line) => isEvent("session.message")(line) && line.frame.payload?.message?.__openclaw?.truncated === true,
  ),
  "truncated session.message in the message-tool-long step",
);
const [toolLongMessage, toolLongWhole] = sanitize([
  [longMessage.frame],
  [first(toolLong.filter(isResponse("chat.message.get")), "chat.message.get in the message-tool-long step").frame],
]);
write("message-tool-long.json", { sessionMessage: toolLongMessage[0], messageGet: toolLongWhole[0] });

// preamble: a line of text, then the tool calls. The text streams, the gateway retracts it with an
// empty replace when durable history takes it over, and the final's message keeps it in content
// with an explicitly empty openclawDisplayContent.
const preamble = received("preamble");
const preambleAck = first(preamble.filter(isResponse("chat.send")), "chat.send ack in the preamble step");
const preambleRun = sanitize([[preambleAck.frame, ...runFrames(preamble, preambleAck)]])[0];
write("preamble-run.json", preambleRun);

// Synthetic: the final the user saw, with empty content and the text in openclawDisplayContent.
// Made from the recorded preamble final, content emptied and display content added.
const recordedFinal = first(
  preambleRun.filter((frame) => frame.event === "chat" && frame.payload?.state === "final" && frame.payload.message),
  "a final with a message in the preamble step",
);
const syntheticFinal = structuredClone(recordedFinal);
syntheticFinal.payload.message.openclawDisplayContent = syntheticFinal.payload.message.content;
syntheticFinal.payload.message.content = [];
write("final-display-content-synthetic.json", {
  synthetic:
    "Not recorded: OpenClaw 2026.11.3's contract-test gateway didn't send it. The recorded preamble final " +
    "(preamble-run.json) with its content emptied and its text moved to openclawDisplayContent, the " +
    "buffer-backed terminal projection src/gateway/server-chat.ts can attach to a final.",
  frame: syntheticFinal,
});

// Synthetic: a history reset. sessions.changed with phase "message" and no messageId, as
// src/gateway/server-session-events.ts sends when the transcript changes without a new message,
// and the next chat.history: message-tool-history.json under a new session id, its seq numbers
// starting again from 1. /new on the contract-test gateway kept the session id and sent neither.
const resetHistory = structuredClone(toolOfflineHistory);
resetHistory.payload.sessionId = "test-session-2";
let resetSeq = 0;
for (const message of resetHistory.payload.messages ?? []) {
  if (message.__openclaw && typeof message.__openclaw.seq === "number") {
    message.__openclaw.seq = ++resetSeq;
  }
}
write("session-reset-synthetic.json", {
  synthetic:
    "Not recorded: on OpenClaw 2026.11.3's contract-test gateway, /new kept the session id and sent no " +
    "sessions.changed. The event's shape is server-session-events.ts's history reset; the page is " +
    "message-tool-history.json with a new session id and seq numbers from 1.",
  sessionsChanged: {
    type: "event",
    event: "sessions.changed",
    payload: { sessionKey: toolOfflineHistory.payload.sessionKey, phase: "message", ts: BASE_TIME },
    seq: 1,
  },
  historyAfter: resetHistory,
});
