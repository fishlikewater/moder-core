import assert from "node:assert/strict";
import { existsSync, mkdtempSync, readFileSync, rmSync } from "node:fs";
import { spawn, spawnSync } from "node:child_process";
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

function requireOldCoreBinary(t) {
  const configured = process.env.MODER_OLD_CORE_BINARY;
  if (!configured) {
    if (process.env.MODER_REQUIRE_NATIVE_SMOKE === "1") {
      throw new Error(
        "compatibility matrix requires released v0.1.10 Core; set MODER_OLD_CORE_BINARY",
      );
    }
    t.skip(
      "released v0.1.10 Core is not available in this source-only run; set MODER_OLD_CORE_BINARY",
    );
    return null;
  }
  if (!existsSync(configured)) {
    throw new Error(`MODER_OLD_CORE_BINARY does not exist: ${configured}`);
  }
  const version = spawnSync(configured, ["version"], {
    encoding: "utf8",
    windowsHide: true,
  });
  assert.equal(version.status, 0, version.stderr || version.stdout);
  assert.equal(
    (version.stdout ?? "").trim(),
    "moder-core 0.1.10",
    `MODER_OLD_CORE_BINARY must be the released v0.1.10 Core: ${configured}`,
  );
  return configured;
}

async function importBuiltSdk() {
  const sdkPath = path.join(ROOT, "sdk", "typescript", "dist", "src", "client.js");
  if (!existsSync(sdkPath)) {
    throw new Error(`compatibility matrix requires built SDK artifact: ${sdkPath}`);
  }
  return import(pathToFileURL(sdkPath).href);
}

function cleanupDirectory(directory) {
  rmSync(directory, { recursive: true, force: true, maxRetries: 10, retryDelay: 50 });
}

function sessionMode(event) {
  if (event?.mode !== undefined) return event.mode;
  if (event?.session?.mode !== undefined) return event.session.mode;
  return event?.data?.session?.mode;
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

test("new SDK sends only pre-negotiation fields to a released v0.1.10 Core", async (t) => {
  const binary = requireOldCoreBinary(t);
  if (!binary) return;
  const sdk = await importBuiltSdk();
  const sessionRoot = mkdtempSync(path.join(tmpdir(), "moder-compat-old-core-fields-"));
  const transport = new sdk.NdjsonTransport({
    command: binary,
    args: ["serve", "--stdio"],
    env: { MODER_SESSION_ROOT: sessionRoot },
  });
  const client = new sdk.ModerClient(transport);
  const sentFrames = [];
  const send = transport.send.bind(transport);
  transport.send = (frame) => {
    sentFrames.push(JSON.parse(JSON.stringify(frame)));
    send(frame);
  };
  try {
    client.start();
    const initialized = await client.initialize({
      protocolVersion: "mbp/1",
      clientInfo: { name: "compat-old-core-test", version: "1.0.0" },
      workspace: { id: "ws_unnegotiated", root: path.dirname(sessionRoot) },
      capabilities: {
        pluginTools: true,
        hostInteractions: true,
        capabilityDiscovery: true,
        product: "compat-test",
      },
      config: { language: "zh-CN" },
    });
    assert.equal(initialized.protocolVersion, "mbp/1");
    assert.equal(initialized.serverInfo.name, "moder-core");
    assert.equal(initialized.serverInfo.version, "0.1.10");
    const initializeFrames = sentFrames.filter((frame) => frame.method === "initialize");
    assert.equal(initializeFrames.length, 1);
    const [initializeFrame] = initializeFrames;
    assert.deepEqual(Object.keys(initializeFrame).sort(), ["id", "jsonrpc", "method", "params"]);
    assert.deepEqual(
      Object.keys(initializeFrame.params).sort(),
      ["clientInfo", "protocolVersion"],
    );
    assert.equal(initializeFrame.params.protocolVersion, "mbp/1");
    assert.deepEqual(initializeFrame.params.clientInfo, {
      name: "compat-old-core-test",
      version: "1.0.0",
    });
    for (const field of ["workspace", "capabilities", "config", "agentProfile"]) {
      assert.equal(Object.hasOwn(initializeFrame.params, field), false, field);
    }
  } finally {
    client.close();
    cleanupDirectory(sessionRoot);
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
    cleanupDirectory(sessionRoot);
  }
});

test("new SDK and new Core complete the real initialize and query round trip", async () => {
  const { ModerClient } = await importBuiltSdk();
  const binary = requireCoreBinary();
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

test("a session created and switched by v0.1.10 is readable by the new Core", async (t) => {
  const oldBinary = requireOldCoreBinary(t);
  if (!oldBinary) return;
  const sdk = await importBuiltSdk();
  const newBinary = requireCoreBinary();
  const sessionRoot = mkdtempSync(path.join(tmpdir(), "moder-compat-v010-session-"));
  const sessionId = "sess_compat_v010";
  const oldClient = new sdk.ModerClient({
    command: oldBinary,
    args: ["serve", "--stdio"],
    env: { MODER_SESSION_ROOT: sessionRoot },
  });
  let newClient;
  try {
    oldClient.start();
    await oldClient.initialize({
      protocolVersion: "mbp/1",
      clientInfo: { name: "compat-old-core-session", version: "1.0.0" },
    });
    await oldClient.request("config/providers/set", {
      providers: [
        {
          id: "p1",
          kind: "openai-compatible",
          baseUrl: "http://127.0.0.1:9/v1",
          apiKey: "compat-test-only",
          models: [{ id: "m1" }],
        },
      ],
    });
    const created = await oldClient.request("session/create", {
      workspaceId: "ws_compat",
      sessionId,
      title: "v0.1.10 compatibility",
      titleGenerationEnabled: false,
      model: { providerId: "p1", modelId: "m1" },
      mode: "build",
    });
    assert.equal(created.session.sessionId, sessionId);
    assert.equal(created.session.mode, "build");
    const updated = await oldClient.request("session/setMode", {
      sessionId,
      mode: "plan",
    });
    assert.equal(updated.mode, "plan");
    const oldEvents = await oldClient.readSessionEvents(sessionId);
    assert.equal(
      oldEvents.events.some(
        (event) => event.method === "session/updated" && sessionMode(event) === "plan",
      ),
      true,
      "old Core must persist a mode update event",
    );
    oldClient.close();

    newClient = new sdk.ModerClient({
      command: newBinary,
      args: ["serve", "--stdio"],
      env: { MODER_SESSION_ROOT: sessionRoot },
    });
    newClient.start();
    await newClient.initialize({
      protocolVersion: "mbp/1",
      clientInfo: { name: "compat-new-core-reader", version: "0.1.11" },
    });
    const listed = await newClient.request("session/list", { workspaceId: "ws_compat" });
    assert.equal(
      listed.sessions.some((session) => session.sessionId === sessionId && session.mode === "plan"),
      true,
      "new Core must list the v0.1.10 session with its persisted mode",
    );
    const loaded = await newClient.loadSession(sessionId);
    assert.equal(loaded.session.sessionId, sessionId);
    assert.equal(loaded.session.mode, "plan");
    const newEvents = await newClient.readSessionEvents(sessionId);
    assert.equal(
      newEvents.events.some(
        (event) => event.method === "session/updated" && sessionMode(event) === "plan",
      ),
      true,
      "new Core must replay the v0.1.10 update event",
    );
  } finally {
    oldClient.close();
    newClient?.close();
    cleanupDirectory(sessionRoot);
  }
});
