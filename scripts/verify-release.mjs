import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  chmodSync,
  existsSync,
  mkdtempSync,
  mkdirSync,
  readFileSync,
  readdirSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { coreBinaryName, platformKey, releaseContract } from "./build.mjs";
import { readVersion } from "./build-info.mjs";
import { unpackCorePackage } from "./package-format.mjs";

const MBP_VERSION = "mbp/1";
const DEFAULT_PLATFORMS = ["win32-x64", "linux-x64", "darwin-arm64"];
const TEST_HELPER_MARKERS = [
  Buffer.from("moder_sandbox_test_", "ascii"),
  Buffer.from("moder_sandbox_test_", "utf16le"),
];
const REPOSITORY_ROOT = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "..",
);

function expectedArchive(version, platform) {
  return `moder-core-${version}-${platform}.tar.gz`;
}

function parseSha256Sums(text) {
  const result = new Map();
  for (const line of text.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    const match = trimmed.match(/^([0-9a-fA-F]{64})\s+[* ](.+)$/);
    if (!match) throw new Error(`invalid SHA256SUMS line: ${trimmed}`);
    if (result.has(match[2])) throw new Error(`duplicate SHA256SUMS entry: ${match[2]}`);
    result.set(match[2], match[1].toLowerCase());
  }
  return result;
}

function sha256(buffer) {
  return createHash("sha256").update(buffer).digest("hex");
}

function runSmoke(binaryPath, version) {
  const versionRun = spawnSync(binaryPath, ["version"], {
    cwd: path.dirname(binaryPath),
    encoding: "utf8",
    windowsHide: true,
  });
  if (versionRun.status !== 0 || (versionRun.stdout ?? "").trim() !== `moder-core ${version}`) {
    throw new Error(`version smoke test failed for ${binaryPath}`);
  }
  const doctorRun = spawnSync(binaryPath, ["doctor"], {
    cwd: path.dirname(binaryPath),
    encoding: "utf8",
    windowsHide: true,
  });
  if (doctorRun.status !== 0) {
    throw new Error(`doctor smoke test failed for ${binaryPath}: ${(doctorRun.stderr ?? "").trim()}`);
  }
  let doctor;
  try {
    doctor = JSON.parse((doctorRun.stdout ?? "").trim());
  } catch (error) {
    throw new Error(`doctor smoke output is invalid JSON: ${error.message}`);
  }
  if (doctor?.protocolVersion !== MBP_VERSION || doctor?.serverInfo?.version !== version) {
    throw new Error(`doctor smoke contract mismatch for ${binaryPath}`);
  }
}

export function verifyReleaseDirectory({
  directory,
  version,
  platforms = DEFAULT_PLATFORMS,
  smokePlatform = null,
  contractRoot = REPOSITORY_ROOT,
}) {
  const root = path.resolve(directory);
  if (!existsSync(root)) throw new Error(`release directory not found: ${root}`);
  if (!version || !/^\d+\.\d+\.\d+$/.test(version)) {
    throw new Error(`invalid release version: ${version}`);
  }
  const expected = platforms.map((platform) => expectedArchive(version, platform));
  const files = readdirSync(root, { withFileTypes: true })
    .filter((entry) => entry.isFile())
    .map((entry) => entry.name);
  const archives = files.filter((name) => name.endsWith(".tar.gz"));
  const unexpected = archives.filter((name) => !expected.includes(name));
  if (unexpected.length > 0) throw new Error(`unexpected release archives: ${unexpected.join(", ")}`);
  const missing = expected.filter((name) => !archives.includes(name));
  if (missing.length > 0) throw new Error(`missing release archives: ${missing.join(", ")}`);
  const sumsPath = path.join(root, "SHA256SUMS");
  if (!existsSync(sumsPath)) throw new Error("missing SHA256SUMS");
  const sums = parseSha256Sums(readFileSync(sumsPath, "utf8"));
  if (sums.size !== expected.length || expected.some((name) => !sums.has(name))) {
    throw new Error("SHA256SUMS does not contain exactly the expected release archives");
  }
  const expectedContract = releaseContract(contractRoot);

  const manifests = [];
  for (const platform of platforms) {
    const name = expectedArchive(version, platform);
    const archive = readFileSync(path.join(root, name));
    const actualHash = sha256(archive);
    if (actualHash !== sums.get(name)) throw new Error(`SHA256SUMS mismatch for ${name}`);
    const unpacked = unpackCorePackage(archive);
    const manifest = unpacked.manifest;
    const expectedBinary = coreBinaryName(platform.split("-")[0]);
    if (manifest?.binary !== expectedBinary) {
      throw new Error(`binary name mismatch for ${name}: expected ${expectedBinary}`);
    }
    if (TEST_HELPER_MARKERS.some((marker) => unpacked.binary.includes(marker))) {
      throw new Error(`release binary exports test-only sandbox helpers: ${name}`);
    }
    if (
      manifest?.schemaVersion !== 1 ||
      manifest?.name !== "moder-core" ||
      manifest?.version !== version ||
      manifest?.mbpVersion !== MBP_VERSION ||
      manifest?.platform !== platform ||
      manifest?.binary !== unpacked.binaryName ||
      manifest?.binarySha256 !== unpacked.binarySha256
    ) {
      throw new Error(`manifest mismatch for ${name}`);
    }
    const contract = manifest.contract;
    if (!contract || typeof contract !== "object" || Array.isArray(contract)) {
      throw new Error(`manifest contract missing for ${name}`);
    }
    for (const key of [
      "schema",
      "schemaSha256",
      "catalog",
      "catalogSha256",
      "sdkTypes",
      "sdkTypesSha256",
      "developerReference",
      "developerReferenceSha256",
      "developerContract",
      "developerContractSha256",
      "readme",
      "readmeSha256",
      "changelog",
      "changelogSha256",
      "fixtureReadme",
      "fixtureReadmeSha256",
      "developerPage",
      "developerPageSha256",
      "developerScript",
      "developerScriptSha256",
      "playgroundScript",
      "playgroundScriptSha256",
      "siteScript",
      "siteScriptSha256",
      "siteStyles",
      "siteStylesSha256",
      "siteIndex",
      "siteIndexSha256",
      "sdkPackage",
      "sdkPackageSha256",
      "sdkLockfile",
      "sdkLockfileSha256",
      "sdkTsconfig",
      "sdkTsconfigSha256",
      "sdkReadme",
      "sdkReadmeSha256",
      "sdkQuickstart",
      "sdkQuickstartSha256",
      "sdkTest",
      "sdkTestSha256",
      "sdkClient",
      "sdkClientSha256",
      "sdkTransport",
      "sdkTransportSha256",
      "fixtures",
      "fixturesSha256",
      "fixtureCount",
    ]) {
      if (contract[key] !== expectedContract[key]) {
        throw new Error(`manifest contract mismatch for ${name}: ${key}`);
      }
    }
    manifests.push(manifest);
    if (smokePlatform === platform) {
      const smokeRoot = mkdtempSync(path.join(os.tmpdir(), "moder-core-release-smoke-"));
      try {
        const binaryPath = path.join(smokeRoot, unpacked.binaryName);
        writeFileSync(binaryPath, unpacked.binary);
        if (process.platform !== "win32") chmodSync(binaryPath, 0o755);
        runSmoke(binaryPath, version);
      } finally {
        rmSync(smokeRoot, { recursive: true, force: true });
      }
    }
  }
  return { ok: true, version, platforms: manifests.map((manifest) => manifest.platform) };
}

export function parseVerifyArgs(argv) {
  const args = {
    directory: "dist",
    version: null,
    release: null,
    platforms: DEFAULT_PLATFORMS,
    smokePlatform: null,
    current: false,
  };
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    const next = () => {
      if (index + 1 >= argv.length) throw new Error(`${arg} requires a value`);
      index += 1;
      return argv[index];
    };
    if (arg === "--dir") args.directory = next();
    else if (arg.startsWith("--dir=")) args.directory = arg.slice(6);
    else if (arg === "--version") args.version = next();
    else if (arg.startsWith("--version=")) args.version = arg.slice(10);
    else if (arg === "--release") args.release = next();
    else if (arg.startsWith("--release=")) args.release = arg.slice(10);
    else if (arg === "--platforms") args.platforms = next().split(",").filter(Boolean);
    else if (arg.startsWith("--platforms=")) args.platforms = arg.slice(12).split(",").filter(Boolean);
    else if (arg === "--smoke-platform") args.smokePlatform = next();
    else if (arg.startsWith("--smoke-platform=")) args.smokePlatform = arg.slice(17);
    else if (arg === "--current") args.current = true;
    else if (arg === "--help" || arg === "-h") args.help = true;
    else throw new Error(`unknown argument: ${arg}`);
  }
  if (!args.version && args.release) args.version = args.release.replace(/^v/, "");
  return args;
}

function main() {
  let args;
  try {
    args = parseVerifyArgs(process.argv.slice(2));
    if (args.help) {
      console.log("Usage: node scripts/verify-release.mjs --dir <directory> --version <version> [--platforms a,b,c] [--smoke-platform platform]");
      return;
    }
    if (args.current) {
      const currentPlatform = platformKey();
      args.platforms = [currentPlatform];
      args.smokePlatform = currentPlatform;
      if (!args.version) {
        const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
        args.version = readVersion(root);
      }
    }
    if (!args.version) throw new Error("--version, --release or --current is required");
    const result = verifyReleaseDirectory(args);
    console.log(JSON.stringify(result));
  } catch (error) {
    console.error(`verify-release: ${error.message}`);
    process.exitCode = 1;
  }
}

const isMain =
  typeof process.argv[1] === "string" &&
  path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);

if (isMain) main();
