import {
  appendFileSync,
  chmodSync,
  mkdirSync,
  readFileSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { LEGACY_CORE_RELEASE } from "./legacy-core.mjs";
import { sha256Buffer, unpackCorePackage } from "./package-format.mjs";

function parseFetchArgs(argv) {
  const args = { output: null, archive: null, help: false };
  for (let index = 0; index < argv.length; index += 1) {
    const arg = argv[index];
    const next = () => {
      if (index + 1 >= argv.length) throw new Error(`${arg} requires a value`);
      index += 1;
      return argv[index];
    };
    if (arg === "--output") args.output = next();
    else if (arg.startsWith("--output=")) args.output = arg.slice("--output=".length);
    else if (arg === "--archive") args.archive = next();
    else if (arg.startsWith("--archive=")) args.archive = arg.slice("--archive=".length);
    else if (arg === "--help" || arg === "-h") args.help = true;
    else throw new Error(`unknown argument: ${arg}`);
  }
  return args;
}

export async function fetchLegacyCore({
  version = LEGACY_CORE_RELEASE.version,
  output,
  archive = null,
  platform = `${process.platform}-${process.arch}`,
} = {}) {
  if (version !== LEGACY_CORE_RELEASE.version) {
    throw new Error(`unsupported legacy Core version: ${version}`);
  }
  const asset = LEGACY_CORE_RELEASE.archives[platform];
  if (!asset) {
    throw new Error(`no pinned legacy Core archive for platform ${platform}`);
  }
  let archiveBytes;
  if (archive) {
    archiveBytes = readFileSync(archive);
  } else {
    const url =
      `https://github.com/fishlikewater/moder-core/releases/download/` +
      `${LEGACY_CORE_RELEASE.tag}/${asset.file}`;
    const response = await fetch(url);
    if (!response.ok) {
      throw new Error(`legacy Core download failed (HTTP ${response.status}): ${url}`);
    }
    archiveBytes = Buffer.from(await response.arrayBuffer());
  }
  const archiveSha256 = sha256Buffer(archiveBytes);
  if (archiveSha256 !== asset.sha256) {
    throw new Error(
      `legacy Core archive checksum mismatch for ${platform}: expected ${asset.sha256}, got ${archiveSha256}`,
    );
  }
  const unpacked = unpackCorePackage(archiveBytes);
  const expectedBinary = platform.startsWith("win32") ? "moder-core.exe" : "moder-core";
  if (
    unpacked.manifest.name !== "moder-core" ||
    unpacked.manifest.version !== version ||
    unpacked.manifest.mbpVersion !== "mbp/1" ||
    unpacked.manifest.platform !== platform ||
    unpacked.binaryName !== expectedBinary
  ) {
    throw new Error(`legacy Core manifest mismatch for ${platform}`);
  }
  const contract = unpacked.manifest.contract;
  const expectedContract = LEGACY_CORE_RELEASE.contract;
  if (
    !contract ||
    typeof contract !== "object" ||
    Array.isArray(contract) ||
    Object.keys(contract).sort().join(",") !== Object.keys(expectedContract).sort().join(",") ||
    Object.entries(expectedContract).some(([key, value]) => contract[key] !== value)
  ) {
    throw new Error(`legacy Core contract mismatch for ${platform}`);
  }
  const directory = path.resolve(
    output || path.join(os.tmpdir(), `moder-core-${version}-${platform}`),
  );
  mkdirSync(directory, { recursive: true });
  const binaryPath = path.join(directory, unpacked.binaryName);
  writeFileSync(binaryPath, unpacked.binary);
  if (process.platform !== "win32") {
    chmodSync(binaryPath, 0o755);
  }
  writeFileSync(
    path.join(directory, "manifest.json"),
    `${JSON.stringify(unpacked.manifest, null, 2)}\n`,
    { encoding: "utf8" },
  );
  return {
    version,
    platform,
    archiveSha256,
    binaryPath,
    manifest: unpacked.manifest,
  };
}

async function main() {
  try {
    const args = parseFetchArgs(process.argv.slice(2));
    if (args.help) {
      console.log(
        "Usage: node scripts/fetch-legacy-core.mjs [--output <directory>] [--archive <tar.gz>]",
      );
      return;
    }
    const result = await fetchLegacyCore({
      output: args.output,
      archive: args.archive,
    });
    if (process.env.GITHUB_ENV) {
      appendFileSync(
        process.env.GITHUB_ENV,
        `MODER_OLD_CORE_BINARY=${result.binaryPath}\n`,
        { encoding: "utf8" },
      );
    }
    console.log(result.binaryPath);
  } catch (error) {
    console.error(`fetch-legacy-core: ${error.message}`);
    process.exitCode = 1;
  }
}

const isMain =
  typeof process.argv[1] === "string" &&
  path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);

if (isMain) {
  await main();
}
