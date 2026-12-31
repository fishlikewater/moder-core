import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  chmodSync,
  copyFileSync,
  existsSync,
  mkdirSync,
  mkdtempSync,
  readFileSync,
  readdirSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { writeBuildInfo } from "./build-info.mjs";
import { checkGenerated } from "./generate-mbp.mjs";
import { checkVersion } from "./version-check.mjs";
import { packCorePackage, sha256Buffer, unpackCorePackage } from "./package-format.mjs";

const MBP_VERSION = "mbp/1";
const EXPECTED_FIXTURE_FILES = 12;

export function platformKey(platform = process.platform, arch = process.arch) {
  return `${platform}-${arch}`;
}

export function coreBinaryName(platform = process.platform) {
  return platform === "win32" ? "moder-core.exe" : "moder-core";
}

export function releaseArtifactPath(root, platform = process.platform) {
  const directory = path.join(root, "_build", "native", "release", "build", "cmd", "main");
  const expectedName = platform === "win32" ? "main.exe" : "main";
  const expected = path.join(directory, expectedName);
  if (existsSync(expected)) {
    return expected;
  }
  const alternateName = platform === "win32" ? "main" : "main.exe";
  const alternate = path.join(directory, alternateName);
  return existsSync(alternate) ? alternate : expected;
}

export function parseMoonArtifactPath(
  output,
  {
    packageName = "moder/core/cmd/main",
    targetBackend = "native",
  } = {},
) {
  if (typeof output !== "string") {
    return null;
  }
  for (const line of output.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed.startsWith("{")) {
      continue;
    }
    let message;
    try {
      message = JSON.parse(trimmed);
    } catch {
      continue;
    }
    if (
      message?.$message_type === "artifact" &&
      message.package === packageName &&
      message.target_backend === targetBackend &&
      typeof message.path === "string" &&
      message.path.length > 0
    ) {
      return message.path;
    }
  }
  return null;
}

export function resolveMoonBinary({
  env = process.env,
  home = os.homedir(),
  platform = process.platform,
} = {}) {
  const override = env.MODER_MOON_BIN;
  if (typeof override === "string" && override.length > 0) {
    if (!existsSync(override)) {
      throw new Error(`MODER_MOON_BIN does not exist: ${override}`);
    }
    return override;
  }
  const exeName = platform === "win32" ? "moon.exe" : "moon";
  const underHome = path.join(home, ".moon", "bin", exeName);
  if (existsSync(underHome)) {
    return underHome;
  }
  return exeName;
}

export function parseBuildArgs(argv) {
  const args = {
    out: null,
    temp: false,
    skipBuild: false,
    generateOnly: false,
    json: false,
  };
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    if (arg === "--out") {
      if (index + 1 >= argv.length) {
        throw new Error("--out requires a directory");
      }
      args.out = argv[index + 1];
      index += 1;
    } else if (arg.startsWith("--out=")) {
      args.out = arg.slice("--out=".length);
      if (args.out.length === 0) {
        throw new Error("--out requires a non-empty directory");
      }
    } else if (arg === "--temp") {
      args.temp = true;
    } else if (arg === "--skip-build") {
      args.skipBuild = true;
    } else if (arg === "--generate-only") {
      args.generateOnly = true;
    } else if (arg === "--json") {
      args.json = true;
    } else {
      throw new Error(`unknown argument: ${arg}`);
    }
  }
  return args;
}

export function writeReleaseChecksums(directory, entries) {
  const lines = entries
    .map(({ name, sha256 }) => `${sha256}  ${name}`)
    .join("\n");
  const checksumsPath = path.join(directory, "SHA256SUMS");
  writeFileSync(checksumsPath, lines.length > 0 ? `${lines}\n` : "", { encoding: "utf8" });
  return checksumsPath;
}

export function hashFixtureCorpus(root) {
  const directory = path.join(root, "fixtures", "mbp");
  if (!existsSync(directory)) {
    throw new Error(`fixture directory not found: ${directory}`);
  }
  const files = readdirSync(directory, { withFileTypes: true })
    .filter((entry) => entry.isFile() && entry.name.endsWith(".json"))
    .map((entry) => entry.name)
    .sort();
  if (files.length !== EXPECTED_FIXTURE_FILES) {
    throw new Error(`expected ${EXPECTED_FIXTURE_FILES} MBP fixture files, found ${files.length}`);
  }
  const hash = createHash("sha256");
  for (const name of files) {
    const content = readFileSync(path.join(directory, name));
    hash.update(name, "utf8");
    hash.update("\0");
    hash.update(content);
    hash.update("\0");
  }
  return { sha256: hash.digest("hex"), files: files.length };
}

export function releaseContract(root) {
  const generated = checkGenerated(root);
  if (!generated.ok) {
    throw new Error(`MBP generated files are stale: ${generated.stale.join(", ")}`);
  }
  const requiredContracts = [
    ["schema", "schema/mbp-v1.schema.json"],
    ["catalog", "schema/mbp-catalog.json"],
    ["sdkTypes", "sdk/typescript/src/types.generated.ts"],
    ["developerReference", "docs/assets/mbp-reference.generated.json"],
    ["developerContract", "docs/mbp-sdk-playground.md"],
    ["readme", "README.md"],
    ["changelog", "CHANGELOG.md"],
    ["fixtureReadme", "fixtures/mbp/README.md"],
    ["developerPage", "docs/developers.html"],
    ["developerScript", "docs/assets/developers.js"],
    ["playgroundScript", "docs/assets/playground.js"],
    ["siteScript", "docs/assets/app.js"],
    ["siteStyles", "docs/assets/styles.css"],
    ["siteIndex", "docs/index.html"],
    ["sdkPackage", "sdk/typescript/package.json"],
    ["sdkLockfile", "sdk/typescript/package-lock.json"],
    ["sdkTsconfig", "sdk/typescript/tsconfig.json"],
    ["sdkReadme", "sdk/typescript/README.md"],
    ["sdkQuickstart", "sdk/typescript/examples/quickstart.ts"],
    ["sdkTest", "sdk/typescript/test/client.test.mjs"],
    ["sdkClient", "sdk/typescript/src/client.ts"],
    ["sdkTransport", "sdk/typescript/src/transport.ts"],
  ];
  const files = new Map();
  for (const [key, relativePath] of requiredContracts) {
    const file = path.join(root, relativePath);
    if (!existsSync(file)) {
      throw new Error(`MBP contract file not found: ${relativePath}`);
    }
    files.set(key, { relativePath, content: readFileSync(file) });
  }
  const fixtures = hashFixtureCorpus(root);
  const contract = {};
  for (const [key] of requiredContracts) {
    contract[key] = files.get(key).relativePath;
    contract[`${key}Sha256`] = sha256Buffer(files.get(key).content);
  }
  return {
    ...contract,
    fixtures: "fixtures/mbp",
    fixturesSha256: fixtures.sha256,
    fixtureCount: fixtures.files,
  };
}

export function buildManifest({
  root,
  binaryPath,
  version,
  buildInfo,
  moonVersion = "unknown",
  platform = process.platform,
  arch = process.arch,
}) {
  const binary = readFileSync(binaryPath);
  return {
    schemaVersion: 1,
    name: "moder-core",
    version,
    mbpVersion: MBP_VERSION,
    platform: platformKey(platform, arch),
    binary: coreBinaryName(platform),
    binarySha256: sha256Buffer(binary),
    commit: buildInfo.commit,
    builtAt: buildInfo.builtAt,
    moonVersion,
    contract: releaseContract(root),
  };
}

function verifyCopiedBinary(targetBin, version, buildInfo) {
  const versionRun = spawnSync(targetBin, ["version"], {
    cwd: path.dirname(targetBin),
    encoding: "utf8",
    windowsHide: true,
  });
  const expected = `moder-core ${version}`;
  if (versionRun.status !== 0 || (versionRun.stdout ?? "").trim() !== expected) {
    throw new Error(
      `version self-check failed: expected ${JSON.stringify(expected)}, got ${JSON.stringify((versionRun.stdout ?? "").trim())} (${(versionRun.stderr ?? "").trim()})`,
    );
  }
  const doctorRun = spawnSync(targetBin, ["doctor"], {
    cwd: path.dirname(targetBin),
    encoding: "utf8",
    windowsHide: true,
  });
  if (doctorRun.status !== 0) {
    throw new Error(`doctor self-check failed: ${(doctorRun.stderr ?? "").trim()}`);
  }
  let doctor;
  try {
    doctor = JSON.parse((doctorRun.stdout ?? "").trim());
  } catch (error) {
    throw new Error(`doctor output is not valid JSON: ${error.message}`);
  }
  if (doctor?.serverInfo?.version !== version) {
    throw new Error(
      `doctor serverInfo.version mismatch: ${JSON.stringify(doctor?.serverInfo)}`,
    );
  }
  if (doctor?.protocolVersion !== MBP_VERSION) {
    throw new Error(
      `doctor protocolVersion mismatch: expected ${MBP_VERSION}, got ${doctor?.protocolVersion}`,
    );
  }
  if (
    doctor?.buildInfo?.commit !== buildInfo.commit ||
    doctor?.buildInfo?.platform !== buildInfo.platform ||
    doctor?.buildInfo?.builtAt !== buildInfo.builtAt
  ) {
    throw new Error(
      `doctor buildInfo mismatch: expected ${JSON.stringify(buildInfo)}, got ${JSON.stringify(doctor?.buildInfo)}`,
    );
  }
  return doctor;
}

function failure(message, json, details = {}) {
  if (json) {
    console.log(JSON.stringify({ ok: false, error: message, ...details }));
  } else {
    console.error(`build: ${message}`);
  }
  process.exitCode = 1;
}

function main() {
  const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
  let args;
  try {
    args = parseBuildArgs(process.argv.slice(2));
  } catch (error) {
    console.error(`build: ${error.message}`);
    process.exitCode = 2;
    return;
  }
  const info = writeBuildInfo(root);
  const versionResult = checkVersion(root);
  if (!versionResult.ok) {
    failure(`version check failed: ${versionResult.errors.join("; ")}`, args.json, {
      version: versionResult.version,
      buildInfo: info.fields,
    });
    return;
  }
  if (args.generateOnly) {
    const result = {
      ok: true,
      generatedOnly: true,
      version: versionResult.version,
      buildInfo: info.fields,
      buildInfoPath: info.output,
    };
    if (args.json) {
      console.log(JSON.stringify(result));
    } else {
      console.log(`build-info generated: ${info.output}`);
    }
    return;
  }
  let moonBin;
  try {
    moonBin = resolveMoonBinary();
  } catch (error) {
    failure(error.message, args.json, { buildInfo: info.fields });
    return;
  }
  const moonVersionRun = spawnSync(moonBin, ["version", "--all"], {
    cwd: root,
    encoding: "utf8",
    windowsHide: true,
  });
  const moonVersion =
    moonVersionRun.status === 0 ? (moonVersionRun.stdout ?? "").trim() : "unknown";
  let builtArtifact = null;
  if (!args.skipBuild) {
    const build = spawnSync(
      moonBin,
      ["build", "--target", "native", "--release", "--output-json"],
      {
        cwd: root,
        stdio: "pipe",
        encoding: "utf8",
        windowsHide: true,
        maxBuffer: 16 * 1024 * 1024,
      },
    );
    if (build.status !== 0) {
      const buildOutput = [build.stderr, build.stdout]
        .filter((part) => typeof part === "string" && part.trim().length > 0)
        .map((part) => part.trim())
        .join("\n");
      failure(
        `moon release build failed: ${buildOutput}`,
        args.json,
        { toolchain: { moon: moonBin, moonVersion } },
      );
      return;
    }
    builtArtifact = parseMoonArtifactPath(build.stdout ?? "");
  }
  const artifact = builtArtifact
    ? path.resolve(root, builtArtifact)
    : releaseArtifactPath(root);
  if (!existsSync(artifact)) {
    failure(`release artifact not found: ${artifact}`, args.json);
    return;
  }
  const distRoot = args.temp
    ? mkdtempSync(path.join(os.tmpdir(), "moder-core-dist-"))
    : path.resolve(root, args.out ?? "dist");
  const platform = platformKey();
  const platformDir = path.join(distRoot, platform);
  const targetBin = path.join(platformDir, coreBinaryName());
  try {
    mkdirSync(platformDir, { recursive: true });
    copyFileSync(artifact, targetBin);
    if (process.platform !== "win32") {
      chmodSync(targetBin, 0o755);
    }
    const doctor = verifyCopiedBinary(targetBin, versionResult.version, info.fields);
    const manifest = buildManifest({
      root,
      binaryPath: targetBin,
      version: versionResult.version,
      buildInfo: info.fields,
      moonVersion,
    });
    const archiveName = `moder-core-${versionResult.version}-${platform}.tar.gz`;
    const archivePath = path.join(distRoot, archiveName);
    const builtAtMs = Date.parse(info.fields.builtAt);
    const packed = packCorePackage({
      binaryPath: targetBin,
      binaryName: coreBinaryName(),
      manifest,
      archivePath,
      mtime: Number.isFinite(builtAtMs) ? Math.floor(builtAtMs / 1000) : 0,
    });
    writeFileSync(
      path.join(platformDir, "manifest.json"),
      `${JSON.stringify(packed.manifest, null, 2)}\n`,
      { encoding: "utf8" },
    );
    const verified = unpackCorePackage(readFileSync(archivePath));
    if (
      verified.manifest.version !== versionResult.version ||
      verified.manifest.platform !== platform ||
      verified.manifest.mbpVersion !== MBP_VERSION ||
      verified.binarySha256 !== packed.manifest.binarySha256
    ) {
      throw new Error("packed archive verification failed");
    }
    const checksumsPath = writeReleaseChecksums(distRoot, [
      { name: archiveName, sha256: packed.archiveSha256 },
    ]);
    const result = {
      ok: true,
      version: versionResult.version,
      mbpVersion: MBP_VERSION,
      platform,
      binary: targetBin,
      binarySha256: packed.manifest.binarySha256,
      manifestPath: path.join(platformDir, "manifest.json"),
      archivePath,
      archiveSha256: packed.archiveSha256,
      archiveSize: packed.archiveSize,
      checksumsPath,
      contract: packed.manifest.contract,
      buildInfo: info.fields,
      doctor: {
        protocolVersion: doctor.protocolVersion,
        serverInfo: doctor.serverInfo,
        buildInfo: doctor.buildInfo,
      },
      toolchain: {
        moon: moonBin,
        moonVersion,
        node: process.version,
      },
    };
    if (args.json) {
      console.log(JSON.stringify(result));
    } else {
      console.log(`build: moder-core ${result.version} (${platform})`);
      console.log(`build: binary ${targetBin}`);
      console.log(`build: archive ${archivePath}`);
      console.log(`build: archive sha256 ${packed.archiveSha256}`);
    }
  } catch (error) {
    failure(error.message, args.json, { artifact, targetBin });
  }
}

const isMain =
  typeof process.argv[1] === "string" &&
  path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);

if (isMain) {
  main();
}
