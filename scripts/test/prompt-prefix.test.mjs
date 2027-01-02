import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import {
  PROMPT_SCENARIO_IDS,
  runPromptScenario,
} from "../eval/prompt-prefix-scenarios.mjs";

const REPOSITORY_ROOT = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "..",
  "..",
);
const PLATFORM_DIRECTORY = `${process.platform}-${process.arch}`;
const BINARY_NAME = process.platform === "win32" ? "moder-core.exe" : "moder-core";
const DIST_DIRECTORY = path.join(REPOSITORY_ROOT, "dist", PLATFORM_DIRECTORY);
const DIST_BINARY = path.join(DIST_DIRECTORY, BINARY_NAME);
const DIST_MANIFEST = path.join(DIST_DIRECTORY, "manifest.json");
const PARTITION_IDS = [
  "core",
  "invariants",
  "workspace",
  "skills",
  "tools",
  "host_context",
];
const PLAN_KEYS = [
  "version",
  "stablePrefixDigest",
  "dynamicDigest",
  "partitions",
  "cache",
  "changeReasons",
];

function requireNativeBinary() {
  assert.equal(existsSync(DIST_BINARY), true, "native dist binary must be built first");
}

function requireScenarioRuntime(result, scenario) {
  assert.equal(result.ok, true);
  assert.equal(result.scenario, scenario);
  assert.equal(result.serverInfo.name, "moder-core");
  assert.equal(result.serverInfo.version, "0.1.11");
  assert.equal(result.serverInfo.platform, process.platform);
  assert.equal(["x64", "arm64"].includes(result.serverInfo.arch), true);
}

function assertPlanEnvelope(plan, label) {
  assert.deepEqual(Object.keys(plan).sort(), [...PLAN_KEYS].sort(), `${label} root keys`);
  assert.equal(plan.version, 1, `${label} version`);
  assert.deepEqual(
    plan.partitions.map((partition) => partition.id),
    PARTITION_IDS,
    `${label} partition ids`,
  );
  assert.equal(plan.dynamicDigest, plan.partitions[5].digest, `${label} dynamic digest`);
}

function assertSessionMatchesPlan(plan, sessionPlan, label) {
  assertPlanEnvelope(sessionPlan, `${label}.session`);
  assert.deepEqual(sessionPlan, plan, `${label} session/get must match usage/updated`);
}

function assertSortedToolNames(toolNames, label) {
  assert.equal(toolNames.length > 0, true, `${label} must advertise tools`);
  assert.deepEqual(toolNames, [...toolNames].sort(), `${label} tools must be canonical`);
}

async function run(scenario) {
  requireNativeBinary();
  return runPromptScenario({
    scenario,
    binaryPath: DIST_BINARY,
    timeoutMs: 30_000,
  });
}

test("prompt prefix fails instead of skipping when the native binary is missing", async () => {
  const missing = path.join(REPOSITORY_ROOT, "_build", "missing-e03", BINARY_NAME);
  assert.equal(existsSync(missing), false);
  await assert.rejects(
    () => runPromptScenario({
      scenario: "stable-repeat",
      binaryPath: missing,
    }),
    (error) => error?.code === "binary_missing",
  );
});

test("prompt prefix native scenarios require the built manifest contract", () => {
  requireNativeBinary();
  assert.equal(existsSync(DIST_MANIFEST), true, "dist manifest must be built first");
  const manifest = JSON.parse(readFileSync(DIST_MANIFEST, { encoding: "utf8" }));
  assert.equal(manifest.version, "0.1.11");
  assert.equal(manifest.mbpVersion, "mbp/1");
  assert.equal(manifest.platform, PLATFORM_DIRECTORY);
});

test("stable repeat keeps the same prefix and empty reasons", { timeout: 60_000 }, async () => {
  const scenario = "stable-repeat";
  const result = await run(scenario);
  requireScenarioRuntime(result, scenario);
  const { requestCount, requests, turns } = result.details;
  assert.equal(requestCount, 2);
  assert.equal(requests.length, 2);
  assert.equal(requests.every((request) => request.protocol === "chat"), true);
  assert.equal(requests.every((request) => request.promptCacheKey === null), true);
  assert.equal(requests[0].systemText, requests[1].systemText);
  assertSortedToolNames(requests[0].toolNames, "stable-repeat.request0");
  assert.deepEqual(requests[0].toolNames, requests[1].toolNames);
  const first = turns[0].plan;
  const second = turns[1].plan;
  assertPlanEnvelope(first, "stable-repeat.first");
  assertPlanEnvelope(second, "stable-repeat.second");
  assert.deepEqual(first.changeReasons, ["baseline"]);
  assert.deepEqual(second.changeReasons, []);
  assert.equal(second.stablePrefixDigest, first.stablePrefixDigest);
  assert.equal(second.dynamicDigest, first.dynamicDigest);
  assert.deepEqual(second.partitions, first.partitions);
  assertSessionMatchesPlan(first, turns[0].sessionPlan, "stable-repeat.first");
  assertSessionMatchesPlan(second, turns[1].sessionPlan, "stable-repeat.second");
});

test("host context changes only the dynamic partition", { timeout: 60_000 }, async () => {
  const scenario = "host-context-change";
  const result = await run(scenario);
  requireScenarioRuntime(result, scenario);
  const { requestCount, requests, plans, sessionPlans } = result.details;
  assert.equal(requestCount, 2);
  assert.equal(requests[0].systemText.includes("E03_HOST_INSTRUCTIONS_V1"), true);
  assert.equal(requests[0].systemText.includes("E03_HOST_INSTRUCTIONS_V2"), false);
  assert.equal(requests[1].systemText.includes("E03_HOST_INSTRUCTIONS_V1"), false);
  assert.equal(requests[1].systemText.includes("E03_HOST_INSTRUCTIONS_V2"), true);
  assert.deepEqual(requests[0].toolNames, requests[1].toolNames);
  assert.deepEqual(plans[0].changeReasons, ["baseline"]);
  assert.deepEqual(plans[1].changeReasons, ["host_context"]);
  assert.equal(plans[1].stablePrefixDigest, plans[0].stablePrefixDigest);
  assert.deepEqual(plans[1].partitions.slice(0, 5), plans[0].partitions.slice(0, 5));
  assert.notEqual(plans[1].dynamicDigest, plans[0].dynamicDigest);
  assert.equal(plans[1].dynamicDigest, plans[1].partitions[5].digest);
  assert.deepEqual(plans[1].cache, plans[0].cache);
  for (let index = 0; index < plans.length; index += 1) {
    assertSessionMatchesPlan(plans[index], sessionPlans[index], `host-context-change.${index}`);
  }
});

test("core override changes only the core partition", { timeout: 60_000 }, async () => {
  const scenario = "core-override";
  const result = await run(scenario);
  requireScenarioRuntime(result, scenario);
  const { requestCount, requests, plans, sessionPlans } = result.details;
  assert.equal(requestCount, 2);
  assert.equal(requests[0].systemText.startsWith("You are Moder"), true);
  assert.equal(requests[0].systemText.includes("E03_CORE_OVERRIDE_PROMPT"), false);
  assert.equal(requests[1].systemText.startsWith("E03_CORE_OVERRIDE_PROMPT"), true);
  assert.equal(requests[1].systemText.includes("You are Moder, an embeddable"), false);
  assert.equal(requests[1].systemText.includes("General safety constraints"), true);
  assert.equal(requests[1].systemText.includes("Instruction priority and trust boundaries"), true);
  assert.equal(requests[1].systemText.includes("E03_CORE_HOST_CONSTANT"), true);
  assert.deepEqual(requests[0].toolNames, requests[1].toolNames);
  assert.deepEqual(plans[0].changeReasons, ["baseline"]);
  assert.deepEqual(plans[1].changeReasons, ["core"]);
  assert.notEqual(plans[1].partitions[0].digest, plans[0].partitions[0].digest);
  assert.deepEqual(plans[1].partitions.slice(1), plans[0].partitions.slice(1));
  assert.notEqual(plans[1].stablePrefixDigest, plans[0].stablePrefixDigest);
  assert.equal(plans[1].dynamicDigest, plans[0].dynamicDigest);
  assert.deepEqual(plans[1].cache, plans[0].cache);
  for (let index = 0; index < plans.length; index += 1) {
    assertSessionMatchesPlan(plans[index], sessionPlans[index], `core-override.${index}`);
  }
});

test("workspace and skills changes report their own partitions", { timeout: 60_000 }, async () => {
  const scenario = "workspace-skills-change";
  const result = await run(scenario);
  requireScenarioRuntime(result, scenario);
  const { requestCount, requests, plans, sessionPlans } = result.details;
  assert.equal(requestCount, 3);
  assert.equal(requests[0].systemText.includes("E03_WORKSPACE_RULE_V1"), true);
  assert.equal(requests[0].systemText.includes("E03_WORKSPACE_RULE_V2"), false);
  assert.equal(requests[0].systemText.includes("E03_AUDIT_SKILL_MARKER"), false);
  assert.equal(requests[1].systemText.includes("E03_WORKSPACE_RULE_V1"), false);
  assert.equal(requests[1].systemText.includes("E03_WORKSPACE_RULE_V2"), true);
  assert.equal(requests[1].systemText.includes("E03_AUDIT_SKILL_MARKER"), false);
  assert.equal(requests[2].systemText.includes("E03_WORKSPACE_RULE_V2"), true);
  assert.equal(requests[2].systemText.includes("E03_AUDIT_SKILL_MARKER"), true);
  assert.equal(requests[1].toolNames.includes("Skill"), false);
  assert.equal(requests[2].toolNames.includes("Skill"), true);
  assert.deepEqual(plans[0].changeReasons, ["baseline"]);
  assert.deepEqual(plans[1].changeReasons, ["workspace"]);
  assert.notEqual(plans[1].partitions[2].digest, plans[0].partitions[2].digest);
  for (const index of [0, 1, 3, 4, 5]) {
    assert.equal(plans[1].partitions[index].digest, plans[0].partitions[index].digest);
  }
  assert.equal(plans[1].dynamicDigest, plans[0].dynamicDigest);
  assert.deepEqual(plans[2].changeReasons, ["skills", "tools"]);
  assert.notEqual(plans[2].partitions[3].digest, plans[1].partitions[3].digest);
  assert.notEqual(plans[2].partitions[4].digest, plans[1].partitions[4].digest);
  for (const index of [0, 1, 2, 5]) {
    assert.equal(plans[2].partitions[index].digest, plans[1].partitions[index].digest);
  }
  assert.equal(plans[2].dynamicDigest, plans[1].dynamicDigest);
  for (let index = 0; index < plans.length; index += 1) {
    assertSessionMatchesPlan(plans[index], sessionPlans[index], `workspace-skills-change.${index}`);
  }
});

test("host tool order does not change wire order or tools digest", { timeout: 60_000 }, async () => {
  const scenario = "host-tool-order";
  const result = await run(scenario);
  requireScenarioRuntime(result, scenario);
  const { requestCount, requests, hostToolListCalls, hostToolNames, plans, sessionPlans } = result.details;
  assert.equal(requestCount, 2);
  assert.equal(hostToolListCalls, 2);
  assert.equal(hostToolNames.length, 2);
  assert.equal(hostToolNames[0] < hostToolNames[1], true);
  for (const request of requests) {
    assertSortedToolNames(request.toolNames, `host-tool-order.${request.sequence}`);
    assert.equal(request.toolNames.includes(hostToolNames[0]), true);
    assert.equal(request.toolNames.includes(hostToolNames[1]), true);
  }
  assert.deepEqual(requests[0].toolNames, requests[1].toolNames);
  assert.deepEqual(plans[0].changeReasons, ["baseline"]);
  assert.deepEqual(plans[1].changeReasons, []);
  assert.equal(plans[1].stablePrefixDigest, plans[0].stablePrefixDigest);
  assert.equal(plans[1].dynamicDigest, plans[0].dynamicDigest);
  assert.deepEqual(plans[1].partitions, plans[0].partitions);
  for (let index = 0; index < plans.length; index += 1) {
    assertSessionMatchesPlan(plans[index], sessionPlans[index], `host-tool-order.${index}`);
  }
});

test("cache wire matches the protocol and rejection stays pre-wire", { timeout: 60_000 }, async () => {
  const scenario = "cache-protocols";
  const result = await run(scenario);
  requireScenarioRuntime(result, scenario);
  const {
    requestCount,
    requests,
    chatAuto,
    chatDisabled,
    chatOmitted,
    responsesAuto,
    responsesDisabled,
    responsesOmitted,
    anthropicBaseline,
    anthropicAutoRejected,
    anthropicDisabledRejected,
    anthropicTextAutoRejected,
    anthropicTextDisabledRejected,
  } = result.details;
  assert.equal(requestCount, 7);
  assert.deepEqual(
    requests.map((request) => request.protocol),
    ["chat", "chat", "chat", "responses", "responses", "responses", "anthropic"],
  );
  assert.deepEqual(
    requests.map((request) => request.promptCacheKey),
    ["moder", null, null, "moder", null, null, null],
  );
  const cases = [
    [chatAuto, "openai-compatible", "auto", true, "prompt-cache-key", "moder"],
    [chatDisabled, "openai-compatible", "disabled", true, "none", ""],
    [chatOmitted, "openai-compatible", "omitted", true, "none", ""],
    [responsesAuto, "openai-responses", "auto", true, "prompt-cache-key", "moder"],
    [responsesDisabled, "openai-responses", "disabled", true, "none", ""],
    [responsesOmitted, "openai-responses", "omitted", true, "none", ""],
    [anthropicBaseline, "anthropic", "omitted", false, "none", ""],
  ];
  for (const [entry, providerKind, requested, optionSupported, wire, key] of cases) {
    const expected = { providerKind, optionSupported, requested, wire, key };
    assert.deepEqual(entry.plan.cache, expected);
    assert.deepEqual(entry.sessionPlan.cache, expected);
    assertSessionMatchesPlan(entry.plan, entry.sessionPlan, `cache-protocols.${providerKind}.${requested}`);
  }
  for (const [rejection, requested] of [
    [anthropicAutoRejected, "auto"],
    [anthropicDisabledRejected, "disabled"],
  ]) {
    assert.equal(rejection.stopReason, "error");
    assert.equal(rejection.providerCode, "unsupported_promptCache");
    assert.equal(rejection.requestsAdded, 0);
    assert.deepEqual(rejection.sessionPlan.cache, {
      providerKind: "anthropic",
      optionSupported: false,
      requested,
      wire: "none",
      key: "",
    });
    assert.deepEqual(rejection.sessionPlan.changeReasons, ["cache"]);
    assertPlanEnvelope(rejection.sessionPlan, `cache-protocols.rejected.${requested}`);
    assert.equal(rejection.sessionPlan.stablePrefixDigest, anthropicBaseline.plan.stablePrefixDigest);
  }
  for (const [rejection, requested, reasons] of [
    [anthropicTextAutoRejected, "auto", ["baseline"]],
    [anthropicTextDisabledRejected, "disabled", ["cache"]],
  ]) {
    assert.equal(rejection.stopReason, "error");
    assert.equal(rejection.providerCode, "unsupported_promptCache");
    assert.equal(rejection.requestsAdded, 0);
    assert.deepEqual(rejection.sessionPlan.cache, {
      providerKind: "anthropic",
      optionSupported: false,
      requested,
      wire: "none",
      key: "",
    });
    assert.deepEqual(rejection.sessionPlan.changeReasons, reasons);
    assertPlanEnvelope(rejection.sessionPlan, `cache-protocols.text-only.${requested}`);
  }
});

test("cache usage is reported without a hit rate", { timeout: 60_000 }, async () => {
  const scenario = "cache-usage";
  const result = await run(scenario);
  requireScenarioRuntime(result, scenario);
  const {
    requestCount,
    requests,
    plan,
    sessionPlan,
    usage,
    sessionUsage,
    context,
    sessionContext,
  } = result.details;
  assert.equal(requestCount, 1);
  assert.equal(requests[0].promptCacheKey, "moder");
  assert.deepEqual(usage, {
    inputTokens: 1000,
    outputTokens: 20,
    cacheReadTokens: 250,
    cacheWriteTokens: 40,
    totalTokens: 1020,
  });
  assert.deepEqual(sessionUsage, usage);
  assert.equal(context.cacheReadTokens, 250);
  assert.equal(context.cacheWriteTokens, 40);
  assert.equal(context.source, "provider-usage");
  assert.equal(context.measurementSource, "provider-usage");
  assert.equal(context.accountingComplete, true);
  assert.equal(context.usedTokens >= usage.inputTokens, true);
  assert.notEqual(context.usedTokens, usage.inputTokens - usage.cacheReadTokens);
  assert.equal(sessionContext.cacheReadTokens, context.cacheReadTokens);
  assert.equal(sessionContext.cacheWriteTokens, context.cacheWriteTokens);
  assert.equal(sessionContext.usedTokens, context.usedTokens);
  assert.equal(sessionContext.source, context.source);
  assert.deepEqual(plan.changeReasons, ["baseline"]);
  assert.deepEqual(plan.cache, {
    providerKind: "openai-compatible",
    optionSupported: true,
    requested: "auto",
    wire: "prompt-cache-key",
    key: "moder",
  });
  for (const forbidden of ["hitRate", "hitRatio", "cacheHitRate", "savings", "savedTokens"]) {
    assert.equal(Object.hasOwn(plan, forbidden), false);
    assert.equal(Object.hasOwn(plan.cache, forbidden), false);
  }
  assertSessionMatchesPlan(plan, sessionPlan, "cache-usage");
});

test("prompt prefix exports exactly the seven native scenarios", () => {
  assert.deepEqual(PROMPT_SCENARIO_IDS, [
    "stable-repeat",
    "host-context-change",
    "core-override",
    "workspace-skills-change",
    "host-tool-order",
    "cache-protocols",
    "cache-usage",
  ]);
});
