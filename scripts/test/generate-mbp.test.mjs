import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  cpSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import {
  buildCatalog,
  checkGenerated,
  generatedPaths,
  renderCatalog,
  renderCatalogMoonbit,
  validateSchemaValue,
  writeGenerated,
} from "../generate-mbp.mjs";

const REPOSITORY_ROOT = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "..",
  "..",
);

function canonicalTurnJson(value) {
  if (Array.isArray(value)) {
    return `[${value.map((item) => canonicalTurnJson(item)).join(",")}]`;
  }
  if (value !== null && typeof value === "object") {
    const keys = Object.keys(value).sort((left, right) => {
      if (left.length !== right.length) {
        return left.length - right.length;
      }
      return left < right ? -1 : left > right ? 1 : 0;
    });
    return `{${keys.map((key) => `${JSON.stringify(key)}:${canonicalTurnJson(value[key])}`).join(",")}}`;
  }
  return JSON.stringify(value);
}

function promptStablePrefixDigest(plan) {
  assert.equal(plan.partitions.length, 6);
  const anchors = plan.partitions.slice(0, 5).map((partition) => ({
    id: partition.id,
    digest: partition.digest,
  }));
  return createHash("sha256")
    .update(canonicalTurnJson(anchors), "utf8")
    .digest("hex");
}

function temporaryRoot(prefix) {
  return mkdtempSync(path.join(os.tmpdir(), prefix));
}

function copySources(root) {
  mkdirSync(path.join(root, "schema"), { recursive: true });
  mkdirSync(path.join(root, "fixtures", "mbp"), { recursive: true });
  mkdirSync(path.join(root, "docs", "assets"), { recursive: true });
  cpSync(
    path.join(REPOSITORY_ROOT, "schema", "mbp-v1.schema.json"),
    path.join(root, "schema", "mbp-v1.schema.json"),
  );
  for (const name of ["developers.html", "index.html"]) {
    cpSync(
      path.join(REPOSITORY_ROOT, "docs", name),
      path.join(root, "docs", name),
    );
  }
  for (const name of ["app.js", "developers.js", "playground.js", "styles.css"]) {
    cpSync(
      path.join(REPOSITORY_ROOT, "docs", "assets", name),
      path.join(root, "docs", "assets", name),
    );
  }
  for (const name of [
    "config.json",
    "envelopes.json",
    "errors.json",
    "events.json",
    "goal.json",
    "initialize.json",
    "media.json",
    "reverse-requests.json",
    "server.json",
    "session.json",
    "turn.json",
    "workflow.json",
  ]) {
    cpSync(
      path.join(REPOSITORY_ROOT, "fixtures", "mbp", name),
      path.join(root, "fixtures", "mbp", name),
    );
  }
}

test("MBP catalog is deterministic and covers schema methods, events, errors", () => {
  const first = buildCatalog(REPOSITORY_ROOT);
  const second = buildCatalog(REPOSITORY_ROOT);
  const schema = JSON.parse(
    readFileSync(path.join(REPOSITORY_ROOT, "schema", "mbp-v1.schema.json"), {
      encoding: "utf8",
    }),
  );
  const schemaMethodNames = new Set(
    schema.$defs.method.oneOf.flatMap((branch) => {
      const method = branch.properties?.method;
      if (typeof method?.const === "string") {
        return [method.const];
      }
      return method?.enum || [];
    }),
  );
  const expectedMethodNames = [...schemaMethodNames].sort();
  const expectedEventNames = schema.$defs.notification.allOf
    .map((branch) => branch.if?.properties?.method?.const)
    .sort();
  const expectedErrorCodes = [...schema.$defs.error.properties.code.enum].sort(
    (left, right) => left - right,
  );
  const expectedReverseNames = expectedMethodNames.filter((name) => name.startsWith("host/"));
  assert.equal(renderCatalog(first), renderCatalog(second));
  assert.equal(renderCatalogMoonbit(first), renderCatalogMoonbit(second));
  assert.equal(first.protocolVersion, "mbp/1");
  assert.equal(first.methods.length, schemaMethodNames.size);
  assert.equal(first.events.length, schema.$defs.notification.allOf.length);
  assert.equal(first.errors.length, schema.$defs.error.properties.code.enum.length);
  assert.deepEqual(first.methods.map((method) => method.name), expectedMethodNames);
  assert.deepEqual(first.events.map((event) => event.name), expectedEventNames);
  assert.deepEqual(first.errors.map((error) => error.code), expectedErrorCodes);
  assert.deepEqual(
    first.reverseRequests.map((request) => request.name),
    expectedReverseNames,
  );
  assert.equal(
    first.errors.find((error) => error.code === -32600).examples.length > 0,
    true,
  );
  assert.equal(first.methods.some((method) => method.name === "goal/update"), true);
  assert.equal(first.methods.some((method) => method.name === "host/tool/invoke"), true);
  assert.equal(first.events.some((event) => event.name === "media/completed"), true);
  assert.equal(first.errors.some((error) => error.code === -32014), true);
  assert.equal(first.negativeExamples.some((example) => example.case === "invalid_request"), true);
  assert.equal(first.negativeExamples.some((example) => example.case === "method_not_found"), true);
});

test("generated public references redact sensitive fixture keys and URLs", () => {
  const catalog = readFileSync(
    path.join(REPOSITORY_ROOT, "schema", "mbp-catalog.json"),
    { encoding: "utf8" },
  );
  const reference = readFileSync(
    path.join(REPOSITORY_ROOT, "docs", "assets", "mbp-reference.generated.json"),
    { encoding: "utf8" },
  );
  for (const text of [catalog, reference]) {
    assert.doesNotMatch(text, /https?:\/\//i);
  }
  const sensitiveKey = /"(?:baseUrl|url|objective|providerOptions)"\s*:/i;
  assert.doesNotMatch(catalog, sensitiveKey);
  const publicReference = JSON.parse(reference);
  const fixtureExamples = [
    ...publicReference.methods,
    ...publicReference.events,
    ...publicReference.errors,
  ].flatMap((entry) => entry.examples || []);
  assert.ok(fixtureExamples.length > 0);
  assert.doesNotMatch(JSON.stringify(fixtureExamples), sensitiveKey);
});

test("MBP catalog generation detects duplicate schema methods and dangling fixture methods", () => {
  const root = temporaryRoot("moder-core-mbp-catalog-");
  try {
    copySources(root);
    const schemaPath = path.join(root, "schema", "mbp-v1.schema.json");
    const schema = JSON.parse(readFileSync(schemaPath, { encoding: "utf8" }));
    schema.$defs.method.oneOf.push(schema.$defs.method.oneOf[0]);
    writeFileSync(schemaPath, JSON.stringify(schema, null, 2) + "\n", { encoding: "utf8" });
    assert.throws(() => buildCatalog(root), /duplicate method/);

    const cleanRoot = temporaryRoot("moder-core-mbp-catalog-clean-");
    try {
      copySources(cleanRoot);
      const fixturePath = path.join(cleanRoot, "fixtures", "mbp", "goal.json");
      const fixture = JSON.parse(readFileSync(fixturePath, { encoding: "utf8" }));
      fixture.cases[0].frame.method = "unknown/not-in-schema";
      fixture.cases[0].response = { jsonrpc: "2.0", id: 1, result: {} };
      writeFileSync(fixturePath, JSON.stringify(fixture, null, 2) + "\n", { encoding: "utf8" });
      assert.throws(() => buildCatalog(cleanRoot), /unknown method/);
    } finally {
      rmSync(cleanRoot, { recursive: true, force: true });
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("MBP catalog rejects dangling references and direction drift", () => {
  const root = temporaryRoot("moder-core-mbp-catalog-contract-");
  try {
    copySources(root);
    const schemaPath = path.join(root, "schema", "mbp-v1.schema.json");
    const schema = JSON.parse(readFileSync(schemaPath, { encoding: "utf8" }));
    schema.$defs.method.oneOf[0].properties.result.$ref = "#/$defs/missing";
    writeFileSync(schemaPath, JSON.stringify(schema, null, 2) + "\n", { encoding: "utf8" });
    assert.throws(() => buildCatalog(root), /dangling schema reference/);

    const directionRoot = temporaryRoot("moder-core-mbp-catalog-direction-");
    try {
      copySources(directionRoot);
      const fixturePath = path.join(directionRoot, "fixtures", "mbp", "reverse-requests.json");
      const fixture = JSON.parse(readFileSync(fixturePath, { encoding: "utf8" }));
      const item = fixture.cases.find((entry) => entry.name === "host_tool_list");
      item.direction = "bridge->core";
      writeFileSync(fixturePath, JSON.stringify(fixture, null, 2) + "\n", { encoding: "utf8" });
      assert.throws(() => buildCatalog(directionRoot), /direction mismatch/);
    } finally {
      rmSync(directionRoot, { recursive: true, force: true });
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("MBP catalog rejects fixture frames or responses that violate the schema", () => {
  const root = temporaryRoot("moder-core-mbp-catalog-invalid-fixture-");
  try {
    copySources(root);
    const fixturePath = path.join(root, "fixtures", "mbp", "goal.json");
    const fixture = JSON.parse(readFileSync(fixturePath, { encoding: "utf8" }));
    const item = fixture.cases.find((entry) => entry.name === "goal_set");
    item.response.result = {};
    writeFileSync(fixturePath, JSON.stringify(fixture, null, 2) + "\n", { encoding: "utf8" });
    assert.throws(() => buildCatalog(root), /frame\/response pair does not satisfy MBP schema/);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("MBP catalog rejects mismatched request and response ids", () => {
  const root = temporaryRoot("moder-core-mbp-catalog-id-pair-");
  try {
    copySources(root);
    const fixturePath = path.join(root, "fixtures", "mbp", "goal.json");
    const fixture = JSON.parse(readFileSync(fixturePath, { encoding: "utf8" }));
    const item = fixture.cases.find((entry) => entry.name === "goal_set");
    item.response.id = 999;
    writeFileSync(fixturePath, JSON.stringify(fixture, null, 2) + "\n", { encoding: "utf8" });
    assert.throws(() => buildCatalog(root), /response id does not match frame id/);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("MBP catalog rejects request cases without responses", () => {
  const root = temporaryRoot("moder-core-mbp-catalog-missing-response-");
  try {
    copySources(root);
    const fixturePath = path.join(root, "fixtures", "mbp", "goal.json");
    const fixture = JSON.parse(readFileSync(fixturePath, { encoding: "utf8" }));
    const item = fixture.cases.find((entry) => entry.name === "goal_set");
    delete item.response;
    writeFileSync(fixturePath, JSON.stringify(fixture, null, 2) + "\n", { encoding: "utf8" });
    assert.throws(() => buildCatalog(root), /request with id is missing a response/);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("MBP catalog rejects duplicate fixture cases and method notification collisions", () => {
  const root = temporaryRoot("moder-core-mbp-catalog-duplicates-");
  try {
    copySources(root);
    const fixturePath = path.join(root, "fixtures", "mbp", "goal.json");
    const fixture = JSON.parse(readFileSync(fixturePath, { encoding: "utf8" }));
    fixture.cases[1].name = fixture.cases[0].name;
    writeFileSync(fixturePath, JSON.stringify(fixture, null, 2) + "\n", { encoding: "utf8" });
    assert.throws(() => buildCatalog(root), /duplicate fixture case name/);

    const collisionRoot = temporaryRoot("moder-core-mbp-catalog-collision-");
    try {
      copySources(collisionRoot);
      const schemaPath = path.join(collisionRoot, "schema", "mbp-v1.schema.json");
      const schema = JSON.parse(readFileSync(schemaPath, { encoding: "utf8" }));
      schema.$defs.notification.allOf[0].if.properties.method.const = "initialize";
      writeFileSync(schemaPath, JSON.stringify(schema, null, 2) + "\n", { encoding: "utf8" });
      assert.throws(() => buildCatalog(collisionRoot), /method and notification share a name/);
    } finally {
      rmSync(collisionRoot, { recursive: true, force: true });
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("MBP catalog rejects nested dangling refs and invalid fixture metadata", () => {
  const root = temporaryRoot("moder-core-mbp-catalog-metadata-");
  try {
    copySources(root);
    const schemaPath = path.join(root, "schema", "mbp-v1.schema.json");
    const schema = JSON.parse(readFileSync(schemaPath, { encoding: "utf8" }));
    schema.$defs.goal.properties.objective.$ref = "#/$defs/missingNested";
    writeFileSync(schemaPath, JSON.stringify(schema, null, 2) + "\n", { encoding: "utf8" });
    assert.throws(() => buildCatalog(root), /dangling schema reference/);

    const versionRoot = temporaryRoot("moder-core-mbp-catalog-version-");
    try {
      copySources(versionRoot);
      const fixturePath = path.join(versionRoot, "fixtures", "mbp", "goal.json");
      const fixture = JSON.parse(readFileSync(fixturePath, { encoding: "utf8" }));
      fixture.protocolVersion = "mbp/2";
      writeFileSync(fixturePath, JSON.stringify(fixture, null, 2) + "\n", { encoding: "utf8" });
      assert.throws(() => buildCatalog(versionRoot), /unsupported protocolVersion/);
    } finally {
      rmSync(versionRoot, { recursive: true, force: true });
    }

    const directionRoot = temporaryRoot("moder-core-mbp-catalog-metadata-direction-");
    try {
      copySources(directionRoot);
      const fixturePath = path.join(directionRoot, "fixtures", "mbp", "goal.json");
      const fixture = JSON.parse(readFileSync(fixturePath, { encoding: "utf8" }));
      fixture.cases[0].direction = "invalid-direction";
      writeFileSync(fixturePath, JSON.stringify(fixture, null, 2) + "\n", { encoding: "utf8" });
      assert.throws(() => buildCatalog(directionRoot), /invalid direction/);
    } finally {
      rmSync(directionRoot, { recursive: true, force: true });
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("generated catalog files are checked for drift", () => {
  const root = temporaryRoot("moder-core-mbp-catalog-output-");
  try {
    copySources(root);
    writeGenerated(root);
    assert.equal(checkGenerated(root).ok, true);
    const paths = generatedPaths(root);
    writeFileSync(paths.catalog, `${readFileSync(paths.catalog, { encoding: "utf8" })} `, {
      encoding: "utf8",
    });
    const checked = checkGenerated(root);
    assert.equal(checked.ok, false);
    assert.deepEqual(checked.stale, ["schema/mbp-catalog.json"]);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("generated TypeScript types retain object fields and reject invalid field types", () => {
  const generated = readFileSync(
    path.join(REPOSITORY_ROOT, "sdk", "typescript", "src", "types.generated.ts"),
    { encoding: "utf8" },
  );
  assert.match(generated, /export type Schema_capability = \{\s+"name": Schema_capabilityName;/);
  assert.doesNotMatch(generated, /Schema_capability = JsonValue/);

  const sdkRoot = path.join(REPOSITORY_ROOT, "sdk", "typescript");
  const compiler = path.join(
    sdkRoot,
    "node_modules",
    ".bin",
    process.platform === "win32" ? "tsc.cmd" : "tsc",
  );
  assert.equal(existsSync(compiler), true, "TypeScript compiler must be installed");
  const root = mkdtempSync(path.join(sdkRoot, ".tmp-generated-types-"));
  const config = path.join(root, "tsconfig.json");
  const source = path.join(root, "input.ts");
  try {
    writeFileSync(
      config,
      JSON.stringify({
        compilerOptions: {
          target: "ES2022",
          module: "NodeNext",
          moduleResolution: "NodeNext",
          strict: true,
          noEmit: true,
          skipLibCheck: true,
        },
        files: ["input.ts"],
      }),
      { encoding: "utf8" },
    );
    const valid = `import type { Schema_capability } from "../src/types.generated.js";
const capability: Schema_capability = {
  name: "tools",
  supported: true,
  available: true,
  reason: "",
  sources: [],
  scope: "core",
  methods: [],
  constraints: [],
};
void capability;
`;
    writeFileSync(source, valid, { encoding: "utf8" });
    const spawnOptions = {
      cwd: root,
      encoding: "utf8",
      shell: process.platform === "win32",
    };
    const validResult = spawnSync(compiler, ["-p", config], spawnOptions);
    assert.equal(validResult.status, 0, validResult.stderr);

    writeFileSync(source, valid.replace("supported: true", 'supported: "yes"'), {
      encoding: "utf8",
    });
    const invalidResult = spawnSync(compiler, ["-p", config], spawnOptions);
    assert.notEqual(invalidResult.status, 0);

    writeFileSync(
      source,
      valid.replace('name: "tools"', 'name: "not-a-capability"'),
      { encoding: "utf8" },
    );
    const invalidNameResult = spawnSync(compiler, ["-p", config], spawnOptions);
    assert.notEqual(invalidNameResult.status, 0);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("generated TypeScript prompt plans require the fixed partition order", () => {
  const sdkRoot = path.join(REPOSITORY_ROOT, "sdk", "typescript");
  const compiler = path.join(
    sdkRoot,
    "node_modules",
    ".bin",
    process.platform === "win32" ? "tsc.cmd" : "tsc",
  );
  assert.equal(existsSync(compiler), true, "TypeScript compiler must be installed");
  const root = mkdtempSync(path.join(sdkRoot, ".tmp-prompt-plan-types-"));
  const config = path.join(root, "tsconfig.json");
  const source = path.join(root, "input.ts");
  const digest = (character) => character.repeat(64);
  const partition = (id, scope, character) =>
    `{ id: ${JSON.stringify(id)}, scope: ${JSON.stringify(scope)}, digest: "${digest(character)}" }`;
  const fixedPartitions = [
    partition("core", "stable", "1"),
    partition("invariants", "stable", "2"),
    partition("workspace", "stable", "3"),
    partition("skills", "stable", "4"),
    partition("tools", "stable", "5"),
    partition("host_context", "dynamic", "6"),
  ];
  const sourceFor = (partitions) => `import type { Schema_promptPlan } from "../src/types.generated.js";
const plan: Schema_promptPlan = {
  version: 1,
  stablePrefixDigest: "${digest("a")}",
  dynamicDigest: "${digest("6")}",
  partitions: [${partitions.join(", ")}],
  cache: {
    providerKind: "openai-compatible",
    optionSupported: true,
    requested: "auto",
    wire: "prompt-cache-key",
    key: "moder",
  },
  changeReasons: ["baseline"],
};
void plan;
`;
  try {
    writeFileSync(
      config,
      JSON.stringify({
        compilerOptions: {
          target: "ES2022",
          module: "NodeNext",
          moduleResolution: "NodeNext",
          strict: true,
          noEmit: true,
          skipLibCheck: true,
        },
        files: ["input.ts"],
      }),
      { encoding: "utf8" },
    );
    const compile = (text) => {
      writeFileSync(source, text, { encoding: "utf8" });
      return spawnSync(compiler, ["-p", config], {
        cwd: root,
        encoding: "utf8",
        shell: process.platform === "win32",
      });
    };
    const valid = compile(sourceFor(fixedPartitions));
    assert.equal(valid.status, 0, valid.stderr);
    const reordered = compile(
      sourceFor([
        fixedPartitions[1],
        fixedPartitions[0],
        ...fixedPartitions.slice(2),
      ]),
    );
    assert.notEqual(reordered.status, 0, "partition order must be fixed");
    const duplicateId = compile(
      sourceFor([
        fixedPartitions[0],
        partition("core", "stable", "b"),
        ...fixedPartitions.slice(2),
      ]),
    );
    assert.notEqual(
      duplicateId.status,
      0,
      "the second position must reject the core partition even with a different digest",
    );
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("generated TypeScript RPC responses and errors are strict discriminated types", () => {
  const sdkRoot = path.join(REPOSITORY_ROOT, "sdk", "typescript");
  const compiler = path.join(
    sdkRoot,
    "node_modules",
    ".bin",
    process.platform === "win32" ? "tsc.cmd" : "tsc",
  );
  assert.equal(existsSync(compiler), true, "TypeScript compiler must be installed");
  const root = mkdtempSync(path.join(sdkRoot, ".tmp-generated-rpc-types-"));
  const config = path.join(root, "tsconfig.json");
  const source = path.join(root, "input.ts");
  try {
    writeFileSync(
      config,
      JSON.stringify({
        compilerOptions: {
          target: "ES2022",
          module: "NodeNext",
          moduleResolution: "NodeNext",
          strict: true,
          noEmit: true,
          skipLibCheck: true,
        },
        files: ["input.ts"],
      }),
      { encoding: "utf8" },
    );
    writeFileSync(
      source,
      `import type {
  ErrorCode,
  RpcError,
  RpcFailure,
  RpcRequest,
  RpcResponse,
  RpcSuccess,
  Schema_error,
  Schema_id,
  Schema_response,
} from "../src/types.generated.js";
import { parseRpcId, type ReverseRequestHandler } from "../src/client.js";

const errorCode: ErrorCode = -32700;
const requireRpcId = (value: string | number): Schema_id => {
  const parsed = parseRpcId(value);
  if (parsed === null) throw new Error("valid RPC ID rejected");
  return parsed;
};
const numericId = requireRpcId(1);
const stringId = requireRpcId("request-1");
const numericSuccess: RpcResponse = {
  jsonrpc: "2.0",
  id: numericId,
  result: { ok: true },
};
const stringSuccess: RpcResponse<{ ok: boolean }> = {
  jsonrpc: "2.0",
  id: stringId,
  result: { ok: true },
};
const requestWithId: RpcRequest = {
  jsonrpc: "2.0",
  id: numericId,
  method: "server/info",
  params: {},
};
const methodError: RpcResponse = {
  jsonrpc: "2.0",
  id: 1,
  error: { code: -32601, message: "method_not_found", data: { method: "x" } },
};
const ordinaryStringError: RpcResponse = {
  jsonrpc: "2.0",
  id: "request-1",
  error: { code: -32603, message: "internal_error", data: {} },
};
const ordinaryEmptyStringError: Schema_response = {
  jsonrpc: "2.0",
  id: "",
  error: { code: -32603, message: "internal_error", data: {} },
};
const ordinaryErrorAlias: RpcFailure = {
  jsonrpc: "2.0",
  id: "anonymous",
  error: { code: -32603, message: "internal_error", data: {} },
};
const parseError: RpcResponse = {
  jsonrpc: "2.0",
  id: null,
  error: { code: -32700, message: "parse_error", data: { position: 1 } },
};
const invalidRequestNullId: RpcResponse = {
  jsonrpc: "2.0",
  id: null,
  error: { code: -32600, message: "invalid_request", data: { field: "method" } },
};
const invalidParamsNullId: Schema_response = {
  jsonrpc: "2.0",
  id: null,
  error: { code: -32602, message: "invalid_params", data: { field: "mode" } },
};
const payloadTooLargeNullId: Schema_response = {
  jsonrpc: "2.0",
  id: null,
  error: { code: -32009, message: "payload_too_large", data: { limit: 1 } },
};
const providerError: RpcError = {
  code: -32005,
  message: "provider_error",
  data: { retryable: true, status: 429, category: "rate_limit" },
};
const mediaJobError: Schema_error = {
  code: -32013,
  message: "media_job_not_found",
  data: { jobId: "job-1" },
};
const schemaSuccess: Schema_response = {
  jsonrpc: "2.0",
  id: numericId,
  result: { ok: true },
};
const schemaParseError: Schema_response = {
  jsonrpc: "2.0",
  id: null,
  error: { code: -32700, message: "parse_error", data: {} },
};
const successAlias: RpcSuccess = {
  jsonrpc: "2.0",
  id: stringId,
  result: { ok: true },
};
const reverseHandler: ReverseRequestHandler = async () => ({ ok: true });
void [
  errorCode,
  numericSuccess,
  stringSuccess,
  requestWithId,
  methodError,
  ordinaryStringError,
  ordinaryEmptyStringError,
  ordinaryErrorAlias,
  parseError,
  invalidRequestNullId,
  invalidParamsNullId,
  payloadTooLargeNullId,
  providerError,
  mediaJobError,
  schemaSuccess,
  schemaParseError,
  successAlias,
  reverseHandler,
];

// @ts-expect-error response needs result or error
const missingResultAndError: RpcResponse = { jsonrpc: "2.0", id: 1 };
// @ts-expect-error response cannot carry result and error
const bothResultAndError: RpcResponse = { jsonrpc: "2.0", id: 1, result: {}, error: { code: -32603, message: "x", data: {} } };
// @ts-expect-error unknown error code
const unknownErrorCode: RpcResponse = { jsonrpc: "2.0", id: 1, error: { code: -99999, message: "x", data: {} } };
// @ts-expect-error parse error id must be null
const parseErrorWithId: RpcResponse = { jsonrpc: "2.0", id: 1, error: { code: -32700, message: "parse", data: {} } };
// @ts-expect-error null id is only allowed for protocol parse/invalid errors
const nullIdOnInternalError: RpcResponse = { jsonrpc: "2.0", id: null, error: { code: -32603, message: "internal", data: {} } };
// @ts-expect-error method_not_found error cannot use a null id
const nullIdOnMethodNotFound: RpcResponse = { jsonrpc: "2.0", id: null, error: { code: -32601, message: "missing", data: {} } };
// @ts-expect-error ordinary error id must still be an integer or string
const booleanErrorId: RpcResponse = { jsonrpc: "2.0", id: true, error: { code: -32603, message: "internal", data: {} } };
// @ts-expect-error schema response requires id
const schemaMissingId: Schema_response = { jsonrpc: "2.0", result: {} };
// @ts-expect-error error data requires provider retryable
const providerMissingRetryable: Schema_error = { code: -32005, message: "provider_error", data: {} };
// @ts-expect-error error data requires jobId
const mediaMissingJobId: Schema_error = { code: -32013, message: "media_job_not_found", data: {} };
// @ts-expect-error error requires data
const errorMissingData: RpcError = { code: -32603, message: "internal" };
// @ts-expect-error success requires result
const successMissingResult: RpcSuccess = { jsonrpc: "2.0", id: numericId };
// @ts-expect-error success result cannot be null
const nullResult: RpcResponse = { jsonrpc: "2.0", id: numericId, result: null };
// @ts-expect-error success result cannot be a number
const numericResult: RpcSuccess = { jsonrpc: "2.0", id: numericId, result: 42 };
// @ts-expect-error success result cannot be an array
const arrayResult: RpcSuccess = { jsonrpc: "2.0", id: stringId, result: [42] };
// @ts-expect-error success result generic cannot be null
const invalidResultAlias: RpcSuccess<null> = { jsonrpc: "2.0", id: stringId, result: null };
// @ts-expect-error response result generic cannot be null
const invalidResponseResult: RpcResponse<null> = { jsonrpc: "2.0", id: stringId, result: null };
// @ts-expect-error reverse handler cannot return null
const nullReverseHandler: ReverseRequestHandler = () => null;
// @ts-expect-error success ID must be a JSON integer
const decimalSuccessId: RpcResponse = { jsonrpc: "2.0", id: 1.5, result: {} };
// @ts-expect-error success ID must be non-empty
const emptySuccessId: Schema_response = { jsonrpc: "2.0", id: "", result: {} };
// @ts-expect-error decimal ID is not a Schema_id
const rawDecimalId: Schema_id = 1.5;
// @ts-expect-error empty string is not a Schema_id
const rawEmptyId: Schema_id = "";
// @ts-expect-error request ID must be a JSON integer
const decimalRequestId: RpcRequest = { jsonrpc: "2.0", id: 1.5, method: "server/info", params: {} };
// @ts-expect-error request ID must be non-empty
const emptyRequestId: RpcRequest = { jsonrpc: "2.0", id: "", method: "server/info", params: {} };
const validIntegerIds: Schema_id[] = [numericId, requireRpcId(-2), requireRpcId("request-1")];
void [
  missingResultAndError,
  bothResultAndError,
  unknownErrorCode,
  parseErrorWithId,
  nullIdOnInternalError,
  nullIdOnMethodNotFound,
  booleanErrorId,
  schemaMissingId,
  providerMissingRetryable,
  mediaMissingJobId,
  errorMissingData,
  successMissingResult,
  nullResult,
  numericResult,
  arrayResult,
  invalidResultAlias,
  invalidResponseResult,
  nullReverseHandler,
  decimalSuccessId,
  emptySuccessId,
  rawDecimalId,
  rawEmptyId,
  decimalRequestId,
  emptyRequestId,
  validIntegerIds,
];
`,
      { encoding: "utf8" },
    );
    const compiled = spawnSync(compiler, ["-p", config], {
      cwd: root,
      encoding: "utf8",
      shell: process.platform === "win32",
    });
    assert.equal(compiled.status, 0, compiled.stdout || compiled.stderr);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("capability query schema matches runtime cursor and nonblank constraints", () => {
  const schema = JSON.parse(
    readFileSync(path.join(REPOSITORY_ROOT, "schema", "mbp-v1.schema.json"), {
      encoding: "utf8",
    }),
  );
  const schemaErrors = (frame) => {
    const errors = [];
    validateSchemaValue(frame, schema, schema, "frame", errors);
    return errors;
  };
  const listFrame = (cursor) => ({
    jsonrpc: "2.0",
    id: 1,
    method: "capabilities/list",
    params: { cursor, limit: 1 },
  });
  const getFrame = (sessionId, model, name = "tools") => ({
    jsonrpc: "2.0",
    id: 2,
    method: "capabilities/get",
    params: {
      name,
      ...(sessionId === undefined ? {} : { sessionId }),
      ...(model === undefined ? {} : { model }),
    },
  });
  for (const valid of ["0", "1", "8", "0001", "0000"]) {
    assert.deepEqual(schemaErrors(listFrame(valid)), [], `cursor ${valid}`);
  }
  for (const invalid of ["abc", "9", "0009", "10", "-1", " 1", "1 "]) {
    assert.notDeepEqual(
      schemaErrors(listFrame(invalid)),
      [],
      `cursor ${invalid}`,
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
    assert.deepEqual(
      schemaErrors(getFrame(undefined, undefined, name)),
      [],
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
    assert.notDeepEqual(
      schemaErrors(getFrame(undefined, undefined, name)),
      [],
      `unknown capability name ${JSON.stringify(name)}`,
    );
  }
  assert.notDeepEqual(
    schemaErrors(getFrame(undefined, { providerId: "p1", modelId: "m1", extra: true })),
    [],
    "model extra property",
  );
  for (const valid of ["s1", " s1 "]) {
    assert.deepEqual(schemaErrors(getFrame(valid)), [], `sessionId ${JSON.stringify(valid)}`);
  }
  assert.deepEqual(
    schemaErrors(getFrame("s1", { providerId: " p1 ", modelId: " m1 " })),
    [],
  );
  for (const invalid of [
    "",
    " ",
    "\t",
    "\n",
    "\r",
    "   ",
    "\t\n",
    "\r\n",
    "\n\r",
    " \t\r\n ",
  ]) {
    const label = JSON.stringify(invalid);
    assert.notDeepEqual(schemaErrors(getFrame(invalid)), [], `sessionId ${label}`);
    assert.notDeepEqual(
      schemaErrors(getFrame(undefined, { providerId: invalid, modelId: "m1" })),
      [],
      `providerId ${label}`,
    );
    assert.notDeepEqual(
      schemaErrors(getFrame(undefined, { providerId: "p1", modelId: invalid })),
      [],
      `modelId ${label}`,
    );
  }
  const unicodeNonBlank = [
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
  ];
  for (const value of unicodeNonBlank) {
    const label = `U+${value.codePointAt(0).toString(16).toUpperCase().padStart(4, "0")}`;
    assert.deepEqual(schemaErrors(getFrame(value)), [], `sessionId ${label}`);
    assert.deepEqual(
      schemaErrors(getFrame(undefined, { providerId: value, modelId: "m1" })),
      [],
      `providerId ${label}`,
    );
    assert.deepEqual(
      schemaErrors(getFrame(undefined, { providerId: "p1", modelId: value })),
      [],
      `modelId ${label}`,
    );
    const padded = ` \t\r\n${value} \t\r\n`;
    assert.deepEqual(schemaErrors(getFrame(padded)), [], `padded sessionId ${label}`);
    assert.deepEqual(
      schemaErrors(getFrame(undefined, { providerId: padded, modelId: value })),
      [],
      `padded providerId/modelId ${label}`,
    );
  }
});

test("context engine schema keeps legacy frames valid and constrains layered metadata", () => {
  const schema = JSON.parse(
    readFileSync(path.join(REPOSITORY_ROOT, "schema", "mbp-v1.schema.json"), {
      encoding: "utf8",
    }),
  );
  const errorsFor = (value, node = schema) => {
    const errors = [];
    validateSchemaValue(value, node, schema, "value", errors);
    return errors;
  };
  const legacyBudget = {
    windowTokens: 8192,
    effectiveWindowTokens: 7168,
    usedTokens: 1250,
    remainingTokens: 5918,
    imageTokens: 0,
    estimated: true,
    source: "provider-usage",
  };
  const layeredBudget = {
    ...legacyBudget,
    windowSource: "configured",
    measurementSource: "provider-usage",
    counterProfile: "dense-v1",
    counterSource: "model-profile",
    measurementModel: "m1",
    snapshotModel: "p1/m1",
    measurementProviderId: "p1",
    measurementModelId: "m1",
    snapshotProviderId: "p1",
    snapshotModelId: "m1",
    estimatedPromptTokens: 1180,
    measuredPromptTokens: 1250,
    incrementalTokens: 20,
    calibrationDeltaTokens: 70,
    nextRequestBudgetTokens: 5918,
    imageAccountingSource: "none",
    accountingComplete: true,
  };
  const budgetSchema = schema.$defs.contextBudget;
  assert.deepEqual(errorsFor(legacyBudget, budgetSchema), []);
  assert.deepEqual(errorsFor(layeredBudget, budgetSchema), []);
  const layeredWithoutOwner = { ...layeredBudget };
  delete layeredWithoutOwner.snapshotModel;
  assert.deepEqual(errorsFor(layeredWithoutOwner, budgetSchema), []);
  assert.deepEqual(
    errorsFor({ ...legacyBudget, calibrationDeltaTokens: -70 }, budgetSchema),
    [],
  );
  assert.deepEqual(
    errorsFor({
      windowTokens: 0,
      effectiveWindowTokens: 0,
      usedTokens: 1250,
      remainingTokens: 0,
      imageTokens: 0,
      estimated: true,
      source: "unknown",
      windowSource: "unknown",
      measurementSource: "none",
      accountingComplete: true,
    }, budgetSchema),
    [],
  );
  for (const [field, invalid] of [
    ["source", "estimated"],
    ["windowSource", "guessed"],
    ["measurementSource", "provider-estimate"],
    ["counterProfile", "accurate-v1"],
    ["counterSource", "provider-supplied"],
    ["imageAccountingSource", "bytes-estimate"],
    ["measurementModel", 42],
    ["snapshotModel", 42],
    ["measurementProviderId", 42],
    ["measurementModelId", 42],
    ["snapshotProviderId", 42],
    ["snapshotModelId", 42],
    ["estimatedPromptTokens", -1],
    ["measuredPromptTokens", 1.5],
    ["incrementalTokens", "20"],
    ["calibrationDeltaTokens", 1.5],
    ["nextRequestBudgetTokens", -1],
    ["accountingComplete", "yes"],
  ]) {
    assert.notDeepEqual(
      errorsFor({ ...layeredBudget, [field]: invalid }, budgetSchema),
      [],
      `${field}=${JSON.stringify(invalid)}`,
    );
  }

  const legacyCompacted = {
    compacted: true,
    summarySeq: 30,
    droppedBeforeSeq: 10,
  };
  assert.deepEqual(errorsFor(legacyCompacted, schema.$defs.compacted), []);
  assert.deepEqual(
    errorsFor({ ...legacyCompacted, context: layeredBudget }, schema.$defs.compacted),
    [],
  );
  const legacySummary = { summary: "压缩摘要", droppedBeforeSeq: 10 };
  assert.deepEqual(errorsFor(legacySummary, schema.$defs.summary), []);
  assert.deepEqual(
    errorsFor({ ...legacySummary, context: layeredBudget }, schema.$defs.summary),
    [],
  );
  assert.notDeepEqual(
    errorsFor(
      { ...legacyCompacted, context: { ...layeredBudget, accountingComplete: "yes" } },
      schema.$defs.compacted,
    ),
    [],
  );
  assert.notDeepEqual(
    errorsFor(
      { ...legacySummary, context: { ...layeredBudget, windowSource: "guessed" } },
      schema.$defs.summary,
    ),
    [],
  );

  const digest = (character) => character.repeat(64);
  const promptPlan = {
    version: 1,
    stablePrefixDigest: digest("a"),
    dynamicDigest: digest("f"),
    partitions: [
      { id: "core", scope: "stable", digest: digest("1") },
      { id: "invariants", scope: "stable", digest: digest("2") },
      { id: "workspace", scope: "stable", digest: digest("3") },
      { id: "skills", scope: "stable", digest: digest("4") },
      { id: "tools", scope: "stable", digest: digest("5") },
      { id: "host_context", scope: "dynamic", digest: digest("6") },
    ],
    cache: {
      providerKind: "openai-compatible",
      optionSupported: true,
      requested: "auto",
      wire: "prompt-cache-key",
      key: "moder",
    },
    changeReasons: ["baseline"],
  };
  const promptPlanSchema = schema.$defs.promptPlan;
  assert.deepEqual(errorsFor(promptPlan, promptPlanSchema), []);
  assert.deepEqual(
    errorsFor({ ...promptPlan, changeReasons: [] }, promptPlanSchema),
    [],
  );
  assert.deepEqual(
    errorsFor(
      {
        ...promptPlan,
        cache: {
          providerKind: "anthropic",
          optionSupported: false,
          requested: "auto",
          wire: "none",
          key: "",
        },
      },
      promptPlanSchema,
    ),
    [],
  );
  const cacheWithoutKey = { ...promptPlan.cache };
  delete cacheWithoutKey.key;
  const invalidPromptPlans = [
    ["bad stable digest", { ...promptPlan, stablePrefixDigest: digest("g") }],
    ["short dynamic digest", { ...promptPlan, dynamicDigest: "a".repeat(63) }],
    [
      "bad partition digest",
      {
        ...promptPlan,
        partitions: promptPlan.partitions.map((item, index) =>
          index === 0 ? { ...item, digest: "bad" } : item,
        ),
      },
    ],
    [
      "duplicate partition",
      {
        ...promptPlan,
        partitions: [
          ...promptPlan.partitions.slice(0, 5),
          { ...promptPlan.partitions[0] },
        ],
      },
    ],
    [
      "same partition id with a different digest",
      {
        ...promptPlan,
        partitions: promptPlan.partitions.map((item, index) =>
          index === 1 ? { ...item, id: "core", scope: "stable" } : item,
        ),
      },
    ],
    [
      "reordered partitions",
      {
        ...promptPlan,
        partitions: promptPlan.partitions.map((item, index) =>
          index === 0
            ? promptPlan.partitions[1]
            : index === 1
              ? promptPlan.partitions[0]
              : item,
        ),
      },
    ],
    [
      "wrong partition scope",
      {
        ...promptPlan,
        partitions: promptPlan.partitions.map((item, index) =>
          index === 0 ? { ...item, scope: "dynamic" } : item,
        ),
      },
    ],
    [
      "unknown partition",
      {
        ...promptPlan,
        partitions: promptPlan.partitions.map((item, index) =>
          index === 0 ? { ...item, id: "unknown" } : item,
        ),
      },
    ],
    ["missing cache key", { ...promptPlan, cache: cacheWithoutKey }],
    [
      "invalid cache type",
      { ...promptPlan, cache: { ...promptPlan.cache, optionSupported: "yes" } },
    ],
    ["unknown change reason", { ...promptPlan, changeReasons: ["mystery"] }],
    ["extra root property", { ...promptPlan, extra: true }],
    [
      "extra partition property",
      {
        ...promptPlan,
        partitions: promptPlan.partitions.map((item, index) =>
          index === 0 ? { ...item, extra: true } : item,
        ),
      },
    ],
  ];
  for (const [label, invalid] of invalidPromptPlans) {
    assert.notDeepEqual(
      errorsFor(invalid, promptPlanSchema),
      [],
      `promptPlan: ${label}`,
    );
  }
  const usageParams = {
    usage: {
      inputTokens: 12,
      outputTokens: 4,
      cacheReadTokens: 0,
      cacheWriteTokens: 0,
      totalTokens: 16,
    },
  };
  assert.deepEqual(
    errorsFor({ ...usageParams, promptPlan }, schema.$defs.usageUpdated),
    [],
  );
  assert.deepEqual(
    errorsFor(usageParams, schema.$defs.usageUpdated),
    [],
  );
  assert.notDeepEqual(
    errorsFor(
      { ...usageParams, promptPlan: { ...promptPlan, extra: true } },
      schema.$defs.usageUpdated,
    ),
    [],
  );
  const sessionFixture = JSON.parse(
    readFileSync(path.join(REPOSITORY_ROOT, "fixtures", "mbp", "session.json"), {
      encoding: "utf8",
    }),
  );
  const sessionWithPromptPlan = sessionFixture.cases.find(
    (item) => item.name === "session_get_with_prompt_plan",
  ).response.result;
  assert.deepEqual(
    errorsFor(sessionWithPromptPlan, schema.$defs.sessionResult),
    [],
  );
  assert.equal(
    sessionWithPromptPlan.promptPlan.stablePrefixDigest,
    promptStablePrefixDigest(sessionWithPromptPlan.promptPlan),
  );
  const eventFixture = JSON.parse(
    readFileSync(path.join(REPOSITORY_ROOT, "fixtures", "mbp", "events.json"), {
      encoding: "utf8",
    }),
  );
  const promptPlanEvent = eventFixture.cases.find(
    (item) => item.name === "usage_updated_prompt_plan",
  ).frame.params.promptPlan;
  assert.equal(
    promptPlanEvent.stablePrefixDigest,
    promptStablePrefixDigest(promptPlanEvent),
  );
  assert.deepEqual(
    promptPlanEvent.partitions.map((partition) => partition.digest),
    sessionWithPromptPlan.promptPlan.partitions.map((partition) => partition.digest),
  );
  assert.equal(promptPlanEvent.dynamicDigest, promptPlanEvent.partitions[5].digest);
  const legacySessionResult = { ...sessionWithPromptPlan };
  delete legacySessionResult.promptPlan;
  assert.deepEqual(
    errorsFor(legacySessionResult, schema.$defs.sessionResult),
    [],
  );

  const attachments = schema.$defs.attachments;
  assert.deepEqual(
    errorsFor(
      [
        { kind: "file", path: "notes.txt" },
        { kind: "image", path: "photo.png", mime: "image/png", sizeBytes: 12 },
      ],
      attachments,
    ),
    [],
  );
  assert.deepEqual(
    errorsFor(
      [
        {
          kind: "image",
          path: "large.png",
          mime: "image/png",
          sizeBytes: 1024,
          width: 2048,
          height: 2048,
          detail: "high",
        },
        { kind: "image", path: "small.png", width: 64, height: 64, detail: "auto" },
      ],
      attachments,
    ),
    [],
  );
  for (const [field, invalid] of [
    ["detail", "medium"],
    ["width", -1],
    ["width", 1.5],
    ["height", "64"],
  ]) {
    assert.notDeepEqual(
      errorsFor(
        [{ kind: "image", path: "photo.png", [field]: invalid }],
        attachments,
      ),
      [],
      `attachment ${field}=${JSON.stringify(invalid)}`,
    );
  }

  const providerFrame = (models) => ({
    jsonrpc: "2.0",
    id: 1,
    method: "config/providers/set",
    params: {
      providers: [
        {
          id: "p1",
          kind: "openai-compatible",
          baseUrl: "http://127.0.0.1:8080/v1",
          models,
        },
      ],
    },
  });
  const legacyModels = [{ id: "m1", contextWindow: 8192, maxOutput: 1024 }];
  assert.deepEqual(errorsFor(providerFrame(legacyModels)), []);
  for (const profile of ["generic-v1", "compact-v1", "dense-v1"]) {
    assert.deepEqual(
      errorsFor(providerFrame([{ ...legacyModels[0], tokenCounter: profile }])),
      [],
      `tokenCounter=${profile}`,
    );
  }
  for (const invalid of ["unknown-v1", 7, null]) {
    assert.notDeepEqual(
      errorsFor(providerFrame([{ ...legacyModels[0], tokenCounter: invalid }])),
      [],
      `tokenCounter=${JSON.stringify(invalid)}`,
    );
  }
});
