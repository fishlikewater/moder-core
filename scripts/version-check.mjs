import { existsSync, readFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { readVersion } from "./build-info.mjs";

function readText(root, relativePath) {
  const file = path.join(root, relativePath);
  if (!existsSync(file)) {
    throw new Error(`file not found: ${file}`);
  }
  return readFileSync(file, { encoding: "utf8" });
}

function matchVersion(text, pattern, file) {
  const match = pattern.exec(text);
  if (!match || typeof match[1] !== "string") {
    throw new Error(`version field not found in ${file}`);
  }
  return match[1];
}

export function checkVersion(root) {
  let version = "";
  try {
    version = readVersion(root);
  } catch (error) {
    return {
      ok: false,
      version,
      checked: {},
      errors: [error.message],
    };
  }
  const checked = {};
  const errors = [];
  const verify = (relativePath, reader) => {
    try {
      const actual = reader();
      checked[relativePath] = actual;
      if (actual !== version) {
        errors.push(`${relativePath}: expected ${version}, found ${actual}`);
      }
    } catch (error) {
      errors.push(`${relativePath}: ${error.message}`);
    }
  };
  verify("moon.mod", () =>
    matchVersion(
      readText(root, "moon.mod"),
      /^version\s*=\s*"([^"]+)"/m,
      "moon.mod",
    ),
  );
  verify("platform/build_info.generated.mbt", () =>
    matchVersion(
      readText(root, "platform/build_info.generated.mbt"),
      /let\s+build_version\s*:\s*String\s*=\s*"([^"]+)"/,
      "platform/build_info.generated.mbt",
    ),
  );
  return {
    ok: errors.length === 0,
    version,
    checked,
    errors,
  };
}

const isMain =
  typeof process.argv[1] === "string" &&
  path.resolve(process.argv[1]) === fileURLToPath(import.meta.url);

if (isMain) {
  const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
  const result = checkVersion(root);
  if (!result.ok) {
    for (const error of result.errors) {
      console.error(`version-check: ${error}`);
    }
    process.exitCode = 1;
  } else {
    console.log(`version-check: ok (${result.version})`);
  }
}
