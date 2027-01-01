import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  copyFileSync,
  existsSync,
  mkdtempSync,
  mkdirSync,
  readdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import {
  BaselineError,
  parseBaselineArgs,
  parseGnuTimeRss,
  runRuntimeBaseline,
  validateServerInfo,
} from "../eval/runtime-baseline.mjs";
import {
  runEvaluationTrial,
  SCENARIO_EXPECTATIONS,
  SCENARIO_IDS,
  SENSITIVE_MARKERS,
} from "../eval/runtime-scenarios.mjs";
import { summarizeTrials } from "../eval/runtime-trace.mjs";

const REPOSITORY_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const PLATFORM_DIRECTORY = `${process.platform}-${process.arch}`;
const BINARY_NAME = process.platform === "win32" ? "moder-core.exe" : "moder-core";
const DIST_DIRECTORY = path.join(REPOSITORY_ROOT, "dist", PLATFORM_DIRECTORY);
const DIST_BINARY = path.join(DIST_DIRECTORY, BINARY_NAME);
const DIST_MANIFEST = path.join(DIST_DIRECTORY, "manifest.json");
const BASELINE_SCRIPT = path.join(REPOSITORY_ROOT, "scripts", "eval", "runtime-baseline.mjs");

function sha256(filePath) {
  return createHash("sha256").update(readFileSync(filePath)).digest("hex");
}

function temporaryRoot(prefix) {
  return mkdtempSync(path.join(os.tmpdir(), prefix));
}

function writeUtf8(filePath, text) {
  writeFileSync(filePath, text, { encoding: "utf8" });
}

function cleanup(directory) {
  rmSync(directory, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
}

function residualCoreProcesses() {
  if (process.platform === "win32") {
    const result = spawnSync(
      "tasklist",
      ["/FI", "IMAGENAME eq moder-core.exe", "/FO", "CSV", "/NH"],
      { encoding: "utf8", windowsHide: true },
    );
    return result.stdout.split(/\r?\n/).filter((line) => /"moder-core\.exe"/i.test(line)).length;
  }
  const result = spawnSync("ps", ["-eo", "comm"], { encoding: "utf8" });
  return result.stdout.split(/\r?\n/).filter((line) => path.basename(line.trim()) === "moder-core").length;
}

function temporaryRuntimeDirectories() {
  return readdirSync(os.tmpdir()).filter((name) => name.startsWith("moder-e01-")).sort();
}

function assertNoSensitiveText(label, text) {
  for (const marker of SENSITIVE_MARKERS) {
    assert.equal(text.includes(marker), false, `${label} leaked a synthetic sensitive marker`);
  }
}

function recordsFor(traceText, scenario) {
  const lines = traceText.trim().split(/\r?\n/).filter((line) => line.length > 0);
  const records = lines.map((line) => JSON.parse(line));
  for (const record of records) {
    assert.equal(typeof record.type, "string");
    assert.equal(typeof record.trial, "number");
    assert.equal(typeof record.scenario, "string");
  }
  return records.filter((record) => record.scenario === scenario);
}

test("parses baseline flags and GNU time peak RSS defensively", () => {
  const cwd = path.resolve("e01-arg-test-root");
  const options = parseBaselineArgs(
    ["--repeats", "5", "--out-dir", "relative-output", "--require-manifest", "--require-peak-rss"],
    cwd,
  );
  assert.equal(options.repeats, 5);
  assert.equal(options.outDir, path.resolve(cwd, "relative-output"));
  assert.equal(options.requireManifest, true);
  assert.equal(options.requirePeakRss, true);
  assert.equal(parseBaselineArgs([], cwd).repeats, 3);
  for (const invalid of [["--repeats", "0"], ["--repeats", "11"], ["--repeats", "x"], ["--unknown"]]) {
    assert.throws(
      () => parseBaselineArgs(invalid, cwd),
      (error) => error instanceof BaselineError && error.code !== "",
    );
  }
  assert.equal(parseGnuTimeRss(" 4096\n"), 4096);
  for (const invalid of ["", "0", "-1", "1.5", "4096 KB", "not-a-number"]) {
    assert.equal(parseGnuTimeRss(invalid), null);
  }
  assert.equal(parseGnuTimeRss(undefined), null);
});

test("keeps Core-reported architecture when valid without overwriting host architecture", () => {
  const reported = {
    name: "moder-core",
    version: "0.1.11",
    platform: "darwin",
    arch: "x64",
  };
  assert.deepEqual(
    validateServerInfo(reported, { manifestVersion: "0.1.11", platform: "darwin" }),
    reported,
  );
  for (const invalid of [
    { ...reported, name: "other-core" },
    { ...reported, platform: "linux" },
    { ...reported, arch: "" },
    { ...reported, arch: "aarch64" },
    { ...reported, arch: "constructor" },
    { ...reported, version: "not-semver" },
  ]) {
    assert.throws(
      () => validateServerInfo(invalid, { manifestVersion: "0.1.11", platform: "darwin" }),
      (error) => error instanceof BaselineError && error.code === "invalid_server_info",
    );
  }
  assert.throws(
    () => validateServerInfo(reported, { manifestVersion: "0.1.12", platform: "darwin" }),
    (error) => error instanceof BaselineError && error.code === "manifest_version_mismatch",
  );
  assert.throws(
    () => validateServerInfo(null, { manifestVersion: null, platform: "darwin" }),
    (error) => error instanceof BaselineError && error.code === "invalid_server_info",
  );
});

test("runs all five real native scenarios with bounded metrics and clean artifacts", async () => {
  assert.equal(existsSync(DIST_BINARY), true, "native dist binary must be built first");
  const manifest = JSON.parse(readFileSync(DIST_MANIFEST, "utf8"));
  const beforeDirectories = temporaryRuntimeDirectories();
  const beforeProcesses = residualCoreProcesses();
  const tempRoot = temporaryRoot("e01-baseline-normal-");
  try {
    const outDir = path.join(tempRoot, "out");
    const checkoutSha = manifest.commit.padEnd(40, "0");
    const run = await runRuntimeBaseline({
      binaryPath: DIST_BINARY,
      outDir,
      repeats: 1,
      env: {},
      checkoutSha,
      requirePeakRss: process.platform === "linux",
    });
    const { report, reportPath, tracePath } = run;
    assert.equal(report.ok, true);
    assert.equal(report.schemaVersion, 1);
    assert.equal(report.traceSchemaVersion, 1);
    assert.equal(report.scenarioSetVersion, 1);
    assert.equal(report.runtime.node, process.version);
    assert.equal(report.runtime.platform, process.platform);
    assert.equal(report.runtime.arch, process.arch);
    assert.equal(report.configuration.repeats, 1);
    assert.equal(report.configuration.requirePeakRss, process.platform === "linux");
    assert.equal(report.binary.sha256, sha256(DIST_BINARY));
    assert.equal(report.binary.serverInfo.name, "moder-core");
    assert.equal(report.binary.serverInfo.version, manifest.version);
    assert.equal(report.binary.serverInfo.platform, process.platform);
    assert.equal(["x64", "arm64", "ia32"].includes(report.binary.serverInfo.arch), true);
    assert.equal(report.binary.manifest.present, true);
    assert.equal(report.binary.manifest.commit, manifest.commit);
    assert.equal(report.binary.manifest.version, manifest.version);
    assert.equal(report.binary.manifest.platform, PLATFORM_DIRECTORY);
    assert.equal(report.binary.manifest.mbpVersion, "mbp/1");
    assert.equal(report.binary.manifest.reason, null);
    assert.equal(report.summary.scenarioCount, SCENARIO_IDS.length);
    assert.equal(report.summary.trialCount, SCENARIO_IDS.length);
    assert.equal(report.summary.passedTrials, SCENARIO_IDS.length);
    assert.equal(report.summary.allOk, true);
    assert.deepEqual(report.failures, []);

    const reportText = readFileSync(reportPath, "utf8");
    const traceText = readFileSync(tracePath, "utf8");
    assert.equal(reportText.includes(REPOSITORY_ROOT), false);
    assert.equal(traceText.includes(REPOSITORY_ROOT), false);
    assertNoSensitiveText("report.json", reportText);
    assertNoSensitiveText("trace.jsonl", traceText);
    for (const raw of ["sess_e01_root", "e01-allowed-", "E01 synthetic compacted summary.", "E01 retry scenario completed."]) {
      assert.equal(reportText.includes(raw), false, `report leaked ${raw}`);
      assert.equal(traceText.includes(raw), false, `trace leaked ${raw}`);
    }

    for (const scenarioId of SCENARIO_IDS) {
      const expected = SCENARIO_EXPECTATIONS[scenarioId];
      const group = report.summary.scenarios.find((item) => item.scenario === scenarioId);
      const trial = report.trials.find((item) => item.scenario === scenarioId);
      assert.ok(group && trial, `missing scenario ${scenarioId}`);
      assert.equal(group.trials, 1);
      assert.equal(group.passedTrials, 1);
      assert.equal(group.expectationMatches, 1);
      assert.equal(group.expectationMatchRate, 1);
      assert.equal(group.businessSuccesses, expected.businessSuccess ? 1 : 0);
      assert.equal(group.businessSuccessRate, expected.businessSuccess ? 1 : 0);
      for (const key of [
        "requests", "modelRequests", "compactionRequests", "retries", "invalidRetries",
        "turnsStarted", "turnsCompleted", "toolCalls", "approvals", "compactions",
        "confirmedCompactions",
      ]) {
        assert.equal(group.counts[key], expected[key], `${scenarioId}.${key}`);
        assert.equal(trial.metrics[key], expected[key], `${scenarioId}.metrics.${key}`);
      }
      if (expected.tokens === null) {
        assert.equal(group.tokens.samples, 0);
        assert.equal(group.usageCompleteTrials, 0);
        assert.equal(trial.metrics.tokens, null);
        assert.equal(trial.metrics.usageComplete, null);
        assert.ok(trial.missing.includes("usage_not_reported"));
      } else {
        assert.equal(group.tokens.samples, 1);
        assert.equal(group.usageCompleteTrials, 1);
        assert.deepEqual(
          {
            inputTokens: group.tokens.inputTokens,
            outputTokens: group.tokens.outputTokens,
            cacheReadTokens: group.tokens.cacheReadTokens,
            cacheWriteTokens: group.tokens.cacheWriteTokens,
          },
          expected.tokens,
        );
        assert.deepEqual(trial.metrics.tokens, expected.tokens);
        assert.equal(trial.metrics.usageComplete, true);
        assert.equal(trial.metrics.providerTelemetry.entries > 0, true);
      }
      assert.deepEqual(trial.metrics.providerOutcomes, expected.providerOutcomes);
      const expectedRounds = {
        "retry-success": 1,
        "goal-approval-subagent": 3,
        "manual-compaction": 2,
        "cancel-provider": 1,
        "fatal-provider": 1,
      }[scenarioId];
      assert.equal(trial.metrics.providerRounds, expectedRounds);
      const expectedStop = scenarioId === "cancel-provider"
        ? "cancelled"
        : (scenarioId === "fatal-provider" ? "error" : "end_turn");
      assert.equal(trial.stopReason, expectedStop);
      assert.deepEqual(group.stopReasons, { [expectedStop]: 1 });
      if (process.platform === "linux") {
        assert.equal(trial.metrics.peakRssSource, "gnu-time");
        assert.equal(Number.isSafeInteger(trial.metrics.peakRssKiB) && trial.metrics.peakRssKiB > 0, true);
        assert.equal(group.peakRssKiB.samples, 1);
        assert.equal(group.peakRssKiB.unit, "KiB");
      } else {
        assert.equal(trial.metrics.peakRssKiB, null);
        assert.equal(trial.metrics.peakRssSource, "unsupported_platform");
        assert.equal(group.peakRssKiB.samples, 0);
        assert.equal(group.peakRssKiB.median, null);
      }
    }
    const retryGroup = report.summary.scenarios.find((item) => item.scenario === "retry-success");
    assert.equal(retryGroup.latency.firstTextMs.samples, 1);
    assert.equal(retryGroup.latency.firstTextMs.unit, "ms");
    const goalGroup = report.summary.scenarios.find((item) => item.scenario === "goal-approval-subagent");
    assert.equal(goalGroup.latency.firstTextMs.samples, 1);
    assert.equal(goalGroup.latency.approvalWaitMs.samples, 3);
    assert.equal(goalGroup.latency.toolDurationMs.samples, 3);
    assert.equal(goalGroup.latency.approvalWaitMs.unit, "ms");
    const cancelGroup = report.summary.scenarios.find((item) => item.scenario === "cancel-provider");
    assert.equal(cancelGroup.latency.firstTextMs.samples, 0);
    assert.equal(cancelGroup.latency.firstTextMs.median, null);
    assert.equal(cancelGroup.latency.cancelMs.samples, 1);
    assert.equal(cancelGroup.latency.cancelMs.unit, "ms");

    const retryRecords = recordsFor(traceText, "retry-success");
    const retryAttempts = retryRecords.filter((record) => record.type === "provider");
    assert.equal(retryAttempts.length, 2);
    assert.equal(retryAttempts[0].round, retryAttempts[1].round);
    assert.equal(retryAttempts[0].attempt, 1);
    assert.equal(retryAttempts[0].outcome, "retryable_failure");
    assert.equal(retryAttempts[1].attempt, 2);
    assert.equal(retryAttempts[1].outcome, "success");
    assert.equal(retryAttempts[1].turn, "turn-1");

    const goalRecords = recordsFor(traceText, "goal-approval-subagent");
    const turnStarts = goalRecords.filter((record) => record.type === "turn" && record.action === "started");
    const turnEnds = goalRecords.filter((record) => record.type === "turn" && record.action === "completed");
    assert.equal(turnStarts.length, 2);
    assert.equal(turnEnds.length, 2);
    assert.equal(turnStarts.find((record) => record.turn === "turn-1").session, "session-1");
    assert.equal(turnStarts.find((record) => record.turn === "turn-1").hostInitiated, true);
    assert.equal(turnStarts.find((record) => record.turn === "turn-2").session, "session-2");
    assert.equal(turnStarts.find((record) => record.turn === "turn-2").hostInitiated, false);
    assert.equal(turnEnds.every((record) => record.stopReason === "end_turn" && record.ok === true), true);
    const subagentRecords = goalRecords.filter((record) => record.type === "subagent");
    assert.equal(subagentRecords.some((record) => record.status === "running"), true);
    assert.equal(subagentRecords.some((record) => record.status === "completed"), true);
    for (const record of subagentRecords) {
      assert.equal(record.parentTurn, "turn-1");
      assert.equal(record.childSession, "session-2");
      assert.equal(record.session, "session-1");
    }
    const toolsStarted = goalRecords.filter((record) => record.type === "tool" && record.action === "started");
    const toolsCompleted = goalRecords.filter((record) => record.type === "tool" && record.action === "completed");
    assert.deepEqual(toolsStarted.map((record) => record.class), ["write", "write", "task"]);
    assert.deepEqual(toolsCompleted.map((record) => record.ok), [true, false, true]);
    assert.equal(toolsCompleted[1].errorClass, "permission_denied");
    const approvalsResolved = goalRecords.filter((record) => record.type === "approval" && record.action === "resolved");
    assert.deepEqual(approvalsResolved.map((record) => record.decision), ["allow", "deny", "allow"]);
    assert.equal(approvalsResolved.every((record) => Number.isSafeInteger(record.waitMs) && record.waitMs >= 0), true);
    assert.deepEqual(
      goalRecords.filter((record) => record.type === "goal").map((record) => record.status),
      ["active", "paused", "completed"],
    );
    const goalAttempts = goalRecords.filter((record) => record.type === "provider");
    assert.equal(goalAttempts.length, 3);
    assert.equal(new Set(goalAttempts.map((record) => record.round)).size, 3);
    assert.equal(goalAttempts.every((record) => record.attempt === 1 && record.outcome === "success"), true);
    assert.equal(goalAttempts.filter((record) => record.session === "session-2").length, 1);
    assert.equal(goalAttempts.find((record) => record.session === "session-2").turn, "turn-2");

    const manualRecords = recordsFor(traceText, "manual-compaction");
    const manualAttempts = manualRecords.filter((record) => record.type === "provider");
    assert.equal(manualAttempts.length, 2);
    assert.equal(manualAttempts[0].operation, "model");
    assert.equal(manualAttempts[0].turn, "turn-1");
    assert.equal(manualAttempts[1].operation, "compaction");
    assert.equal(manualAttempts[1].turn, null);
    const committed = manualRecords.find((record) => record.type === "compaction" && record.action === "committed");
    const confirmed = manualRecords.find((record) => record.type === "compaction" && record.action === "confirmed");
    assert.ok(committed && confirmed);
    assert.equal(committed.summarySeq, confirmed.summarySeq);
    assert.equal(committed.session, confirmed.session);

    const cancelRecords = recordsFor(traceText, "cancel-provider");
    assert.equal(cancelRecords.filter((record) => record.type === "provider").length, 1);
    assert.equal(cancelRecords.find((record) => record.type === "provider").outcome, "aborted");
    assert.equal(cancelRecords.find((record) => record.type === "turn" && record.action === "completed").stopReason, "cancelled");
    assert.equal(cancelRecords.some((record) => record.type === "message"), false);

    const fatalRecords = recordsFor(traceText, "fatal-provider");
    assert.equal(fatalRecords.filter((record) => record.type === "provider").length, 1);
    assert.equal(fatalRecords.find((record) => record.type === "provider").outcome, "fatal_failure");
    const fatalTurn = fatalRecords.find((record) => record.type === "turn" && record.action === "completed");
    assert.equal(fatalTurn.stopReason, "error");
    assert.equal(fatalTurn.errorClass, "provider_error");
    assert.equal(fatalRecords.some((record) => record.type === "message"), false);
  } finally {
    cleanup(tempRoot);
  }
  assert.deepEqual(temporaryRuntimeDirectories(), beforeDirectories);
  assert.equal(residualCoreProcesses(), beforeProcesses);
});

test("CLI keeps stdout stderr and no-manifest reports sanitized", () => {
  const tempRoot = temporaryRoot("e01-baseline-cli-");
  try {
    const fixtureBinary = path.join(tempRoot, BINARY_NAME);
    copyFileSync(DIST_BINARY, fixtureBinary);
    const outDir = path.join(tempRoot, "out");
    const result = spawnSync(
      process.execPath,
      [BASELINE_SCRIPT, "--repeats", "1", "--out-dir", outDir],
      {
        cwd: REPOSITORY_ROOT,
        encoding: "utf8",
        env: { ...process.env, MODER_CORE_BINARY: fixtureBinary, GITHUB_SHA: "" },
      },
    );
    assert.equal(result.status, 0, result.stderr);
    assert.equal(result.signal, null);
    assert.equal(result.stderr, "");
    assertNoSensitiveText("stdout", result.stdout);
    assertNoSensitiveText("stderr", result.stderr);
    assert.equal(result.stdout.includes(fixtureBinary), false);
    const summary = JSON.parse(result.stdout.trim());
    assert.equal(summary.ok, true);
    assert.equal(summary.scenarioCount, 5);
    assert.equal(summary.trialCount, 5);
    assert.equal(summary.passedTrials, 5);
    const runDirectories = readdirSync(outDir);
    assert.equal(runDirectories.length, 1);
    const runDirectory = path.join(outDir, runDirectories[0]);
    const reportText = readFileSync(path.join(runDirectory, "report.json"), "utf8");
    const traceText = readFileSync(path.join(runDirectory, "trace.jsonl"), "utf8");
    assertNoSensitiveText("report.json", reportText);
    assertNoSensitiveText("trace.jsonl", traceText);
    const report = JSON.parse(reportText);
    assert.equal(report.ok, true);
    assert.equal(report.binary.sha256, sha256(fixtureBinary));
    assert.equal(report.binary.manifest.present, false);
    assert.equal(report.binary.manifest.commit, null);
    assert.equal(report.binary.manifest.reason, "manifest_missing");
    assert.equal(report.binary.serverInfo.name, "moder-core");
    assert.equal(reportText.includes(fixtureBinary), false);
    if (process.platform === "linux") {
      assert.equal(report.trials.every((trial) => (
        trial.metrics.peakRssSource === "gnu-time" && trial.metrics.peakRssKiB > 0
      )), true);
    } else {
      assert.equal(report.trials.every((trial) => (
        trial.metrics.peakRssSource === "unsupported_platform" && trial.metrics.peakRssKiB === null
      )), true);
    }

    const missingOut = path.join(tempRoot, "missing-out");
    const missing = spawnSync(
      process.execPath,
      [BASELINE_SCRIPT, "--repeats", "1", "--out-dir", missingOut],
      {
        cwd: REPOSITORY_ROOT,
        encoding: "utf8",
        env: { ...process.env, MODER_CORE_BINARY: path.join(tempRoot, "does-not-exist.exe") },
      },
    );
    assert.equal(missing.status, 1);
    assert.equal(missing.stdout, "");
    assert.equal(missing.stderr, "E01_ERROR missing_core_binary\n");
    assert.equal(existsSync(missingOut), false);
  } finally {
    cleanup(tempRoot);
  }
});

test("rejects missing required declarations and mismatched binary or manifest identity", async () => {
  const tempRoot = temporaryRoot("e01-baseline-invalid-");
  try {
    const baseManifest = JSON.parse(readFileSync(DIST_MANIFEST, "utf8"));
    const fixtureDirectory = path.join(tempRoot, "fixture");
    const fixtureBinary = path.join(fixtureDirectory, BINARY_NAME);
    const fixtureManifest = path.join(fixtureDirectory, "manifest.json");
    rmSync(fixtureDirectory, { recursive: true, force: true });
    mkdirSync(fixtureDirectory, { recursive: true });
    copyFileSync(DIST_BINARY, fixtureBinary);
    const binarySha = sha256(fixtureBinary);

    async function expectFailure(manifestOverride, expectedCode, extra = {}) {
      if (manifestOverride === undefined) {
        rmSync(fixtureManifest, { force: true });
      } else if (typeof manifestOverride === "string") {
        writeUtf8(fixtureManifest, manifestOverride);
      } else {
        writeUtf8(fixtureManifest, `${JSON.stringify(manifestOverride, null, 2)}\n`);
      }
      const outDir = path.join(tempRoot, `out-${expectedCode}-${Math.random().toString(16).slice(2)}`);
      await assert.rejects(
        runRuntimeBaseline({
          binaryPath: fixtureBinary,
          outDir,
          repeats: 1,
          env: {},
          ...extra,
        }),
        (error) => error instanceof BaselineError && error.code === expectedCode,
        `expected ${expectedCode}`,
      );
      assert.equal(existsSync(outDir), false, `${expectedCode} must not emit a successful report`);
    }

    await expectFailure(undefined, "manifest_required", { requireManifest: true });
    await expectFailure("{not-json", "manifest_invalid");
    await expectFailure({ ...baseManifest, name: "other-core" }, "manifest_invalid");
    await expectFailure({ ...baseManifest, binary: "other-core" }, "manifest_invalid");
    await expectFailure({ ...baseManifest, binarySha256: "0".repeat(64) }, "manifest_digest_mismatch");
    await expectFailure({ ...baseManifest, platform: "other-unknown" }, "manifest_platform_mismatch");
    await expectFailure({ ...baseManifest, mbpVersion: "mbp/2" }, "manifest_invalid");
    await expectFailure({ ...baseManifest, binarySha256: binarySha, version: "9.9.9" }, "manifest_version_mismatch");

    const commitMismatchOut = path.join(tempRoot, "commit-mismatch");
    await assert.rejects(
      runRuntimeBaseline({
        binaryPath: fixtureBinary,
        outDir: commitMismatchOut,
        repeats: 1,
        env: {},
        checkoutSha: baseManifest.commit.startsWith("0") ? "1".repeat(40) : "0".repeat(40),
      }),
      (error) => error instanceof BaselineError && error.code === "manifest_commit_mismatch",
    );
    assert.equal(existsSync(commitMismatchOut), false);
  } finally {
    cleanup(tempRoot);
  }
});

test("fails closed when required Core peak RSS measurement is unavailable", async () => {
  const tempRoot = temporaryRoot("e01-baseline-rss-");
  try {
    const outDir = path.join(tempRoot, "out");
    if (process.platform === "linux") {
      const run = await runRuntimeBaseline({
        binaryPath: DIST_BINARY,
        outDir,
        repeats: 1,
        env: {},
        requirePeakRss: true,
        gnuTimePath: path.join(tempRoot, "missing-gnu-time"),
      });
      assert.equal(run.report.ok, false);
      assert.equal(run.report.configuration.requirePeakRss, true);
      assert.equal(run.report.configuration.rssSupport, "unavailable");
      assert.equal(run.report.trials.filter((trial) => trial.expectationMatched === true).length, 5);
      assert.equal(run.report.trials.filter((trial) => trial.businessSuccess === true).length, 3);
      assert.equal(run.report.failures.length, 5);
      assert.equal(run.report.failures.every((item) => item.reason === "peak_rss_required"), true);
      assert.equal(run.report.trials.every((trial) => trial.ok === false), true);
      assert.equal(run.report.summary.allOk, false);
      assert.equal(run.report.summary.passedTrials, 0);
      assert.equal(run.report.summary.scenarios.every((group) => (
        group.passedTrials === 0 && group.passRate === 0
        && group.expectationMatches === 1 && group.expectationMatchRate === 1
      )), true);
      assert.equal(
        run.report.summary.scenarios.reduce((total, group) => total + group.businessSuccesses, 0),
        3,
      );
      assert.equal(run.report.trials.every((trial) => (
        trial.metrics.peakRssKiB === null && trial.metrics.peakRssSource === "unavailable"
      )), true);
      assertNoSensitiveText("report.json", readFileSync(run.reportPath, "utf8"));
      assertNoSensitiveText("trace.jsonl", readFileSync(run.tracePath, "utf8"));

      const optional = await runRuntimeBaseline({
        binaryPath: DIST_BINARY,
        outDir: path.join(tempRoot, "out-optional"),
        repeats: 1,
        env: {},
        requirePeakRss: false,
        gnuTimePath: path.join(tempRoot, "missing-gnu-time"),
      });
      assert.equal(optional.report.ok, true);
      assert.equal(optional.report.configuration.requirePeakRss, false);
      assert.equal(optional.report.summary.allOk, true);
      assert.equal(optional.report.summary.passedTrials, 5);
      assert.deepEqual(optional.report.failures, []);
      assert.equal(optional.report.trials.every((trial) => (
        trial.ok === true && trial.expectationMatched === true
        && trial.metrics.peakRssKiB === null && trial.metrics.peakRssSource === "unavailable"
      )), true);
    } else {
      const result = spawnSync(
        process.execPath,
        [BASELINE_SCRIPT, "--repeats", "1", "--require-peak-rss", "--out-dir", outDir],
        {
          cwd: REPOSITORY_ROOT,
          encoding: "utf8",
          env: { ...process.env, MODER_CORE_BINARY: DIST_BINARY, GITHUB_SHA: "" },
        },
      );
      assert.equal(result.status, 1);
      assert.equal(result.signal, null);
      assert.equal(result.stderr, "");
      assertNoSensitiveText("stdout", result.stdout);
      const summary = JSON.parse(result.stdout.trim());
      assert.equal(summary.ok, false);
      assert.equal(summary.passedTrials, 0);
      const runDirectories = readdirSync(outDir);
      assert.equal(runDirectories.length, 1);
      const report = JSON.parse(
        readFileSync(path.join(outDir, runDirectories[0], "report.json"), "utf8"),
      );
      assert.equal(report.ok, false);
      assert.equal(report.configuration.requirePeakRss, true);
      assert.equal(report.trials.filter((trial) => trial.expectationMatched === true).length, 5);
      assert.equal(report.trials.filter((trial) => trial.businessSuccess === true).length, 3);
      assert.equal(report.failures.length, 5);
      assert.equal(report.failures.every((item) => item.reason === "peak_rss_required"), true);
      assert.equal(report.trials.every((trial) => trial.ok === false), true);
      assert.equal(report.summary.allOk, false);
      assert.equal(report.summary.passedTrials, 0);
      assert.equal(report.summary.scenarios.every((group) => (
        group.passedTrials === 0 && group.passRate === 0
        && group.expectationMatches === 1 && group.expectationMatchRate === 1
      )), true);
      assert.equal(
        report.summary.scenarios.reduce((total, group) => total + group.businessSuccesses, 0),
        3,
      );
      assert.equal(report.trials.every((trial) => (
        trial.metrics.peakRssKiB === null && trial.metrics.peakRssSource === "unsupported_platform"
      )), true);
      assertNoSensitiveText("report.json", readFileSync(path.join(outDir, runDirectories[0], "report.json"), "utf8"));
      assertNoSensitiveText("trace.jsonl", readFileSync(path.join(outDir, runDirectories[0], "trace.jsonl"), "utf8"));
    }
  } finally {
    cleanup(tempRoot);
  }
});

test("reports a sanitized failed trace when the native Core cannot start", async () => {
  const tempRoot = temporaryRoot("e01-baseline-spawn-");
  const beforeDirectories = temporaryRuntimeDirectories();
  try {
    const startedAt = Date.now();
    const observed = await runEvaluationTrial({
      scenario: "retry-success",
      trial: 1,
      launch: {
        command: path.join(tempRoot, "missing-core-binary"),
        args: ["serve", "--stdio"],
      },
    });
    assert.equal(observed.result.ok, false);
    assert.equal(observed.result.expectationMatched, false);
    assert.equal(observed.result.businessSuccess, false);
    assert.equal(observed.failure, "scenario_execution_failed");
    assert.deepEqual(observed.result.issues, ["scenario_execution_failed"]);
    assert.deepEqual(
      summarizeTrials([observed.result]).scenarios[0].issues,
      { scenario_execution_failed: 1 },
    );
    assert.equal(Date.now() - startedAt < 5_000, true);
    assertNoSensitiveText("failed result", JSON.stringify(observed.result));
    assertNoSensitiveText("failed trace", observed.trace);
  } finally {
    cleanup(tempRoot);
  }
  assert.deepEqual(temporaryRuntimeDirectories(), beforeDirectories);
});

test("records sanitized measurement failures without collapsing the diagnostic code", async () => {
  assert.equal(existsSync(DIST_BINARY), true, "native dist binary must be built first");
  const beforeDirectories = temporaryRuntimeDirectories();
  const observed = await runEvaluationTrial({
    scenario: "retry-success",
    trial: 1,
    launch: { command: DIST_BINARY, args: ["serve", "--stdio"] },
    finalizeMeasurement: async () => {
      throw new Error(`synthetic measurement failure ${SENSITIVE_MARKERS[0]}`);
    },
  });
  assert.equal(observed.failure, "measurement_failed");
  assert.equal(observed.result.ok, false);
  assert.equal(observed.result.businessSuccess, false);
  assert.equal(observed.result.expectationMatched, false);
  assert.deepEqual(observed.result.issues, ["measurement_failed"]);
  assert.deepEqual(
    summarizeTrials([observed.result]).scenarios[0].issues,
    { measurement_failed: 1 },
  );
  assert.equal(observed.result.issues.includes("invalid_issue_code"), false);
  assertNoSensitiveText("measurement failure result", JSON.stringify(observed.result));
  assertNoSensitiveText("measurement failure trace", observed.trace);
  assert.deepEqual(temporaryRuntimeDirectories(), beforeDirectories);
});
