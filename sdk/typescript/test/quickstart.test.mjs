import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

const REPOSITORY_ROOT = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "../../..",
);
const PLATFORM_DIRECTORIES = Object.freeze({
  "win32-x64": "win32-x64",
  "linux-x64": "linux-x64",
  "darwin-arm64": "darwin-arm64",
});
const PLATFORM_DIRECTORY = PLATFORM_DIRECTORIES[`${process.platform}-${process.arch}`];
const CORE_BINARY_NAME = process.platform === "win32" ? "moder-core.exe" : "moder-core";
const REAL_CORE_CANDIDATES = [
  ...(PLATFORM_DIRECTORY ? [path.join(REPOSITORY_ROOT, "dist", PLATFORM_DIRECTORY, CORE_BINARY_NAME)] : []),
  path.join(
    REPOSITORY_ROOT,
    "_build",
    "native",
    "release",
    "build",
    "cmd",
    "main",
    process.platform === "win32" ? "main.exe" : "main",
  ),
];
const EXPLICIT_REAL_CORE = process.env.MODER_CORE_BINARY;
const REAL_CORE = EXPLICIT_REAL_CORE ||
  REAL_CORE_CANDIDATES.find((candidate) => existsSync(candidate)) ||
  REAL_CORE_CANDIDATES[0];
const REQUIRE_NATIVE_SMOKE = process.env.MODER_REQUIRE_NATIVE_SMOKE === "1";
const REAL_CORE_SKIP_REASON =
  !EXPLICIT_REAL_CORE && !REQUIRE_NATIVE_SMOKE && !existsSync(REAL_CORE)
    ? `native Core binary not built at ${REAL_CORE_CANDIDATES.join(", ")}; run node scripts/build.mjs or set MODER_CORE_BINARY`
    : false;
const QUICKSTART = path.join(
  REPOSITORY_ROOT,
  "sdk",
  "typescript",
  "dist",
  "examples",
  "quickstart.js",
);

test(
  "quickstart runs a real Core turn against the loopback model",
  { skip: REAL_CORE_SKIP_REASON, timeout: 30_000 },
  () => {
    assert.equal(
      existsSync(REAL_CORE),
      true,
      `native Core binary is required for the loopback quickstart: ${REAL_CORE}`,
    );
    assert.equal(
      existsSync(QUICKSTART),
      true,
      `compiled quickstart is required at ${QUICKSTART}; run npm --prefix sdk/typescript run build`,
    );
    const child = spawnSync(process.execPath, [QUICKSTART], {
      cwd: REPOSITORY_ROOT,
      env: { ...process.env, MODER_CORE: REAL_CORE },
      encoding: "utf8",
      timeout: 25_000,
      maxBuffer: 1024 * 1024,
      windowsHide: true,
    });
    assert.equal(
      child.error,
      undefined,
      `quickstart could not start: ${child.error?.message ?? "unknown error"}`,
    );
    assert.equal(
      child.status,
      0,
      `quickstart failed (status=${child.status}, signal=${child.signal})\nstdout:\n${child.stdout}\nstderr:\n${child.stderr}`,
    );
    let result;
    try {
      result = JSON.parse(child.stdout.trim());
    } catch {
      assert.fail(`quickstart must print one JSON result, got:\n${child.stdout}`);
    }
    assert.equal(result.coreName, "moder-core");
    assert.equal(result.stopReason, "end_turn");
    assert.equal(result.streamedText, "环回模型已连接");
    assert.equal(result.completedText, "环回模型已连接");
    assert.equal(result.loopbackRequests, 1);
    assert.equal(result.requestedModel, "loopback-model");
    assert.equal(result.requestedPrompt, true);
    assert.equal(result.requestedStream, true);
  },
);
