import { createHash, randomBytes } from "node:crypto";
import {
  accessSync,
  constants as fsConstants,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

import { findSensitiveMarkers, summarizeTrials, TRACE_SCHEMA_VERSION } from "./runtime-trace.mjs";
import {
  runEvaluationTrial,
  SCENARIO_IDS,
  SCENARIO_SET_VERSION,
  SENSITIVE_MARKERS,
} from "./runtime-scenarios.mjs";

export const BASELINE_SCHEMA_VERSION = 1;
const REPOSITORY_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const PLATFORM_DIRECTORIES = Object.freeze({
  "win32-x64": "win32-x64",
  "linux-x64": "linux-x64",
  "darwin-arm64": "darwin-arm64",
});
const PLATFORM_NAMES = Object.freeze({
  win32: "win32-x64",
  linux: "linux-x64",
  darwin: "darwin-arm64",
});
const SEMVER_PATTERN = /^[0-9]+\.[0-9]+\.[0-9]+(?:[-+][0-9A-Za-z.-]+)?$/;
const COMMIT_PATTERN = /^[0-9a-f]{7,40}$/;
const SHA256_PATTERN = /^[0-9a-f]{64}$/;
const CORE_ARCHS = Object.freeze(["x64", "arm64", "ia32"]);

export class BaselineError extends Error {
  constructor(code) {
    super(code);
    this.name = "BaselineError";
    this.code = code;
  }
}

function asObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value) ? value : null;
}

function sha256File(filePath) {
  return createHash("sha256").update(readFileSync(filePath)).digest("hex");
}

export function parseBaselineArgs(argv, cwd = process.cwd()) {
  const options = {
    repeats: 3,
    outDir: path.resolve(REPOSITORY_ROOT, "_build", "e01-baseline"),
    requireManifest: false,
    requirePeakRss: false,
  };
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    if (arg === "--repeats") {
      const raw = argv[index + 1];
      index += 1;
      if (typeof raw !== "string" || !/^[0-9]+$/.test(raw)) {
        throw new BaselineError("invalid_repeats");
      }
      const repeats = Number(raw);
      if (!Number.isSafeInteger(repeats) || repeats < 1 || repeats > 10) {
        throw new BaselineError("invalid_repeats");
      }
      options.repeats = repeats;
      continue;
    }
    if (arg === "--out-dir") {
      const raw = argv[index + 1];
      index += 1;
      if (typeof raw !== "string" || raw.length === 0) {
        throw new BaselineError("invalid_out_dir");
      }
      options.outDir = path.resolve(cwd, raw);
      continue;
    }
    if (arg === "--require-manifest") {
      options.requireManifest = true;
      continue;
    }
    if (arg === "--require-peak-rss") {
      options.requirePeakRss = true;
      continue;
    }
    throw new BaselineError("unknown_argument");
  }
  return options;
}

export function parseGnuTimeRss(text) {
  if (typeof text !== "string") {
    return null;
  }
  const trimmed = text.trim();
  if (!/^[1-9][0-9]*$/.test(trimmed)) {
    return null;
  }
  const value = Number(trimmed);
  if (!Number.isSafeInteger(value) || value <= 0) {
    return null;
  }
  return value;
}

function resolveCoreBinary({ env, platform, arch, repositoryRoot }) {
  const expectedPlatform = PLATFORM_NAMES[platform];
  if (!expectedPlatform || expectedPlatform !== `${platform}-${arch}`) {
    throw new BaselineError("unsupported_platform");
  }
  const platformDirectory = PLATFORM_DIRECTORIES[expectedPlatform];
  if (!platformDirectory) {
    throw new BaselineError("unsupported_platform");
  }
  const configured = typeof env.MODER_CORE_BINARY === "string" ? env.MODER_CORE_BINARY.trim() : "";
  const binaryName = platform === "win32" ? "moder-core.exe" : "moder-core";
  const binaryPath = configured
    ? path.resolve(configured)
    : path.join(repositoryRoot, "dist", platformDirectory, binaryName);
  if (!existsSync(binaryPath)) {
    throw new BaselineError("missing_core_binary");
  }
  let stat;
  try {
    stat = statSync(binaryPath);
  } catch {
    throw new BaselineError("missing_core_binary");
  }
  if (!stat.isFile()) {
    throw new BaselineError("missing_core_binary");
  }
  return { binaryPath, platformKey: expectedPlatform };
}

function inspectBinaryIdentity({ binaryPath, platformKey, requireManifest, checkoutSha }) {
  let sha256;
  try {
    sha256 = sha256File(binaryPath);
  } catch {
    throw new BaselineError("binary_read_failed");
  }
  const manifestPath = path.join(path.dirname(binaryPath), "manifest.json");
  if (!existsSync(manifestPath)) {
    if (requireManifest) {
      throw new BaselineError("manifest_required");
    }
    return {
      sha256,
      manifest: {
        present: false,
        commit: null,
        version: null,
        platform: null,
        mbpVersion: null,
        reason: "manifest_missing",
      },
      manifestVersion: null,
    };
  }
  let manifest;
  try {
    manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
  } catch {
    throw new BaselineError("manifest_invalid");
  }
  if (
    !asObject(manifest)
    || manifest.schemaVersion !== 1
    || manifest.name !== "moder-core"
    || typeof manifest.version !== "string"
    || !SEMVER_PATTERN.test(manifest.version)
    || typeof manifest.mbpVersion !== "string"
    || manifest.mbpVersion !== "mbp/1"
    || typeof manifest.platform !== "string"
    || manifest.binary !== path.basename(binaryPath)
    || typeof manifest.binarySha256 !== "string"
    || !SHA256_PATTERN.test(manifest.binarySha256.toLowerCase())
    || typeof manifest.commit !== "string"
    || !COMMIT_PATTERN.test(manifest.commit)
  ) {
    throw new BaselineError("manifest_invalid");
  }
  if (manifest.platform !== platformKey) {
    throw new BaselineError("manifest_platform_mismatch");
  }
  if (manifest.binarySha256.toLowerCase() !== sha256) {
    throw new BaselineError("manifest_digest_mismatch");
  }
  if (typeof checkoutSha === "string" && checkoutSha.length > 0) {
    const normalized = checkoutSha.trim().toLowerCase();
    if (!/^[0-9a-f]{7,64}$/.test(normalized) || !normalized.startsWith(manifest.commit.toLowerCase())) {
      throw new BaselineError("manifest_commit_mismatch");
    }
  }
  return {
    sha256,
    manifest: {
      present: true,
      commit: manifest.commit,
      version: manifest.version,
      platform: manifest.platform,
      mbpVersion: manifest.mbpVersion,
      reason: null,
    },
    manifestVersion: manifest.version,
  };
}

export function validateServerInfo(info, { manifestVersion, platform }) {
  if (!asObject(info)) {
    throw new BaselineError("invalid_server_info");
  }
  if (
    info.name !== "moder-core"
    || typeof info.version !== "string"
    || !SEMVER_PATTERN.test(info.version)
    || info.platform !== platform
    || typeof info.arch !== "string"
    || !CORE_ARCHS.includes(info.arch)
  ) {
    throw new BaselineError("invalid_server_info");
  }
  if (manifestVersion !== null && info.version !== manifestVersion) {
    throw new BaselineError("manifest_version_mismatch");
  }
  return {
    name: info.name,
    version: info.version,
    platform: info.platform,
    arch: info.arch,
  };
}

function prepareMeasurement({ platform, binaryPath, gnuTimePath }) {
  if (platform !== "linux") {
    return {
      launch: { command: binaryPath, args: ["serve", "--stdio"] },
      finalize: async () => ({ peakRssKiB: null, peakRssSource: "unsupported_platform" }),
      cleanup: async () => {},
      support: "unsupported_platform",
    };
  }
  let hasGnuTime = false;
  try {
    accessSync(gnuTimePath, fsConstants.X_OK);
    hasGnuTime = true;
  } catch {
    hasGnuTime = false;
  }
  if (!hasGnuTime) {
    return {
      launch: { command: binaryPath, args: ["serve", "--stdio"] },
      finalize: async () => ({ peakRssKiB: null, peakRssSource: "unavailable" }),
      cleanup: async () => {},
      support: "unavailable",
    };
  }
  const measurementRoot = mkdtempSync(path.join(os.tmpdir(), "moder-e01-rss-"));
  const timeFile = path.join(measurementRoot, "peak-rss.txt");
  return {
    launch: {
      command: gnuTimePath,
      args: ["-f", "%M", "-o", timeFile, binaryPath, "serve", "--stdio"],
    },
    finalize: async ({ gracefulExit }) => {
      if (!gracefulExit || !existsSync(timeFile)) {
        return { peakRssKiB: null, peakRssSource: "unavailable" };
      }
      let value = null;
      try {
        value = parseGnuTimeRss(readFileSync(timeFile, "utf8"));
      } catch {
        value = null;
      }
      return value === null
        ? { peakRssKiB: null, peakRssSource: "unavailable" }
        : { peakRssKiB: value, peakRssSource: "gnu-time" };
    },
    cleanup: async () => {
      rmSync(measurementRoot, { recursive: true, force: true, maxRetries: 5, retryDelay: 100 });
    },
    support: "gnu-time",
  };
}

function makeRunId() {
  const time = new Date().toISOString().replace(/[-:.TZ]/g, "").slice(0, 14);
  return `e01-${time}-${process.pid}-${randomBytes(3).toString("hex")}`;
}

function failureReason(observed, requirePeakRss) {
  const { result } = observed;
  if (observed.failure !== null) {
    return observed.failure;
  }
  if (result.ok !== true) {
    return "trace_invalid";
  }
  if (result.expectationMatched !== true) {
    return "expectation_mismatch";
  }
  if (
    requirePeakRss
    && !(Number.isSafeInteger(result.metrics?.peakRssKiB) && result.metrics.peakRssKiB > 0
      && result.metrics?.peakRssSource === "gnu-time")
  ) {
    return "peak_rss_required";
  }
  return null;
}

export async function runRuntimeBaseline(options = {}) {
  const env = options.env ?? process.env;
  const platform = options.platform ?? process.platform;
  const arch = options.arch ?? process.arch;
  const repositoryRoot = options.repositoryRoot ?? REPOSITORY_ROOT;
  const repeats = options.repeats ?? 3;
  if (!Number.isSafeInteger(repeats) || repeats < 1 || repeats > 10) {
    throw new BaselineError("invalid_repeats");
  }
  const outDir = path.resolve(options.outDir ?? path.join(repositoryRoot, "_build", "e01-baseline"));
  const requireManifest = options.requireManifest === true;
  const requirePeakRss = options.requirePeakRss === true;
  const gnuTimePath = typeof options.gnuTimePath === "string" && options.gnuTimePath.length > 0
    ? options.gnuTimePath
    : "/usr/bin/time";
  const checkoutSha = options.checkoutSha ?? env.GITHUB_SHA;
  const resolved = resolveCoreBinary({
    env: options.binaryPath ? { ...env, MODER_CORE_BINARY: options.binaryPath } : env,
    platform,
    arch,
    repositoryRoot,
  });
  const identity = inspectBinaryIdentity({
    binaryPath: resolved.binaryPath,
    platformKey: resolved.platformKey,
    requireManifest,
    checkoutSha,
  });

  const runId = makeRunId();
  const results = [];
  const traces = [];
  const failures = [];
  let reportedServerInfo = null;
  let reportedSupport = platform === "linux" ? "unavailable" : "unsupported_platform";

  for (const scenario of SCENARIO_IDS) {
    for (let trial = 1; trial <= repeats; trial += 1) {
      const measurement = prepareMeasurement({ platform, binaryPath: resolved.binaryPath, gnuTimePath });
      reportedSupport = measurement.support;
      let observed;
      try {
        observed = await runEvaluationTrial({
          scenario,
          trial,
          launch: measurement.launch,
          finalizeMeasurement: measurement.finalize,
        });
      } finally {
        await measurement.cleanup().catch(() => {
          throw new BaselineError("measurement_cleanup_failed");
        });
      }
      if (!observed || !observed.result) {
        throw new BaselineError(observed?.failure ?? "invalid_trial_result");
      }
      const serverInfo = validateServerInfo(observed.serverInfo, {
        manifestVersion: identity.manifestVersion,
        platform,
      });
      if (reportedServerInfo === null) {
        reportedServerInfo = serverInfo;
      } else if (JSON.stringify(reportedServerInfo) !== JSON.stringify(serverInfo)) {
        throw new BaselineError("inconsistent_server_info");
      }
      const reason = failureReason(observed, requirePeakRss);
      const result = reason === null ? observed.result : { ...observed.result, ok: false };
      results.push(result);
      traces.push(observed.trace);
      if (reason !== null) {
        failures.push({ scenario, trial, reason });
      }
    }
  }

  const summary = summarizeTrials(results);
  const report = {
    schemaVersion: BASELINE_SCHEMA_VERSION,
    traceSchemaVersion: TRACE_SCHEMA_VERSION,
    scenarioSetVersion: SCENARIO_SET_VERSION,
    runId,
    generatedAt: new Date().toISOString(),
    runtime: {
      node: process.version,
      platform,
      arch,
    },
    binary: {
      sha256: identity.sha256,
      serverInfo: reportedServerInfo,
      manifest: identity.manifest,
    },
    configuration: {
      repeats,
      requireManifest,
      requirePeakRss,
      rssSupport: reportedSupport,
    },
    summary,
    failures,
    ok: failures.length === 0,
    trials: results,
  };
  const reportText = `${JSON.stringify(report, null, 2)}\n`;
  const traceText = traces.join("");
  if (
    findSensitiveMarkers(reportText, SENSITIVE_MARKERS).length > 0
    || findSensitiveMarkers(traceText, SENSITIVE_MARKERS).length > 0
  ) {
    throw new BaselineError("sensitive_marker_detected");
  }
  const runDir = path.join(outDir, runId);
  try {
    mkdirSync(runDir, { recursive: true });
    writeFileSync(path.join(runDir, "report.json"), reportText, { encoding: "utf8" });
    writeFileSync(path.join(runDir, "trace.jsonl"), traceText, { encoding: "utf8" });
  } catch {
    throw new BaselineError("report_write_failed");
  }
  return {
    report,
    runId,
    runDir,
    reportPath: path.join(runDir, "report.json"),
    tracePath: path.join(runDir, "trace.jsonl"),
  };
}

async function main() {
  try {
    const args = parseBaselineArgs(process.argv.slice(2));
    const result = await runRuntimeBaseline(args);
    const summary = {
      ok: result.report.ok,
      schemaVersion: result.report.schemaVersion,
      scenarioSetVersion: result.report.scenarioSetVersion,
      repeats: result.report.configuration.repeats,
      scenarioCount: result.report.summary.scenarioCount,
      trialCount: result.report.summary.trialCount,
      passedTrials: result.report.summary.passedTrials,
      runId: result.runId,
    };
    process.stdout.write(`${JSON.stringify(summary)}\n`, "utf8");
    if (!result.report.ok) {
      process.exitCode = 1;
    }
  } catch (error) {
    const code = error instanceof BaselineError ? error.code : "unexpected_error";
    process.stderr.write(`E01_ERROR ${code}\n`, "utf8");
    process.exitCode = 1;
  }
}

const invokedPath = process.argv[1];
if (invokedPath !== undefined && pathToFileURL(path.resolve(invokedPath)).href === import.meta.url) {
  await main();
}
