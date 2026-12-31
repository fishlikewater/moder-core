import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import path from "node:path";
import test from "node:test";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");

function loadPlayground() {
  const script = readFileSync(path.join(ROOT, "docs", "assets", "playground.js"), {
    encoding: "utf8",
  });
  const elements = new Map([
    ["playground-input", { value: "" }],
    ["playground-output", { textContent: "", classList: { toggle() {} } }],
    ["playground-scenario", { value: "", innerHTML: "" }],
  ]);
  const context = {
    document: {
      getElementById: (id) => elements.get(id) ?? null,
      querySelector: () => ({ addEventListener() {} }),
    },
  };
  context.globalThis = context;
  vm.runInNewContext(script, context);
  return context.ModerPlayground;
}

function loadReference() {
  return JSON.parse(
    readFileSync(path.join(ROOT, "docs", "assets", "mbp-reference.generated.json"), {
      encoding: "utf8",
    }),
  );
}

function findExample(reference, fixture, caseName) {
  return [...reference.methods, ...reference.events, ...reference.errors]
    .flatMap((entry) => entry.examples || [])
    .find((example) => example.fixture === fixture && example.case === caseName);
}

test("offline playground runs success, notification, cancel, recovery and fallback scenarios", () => {
  const playground = loadPlayground();
  const reference = loadReference();
  for (const scenarioId of [
    "handshake",
    "conversation",
    "error",
    "cancel-and-recover",
    "capability-fallback",
  ]) {
    const result = playground.runScenario(reference, scenarioId);
    assert.equal(result.ok, true);
    assert.ok(result.stages.length >= 2);
    assert.ok(result.stages.every((stage) => stage.status === "ok"));
  }
  const handshake = playground.runScenario(reference, "handshake");
  assert.equal(
    JSON.stringify(handshake.stages.map((stage) => stage.kind)),
    JSON.stringify(["request", "response", "notification"]),
  );
});

test("offline playground enforces request response order and stage schemas", () => {
  const playground = loadPlayground();
  const reference = loadReference();

  const responseFirst = structuredClone(reference);
  responseFirst.scenarios.find((scenario) => scenario.id === "handshake").steps = [
    responseFirst.scenarios.find((scenario) => scenario.id === "handshake").steps[1],
    responseFirst.scenarios.find((scenario) => scenario.id === "handshake").steps[0],
  ];
  assert.throws(
    () => playground.runScenario(responseFirst, "handshake"),
    /E_SCENARIO_ORDER at \$\.scenarios\.handshake\.steps\[0\]/,
  );

  const notificationBeforeResponse = structuredClone(reference);
  const handshake = notificationBeforeResponse.scenarios.find(
    (scenario) => scenario.id === "handshake",
  );
  handshake.steps = [handshake.steps[0], handshake.steps[2], handshake.steps[1]];
  assert.throws(
    () => playground.runScenario(notificationBeforeResponse, "handshake"),
    /E_SCENARIO_ORDER at \$\.scenarios\.handshake\.steps\[1\]/,
  );

  const invalidEvent = structuredClone(reference);
  findExample(invalidEvent, "events.json", "turn_completed_end_turn").frame.params = {};
  assert.throws(
    () => playground.runScenario(invalidEvent, "conversation"),
    /E_REQUIRED at \$\.scenarios\.conversation\.steps\[9\]\.frame\.params/,
  );
});

test("offline playground reports exact stage paths and error codes", () => {
  const playground = loadPlayground();
  const reference = loadReference();
  const missingResponse = structuredClone(reference);
  findExample(missingResponse, "errors.json", "invalid_params").response = undefined;
  assert.throws(
    () => playground.runScenario(missingResponse, "error"),
    /E_SCENARIO_STAGE_MISSING at \$\.scenarios\.error\.steps\[1\]\.response/,
  );

  const wrongError = structuredClone(reference);
  findExample(wrongError, "errors.json", "invalid_params").response.error.code = -32601;
  assert.throws(
    () => playground.runScenario(wrongError, "error"),
    /E_ERROR_CODE at \$\.scenarios\.error\.steps\[1\]\.response\.error\.code/,
  );
});

test("offline playground rejects sensitive scenario data and has no execution path", () => {
  const script = readFileSync(path.join(ROOT, "docs", "assets", "playground.js"), {
    encoding: "utf8",
  });
  assert.doesNotMatch(script, /\b(?:spawn|exec|shell|process\.env)\b/);
  const playground = loadPlayground();
  const reference = loadReference();
  const unsafe = structuredClone(reference);
  findExample(unsafe, "initialize.json", "initialize_ok").frame.providerOptions = {
    apiKey: "should-not-be-visible",
  };
  assert.throws(
    () => playground.runScenario(unsafe, "handshake"),
    /E_SENSITIVE_FIELD at \$\.scenarios\.handshake\.steps\[0\]\.frame\.providerOptions/,
  );
});
