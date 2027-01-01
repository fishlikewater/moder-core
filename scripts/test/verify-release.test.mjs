import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  copyFileSync,
  existsSync,
  mkdtempSync,
  mkdirSync,
  readFileSync,
  rmSync,
  writeFileSync,
} from "node:fs";
import os from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import { platformKey, releaseContract } from "../build.mjs";
import { readVersion } from "../build-info.mjs";
import { LEGACY_CORE_RELEASE } from "../legacy-core.mjs";
import { createTarGz, packCorePackage, readTarGz } from "../package-format.mjs";
import {
  parseVerifyArgs,
  resolveExpectedCommit,
  verifyReleaseDirectory,
} from "../verify-release.mjs";

const REPOSITORY_ROOT = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "..",
  "..",
);
const EXPECTED_COMMIT = "0123456789abcdef0123456789abcdef01234567";

function hash(buffer) {
  return createHash("sha256").update(buffer).digest("hex");
}

function makeRelease(
  root,
  platforms = ["win32-x64", "linux-x64", "darwin-arm64"],
  binaryFor = (platform) => Buffer.from(`binary-${platform}`, "utf8"),
  options = {},
) {
  const version = options.version ?? "0.1.7";
  const contract = options.contract ?? releaseContract(REPOSITORY_ROOT);
  const archives = [];
  for (const platform of platforms) {
    const binaryName = platform.startsWith("win32") ? "moder-core.exe" : "moder-core";
    const binary = binaryFor(platform);
    const binaryPath = path.join(root, `${platform}-${binaryName}`);
    writeFileSync(binaryPath, binary);
    const archivePath = path.join(root, `moder-core-${version}-${platform}.tar.gz`);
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
        commit: options.commit ?? EXPECTED_COMMIT.slice(0, 7),
        builtAt: "2026-01-01T00:00:00.000Z",
        moonVersion: "unknown",
        contract: { ...contract },
      },
      mtime: 1700000000,
    });
    archives.push({ name: path.basename(archivePath), hash: packed.archiveSha256 });
  }
  writeFileSync(
    path.join(root, "SHA256SUMS"),
    `${archives.map((item) => `${item.hash}  ${item.name}`).join("\n")}\n`,
    "utf8",
  );
  return { version, archives };
}

function makeLegacyRelease(root, platforms = ["win32-x64"]) {
  return makeRelease(root, platforms, undefined, {
    version: LEGACY_CORE_RELEASE.version,
    contract: { ...LEGACY_CORE_RELEASE.contract },
    commit: "0903814",
  });
}

function rewriteManifest(root, archiveName, mutate) {
  const archivePath = path.join(root, archiveName);
  const files = readTarGz(readFileSync(archivePath));
  const manifest = JSON.parse(files.get("manifest.json").toString("utf8"));
  mutate(manifest);
  const binaryName = [...files.keys()].find((name) => name !== "manifest.json");
  writeFileSync(
    archivePath,
    createTarGz([
      { name: "manifest.json", data: Buffer.from(`${JSON.stringify(manifest)}\n`) },
      { name: binaryName, data: files.get(binaryName) },
    ]),
  );
  const sumsPath = path.join(root, "SHA256SUMS");
  const sums = readFileSync(sumsPath, "utf8")
    .split(/\r?\n/)
    .map((line) =>
      line.endsWith(`  ${archiveName}`)
        ? `${hash(readFileSync(archivePath))}  ${archiveName}`
        : line,
    )
    .join("\n");
  writeFileSync(sumsPath, sums, "utf8");
}

test("release verifier accepts valid archives and exact SHA256SUMS", () => {
  const root = mkdtempSync(path.join(os.tmpdir(), "moder-core-verify-release-"));
  try {
    const release = makeRelease(root);
    assert.deepEqual(verifyReleaseDirectory({ directory: root, version: release.version, expectedCommit: EXPECTED_COMMIT }), {
      ok: true,
      version: release.version,
      platforms: ["win32-x64", "linux-x64", "darwin-arm64"],
    });
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("release verifier binds every archive to the expected candidate", () => {
  const root = mkdtempSync(path.join(os.tmpdir(), "moder-core-verify-release-commit-"));
  try {
    const release = makeRelease(root, ["win32-x64"]);
    assert.throws(
      () => verifyReleaseDirectory({ directory: root, version: release.version, platforms: ["win32-x64"] }),
      /expected candidate commit is required/,
    );
    const cases = [
      ["different commit", (manifest) => { manifest.commit = "fedcba9"; }, /manifest commit mismatch/],
      ["missing commit", (manifest) => { delete manifest.commit; }, /manifest commit mismatch/],
      ["non-hex commit", (manifest) => { manifest.commit = "unknown"; }, /manifest commit mismatch/],
      ["too-short commit prefix", (manifest) => { manifest.commit = "0123"; }, /manifest commit mismatch/],
    ];
    for (const [label, mutate, expectedError] of cases) {
      makeRelease(root, ["win32-x64"]);
      rewriteManifest(root, release.archives[0].name, mutate);
      assert.throws(
        () => verifyReleaseDirectory({
          directory: root,
          version: release.version,
          platforms: ["win32-x64"],
          expectedCommit: EXPECTED_COMMIT,
        }),
        expectedError,
        label,
      );
    }
    makeRelease(root, ["win32-x64"], undefined, { commit: EXPECTED_COMMIT });
    assert.deepEqual(
      verifyReleaseDirectory({
        directory: root,
        version: release.version,
        platforms: ["win32-x64"],
        expectedCommit: EXPECTED_COMMIT,
      }),
      { ok: true, version: release.version, platforms: ["win32-x64"] },
    );
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("native smoke rejects a binary whose build commit differs from its manifest", () => {
  const platform = platformKey();
  const version = readVersion(REPOSITORY_ROOT);
  const archiveName = `moder-core-${version}-${platform}.tar.gz`;
  const sourceArchive = path.join(REPOSITORY_ROOT, "dist", archiveName);
  assert.equal(
    existsSync(sourceArchive),
    true,
    `missing ${archiveName}; build the current platform package before running release tests`,
  );
  const root = mkdtempSync(path.join(os.tmpdir(), "moder-core-verify-release-smoke-commit-"));
  try {
    copyFileSync(sourceArchive, path.join(root, archiveName));
    writeFileSync(
      path.join(root, "SHA256SUMS"),
      `${hash(readFileSync(path.join(root, archiveName)))}  ${archiveName}\n`,
      "utf8",
    );
    rewriteManifest(root, archiveName, (manifest) => {
      manifest.commit = "0000000";
    });
    assert.throws(
      () => verifyReleaseDirectory({
        directory: root,
        version,
        platforms: [platform],
        smokePlatform: platform,
        expectedCommit: "0".repeat(40),
      }),
      /doctor buildInfo mismatch/,
    );
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("native smoke rejects a binary whose build time differs from its manifest", () => {
  const platform = platformKey();
  const version = readVersion(REPOSITORY_ROOT);
  const archiveName = `moder-core-${version}-${platform}.tar.gz`;
  const sourceArchive = path.join(REPOSITORY_ROOT, "dist", archiveName);
  assert.equal(
    existsSync(sourceArchive),
    true,
    `missing ${archiveName}; build the current platform package before running release tests`,
  );
  const root = mkdtempSync(path.join(os.tmpdir(), "moder-core-verify-release-smoke-time-"));
  try {
    copyFileSync(sourceArchive, path.join(root, archiveName));
    writeFileSync(
      path.join(root, "SHA256SUMS"),
      `${hash(readFileSync(path.join(root, archiveName)))}  ${archiveName}\n`,
      "utf8",
    );
    rewriteManifest(root, archiveName, (manifest) => {
      manifest.builtAt = "2000-01-01T00:00:00.000Z";
    });
    assert.throws(
      () => verifyReleaseDirectory({
        directory: root,
        version,
        platforms: [platform],
        smokePlatform: platform,
        expectedCommit: resolveExpectedCommit({ root: REPOSITORY_ROOT, version, current: true }),
      }),
      /doctor buildInfo mismatch/,
    );
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("release candidate resolution binds checkout and non-historical tags", () => {
  const root = mkdtempSync(path.join(os.tmpdir(), "moder-core-verify-release-git-"));
  const git = (...args) => {
    const result = spawnSync(
      "git",
      ["-C", root, "-c", "user.name=Moder Test", "-c", "user.email=test@example.invalid", ...args],
      { encoding: "utf8", windowsHide: true },
    );
    assert.equal(result.status, 0, result.stderr || result.stdout);
    return result.stdout.trim();
  };
  try {
    writeFileSync(path.join(root, "candidate.txt"), "first\n", { encoding: "utf8" });
    git("init");
    git("add", "candidate.txt");
    git("commit", "-m", "first");
    const first = git("rev-parse", "HEAD");
    git("tag", "-a", "v0.1.11", "-m", "release");
    assert.equal(
      resolveExpectedCommit({ root, version: "0.1.11", current: true }),
      first,
    );
    assert.equal(
      resolveExpectedCommit({ root, version: "0.1.11", release: "v0.1.11" }),
      first,
    );
    writeFileSync(path.join(root, "candidate.txt"), "second\n", { encoding: "utf8" });
    git("add", "candidate.txt");
    git("commit", "-m", "second");
    assert.throws(
      () => resolveExpectedCommit({ root, version: "0.1.11", release: "v0.1.11" }),
      /does not match checked out commit/,
    );
    assert.throws(
      () => resolveExpectedCommit({ root, version: "0.1.11", release: "v9.9.9" }),
      /release tag v9\.9\.9 not found/,
    );
    assert.equal(
      resolveExpectedCommit({ root, version: "0.1.10", release: "v0.1.10" }),
      null,
    );
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("release verifier rejects missing, tampered, extra and mismatched assets", () => {
  const root = mkdtempSync(path.join(os.tmpdir(), "moder-core-verify-release-errors-"));
  try {
    const release = makeRelease(root);
    rmSync(path.join(root, release.archives[0].name));
    assert.throws(
      () => verifyReleaseDirectory({ directory: root, version: release.version, expectedCommit: EXPECTED_COMMIT }),
      /missing release archives/,
    );

    makeRelease(root);
    const sumsPath = path.join(root, "SHA256SUMS");
    writeFileSync(
      sumsPath,
      readFileSync(sumsPath, "utf8").replace(/^./, (character) => character === "0" ? "1" : "0"),
      "utf8",
    );
    assert.throws(
      () => verifyReleaseDirectory({ directory: root, version: release.version, expectedCommit: EXPECTED_COMMIT }),
      /SHA256SUMS mismatch/,
    );

    makeRelease(root);
    writeFileSync(path.join(root, "moder-core-0.1.7-unknown.tar.gz"), "extra", "utf8");
    assert.throws(
      () => verifyReleaseDirectory({ directory: root, version: release.version, expectedCommit: EXPECTED_COMMIT }),
      /unexpected release archives/,
    );

    makeRelease(root);
    const badRoot = mkdtempSync(path.join(os.tmpdir(), "moder-core-verify-release-bad-"));
    try {
      const bad = makeRelease(badRoot, ["linux-x64"]);
      const manifestArchive = path.join(badRoot, bad.archives[0].name);
      const files = readTarGz(readFileSync(manifestArchive));
      const manifest = JSON.parse(files.get("manifest.json").toString("utf8"));
      manifest.platform = "win32-x64";
      const binaryName = [...files.keys()].find((name) => name !== "manifest.json");
      writeFileSync(
        manifestArchive,
        createTarGz([
          { name: "manifest.json", data: Buffer.from(`${JSON.stringify(manifest)}\n`) },
          { name: binaryName, data: files.get(binaryName) },
        ]),
      );
      writeFileSync(path.join(badRoot, "SHA256SUMS"), `${hash(readFileSync(manifestArchive))}  ${bad.archives[0].name}\n`, "utf8");
      assert.throws(
        () => verifyReleaseDirectory({ directory: badRoot, version: bad.version, platforms: ["linux-x64"], expectedCommit: EXPECTED_COMMIT }),
        /manifest mismatch/,
      );
    } finally {
      rmSync(badRoot, { recursive: true, force: true });
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("release verifier parses release version and platform options", () => {
  assert.deepEqual(parseVerifyArgs(["--release", "v0.1.7", "--dir", "assets", "--platforms", "linux-x64", "--smoke-platform", "linux-x64"]), {
    directory: "assets",
    version: "0.1.7",
    release: "v0.1.7",
    platforms: ["linux-x64"],
    smokePlatform: "linux-x64",
    current: false,
  });
  assert.equal(parseVerifyArgs(["--current"]).current, true);
});

test("release verifier CLI --current verifies and smoke-tests the native build", () => {
  const platform = platformKey();
  const version = readVersion(REPOSITORY_ROOT);
  const archiveName = `moder-core-${version}-${platform}.tar.gz`;
  const sourceArchive = path.join(REPOSITORY_ROOT, "dist", archiveName);
  assert.equal(
    existsSync(sourceArchive),
    true,
    `missing ${archiveName}; build the current platform package before running release tests`,
  );
  const root = mkdtempSync(path.join(os.tmpdir(), "moder-core-verify-current-"));
  try {
    const archivePath = path.join(root, archiveName);
    copyFileSync(sourceArchive, archivePath);
    writeFileSync(
      path.join(root, "SHA256SUMS"),
      `${hash(readFileSync(archivePath))}  ${archiveName}\n`,
      "utf8",
    );
    const result = spawnSync(
      process.execPath,
      [path.join(REPOSITORY_ROOT, "scripts", "verify-release.mjs"), "--dir", root, "--current"],
      {
        cwd: REPOSITORY_ROOT,
        encoding: "utf8",
        windowsHide: true,
      },
    );
    assert.equal(result.status, 0, result.stderr || result.stdout);
    assert.deepEqual(JSON.parse(result.stdout), {
      ok: true,
      version,
      platforms: [platform],
    });
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("release verifier rejects a renamed platform binary", () => {
  const root = mkdtempSync(path.join(os.tmpdir(), "moder-core-verify-release-binary-"));
  try {
    const release = makeRelease(root, ["win32-x64"]);
    const archiveName = release.archives[0].name;
    const archivePath = path.join(root, archiveName);
    const files = readTarGz(readFileSync(archivePath));
    const manifest = JSON.parse(files.get("manifest.json").toString("utf8"));
    const customPath = path.join(root, "custom-name.exe");
    writeFileSync(customPath, files.get("moder-core.exe"));
    const packed = packCorePackage({
      binaryPath: customPath,
      binaryName: "custom-name.exe",
      archivePath,
      manifest: {
        ...manifest,
        binary: "custom-name.exe",
        binarySha256: "",
      },
      mtime: 1700000000,
    });
    const sumsPath = path.join(root, "SHA256SUMS");
    const sums = readFileSync(sumsPath, "utf8")
      .split(/\r?\n/)
      .map((line) => (line.endsWith(`  ${archiveName}`) ? `${packed.archiveSha256}  ${archiveName}` : line))
      .join("\n");
    writeFileSync(sumsPath, sums, "utf8");
    assert.throws(
      () => verifyReleaseDirectory({ directory: root, version: release.version, platforms: ["win32-x64"], expectedCommit: EXPECTED_COMMIT }),
      /binary name mismatch/,
    );
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("release verifier rejects test-only sandbox helpers in release binaries", () => {
  const root = mkdtempSync(path.join(os.tmpdir(), "moder-core-verify-release-test-helpers-"));
  try {
    const release = makeRelease(root, ["linux-x64"], () =>
      Buffer.from("...moder_sandbox_test_abandon...", "utf8"),
    );
    assert.throws(
      () => verifyReleaseDirectory({
        directory: root,
        version: release.version,
        platforms: ["linux-x64"],
        expectedCommit: EXPECTED_COMMIT,
      }),
      /test-only sandbox helpers/,
    );
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("release verifier requires the manifest schema version and contract digests", () => {
  const root = mkdtempSync(path.join(os.tmpdir(), "moder-core-verify-release-contract-"));
  try {
    const cases = [
      [
        "missing contract",
        (manifest) => {
          delete manifest.contract;
        },
        /manifest contract missing/,
      ],
      [
        "schema version",
        (manifest) => {
          manifest.schemaVersion = 999;
        },
        /manifest mismatch/,
      ],
      [
        "schema digest",
        (manifest) => {
          manifest.contract.schemaSha256 = "0".repeat(64);
        },
        /manifest contract mismatch.*schemaSha256/,
      ],
      [
        "fixture digest",
        (manifest) => {
          manifest.contract.fixturesSha256 = "0".repeat(64);
        },
        /manifest contract mismatch.*fixturesSha256/,
      ],
      [
        "fixture count",
        (manifest) => {
          manifest.contract.fixtureCount += 1;
        },
        /manifest contract mismatch.*fixtureCount/,
      ],
      [
        "catalog digest",
        (manifest) => {
          manifest.contract.catalogSha256 = "0".repeat(64);
        },
        /manifest contract mismatch.*catalogSha256/,
      ],
      [
        "SDK type digest",
        (manifest) => {
          manifest.contract.sdkTypesSha256 = "0".repeat(64);
        },
        /manifest contract mismatch.*sdkTypesSha256/,
      ],
      [
        "developer reference digest",
        (manifest) => {
          manifest.contract.developerReferenceSha256 = "0".repeat(64);
        },
        /manifest contract mismatch.*developerReferenceSha256/,
      ],
      [
        "developer page digest",
        (manifest) => {
          manifest.contract.developerPageSha256 = "0".repeat(64);
        },
        /manifest contract mismatch.*developerPageSha256/,
      ],
      [
        "developer contract digest",
        (manifest) => {
          manifest.contract.developerContractSha256 = "0".repeat(64);
        },
        /manifest contract mismatch.*developerContractSha256/,
      ],
      [
        "shared site script digest",
        (manifest) => {
          manifest.contract.siteScriptSha256 = "0".repeat(64);
        },
        /manifest contract mismatch.*siteScriptSha256/,
      ],
      [
        "SDK runtime digest",
        (manifest) => {
          manifest.contract.sdkClientSha256 = "0".repeat(64);
        },
        /manifest contract mismatch.*sdkClientSha256/,
      ],
    ];
    for (const [label, mutate, expectedError] of cases) {
      const release = makeRelease(root, ["win32-x64"]);
      rewriteManifest(root, release.archives[0].name, mutate);
      assert.throws(
        () =>
          verifyReleaseDirectory({
            directory: root,
            version: release.version,
            platforms: ["win32-x64"],
            expectedCommit: EXPECTED_COMMIT,
          }),
        expectedError,
        label,
      );
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("release verifier accepts the exact pinned v0.1.10 manifest contract", () => {
  const root = mkdtempSync(path.join(os.tmpdir(), "moder-core-verify-release-legacy-"));
  try {
    const release = makeLegacyRelease(root);
    assert.deepEqual(
      verifyReleaseDirectory({
        directory: root,
        version: release.version,
        platforms: ["win32-x64"],
      }),
      { ok: true, version: "0.1.10", platforms: ["win32-x64"] },
    );
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("release verifier fails closed for incomplete or altered legacy manifests", () => {
  const root = mkdtempSync(path.join(os.tmpdir(), "moder-core-verify-release-legacy-errors-"));
  try {
    const cases = [
      [
        "missing legacy field",
        (manifest) => {
          delete manifest.contract.fixtureCount;
        },
        /manifest contract missing fields.*fixtureCount/,
      ],
      [
        "unexpected field in legacy contract",
        (manifest) => {
          manifest.contract.catalog = "schema/mbp-catalog.json";
        },
        /manifest contract unexpected fields.*catalog/,
      ],
      [
        "altered legacy schema digest",
        (manifest) => {
          manifest.contract.schemaSha256 = "0".repeat(64);
        },
        /manifest contract mismatch.*schemaSha256/,
      ],
      [
        "altered legacy fixture digest",
        (manifest) => {
          manifest.contract.fixturesSha256 = "0".repeat(64);
        },
        /manifest contract mismatch.*fixturesSha256/,
      ],
      [
        "non-numeric legacy fixture count",
        (manifest) => {
          manifest.contract.fixtureCount = "12";
        },
        /manifest contract mismatch.*fixtureCount/,
      ],
      [
        "full current contract on legacy release",
        (manifest) => {
          manifest.contract = releaseContract(REPOSITORY_ROOT);
        },
        /manifest contract unexpected fields/,
      ],
    ];
    for (const [label, mutate, expectedError] of cases) {
      const release = makeLegacyRelease(root);
      rewriteManifest(root, release.archives[0].name, mutate);
      assert.throws(
        () =>
          verifyReleaseDirectory({
            directory: root,
            version: release.version,
            platforms: ["win32-x64"],
          }),
        expectedError,
        label,
      );
    }
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});

test("release verifier rejects unknown fields in current manifest contracts", () => {
  const root = mkdtempSync(path.join(os.tmpdir(), "moder-core-verify-release-current-extra-"));
  try {
    const release = makeRelease(root, ["win32-x64"]);
    rewriteManifest(root, release.archives[0].name, (manifest) => {
      manifest.contract.unverifiableField = true;
    });
    assert.throws(
      () =>
        verifyReleaseDirectory({
          directory: root,
          version: release.version,
          platforms: ["win32-x64"],
          expectedCommit: EXPECTED_COMMIT,
        }),
      /manifest contract unexpected fields.*unverifiableField/,
    );
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
