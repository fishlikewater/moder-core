import { existsSync, mkdirSync, mkdtempSync, rmSync, statSync, writeFileSync } from "node:fs";
import { createServer } from "node:http";
import os from "node:os";
import path from "node:path";
import { isDeepStrictEqual } from "node:util";
import { deflateSync } from "node:zlib";

import { ModerClient } from "../../sdk/typescript/dist/src/client.js";

export const CONTEXT_SCENARIO_IDS = Object.freeze([
  "text-profiles",
  "image-detail",
  "model-switch-unknown",
  "cache-hit",
  "tool-turn-incremental",
  "manual-compaction",
  "config-reconfigure",
  "post-compaction-switch",
  "identity-collision",
]);

const PROVIDER_ID = "e02-loopback";
const WORKSPACE_ID = "ws_e02";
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

const MODELS = Object.freeze([
  {
    id: "ctx-generic",
    contextWindow: 8192,
    maxOutput: 512,
    capabilities: ["text", "tools", "vision"],
    tokenCounter: "generic-v1",
  },
  {
    id: "ctx-fallback",
    contextWindow: 8192,
    maxOutput: 512,
    capabilities: ["text", "tools", "vision"],
  },
  {
    id: "ctx-compact",
    contextWindow: 8192,
    maxOutput: 512,
    capabilities: ["text", "tools", "vision"],
    tokenCounter: "compact-v1",
  },
  {
    id: "ctx-dense",
    contextWindow: 8192,
    maxOutput: 512,
    capabilities: ["text", "tools", "vision"],
    tokenCounter: "dense-v1",
  },
  {
    id: "ctx-unknown",
    maxOutput: 512,
    capabilities: ["text", "tools", "vision"],
  },
  {
    id: "ctx-model-c",
    contextWindow: 16384,
    maxOutput: 1024,
    capabilities: ["text", "tools", "vision"],
    tokenCounter: "dense-v1",
  },
  {
    id: "ctx-generic-small",
    contextWindow: 4096,
    maxOutput: 256,
    capabilities: ["text", "tools", "vision"],
    tokenCounter: "generic-v1",
  },
]);

const TEXT_SAMPLE =
  "中文评估样本：你好，世界。\nfn evaluate_context() { return 42; }\n{\"kinds\":[\"zh\",\"code\",\"json\"],\"ok\":true}";
const TEXT_REPLY = "E02 文本档位回复完成。";
const CACHE_INPUT = "E02 缓存命中对照输入。";
const CACHE_REPLY = "E02 缓存命中对照回复。";
const TOOL_FIXTURE = "context-tool-fixture.txt";
const TOOL_REPLY = "E02 工具回合完成。";
const COMPACT_INPUT = "E02 压缩前历史记录：需要保留预算与工具结论。".repeat(80);
const COMPACT_REPLY = "E02 压缩前助手回复：确认基线、偏差与后续步骤。".repeat(60);
const COMPACT_SUMMARY = "E02 压缩摘要：保留关键结论。";
const COMPACT_NEXT_INPUT = "压缩后的后续请求";
const COMPACT_NEXT_REPLY = "E02 压缩后的后续回复。";
const COMPACT_OLD_INPUT_MARKER = "E02 压缩前历史记录";
const IMAGE_REPLY = "E02 图片评估回复完成。";

class ContextScenarioError extends Error {
  constructor(code, detail = "") {
    super(detail.length > 0 ? `${code}: ${detail}` : code);
    this.name = "ContextScenarioError";
    this.code = code;
  }
}

function ensure(condition, code, detail = "") {
  if (!condition) {
    throw new ContextScenarioError(code, detail);
  }
}

function asObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value) ? value : null;
}

function isCount(value) {
  return Number.isSafeInteger(value) && value >= 0;
}

function isInteger(value) {
  return Number.isSafeInteger(value);
}

export function assertContextContract(context, label = "context") {
  const value = asObject(context);
  ensure(value !== null, "invalid_context_contract", `${label} must be an object`);
  const countFields = [
    "windowTokens",
    "effectiveWindowTokens",
    "usedTokens",
    "remainingTokens",
    "systemTokens",
    "toolTokens",
    "historyTokens",
    "imageTokens",
    "imageCount",
    "imageBytes",
    "cacheReadTokens",
    "cacheWriteTokens",
    "compressionBeforeTokens",
    "compressionAfterTokens",
    "compressionSavingsTokens",
    "reservedOutputTokens",
    "estimatedPromptTokens",
    "measuredPromptTokens",
    "incrementalTokens",
    "nextRequestBudgetTokens",
  ];
  for (const field of countFields) {
    ensure(isCount(value[field]), "invalid_context_contract", `${label}.${field}`);
  }
  ensure(
    isInteger(value.calibrationDeltaTokens),
    "invalid_context_contract",
    `${label}.calibrationDeltaTokens`,
  );
  ensure(
    typeof value.estimated === "boolean" &&
      typeof value.imageTokensEstimated === "boolean" &&
      typeof value.accountingComplete === "boolean",
    "invalid_context_contract",
    `${label} boolean fields`,
  );
  ensure(
    ["unknown", "core-estimate", "provider-usage"].includes(value.source),
    "invalid_context_contract",
    `${label}.source`,
  );
  ensure(
    ["configured", "unknown"].includes(value.windowSource),
    "invalid_context_contract",
    `${label}.windowSource`,
  );
  ensure(
    ["provider-usage", "none", "stale"].includes(value.measurementSource),
    "invalid_context_contract",
    `${label}.measurementSource`,
  );
  ensure(
    ["generic-v1", "compact-v1", "dense-v1"].includes(value.counterProfile),
    "invalid_context_contract",
    `${label}.counterProfile`,
  );
  ensure(
    ["model-profile", "generic-fallback"].includes(value.counterSource),
    "invalid_context_contract",
    `${label}.counterSource`,
  );
  ensure(
    ["resolution-detail", "bytes-fallback", "mixed", "none"].includes(value.imageAccountingSource),
    "invalid_context_contract",
    `${label}.imageAccountingSource`,
  );
  ensure(
    typeof value.measurementModel === "string",
    "invalid_context_contract",
    `${label}.measurementModel`,
  );
  ensure(
    typeof value.snapshotModel === "string" && value.snapshotModel.length > 0,
    "invalid_context_contract",
    `${label}.snapshotModel`,
  );
  ensure(
    typeof value.measurementProviderId === "string" &&
      typeof value.measurementModelId === "string" &&
      typeof value.snapshotProviderId === "string" &&
      typeof value.snapshotModelId === "string" &&
      value.snapshotProviderId.length > 0 &&
      value.snapshotModelId.length > 0 &&
      value.snapshotModel === `${value.snapshotProviderId}/${value.snapshotModelId}`,
    "invalid_context_contract",
    `${label} structured snapshot owner`,
  );
  ensure(
    value.measurementModel === ""
      ? value.measurementProviderId === "" && value.measurementModelId === ""
      : value.measurementModelId.length > 0 &&
        value.measurementModel === `${value.measurementProviderId}/${value.measurementModelId}`,
    "invalid_context_contract",
    `${label} structured measurement owner`,
  );
  ensure(
    value.estimatedPromptTokens ===
      value.systemTokens + value.toolTokens + value.historyTokens + value.imageTokens,
    "invalid_context_contract",
    `${label}.estimatedPromptTokens`,
  );
  ensure(
    value.windowSource === (value.windowTokens > 0 ? "configured" : "unknown"),
    "invalid_context_contract",
    `${label}.windowSource relation`,
  );
  const expectedEffective = value.windowTokens > 0
    ? Math.max(0, value.windowTokens - value.reservedOutputTokens)
    : 0;
  ensure(
    value.effectiveWindowTokens === expectedEffective,
    "invalid_context_contract",
    `${label}.effectiveWindowTokens`,
  );
  ensure(
    value.nextRequestBudgetTokens === value.remainingTokens,
    "invalid_context_contract",
    `${label}.nextRequestBudgetTokens`,
  );
  ensure(
    value.imageTokensEstimated === (value.imageCount > 0),
    "invalid_context_contract",
    `${label}.imageTokensEstimated`,
  );
  ensure(
    value.compressionSavingsTokens === Math.max(0, value.compressionBeforeTokens - value.compressionAfterTokens),
    "invalid_context_contract",
    `${label}.compressionSavingsTokens`,
  );
  if (value.windowTokens === 0) {
    ensure(
      value.remainingTokens === 0 && value.source === "unknown",
      "invalid_context_contract",
      `${label} unknown window`,
    );
  }
  if (!value.accountingComplete) {
    ensure(
      value.usedTokens === 0 &&
        value.remainingTokens === 0 &&
        value.nextRequestBudgetTokens === 0 &&
        value.incrementalTokens === 0 &&
        value.source === "unknown" &&
        (value.measurementSource === "none" || value.measurementSource === "stale") &&
        value.estimated === true,
      "invalid_context_contract",
      `${label} incomplete accounting`,
    );
    return value;
  }
  if (value.windowTokens > 0) {
    ensure(
      value.remainingTokens === Math.max(0, value.effectiveWindowTokens - value.usedTokens),
      "invalid_context_contract",
      `${label}.remainingTokens`,
    );
  }
  if (value.measurementSource === "provider-usage") {
    const localAtAnchor = value.estimatedPromptTokens - value.incrementalTokens;
    ensure(
      value.measurementModel.length > 0 &&
        value.measurementProviderId.length > 0 &&
        value.measurementModelId.length > 0 &&
        value.snapshotModel === value.measurementModel &&
        value.snapshotProviderId === value.measurementProviderId &&
        value.snapshotModelId === value.measurementModelId &&
        value.measuredPromptTokens > 0 &&
        value.usedTokens === value.measuredPromptTokens + value.incrementalTokens &&
        value.estimated === (value.incrementalTokens > 0) &&
        value.calibrationDeltaTokens === value.measuredPromptTokens - localAtAnchor &&
        value.source === (value.windowTokens > 0 ? "provider-usage" : "unknown"),
      "invalid_context_contract",
      `${label} provider anchor`,
    );
  } else if (value.measurementSource === "none") {
    ensure(
      value.measurementModel === "" &&
        value.measuredPromptTokens === 0 &&
        value.incrementalTokens === 0 &&
        value.calibrationDeltaTokens === 0 &&
        value.usedTokens === value.estimatedPromptTokens &&
        value.estimated === true &&
        value.source === (value.windowTokens > 0 ? "core-estimate" : "unknown"),
      "invalid_context_contract",
      `${label} pure estimate`,
    );
  } else {
    throw new ContextScenarioError("invalid_context_contract", `${label} stale must be incomplete`);
  }
  return value;
}

function buildUsage(usage) {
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

function writeJson(res, status, payload) {
  res.writeHead(status, { "content-type": "application/json; charset=utf-8" });
  res.end(`${JSON.stringify(payload)}\n`, "utf8");
}

function writeSse(res, frame) {
  const data = frame === "[DONE]" ? frame : JSON.stringify(frame);
  res.write(`data: ${data}\n\n`, "utf8");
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

function observeRequest(body, probes, sequence, bodyBytes) {
  const messages = Array.isArray(body.messages) ? body.messages : [];
  const textParts = [];
  const systemParts = [];
  const imageBlocks = [];
  let assistantToolCallCount = 0;
  let toolResultCount = 0;
  const roles = [];
  for (const message of messages) {
    const object = asObject(message) ?? {};
    const role = typeof object.role === "string" ? object.role : "";
    roles.push(role);
    collectText(object.content, textParts);
    if (role === "system") {
      collectText(object.content, systemParts);
    }
    if (role === "tool") {
      toolResultCount += 1;
    }
    if (Array.isArray(object.tool_calls) && object.tool_calls.length > 0) {
      assistantToolCallCount += object.tool_calls.length;
    }
    if (Array.isArray(object.content)) {
      for (const block of object.content) {
        const item = asObject(block);
        if (!item) {
          continue;
        }
        if (item.type === "image_url") {
          const imageUrl = asObject(item.image_url) ?? {};
          imageBlocks.push({
            type: "image_url",
            detail: typeof imageUrl.detail === "string" ? imageUrl.detail : null,
            hasDataUrl: typeof imageUrl.url === "string" && imageUrl.url.startsWith("data:image/"),
          });
        } else if (item.type === "input_image") {
          imageBlocks.push({
            type: "input_image",
            detail: typeof item.detail === "string" ? item.detail : null,
            hasDataUrl: typeof item.image_url === "string" && item.image_url.startsWith("data:image/"),
          });
        }
      }
    }
  }
  const combined = textParts.join("\n");
  const probeMatches = {};
  for (const [name, needle] of Object.entries(probes)) {
    probeMatches[name] = typeof needle === "string" && needle.length > 0 && combined.includes(needle);
  }
  const tools = Array.isArray(body.tools) ? body.tools : [];
  const toolNames = tools
    .map((tool) => {
      const object = asObject(tool) ?? {};
      const fn = asObject(object.function) ?? {};
      return typeof fn.name === "string" ? fn.name : typeof object.name === "string" ? object.name : "";
    })
    .filter((name) => name.length > 0);
  const systemText = systemParts.length > 0
    ? systemParts.join("\n")
    : typeof body.instructions === "string"
      ? body.instructions
      : typeof body.system === "string"
        ? body.system
        : "";
  return {
    sequence,
    model: typeof body.model === "string" ? body.model : "",
    stream: body.stream === true,
    messageCount: messages.length,
    roles,
    toolNames,
    systemText,
    promptCacheKey: typeof body.prompt_cache_key === "string" ? body.prompt_cache_key : null,
    imageBlocks,
    assistantToolCallCount,
    toolResultCount,
    probeMatches,
    bodyBytes,
  };
}

function streamSpec(res, spec, settle, modelBase) {
  res.writeHead(200, {
    "content-type": "text/event-stream; charset=utf-8",
    "cache-control": "no-cache",
  });
  const toolCalls = Array.isArray(spec.toolCalls) ? spec.toolCalls : [];
  if (toolCalls.length > 0) {
    writeSse(res, {
      ...modelBase,
      choices: [{
        index: 0,
        delta: {
          tool_calls: toolCalls.map((call, index) => ({
            index,
            id: call.id,
            type: "function",
            function: { name: call.name, arguments: JSON.stringify(call.arguments) },
          })),
        },
        finish_reason: null,
      }],
    });
  } else if (typeof spec.text === "string" && spec.text.length > 0) {
    writeSse(res, {
      ...modelBase,
      choices: [{ index: 0, delta: { content: spec.text }, finish_reason: null }],
    });
  }
  writeSse(res, {
    ...modelBase,
    choices: [{
      index: 0,
      delta: {},
      finish_reason: spec.finishReason ?? (toolCalls.length > 0 ? "tool_calls" : "stop"),
    }],
  });
  const usage = buildUsage(spec.usage);
  if (usage) {
    writeSse(res, { ...modelBase, choices: [], usage });
  }
  writeSse(res, "[DONE]");
  res.end(() => settle("success"));
}

export async function startContextProvider(script, { probes = {} } = {}) {
  ensure(Array.isArray(script) && script.length > 0, "invalid_provider_script");
  const pending = new Set();
  const requests = [];
  const violations = [];
  let received = 0;
  let closing = false;
  const modelBase = {
    id: "chatcmpl-e02",
    object: "chat.completion.chunk",
    created: 0,
    model: "e02-scripted-model",
  };

  const server = createServer((req, res) => {
    const pathname = new URL(req.url ?? "/", "http://127.0.0.1").pathname;
    if (req.method !== "POST" || pathname !== "/v1/chat/completions") {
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
      requests.push(observeRequest(parsedBody, probes, sequence, bytes));
      const spec = script[sequence];
      if (!spec) {
        violations.push("unexpected_provider_request");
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
      streamSpec(res, spec, settle, modelBase);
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
    throw new ContextScenarioError("provider_bind_failed");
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

function crc32(buffer) {
  let crc = 0xffffffff;
  for (const byte of buffer) {
    crc ^= byte;
    for (let bit = 0; bit < 8; bit += 1) {
      crc = (crc >>> 1) ^ (crc & 1 ? 0xedb88320 : 0);
    }
  }
  return (crc ^ 0xffffffff) >>> 0;
}

function pngChunk(type, data) {
  const typeBytes = Buffer.from(type, "ascii");
  const length = Buffer.alloc(4);
  length.writeUInt32BE(data.length, 0);
  const checksum = Buffer.alloc(4);
  checksum.writeUInt32BE(crc32(Buffer.concat([typeBytes, data])), 0);
  return Buffer.concat([length, typeBytes, data, checksum]);
}

function makePng(width, height) {
  const signature = Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]);
  const ihdr = Buffer.alloc(13);
  ihdr.writeUInt32BE(width, 0);
  ihdr.writeUInt32BE(height, 4);
  ihdr[8] = 8;
  ihdr[9] = 0;
  const rowLength = width + 1;
  const raw = Buffer.alloc(rowLength * height);
  const idat = deflateSync(raw, { level: 9 });
  return Buffer.concat([
    signature,
    pngChunk("IHDR", ihdr),
    pngChunk("IDAT", idat),
    pngChunk("IEND", Buffer.alloc(0)),
  ]);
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

function sleep(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

async function waitFor(predicate, code, timeoutMs = 20_000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) {
      return;
    }
    await sleep(10);
  }
  throw new ContextScenarioError(code);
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

function usageContextFor(events, sessionId, turnId) {
  const event = findEvents(events, "usage/updated", (params) => (
    params.sessionId === sessionId &&
    params.turnId === turnId &&
    asObject(params.context) !== null
  )).at(-1);
  return event ? asObject(paramsOf(event).context) : null;
}

function startedEventFor(events, sessionId, turnId) {
  return findEvents(events, "turn/started", (params) => (
    params.sessionId === sessionId && params.turnId === turnId
  )).at(-1);
}

function completedTextFor(events, sessionId, turnId) {
  const event = findEvents(events, "message/completed", (params) => (
    params.sessionId === sessionId && params.turnId === turnId
  )).at(-1);
  const message = asObject(paramsOf(event).message);
  const parts = Array.isArray(message?.parts) ? message.parts : [];
  return parts
    .map((part) => asObject(part))
    .filter((part) => part?.type === "text" && typeof part.text === "string")
    .map((part) => part.text)
    .join("");
}

async function createSession(client, sessionId, modelId, title = sessionId) {
  const created = await client.request("session/create", {
    workspaceId: WORKSPACE_ID,
    sessionId,
    title,
    titleGenerationEnabled: false,
    model: { providerId: PROVIDER_ID, modelId },
    mode: "yolo",
    kind: "root",
  });
  ensure(created?.session?.sessionId === sessionId, "session_create_failed");
  ensure(
    created.session.model?.providerId === PROVIDER_ID &&
      created.session.model?.modelId === modelId,
    "session_model_mismatch",
  );
}

async function runTurn(client, events, sessionId, input, timeoutMs) {
  const accepted = await client.request("turn/start", { sessionId, input });
  ensure(accepted?.accepted === true && typeof accepted.turnId === "string", "turn_not_accepted");
  await waitFor(
    () => terminalFor(events, sessionId, accepted.turnId),
    "terminal_timeout",
    timeoutMs,
  );
  ensure(
    paramsOf(terminalFor(events, sessionId, accepted.turnId)).stopReason === "end_turn",
    "turn_failed",
  );
  return accepted.turnId;
}

async function getContext(client, sessionId) {
  const result = await client.request("session/get", { sessionId });
  return assertContextContract(asObject(result?.context), "session/get.context");
}

async function expectRpcError(client, method, params, expectedCode) {
  try {
    await client.request(method, params);
  } catch (error) {
    ensure(
      error?.rpcCode === expectedCode,
      "unexpected_rpc_result",
      `${method} code=${String(error?.rpcCode)}`,
    );
    return error;
  }
  throw new ContextScenarioError("expected_rpc_error", method);
}

function assertUsageContext(context, expected, label) {
  const value = assertContextContract(context, label);
  for (const [key, expectedValue] of Object.entries(expected)) {
    ensure(
      value[key] === expectedValue,
      "context_expectation_mismatch",
      `${label}.${key} expected=${String(expectedValue)} actual=${String(value[key])}`,
    );
  }
  return value;
}

function deepEqualContext(actual, expected, code, detail = "") {
  const left = assertContextContract(actual, "actual context");
  const right = assertContextContract(expected, "expected context");
  ensure(
    isDeepStrictEqual(left, right),
    code,
    detail,
  );
  return left;
}

function textScenario() {
  const script = [
    "ctx-compact",
    "ctx-generic",
    "ctx-dense",
    "ctx-fallback",
  ].map(() => ({
    text: TEXT_REPLY,
    finishReason: "stop",
    usage: { inputTokens: 1300, outputTokens: 20, cacheReadTokens: 0, cacheWriteTokens: 0 },
  }));
  return {
    script,
    probes: { textSample: TEXT_SAMPLE },
    async drive({ client, events, provider, timeoutMs }) {
      const models = [
        "ctx-compact",
        "ctx-generic",
        "ctx-dense",
        "ctx-fallback",
      ];
      const observed = {};
      for (const [index, modelId] of models.entries()) {
        const sessionId = `sess_e02_text_${index}`;
        await createSession(client, sessionId, modelId);
        const turnId = await runTurn(
          client,
          events,
          sessionId,
          { text: TEXT_SAMPLE },
          timeoutMs,
        );
        ensure(completedTextFor(events, sessionId, turnId) === TEXT_REPLY, "text_reply_mismatch");
        const context = assertUsageContext(
          usageContextFor(events, sessionId, turnId),
          {
            measurementSource: "provider-usage",
            measurementModel: `${PROVIDER_ID}/${modelId}`,
            measuredPromptTokens: 1300,
            windowTokens: 8192,
            effectiveWindowTokens: 7680,
            windowSource: "configured",
            source: "provider-usage",
            accountingComplete: true,
            estimated: true,
          },
          `${modelId}.usage/updated.context`,
        );
        ensure(context.incrementalTokens > 0, "expected_final_reply_increment");
        const sessionContext = await getContext(client, sessionId);
        deepEqualContext(sessionContext, context, "session_usage_context_mismatch", modelId);
        observed[modelId] = {
          estimated: context.estimatedPromptTokens,
          calibration: context.calibrationDeltaTokens,
          counterProfile: context.counterProfile,
          counterSource: context.counterSource,
        };
        ensure(context.counterProfile === (modelId === "ctx-compact" ? "compact-v1" : modelId === "ctx-dense" ? "dense-v1" : "generic-v1"), "counter_profile_mismatch");
        ensure(context.counterSource === (modelId === "ctx-fallback" ? "generic-fallback" : "model-profile"), "counter_source_mismatch");
      }
      ensure(observed["ctx-dense"].estimated > observed["ctx-generic"].estimated, "dense_not_larger");
      ensure(observed["ctx-generic"].estimated > observed["ctx-compact"].estimated, "generic_not_larger");
      ensure(
        observed["ctx-fallback"].estimated === observed["ctx-generic"].estimated,
        "fallback_not_generic",
      );
      const invalid = await expectRpcError(
        client,
        "config/providers/set",
        {
          providers: [{
            id: "e02-invalid",
            kind: "openai-compatible",
            baseUrl: provider.baseUrl,
            apiKey: "sk-e02-synthetic",
            models: [{
              id: "bad-counter",
              contextWindow: 1024,
              maxOutput: 128,
              tokenCounter: "vendor-exact",
            }],
          }],
        },
        -32602,
      );
      ensure(invalid.message.includes("tokenCounter"), "missing_token_counter_error_detail");
      ensure(provider.received === 4, "text_request_count_mismatch");
      ensure(
        provider.requests.every((request) => request.probeMatches.textSample && request.stream),
        "text_sample_not_sent",
      );
      ensure(
        provider.requests.map((request) => request.model).join(",") === models.join(","),
        "text_model_order_mismatch",
      );
      return {
        requestCount: provider.received,
        estimated: observed,
        invalidTokenCounterRejected: true,
      };
    },
  };
}

function imageScenario() {
  const cases = [
    { name: "small", width: 64, height: 64, detail: "auto", sentDetail: null, tokens: 256 },
    { name: "small", width: 64, height: 64, detail: "low", sentDetail: "low", tokens: 256 },
    { name: "small", width: 64, height: 64, detail: "high", sentDetail: "high", tokens: 426 },
    { name: "large", width: 2048, height: 2048, detail: "auto", sentDetail: null, tokens: 936 },
    { name: "large", width: 2048, height: 2048, detail: "low", sentDetail: "low", tokens: 256 },
    { name: "large", width: 2048, height: 2048, detail: "high", sentDetail: "high", tokens: 936 },
  ];
  const script = [
    ...cases,
    { name: "corrupt", detail: "low" },
  ].map(() => ({
    text: IMAGE_REPLY,
    finishReason: "stop",
    usage: { inputTokens: 600, outputTokens: 12, cacheReadTokens: 0, cacheWriteTokens: 0 },
  }));
  return {
    script,
    async drive({ client, events, provider, workspaceRoot, timeoutMs }) {
      const files = {
        small: "e02-small.png",
        large: "e02-large.png",
        corrupt: "e02-corrupt.png",
      };
      writeFileSync(path.join(workspaceRoot, files.small), makePng(64, 64));
      writeFileSync(path.join(workspaceRoot, files.large), makePng(2048, 2048));
      writeFileSync(path.join(workspaceRoot, files.corrupt), "not a real image\n", { encoding: "utf8" });
      const sizes = Object.fromEntries(
        Object.entries(files).map(([key, name]) => [key, statSync(path.join(workspaceRoot, name)).size]),
      );
      const observed = [];
      for (const [index, item] of cases.entries()) {
        const sessionId = `sess_e02_image_${index}`;
        await createSession(client, sessionId, "ctx-generic");
        const filename = files[item.name];
        const attachment = {
          kind: "file",
          path: filename,
          mime: "image/png",
          name: filename,
          detail: item.detail,
        };
        const turnId = await runTurn(
          client,
          events,
          sessionId,
          { text: "检查这张图片", attachments: [attachment] },
          timeoutMs,
        );
        const started = startedEventFor(events, sessionId, turnId);
        const persisted = asObject(paramsOf(started).attachments?.[0]);
        ensure(persisted !== null, "missing_started_attachment");
        ensure(
          persisted.width === item.width && persisted.height === item.height &&
            persisted.sizeBytes === sizes[item.name],
          "attachment_dimensions_mismatch",
          `${item.name}/${item.detail}`,
        );
        ensure(
          (persisted.detail ?? null) === (item.detail === "auto" ? null : item.detail),
          "attachment_detail_persistence_mismatch",
          `${item.name}/${item.detail}`,
        );
        const request = provider.requests[index];
        ensure(request.imageBlocks.length === 1, "provider_image_block_missing", `${item.name}/${item.detail}`);
        ensure(request.imageBlocks[0].hasDataUrl, "provider_image_data_url_missing");
        ensure(
          request.imageBlocks[0].detail === item.sentDetail,
          "provider_detail_mismatch",
          `${item.name}/${item.detail} actual=${String(request.imageBlocks[0].detail)}`,
        );
        const context = assertUsageContext(
          usageContextFor(events, sessionId, turnId),
          {
            measurementSource: "provider-usage",
            measuredPromptTokens: 600,
            imageTokens: item.tokens,
            imageCount: 1,
            imageBytes: sizes[item.name],
            imageAccountingSource: "resolution-detail",
            imageTokensEstimated: true,
            accountingComplete: true,
          },
          `${item.name}.${item.detail}.context`,
        );
        ensure(context.incrementalTokens > 0, "expected_image_reply_increment");
        deepEqualContext(
          await getContext(client, sessionId),
          context,
          "image_session_usage_context_mismatch",
          `${item.name}/${item.detail}`,
        );
        observed.push({
          size: item.name,
          detail: item.detail,
          sentDetail: item.sentDetail,
          tokens: context.imageTokens,
          width: persisted.width,
          height: persisted.height,
        });
      }
      const corruptIndex = cases.length;
      const corruptSession = `sess_e02_image_${corruptIndex}`;
      await createSession(client, corruptSession, "ctx-generic");
      const corruptTurn = await runTurn(
        client,
        events,
        corruptSession,
        {
          text: "检查损坏图片的字节回退",
          attachments: [{
            kind: "file",
            path: files.corrupt,
            mime: "image/png",
            name: files.corrupt,
            detail: "low",
          }],
        },
        timeoutMs,
      );
      const corruptAttachment = asObject(
        paramsOf(startedEventFor(events, corruptSession, corruptTurn)).attachments?.[0],
      );
      ensure(corruptAttachment !== null, "missing_corrupt_attachment");
      ensure(
        corruptAttachment.width === undefined && corruptAttachment.height === undefined,
        "corrupt_image_invented_dimensions",
      );
      ensure(
        corruptAttachment.detail === "low" && corruptAttachment.sizeBytes === sizes.corrupt,
        "corrupt_image_detail_or_size_mismatch",
      );
      const expectedFallback = Math.min(4096, Math.max(256, Math.ceil(sizes.corrupt / 2048)));
      const corruptContext = assertUsageContext(
        usageContextFor(events, corruptSession, corruptTurn),
        {
          imageTokens: expectedFallback,
          imageCount: 1,
          imageBytes: sizes.corrupt,
          imageAccountingSource: "bytes-fallback",
          accountingComplete: true,
        },
        "corrupt.context",
      );
      ensure(
        corruptContext.imageTokens > 0 && corruptContext.imageAccountingSource === "bytes-fallback",
        "bytes_fallback_missing",
      );
      deepEqualContext(
        await getContext(client, corruptSession),
        corruptContext,
        "corrupt_session_usage_context_mismatch",
      );
      ensure(provider.requests[corruptIndex].imageBlocks.length === 1, "corrupt_image_not_materialized");
      ensure(provider.requests[corruptIndex].imageBlocks[0].detail === "low", "corrupt_detail_not_sent");
      const receivedBeforeRejection = provider.received;
      const invalid = await expectRpcError(
        client,
        "turn/start",
        {
          sessionId: corruptSession,
          input: {
            text: "非法 detail 应被拒绝",
            attachments: [{
              kind: "file",
              path: files.small,
              mime: "image/png",
              name: files.small,
              detail: "ultra",
            }],
          },
        },
        -32602,
      );
      ensure(invalid.message.includes("detail"), "missing_detail_error_message");
      ensure(provider.received === receivedBeforeRejection, "invalid_detail_triggered_provider");
      ensure(provider.received === 7, "image_request_count_mismatch");
      return {
        requestCount: provider.received,
        cases: observed,
        bytesFallbackTokens: corruptContext.imageTokens,
        invalidDetailRejected: true,
      };
    },
  };
}

function modelSwitchScenario() {
  const script = [
    {
      text: "E02 模型 A 回复。",
      usage: { inputTokens: 700, outputTokens: 15, cacheReadTokens: 0, cacheWriteTokens: 0 },
    },
    {
      text: "E02 模型 B 回复。",
      usage: { inputTokens: 900, outputTokens: 20, cacheReadTokens: 0, cacheWriteTokens: 0 },
    },
    {
      text: "E02 模型 C 回复。",
      usage: { inputTokens: 1100, outputTokens: 25, cacheReadTokens: 0, cacheWriteTokens: 0 },
    },
  ];
  return {
    script,
    async drive({ client, events, provider, timeoutMs }) {
      const sessionId = "sess_e02_model_switch";
      const modelA = "ctx-generic";
      const modelB = "ctx-unknown";
      const modelC = "ctx-model-c";
      await createSession(client, sessionId, modelA);
      const turnA = await runTurn(client, events, sessionId, { text: "模型 A 首次请求" }, timeoutMs);
      const contextA = assertUsageContext(
        usageContextFor(events, sessionId, turnA),
        {
          measurementModel: `${PROVIDER_ID}/${modelA}`,
          measurementSource: "provider-usage",
          counterProfile: "generic-v1",
          counterSource: "model-profile",
          windowTokens: 8192,
          windowSource: "configured",
          source: "provider-usage",
          accountingComplete: true,
        },
        "modelA.context",
      );
      ensure(contextA.measuredPromptTokens === 700, "model_a_measured_prompt");
      deepEqualContext(await getContext(client, sessionId), contextA, "model_a_get_mismatch");

      const setB = await client.request("session/setModel", {
        sessionId,
        providerId: PROVIDER_ID,
        modelId: modelB,
      });
      ensure(setB?.model?.modelId === modelB, "set_model_b_failed");
      const staleB = assertContextContract(await getContext(client, sessionId), "modelB.stale");
      ensure(
        staleB.measurementSource === "stale" &&
          staleB.measurementModel === `${PROVIDER_ID}/${modelA}` &&
          staleB.measuredPromptTokens === 700 &&
          staleB.calibrationDeltaTokens === contextA.calibrationDeltaTokens &&
          staleB.windowTokens === 0 &&
          staleB.windowSource === "unknown" &&
          staleB.counterProfile === "generic-v1" &&
          staleB.counterSource === "generic-fallback" &&
          staleB.usedTokens === 0 &&
          staleB.remainingTokens === 0 &&
          staleB.nextRequestBudgetTokens === 0 &&
          staleB.accountingComplete === false &&
          staleB.source === "unknown",
        "model_b_stale_projection",
      );

      const turnB = await runTurn(client, events, sessionId, { text: "未知窗口模型 B 请求" }, timeoutMs);
      const contextB = assertUsageContext(
        usageContextFor(events, sessionId, turnB),
        {
          measurementModel: `${PROVIDER_ID}/${modelB}`,
          measurementSource: "provider-usage",
          counterProfile: "generic-v1",
          counterSource: "generic-fallback",
          windowTokens: 0,
          effectiveWindowTokens: 0,
          windowSource: "unknown",
          source: "unknown",
          remainingTokens: 0,
          nextRequestBudgetTokens: 0,
          accountingComplete: true,
        },
        "modelB.context",
      );
      ensure(contextB.measuredPromptTokens === 900, "model_b_measured_prompt");
      ensure(contextB.usedTokens > 900, "model_b_used_not_incremental");
      deepEqualContext(await getContext(client, sessionId), contextB, "model_b_get_mismatch");

      const setC = await client.request("session/setModel", {
        sessionId,
        providerId: PROVIDER_ID,
        modelId: modelC,
      });
      ensure(setC?.model?.modelId === modelC, "set_model_c_failed");
      const staleC = assertContextContract(await getContext(client, sessionId), "modelC.stale");
      ensure(
        staleC.measurementSource === "stale" &&
          staleC.measurementModel === `${PROVIDER_ID}/${modelB}` &&
          staleC.measuredPromptTokens === 900 &&
          staleC.windowTokens === 16384 &&
          staleC.effectiveWindowTokens === 15360 &&
          staleC.windowSource === "configured" &&
          staleC.counterProfile === "dense-v1" &&
          staleC.counterSource === "model-profile" &&
          staleC.usedTokens === 0 &&
          staleC.remainingTokens === 0 &&
          staleC.accountingComplete === false,
        "model_c_stale_projection",
      );

      const turnC = await runTurn(client, events, sessionId, { text: "已知窗口模型 C 请求" }, timeoutMs);
      const contextC = assertUsageContext(
        usageContextFor(events, sessionId, turnC),
        {
          measurementModel: `${PROVIDER_ID}/${modelC}`,
          measurementSource: "provider-usage",
          counterProfile: "dense-v1",
          counterSource: "model-profile",
          windowTokens: 16384,
          effectiveWindowTokens: 15360,
          windowSource: "configured",
          source: "provider-usage",
          accountingComplete: true,
        },
        "modelC.context",
      );
      ensure(contextC.measuredPromptTokens === 1100, "model_c_measured_prompt");
      deepEqualContext(await getContext(client, sessionId), contextC, "model_c_get_mismatch");
      ensure(provider.received === 3, "model_switch_request_count_mismatch");
      ensure(
        provider.requests.map((request) => request.model).join(",") === [modelA, modelB, modelC].join(","),
        "model_switch_request_order_mismatch",
      );
      return {
        requestCount: provider.received,
        models: [modelA, modelB, modelC],
        unknownWindowRemainsUnknown: contextB.source === "unknown",
      };
    },
  };
}

function cacheScenario() {
  const script = [
    {
      text: CACHE_REPLY,
      usage: { inputTokens: 1000, outputTokens: 20, cacheReadTokens: 0, cacheWriteTokens: 0 },
    },
    {
      text: CACHE_REPLY,
      usage: { inputTokens: 1000, outputTokens: 20, cacheReadTokens: 250, cacheWriteTokens: 30 },
    },
    {
      text: "E02 不完整 usage 回复。",
      usage: { inputTokens: 200 },
    },
  ];
  return {
    script,
    probes: { cacheInput: CACHE_INPUT },
    async drive({ client, events, provider, timeoutMs }) {
      const baselineSession = "sess_e02_cache_base";
      const cachedSession = "sess_e02_cache_hit";
      await createSession(client, baselineSession, "ctx-generic");
      await createSession(client, cachedSession, "ctx-generic");
      const baseTurn = await runTurn(
        client,
        events,
        baselineSession,
        { text: CACHE_INPUT },
        timeoutMs,
      );
      const baseContext = assertUsageContext(
        usageContextFor(events, baselineSession, baseTurn),
        {
          measuredPromptTokens: 1000,
          cacheReadTokens: 0,
          cacheWriteTokens: 0,
          accountingComplete: true,
        },
        "cache.base",
      );
      const cachedTurn = await runTurn(
        client,
        events,
        cachedSession,
        { text: CACHE_INPUT },
        timeoutMs,
      );
      const cachedContext = assertUsageContext(
        usageContextFor(events, cachedSession, cachedTurn),
        {
          measuredPromptTokens: 1000,
          cacheReadTokens: 250,
          cacheWriteTokens: 30,
          accountingComplete: true,
        },
        "cache.hit",
      );
      ensure(
        cachedContext.usedTokens === baseContext.usedTokens &&
          cachedContext.remainingTokens === baseContext.remainingTokens &&
          cachedContext.nextRequestBudgetTokens === baseContext.nextRequestBudgetTokens &&
          cachedContext.usedTokens >= cachedContext.measuredPromptTokens,
        "cache_reduced_logical_context",
      );
      ensure(provider.requests[0].probeMatches.cacheInput && provider.requests[1].probeMatches.cacheInput, "cache_input_not_sent");

      const incompleteTurn = await runTurn(
        client,
        events,
        baselineSession,
        { text: "缺失输出用量的后续请求" },
        timeoutMs,
      );
      const incompleteEvent = findEvents(events, "usage/updated", (params) => (
        params.sessionId === baselineSession && params.turnId === incompleteTurn
      )).at(-1);
      ensure(paramsOf(incompleteEvent).usageComplete === false, "incomplete_usage_flag_missing");
      const incompleteContext = assertUsageContext(
        usageContextFor(events, baselineSession, incompleteTurn),
        {
          measurementSource: "none",
          measurementModel: "",
          measuredPromptTokens: 0,
          usedTokens: 0,
          remainingTokens: 0,
          nextRequestBudgetTokens: 0,
          accountingComplete: false,
          source: "unknown",
        },
        "cache.incomplete",
      );
      deepEqualContext(
        await getContext(client, baselineSession),
        incompleteContext,
        "incomplete_usage_get_mismatch",
      );
      ensure(provider.received === 3, "cache_request_count_mismatch");
      return {
        requestCount: provider.received,
        logicalUsedTokens: baseContext.usedTokens,
        cachedReadTokens: cachedContext.cacheReadTokens,
        incompleteUsageDidNotAnchor: incompleteContext.measurementSource === "none",
      };
    },
  };
}

function toolScenario() {
  const script = [
    {
      toolCalls: [{
        id: "call_e02_read",
        name: "read_file",
        arguments: { path: TOOL_FIXTURE },
      }],
      finishReason: "tool_calls",
      usage: { inputTokens: 800, outputTokens: 30, cacheReadTokens: 0, cacheWriteTokens: 0 },
    },
    {
      text: TOOL_REPLY,
      finishReason: "stop",
      usage: { inputTokens: 1200, outputTokens: 40, cacheReadTokens: 100, cacheWriteTokens: 20 },
    },
  ];
  return {
    script,
    async drive({ client, events, provider, workspaceRoot, timeoutMs }) {
      const content = Array.from(
        { length: 48 },
        (_value, index) => `E02 fixture line ${index}: 预算与工具结果增量样本。`,
      ).join("\n");
      writeFileSync(path.join(workspaceRoot, TOOL_FIXTURE), `${content}\n`, { encoding: "utf8" });
      const sessionId = "sess_e02_tool_turn";
      await createSession(client, sessionId, "ctx-generic");
      const turnId = await runTurn(
        client,
        events,
        sessionId,
        { text: "读取 E02 fixture 并总结。" },
        timeoutMs,
      );
      ensure(completedTextFor(events, sessionId, turnId) === TOOL_REPLY, "tool_reply_mismatch");
      ensure(provider.received === 2, "tool_turn_request_count");
      const firstRequest = provider.requests[0];
      const secondRequest = provider.requests[1];
      ensure(firstRequest.roles.includes("user") && firstRequest.toolNames.includes("read_file"), "first_tool_request_missing");
      ensure(secondRequest.assistantToolCallCount === 1, "second_request_missing_assistant_tool_call");
      ensure(secondRequest.toolResultCount === 1, "second_request_missing_tool_result");
      ensure(secondRequest.roles.at(-1) === "tool", "second_request_tool_result_order");
      const started = findEvents(events, "tool/started", (params) => (
        params.sessionId === sessionId && params.turnId === turnId && params.callId === "call_e02_read"
      ));
      const completed = findEvents(events, "tool/completed", (params) => (
        params.sessionId === sessionId && params.turnId === turnId && params.callId === "call_e02_read"
      ));
      ensure(started.length === 1 && completed.length === 1, "tool_event_count_mismatch");
      ensure(paramsOf(completed[0]).ok === true, "tool_not_completed_ok");
      const context = assertUsageContext(
        usageContextFor(events, sessionId, turnId),
        {
          measurementSource: "provider-usage",
          measurementModel: `${PROVIDER_ID}/ctx-generic`,
          measuredPromptTokens: 1200,
          cacheReadTokens: 100,
          cacheWriteTokens: 20,
          accountingComplete: true,
          source: "provider-usage",
        },
        "tool.context",
      );
      ensure(context.incrementalTokens > 0, "tool_reply_increment_missing");
      ensure(context.usedTokens === 1200 + context.incrementalTokens, "tool_used_not_reanchored");
      deepEqualContext(await getContext(client, sessionId), context, "tool_get_mismatch");
      return {
        requestCount: provider.received,
        toolResultMessages: secondRequest.toolResultCount,
        measuredPromptTokens: context.measuredPromptTokens,
        incrementalTokens: context.incrementalTokens,
      };
    },
  };
}

function compactionScenario() {
  const script = [
    {
      text: COMPACT_REPLY,
      finishReason: "stop",
      usage: { inputTokens: 1000, outputTokens: 80, cacheReadTokens: 0, cacheWriteTokens: 0 },
    },
    {
      text: COMPACT_SUMMARY,
      finishReason: "stop",
      usage: { inputTokens: 850, outputTokens: 18, cacheReadTokens: 0, cacheWriteTokens: 0 },
    },
    {
      text: COMPACT_NEXT_REPLY,
      finishReason: "stop",
      usage: { inputTokens: 450, outputTokens: 12, cacheReadTokens: 0, cacheWriteTokens: 0 },
    },
  ];
  return {
    script,
    probes: {
      oldInput: COMPACT_OLD_INPUT_MARKER,
      summary: COMPACT_SUMMARY,
    },
    async drive({ client, events, provider, timeoutMs }) {
      const sessionId = "sess_e02_compact";
      await createSession(client, sessionId, "ctx-generic");
      const firstTurn = await runTurn(
        client,
        events,
        sessionId,
        { text: COMPACT_INPUT },
        timeoutMs,
      );
      const beforeContext = assertUsageContext(
        usageContextFor(events, sessionId, firstTurn),
        {
          measurementSource: "provider-usage",
          measuredPromptTokens: 1000,
          accountingComplete: true,
        },
        "compact.before",
      );
      ensure(provider.received === 1, "compaction_first_turn_request_count");
      const compacted = await client.request("session/compact", { sessionId });
      ensure(
        compacted?.compacted === true &&
          Number.isSafeInteger(compacted.summarySeq) &&
          compacted.summarySeq > 0 &&
          Number.isSafeInteger(compacted.droppedBeforeSeq) &&
          compacted.droppedBeforeSeq > 0,
        "manual_compaction_result_invalid",
      );
      const resultContext = assertUsageContext(
        compacted.context,
        {
          measurementSource: "none",
          measurementModel: "",
          source: "core-estimate",
          accountingComplete: true,
          counterProfile: "generic-v1",
          counterSource: "model-profile",
          estimated: true,
        },
        "compact.result.context",
      );
      ensure(resultContext.measuredPromptTokens === 0 && resultContext.incrementalTokens === 0, "compact_result_kept_anchor");
      ensure(resultContext.usedTokens === resultContext.estimatedPromptTokens, "compact_used_not_estimate");
      ensure(resultContext.systemTokens === beforeContext.systemTokens, "compact_system_baseline_changed");
      ensure(resultContext.toolTokens === beforeContext.toolTokens, "compact_tool_baseline_changed");
      ensure(
        resultContext.compressionBeforeTokens > resultContext.compressionAfterTokens &&
          resultContext.compressionAfterTokens === resultContext.estimatedPromptTokens &&
          resultContext.compressionSavingsTokens > 0,
        "compact_savings_invalid",
      );
      await waitFor(
        () => findEvents(events, "summary", (params) => (
          params.sessionId === sessionId && params.seq === compacted.summarySeq
        )).length === 1,
        "compaction_summary_timeout",
        timeoutMs,
      );
      const liveSummary = findEvents(events, "summary", (params) => (
        params.sessionId === sessionId && params.seq === compacted.summarySeq
      ))[0];
      ensure(paramsOf(liveSummary).automatic === false, "manual_summary_marked_automatic");
      deepEqualContext(
        paramsOf(liveSummary).context,
        resultContext,
        "summary_notification_context_mismatch",
      );
      const replay = await client.readSessionEvents(sessionId, 1, 200);
      const stored = replay.events.find((event) => event.seq === compacted.summarySeq);
      ensure(stored?.method === "summary", "stored_summary_missing");
      deepEqualContext(
        stored?.data?.context,
        resultContext,
        "stored_summary_context_mismatch",
      );
      deepEqualContext(
        await getContext(client, sessionId),
        resultContext,
        "session_get_compaction_context_mismatch",
      );
      const nextTurn = await runTurn(
        client,
        events,
        sessionId,
        { text: COMPACT_NEXT_INPUT },
        timeoutMs,
      );
      ensure(provider.received === 3, "post_compaction_request_count");
      ensure(provider.requests[2].probeMatches.summary, "post_compaction_summary_not_sent");
      ensure(provider.requests[2].probeMatches.oldInput === false, "post_compaction_old_input_still_sent");
      const nextContext = assertUsageContext(
        usageContextFor(events, sessionId, nextTurn),
        {
          measurementSource: "provider-usage",
          measurementModel: `${PROVIDER_ID}/ctx-generic`,
          measuredPromptTokens: 450,
          windowTokens: 8192,
          effectiveWindowTokens: 7680,
          accountingComplete: true,
          source: "provider-usage",
          counterProfile: "generic-v1",
          counterSource: "model-profile",
        },
        "compact.next.context",
      );
      ensure(nextContext.usedTokens === 450 + nextContext.incrementalTokens, "post_compaction_not_reanchored");
      deepEqualContext(
        await getContext(client, sessionId),
        nextContext,
        "post_compaction_get_mismatch",
      );
      return {
        requestCount: provider.received,
        compressionSavingsTokens: resultContext.compressionSavingsTokens,
        summaryContextAccountingComplete: resultContext.accountingComplete,
        nextTurnReanchored: nextContext.measurementSource === "provider-usage",
      };
    },
  };
}

function configReconfigureScenario() {
  const script = [
    {
      text: "E02 配置刷新回复。",
      finishReason: "stop",
      usage: { inputTokens: 1000, outputTokens: 20, cacheReadTokens: 0, cacheWriteTokens: 0 },
    },
  ];
  return {
    script,
    async drive({ client, events, provider, timeoutMs }) {
      const sessionId = "sess_e02_config_reconfigure";
      await createSession(client, sessionId, "ctx-generic");
      const turnId = await runTurn(
        client,
        events,
        sessionId,
        { text: "E02 配置刷新前请求" },
        timeoutMs,
      );
      const before = assertUsageContext(
        usageContextFor(events, sessionId, turnId),
        {
          measurementSource: "provider-usage",
          measurementModel: `${PROVIDER_ID}/ctx-generic`,
          measuredPromptTokens: 1000,
          windowTokens: 8192,
          windowSource: "configured",
          accountingComplete: true,
        },
        "reconfigure.before",
      );
      deepEqualContext(
        await getContext(client, sessionId),
        before,
        "reconfigure_before_get_mismatch",
      );
      const reconfigured = await client.request("config/providers/set", {
        providers: [{
          id: PROVIDER_ID,
          kind: "openai-compatible",
          baseUrl: provider.baseUrl,
          apiKey: "sk-e02-synthetic-loopback",
          models: MODELS.map((model) => (
            model.id === "ctx-generic"
              ? { ...model, contextWindow: 0, tokenCounter: "dense-v1" }
              : model
          )),
        }],
      });
      ensure(
        reconfigured?.applied === true && reconfigured.providers?.includes(PROVIDER_ID),
        "reconfigure_apply_failed",
      );
      const observed = assertContextContract(
        await getContext(client, sessionId),
        "reconfigure.after",
      );
      ensure(
        observed.windowTokens === 0 &&
          observed.effectiveWindowTokens === 0 &&
          observed.windowSource === "unknown" &&
          observed.nextRequestBudgetTokens === 0 &&
          observed.remainingTokens === 0,
        "reconfigure_window_not_refreshed",
        JSON.stringify(observed),
      );
      ensure(
        observed.counterProfile === "dense-v1" &&
          observed.counterSource === "model-profile",
        "reconfigure_counter_not_refreshed",
        JSON.stringify(observed),
      );
      ensure(
        observed.measurementSource === "stale" &&
          observed.measurementModel === `${PROVIDER_ID}/ctx-generic` &&
          observed.measuredPromptTokens === 1000 &&
          observed.calibrationDeltaTokens === before.calibrationDeltaTokens &&
          observed.accountingComplete === false &&
          observed.usedTokens === 0 &&
          observed.source === "unknown",
        "reconfigure_old_profile_not_stale",
        JSON.stringify(observed),
      );
      ensure(
        observed.snapshotModel === `${PROVIDER_ID}/ctx-generic`,
        "reconfigure_snapshot_owner_missing",
        JSON.stringify(observed),
      );
      ensure(provider.received === 1, "reconfigure_request_count_mismatch");
      return {
        requestCount: provider.received,
        windowTokens: observed.windowTokens,
        windowSource: observed.windowSource,
        counterProfile: observed.counterProfile,
        measurementSource: observed.measurementSource,
        accountingComplete: observed.accountingComplete,
        nextRequestBudgetTokens: observed.nextRequestBudgetTokens,
        snapshotModel: observed.snapshotModel,
      };
    },
  };
}

function postCompactionSwitchScenario() {
  const script = [
    {
      text: "E02 压缩前回复。",
      finishReason: "stop",
      usage: { inputTokens: 1000, outputTokens: 80, cacheReadTokens: 0, cacheWriteTokens: 0 },
    },
    {
      text: COMPACT_SUMMARY,
      finishReason: "stop",
      usage: { inputTokens: 850, outputTokens: 18, cacheReadTokens: 0, cacheWriteTokens: 0 },
    },
  ];
  return {
    script,
    async drive({ client, events, provider, timeoutMs }) {
      const sessionId = "sess_e02_post_compaction_switch";
      await createSession(client, sessionId, "ctx-generic");
      await runTurn(client, events, sessionId, { text: COMPACT_INPUT }, timeoutMs);
      const compacted = await client.request("session/compact", { sessionId });
      ensure(
        compacted?.compacted === true &&
          Number.isSafeInteger(compacted.summarySeq) &&
          compacted.summarySeq > 0 &&
          Number.isSafeInteger(compacted.droppedBeforeSeq) &&
          compacted.droppedBeforeSeq > 0,
        "post_compaction_result_invalid",
      );
      const compactContext = assertUsageContext(
        compacted.context,
        {
          measurementSource: "none",
          measurementModel: "",
          accountingComplete: true,
          counterProfile: "generic-v1",
          counterSource: "model-profile",
          windowTokens: 8192,
          source: "core-estimate",
          estimated: true,
        },
        "post_compaction.compact.context",
      );
      ensure(
        compactContext.usedTokens === compactContext.estimatedPromptTokens &&
          compactContext.usedTokens > 0,
        "post_compaction_estimate_missing",
      );
      deepEqualContext(
        await getContext(client, sessionId),
        compactContext,
        "post_compaction_get_mismatch",
      );
      const setB = await client.request("session/setModel", {
        sessionId,
        providerId: PROVIDER_ID,
        modelId: "ctx-generic-small",
      });
      ensure(setB?.model?.modelId === "ctx-generic-small", "set_model_b_failed");
      const projected = assertContextContract(
        await getContext(client, sessionId),
        "post_compaction.switch.context",
      );
      ensure(
        projected.windowTokens === 4096 &&
          projected.effectiveWindowTokens === 3840 &&
          projected.reservedOutputTokens === 256 &&
          projected.windowSource === "configured",
        "post_compaction_switch_window_mismatch",
        JSON.stringify(projected),
      );
      ensure(
        projected.measurementSource === "stale" &&
          projected.accountingComplete === false &&
          projected.usedTokens === 0 &&
          projected.remainingTokens === 0 &&
          projected.nextRequestBudgetTokens === 0 &&
          projected.source === "unknown" &&
          projected.estimated === true,
        "post_compaction_estimate_leaked_into_switch",
        JSON.stringify(projected),
      );
      ensure(
        projected.counterProfile === "generic-v1" &&
          projected.counterSource === "model-profile" &&
          projected.measurementModel === "" &&
          projected.measuredPromptTokens === 0 &&
          projected.calibrationDeltaTokens === 0,
        "post_compaction_switch_stale_fields_mismatch",
        JSON.stringify(projected),
      );
      ensure(
        projected.snapshotModel === `${PROVIDER_ID}/ctx-generic`,
        "post_compaction_snapshot_owner_missing",
        JSON.stringify(projected),
      );
      ensure(provider.received === 2, "post_compaction_switch_request_count_mismatch");
      return {
        requestCount: provider.received,
        windowTokens: projected.windowTokens,
        measurementSource: projected.measurementSource,
        accountingComplete: projected.accountingComplete,
        nextRequestBudgetTokens: projected.nextRequestBudgetTokens,
        snapshotModel: projected.snapshotModel,
      };
    },
  };
}

function identityCollisionScenario() {
  const script = [
    {
      text: "E02 碰撞实测前回复。",
      finishReason: "stop",
      usage: { inputTokens: 1000, outputTokens: 80, cacheReadTokens: 0, cacheWriteTokens: 0 },
    },
    {
      text: "E02 碰撞压缩前回复。",
      finishReason: "stop",
      usage: { inputTokens: 1000, outputTokens: 80, cacheReadTokens: 0, cacheWriteTokens: 0 },
    },
    {
      text: COMPACT_SUMMARY,
      finishReason: "stop",
      usage: { inputTokens: 850, outputTokens: 18, cacheReadTokens: 0, cacheWriteTokens: 0 },
    },
  ];
  const providerA = "e02/collision";
  const providerB = "e02";
  const modelA = "m";
  const modelB = "collision/m";
  const displayIdentity = "e02/collision/m";
  return {
    script,
    async drive({ client, events, provider, timeoutMs }) {
      const configured = await client.request("config/providers/set", {
        providers: [
          {
            id: providerA,
            kind: "openai-compatible",
            baseUrl: provider.baseUrl,
            apiKey: "sk-e02-synthetic-loopback",
            models: [{
              id: modelA,
              contextWindow: 8192,
              maxOutput: 512,
              capabilities: ["text", "tools"],
              tokenCounter: "generic-v1",
            }],
          },
          {
            id: providerB,
            kind: "openai-compatible",
            baseUrl: provider.baseUrl,
            apiKey: "sk-e02-synthetic-loopback",
            models: [{
              id: modelB,
              contextWindow: 4096,
              maxOutput: 256,
              capabilities: ["text", "tools"],
              tokenCounter: "generic-v1",
            }],
          },
        ],
      });
      ensure(
        configured?.applied === true &&
          configured.providers?.includes(providerA) &&
          configured.providers?.includes(providerB),
        "identity_collision_config_failed",
      );

      const createCollisionSession = async (sessionId) => {
        const created = await client.request("session/create", {
          workspaceId: WORKSPACE_ID,
          sessionId,
          title: sessionId,
          titleGenerationEnabled: false,
          model: { providerId: providerA, modelId: modelA },
          mode: "yolo",
          kind: "root",
        });
        ensure(created?.session?.sessionId === sessionId, "identity_collision_session_create_failed");
        ensure(
          created.session.model?.providerId === providerA &&
            created.session.model?.modelId === modelA,
          "identity_collision_session_model_mismatch",
        );
      };

      const measuredSession = "sess_e02_identity_collision_measured";
      await createCollisionSession(measuredSession);
      const measuredTurn = await runTurn(
        client,
        events,
        measuredSession,
        { text: "E02 碰撞实测会话保持原模型。" },
        timeoutMs,
      );
      const measured = assertUsageContext(
        usageContextFor(events, measuredSession, measuredTurn),
        {
          measurementSource: "provider-usage",
          measurementModel: displayIdentity,
          snapshotModel: displayIdentity,
          snapshotProviderId: providerA,
          snapshotModelId: modelA,
          measurementProviderId: providerA,
          measurementModelId: modelA,
          accountingComplete: true,
          windowTokens: 8192,
          counterProfile: "generic-v1",
        },
        "identity_collision.measured.before",
      );
      ensure(measured.usedTokens > 0, "identity_collision_measured_budget_missing");
      deepEqualContext(
        await getContext(client, measuredSession),
        measured,
        "identity_collision_measured_get_mismatch",
      );
      const switchedMeasured = await client.request("session/setModel", {
        sessionId: measuredSession,
        providerId: providerB,
        modelId: modelB,
      });
      ensure(
        switchedMeasured?.model?.providerId === providerB &&
          switchedMeasured.model.modelId === modelB,
        "identity_collision_measured_set_model_failed",
      );
      const staleMeasured = assertContextContract(
        await getContext(client, measuredSession),
        "identity_collision.measured.stale",
      );
      ensure(
        staleMeasured.windowTokens === 4096 &&
          staleMeasured.effectiveWindowTokens === 3840 &&
          staleMeasured.reservedOutputTokens === 256 &&
          staleMeasured.measurementSource === "stale" &&
          staleMeasured.accountingComplete === false &&
          staleMeasured.usedTokens === 0 &&
          staleMeasured.remainingTokens === 0 &&
          staleMeasured.nextRequestBudgetTokens === 0 &&
          staleMeasured.source === "unknown" &&
          staleMeasured.counterProfile === "generic-v1" &&
          staleMeasured.measurementModel === displayIdentity &&
          staleMeasured.snapshotModel === displayIdentity &&
          staleMeasured.snapshotProviderId === providerA &&
          staleMeasured.snapshotModelId === modelA &&
          staleMeasured.measurementProviderId === providerA &&
          staleMeasured.measurementModelId === modelA,
        "identity_collision_measured_owner_not_stale",
        JSON.stringify(staleMeasured),
      );

      const compactSession = "sess_e02_identity_collision_compacted";
      await createCollisionSession(compactSession);
      await runTurn(
        client,
        events,
        compactSession,
        { text: COMPACT_INPUT },
        timeoutMs,
      );
      const compacted = await client.request("session/compact", { sessionId: compactSession });
      ensure(compacted?.compacted === true, "identity_collision_compact_failed");
      const compactContext = assertUsageContext(
        compacted.context,
        {
          measurementSource: "none",
          measurementModel: "",
          snapshotModel: displayIdentity,
          snapshotProviderId: providerA,
          snapshotModelId: modelA,
          measurementProviderId: "",
          measurementModelId: "",
          accountingComplete: true,
          source: "core-estimate",
          windowTokens: 8192,
          counterProfile: "generic-v1",
        },
        "identity_collision.compacted.before",
      );
      ensure(
        compactContext.usedTokens === compactContext.estimatedPromptTokens &&
          compactContext.usedTokens > 0,
        "identity_collision_compacted_estimate_missing",
      );
      deepEqualContext(
        await getContext(client, compactSession),
        compactContext,
        "identity_collision_compacted_get_mismatch",
      );
      const switchedCompacted = await client.request("session/setModel", {
        sessionId: compactSession,
        providerId: providerB,
        modelId: modelB,
      });
      ensure(
        switchedCompacted?.model?.providerId === providerB &&
          switchedCompacted.model.modelId === modelB,
        "identity_collision_compacted_set_model_failed",
      );
      const staleCompacted = assertContextContract(
        await getContext(client, compactSession),
        "identity_collision.compacted.stale",
      );
      ensure(
        staleCompacted.windowTokens === 4096 &&
          staleCompacted.effectiveWindowTokens === 3840 &&
          staleCompacted.reservedOutputTokens === 256 &&
          staleCompacted.measurementSource === "stale" &&
          staleCompacted.accountingComplete === false &&
          staleCompacted.usedTokens === 0 &&
          staleCompacted.remainingTokens === 0 &&
          staleCompacted.nextRequestBudgetTokens === 0 &&
          staleCompacted.source === "unknown" &&
          staleCompacted.estimated === true &&
          staleCompacted.counterProfile === "generic-v1" &&
          staleCompacted.measurementModel === "" &&
          staleCompacted.snapshotModel === displayIdentity &&
          staleCompacted.snapshotProviderId === providerA &&
          staleCompacted.snapshotModelId === modelA &&
          staleCompacted.measurementProviderId === "" &&
          staleCompacted.measurementModelId === "",
        "identity_collision_compacted_owner_not_stale",
        JSON.stringify(staleCompacted),
      );
      ensure(provider.received === 3, "identity_collision_request_count_mismatch");
      return {
        requestCount: provider.received,
        measuredSwitchSource: staleMeasured.measurementSource,
        measuredSwitchComplete: staleMeasured.accountingComplete,
        measuredSwitchBudget: staleMeasured.nextRequestBudgetTokens,
        measuredSnapshotProviderId: staleMeasured.snapshotProviderId,
        measuredSnapshotModelId: staleMeasured.snapshotModelId,
        compactedSwitchSource: staleCompacted.measurementSource,
        compactedSwitchComplete: staleCompacted.accountingComplete,
        compactedSwitchBudget: staleCompacted.nextRequestBudgetTokens,
        compactedSnapshotProviderId: staleCompacted.snapshotProviderId,
        compactedSnapshotModelId: staleCompacted.snapshotModelId,
      };
    },
  };
}

const SCENARIOS = Object.freeze({
  "text-profiles": textScenario,
  "image-detail": imageScenario,
  "model-switch-unknown": modelSwitchScenario,
  "cache-hit": cacheScenario,
  "tool-turn-incremental": toolScenario,
  "manual-compaction": compactionScenario,
  "config-reconfigure": configReconfigureScenario,
  "post-compaction-switch": postCompactionSwitchScenario,
  "identity-collision": identityCollisionScenario,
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

export async function runContextScenario({
  scenario,
  binaryPath,
  timeoutMs = 20_000,
} = {}) {
  ensure(CONTEXT_SCENARIO_IDS.includes(scenario) && SCENARIOS[scenario], "invalid_scenario");
  ensure(
    typeof binaryPath === "string" && binaryPath.length > 0 &&
      existsSync(binaryPath) && statSync(binaryPath).isFile(),
    "binary_missing",
    "native Core binary must be built before running E02 scenarios",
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
    tempRoot = mkdtempSync(path.join(os.tmpdir(), "moder-e02-"));
    const workspaceRoot = path.join(tempRoot, "workspace");
    const sessionRoot = path.join(tempRoot, "sessions");
    mkdirSync(workspaceRoot, { recursive: true });
    mkdirSync(sessionRoot, { recursive: true });
    mkdirSync(path.join(tempRoot, "xdg-config"), { recursive: true });
    mkdirSync(path.join(tempRoot, "xdg-data"), { recursive: true });
    mkdirSync(path.join(tempRoot, "xdg-cache"), { recursive: true });
    provider = await startContextProvider(definition.script, { probes: definition.probes });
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
      clientInfo: { name: "moder-e02-context-engine", version: "1" },
      workspace: { id: WORKSPACE_ID, root: workspaceRoot.replaceAll("\\", "/") },
    }, { sendOptional: true });
    ensure(initialized?.serverInfo?.name === "moder-core", "invalid_server_info");
    const configured = await client.request("config/providers/set", {
      providers: [{
        id: PROVIDER_ID,
        kind: "openai-compatible",
        baseUrl: provider.baseUrl,
        apiKey: "sk-e02-synthetic-loopback",
        models: MODELS,
      }],
    });
    ensure(
      configured?.applied === true && configured.providers?.includes(PROVIDER_ID),
      "provider_configuration_failed",
    );
    const details = await definition.drive({
      client,
      events,
      provider,
      workspaceRoot,
      timeoutMs,
    });
    ensure(provider.violations.length === 0, "provider_protocol_violation");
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
    failure = error instanceof ContextScenarioError
      ? error
      : new ContextScenarioError(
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
        failure ??= new ContextScenarioError("provider_cleanup_failed");
      }
    }
    if (tempRoot !== null) {
      try {
        rmSync(tempRoot, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
      } catch {
        failure ??= new ContextScenarioError("cleanup_failed");
      }
    }
  }
  if (failure !== null) {
    throw failure;
  }
  ensure(gracefulExit, "shutdown_failed");
  return result;
}
