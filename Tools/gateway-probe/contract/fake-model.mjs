// OpenVision OC - fake-model.mjs
// A fake OpenAI-compatible model for the contract test (docs/fork/PLAN.md section 12, layer 3).
// The probe's fixed prompt picks a scenario (docs/fork/DECISIONS.md 96):
//   - any other prompt: the canned answer, one word every 200 ms (about 6 s), so the probe can cut
//     a reply mid-way;
//   - "Contract test long turn.": an answer of about 9,500 characters in 40 chunks over 6 s, longer
//     than the 8,000 characters chat.history keeps of a message;
//   - "Contract test message-tool turn." and its offline twin: an exec call that counts words, then
//     the message tool sends a haiku (no channel, no target), then the turn ends with no text;
//   - "Contract test message-tool followup turn.": the same, but the model's second turn sends the
//     haiku and then a short message, two message calls in one turn (OpenClaw ends a run after a
//     message-tool send, so a short message after it can only come from the same turn);
//   - "Contract test message-tool long turn.": the message tool sends about 9,500 characters;
//   - "Contract test preamble turn.": a line of text before the exec call, then as message-tool;
//   - "[voice] Morning brief: ...", the cron job's message (docs/fork/openclaw/glasses-voice): two
//     sentences.
// A turn's stage is the number of tool results after its user message, so the model keeps no
// state. Chunk shapes follow OpenClaw 2026.11.3's scripts/e2e/mock-openai-server.mjs (MIT; see
// THIRD_PARTY_NOTICES.md). No dependencies; it listens on 127.0.0.1 only and logs paths, counts,
// scenario names and declared tool names, never request bodies.
//
//   node fake-model.mjs <port>     serve
//   node fake-model.mjs --answer   print the canned answer
//   node fake-model.mjs --texts    print every scenario's texts as JSON, for the probe

import http from "node:http";

const ANSWER =
  "This is the contract test's canned answer. It arrives one word at a time, slowly enough " +
  "that the probe can cut the socket halfway and check that nothing is doubled.";

/** About 9,500 characters, in sentences, with nothing that looks like an id or a path. */
function longText(label, count) {
  const parts = [];
  for (let index = 1; index <= count; index += 1) {
    parts.push(
      `${label} ${index} keeps going for one more sentence, so that the whole text passes eight ` +
        "thousand characters and the gateway's history has to cut it short.",
    );
  }
  return parts.join(" ");
}

const LONG_ANSWER = longText("Part", 66);
const MESSAGE = "Grey clouds gather low\nRain drums on the tin rooftop\nThe river wakes up";
const LONG_MESSAGE = longText("Line", 66);
const FOLLOWUP = "I sent the haiku above.";
const PREAMBLE = "Counting the words first.";
const BRIEF = "You have three tasks today. The review of the premium mapping is due at five.";
const COUNT_COMMAND = "printf '%s\\n' 'Grey clouds gather low' | wc -w";

const SCENARIOS = new Map([
  ["Contract test long turn.", { name: "long" }],
  ["Contract test message-tool turn.", { name: "message-tool", message: MESSAGE, ending: "" }],
  ["Contract test message-tool offline turn.", { name: "message-tool-offline", message: MESSAGE, ending: "", slow: true }],
  ["Contract test message-tool followup turn.", { name: "message-tool-followup", message: MESSAGE, ending: "", followup: FOLLOWUP }],
  ["Contract test message-tool long turn.", { name: "message-tool-long", message: LONG_MESSAGE, ending: "" }],
  ["Contract test preamble turn.", { name: "preamble", message: MESSAGE, ending: "", preamble: PREAMBLE }],
  ["[voice] Morning brief:", { name: "brief" }],
]);

/** In every prompt the probe sends (Steps.swift and CaptureSteps.swift), and in the cron job's. */
const PROBE_MARKS = ["Contract test", "[voice] Morning brief:"];
const MODEL = "fake-model";
const WORD_DELAY_MS = 200;
const LONG_CHUNKS = 40;
const LONG_DELAY_MS = 150;
const MAX_BODY_BYTES = 8 * 1024 * 1024;

if (process.argv[2] === "--answer") {
  process.stdout.write(ANSWER);
  process.exit(0);
}
if (process.argv[2] === "--texts") {
  process.stdout.write(
    JSON.stringify({
      answer: ANSWER,
      longAnswer: LONG_ANSWER,
      message: MESSAGE,
      longMessage: LONG_MESSAGE,
      followup: FOLLOWUP,
      preamble: PREAMBLE,
      brief: BRIEF,
    }),
  );
  process.exit(0);
}

const port = Number(process.argv[2]);
if (!Number.isInteger(port) || port <= 0 || port > 65535) {
  console.error("usage: node fake-model.mjs <port> | --answer | --texts");
  process.exit(64);
}

const words = ANSWER.split(" ").map((word, index) => (index === 0 ? word : ` ${word}`));
let completions = 0;

function log(message) {
  console.log(`fake-model: ${message}`);
}

function delay(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function writeJson(res, status, body) {
  const text = JSON.stringify(body);
  res.writeHead(status, { "content-type": "application/json", "content-length": Buffer.byteLength(text) });
  res.end(text);
}

function chunk(choice, extra = {}) {
  return {
    id: `chatcmpl-fake-${completions}`,
    object: "chat.completion.chunk",
    created: Math.floor(Date.now() / 1000),
    model: MODEL,
    choices: choice ? [{ index: 0, ...choice }] : [],
    ...extra,
  };
}

function readBody(req) {
  return new Promise((resolve, reject) => {
    let size = 0;
    const parts = [];
    req.on("data", (part) => {
      size += part.length;
      if (size > MAX_BODY_BYTES) {
        reject(new Error("body too large"));
        req.destroy();
        return;
      }
      parts.push(part);
    });
    req.on("end", () => resolve(Buffer.concat(parts).toString("utf8")));
    req.on("error", reject);
  });
}

/** A message's text: a string, or its text parts joined. */
function textOf(content) {
  if (typeof content === "string") {
    return content;
  }
  if (Array.isArray(content)) {
    return content.map((part) => (typeof part?.text === "string" ? part.text : "")).join("\n");
  }
  return "";
}

/** A message's role and the kind and length of its content, for the log. */
function shapeOf(message) {
  const content = message?.content;
  const kind = typeof content === "string" ? `string ${content.length}` : Array.isArray(content) ? `parts ${content.length}` : typeof content;
  return `${message?.role ?? "none"} ${kind}`;
}

/**
 * The scenario the probe's latest prompt asks for, and how many tool results follow it. Every
 * probe prompt contains one of PROBE_MARKS; user messages without one are context the gateway added,
 * and are skipped.
 */
function readTurn(body) {
  const messages = Array.isArray(body.messages) ? body.messages : [];
  let toolResults = 0;
  let skipped = 0;
  for (let index = messages.length - 1; index >= 0; index -= 1) {
    const message = messages[index];
    if (message?.role === "tool") {
      toolResults += 1;
      continue;
    }
    if (message?.role === "user") {
      const text = textOf(message.content);
      if (!PROBE_MARKS.some((mark) => text.includes(mark))) {
        skipped += 1;
        continue;
      }
      for (const [prompt, scenario] of SCENARIOS) {
        if (text.includes(prompt)) {
          return { scenario, stage: toolResults, skipped, text };
        }
      }
      return { scenario: undefined, stage: toolResults, skipped, text };
    }
  }
  log(`no probe prompt in ${messages.length} messages; the last: ${messages.slice(-3).map(shapeOf).join(", ")}`);
  return { scenario: undefined, stage: 0, skipped };
}

function declaredTools(body) {
  return (Array.isArray(body.tools) ? body.tools : [])
    .map((tool) => tool?.function?.name ?? tool?.name)
    .filter((name) => typeof name === "string");
}

function usage(completionTokens) {
  return { prompt_tokens: 11, completion_tokens: completionTokens, total_tokens: 11 + completionTokens };
}

function startStream(res) {
  res.writeHead(200, {
    "content-type": "text/event-stream",
    "cache-control": "no-store",
    connection: "keep-alive",
  });
  return (event) => res.write(`data: ${JSON.stringify(event)}\n\n`);
}

function endStream(res, write, includeUsage, finishReason, completionTokens) {
  write(chunk({ delta: {}, finish_reason: finishReason }));
  if (includeUsage) {
    write(chunk(null, { usage: usage(completionTokens) }));
  }
  res.write("data: [DONE]\n\n");
  res.end();
}

/** The canned answer, one word every 200 ms. */
function streamWords(res, includeUsage) {
  const number = completions;
  const write = startStream(res);
  let index = 0;
  let closed = false;
  res.on("close", () => {
    if (!closed) {
      closed = true;
      clearInterval(timer);
      log(`completion ${number} closed by the client after ${index} of ${words.length} words`);
    }
  });
  write(chunk({ delta: { role: "assistant", content: words[index++] }, finish_reason: null }));
  const timer = setInterval(() => {
    if (closed) {
      return;
    }
    if (index < words.length) {
      write(chunk({ delta: { content: words[index++] }, finish_reason: null }));
      return;
    }
    closed = true;
    clearInterval(timer);
    endStream(res, write, includeUsage, "stop", words.length);
    log(`completion ${number} streamed ${words.length} words`);
  }, WORD_DELAY_MS);
}

/** `text` in `LONG_CHUNKS` pieces, one every `LONG_DELAY_MS`. */
async function streamChunks(res, includeUsage, text) {
  const number = completions;
  const write = startStream(res);
  let closed = false;
  res.on("close", () => {
    closed = true;
  });
  const size = Math.ceil(text.length / LONG_CHUNKS);
  write(chunk({ delta: { role: "assistant", content: "" }, finish_reason: null }));
  for (let start = 0; start < text.length; start += size) {
    if (closed) {
      log(`completion ${number} closed by the client`);
      return;
    }
    write(chunk({ delta: { content: text.slice(start, start + size) }, finish_reason: null }));
    await delay(LONG_DELAY_MS);
  }
  endStream(res, write, includeUsage, "stop", LONG_CHUNKS);
  log(`completion ${number} streamed ${text.length} characters`);
}

/** Optional text, then tool calls, in one streamed turn. `calls` is [{name, args}]. */
function streamToolCalls(res, includeUsage, calls, stage, preamble) {
  const write = startStream(res);
  write(chunk({ delta: { role: "assistant", content: "" }, finish_reason: null }));
  if (preamble) {
    write(chunk({ delta: { content: preamble }, finish_reason: null }));
  }
  calls.forEach(({ name, args }, index) => {
    const id = `call-fake-${name}-${stage}${index === 0 ? "" : `-${index}`}`;
    write(
      chunk({
        delta: { tool_calls: [{ index, id, type: "function", function: { name, arguments: JSON.stringify(args) } }] },
        finish_reason: null,
      }),
    );
  });
  endStream(res, write, includeUsage, "tool_calls", 12);
  log(`completion ${completions} called ${calls.map((call) => call.name).join(", ")}`);
}

/** A whole text in one chunk, or no text at all. */
function streamText(res, includeUsage, text) {
  const write = startStream(res);
  write(chunk({ delta: { role: "assistant", content: text }, finish_reason: null }));
  endStream(res, write, includeUsage, "stop", text ? 6 : 0);
  log(`completion ${completions} ended with ${text.length} characters`);
}

async function serveScenario(res, body, scenario, stage) {
  const includeUsage = body.stream_options?.include_usage === true;
  if (scenario.name === "long") {
    await streamChunks(res, includeUsage, LONG_ANSWER);
    return;
  }
  if (scenario.name === "brief") {
    streamText(res, includeUsage, BRIEF);
    return;
  }
  const tools = declaredTools(body);
  for (const needed of ["exec", "message"]) {
    if (!tools.includes(needed)) {
      log(`scenario ${scenario.name}: no ${needed} tool; declared tools: ${tools.join(", ") || "none"}`);
      writeJson(res, 400, { error: { message: `fake model: no ${needed} tool`, type: "invalid_request_error" } });
      return;
    }
  }
  if (stage === 0) {
    const command = scenario.slow ? `sleep 4; ${COUNT_COMMAND}` : COUNT_COMMAND;
    streamToolCalls(res, includeUsage, [{ name: "exec", args: { command } }], stage, scenario.preamble);
  } else if (stage === 1) {
    const calls = [{ name: "message", args: { action: "send", message: scenario.message } }];
    if (scenario.followup) {
      calls.push({ name: "message", args: { action: "send", message: scenario.followup } });
    }
    streamToolCalls(res, includeUsage, calls, stage);
  } else {
    // OpenClaw 2026.11.3 ends the run after a message-tool send, so this is only reached if a
    // later version calls the model again.
    streamText(res, includeUsage, scenario.ending);
  }
}

const server = http.createServer(async (req, res) => {
  const url = new URL(req.url ?? "/", "http://127.0.0.1");
  if (req.method === "GET" && url.pathname === "/health") {
    writeJson(res, 200, { ok: true, completions });
    return;
  }
  if (req.method === "GET" && url.pathname === "/v1/models") {
    writeJson(res, 200, { object: "list", data: [{ id: MODEL, object: "model", created: 0, owned_by: "fake" }] });
    return;
  }
  if (req.method === "POST" && url.pathname === "/v1/chat/completions") {
    let body;
    try {
      body = JSON.parse(await readBody(req));
    } catch {
      writeJson(res, 400, { error: { message: "invalid JSON body", type: "invalid_request_error" } });
      return;
    }
    completions += 1;
    const { scenario, stage, skipped, text = "" } = readTurn(body);
    // Whether the app's work context came with the message (docs/fork/DECISIONS.md 116).
    const isTypedChat = text.includes('"page":"OpenVision Chat"') && text.includes('"display":"Markdown"');
    log(
      `completion ${completions}: stream ${body.stream === true}, scenario ${scenario?.name ?? "canned"}, stage ${stage}, ` +
        `${skipped} other user messages, ${Array.isArray(body.messages) ? body.messages.length : 0} messages, ` +
        `typed-chat context ${isTypedChat ? "yes" : "no"}`,
    );
    if (body.stream === true) {
      if (scenario) {
        await serveScenario(res, body, scenario, stage);
      } else {
        streamWords(res, body.stream_options?.include_usage === true);
      }
      return;
    }
    writeJson(res, 200, {
      id: `chatcmpl-fake-${completions}`,
      object: "chat.completion",
      created: Math.floor(Date.now() / 1000),
      model: MODEL,
      choices: [{ index: 0, message: { role: "assistant", content: ANSWER }, finish_reason: "stop" }],
      usage: usage(words.length),
    });
    return;
  }
  log(`404 ${req.method} ${url.pathname}`);
  writeJson(res, 404, { error: { message: "not found", type: "invalid_request_error" } });
});

server.listen(port, "127.0.0.1", () => log(`listening on port ${port}`));
for (const signal of ["SIGINT", "SIGTERM"]) {
  process.on(signal, () => server.close(() => process.exit(0)));
}
