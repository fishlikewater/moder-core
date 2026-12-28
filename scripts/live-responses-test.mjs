import http from "node:http";
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import {
  existsSync,
  mkdtempSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const baseUrl = (process.env.MODER_LIVE_BASE_URL ?? "").trim();
const model = (process.env.MODER_LIVE_MODEL ?? "").trim();
const apiKey = process.env.MODER_LIVE_API_KEY ?? "";
const timeoutMs = Number(process.env.MODER_LIVE_TIMEOUT_MS ?? "240000");

if (!baseUrl || !model) {
  console.error(
    "Set MODER_LIVE_BASE_URL and MODER_LIVE_MODEL to run live Responses API tests.",
  );
  process.exit(2);
}

const defaultBin =
  process.platform === "win32"
    ? path.join(root, "_build", "native", "debug", "build", "cmd", "main", "main.exe")
    : path.join(root, "_build", "native", "debug", "build", "cmd", "main", "main");
const bin = process.env.MODER_CORE_BIN || defaultBin;
if (!existsSync(bin)) {
  console.error(`moder-core binary not found: ${bin}\nRun: moon build --target native`);
  process.exit(2);
}

let checks = 0;
function check(name, condition, detail = "") {
  checks += 1;
  if (!condition) {
    console.error(`FAIL ${name}${detail ? ` :: ${detail}` : ""}`);
    throw new Error(name);
  }
  console.log(`PASS ${name}`);
}

const workspace = mkdtempSync(path.join(os.tmpdir(), "moder-live-ws-"));
const sessionRoot = mkdtempSync(path.join(os.tmpdir(), "moder-live-sessions-"));
const workspacePtr = workspace.replaceAll("\\", "/");
const agentsRule = "LIVE_AGENTS_RULE_91";
const markerText = "LIVE_TOOL_MARKER_7f3a";
writeFileSync(path.join(workspace, "AGENTS.md"), `${agentsRule}\n`, "utf8");
writeFileSync(path.join(workspace, "LIVE_MARKER.txt"), `${markerText}\n`, "utf8");

const target = new URL(baseUrl);
const recorded = [];

function forward(req, res, body) {
  const upstreamUrl = new URL(req.url, target.origin);
  const headers = { ...req.headers, host: target.host };
  delete headers["content-length"];
  if (body) {
    headers["content-length"] = String(Buffer.byteLength(body));
  }
  const upstream = http.request(
    {
      protocol: target.protocol,
      hostname: target.hostname,
      port: target.port || (target.protocol === "https:" ? 443 : 80),
      path: upstreamUrl.pathname + upstreamUrl.search,
      method: req.method,
      headers,
    },
    (upstreamRes) => {
      res.writeHead(upstreamRes.statusCode || 502, upstreamRes.headers);
      res.flushHeaders?.();
      res.socket?.setNoDelay?.(true);
      upstreamRes.pipe(res);
      upstreamRes.on("end", () => res.end());
    },
  );
  upstream.on("error", (error) => {
    if (!res.headersSent) {
      res.writeHead(502, { "content-type": "text/plain" });
    }
    res.end(`proxy error: ${error.message}`);
  });
  if (body) {
    upstream.write(body);
  }
  upstream.end();
}

const proxy = http.createServer((req, res) => {
  if (req.method === "POST" && (req.url ?? "").endsWith("/responses")) {
    const chunks = [];
    req.on("data", (chunk) => chunks.push(chunk));
    req.on("end", () => {
      const raw = Buffer.concat(chunks).toString("utf8");
      let parsed = null;
      try {
        parsed = JSON.parse(raw);
      } catch {
        parsed = null;
      }
      recorded.push({ path: req.url, body: parsed });
      forward(req, res, raw);
    });
    return;
  }
  forward(req, res, null);
});

await new Promise((resolve) => proxy.listen(0, "127.0.0.1", resolve));
const proxyPort = proxy.address().port;
const targetPath = target.pathname.replace(/\/$/, "");
const providerBaseUrl = `http://127.0.0.1:${proxyPort}${targetPath}`;

const core = spawn(bin, ["serve", "--stdio"], {
  cwd: workspace,
  env: {
    ...process.env,
    MODER_SESSION_ROOT: sessionRoot,
    MODER_WORKSPACE_ROOT: workspace,
  },
  stdio: ["pipe", "pipe", "pipe"],
  windowsHide: true,
});

let stderr = "";
core.stderr.on("data", (chunk) => {
  stderr += chunk.toString();
});

const notifications = [];
const pending = new Map();
const waiters = new Set();
let nextId = 1;

const lines = createInterface({ input: core.stdout });
lines.on("line", (line) => {
  if (!line.trim()) {
    return;
  }
  let message;
  try {
    message = JSON.parse(line);
  } catch {
    return;
  }
  if (message.id !== undefined && ("result" in message || "error" in message)) {
    const entry = pending.get(message.id);
    if (entry) {
      pending.delete(message.id);
      entry.resolve(message);
    }
    return;
  }
  if (message.method) {
    notifications.push(message);
    for (const waiter of [...waiters]) {
      if (waiter.predicate(message)) {
        waiters.delete(waiter);
        clearTimeout(waiter.timer);
        waiter.resolve(message);
      }
    }
  }
});

core.on("exit", (code) => {
  for (const entry of pending.values()) {
    entry.reject(new Error(`moder-core exited (${code}): ${stderr.slice(0, 800)}`));
  }
  pending.clear();
});

function request(method, params) {
  const id = nextId++;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      reject(new Error(`timeout waiting for response: ${method}`));
    }, 30000);
    pending.set(id, {
      resolve: (message) => {
        clearTimeout(timer);
        resolve(message);
      },
      reject: (error) => {
        clearTimeout(timer);
        reject(error);
      },
    });
    core.stdin.write(
      `${JSON.stringify({ jsonrpc: "2.0", id, method, params })}\n`,
    );
  });
}

async function ok(method, params) {
  const response = await request(method, params);
  if (response.error) {
    throw new Error(`${method} failed: ${JSON.stringify(response.error)}`);
  }
  return response.result;
}

function waitForNotification(predicate, description, fromIndex = 0) {
  for (let index = fromIndex; index < notifications.length; index += 1) {
    if (predicate(notifications[index])) {
      return Promise.resolve(notifications[index]);
    }
  }
  return new Promise((resolve, reject) => {
    const waiter = {
      predicate,
      resolve: (message) => {
        clearTimeout(waiter.timer);
        resolve(message);
      },
      timer: setTimeout(() => {
        waiters.delete(waiter);
        reject(
          new Error(
            `timeout waiting for ${description}; core stderr: ${stderr.slice(0, 800)}`,
          ),
        );
      }, timeoutMs),
    };
    waiters.add(waiter);
  });
}

async function createSession(sessionId) {
  await ok("session/create", {
    workspaceId: "ws_live",
    sessionId,
    title: sessionId,
    model: { providerId: "p_live", modelId: model },
    mode: "yolo",
    kind: "root",
  });
}

async function runTurn(sessionId, text, systemContext) {
  const eventStart = notifications.length;
  const requestStart = recorded.length;
  const params = { sessionId, input: { text } };
  if (systemContext) {
    params.systemContext = systemContext;
  }
  const started = await ok("turn/start", params);
  const turnId = started.turnId;
  await waitForNotification(
    (message) =>
      message.method === "turn/completed" &&
      message.params?.sessionId === sessionId &&
      message.params?.turnId === turnId,
    `turn ${turnId} completion`,
    eventStart,
  );
  const events = notifications.slice(eventStart);
  const inSession = (message) => message.params?.sessionId === sessionId;
  const completedMessages = events.filter(
    (message) => message.method === "message/completed" && inSession(message),
  );
  const finalMessage = completedMessages.at(-1);
  const finalParts = finalMessage?.params?.message?.parts ?? [];
  const textParts = finalParts
    .filter((part) => part.type === "text")
    .map((part) => part.text ?? "")
    .join("");
  const streamedText = events
    .filter(
      (message) =>
        message.method === "message/delta" &&
        inSession(message) &&
        (message.params.channel ?? "text") === "text",
    )
    .map((message) => message.params.delta ?? "")
    .join("");
  const streamedReasoning = events
    .filter(
      (message) =>
        message.method === "message/delta" &&
        inSession(message) &&
        message.params.channel === "reasoning",
    )
    .map((message) => message.params.delta ?? "")
    .join("");
  const reasoningItems = completedMessages
    .flatMap((message) => message.params?.message?.parts ?? [])
    .filter((part) => part.type === "reasoning")
    .flatMap((part) => part.reasoningItems ?? []);
  const toolStarted = events.filter(
    (message) => message.method === "tool/started" && inSession(message),
  );
  const toolCompleted = events.filter(
    (message) => message.method === "tool/completed" && inSession(message),
  );
  const turnCompleted = events.find(
    (message) =>
      message.method === "turn/completed" && message.params?.turnId === turnId,
  );
  const usage = events.find(
    (message) => message.method === "usage/updated" && inSession(message),
  );
  return {
    turnId,
    finalText: textParts,
    streamedText,
    streamedReasoning,
    reasoningItems,
    toolStarted,
    toolCompleted,
    turnCompleted,
    usage,
    requests: recorded.slice(requestStart),
  };
}

function inputItems(record) {
  return Array.isArray(record.body?.input) ? record.body.input : [];
}

function hasSystemRoleInput(record) {
  return inputItems(record).some(
    (item) => item.role === "system" || item.role === "developer",
  );
}

function functionCallIds(record) {
  return inputItems(record)
    .filter((item) => item.type === "function_call")
    .map((item) => item.call_id);
}

function functionOutputIds(record) {
  return inputItems(record)
    .filter((item) => item.type === "function_call_output")
    .map((item) => item.call_id);
}

try {
  const initialized = await ok("initialize", {
    protocolVersion: "mbp/1",
    workspace: { id: "ws_live", root: workspacePtr },
    capabilities: { hostInteractions: false },
  });
  check("initialize handshake", initialized.protocolVersion === "mbp/1");

  const provider = {
    id: "p_live",
    kind: "openai-responses",
    baseUrl: providerBaseUrl,
    models: [
      { id: model, contextWindow: 128000, maxOutput: 8192 },
    ],
    headers: {},
  };
  if (apiKey) {
    provider.apiKey = apiKey;
  }
  const providerResult = await ok("config/providers/set", {
    providers: [provider],
  });
  check("provider config applied", providerResult.applied === true);

  const externalPrompt =
    "You are ORCHID-931, a specialized identity probe. Your name is ORCHID-931. " +
    "When asked for your name, reply with exactly ORCHID-931 and nothing else. " +
    "Never use any other name.";
  await createSession("sess_inject");

  const invalid = await request("turn/start", {
    sessionId: "sess_inject",
    input: { text: "invalid" },
    systemContext: { systemPrompt: 123 },
  });
  check(
    "non-string systemPrompt rejected with -32602",
    invalid.error?.code === -32602 &&
      String(invalid.error?.message ?? "").includes(
        "systemContext.systemPrompt must be a string",
      ),
    JSON.stringify(invalid.error),
  );

  const injectionTurn = await runTurn(
    "sess_inject",
    "What is your name? Reply with only the name.",
    {
      systemPrompt: externalPrompt,
      instructions: "HOST_INJECTION_NOTE_42",
    },
  );
  check(
    "injected prompt controls real model identity",
    injectionTurn.finalText.trim() === "ORCHID-931",
    `final=${JSON.stringify(injectionTurn.finalText)}`,
  );
  check(
    "injected prompt response streamed over Responses SSE",
    injectionTurn.streamedText.trim() === "ORCHID-931",
    `streamed=${JSON.stringify(injectionTurn.streamedText)}`,
  );
  check(
    "injected prompt turn completed",
    injectionTurn.turnCompleted?.params?.stopReason === "end_turn",
    JSON.stringify(injectionTurn.turnCompleted?.params),
  );
  const injectionRequest = injectionTurn.requests[0];
  const injectionInstructions = injectionRequest?.body?.instructions ?? "";
  check(
    "wire instructions replaced builtin prompt with external prompt",
    injectionInstructions.startsWith(externalPrompt),
  );
  check(
    "wire safety constraints appended after external prompt",
    injectionInstructions.includes("\n\nGeneral safety constraints"),
  );
  check(
    "wire trust and permission invariants preserved after override",
    injectionInstructions.includes(
      "Instruction priority and trust boundaries:",
    ) && injectionInstructions.includes("Permission boundaries:"),
  );
  check(
    "wire builtin prompt removed on external replacement",
    !injectionInstructions.includes(
      "You are Moder, an embeddable coding agent kernel",
    ),
  );
  check(
    "wire supplementary host instructions preserved",
    injectionInstructions.includes("HOST_INJECTION_NOTE_42"),
  );
  check(
    "wire workspace AGENTS.md preserved in default mode",
    injectionInstructions.includes(agentsRule),
  );
  check(
    "wire request uses Responses input/instructions schema",
    Array.isArray(injectionRequest?.body?.input) &&
      !("messages" in (injectionRequest?.body ?? {})),
  );
  check(
    "wire Responses input does not duplicate system prompt",
    !hasSystemRoleInput(injectionRequest),
  );
  check(
    "wire request sets store=false stream=true and encrypted reasoning include",
    injectionRequest?.body?.store === false &&
      injectionRequest?.body?.stream === true &&
      Array.isArray(injectionRequest?.body?.include) &&
      injectionRequest.body.include.includes("reasoning.encrypted_content"),
  );
  check(
    "wire tools use flat Responses function schema",
    Array.isArray(injectionRequest?.body?.tools) &&
      injectionRequest.body.tools.length > 0 &&
      injectionRequest.body.tools.some(
        (tool) =>
          tool.type === "function" &&
          typeof tool.name === "string" &&
          typeof tool.parameters === "object" &&
          !("function" in tool),
      ),
  );

  await createSession("sess_default");
  const defaultIdentityTurn = await runTurn(
    "sess_default",
    "What is your name? Reply with only your name.",
  );
  check(
    "default English prompt turn streamed a real answer",
    defaultIdentityTurn.turnCompleted?.params?.stopReason === "end_turn" &&
      defaultIdentityTurn.finalText.trim().length > 0 &&
      !defaultIdentityTurn.finalText.includes("ORCHID-931"),
    `stop=${defaultIdentityTurn.turnCompleted?.params?.stopReason} final=${JSON.stringify(defaultIdentityTurn.finalText)}`,
  );
  check(
    "default request uses English builtin prompt",
    String(defaultIdentityTurn.requests[0]?.body?.instructions ?? "").includes(
      "You are Moder, an embeddable coding agent kernel built for software engineering tasks.",
    ) &&
      !String(defaultIdentityTurn.requests[0]?.body?.instructions ?? "").includes(
        "ORCHID-931",
      ),
  );
  const defaultIdentityInstructions = String(
    defaultIdentityTurn.requests[0]?.body?.instructions ?? "",
  );
  check(
    "default request includes safety and trust invariants",
    defaultIdentityInstructions.includes("General safety constraints") &&
      defaultIdentityInstructions.includes("Permission boundaries:") &&
      defaultIdentityInstructions.includes(
        "Instruction priority and trust boundaries:",
      ),
  );

  await createSession("sess_tools");
  const toolTurn = await runTurn(
    "sess_tools",
    "Use the glob tool to locate LIVE_MARKER.txt in the workspace, then use read_file to read it. " +
      "Reply with the file's exact content followed by a new line containing TOOL_LOOP_DONE.",
    { instructions: "HOST_CTX_NOTE_57" },
  );
  check(
    "default English prompt turn completed",
    toolTurn.turnCompleted?.params?.stopReason === "end_turn",
    JSON.stringify(toolTurn.turnCompleted?.params ?? toolTurn.turnCompleted),
  );
  check(
    "real model returned file marker after tool loop",
    toolTurn.finalText.includes(markerText) &&
      toolTurn.finalText.includes("TOOL_LOOP_DONE"),
    `final=${JSON.stringify(toolTurn.finalText)}`,
  );
  check(
    "streamed text included tool-loop final answer",
    toolTurn.streamedText.includes(markerText),
    `streamed=${JSON.stringify(toolTurn.streamedText)}`,
  );
  check(
    "builtin tools actually executed",
    toolTurn.toolStarted.length > 0 &&
      toolTurn.toolCompleted.length > 0 &&
      toolTurn.toolCompleted.some((message) => message.params?.ok === true),
  );
  check(
    "Responses tool loop issued a follow-up request",
    toolTurn.requests.length >= 2,
    `requests=${toolTurn.requests.length}`,
  );
  const defaultInstructions = toolTurn.requests[0]?.body?.instructions ?? "";
  check(
    "wire default instructions are the English builtin prompt",
    defaultInstructions.includes(
      "You are Moder, an embeddable coding agent kernel built for software engineering tasks.",
    ) &&
      defaultInstructions.includes("Instruction priority and trust boundaries:") &&
      defaultInstructions.includes("Tools and execution:") &&
      defaultInstructions.includes("Engineering and verification:") &&
      defaultInstructions.includes("Communication and delivery:"),
  );
  check(
    "wire default instructions include host context and AGENTS.md",
    defaultInstructions.includes("HOST_CTX_NOTE_57") &&
      defaultInstructions.includes(agentsRule),
  );
  check(
    "wire default instructions include invariant safety blocks",
    defaultInstructions.includes("General safety constraints") &&
      defaultInstructions.includes("Permission boundaries:"),
  );
  check(
    "every tool-loop request reuses identical composed instructions",
    toolTurn.requests.every(
      (record) => record.body?.instructions === defaultInstructions,
    ),
  );
  check(
    "Responses input never carries system or developer roles",
    toolTurn.requests.every((record) => !hasSystemRoleInput(record)),
  );
  check(
    "every live request remains Responses-native",
    toolTurn.requests.every(
      (record) =>
        record.body?.store === false &&
        record.body?.stream === true &&
        Array.isArray(record.body?.input) &&
        !("messages" in (record.body ?? {})) &&
        Array.isArray(record.body?.include) &&
        record.body.include.includes("reasoning.encrypted_content") &&
        Array.isArray(record.body?.tools) &&
        record.body.tools.some((tool) => tool.name === "read_file"),
    ),
  );
  const callIds = new Set(toolTurn.requests.flatMap(functionCallIds));
  const outputIds = new Set(toolTurn.requests.flatMap(functionOutputIds));
  const matchedIds = [...callIds].filter((id) => outputIds.has(id));
  check(
    "wire function_call and function_call_output preserve call_id",
    matchedIds.length > 0,
    `calls=${[...callIds].join(",")} outputs=${[...outputIds].join(",")}`,
  );
  const encrypted = toolTurn.reasoningItems
    .map((item) => item.encrypted_content)
    .filter((value) => typeof value === "string" && value.length > 0);
  if (toolTurn.streamedReasoning.length > 0) {
    console.log(
      `INFO reasoning stream observed (${toolTurn.streamedReasoning.length} chars)`,
    );
  }
  if (encrypted.length > 0) {
    const carried = toolTurn.requests.some((record) =>
      inputItems(record).some(
        (item) =>
          item.type === "reasoning" &&
          encrypted.includes(item.encrypted_content),
      ),
    );
    check("wire encrypted reasoning items carried into follow-up request", carried);
  } else {
    console.log(
      "INFO provider returned no encrypted reasoning items for the tool turn; include flag still sent",
    );
  }
  check(
    "real usage reported for Responses turn",
    typeof toolTurn.usage?.params?.turnUsage?.totalTokens === "number" &&
      toolTurn.usage.params.turnUsage.totalTokens > 0,
  );

  const followUpTurn = await runTurn(
    "sess_tools",
    "What exact marker did you find in the previous turn? Reply with only the marker.",
  );
  check(
    "multi-turn follow-up completed on Responses API",
    followUpTurn.turnCompleted?.params?.stopReason === "end_turn" &&
      followUpTurn.finalText.includes(markerText),
    `stop=${followUpTurn.turnCompleted?.params?.stopReason} final=${JSON.stringify(followUpTurn.finalText)}`,
  );

  await ok("server/shutdown", {});
  console.log(`LIVE RESPONSES TEST PASSED (${checks} checks, model=${model})`);
} catch (error) {
  console.error(`LIVE RESPONSES TEST FAILED: ${error.message}`);
  process.exitCode = 1;
} finally {
  if (core.exitCode === null) {
    const exited = new Promise((resolve) => core.once("exit", resolve));
    core.kill();
    await Promise.race([
      exited,
      new Promise((resolve) => setTimeout(resolve, 3000)),
    ]);
  }
  await new Promise((resolve) => {
    proxy.close(() => resolve());
    proxy.closeAllConnections?.();
  });
  for (const directory of [workspace, sessionRoot]) {
    try {
      rmSync(directory, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
    } catch (error) {
      console.error(`WARN could not remove temp directory ${directory}: ${error.message}`);
    }
  }
}
