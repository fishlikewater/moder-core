import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import path from "node:path";
import test from "node:test";
import vm from "node:vm";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");

function loadPlayground(fetchReference) {
  const script = readFileSync(path.join(ROOT, "docs", "assets", "playground.js"), {
    encoding: "utf8",
  });
  const scenarioSelect = {
    value: "",
    set innerHTML(markup) {
      this.value = "";
      this.options = [...markup.matchAll(/<option value="([^"]*)">/g)].map(
        (option) => option[1],
      );
    },
    replaceChildren(...options) {
      this.value = options[0]?.value ?? "";
      this.options = options.map((option) => option.value);
    },
  };
  const elements = new Map([
    ["playground-input", { value: "" }],
    ["playground-output", { textContent: "", classList: { toggle() {} } }],
    ["playground-scenario", scenarioSelect],
  ]);
  const clicks = new Map();
  const context = {
    document: {
      getElementById: (id) => elements.get(id) ?? null,
      querySelector: (selector) => ({
        addEventListener(event, callback) {
          if (event === "click") {
            clicks.set(selector, callback);
          }
        },
      }),
    },
    fetch: fetchReference,
    Option: class {
      constructor(title, value) {
        this.text = title;
        this.value = value;
      }
    },
  };
  context.globalThis = context;
  vm.runInNewContext(script, context);
  return {
    ...context.ModerPlayground,
    scenarioSelect,
    output: elements.get("playground-output"),
    click: (action) => clicks.get(`[data-playground-${action}]`)(),
  };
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

test("Playground buttons run selected scenarios without resetting the choice", async () => {
  const reference = loadReference();
  let fetchCount = 0;
  const playground = loadPlayground(async (url) => {
    assert.equal(url, "assets/mbp-reference.generated.json");
    fetchCount += 1;
    return { ok: true, json: async () => reference };
  });
  await playground.click("load");
  assert.match(playground.output.textContent, /已加载本地 fixture/);
  assert.deepEqual(playground.scenarioSelect.options, [
    "", ...reference.scenarios.map((scenario) => scenario.id),
  ]);

  for (const scenario of reference.scenarios) {
    playground.scenarioSelect.value = scenario.id;
    await playground.click("scenario");
    assert.ok(playground.output.textContent.startsWith(`离线场景通过：${scenario.title}\n`));
    assert.match(playground.output.textContent, /\[1\] request/);
    assert.equal(playground.scenarioSelect.value, scenario.id);
  }
  const selection = playground.scenarioSelect.value;
  await playground.click("run");
  assert.match(playground.output.textContent, /离线协议校验通过/);
  assert.equal(playground.scenarioSelect.value, selection);
  assert.equal(fetchCount, 1);
});

test("Playground can recover if the local snapshot fails to load", async () => {
  const reference = loadReference();
  let fetchCount = 0;
  const playground = loadPlayground(async () => {
    fetchCount += 1;
    return fetchCount === 1
      ? { ok: false, status: 503 }
      : { ok: true, json: async () => reference };
  });
  await new Promise((resolve) => setImmediate(resolve));
  assert.match(playground.output.textContent, /协议快照加载失败（HTTP 503）/);
  await playground.click("scenario");
  assert.match(playground.output.textContent, /请先选择离线场景/);
  assert.ok(playground.scenarioSelect.options.includes("handshake"));
  playground.scenarioSelect.value = "handshake";
  await playground.click("scenario");
  assert.match(playground.output.textContent, /离线场景通过/);
  assert.equal(fetchCount, 2);
});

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

test("offline playground enforces array, dictionary and dependent constraints", () => {
  const playground = loadPlayground();
  const reference = loadReference();
  const validate = (method, params) =>
    playground.validateFrame({ jsonrpc: "2.0", id: 1, method, params }, reference);
  const provider = {
    id: "provider-a",
    kind: "openai-compatible",
    baseUrl: "local-provider",
    models: [{ id: "model-a", capabilities: ["text", "text"] }],
  };
  assert.throws(
    () => validate("config/providers/set", { providers: [provider] }),
    /E_UNIQUE_ITEMS at \$\.params\.providers\[0\]\.models\[0\]\.capabilities\[1\]/,
  );
  assert.throws(
    () =>
      validate("config/providers/set", {
        providers: [{
          ...provider,
          models: [{ id: "model-a", capabilities: ["text"] }],
          mediaModels: [],
        }],
      }),
    /E_MIN_ITEMS at \$\.params\.providers\[0\]\.mediaModels/,
  );
  const input = { artifactPath: "artifacts/input.png" };
  assert.throws(
    () => validate("media/generate", {
      sessionId: "session-a",
      prompt: "draw",
      inputs: Array.from({ length: 5 }, () => ({ ...input })),
    }),
    /E_MAX_ITEMS at \$\.params\.inputs/,
  );
  assert.throws(
    () => validate("goal/update", { sessionId: "session-a", limits: { customLimit: "5" } }),
    /E_TYPE at \$\.params\.limits\.customLimit/,
  );
  assert.throws(
    () => validate("goal/update", { sessionId: "session-a", limits: { customLimit: 0 } }),
    /E_MINIMUM at \$\.params\.limits\.customLimit/,
  );
  assert.throws(
    () => validate("goal/update", { sessionId: "session-a", limits: { customLimit: 1.5 } }),
    /E_TYPE at \$\.params\.limits\.customLimit/,
  );
  assert.doesNotThrow(() =>
    validate("goal/update", { sessionId: "session-a", limits: { customLimit: 5 } }),
  );

  const invalidDependency = structuredClone(reference);
  const handshake = invalidDependency.scenarios.find((scenario) => scenario.id === "handshake");
  handshake.steps.push({
    fixture: "events.json",
    case: "usage_updated",
    kind: "notification",
    part: "frame",
  });
  const usageFrame = findExample(invalidDependency, "events.json", "usage_updated").frame;
  delete usageFrame.params.turnUsage;
  assert.throws(
    () => playground.runScenario(invalidDependency, "handshake"),
    /E_DEPENDENT_REQUIRED at \$\.scenarios\.handshake\.steps\[3\]\.frame\.params\.turnUsage/,
  );
  delete usageFrame.params.turnId;
  assert.doesNotThrow(() => playground.runScenario(invalidDependency, "handshake"));
});

test("offline playground enforces oneOf exactly-one and Unicode code point lengths", () => {
  const playground = loadPlayground();
  const reference = loadReference();
  const probeReference = (paramsSchema) => ({
    frameSchemas: { request: true },
    methods: [{ name: "probe", paramsSchema, examples: [] }],
  });
  const probeFrame = (params) => ({
    jsonrpc: "2.0",
    id: 1,
    method: "probe",
    params,
  });
  const oneOf = probeReference({
    oneOf: [
      { type: "object", required: ["a"] },
      { type: "object", required: ["b"] },
    ],
  });
  assert.equal(playground.validateFrame(probeFrame({ a: 1 }), oneOf).method.name, "probe");
  assert.throws(
    () => playground.validateFrame(probeFrame({ a: 1, b: 2 }), oneOf),
    /E_SCHEMA at \$\.params/,
  );
  assert.throws(
    () => playground.validateFrame(probeFrame({}), oneOf),
    /E_SCHEMA at \$\.params/,
  );

  const anyOf = probeReference({
    anyOf: [
      { type: "object", required: ["a"] },
      { type: "object", required: ["b"] },
    ],
  });
  assert.equal(
    playground.validateFrame(probeFrame({ a: 1, b: 2 }), anyOf).method.name,
    "probe",
  );
  assert.equal(playground.validateFrame(probeFrame({ b: 2 }), anyOf).method.name, "probe");
  assert.throws(
    () => playground.validateFrame(probeFrame({}), anyOf),
    /E_SCHEMA at \$\.params/,
  );

  const validate = (method, params) =>
    playground.validateFrame({ jsonrpc: "2.0", id: 1, method, params }, reference);
  const emoji = "😀";
  assert.doesNotThrow(() =>
    validate("media/generate", {
      sessionId: "session-a",
      prompt: emoji.repeat(8001),
    }),
  );
  assert.throws(
    () =>
      validate("media/generate", {
        sessionId: "session-a",
        prompt: emoji.repeat(16001),
      }),
    /E_MAX_LENGTH at \$\.params\.prompt/,
  );
  const exactLength = probeReference({ type: "string", minLength: 2, maxLength: 2 });
  assert.equal(
    playground.validateFrame(probeFrame(emoji.repeat(2)), exactLength).method.name,
    "probe",
  );
  assert.throws(
    () => playground.validateFrame(probeFrame(emoji.repeat(3)), exactLength),
    /E_MAX_LENGTH at \$\.params/,
  );
  assert.throws(
    () => playground.validateFrame(probeFrame(emoji), exactLength),
    /E_MIN_LENGTH at \$\.params/,
  );

  for (const value of [
    "\u000B",
    "\u000C",
    "\u0085",
    "\u00A0",
    "\u1680",
    "\u2000",
    "\u2001",
    "\u2002",
    "\u2003",
    "\u2004",
    "\u2005",
    "\u2006",
    "\u2007",
    "\u2008",
    "\u2009",
    "\u200A",
    "\u2028",
    "\u2029",
    "\u202F",
    "\u205F",
    "\u3000",
    "\uFEFF",
    " \t\u00A0\r\n ",
  ]) {
    const label =
      [...value].length === 1
        ? `U+${value.codePointAt(0).toString(16).toUpperCase().padStart(4, "0")}`
        : "mixed";
    assert.doesNotThrow(
      () => validate("capabilities/get", { name: "tools", sessionId: value }),
      `sessionId ${label}`,
    );
    assert.doesNotThrow(
      () =>
        validate("capabilities/get", {
          name: "tools",
          model: { providerId: value, modelId: value },
        }),
      `providerId/modelId ${label}`,
    );
  }
  for (const blank of ["", " ", "\t", "\n", "\r", " \t\r\n "]) {
    const label = JSON.stringify(blank);
    assert.throws(
      () => validate("capabilities/get", { name: "tools", sessionId: blank }),
      /E_PATTERN at \$\.params\.sessionId/,
      `sessionId ${label}`,
    );
    assert.throws(
      () =>
        validate("capabilities/get", {
          name: "tools",
          model: { providerId: blank, modelId: "m1" },
        }),
      /E_PATTERN at \$\.params\.model\.providerId/,
      `providerId ${label}`,
    );
    assert.throws(
      () =>
        validate("capabilities/get", {
          name: "tools",
          model: { providerId: "p1", modelId: blank },
        }),
      /E_PATTERN at \$\.params\.model\.modelId/,
      `modelId ${label}`,
    );
  }
  for (const name of [
    "attachments",
    "media",
    "sandbox",
    "streaming",
    "text-generation",
    "tools",
    "vision",
    "session-replay",
  ]) {
    assert.doesNotThrow(
      () => validate("capabilities/get", { name }),
      `capability name ${name}`,
    );
  }
  for (const name of [
    "not-a-capability",
    "Not-A-Capability",
    "NOT-A-CAPABILITY",
    "Tools",
    "tools ",
    " tools",
    "not-a-capability ",
  ]) {
    assert.throws(
      () => validate("capabilities/get", { name }),
      /E_ENUM at \$\.params\.name/,
      `unknown capability name ${JSON.stringify(name)}`,
    );
  }
  assert.throws(
    () =>
      validate("capabilities/get", {
        name: "tools",
        model: { providerId: "p1", modelId: "m1", extra: true },
      }),
    /E_UNKNOWN_FIELD at \$\.params\.model\.extra/,
    "model extra property",
  );
});

test("offline playground enforces authoritative request envelope ids and forbidden fields", () => {
  const playground = loadPlayground();
  const reference = loadReference();
  const request = (overrides = {}) => ({
    jsonrpc: "2.0",
    id: 1,
    method: "server/info",
    params: {},
    ...overrides,
  });
  for (const invalidId of [null, "", 1.5, true, {}, []]) {
    assert.throws(
      () => playground.validateFrame(request({ id: invalidId }), reference),
      /E_SCHEMA at \$\.id/,
      `invalid id ${JSON.stringify(invalidId)}`,
    );
  }
  assert.equal(playground.validateFrame(request({ id: 0 }), reference).method.name, "server/info");
  assert.equal(
    playground.validateFrame(request({ id: "request-1" }), reference).method.name,
    "server/info",
  );
  assert.throws(
    () => playground.validateFrame(request({ result: {} }), reference),
    /E_SCHEMA at \$\.result/,
  );
  assert.throws(
    () =>
      playground.validateFrame(
        request({ error: { code: -32603, message: "reverse", data: {} } }),
        reference,
      ),
    /E_SCHEMA at \$\.error/,
  );
  assert.equal(
    playground.validateFrame(
      request({ id: "m-7", method: "host/tool/list", params: {} }),
      reference,
    ).method.name,
    "host/tool/list",
  );
  assert.throws(
    () =>
      playground.validateFrame(
        request({ id: 7, method: "host/tool/list", params: {} }),
        reference,
      ),
    /E_TYPE at \$\.id/,
  );

  for (const invalidId of [null, 1.5, true, {}]) {
    const scenario = structuredClone(reference);
    findExample(scenario, "initialize.json", "initialize_ok").frame.id = invalidId;
    assert.throws(
      () => playground.runScenario(scenario, "handshake"),
      /E_SCHEMA at \$\.scenarios\.handshake\.steps\[0\]\.frame\.id/,
    );
  }
  const forbiddenScenario = structuredClone(reference);
  findExample(forbiddenScenario, "errors.json", "invalid_params").frame.result = {};
  assert.throws(
    () => playground.runScenario(forbiddenScenario, "error"),
    /E_SCHEMA at \$\.scenarios\.error\.steps\[0\]\.frame\.result/,
  );
  const stringIdScenario = structuredClone(reference);
  const initialized = findExample(stringIdScenario, "initialize.json", "initialize_ok");
  initialized.frame.id = "request-1";
  initialized.response.id = "request-1";
  assert.equal(playground.runScenario(stringIdScenario, "handshake").ok, true);
});

test("offline playground enforces response envelope headers and error id branches", () => {
  const playground = loadPlayground();
  const reference = loadReference();
  const parseError = findExample(reference, "errors.json", "parse_error").response;
  assert.doesNotThrow(() =>
    playground.validateResponse(parseError, "$.response", -32700, undefined, reference),
  );
  const nullInvalidParams = structuredClone(
    findExample(reference, "errors.json", "invalid_params").response,
  );
  nullInvalidParams.id = null;
  assert.doesNotThrow(() =>
    playground.validateResponse(nullInvalidParams, "$.response", -32602, undefined, reference),
  );
  const wrongNullBranch = structuredClone(parseError);
  wrongNullBranch.error.code = -32603;
  assert.throws(
    () =>
      playground.validateResponse(wrongNullBranch, "$.response", -32603, undefined, reference),
    /E_SCHEMA at \$\.response/,
  );
  const numericSuccess = findExample(reference, "initialize.json", "initialize_ok").response;
  assert.doesNotThrow(() =>
    playground.validateResponse(
      numericSuccess,
      "$.response",
      undefined,
      playground.findMethod(reference, "initialize"),
      reference,
    ),
  );
  for (const [field, value] of [["method", "initialize"], ["params", {}]]) {
    const response = structuredClone(parseError);
    response[field] = value;
    assert.throws(
      () => playground.validateResponse(response, "$.response", -32700, undefined, reference),
      new RegExp(`E_SCHEMA at \\$\\.response\\.${field}`),
    );
  }
  for (const invalidId of ["", 1.5, true, {}]) {
    const response = structuredClone(numericSuccess);
    response.id = invalidId;
    assert.throws(
      () =>
        playground.validateResponse(
          response,
          "$.response",
          undefined,
          playground.findMethod(reference, "initialize"),
          reference,
        ),
      /E_SCHEMA at \$\.response/,
    );
  }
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
