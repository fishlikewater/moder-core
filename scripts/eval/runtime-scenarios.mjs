import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { createServer } from "node:http";
import os from "node:os";
import path from "node:path";
import { performance } from "node:perf_hooks";

import { ModerClient } from "../../sdk/typescript/dist/src/client.js";
import { createRuntimeTrace, SCENARIO_FAILURE_CODES } from "./runtime-trace.mjs";

export const SCENARIO_SET_VERSION = 1;
export const SCENARIO_IDS = Object.freeze([
  "retry-success",
  "goal-approval-subagent",
  "manual-compaction",
  "cancel-provider",
  "fatal-provider",
]);

export const SENSITIVE_MARKERS = Object.freeze([
  "E01_PRIVATE_INPUT_A1B2C3D4",
  "E01_PRIVATE_UPSTREAM_E5F60718",
  "E01_PRIVATE_TOOL_293A4B5C",
  "E01_PRIVATE_GOAL_6D7E8F90",
  "E01_PRIVATE_BACKGROUND_A1C3E507",
  "E01_PRIVATE_CREDENTIAL_9B8D7F6E",
]);

const [MARK_INPUT, MARK_UPSTREAM, MARK_TOOL, MARK_GOAL, MARK_BACKGROUND, MARK_CREDENTIAL] = SENSITIVE_MARKERS;
const PROVIDER_ID = "e01-loopback";
const MODEL_ID = "e01-scripted-model";
const WORKSPACE_ID = "ws_e01";
const ROOT_SESSION = "sess_e01_root";
const MODEL_BASE = {
  id: "chatcmpl-e01",
  object: "chat.completion.chunk",
  created: 0,
  model: MODEL_ID,
};
const ALLOWED_FILE = `e01-allowed-${MARK_TOOL}.txt`;
const DENIED_FILE = `e01-denied-${MARK_TOOL}.txt`;
const ALLOWED_CONTENT = `synthetic write ${MARK_INPUT}`;
const REPLIES = Object.freeze({
  retry: "E01 retry scenario completed.",
  goalParent: "E01 goal parent completed.",
  goalChild: "E01 synthetic subagent completed.",
  compactionTurn: "E01 compaction history turn completed.",
  compactionSummary: "E01 synthetic compacted summary.",
  cancel: "",
  fatal: "",
});
const USAGE = Object.freeze({
  retry: { inputTokens: 120, outputTokens: 16, cacheReadTokens: 24, cacheWriteTokens: 8 },
  goalParentFirst: { inputTokens: 180, outputTokens: 24, cacheReadTokens: 0, cacheWriteTokens: 0 },
  goalChild: { inputTokens: 90, outputTokens: 12, cacheReadTokens: 0, cacheWriteTokens: 0 },
  goalParentFinal: { inputTokens: 260, outputTokens: 18, cacheReadTokens: 0, cacheWriteTokens: 0 },
  compactionTurn: { inputTokens: 80, outputTokens: 10, cacheReadTokens: 0, cacheWriteTokens: 0 },
  compactionSummary: { inputTokens: 1600, outputTokens: 22, cacheReadTokens: 0, cacheWriteTokens: 0 },
});

function sumUsage(...items) {
  return items.reduce((total, item) => ({
    inputTokens: total.inputTokens + item.inputTokens,
    outputTokens: total.outputTokens + item.outputTokens,
    cacheReadTokens: total.cacheReadTokens + item.cacheReadTokens,
    cacheWriteTokens: total.cacheWriteTokens + item.cacheWriteTokens,
  }), { inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0 });
}

export const SCENARIO_EXPECTATIONS = Object.freeze({
  "retry-success": Object.freeze({
    businessSuccess: true,
    requests: 2,
    modelRequests: 2,
    compactionRequests: 0,
    retries: 1,
    invalidRetries: 0,
    turnsStarted: 1,
    turnsCompleted: 1,
    toolCalls: 0,
    approvals: 0,
    compactions: 0,
    confirmedCompactions: 0,
    tokens: Object.freeze(USAGE.retry),
    providerOutcomes: Object.freeze({ retryable_failure: 1, success: 1 }),
  }),
  "goal-approval-subagent": Object.freeze({
    businessSuccess: true,
    requests: 3,
    modelRequests: 3,
    compactionRequests: 0,
    retries: 0,
    invalidRetries: 0,
    turnsStarted: 2,
    turnsCompleted: 2,
    toolCalls: 3,
    approvals: 3,
    compactions: 0,
    confirmedCompactions: 0,
    tokens: Object.freeze(sumUsage(USAGE.goalParentFirst, USAGE.goalChild, USAGE.goalParentFinal)),
    providerOutcomes: Object.freeze({ success: 3 }),
  }),
  "manual-compaction": Object.freeze({
    businessSuccess: true,
    requests: 2,
    modelRequests: 1,
    compactionRequests: 1,
    retries: 0,
    invalidRetries: 0,
    turnsStarted: 1,
    turnsCompleted: 1,
    toolCalls: 0,
    approvals: 0,
    compactions: 1,
    confirmedCompactions: 1,
    tokens: Object.freeze(sumUsage(USAGE.compactionTurn, USAGE.compactionSummary)),
    providerOutcomes: Object.freeze({ success: 2 }),
  }),
  "cancel-provider": Object.freeze({
    businessSuccess: false,
    requests: 1,
    modelRequests: 1,
    compactionRequests: 0,
    retries: 0,
    invalidRetries: 0,
    turnsStarted: 1,
    turnsCompleted: 1,
    toolCalls: 0,
    approvals: 0,
    compactions: 0,
    confirmedCompactions: 0,
    tokens: null,
    providerOutcomes: Object.freeze({ aborted: 1 }),
  }),
  "fatal-provider": Object.freeze({
    businessSuccess: false,
    requests: 1,
    modelRequests: 1,
    compactionRequests: 0,
    retries: 0,
    invalidRetries: 0,
    turnsStarted: 1,
    turnsCompleted: 1,
    toolCalls: 0,
    approvals: 0,
    compactions: 0,
    confirmedCompactions: 0,
    tokens: null,
    providerOutcomes: Object.freeze({ fatal_failure: 1 }),
  }),
});

const SCENARIO_FAILURE_CODE_SET = new Set(SCENARIO_FAILURE_CODES);

function scenarioFailureCode(code) {
  if (!SCENARIO_FAILURE_CODE_SET.has(code)) {
    throw new TypeError("unknown scenario failure code");
  }
  return code;
}

class ScenarioError extends Error {
  constructor(code) {
    super(scenarioFailureCode(code));
    this.code = code;
  }
}

function asObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value) ? value : null;
}

function textUsage(usage) {
  return {
    prompt_tokens: usage.inputTokens,
    completion_tokens: usage.outputTokens,
    total_tokens: usage.inputTokens + usage.outputTokens,
    prompt_tokens_details: { cached_tokens: usage.cacheReadTokens },
    cache_creation_tokens: usage.cacheWriteTokens,
  };
}

function retryScript() {
  return [
    {
      kind: "http_error",
      status: 500,
      outcome: "retryable_failure",
      roundId: "root-round-1",
      operation: "model",
      region: "root",
      body: { error: { code: "server_error", message: `synthetic upstream failure ${MARK_UPSTREAM}` } },
    },
    {
      kind: "sse",
      roundId: "root-round-1",
      operation: "model",
      region: "root",
      reasoning: `synthetic reasoning ${MARK_INPUT}`,
      text: REPLIES.retry,
      finishReason: "stop",
      usage: USAGE.retry,
    },
  ];
}

function goalScript() {
  return [
    {
      kind: "sse",
      roundId: "root-round-1",
      operation: "model",
      region: "root",
      toolCalls: [
        {
          id: "call_e01_allowed",
          name: "write_file",
          arguments: { path: ALLOWED_FILE, content: ALLOWED_CONTENT },
        },
        {
          id: "call_e01_denied",
          name: "write_file",
          arguments: { path: DENIED_FILE, content: `must not persist ${MARK_TOOL}` },
        },
        {
          id: "call_e01_task",
          name: "task",
          arguments: {
            prompt: `E01 child prompt ${MARK_INPUT}`,
            description: `E01 subagent ${MARK_BACKGROUND}`,
          },
        },
      ],
      finishReason: "tool_calls",
      usage: USAGE.goalParentFirst,
    },
    {
      kind: "sse",
      roundId: "child-round-1",
      operation: "model",
      region: "child",
      reasoning: `synthetic child reasoning ${MARK_BACKGROUND}`,
      text: REPLIES.goalChild,
      finishReason: "stop",
      usage: USAGE.goalChild,
    },
    {
      kind: "sse",
      roundId: "root-round-2",
      operation: "model",
      region: "root",
      text: REPLIES.goalParent,
      finishReason: "stop",
      usage: USAGE.goalParentFinal,
    },
  ];
}

function compactionScript() {
  return [
    {
      kind: "sse",
      roundId: "root-round-1",
      operation: "model",
      region: "root",
      text: REPLIES.compactionTurn,
      finishReason: "stop",
      usage: USAGE.compactionTurn,
    },
    {
      kind: "sse",
      roundId: "compaction-round-1",
      operation: "compaction",
      region: "root",
      text: REPLIES.compactionSummary,
      finishReason: "stop",
      usage: USAGE.compactionSummary,
    },
  ];
}

function cancelScript() {
  return [{
    kind: "hang",
    roundId: "root-round-1",
    operation: "model",
    region: "root",
  }];
}

function fatalScript() {
  return [{
    kind: "http_error",
    status: 429,
    outcome: "fatal_failure",
    roundId: "root-round-1",
    operation: "model",
    region: "root",
    body: {
      error: {
        code: "insufficient_quota",
        message: `synthetic quota exhaustion ${MARK_UPSTREAM}`,
      },
    },
  }];
}

function scriptFor(scenario) {
  if (scenario === "retry-success") {
    return retryScript();
  }
  if (scenario === "goal-approval-subagent") {
    return goalScript();
  }
  if (scenario === "manual-compaction") {
    return compactionScript();
  }
  if (scenario === "cancel-provider") {
    return cancelScript();
  }
  if (scenario === "fatal-provider") {
    return fatalScript();
  }
  throw new ScenarioError("invalid_scenario");
}

function writeJson(res, status, payload) {
  res.writeHead(status, { "content-type": "application/json; charset=utf-8" });
  res.end(`${JSON.stringify(payload)}\n`, "utf8");
}

function writeSse(res, frame) {
  const data = frame === "[DONE]" ? frame : JSON.stringify(frame);
  res.write(`data: ${data}\n\n`, "utf8");
}

function streamSpec(res, spec, settle) {
  res.writeHead(200, {
    "content-type": "text/event-stream; charset=utf-8",
    "cache-control": "no-cache",
  });
  if (typeof spec.reasoning === "string" && spec.reasoning.length > 0) {
    writeSse(res, {
      ...MODEL_BASE,
      choices: [{ index: 0, delta: { reasoning_content: spec.reasoning }, finish_reason: null }],
    });
  }
  if (Array.isArray(spec.toolCalls) && spec.toolCalls.length > 0) {
    writeSse(res, {
      ...MODEL_BASE,
      choices: [{
        index: 0,
        delta: {
          tool_calls: spec.toolCalls.map((call, index) => ({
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
    const cut = Math.max(1, Math.floor(spec.text.length / 2));
    writeSse(res, {
      ...MODEL_BASE,
      choices: [{ index: 0, delta: { content: spec.text.slice(0, cut) }, finish_reason: null }],
    });
    writeSse(res, {
      ...MODEL_BASE,
      choices: [{ index: 0, delta: { content: spec.text.slice(cut) }, finish_reason: null }],
    });
  }
  writeSse(res, {
    ...MODEL_BASE,
    choices: [{ index: 0, delta: {}, finish_reason: spec.finishReason }],
  });
  if (spec.usage) {
    writeSse(res, { ...MODEL_BASE, choices: [], usage: textUsage(spec.usage) });
  }
  writeSse(res, "[DONE]");
  res.end(() => settle("success"));
}

export async function startScenarioProvider(scenario, { onAttempt } = {}) {
  const script = scriptFor(scenario);
  const attempts = [];
  const pending = new Set();
  const violations = [];
  let received = 0;
  let closing = false;

  const notify = (spec, sequence, outcome) => {
    const attempt = {
      sequence,
      roundId: spec.roundId,
      operation: spec.operation,
      region: spec.region,
      outcome,
    };
    attempts.push(attempt);
    if (typeof onAttempt === "function") {
      try {
        onAttempt(attempt);
      } catch {
        violations.push("attempt_callback_failed");
      }
    }
  };

  const server = createServer((req, res) => {
    const pathname = new URL(req.url ?? "/", "http://127.0.0.1").pathname;
    if (req.method !== "POST" || pathname !== "/v1/chat/completions") {
      violations.push("unexpected_provider_route");
      writeJson(res, 404, { error: { code: "not_found", message: "route not found" } });
      req.resume();
      return;
    }
    let bytes = 0;
    let tooLarge = false;
    req.on("data", (chunk) => {
      bytes += chunk.length;
      if (bytes > 8 * 1024 * 1024) {
        tooLarge = true;
      }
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
      const sequence = received;
      received += 1;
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
        notify(spec, sequence, outcome);
      };
      if (spec.kind === "http_error") {
        settle(spec.outcome);
        writeJson(res, spec.status, spec.body);
        return;
      }
      if (spec.kind === "hang") {
        pending.add(res);
        res.on("close", () => {
          if (!closing && !res.writableEnded) {
            settle("aborted");
          }
        });
        return;
      }
      res.on("close", () => {
        if (!closing && !res.writableEnded) {
          settle("aborted");
        }
      });
      streamSpec(res, spec, settle);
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
    throw new ScenarioError("provider_bind_failed");
  }
  return {
    baseUrl: `http://127.0.0.1:${address.port}/v1`,
    attempts,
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
      await new Promise((resolve) => {
        server.close(() => resolve());
      });
    },
  };
}

const EMPTY_ENV_KEYS = [
  "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "http_proxy", "https_proxy", "all_proxy",
  "OPENAI_API_KEY", "ANTHROPIC_API_KEY", "GOOGLE_API_KEY", "GEMINI_API_KEY",
  "AZURE_OPENAI_API_KEY", "AZURE_OPENAI_ENDPOINT", "OPENROUTER_API_KEY",
  "DEEPSEEK_API_KEY", "XAI_API_KEY", "GROQ_API_KEY", "MISTRAL_API_KEY",
  "TOGETHER_API_KEY", "FIREWORKS_API_KEY", "COHERE_API_KEY", "PERPLEXITY_API_KEY",
  "OPENAI_BASE_URL", "ANTHROPIC_BASE_URL", "OPENAI_API_BASE", "OLLAMA_HOST",
  "AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY", "AWS_SESSION_TOKEN",
  "GITHUB_TOKEN", "GH_TOKEN", "MODER_API_KEY", "MODER_PROVIDER_API_KEY",
  "MODER_SANDBOX_FORCE_UNAVAILABLE", "MODER_BWRAP", "MODER_SHELL", "MODER_BASH",
  "MODER_SANDBOX_REQUIRE_AVAILABLE", "MODER_TEST_FAIL_PROCESS_TREE_CLEANUP", "MODER_HOST_ARCH",
];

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

async function waitFor(predicate, code, timeoutMs = 15_000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) {
      return;
    }
    await sleep(5);
  }
  throw new ScenarioError(code);
}

function withTimeout(promise, ms) {
  return new Promise((resolve) => {
    let done = false;
    const timer = setTimeout(() => {
      if (!done) {
        done = true;
        resolve(undefined);
      }
    }, ms);
    promise.then((value) => {
      if (!done) {
        done = true;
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

function messageText(message) {
  const parts = Array.isArray(message?.parts) ? message.parts : [];
  return parts
    .filter((part) => asObject(part)?.type === "text" && typeof part.text === "string")
    .map((part) => part.text)
    .join("");
}

function completedTextFor(events, sessionId, turnId) {
  const event = findEvents(events, "message/completed", (params) => (
    params.sessionId === sessionId && params.turnId === turnId
  )).at(-1);
  return messageText(paramsOf(event).message);
}

function streamedTextFor(events, sessionId, turnId) {
  return findEvents(events, "message/delta", (params) => (
    params.sessionId === sessionId
    && params.turnId === turnId
    && (params.channel ?? "text") === "text"
  )).map((event) => paramsOf(event).delta).join("");
}

function goalStatus(events, status) {
  return findEvents(events, "goal/updated", (params) => (
    params.sessionId === ROOT_SESSION && asObject(params.goal)?.status === status
  )).length > 0;
}

function ensure(condition) {
  if (!condition) {
    throw new ScenarioError("expectation_mismatch");
  }
}

function startTurn(client, trace, sessionId, text) {
  trace.noteHostRequest({ sessionId, method: "turn/start" });
  return client.request("turn/start", { sessionId, input: { text } });
}

async function createSession(client, scenario) {
  const created = await client.request("session/create", {
    workspaceId: WORKSPACE_ID,
    sessionId: ROOT_SESSION,
    title: "E01 runtime baseline",
    titleGenerationEnabled: false,
    model: { providerId: PROVIDER_ID, modelId: MODEL_ID },
    mode: scenario === "goal-approval-subagent" ? "build" : "yolo",
    kind: "root",
    toolPolicy: { denylist: ["shell", "fetch_url", "image_generate"] },
  });
  ensure(created?.session?.sessionId === ROOT_SESSION);
}

async function driveRetry({ client, trace, provider, events, workspaceRoot }) {
  await createSession(client, "retry-success");
  const accepted = await startTurn(client, trace, ROOT_SESSION, `E01 retry prompt ${MARK_INPUT}`);
  const turnId = accepted.turnId;
  await waitFor(() => terminalFor(events, ROOT_SESSION, turnId), "terminal_timeout");
  ensure(provider.received === 2 && provider.attempts.length === 2);
  const terminal = paramsOf(terminalFor(events, ROOT_SESSION, turnId));
  ensure(terminal.stopReason === "end_turn");
  ensure(streamedTextFor(events, ROOT_SESSION, turnId) === REPLIES.retry);
  ensure(completedTextFor(events, ROOT_SESSION, turnId) === REPLIES.retry);
  ensure(provider.attempts[0].outcome === "retryable_failure");
  ensure(provider.attempts[1].outcome === "success");
  ensure(!existsSync(path.join(workspaceRoot, ALLOWED_FILE)));
  return {
    businessSuccess: true,
    expectationMatched: true,
    requiredSignals: [
      "turnStarted", "turnCompleted", "providerAttempts", "retry", "usage", "usageComplete",
      "cacheReadTokens", "cacheWriteTokens", "text", "firstText",
    ],
  };
}

async function driveGoal({ client, trace, provider, events, workspaceRoot }) {
  await createSession(client, "goal-approval-subagent");
  const goalSet = await client.request("goal/set", {
    sessionId: ROOT_SESSION,
    objective: `E01 bounded synthetic goal ${MARK_GOAL}`,
    limits: { maxModelRequests: 3 },
  });
  ensure(goalSet?.goal?.status === "active");

  let approvalCount = 0;
  const approve = async (params) => {
    const payload = asObject(asObject(params)?.payload) ?? {};
    const input = asObject(payload.input) ?? {};
    approvalCount += 1;
    await sleep(5);
    if (payload.tool === "write_file" && input.path === ALLOWED_FILE) {
      return { decision: "allow" };
    }
    if (payload.tool === "task") {
      return { decision: "allow" };
    }
    return { decision: "deny" };
  };

  client.onReverseRequest("host/interaction/request", approve);
  const accepted = await startTurn(
    client,
    trace,
    ROOT_SESSION,
    `E01 goal approval and subagent prompt ${MARK_INPUT}`,
  );
  const rootTurnId = accepted.turnId;
  await waitFor(() => terminalFor(events, ROOT_SESSION, rootTurnId), "terminal_timeout");
  ensure(approvalCount === 3);
  ensure(provider.received === 3 && provider.attempts.length === 3);
  ensure(provider.attempts.every((attempt) => attempt.outcome === "success"));
  const rootTerminal = paramsOf(terminalFor(events, ROOT_SESSION, rootTurnId));
  ensure(rootTerminal.stopReason === "end_turn");
  ensure(streamedTextFor(events, ROOT_SESSION, rootTurnId) === REPLIES.goalParent);
  ensure(completedTextFor(events, ROOT_SESSION, rootTurnId) === REPLIES.goalParent);

  const background = findEvents(events, "background/updated", (params) => (
    params.sessionId === ROOT_SESSION && params.kind === "subagent"
  ));
  const running = background.find((event) => paramsOf(event).status === "running");
  const completed = background.find((event) => paramsOf(event).status === "completed");
  ensure(running && completed);
  const childSessionId = paramsOf(running).id;
  ensure(typeof childSessionId === "string" && childSessionId !== ROOT_SESSION);
  ensure(paramsOf(running).parentTurnId === rootTurnId);
  ensure(paramsOf(running).summary === `E01 subagent ${MARK_BACKGROUND}`);
  ensure(paramsOf(completed).id === childSessionId);
  ensure(paramsOf(completed).parentTurnId === rootTurnId);
  const childStarted = findEvents(events, "turn/started", (params) => params.sessionId === childSessionId).at(-1);
  ensure(childStarted);
  const childTurnId = paramsOf(childStarted).turnId;
  const childTerminal = paramsOf(terminalFor(events, childSessionId, childTurnId));
  ensure(childTerminal.stopReason === "end_turn");
  ensure(completedTextFor(events, childSessionId, childTurnId) === REPLIES.goalChild);

  const toolsStarted = findEvents(events, "tool/started", (params) => (
    params.sessionId === ROOT_SESSION && params.turnId === rootTurnId
  ));
  const toolsCompleted = findEvents(events, "tool/completed", (params) => (
    params.sessionId === ROOT_SESSION && params.turnId === rootTurnId
  ));
  ensure(toolsStarted.length === 3 && toolsCompleted.length === 3);
  const startedByCall = new Map(toolsStarted.map((event) => [paramsOf(event).callId, paramsOf(event).tool]));
  const completedByCall = new Map(toolsCompleted.map((event) => [paramsOf(event).callId, paramsOf(event)]));
  ensure(startedByCall.get("call_e01_allowed") === "write_file" && completedByCall.get("call_e01_allowed")?.ok === true);
  ensure(startedByCall.get("call_e01_denied") === "write_file" && completedByCall.get("call_e01_denied")?.ok === false);
  ensure(startedByCall.get("call_e01_task") === "task" && completedByCall.get("call_e01_task")?.ok === true);
  const resolutions = findEvents(events, "interaction/resolved", (params) => (
    params.sessionId === ROOT_SESSION && params.turnId === rootTurnId
  ));
  ensure(resolutions.length === 3);
  ensure(resolutions.filter((event) => paramsOf(event).decision === "allow").length === 2);
  ensure(resolutions.filter((event) => paramsOf(event).decision === "deny").length === 1);
  ensure(existsSync(path.join(workspaceRoot, ALLOWED_FILE)));
  ensure(readFileSync(path.join(workspaceRoot, ALLOWED_FILE), "utf8") === ALLOWED_CONTENT);
  ensure(!existsSync(path.join(workspaceRoot, DENIED_FILE)));

  await waitFor(() => goalStatus(events, "paused"), "goal_pause_timeout");
  const pausedSession = await client.request("session/get", { sessionId: ROOT_SESSION });
  ensure(pausedSession?.session?.goal?.status === "paused");
  const completedGoal = await client.request("goal/complete", { sessionId: ROOT_SESSION });
  ensure(completedGoal?.goal?.status === "completed");
  await waitFor(() => goalStatus(events, "completed"), "goal_complete_timeout");
  await sleep(50);
  ensure(provider.received === 3);
  return {
    businessSuccess: true,
    expectationMatched: true,
    requiredSignals: [
      "turnStarted", "turnCompleted", "providerAttempts", "text", "firstText",
      "usage", "usageComplete", "tool", "toolCompleted", "approval", "approvalResolved",
      "approvalAllow", "approvalDeny", "goal", "goalPaused", "goalCompleted",
      "subagent", "subagentLinked", "subagentChildTurn",
    ],
  };
}

async function driveCompaction({ client, trace, provider, events }) {
  await createSession(client, "manual-compaction");
  const history = `E01 synthetic history ${MARK_INPUT}. `.repeat(4);
  const accepted = await startTurn(client, trace, ROOT_SESSION, history);
  const turnId = accepted.turnId;
  await waitFor(() => terminalFor(events, ROOT_SESSION, turnId), "terminal_timeout");
  ensure(paramsOf(terminalFor(events, ROOT_SESSION, turnId)).stopReason === "end_turn");
  ensure(provider.received === 1 && provider.attempts.length === 1);

  const compacted = await client.request("session/compact", { sessionId: ROOT_SESSION });
  ensure(compacted?.compacted === true);
  ensure(Number.isSafeInteger(compacted.summarySeq) && compacted.summarySeq > 0);
  await waitFor(() => findEvents(events, "summary", (params) => (
    params.sessionId === ROOT_SESSION && params.seq === compacted.summarySeq
  )).length === 1, "compaction_summary_timeout");
  await waitFor(() => provider.received === 2 && provider.attempts.length === 2, "provider_attempt_timeout");
  ensure(provider.attempts[1].operation === "compaction" && provider.attempts[1].outcome === "success");
  const liveSummary = findEvents(events, "summary", (params) => (
    params.sessionId === ROOT_SESSION && params.seq === compacted.summarySeq
  ));
  ensure(liveSummary.length === 1);
  const replay = await client.readSessionEvents(ROOT_SESSION, 1, 200);
  const stored = replay.events.find((event) => event.seq === compacted.summarySeq);
  ensure(stored?.method === "summary");
  ensure(stored?.data?.summary === REPLIES.compactionSummary);
  ensure(stored?.data?.droppedBeforeSeq === compacted.droppedBeforeSeq);
  ensure(trace.confirmCompaction({ sessionId: ROOT_SESSION, summarySeq: compacted.summarySeq }));
  return {
    businessSuccess: true,
    expectationMatched: true,
    requiredSignals: [
      "turnStarted", "turnCompleted", "providerAttempts", "text", "firstText",
      "usage", "usageComplete", "compaction", "compactionConfirmed",
    ],
  };
}

async function driveCancel({ client, trace, provider, events }) {
  await createSession(client, "cancel-provider");
  const accepted = await startTurn(client, trace, ROOT_SESSION, `E01 cancel prompt ${MARK_INPUT}`);
  const turnId = accepted.turnId;
  await waitFor(() => provider.received === 1, "provider_request_timeout");
  trace.noteHostRequest({ sessionId: ROOT_SESSION, method: "turn/interrupt", turnId });
  const interrupted = await client.interruptTurn(ROOT_SESSION, turnId);
  ensure(interrupted?.interrupted === true || interrupted?.cancelled === true || interrupted?.accepted === true);
  await waitFor(() => terminalFor(events, ROOT_SESSION, turnId), "terminal_timeout");
  ensure(paramsOf(terminalFor(events, ROOT_SESSION, turnId)).stopReason === "cancelled");
  await waitFor(() => provider.attempts.some((attempt) => attempt.outcome === "aborted"), "aborted_attempt_timeout");
  await sleep(50);
  ensure(provider.received === 1 && provider.attempts.length === 1);
  ensure(streamedTextFor(events, ROOT_SESSION, turnId).length === 0);
  return {
    businessSuccess: false,
    expectationMatched: true,
    requiredSignals: [
      "turnStarted", "turnCompleted", "providerAttempts", "cancelledTurn", "cancel", "providerAborted",
    ],
  };
}

async function driveFatal({ client, trace, provider, events }) {
  await createSession(client, "fatal-provider");
  const accepted = await startTurn(client, trace, ROOT_SESSION, `E01 fatal prompt ${MARK_INPUT}`);
  const turnId = accepted.turnId;
  await waitFor(() => terminalFor(events, ROOT_SESSION, turnId), "terminal_timeout");
  const terminal = paramsOf(terminalFor(events, ROOT_SESSION, turnId));
  ensure(terminal.stopReason === "error");
  ensure(terminal.error?.code === "provider_error");
  ensure(provider.received === 1 && provider.attempts.length === 1);
  ensure(provider.attempts[0].outcome === "fatal_failure");
  await sleep(80);
  ensure(provider.received === 1);
  ensure(streamedTextFor(events, ROOT_SESSION, turnId).length === 0);
  return {
    businessSuccess: false,
    expectationMatched: true,
    requiredSignals: [
      "turnStarted", "turnCompleted", "providerAttempts", "providerFailure",
    ],
  };
}

const DRIVERS = Object.freeze({
  "retry-success": driveRetry,
  "goal-approval-subagent": driveGoal,
  "manual-compaction": driveCompaction,
  "cancel-provider": driveCancel,
  "fatal-provider": driveFatal,
});

async function shutdownCore(client, exitState, exitPromise) {
  if (!client) {
    return false;
  }
  if (exitState.value === null && client.transport.isOpen) {
    try {
      await client.request("server/shutdown", {}, { timeoutMs: 3_000 });
    } catch {
      // A closed transport is checked through the observed exit state below.
    }
  }
  let observed = await withTimeout(exitPromise, 5_000);
  if (observed === undefined) {
    try {
      client.transport.close();
    } catch {
      // Cleanup below still reports that the graceful exit was not observed.
    }
    observed = await withTimeout(exitPromise, 2_000);
  }
  try {
    client.close();
  } catch {
    // The transport may already be closed.
  }
  return observed !== undefined
    && observed !== null
    && observed.code === 0
    && observed.signal === null
    && exitState.value !== null;
}

function bindAttempts(trace, attempts, events, rootTurnId) {
  const childStarted = findEvents(events, "turn/started", (params) => params.sessionId !== ROOT_SESSION).at(-1);
  const childParams = paramsOf(childStarted);
  for (const attempt of attempts) {
    if (attempt.operation === "compaction") {
      trace.recordProviderAttempt({
        sessionId: ROOT_SESSION,
        turnId: null,
        roundId: attempt.roundId,
        outcome: attempt.outcome,
        operation: "compaction",
      });
      continue;
    }
    if (attempt.region === "root") {
      if (typeof rootTurnId !== "string" || rootTurnId.length === 0) {
        trace.issue("provider_turn_unbound");
        continue;
      }
      trace.recordProviderAttempt({
        sessionId: ROOT_SESSION,
        turnId: rootTurnId,
        roundId: attempt.roundId,
        outcome: attempt.outcome,
        operation: "model",
      });
      continue;
    }
    if (typeof childParams.sessionId !== "string" || typeof childParams.turnId !== "string") {
      trace.issue("provider_turn_unbound");
      continue;
    }
    trace.recordProviderAttempt({
      sessionId: childParams.sessionId,
      turnId: childParams.turnId,
      roundId: attempt.roundId,
      outcome: attempt.outcome,
      operation: "model",
    });
  }
}

export async function runEvaluationTrial({
  scenario,
  trial = 1,
  launch,
  finalizeMeasurement,
  now = () => performance.now(),
  timeoutMs = 30_000,
} = {}) {
  if (!SCENARIO_IDS.includes(scenario) || !launch || typeof launch.command !== "string") {
    return {
      result: null,
      trace: "",
      failure: scenarioFailureCode("invalid_trial_options"),
      serverInfo: null,
    };
  }
  const trace = createRuntimeTrace({ scenario, trial, now });
  const events = [];
  let tempRoot = null;
  let workspaceRoot = null;
  let sessionRoot = null;
  let provider = null;
  let client = null;
  let rootTurnId = null;
  let failure = null;
  let outcome = { businessSuccess: false, expectationMatched: false, requiredSignals: [] };
  let serverInfo = null;
  let gracefulExit = false;
  let measurement = { peakRssKiB: null, peakRssSource: "unavailable" };
  let unsubscribers = [];
  const exitState = { value: null };
  let exitPromise = Promise.resolve(null);
  let resolveExit = () => {};

  try {
    tempRoot = mkdtempSync(path.join(os.tmpdir(), "moder-e01-"));
    workspaceRoot = path.join(tempRoot, "workspace");
    sessionRoot = path.join(tempRoot, "sessions");
    mkdirSync(workspaceRoot, { recursive: true });
    mkdirSync(sessionRoot, { recursive: true });
    mkdirSync(path.join(tempRoot, "xdg-config"), { recursive: true });
    mkdirSync(path.join(tempRoot, "xdg-data"), { recursive: true });
    mkdirSync(path.join(tempRoot, "xdg-cache"), { recursive: true });
    provider = await startScenarioProvider(scenario);
    client = new ModerClient({
      command: launch.command,
      args: launch.args,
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
    unsubscribers.push(client.onEvent((frame) => {
      events.push(frame);
      trace.observeEvent(frame);
    }));
    client.start();
    const initialized = await client.initialize({
      protocolVersion: "mbp/1",
      clientInfo: { name: "moder-e01-runtime-baseline", version: "1" },
      workspace: { id: WORKSPACE_ID, root: workspaceRoot.replaceAll("\\", "/") },
      capabilities: { hostInteractions: true, capabilityDiscovery: true },
    }, { sendOptional: true });
    const info = asObject(initialized?.serverInfo);
    if (!info) {
      throw new ScenarioError("invalid_server_info");
    }
    serverInfo = {
      name: typeof info.name === "string" ? info.name : "",
      version: typeof info.version === "string" ? info.version : "",
      platform: typeof info.platform === "string" ? info.platform : "",
      arch: typeof info.arch === "string" ? info.arch : "",
    };
    const configured = await client.request("config/providers/set", {
      providers: [{
        id: PROVIDER_ID,
        kind: "openai-compatible",
        baseUrl: provider.baseUrl,
        apiKey: `sk-e01-${MARK_CREDENTIAL}`,
        models: [{
          id: MODEL_ID,
          contextWindow: 4096,
          maxOutput: 512,
          capabilities: ["text", "tools"],
        }],
      }],
    });
    if (configured?.applied !== true || !configured.providers?.includes(PROVIDER_ID)) {
      throw new ScenarioError("provider_configuration_failed");
    }
    outcome = await DRIVERS[scenario]({ client, trace, provider, events, workspaceRoot });
    if (provider.violations.length > 0) {
      throw new ScenarioError("provider_protocol_violation");
    }
    const acceptedEvents = findEvents(events, "turn/started", (params) => params.sessionId === ROOT_SESSION);
    rootTurnId = paramsOf(acceptedEvents.at(-1)).turnId ?? null;
  } catch (error) {
    failure = error instanceof ScenarioError
      ? scenarioFailureCode(error.code)
      : scenarioFailureCode("scenario_execution_failed");
    if (rootTurnId === null) {
      const acceptedEvents = findEvents(events, "turn/started", (params) => params.sessionId === ROOT_SESSION);
      rootTurnId = paramsOf(acceptedEvents.at(-1)).turnId ?? null;
    }
    outcome = { businessSuccess: false, expectationMatched: false, requiredSignals: [] };
  } finally {
    for (const unsubscribe of unsubscribers) {
      try {
        unsubscribe();
      } catch {
        // Observer cleanup is best effort.
      }
    }
    unsubscribers = [];
    gracefulExit = await shutdownCore(client, exitState, exitPromise);
    if (provider) {
      try {
        await provider.close();
      } catch {
        failure ??= scenarioFailureCode("provider_cleanup_failed");
      }
    }
    if (typeof finalizeMeasurement === "function") {
      try {
        const observed = await finalizeMeasurement({ gracefulExit });
        if (observed && typeof observed === "object") {
          measurement = observed;
        }
      } catch {
        measurement = { peakRssKiB: null, peakRssSource: "unavailable" };
        failure ??= scenarioFailureCode("measurement_failed");
      }
    }
    if (tempRoot !== null) {
      try {
        rmSync(tempRoot, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
      } catch {
        failure ??= scenarioFailureCode("cleanup_failed");
      }
    }
  }
  if (!gracefulExit && failure === null) {
    failure = scenarioFailureCode("shutdown_failed");
  }
  if (failure !== null) {
    outcome = { businessSuccess: false, expectationMatched: false, requiredSignals: [] };
    trace.issue(failure);
  }
  if (provider) {
    bindAttempts(trace, provider.attempts, events, rootTurnId);
  }
  const result = trace.finish({
    businessSuccess: outcome.businessSuccess === true,
    expectationMatched: outcome.expectationMatched === true,
    requiredSignals: outcome.requiredSignals,
    peakRssKiB: measurement.peakRssKiB ?? null,
    peakRssSource: measurement.peakRssSource ?? "unavailable",
  });
  return {
    result,
    trace: trace.serializeTrace(),
    failure,
    serverInfo,
  };
}
