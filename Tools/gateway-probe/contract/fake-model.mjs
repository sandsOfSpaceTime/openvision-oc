// OpenVision OC - fake-model.mjs
// A fake OpenAI-compatible model for the contract test (docs/fork/PLAN.md section 12, layer 3).
// Every chat completion is the same canned answer, streamed one word every 200 ms (about 6 s), so
// the probe can cut a reply mid-way. Its chunk shapes follow OpenClaw 2026.11.3's
// scripts/e2e/mock-openai-server.mjs (MIT; see THIRD_PARTY_NOTICES.md). No dependencies; it
// listens on 127.0.0.1 only and logs paths and counts, never request bodies.
//
//   node fake-model.mjs <port>     serve
//   node fake-model.mjs --answer   print the canned answer

import http from "node:http";

const ANSWER =
  "This is the contract test's canned answer. It arrives one word at a time, slowly enough " +
  "that the probe can cut the socket halfway and check that nothing is doubled.";
const MODEL = "fake-model";
const WORD_DELAY_MS = 200;
const MAX_BODY_BYTES = 8 * 1024 * 1024;

if (process.argv[2] === "--answer") {
  process.stdout.write(ANSWER);
  process.exit(0);
}

const port = Number(process.argv[2]);
if (!Number.isInteger(port) || port <= 0 || port > 65535) {
  console.error("usage: node fake-model.mjs <port> | --answer");
  process.exit(64);
}

const words = ANSWER.split(" ").map((word, index) => (index === 0 ? word : ` ${word}`));
let completions = 0;

function log(message) {
  console.log(`fake-model: ${message}`);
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

function stream(res, includeUsage) {
  const number = completions;
  res.writeHead(200, {
    "content-type": "text/event-stream",
    "cache-control": "no-store",
    connection: "keep-alive",
  });
  let index = 0;
  let closed = false;
  const write = (event) => res.write(`data: ${JSON.stringify(event)}\n\n`);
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
    write(chunk({ delta: {}, finish_reason: "stop" }));
    if (includeUsage) {
      write(
        chunk(null, {
          usage: { prompt_tokens: 11, completion_tokens: words.length, total_tokens: 11 + words.length },
        }),
      );
    }
    res.write("data: [DONE]\n\n");
    res.end();
    log(`completion ${number} streamed ${words.length} words`);
  }, WORD_DELAY_MS);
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
    log(`completion ${completions}: stream ${body.stream === true}`);
    if (body.stream === true) {
      stream(res, body.stream_options?.include_usage === true);
      return;
    }
    writeJson(res, 200, {
      id: `chatcmpl-fake-${completions}`,
      object: "chat.completion",
      created: Math.floor(Date.now() / 1000),
      model: MODEL,
      choices: [{ index: 0, message: { role: "assistant", content: ANSWER }, finish_reason: "stop" }],
      usage: { prompt_tokens: 11, completion_tokens: words.length, total_tokens: 11 + words.length },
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
