import assert from "node:assert/strict";
import {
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

import { generateBuildInfo, writeBuildInfo } from "../build-info.mjs";
import { checkVersion } from "../version-check.mjs";
import {
  buildManifest,
  hashFixtureCorpus,
  parseMoonArtifactPath,
  parseBuildArgs,
  platformKey,
  releaseContract,
  writeReleaseChecksums,
} from "../build.mjs";
import {
  createTarGz,
  packCorePackage,
  readTarGz,
  sha256Buffer,
  unpackCorePackage,
} from "../package-format.mjs";
import { verifyReleaseDirectory } from "../verify-release.mjs";

const REPOSITORY_ROOT = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "..",
  "..",
);

function temporaryRoot(prefix) {
  return mkdtempSync(path.join(os.tmpdir(), prefix));
}

function writeText(root, relative, content) {
  const file = path.join(root, relative);
  mkdirSync(path.dirname(file), { recursive: true });
  writeFileSync(file, content, { encoding: "utf8" });
  return file;
}

test("build info and version checks stay deterministic and BOM-free", () => {
  const root = temporaryRoot("moder-core-build-info-");
  try {
    writeText(root, "VERSION", "2.4.6\n");
    writeText(root, "moon.mod", 'name = "moder/core"\nversion = "2.4.6"\n');
    const options = {
      commit: "abc1234",
      platform: "linux-x64",
      sourceDateEpoch: "1700000000",
    };
    const first = generateBuildInfo(root, options);
    const second = generateBuildInfo(root, options);
    assert.equal(first.content, second.content);
    assert.deepEqual(first.fields, {
      version: "2.4.6",
      commit: "abc1234",
      platform: "linux-x64",
      builtAt: "2023-11-14T22:13:20.000Z",
    });
    const written = writeBuildInfo(root, options);
    assert.equal(existsSync(written.output), true);
    const bytes = readFileSync(written.output);
    assert.equal(bytes.subarray(0, 3).toString("hex") === "efbbbf", false);
    assert.equal(bytes.toString("utf8").includes("\r\n"), false);
    const checked = checkVersion(root);
    assert.equal(checked.ok, true, JSON.stringify(checked));

    writeText(root, "moon.mod", 'name = "moder/core"\nversion = "9.9.9"\n');
    const mismatch = checkVersion(root);
    assert.equal(mismatch.ok, false);
    assert.match(mismatch.errors.join("\n"), /moon\.mod/);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("build manifest hashes the binary, schema and fixture corpus", () => {
  const root = temporaryRoot("moder-core-manifest-");
  try {
    const binaryPath = writeText(root, "fake-binary", "binary-content\n");
    const buildInfo = {
      version: "0.1.0",
      commit: "unknown",
      platform: "win32-x64",
      builtAt: "2026-01-02T03:04:05.000Z",
    };
    const manifest = buildManifest({
      root: REPOSITORY_ROOT,
      binaryPath,
      version: "0.1.0",
      buildInfo,
      moonVersion: "moon-test",
      platform: "win32",
      arch: "x64",
    });
    assert.equal(manifest.name, "moder-core");
    assert.equal(manifest.version, "0.1.0");
    assert.equal(manifest.mbpVersion, "mbp/1");
    assert.equal(manifest.platform, platformKey("win32", "x64"));
    assert.equal(manifest.binary, "moder-core.exe");
    assert.equal(manifest.binarySha256, sha256Buffer(Buffer.from("binary-content\n")));
    assert.equal(manifest.contract.fixtureCount, 12);
    assert.equal(manifest.contract.fixturesSha256, hashFixtureCorpus(REPOSITORY_ROOT).sha256);
    assert.equal(manifest.contract.readme, "README.md");
    assert.equal(typeof manifest.contract.sdkClientSha256, "string");
    assert.equal(manifest.contract.siteScript, "docs/assets/app.js");
    assert.equal(
      manifest.contract.siteScriptSha256,
      sha256Buffer(readFileSync(path.join(REPOSITORY_ROOT, "docs", "assets", "app.js"))),
    );
    assert.equal(manifest.contract.developerContract, "docs/mbp-sdk-playground.md");
    assert.equal(
      manifest.contract.developerContractSha256,
      sha256Buffer(readFileSync(path.join(REPOSITORY_ROOT, "docs", "mbp-sdk-playground.md"))),
    );
    assert.equal(manifest.commit, "unknown");
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("core package round-trips and rejects missing or tampered payloads", () => {
  const root = temporaryRoot("moder-core-package-");
  try {
    const binaryPath = writeText(root, "moder-core.exe", "binary");
    const manifest = {
      schemaVersion: 1,
      name: "moder-core",
      version: "0.1.0",
      mbpVersion: "mbp/1",
      platform: "win32-x64",
      binary: "moder-core.exe",
      binarySha256: "",
    };
    const archivePath = path.join(root, "package.tar.gz");
    const packed = packCorePackage({
      binaryPath,
      binaryName: "moder-core.exe",
      manifest,
      archivePath,
      mtime: 1700000000,
    });
    const unpacked = unpackCorePackage(readFileSync(archivePath));
    assert.equal(unpacked.binaryName, "moder-core.exe");
    assert.equal(unpacked.binary.toString("utf8"), "binary");
    assert.equal(unpacked.manifest.binarySha256, packed.manifest.binarySha256);

    assert.throws(
      () => createTarGz([{ name: "../escape", data: "x" }]),
      /unsafe package entry name/,
    );
    const missingManifest = createTarGz([{ name: "moder-core.exe", data: "binary" }]);
    assert.throws(() => unpackCorePackage(missingManifest), /missing manifest\.json/);

    const badManifest = Buffer.from(
      `${JSON.stringify({ ...manifest, binarySha256: "0".repeat(64) })}\n`,
      "utf8",
    );
    const tampered = createTarGz([
      { name: "manifest.json", data: badManifest },
      { name: "moder-core.exe", data: "binary" },
    ]);
    assert.throws(() => unpackCorePackage(tampered), /does not match manifest/);

    const extra = createTarGz([
      { name: "manifest.json", data: Buffer.from(JSON.stringify(packed.manifest)) },
      { name: "moder-core.exe", data: "binary" },
      { name: "extra.txt", data: "extra" },
    ]);
    assert.throws(() => unpackCorePackage(extra), /exactly manifest\.json and one binary/);
    assert.equal(readTarGz(createTarGz([{ name: "ok", data: "ok" }])).get("ok").toString(), "ok");
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("build arguments validate output and unknown options", () => {
  assert.deepEqual(parseBuildArgs(["--temp", "--skip-build"]), {
    out: null,
    temp: true,
    skipBuild: true,
    generateOnly: false,
    json: false,
  });
  assert.equal(parseBuildArgs(["--out", "out", "--json"]).json, true);
  assert.throws(() => parseBuildArgs(["--out"]), /requires a directory/);
  assert.throws(() => parseBuildArgs(["--bogus"]), /unknown argument/);
});

test("build checksum output verifies as a clean current-platform release", () => {
  const root = temporaryRoot("moder-core-build-verify-");
  try {
    const version = "0.1.7";
    const commit = "0123456789abcdef0123456789abcdef01234567";
    const platform = platformKey();
    const binaryName = platform.startsWith("win32") ? "moder-core.exe" : "moder-core";
    const binaryPath = writeText(root, binaryName, "binary-content\n");
    const archiveName = `moder-core-${version}-${platform}.tar.gz`;
    const archivePath = path.join(root, archiveName);
    const packed = packCorePackage({
      binaryPath,
      binaryName,
      archivePath,
      manifest: {
        schemaVersion: 1,
        name: "moder-core",
        version,
        mbpVersion: "mbp/1",
        platform,
        binary: binaryName,
        binarySha256: "",
        commit,
        contract: releaseContract(REPOSITORY_ROOT),
      },
      mtime: 1700000000,
    });
    writeFileSync(path.join(root, "SHA256SUMS"), "stale\n", "utf8");
    writeReleaseChecksums(root, [{ name: archiveName, sha256: packed.archiveSha256 }]);
    assert.deepEqual(
      verifyReleaseDirectory({ directory: root, version, platforms: [platform], expectedCommit: commit }),
      { ok: true, version, platforms: [platform] },
    );
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("moon artifact path is parsed from machine-readable build output", () => {
  const output = [
    "Finished.",
    JSON.stringify({
      $message_type: "artifact",
      package: "moder/core/cmd/main",
      target_backend: "wasm",
      path: "/tmp/main.wasm",
    }),
    JSON.stringify({
      $message_type: "artifact",
      package: "moder/core/cmd/main",
      target_backend: "native",
      path: "/tmp/main",
    }),
  ].join("\n");
  assert.equal(parseMoonArtifactPath(output), "/tmp/main");
  assert.equal(parseMoonArtifactPath("not-json"), null);
  assert.equal(
    parseMoonArtifactPath(output, { targetBackend: "js" }),
    null,
  );
});
