import { createHash } from "node:crypto";
import {
  existsSync,
  mkdirSync,
  mkdtempSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import { createServer } from "node:http";
import os from "node:os";
import path from "node:path";
import { isDeepStrictEqual } from "node:util";

import { ModerClient } from "../../sdk/typescript/dist/src/client.js";

export const PROMPT_SCENARIO_IDS = Object.freeze([
  "stable-repeat",
  "host-context-change",
  "core-override",
  "workspace-skills-change",
  "host-tool-order",
  "cache-protocols",
  "cache-usage",
]);

const WORKSPACE_ID = "ws_e03";
const CHAT_PROVIDER_ID = "e03-loopback-chat";
const RESPONSES_PROVIDER_ID = "e03-loopback-responses";
const ANTHROPIC_PROVIDER_ID = "e03-loopback-anthropic";
const ANTHROPIC_TEXT_PROVIDER_ID = "e03-loopback-anthropic-text";
const CHAT_MODEL_ID = "e03-chat-model";
const RESPONSES_MODEL_ID = "e03-responses-model";
const ANTHROPIC_MODEL_ID = "e03-anthropic-model";
const ANTHROPIC_TEXT_MODEL_ID = "e03-anthropic-text-model";
const EMPTY_ENV_KEYS = [
  "HTTP_PROXY",
  "HTTPS_PROXY",
  "ALL_PROXY",
  "http_proxy",
  "https_proxy",
  "all_proxy",
  "OPENAI_API_KEY",
  "ANTHROPIC_API_KEY",
  "GOOGLE_API_KEY",
  "GEMINI_API_KEY",
  "AZURE_OPENAI_API_KEY",
  "AZURE_OPENAI_ENDPOINT",
  "OPENROUTER_API_KEY",
  "DEEPSEEK_API_KEY",
  "XAI_API_KEY",
  "GROQ_API_KEY",
  "MISTRAL_API_KEY",
  "TOGETHER_API_KEY",
  "FIREWORKS_API_KEY",
  "COHERE_API_KEY",
  "PERPLEXITY_API_KEY",
  "OPENAI_BASE_URL",
  "ANTHROPIC_BASE_URL",
  "OPENAI_API_BASE",
  "OLLAMA_HOST",
  "AWS_ACCESS_KEY_ID",
  "AWS_SECRET_ACCESS_KEY",
  "AWS_SESSION_TOKEN",
  "GITHUB_TOKEN",
  "GH_TOKEN",
  "MODER_API_KEY",
  "MODER_PROVIDER_API_KEY",
  "MODER_SANDBOX_FORCE_UNAVAILABLE",
  "MODER_BWRAP",
  "MODER_SHELL",
  "MODER_BASH",
  "MODER_SANDBOX_REQUIRE_AVAILABLE",
  "MODER_TEST_FAIL_PROCESS_TREE_CLEANUP",
  "MODER_HOST_ARCH",
];
const CAPABILITIES = Object.freeze(["text", "tools", "promptCache"]);
const MODELS = Object.freeze({
  [CHAT_PROVIDER_ID]: {
    id: CHAT_MODEL_ID,
    contextWindow: 16384,
    maxOutput: 512,
    capabilities: CAPABILITIES,
  },
  [RESPONSES_PROVIDER_ID]: {
    id: RESPONSES_MODEL_ID,
    contextWindow: 16384,
    maxOutput: 512,
    capabilities: CAPABILITIES,
  },
  [ANTHROPIC_PROVIDER_ID]: {
    id: ANTHROPIC_MODEL_ID,
    contextWindow: 16384,
    maxOutput: 512,
    capabilities: Object.freeze(["text", "tools"]),
  },
  [ANTHROPIC_TEXT_PROVIDER_ID]: {
    id: ANTHROPIC_TEXT_MODEL_ID,
    contextWindow: 16384,
    maxOutput: 512,
    capabilities: Object.freeze(["text"]),
  },
});
const PLAN_KEYS = Object.freeze([
  "version",
  "stablePrefixDigest",
  "dynamicDigest",
  "partitions",
  "cache",
  "changeReasons",
]);
const PARTITION_IDS = Object.freeze([
  "core",
  "invariants",
  "workspace",
  "skills",
  "tools",
  "host_context",
]);
const PARTITION_SCOPES = Object.freeze([
  "stable",
  "stable",
  "stable",
  "stable",
  "stable",
  "dynamic",
]);
const REASON_ORDER = Object.freeze([
  "core",
  "invariants",
  "workspace",
  "skills",
  "tools",
  "host_context",
  "cache",
]);
const CACHE_KEYS = Object.freeze([
  "providerKind",
  "optionSupported",
  "requested",
  "wire",
  "key",
]);

class PromptScenarioError extends Error {
  constructor(code, detail = "") {
    super(detail.length > 0 ? `${code}: ${detail}` : code);
    this.name = "PromptScenarioError";
    this.code = code;
  }
}

function ensure(condition, code, detail = "") {
  if (!condition) {
    throw new PromptScenarioError(code, detail);
  }
}

function asObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value) ? value : null;
}

function sha256Hex(text) {
  return createHash("sha256").update(text, "utf8").digest("hex");
}

function canonicalJson(value) {
  if (Array.isArray(value)) {
    return `[${value.map((item) => canonicalJson(item)).join(",")}]`;
  }
  if (value !== null && typeof value === "object") {
    const keys = Object.keys(value).sort((left, right) => {
      if (left.length !== right.length) {
        return left.length - right.length;
      }
      return left < right ? -1 : left > right ? 1 : 0;
    });
    return `{${keys.map((key) => `${JSON.stringify(key)}:${canonicalJson(value[key])}`).join(",")}}`;
  }
  return JSON.stringify(value);
}

function ensureExactKeys(value, expected, code, label) {
  ensure(
    isDeepStrictEqual(Object.keys(value).sort(), [...expected].sort()),
    code,
    `${label} keys`,
  );
}

function assertPromptPlanContract(plan, label) {
  const value = asObject(plan);
  ensure(value !== null, "invalid_prompt_plan", `${label} must be an object`);
  ensureExactKeys(value, PLAN_KEYS, "invalid_prompt_plan", label);
  ensure(value.version === 1, "invalid_prompt_plan", `${label}.version`);
  const hex = /^[0-9a-f]{64}$/;
  ensure(
    typeof value.stablePrefixDigest === "string" && hex.test(value.stablePrefixDigest),
    "invalid_prompt_plan",
    `${label}.stablePrefixDigest`,
  );
  ensure(
    typeof value.dynamicDigest === "string" && hex.test(value.dynamicDigest),
    "invalid_prompt_plan",
    `${label}.dynamicDigest`,
  );
  ensure(Array.isArray(value.partitions), "invalid_prompt_plan", `${label}.partitions`);
  ensure(value.partitions.length === 6, "invalid_prompt_plan", `${label}.partitions.length`);
  for (let index = 0; index < value.partitions.length; index += 1) {
    const partition = asObject(value.partitions[index]);
    ensure(partition !== null, "invalid_prompt_plan", `${label}.partitions[${index}]`);
    ensureExactKeys(partition, ["id", "scope", "digest"], "invalid_prompt_plan", `${label}.partitions[${index}]`);
    ensure(
      partition.id === PARTITION_IDS[index] &&
        partition.scope === PARTITION_SCOPES[index] &&
        typeof partition.digest === "string" &&
        hex.test(partition.digest),
      "invalid_prompt_plan",
      `${label}.partitions[${index}]`,
    );
  }
  const anchors = value.partitions
    .slice(0, 5)
    .map((partition) => ({ digest: partition.digest, id: partition.id }));
  ensure(
    value.stablePrefixDigest === sha256Hex(canonicalJson(anchors)),
    "invalid_prompt_plan",
    `${label}.stablePrefixDigest must bind stable partitions: expected ${sha256Hex(canonicalJson(anchors))}, got ${value.stablePrefixDigest}`,
  );
  ensure(
    value.dynamicDigest === value.partitions[5].digest,
    "invalid_prompt_plan",
    `${label}.dynamicDigest must match host_context`,
  );
  const cache = asObject(value.cache);
  ensure(cache !== null, "invalid_prompt_plan", `${label}.cache`);
  ensureExactKeys(cache, CACHE_KEYS, "invalid_prompt_plan", `${label}.cache`);
  ensure(
    ["openai-compatible", "openai-responses", "anthropic"].includes(cache.providerKind),
    "invalid_prompt_plan",
    `${label}.cache.providerKind`,
  );
  ensure(typeof cache.optionSupported === "boolean", "invalid_prompt_plan", `${label}.cache.optionSupported`);
  ensure(
    ["auto", "disabled", "omitted"].includes(cache.requested),
    "invalid_prompt_plan",
    `${label}.cache.requested`,
  );
  const optionSupported = cache.providerKind !== "anthropic";
  const sentKey = optionSupported && cache.requested === "auto";
  ensure(
    cache.optionSupported === optionSupported &&
      cache.wire === (sentKey ? "prompt-cache-key" : "none") &&
      cache.key === (sentKey ? "moder" : ""),
    "invalid_prompt_plan",
    `${label}.cache strategy`,
  );
  ensure(Array.isArray(value.changeReasons), "invalid_prompt_plan", `${label}.changeReasons`);
  if (value.changeReasons.length === 1 && value.changeReasons[0] === "baseline") {
    ensureExactKeys(value, PLAN_KEYS, "invalid_prompt_plan", label);
  } else {
    let previous = -1;
    for (const reason of value.changeReasons) {
      const index = REASON_ORDER.indexOf(reason);
      ensure(index > previous, "invalid_prompt_plan", `${label}.changeReasons order`);
      previous = index;
    }
  }
  return value;
}

function paramsOf(event) {
  return asObject(event?.params) ?? {};
}

function findEvents(events, method, predicate = () => true) {
  return events.filter((event) => event?.method === method && predicate(paramsOf(event)));
}

function terminalFor(events, sessionId, turnId) {
  return findEvents(events, "turn/completed", (params) => (
    params.sessionId === sessionId && params.turnId === turnId
  )).at(-1);
}

function usageEventFor(events, sessionId, turnId) {
  return findEvents(events, "usage/updated", (params) => (
    params.sessionId === sessionId && params.turnId === turnId
  )).at(-1);
}

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function waitForValue(predicate, code, timeoutMs = 20_000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    const value = predicate();
    if (value) {
      return value;
    }
    await sleep(10);
  }
  throw new PromptScenarioError(code);
}

function withTimeout(promise, ms) {
  return new Promise((resolve) => {
    let settled = false;
    const timer = setTimeout(() => {
      if (!settled) {
        settled = true;
        resolve(undefined);
      }
    }, ms);
    promise.then((value) => {
      if (!settled) {
        settled = true;
        clearTimeout(timer);
        resolve(value);
      }
    });
  });
}

function writeJson(res, status, payload) {
  res.writeHead(status, { "content-type": "application/json; charset=utf-8" });
  res.end(`${JSON.stringify(payload)}\n`, "utf8");
}

function writeSse(res, frame) {
  const data = JSON.stringify(frame);
  res.write(`data: ${data}\n\n`, "utf8");
}

function writeNamedSse(res, event, frame) {
  res.write(`event: ${event}\ndata: ${JSON.stringify(frame)}\n\n`, "utf8");
}

function collectText(value, target) {
  if (typeof value === "string") {
    target.push(value);
    return;
  }
  if (!Array.isArray(value)) {
    return;
  }
  for (const block of value) {
    const object = asObject(block);
    if (object && object.type === "text" && typeof object.text === "string") {
      target.push(object.text);
    }
  }
}

function observeRequest(body, protocol, sequence, bodyBytes) {
  const systemParts = [];
  const messages = Array.isArray(body.messages) ? body.messages : [];
  for (const message of messages) {
    const object = asObject(message);
    if (object?.role === "system") {
      collectText(object.content, systemParts);
    }
  }
  if (systemParts.length === 0 && protocol === "responses" && typeof body.instructions === "string") {
    systemParts.push(body.instructions);
  }
  if (systemParts.length === 0 && protocol === "anthropic" && body.system !== undefined) {
    collectText(body.system, systemParts);
  }
  const tools = Array.isArray(body.tools) ? body.tools : [];
  const toolNames = tools
    .map((tool) => {
      const object = asObject(tool) ?? {};
      const fn = asObject(object.function) ?? {};
      return typeof fn.name === "string"
        ? fn.name
        : typeof object.name === "string"
          ? object.name
          : "";
    })
    .filter((name) => name.length > 0);
  return {
    sequence,
    protocol,
    model: typeof body.model === "string" ? body.model : "",
    toolNames,
    systemText: systemParts.join("\n"),
    promptCacheKey: typeof body.prompt_cache_key === "string" ? body.prompt_cache_key : null,
    bodyBytes,
  };
}

function buildChatUsage(usage) {
  if (!usage) {
    return null;
  }
  const frame = {};
  if (Number.isSafeInteger(usage.inputTokens)) {
    frame.prompt_tokens = usage.inputTokens;
  }
  if (Number.isSafeInteger(usage.outputTokens)) {
    frame.completion_tokens = usage.outputTokens;
  }
  if (Number.isSafeInteger(usage.cacheReadTokens)) {
    frame.prompt_tokens_details = { cached_tokens: usage.cacheReadTokens };
  }
  if (Number.isSafeInteger(usage.cacheWriteTokens)) {
    frame.cache_creation_tokens = usage.cacheWriteTokens;
  }
  return Object.keys(frame).length > 0 ? frame : null;
}

function buildResponsesUsage(usage) {
  if (!usage) {
    return null;
  }
  const frame = {};
  if (Number.isSafeInteger(usage.inputTokens)) {
    frame.input_tokens = usage.inputTokens;
  }
  if (Number.isSafeInteger(usage.outputTokens)) {
    frame.output_tokens = usage.outputTokens;
  }
  const details = {};
  if (Number.isSafeInteger(usage.cacheReadTokens)) {
    details.cached_tokens = usage.cacheReadTokens;
  }
  if (Number.isSafeInteger(usage.cacheWriteTokens)) {
    details.cache_write_tokens = usage.cacheWriteTokens;
  }
  if (Object.keys(details).length > 0) {
    frame.input_tokens_details = details;
  }
  return Object.keys(frame).length > 0 ? frame : null;
}

function buildAnthropicStartUsage(usage) {
  if (!usage) {
    return null;
  }
  const frame = {};
  if (Number.isSafeInteger(usage.inputTokens)) {
    frame.input_tokens = usage.inputTokens;
  }
  if (Number.isSafeInteger(usage.cacheReadTokens)) {
    frame.cache_read_input_tokens = usage.cacheReadTokens;
  }
  if (Number.isSafeInteger(usage.cacheWriteTokens)) {
    frame.cache_creation_input_tokens = usage.cacheWriteTokens;
  }
  return Object.keys(frame).length > 0 ? frame : null;
}

function streamChatSpec(res, spec, settle) {
  const modelBase = {
    id: "chatcmpl-e03",
    object: "chat.completion.chunk",
    created: 0,
    model: CHAT_MODEL_ID,
  };
  res.writeHead(200, {
    "content-type": "text/event-stream; charset=utf-8",
    "cache-control": "no-cache",
  });
  writeSse(res, {
    ...modelBase,
    choices: [{ index: 0, delta: { content: spec.text ?? "" }, finish_reason: null }],
  });
  writeSse(res, {
    ...modelBase,
    choices: [{ index: 0, delta: {}, finish_reason: "stop" }],
  });
  const usage = buildChatUsage(spec.usage);
  if (usage) {
    writeSse(res, { ...modelBase, choices: [], usage });
  }
  res.write("data: [DONE]\n\n", "utf8");
  res.end(() => settle("success"));
}

function streamResponsesSpec(res, spec, settle) {
  res.writeHead(200, {
    "content-type": "text/event-stream; charset=utf-8",
    "cache-control": "no-cache",
  });
  if (typeof spec.text === "string" && spec.text.length > 0) {
    writeNamedSse(res, "response.output_text.delta", {
      type: "response.output_text.delta",
      item_id: "msg_e03",
      output_index: 0,
      content_index: 0,
      delta: spec.text,
    });
  }
  const usage = buildResponsesUsage(spec.usage);
  const response = {
    id: "resp_e03",
    status: "completed",
  };
  if (usage) {
    response.usage = usage;
  }
  writeNamedSse(res, "response.completed", {
    type: "response.completed",
    response,
  });
  res.end(() => settle("success"));
}

function streamAnthropicSpec(res, spec, settle) {
  res.writeHead(200, {
    "content-type": "text/event-stream; charset=utf-8",
    "cache-control": "no-cache",
  });
  const startUsage = buildAnthropicStartUsage(spec.usage);
  writeSse(res, {
    type: "message_start",
    message: {
      id: "msg_e03",
      type: "message",
      role: "assistant",
      model: ANTHROPIC_MODEL_ID,
      content: [],
      stop_reason: null,
      stop_sequence: null,
      usage: startUsage ?? {},
    },
  });
  writeSse(res, {
    type: "content_block_start",
    index: 0,
    content_block: { type: "text", text: "" },
  });
  if (typeof spec.text === "string" && spec.text.length > 0) {
    writeSse(res, {
      type: "content_block_delta",
      index: 0,
      delta: { type: "text_delta", text: spec.text },
    });
  }
  writeSse(res, {
    type: "content_block_stop",
    index: 0,
  });
  writeSse(res, {
    type: "message_delta",
    delta: { stop_reason: "end_turn", stop_sequence: null },
    usage: {
      output_tokens: Number.isSafeInteger(spec.usage?.outputTokens) ? spec.usage.outputTokens : 0,
    },
  });
  writeSse(res, { type: "message_stop" });
  res.end(() => settle("success"));
}

function routeProtocol(pathname) {
  if (pathname === "/v1/chat/completions") {
    return "chat";
  }
  if (pathname === "/v1/responses") {
    return "responses";
  }
  if (pathname === "/v1/messages") {
    return "anthropic";
  }
  return null;
}

async function startPromptProvider(script) {
  ensure(Array.isArray(script) && script.length > 0, "invalid_provider_script");
  const pending = new Set();
  const requests = [];
  const violations = [];
  let received = 0;
  let closing = false;
  const server = createServer((req, res) => {
    const pathname = new URL(req.url ?? "/", "http://127.0.0.1").pathname;
    const protocol = routeProtocol(pathname);
    if (req.method !== "POST" || protocol === null) {
      violations.push("unexpected_provider_route");
      writeJson(res, 404, { error: { code: "not_found", message: "route not found" } });
      req.resume();
      return;
    }
    const chunks = [];
    let bytes = 0;
    let tooLarge = false;
    req.on("data", (chunk) => {
      bytes += chunk.length;
      if (bytes > 12 * 1024 * 1024) {
        tooLarge = true;
        return;
      }
      chunks.push(chunk);
    });
    req.on("error", () => {
      violations.push("provider_request_stream_failed");
      res.destroy();
    });
    req.on("end", () => {
      if (tooLarge) {
        violations.push("provider_request_too_large");
        writeJson(res, 413, { error: { code: "too_large", message: "request too large" } });
        return;
      }
      let body;
      try {
        body = JSON.parse(Buffer.concat(chunks).toString("utf8"));
      } catch {
        violations.push("provider_request_not_json");
        writeJson(res, 400, { error: { code: "invalid_json", message: "invalid json" } });
        return;
      }
      const parsedBody = asObject(body);
      if (!parsedBody) {
        violations.push("provider_request_not_object");
        writeJson(res, 400, { error: { code: "invalid_json", message: "invalid json object" } });
        return;
      }
      const sequence = received;
      received += 1;
      requests.push(observeRequest(parsedBody, protocol, sequence, bytes));
      const spec = script[sequence];
      if (!spec || spec.protocol !== protocol) {
        violations.push("provider_protocol_mismatch");
        writeJson(res, 400, { error: { code: "unexpected_request", message: "unexpected request" } });
        return;
      }
      let settled = false;
      const settle = (outcome) => {
        if (settled) {
          return;
        }
        settled = true;
        pending.delete(res);
        if (outcome !== "success") {
          violations.push("provider_request_aborted");
        }
      };
      pending.add(res);
      res.on("close", () => {
        if (!closing && !res.writableEnded) {
          settle("aborted");
        }
      });
      if (protocol === "chat") {
        streamChatSpec(res, spec, settle);
      } else if (protocol === "responses") {
        streamResponsesSpec(res, spec, settle);
      } else {
        streamAnthropicSpec(res, spec, settle);
      }
    });
  });
  server.on("clientError", (_error, socket) => {
    socket.destroy();
  });
  await new Promise((resolve, reject) => {
    const onError = (error) => reject(error);
    server.once("error", onError);
    server.listen(0, "127.0.0.1", () => {
      server.off("error", onError);
      resolve();
    });
  });
  const address = server.address();
  if (address === null || typeof address === "string") {
    server.close();
    throw new PromptScenarioError("provider_bind_failed");
  }
  return {
    baseUrl: `http://127.0.0.1:${address.port}/v1`,
    requests,
    violations,
    get received() {
      return received;
    },
    async close() {
      closing = true;
      for (const res of pending) {
        res.destroy();
      }
      pending.clear();
      if (typeof server.closeAllConnections === "function") {
        server.closeAllConnections();
      }
      await new Promise((resolve) => server.close(() => resolve()));
    },
  };
}

function isolatedEnvironment(tempRoot, sessionRoot, workspaceRoot) {
  const env = {};
  for (const key of EMPTY_ENV_KEYS) {
    env[key] = "";
  }
  env.NO_PROXY = "127.0.0.1,localhost";
  env.no_proxy = "127.0.0.1,localhost";
  env.MODER_SESSION_ROOT = sessionRoot;
  env.MODER_WORKSPACE_ROOT = workspaceRoot;
  env.HOME = tempRoot;
  env.USERPROFILE = tempRoot;
  env.XDG_CONFIG_HOME = path.join(tempRoot, "xdg-config");
  env.XDG_DATA_HOME = path.join(tempRoot, "xdg-data");
  env.XDG_CACHE_HOME = path.join(tempRoot, "xdg-cache");
  return env;
}

async function createSession(client, sessionId, providerId) {
  const created = await client.request("session/create", {
    workspaceId: WORKSPACE_ID,
    sessionId,
    title: sessionId,
    titleGenerationEnabled: false,
    model: { providerId, modelId: MODELS[providerId].id },
    mode: "yolo",
    kind: "root",
  });
  ensure(created?.session?.sessionId === sessionId, "session_create_failed");
}

async function runTurn(client, events, sessionId, text, {
  systemContext,
  requestOptions,
  timeoutMs = 20_000,
} = {}) {
  const params = { sessionId, input: { text } };
  if (systemContext !== undefined) {
    params.systemContext = systemContext;
  }
  if (requestOptions !== undefined) {
    params.requestOptions = requestOptions;
  }
  const accepted = await client.request("turn/start", params);
  ensure(accepted?.accepted === true && typeof accepted.turnId === "string", "turn_not_accepted");
  const terminal = await waitForValue(
    () => terminalFor(events, sessionId, accepted.turnId),
    "terminal_timeout",
    timeoutMs,
  );
  return { turnId: accepted.turnId, terminal };
}

async function runSuccessfulTurn(client, events, sessionId, text, options = {}) {
  const outcome = await runTurn(client, events, sessionId, text, options);
  ensure(
    paramsOf(outcome.terminal).stopReason === "end_turn",
    "turn_failed",
    `${sessionId}/${outcome.turnId}`,
  );
  return outcome;
}

function promptPlanForTurn(events, sessionId, turnId, label) {
  const event = usageEventFor(events, sessionId, turnId);
  ensure(event !== undefined, "prompt_plan_usage_missing", label);
  return assertPromptPlanContract(paramsOf(event).promptPlan, label);
}

async function sessionSnapshot(client, sessionId, label) {
  const result = asObject(await client.request("session/get", { sessionId }));
  ensure(result !== null, "session_get_failed", sessionId);
  const plan = assertPromptPlanContract(result.promptPlan, `${label}.sessionPlan`);
  return { result, plan };
}

async function successfulTurnWithPlan(client, events, sessionId, text, options = {}) {
  const outcome = await runSuccessfulTurn(client, events, sessionId, text, options);
  const plan = promptPlanForTurn(events, sessionId, outcome.turnId, `${sessionId}.events`);
  const snapshot = await sessionSnapshot(client, sessionId, `${sessionId}.${outcome.turnId}`);
  return { turnId: outcome.turnId, plan, sessionPlan: snapshot.plan, result: snapshot.result };
}

function stableRepeatScenario() {
  return {
    script: [
      {
        protocol: "chat",
        text: "E03 stable reply one.",
        usage: { inputTokens: 900, outputTokens: 12, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
      {
        protocol: "chat",
        text: "E03 stable reply two.",
        usage: { inputTokens: 930, outputTokens: 11, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
    ],
    async drive({ client, events, provider, timeoutMs }) {
      const sessionId = "e03_stable_repeat";
      await createSession(client, sessionId, CHAT_PROVIDER_ID);
      const first = await successfulTurnWithPlan(client, events, sessionId, "E03 stable input.", { timeoutMs });
      const second = await successfulTurnWithPlan(client, events, sessionId, "E03 stable input.", { timeoutMs });
      return {
        requestCount: provider.received,
        requests: provider.requests,
        turns: [
          { turnId: first.turnId, plan: first.plan, sessionPlan: first.sessionPlan },
          { turnId: second.turnId, plan: second.plan, sessionPlan: second.sessionPlan },
        ],
      };
    },
  };
}

function hostContextChangeScenario() {
  return {
    script: [
      {
        protocol: "chat",
        text: "E03 host context reply one.",
        usage: { inputTokens: 920, outputTokens: 11, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
      {
        protocol: "chat",
        text: "E03 host context reply two.",
        usage: { inputTokens: 925, outputTokens: 10, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
    ],
    async drive({ client, events, provider, timeoutMs }) {
      const sessionId = "e03_host_context_change";
      await createSession(client, sessionId, CHAT_PROVIDER_ID);
      const first = await successfulTurnWithPlan(client, events, sessionId, "E03 host input one.", {
        systemContext: { instructions: "E03_HOST_INSTRUCTIONS_V1" },
        timeoutMs,
      });
      const second = await successfulTurnWithPlan(client, events, sessionId, "E03 host input two.", {
        systemContext: { instructions: "E03_HOST_INSTRUCTIONS_V2" },
        timeoutMs,
      });
      return {
        requestCount: provider.received,
        requests: provider.requests,
        plans: [first.plan, second.plan],
        sessionPlans: [first.sessionPlan, second.sessionPlan],
      };
    },
  };
}

function coreOverrideScenario() {
  return {
    script: [
      {
        protocol: "chat",
        text: "E03 core baseline reply.",
        usage: { inputTokens: 940, outputTokens: 12, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
      {
        protocol: "chat",
        text: "E03 core override reply.",
        usage: { inputTokens: 910, outputTokens: 12, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
    ],
    async drive({ client, events, provider, timeoutMs }) {
      const sessionId = "e03_core_override";
      await createSession(client, sessionId, CHAT_PROVIDER_ID);
      const first = await successfulTurnWithPlan(client, events, sessionId, "E03 core input one.", {
        systemContext: { instructions: "E03_CORE_HOST_CONSTANT" },
        timeoutMs,
      });
      const second = await successfulTurnWithPlan(client, events, sessionId, "E03 core input two.", {
        systemContext: {
          systemPrompt: "E03_CORE_OVERRIDE_PROMPT",
          instructions: "E03_CORE_HOST_CONSTANT",
        },
        timeoutMs,
      });
      return {
        requestCount: provider.received,
        requests: provider.requests,
        plans: [first.plan, second.plan],
        sessionPlans: [first.sessionPlan, second.sessionPlan],
      };
    },
  };
}

function workspaceSkillsChangeScenario() {
  return {
    script: [
      {
        protocol: "chat",
        text: "E03 workspace baseline reply.",
        usage: { inputTokens: 900, outputTokens: 10, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
      {
        protocol: "chat",
        text: "E03 workspace changed reply.",
        usage: { inputTokens: 910, outputTokens: 10, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
      {
        protocol: "chat",
        text: "E03 skills changed reply.",
        usage: { inputTokens: 920, outputTokens: 10, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
    ],
    async drive({ client, events, provider, workspaceRoot, timeoutMs }) {
      const sessionId = "e03_workspace_skills";
      const instructionsPath = path.join(workspaceRoot, "AGENTS.md");
      writeFileSync(instructionsPath, "E03_WORKSPACE_RULE_V1\n", { encoding: "utf8" });
      await createSession(client, sessionId, CHAT_PROVIDER_ID);
      const first = await successfulTurnWithPlan(client, events, sessionId, "E03 workspace input one.", { timeoutMs });
      writeFileSync(instructionsPath, "E03_WORKSPACE_RULE_V2\n", { encoding: "utf8" });
      const second = await successfulTurnWithPlan(client, events, sessionId, "E03 workspace input two.", { timeoutMs });
      const skillDirectory = path.join(workspaceRoot, ".moder", "skills", "e03-audit");
      mkdirSync(skillDirectory, { recursive: true });
      writeFileSync(
        path.join(skillDirectory, "SKILL.md"),
        "---\nname: e03-audit\ndescription: E03_AUDIT_SKILL_MARKER\n---\n\nE03_AUDIT_SKILL_BODY\n",
        { encoding: "utf8" },
      );
      const third = await successfulTurnWithPlan(client, events, sessionId, "E03 skills input three.", { timeoutMs });
      return {
        requestCount: provider.received,
        requests: provider.requests,
        plans: [first.plan, second.plan, third.plan],
        sessionPlans: [first.sessionPlan, second.sessionPlan, third.sessionPlan],
      };
    },
  };
}

function hostToolOrderScenario() {
  return {
    script: [
      {
        protocol: "chat",
        text: "E03 host tool order reply one.",
        usage: { inputTokens: 950, outputTokens: 11, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
      {
        protocol: "chat",
        text: "E03 host tool order reply two.",
        usage: { inputTokens: 955, outputTokens: 11, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
    ],
    async drive({ client, events, provider, timeoutMs }) {
      const sessionId = "e03_host_tool_order";
      const alpha = {
        name: "bridge__e03__audit_alpha",
        description: "E03 host alpha tool.",
        inputSchema: {
          type: "object",
          properties: { value: { type: "string" } },
        },
        source: "bridge",
        timeoutMs: 30000,
      };
      const zeta = {
        name: "bridge__e03__audit_zeta",
        description: "E03 host zeta tool.",
        inputSchema: {
          type: "object",
          properties: { value: { type: "string" } },
        },
        source: "bridge",
        timeoutMs: 30000,
      };
      let hostTools = [zeta, alpha];
      let hostToolListCalls = 0;
      client.onReverseRequest("host/tool/list", () => {
        hostToolListCalls += 1;
        return { tools: hostTools.map((tool) => ({ ...tool })) };
      });
      await createSession(client, sessionId, CHAT_PROVIDER_ID);
      const first = await successfulTurnWithPlan(client, events, sessionId, "E03 host tool input one.", { timeoutMs });
      hostTools = [alpha, zeta];
      const second = await successfulTurnWithPlan(client, events, sessionId, "E03 host tool input two.", { timeoutMs });
      return {
        requestCount: provider.received,
        requests: provider.requests,
        hostToolListCalls,
        hostToolNames: [alpha.name, zeta.name],
        plans: [first.plan, second.plan],
        sessionPlans: [first.sessionPlan, second.sessionPlan],
      };
    },
  };
}

function cacheProtocolsScenario() {
  return {
    script: [
      {
        protocol: "chat",
        text: "E03 chat auto reply.",
        usage: { inputTokens: 800, outputTokens: 10, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
      {
        protocol: "chat",
        text: "E03 chat disabled reply.",
        usage: { inputTokens: 810, outputTokens: 10, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
      {
        protocol: "chat",
        text: "E03 chat omitted reply.",
        usage: { inputTokens: 820, outputTokens: 10, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
      {
        protocol: "responses",
        text: "E03 responses auto reply.",
        usage: { inputTokens: 830, outputTokens: 10, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
      {
        protocol: "responses",
        text: "E03 responses disabled reply.",
        usage: { inputTokens: 840, outputTokens: 10, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
      {
        protocol: "responses",
        text: "E03 responses omitted reply.",
        usage: { inputTokens: 850, outputTokens: 10, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
      {
        protocol: "anthropic",
        text: "E03 anthropic omitted reply.",
        usage: { inputTokens: 860, outputTokens: 10, cacheReadTokens: 0, cacheWriteTokens: 0 },
      },
    ],
    async drive({ client, events, provider, timeoutMs }) {
      const runCase = async (sessionId, providerId, text, requestOptions) => {
        await createSession(client, sessionId, providerId);
        return successfulTurnWithPlan(client, events, sessionId, text, { requestOptions, timeoutMs });
      };
      const chatAuto = await runCase("e03_chat_auto", CHAT_PROVIDER_ID, "E03 chat auto input.", { promptCache: "auto" });
      const chatDisabled = await runCase("e03_chat_disabled", CHAT_PROVIDER_ID, "E03 chat disabled input.", { promptCache: "disabled" });
      const chatOmitted = await runCase("e03_chat_omitted", CHAT_PROVIDER_ID, "E03 chat omitted input.");
      const responsesAuto = await runCase("e03_responses_auto", RESPONSES_PROVIDER_ID, "E03 responses auto input.", { promptCache: "auto" });
      const responsesDisabled = await runCase("e03_responses_disabled", RESPONSES_PROVIDER_ID, "E03 responses disabled input.", { promptCache: "disabled" });
      const responsesOmitted = await runCase("e03_responses_omitted", RESPONSES_PROVIDER_ID, "E03 responses omitted input.");
      const anthropicSessionId = "e03_anthropic_cache";
      await createSession(client, anthropicSessionId, ANTHROPIC_PROVIDER_ID);
      const anthropicBaseline = await successfulTurnWithPlan(
        client,
        events,
        anthropicSessionId,
        "E03 anthropic omitted input.",
        { timeoutMs },
      );
      const rejectAnthropic = async (sessionId, requested, label) => {
        const before = provider.received;
        const outcome = await runTurn(
          client,
          events,
          sessionId,
          `${label} input.`,
          { requestOptions: { promptCache: requested }, timeoutMs },
        );
        const terminalParams = paramsOf(outcome.terminal);
        const error = asObject(terminalParams.error);
        ensure(terminalParams.stopReason === "error", "anthropic_rejection_not_error", requested);
        ensure(
          error?.providerCode === "unsupported_promptCache",
          "anthropic_rejection_code_mismatch",
          `${requested}:${String(error?.providerCode)}`,
        );
        const requestsAdded = provider.received - before;
        ensure(requestsAdded === 0, "anthropic_rejection_reached_wire", requested);
        const snapshot = await sessionSnapshot(
          client,
          sessionId,
          label,
        );
        return {
          stopReason: terminalParams.stopReason,
          providerCode: error.providerCode,
          requestsAdded,
          sessionPlan: snapshot.plan,
          turnId: outcome.turnId,
        };
      };
      const anthropicAutoRejected = await rejectAnthropic(
        anthropicSessionId,
        "auto",
        "e03_anthropic_auto",
      );
      const anthropicDisabledRejected = await rejectAnthropic(
        anthropicSessionId,
        "disabled",
        "e03_anthropic_disabled",
      );
      const anthropicTextSessionId = "e03_anthropic_text_cache";
      await createSession(client, anthropicTextSessionId, ANTHROPIC_TEXT_PROVIDER_ID);
      const anthropicTextAutoRejected = await rejectAnthropic(
        anthropicTextSessionId,
        "auto",
        "e03_anthropic_text_auto",
      );
      const anthropicTextDisabledRejected = await rejectAnthropic(
        anthropicTextSessionId,
        "disabled",
        "e03_anthropic_text_disabled",
      );
      return {
        requestCount: provider.received,
        requests: provider.requests,
        chatAuto: { plan: chatAuto.plan, sessionPlan: chatAuto.sessionPlan },
        chatDisabled: { plan: chatDisabled.plan, sessionPlan: chatDisabled.sessionPlan },
        chatOmitted: { plan: chatOmitted.plan, sessionPlan: chatOmitted.sessionPlan },
        responsesAuto: { plan: responsesAuto.plan, sessionPlan: responsesAuto.sessionPlan },
        responsesDisabled: { plan: responsesDisabled.plan, sessionPlan: responsesDisabled.sessionPlan },
        responsesOmitted: { plan: responsesOmitted.plan, sessionPlan: responsesOmitted.sessionPlan },
        anthropicBaseline: {
          plan: anthropicBaseline.plan,
          sessionPlan: anthropicBaseline.sessionPlan,
        },
        anthropicAutoRejected,
        anthropicDisabledRejected,
        anthropicTextAutoRejected,
        anthropicTextDisabledRejected,
      };
    },
  };
}

function cacheUsageScenario() {
  return {
    script: [
      {
        protocol: "chat",
        text: "E03 cache usage reply.",
        usage: {
          inputTokens: 1000,
          outputTokens: 20,
          cacheReadTokens: 250,
          cacheWriteTokens: 40,
        },
      },
    ],
    async drive({ client, events, provider, timeoutMs }) {
      const sessionId = "e03_cache_usage";
      await createSession(client, sessionId, CHAT_PROVIDER_ID);
      const outcome = await runSuccessfulTurn(client, events, sessionId, "E03 cache usage input.", {
        requestOptions: { promptCache: "auto" },
        timeoutMs,
      });
      const usageEvent = usageEventFor(events, sessionId, outcome.turnId);
      ensure(usageEvent !== undefined, "usage_event_missing");
      const usageParams = paramsOf(usageEvent);
      const plan = assertPromptPlanContract(usageParams.promptPlan, "e03_cache_usage.events");
      const context = asObject(usageParams.context);
      const usage = asObject(usageParams.usage);
      ensure(context !== null && usage !== null, "usage_report_incomplete");
      const snapshot = await sessionSnapshot(client, sessionId, "e03_cache_usage");
      return {
        requestCount: provider.received,
        requests: provider.requests,
        plan,
        sessionPlan: snapshot.plan,
        usage,
        sessionUsage: asObject(snapshot.result.usage),
        context,
        sessionContext: asObject(snapshot.result.context),
      };
    },
  };
}

const SCENARIOS = Object.freeze({
  "stable-repeat": stableRepeatScenario,
  "host-context-change": hostContextChangeScenario,
  "core-override": coreOverrideScenario,
  "workspace-skills-change": workspaceSkillsChangeScenario,
  "host-tool-order": hostToolOrderScenario,
  "cache-protocols": cacheProtocolsScenario,
  "cache-usage": cacheUsageScenario,
});

async function shutdownCore(client, exitState, exitPromise) {
  if (!client) {
    return false;
  }
  if (exitState.value === null && client.transport.isOpen) {
    try {
      await client.request("server/shutdown", {}, { timeoutMs: 3_000 });
    } catch {
    }
  }
  let observed = await withTimeout(exitPromise, 5_000);
  if (observed === undefined) {
    try {
      client.transport.close();
    } catch {
    }
    observed = await withTimeout(exitPromise, 2_000);
  }
  try {
    client.close();
  } catch {
  }
  return observed !== undefined &&
    observed !== null &&
    observed.code === 0 &&
    observed.signal === null &&
    exitState.value !== null;
}

export async function runPromptScenario({
  scenario,
  binaryPath,
  timeoutMs = 20_000,
} = {}) {
  ensure(PROMPT_SCENARIO_IDS.includes(scenario) && SCENARIOS[scenario], "invalid_scenario");
  ensure(
    typeof binaryPath === "string" && binaryPath.length > 0 &&
      existsSync(binaryPath) && statSync(binaryPath).isFile(),
    "binary_missing",
    "native Core binary must be built before running E03 scenarios",
  );
  const definition = SCENARIOS[scenario]();
  let tempRoot = null;
  let provider = null;
  let client = null;
  let unsubscribe = () => {};
  let failure = null;
  let result = null;
  let gracefulExit = false;
  const exitState = { value: null };
  let exitPromise = Promise.resolve(null);
  let resolveExit = () => {};
  try {
    tempRoot = mkdtempSync(path.join(os.tmpdir(), "moder-e03-"));
    const workspaceRoot = path.join(tempRoot, "workspace");
    const sessionRoot = path.join(tempRoot, "sessions");
    mkdirSync(workspaceRoot, { recursive: true });
    mkdirSync(sessionRoot, { recursive: true });
    mkdirSync(path.join(tempRoot, "xdg-config"), { recursive: true });
    mkdirSync(path.join(tempRoot, "xdg-data"), { recursive: true });
    mkdirSync(path.join(tempRoot, "xdg-cache"), { recursive: true });
    provider = await startPromptProvider(definition.script);
    client = new ModerClient({
      command: binaryPath,
      args: ["serve", "--stdio"],
      cwd: workspaceRoot,
      env: isolatedEnvironment(tempRoot, sessionRoot, workspaceRoot),
      requestTimeoutMs: timeoutMs,
    });
    exitPromise = new Promise((resolve) => {
      resolveExit = resolve;
    });
    const settleExit = (value) => {
      if (exitState.value === null) {
        exitState.value = value;
        resolveExit(value);
      }
    };
    client.transport.once("exit", (code, signal) => settleExit({ code, signal }));
    client.transport.once("error", () => settleExit({ code: null, signal: null, error: true }));
    const events = [];
    unsubscribe = client.onEvent((frame) => {
      events.push(frame);
    });
    client.start();
    const initialized = await client.initialize({
      protocolVersion: "mbp/1",
      clientInfo: { name: "moder-e03-prompt-plan-cache-prefix", version: "1" },
      workspace: { id: WORKSPACE_ID, root: workspaceRoot.replaceAll("\\", "/") },
      capabilities: { pluginTools: true },
    }, { sendOptional: true });
    ensure(initialized?.serverInfo?.name === "moder-core", "invalid_server_info");
    const configured = await client.request("config/providers/set", {
      providers: [
        {
          id: CHAT_PROVIDER_ID,
          kind: "openai-compatible",
          baseUrl: provider.baseUrl,
          apiKey: "sk-e03-synthetic-loopback",
          models: [MODELS[CHAT_PROVIDER_ID]],
        },
        {
          id: RESPONSES_PROVIDER_ID,
          kind: "openai-responses",
          baseUrl: provider.baseUrl,
          apiKey: "sk-e03-synthetic-loopback",
          models: [MODELS[RESPONSES_PROVIDER_ID]],
        },
        {
          id: ANTHROPIC_PROVIDER_ID,
          kind: "anthropic",
          baseUrl: provider.baseUrl,
          apiKey: "sk-e03-synthetic-loopback",
          models: [MODELS[ANTHROPIC_PROVIDER_ID]],
        },
        {
          id: ANTHROPIC_TEXT_PROVIDER_ID,
          kind: "anthropic",
          baseUrl: provider.baseUrl,
          apiKey: "sk-e03-synthetic-loopback",
          models: [MODELS[ANTHROPIC_TEXT_PROVIDER_ID]],
        },
      ],
    });
    ensure(
      configured?.applied === true &&
        [CHAT_PROVIDER_ID, RESPONSES_PROVIDER_ID, ANTHROPIC_PROVIDER_ID, ANTHROPIC_TEXT_PROVIDER_ID].every((providerId) =>
          configured.providers?.includes(providerId)),
      "provider_configuration_failed",
    );
    const details = await definition.drive({
      client,
      events,
      provider,
      workspaceRoot,
      timeoutMs,
    });
    ensure(provider.violations.length === 0, "provider_protocol_violation", provider.violations.join(","));
    result = {
      ok: true,
      scenario,
      serverInfo: {
        name: initialized.serverInfo.name,
        version: initialized.serverInfo.version,
        platform: initialized.serverInfo.platform,
        arch: initialized.serverInfo.arch,
      },
      details,
    };
  } catch (error) {
    failure = error instanceof PromptScenarioError
      ? error
      : new PromptScenarioError(
        "scenario_execution_failed",
        `${error?.name ?? "Error"}: ${error?.message ?? "unknown"}`,
      );
  } finally {
    try {
      unsubscribe();
    } catch {
    }
    gracefulExit = await shutdownCore(client, exitState, exitPromise);
    if (provider) {
      try {
        await provider.close();
      } catch {
        failure ??= new PromptScenarioError("provider_cleanup_failed");
      }
    }
    if (tempRoot !== null) {
      try {
        rmSync(tempRoot, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
      } catch {
        failure ??= new PromptScenarioError("cleanup_failed");
      }
    }
  }
  if (failure !== null) {
    throw failure;
  }
  ensure(gracefulExit, "shutdown_failed");
  return result;
}
