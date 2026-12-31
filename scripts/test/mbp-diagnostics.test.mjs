import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import vm from "node:vm";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");

function nativeBinaryCandidates(root, platform, override) {
  const packageDir = platform === "win32"
    ? "win32-x64"
    : platform === "darwin"
      ? "darwin-arm64"
      : "linux-x64";
  const executable = platform === "win32" ? "moder-core.exe" : "moder-core";
  return [
    override,
    path.join(root, "dist", packageDir, executable),
    path.join(root, "_build", "native", "release", "build", "cmd", "main", platform === "win32" ? "main.exe" : "main"),
  ].filter(Boolean);
}

function selectNativeBinary(root, platform, override, required) {
  const candidates = nativeBinaryCandidates(root, platform, override);
  const binary = candidates.find((candidate) => existsSync(candidate));
  if (!binary && required) {
    throw new Error(
      `native offline CLI smoke requires a ${platform} binary; checked ${candidates.join(", ")}`,
    );
  }
  return binary;
}

test("offline playground is local fixture-only and has no execution entry", () => {
  const page = readFileSync(path.join(ROOT, "docs", "developers.html"), { encoding: "utf8" });
  const script = readFileSync(path.join(ROOT, "docs", "assets", "playground.js"), { encoding: "utf8" });
  assert.match(page, /id="playground"/);
  assert.match(page, /assets\/playground\.js/);
  assert.match(script, /assets\/mbp-reference\.generated\.json/);
  assert.doesNotMatch(script, /https?:\/\//);
  assert.doesNotMatch(script, /\b(?:spawn|exec|shell|process\.env)\b/);
});

test("offline playground validates known methods and locates unknown methods", () => {
  const script = readFileSync(path.join(ROOT, "docs", "assets", "playground.js"), { encoding: "utf8" });
  const reference = JSON.parse(
    readFileSync(path.join(ROOT, "docs", "assets", "mbp-reference.generated.json"), {
      encoding: "utf8",
    }),
  );
  const elements = new Map([
    ["playground-input", { value: "" }],
    ["playground-output", { textContent: "", classList: { toggle() {} } }],
  ]);
  const context = {
    document: {
      getElementById: (id) => elements.get(id) ?? null,
      querySelector: () => ({ addEventListener() {} }),
    },
  };
  context.globalThis = context;
  vm.runInNewContext(script, context);
  const playground = context.ModerPlayground;
  assert.ok(playground);
  const initialize = reference.methods.find((entry) => entry.name === "initialize");
  assert.ok(initialize?.examples.some((entry) => entry.frame));
  assert.equal(
    playground.validateFrame(
      { jsonrpc: "2.0", id: 1, method: "initialize", params: { protocolVersion: "mbp/1" } },
      reference,
    ).method.name,
    "initialize",
  );
  assert.throws(
    () =>
      playground.validateFrame(
        { jsonrpc: "2.0", id: 1, method: "unknown/method", params: {} },
        reference,
      ),
    /E_METHOD_UNKNOWN at \$\.method/,
  );
  assert.throws(
    () =>
      playground.validateFrame(
        { jsonrpc: "2.0", id: 1, method: "turn/start", params: {} },
        reference,
      ),
    /E_REQUIRED at \$\.params\.sessionId/,
  );
  assert.throws(
    () =>
      playground.validateFrame(
        {
          jsonrpc: "2.0",
          id: 1,
          method: "turn/start",
          params: { sessionId: 7, input: { text: "hello" } },
        },
        reference,
      ),
    /E_TYPE at \$\.params\.sessionId/,
  );
  assert.throws(
    () =>
      playground.validateFrame(
        { jsonrpc: "2.0", id: 1, method: "mcp/status", params: { unexpected: true } },
        reference,
      ),
    /E_MAX_PROPERTIES at \$\.params/,
  );
  assert.throws(
    () =>
      playground.validateFrame(
        {
          jsonrpc: "2.0",
          id: 1,
          method: "session/create",
          params: { workspaceId: "w", parentSessionId: 7 },
        },
        reference,
      ),
    /E_TYPE at \$\.params\.parentSessionId/,
  );
});

test("diagnostics page has explicit offline and sensitive-data boundaries", () => {
  const page = readFileSync(path.join(ROOT, "docs", "developers.html"), { encoding: "utf8" });
  assert.match(page, /不连接模型、不读取凭证、不执行命令/);
  assert.match(page, /所有样例都可以离线阅读/);
});

test("native offline CLI smoke emits parseable contract when a binary is available", async (t) => {
  const binary = selectNativeBinary(
    ROOT,
    process.platform,
    process.env.MODER_CORE_BINARY,
    process.env.MODER_REQUIRE_NATIVE_SMOKE === "1",
  );
  if (!binary) {
    t.skip("native binary is not available in this source-only test run");
    return;
  }
  const { spawnSync } = await import("node:child_process");
  for (const args of [["capabilities", "--json"], ["schema", "--json"], ["doctor", "--offline"]]) {
    const result = spawnSync(binary, args, { encoding: "utf8" });
    assert.equal(result.status, 0, `${args.join(" ")} failed: ${result.stderr}`);
    const payload = JSON.parse(result.stdout);
    assert.equal(payload.offline, true);
  }
});

test("required native smoke rejects missing binaries instead of skipping", () => {
  assert.throws(
    () => selectNativeBinary(path.join(ROOT, ".missing-native-smoke"), "darwin", undefined, true),
    /native offline CLI smoke requires a darwin binary/,
  );
  assert.match(
    nativeBinaryCandidates(ROOT, "darwin", undefined).join("\n"),
    /dist[\\/]darwin-arm64[\\/]moder-core(?:\r?\n|$)/,
  );
});
