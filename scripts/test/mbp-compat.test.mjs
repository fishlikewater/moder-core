import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { spawn } from "node:child_process";
import { createInterface } from "node:readline";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath, pathToFileURL } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const binaryName = process.platform === "win32" ? "moder-core.exe" : "moder-core";
const platformName = process.platform === "win32"
  ? "win32"
  : process.platform === "darwin"
    ? "darwin"
    : "linux";
const architectureName = process.arch === "arm64" ? "arm64" : "x64";
const CORE_BINARY_CANDIDATES = process.env.MODER_CORE_BINARY
  ? [process.env.MODER_CORE_BINARY]
  : [
      path.join(ROOT, "dist", `${platformName}-${architectureName}`, binaryName),
      path.join(
        ROOT,
        "_build",
        "native",
        "release",
        "build",
        "cmd",
        "main",
        process.platform === "win32" ? "main.exe" : "main",
      ),
    ];

function requireCoreBinary() {
  const coreBinary = CORE_BINARY_CANDIDATES.find((candidate) => existsSync(candidate));
  if (!coreBinary) {
    throw new Error(
      `compatibility matrix requires native Core artifact: ${CORE_BINARY_CANDIDATES.join(", ")}`,
    );
  }
  return coreBinary;
}

test("SDK, catalog, schema and developer reference share one protocol snapshot", () => {
  const catalog = JSON.parse(
    readFileSync(path.join(ROOT, "schema", "mbp-catalog.json"), { encoding: "utf8" }),
  );
  const reference = JSON.parse(
    readFileSync(path.join(ROOT, "docs", "assets", "mbp-reference.generated.json"), {
      encoding: "utf8",
    }),
  );
  const types = readFileSync(
    path.join(ROOT, "sdk", "typescript", "src", "types.generated.ts"),
    { encoding: "utf8" },
  );
  assert.equal(catalog.protocolVersion, "mbp/1");
  assert.equal(reference.protocolVersion, catalog.protocolVersion);
  assert.equal(reference.catalogVersion, catalog.catalogVersion);
  assert.equal(reference.source.schemaSha256, catalog.schema.sha256);
  assert.match(types, /export const protocolVersion = "mbp\/1"/);
  assert.match(types, /export type MethodName =/);
  assert.match(types, /export type EventName =/);
});

test("new SDK omits optional capability parameters for an old Core", async () => {
  let observedInitialize;
  const sdk = await import(
    pathToFileURL(path.join(ROOT, "sdk", "typescript", "dist", "src", "client.js")).href,
  );
  const transport = new sdk.NdjsonTransport({
    command: process.execPath,
    args: [
      "--input-type=module",
      "-e",
      [
        "process.stdin.on('data', chunk => {",
        "const request = JSON.parse(chunk.toString());",
        "if (request.method !== 'initialize') {",
        "process.stdout.write(JSON.stringify({jsonrpc:'2.0',id:request.id,error:{code:-32602,message:'unexpected optional field'}})+'\\n'); return;",
        "}",
        "process.stderr.write(JSON.stringify(request.params));",
        "process.stdout.write(JSON.stringify({jsonrpc:'2.0',id:request.id,result:{protocolVersion:'mbp/1',serverInfo:{name:'old-core',version:'0.1.0'},capabilities:{streaming:true},agentProfileApplied:false,sessionStorage:{root:'memory'}}})+'\\n');",
        "});",
      ].join(""),
    ],
  });
  const client = new sdk.ModerClient(transport);
  let stderr = "";
  transport.on("stderr", (chunk) => {
    stderr += chunk;
  });
  try {
    client.start();
    const initialized = await client.initialize({
      protocolVersion: "mbp/1",
      clientInfo: { name: "compat-test", version: "1.0.0" },
      capabilities: { capabilityDiscovery: true },
    });
    assert.equal(initialized.serverInfo.name, "old-core");
    observedInitialize = JSON.parse(stderr);
    assert.equal("capabilities" in observedInitialize, false);
  } finally {
    client.close();
  }
});

test("legacy host and new Core complete a raw MBP handshake and query", async () => {
  const binary = requireCoreBinary();
  const sessionRoot = mkdtempSync(path.join(tmpdir(), "moder-compat-legacy-host-"));
  const child = spawn(binary, ["serve", "--stdio"], {
    env: { ...process.env, MODER_SESSION_ROOT: sessionRoot },
    stdio: ["pipe", "pipe", "pipe"],
    windowsHide: true,
  });
  const lines = createInterface({ input: child.stdout });
  const nextFrame = () =>
    new Promise((resolve, reject) => {
      const onLine = (line) => {
        try {
          resolve(JSON.parse(line));
        } catch (error) {
          reject(error);
        }
      };
      lines.once("line", onLine);
      child.once("error", reject);
    });
  const send = (frame) => child.stdin.write(`${JSON.stringify(frame)}\n`, "utf8");
  try {
    send({
      jsonrpc: "2.0",
      id: 1,
      method: "initialize",
      params: { protocolVersion: "mbp/1", clientInfo: { name: "legacy-host", version: "0.1.0" } },
    });
    const initialized = await nextFrame();
    assert.equal(initialized.id, 1);
    assert.equal(initialized.result.protocolVersion, "mbp/1");
    send({ jsonrpc: "2.0", id: 2, method: "server/ping", params: {} });
    const ping = await nextFrame();
    assert.equal(ping.id, 2);
    assert.equal(typeof ping.result.now, "number");
  } finally {
    lines.close();
    child.kill();
    rmSync(sessionRoot, { recursive: true, force: true });
  }
});

test("new SDK and new Core complete the real initialize and query round trip", async () => {
  const sdkPath = path.join(ROOT, "sdk", "typescript", "dist", "src", "client.js");
  if (!existsSync(sdkPath)) {
    throw new Error(`compatibility matrix requires built SDK artifact: ${sdkPath}`);
  }
  const binary = requireCoreBinary();
  const { ModerClient } = await import(pathToFileURL(sdkPath).href);
  const client = new ModerClient({ command: binary, args: ["serve", "--stdio"] });
  try {
    client.start();
    const initialized = await client.initialize({
      protocolVersion: "mbp/1",
      clientInfo: { name: "compat-test", version: "1.0.0" },
      capabilities: { capabilityDiscovery: true },
    });
    assert.equal(initialized.protocolVersion, "mbp/1");
    assert.equal(initialized.serverInfo.name, "moder-core");
    const ping = await client.request("server/ping", {});
    assert.equal(typeof ping.now, "number");
  } finally {
    client.close();
  }
});
