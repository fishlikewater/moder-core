import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import {
  CONTEXT_SCENARIO_IDS,
  runContextScenario,
} from "../eval/context-scenarios.mjs";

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

test("context engine fails instead of skipping when the native binary is missing", async () => {
  const missing = path.join(REPOSITORY_ROOT, "_build", "missing-e02", BINARY_NAME);
  assert.equal(existsSync(missing), false);
  await assert.rejects(
    () => runContextScenario({
      scenario: "text-profiles",
      binaryPath: missing,
    }),
    (error) => error?.code === "binary_missing",
  );
});

test("context engine native scenarios require the built manifest contract", () => {
  assert.equal(existsSync(DIST_BINARY), true, "native dist binary must be built first");
  assert.equal(existsSync(DIST_MANIFEST), true, "dist manifest must be built first");
  const manifest = JSON.parse(readFileSync(DIST_MANIFEST, { encoding: "utf8" }));
  assert.equal(manifest.version, "0.1.11");
  assert.equal(manifest.mbpVersion, "mbp/1");
  assert.equal(manifest.platform, PLATFORM_DIRECTORY);
});

for (const scenario of CONTEXT_SCENARIO_IDS) {
  test(`real native Core context scenario: ${scenario}`, { timeout: 60_000 }, async () => {
    assert.equal(existsSync(DIST_BINARY), true, "native dist binary must be built first");
    const result = await runContextScenario({
      scenario,
      binaryPath: DIST_BINARY,
      timeoutMs: 30_000,
    });
    assert.equal(result.ok, true);
    assert.equal(result.scenario, scenario);
    assert.equal(result.serverInfo.name, "moder-core");
    assert.equal(result.serverInfo.version, "0.1.11");
    assert.equal(result.serverInfo.platform, process.platform);
    assert.equal(["x64", "arm64"].includes(result.serverInfo.arch), true);
    if (scenario === "text-profiles") {
      assert.equal(result.details.requestCount, 4);
      assert.equal(result.details.invalidTokenCounterRejected, true);
      const observed = result.details.estimated;
      assert.equal(observed["ctx-dense"].estimated > observed["ctx-generic"].estimated, true);
      assert.equal(observed["ctx-generic"].estimated > observed["ctx-compact"].estimated, true);
      assert.equal(observed["ctx-fallback"].estimated, observed["ctx-generic"].estimated);
      assert.equal(observed["ctx-fallback"].counterSource, "generic-fallback");
      assert.equal(observed["ctx-compact"].counterSource, "model-profile");
    } else if (scenario === "image-detail") {
      assert.equal(result.details.requestCount, 7);
      assert.equal(result.details.invalidDetailRejected, true);
      assert.deepEqual(
        result.details.cases.map((item) => item.tokens),
        [256, 256, 426, 936, 256, 936],
      );
      assert.deepEqual(
        result.details.cases.map((item) => [item.width, item.height]),
        [[64, 64], [64, 64], [64, 64], [2048, 2048], [2048, 2048], [2048, 2048]],
      );
      assert.equal(result.details.bytesFallbackTokens, 256);
    } else if (scenario === "model-switch-unknown") {
      assert.equal(result.details.requestCount, 3);
      assert.equal(result.details.unknownWindowRemainsUnknown, true);
      assert.deepEqual(result.details.models, ["ctx-generic", "ctx-unknown", "ctx-model-c"]);
    } else if (scenario === "config-reconfigure") {
      assert.equal(result.details.requestCount, 1);
      assert.equal(result.details.windowTokens, 0);
      assert.equal(result.details.windowSource, "unknown");
      assert.equal(result.details.counterProfile, "dense-v1");
      assert.equal(result.details.measurementSource, "stale");
      assert.equal(result.details.accountingComplete, false);
      assert.equal(result.details.nextRequestBudgetTokens, 0);
      assert.equal(result.details.snapshotModel, "e02-loopback/ctx-generic");
    } else if (scenario === "cache-hit") {
      assert.equal(result.details.requestCount, 3);
      assert.equal(result.details.cachedReadTokens, 250);
      assert.equal(result.details.logicalUsedTokens >= 1000, true);
      assert.equal(result.details.incompleteUsageDidNotAnchor, true);
    } else if (scenario === "tool-turn-incremental") {
      assert.equal(result.details.requestCount, 2);
      assert.equal(result.details.toolResultMessages, 1);
      assert.equal(result.details.measuredPromptTokens, 1200);
      assert.equal(result.details.incrementalTokens > 0, true);
    } else if (scenario === "manual-compaction") {
      assert.equal(result.details.requestCount, 3);
      assert.equal(result.details.compressionSavingsTokens > 0, true);
      assert.equal(result.details.summaryContextAccountingComplete, true);
      assert.equal(result.details.nextTurnReanchored, true);
    } else if (scenario === "post-compaction-switch") {
      assert.equal(result.details.requestCount, 2);
      assert.equal(result.details.windowTokens, 4096);
      assert.equal(result.details.measurementSource, "stale");
      assert.equal(result.details.accountingComplete, false);
      assert.equal(result.details.nextRequestBudgetTokens, 0);
      assert.equal(result.details.snapshotModel, "e02-loopback/ctx-generic");
    } else if (scenario === "identity-collision") {
      assert.equal(result.details.requestCount, 3);
      assert.equal(result.details.measuredSwitchSource, "stale");
      assert.equal(result.details.measuredSwitchComplete, false);
      assert.equal(result.details.measuredSwitchBudget, 0);
      assert.equal(result.details.measuredSnapshotProviderId, "e02/collision");
      assert.equal(result.details.measuredSnapshotModelId, "m");
      assert.equal(result.details.compactedSwitchSource, "stale");
      assert.equal(result.details.compactedSwitchComplete, false);
      assert.equal(result.details.compactedSwitchBudget, 0);
      assert.equal(result.details.compactedSnapshotProviderId, "e02/collision");
      assert.equal(result.details.compactedSnapshotModelId, "m");
    }
  });
}
