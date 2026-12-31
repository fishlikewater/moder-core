import assert from "node:assert/strict";
import { existsSync, mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import test from "node:test";
import { fileURLToPath } from "node:url";

import {
  FrameTooLargeError,
  ModerClient,
  NdjsonTransport,
  OutcomeUnknownError,
  RequestTimeoutError,
} from "../dist/src/client.js";

const REPOSITORY_ROOT = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "../../..",
);
const REAL_CORE = process.env.MODER_CORE_BINARY ||
  path.join(
    REPOSITORY_ROOT,
    "dist",
    process.platform === "win32" ? "win32-x64" : "linux-x64",
    process.platform === "win32" ? "moder-core.exe" : "moder-core",
  );

function fakeCore(script, options = {}) {
  return new NdjsonTransport({
    command: process.execPath,
    args: ["--input-type=module", "-e", script],
    ...options,
  });
}

test("multibyte ndjson frames decode across chunks", async () => {
  const transport = fakeCore(`
    process.stdin.once("data", () => {
      const frame = Buffer.from(JSON.stringify({jsonrpc:"2.0",id:1,result:{text:"你好"}}) + "\\n", "utf8");
      const split = frame.indexOf(Buffer.from("好", "utf8")) + 1;
      process.stdout.write(frame.subarray(0, split));
      setTimeout(() => process.stdout.write(frame.subarray(split)), 5);
    });
  `);
  const client = new ModerClient(transport);
  client.start();
  const result = await client.request("server/info", {});
  assert.deepEqual(result, { text: "你好" });
  client.close();
});

test("multiple complete frames in one chunk do not share the frame limit", async () => {
  const transport = fakeCore(`
    process.stdin.once("data", () => {
      process.stdout.write(
        JSON.stringify({jsonrpc:"2.0",id:1,result:{ok:1}}) + "\\n" +
        JSON.stringify({jsonrpc:"2.0",id:2,result:{ok:2}}) + "\\n",
      );
    });
  `, { maxFrameBytes: 64 });
  const client = new ModerClient(transport);
  client.start();
  const first = client.request("server/info", {});
  const second = client.request("server/info", {});
  await assert.doesNotReject(async () => {
    assert.deepEqual(await first, { ok: 1 });
    assert.deepEqual(await second, { ok: 2 });
  });
  client.close();
});

test("client handles reverse request and notification", async () => {
  const seen = [];
  let reverseReply = "";
  const transport = fakeCore(`
    let sent = false;
    process.stdin.on("data", chunk => {
      for (const line of chunk.toString().split("\\n").filter(Boolean)) {
        const request = JSON.parse(line);
        if (request.id === "m-1") {
          process.stderr.write(JSON.stringify(request.result));
          continue;
        }
        if (sent) continue;
        sent = true;
        process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:request.id,result:{ok:true}}) + "\\n");
        process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:"m-1",method:"host/tool/list",params:{sessionId:"s"}}) + "\\n");
        process.stdout.write(JSON.stringify({jsonrpc:"2.0",method:"session/updated",params:{sessionId:"s"}}) + "\\n");
      }
    });
  `);
  const client = new ModerClient(transport);
  client.onReverseRequest("host/tool/list", () => ({ tools: [] }));
  client.onEvent((event) => seen.push(event));
  transport.on("stderr", (chunk) => {
    reverseReply += chunk;
  });
  try {
    client.start();
    const result = await client.request("server/info", {});
    assert.deepEqual(result, { ok: true });
    await new Promise((resolve) => setTimeout(resolve, 20));
    assert.equal(seen.length, 1);
    assert.deepEqual(JSON.parse(reverseReply), { tools: [] });
  } finally {
    client.close();
  }
});

test("typed event subscriptions filter by the declared event name", async () => {
  const transport = fakeCore(`
    process.stdin.once("data", chunk => {
      const request = JSON.parse(chunk.toString());
      process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:request.id,result:{ok:true}}) + "\\n");
      process.stdout.write(JSON.stringify({jsonrpc:"2.0",method:"session/updated",params:{sessionId:"s"}}) + "\\n");
      process.stdout.write(JSON.stringify({jsonrpc:"2.0",method:"turn/completed",params:{turnId:"t"}}) + "\\n");
    });
  `);
  const client = new ModerClient(transport);
  const seen = [];
  client.onTypedEvent("turn/completed", (event) => seen.push(event.method));
  try {
    client.start();
    await client.request("server/info", {});
    await new Promise((resolve) => setTimeout(resolve, 20));
    assert.deepEqual(seen, ["turn/completed"]);
  } finally {
    client.close();
  }
});

test("fatal inbound framing errors make side-effect outcomes unknown", async () => {
  const transport = fakeCore(`
    process.stdin.once("data", () => {
      process.stdout.write(JSON.stringify({jsonrpc:"2.0",method:"turn/completed",params:{text:"x".repeat(200)}}) + "\\n");
    });
  `, { maxFrameBytes: 256 });
  const client = new ModerClient(transport);
  try {
    client.start();
    await assert.rejects(
      client.request("turn/start", { sessionId: "s", input: "hello" }),
      (error) => error instanceof OutcomeUnknownError,
    );
  } finally {
    client.close();
  }
});

test("notification, cancellation and replay helpers emit typed protocol frames", async () => {
  const received = [];
  const transport = fakeCore(`
    process.stdin.on("data", chunk => {
      for (const line of chunk.toString().split("\\n").filter(Boolean)) {
        const frame = JSON.parse(line);
        if (frame.method === "server/info") {
          process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:frame.id,result:{ok:true}}) + "\\n");
        } else {
          process.stderr.write(JSON.stringify(frame) + "\\n");
          if (frame.method === "session/load") {
            process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:frame.id,result:{session:{sessionId:frame.params.sessionId}}}) + "\\n");
          }
          if (frame.method === "session/events") {
            process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:frame.id,result:{events:[],nextSeq:1}}) + "\\n");
          }
          if (frame.method === "turn/interrupt") {
            process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:frame.id,result:{interrupted:true}}) + "\\n");
          }
        }
      }
    });
  `);
  const client = new ModerClient(transport);
  let stderr = "";
  transport.on("stderr", (chunk) => {
    stderr += chunk;
  });
  try {
    client.start();
    client.cancelRequest("request-1", "user");
    await client.loadSession("s");
    await client.readSessionEvents("s", 3, 7);
    await client.interruptTurn("s", "t");
    await new Promise((resolve) => setTimeout(resolve, 20));
    const frames = stderr.trim().split("\n").map((line) => JSON.parse(line));
    assert.deepEqual(frames[0], {
      jsonrpc: "2.0",
      method: "request/cancel",
      params: { id: "request-1", reason: "user" },
    });
    assert.deepEqual(frames.slice(1).map((frame) => frame.method), [
      "session/load",
      "session/events",
      "turn/interrupt",
    ]);
    assert.deepEqual(frames[2].params, { sessionId: "s", fromSeq: 3, limit: 7 });
  } finally {
    client.close();
  }
});

test("lost side effect reply is outcome unknown and not resent", async () => {
  const temp = mkdtempSync(path.join(tmpdir(), "moder-sdk-"));
  try {
    const transport = new NdjsonTransport({
      command: process.execPath,
      args: ["--input-type=module", "-e", `
        let count = 0;
        process.stdin.on("data", chunk => {
          count += chunk.toString().split("\\n").filter(Boolean).length;
          setTimeout(() => {
            process.stderr.write(String(count));
            process.exit(0);
          }, 5);
        });
      `],
    });
    let sends = "";
    transport.on("stderr", (chunk) => {
      sends += chunk;
    });
    const client = new ModerClient(transport);
    client.start();
    const pending = client.request("turn/start", { sessionId: "s", input: "hello" });
    await assert.rejects(pending, (error) => error instanceof OutcomeUnknownError);
    assert.equal(sends, "1");
  } finally {
    rmSync(temp, { recursive: true, force: true });
  }
});

test("reconnect ignores delayed exit from the previous child", async () => {
  const transport = fakeCore(`
    process.stdin.on("data", chunk => {
      for (const line of chunk.toString().split("\\n").filter(Boolean)) {
        const request = JSON.parse(line);
        process.stdout.write(JSON.stringify({
          jsonrpc: "2.0",
          id: request.id,
          result: { generation: process.pid },
        }) + "\\n");
      }
    });
  `);
  const client = new ModerClient(transport);
  const initializeParams = {
    protocolVersion: "mbp/1",
    clientInfo: { name: "reconnect-test", version: "0.1.10" },
  };
  try {
    client.start();
    const first = await client.initialize(initializeParams);
    const oldChild = transport.child;
    assert.ok(oldChild);
    const reconnect = client.reconnect(initializeParams);
    for (let attempt = 0; attempt < 50 && transport.child === oldChild; attempt += 1) {
      await new Promise((resolve) => setTimeout(resolve, 2));
    }
    assert.notEqual(transport.child, oldChild);
    oldChild.stdout.emit(
      "data",
      Buffer.from(JSON.stringify({ jsonrpc: "2.0", id: 999, result: { stale: true } }) + "\n"),
    );
    oldChild.stderr.emit("data", "stale stderr");
    oldChild.emit("error", new Error("stale child error"));
    oldChild.emit("exit", 0, null);
    const second = await reconnect;
    assert.notEqual(second.generation, first.generation);
    assert.equal(client.isInitialized, true);
    assert.equal(transport.isOpen, true);
    const current = await client.request("server/info", {});
    assert.notEqual(current.generation, first.generation);
  } finally {
    client.close();
  }
});

test("side effect timeout reports unknown outcome", async () => {
  const transport = fakeCore(`
    process.stdin.on("data", () => {});
  `);
  const client = new ModerClient(transport);
  try {
    client.start();
    await assert.rejects(
      client.request("turn/start", { sessionId: "s", input: "hello" }, { timeoutMs: 20 }),
      (error) => error instanceof OutcomeUnknownError &&
        error.method === "turn/start" &&
        error.outcomeUnknown === true,
    );
  } finally {
    client.close();
  }
});

test("safe query timeout remains retryable timeout", async () => {
  const transport = fakeCore(`
    process.stdin.on("data", () => {});
  `);
  const client = new ModerClient(transport);
  try {
    client.start();
    await assert.rejects(
      client.request("server/info", {}, { timeoutMs: 20 }),
      (error) => error instanceof RequestTimeoutError &&
        error.method === "server/info" &&
        error.code === "request_timeout",
    );
  } finally {
    client.close();
  }
});

test("oversized outbound frames fail before writing", () => {
  const transport = new NdjsonTransport({
    command: process.execPath,
    args: ["-e", "process.stdin.resume()"],
    maxFrameBytes: 32,
  });
  transport.start();
  assert.throws(
    () => transport.send({ jsonrpc: "2.0", id: 1, method: "server/info", params: { text: "x".repeat(100) } }),
    FrameTooLargeError,
  );
  transport.close();
});

test("real moder core accepts a typed initialize handshake", { skip: !existsSync(REAL_CORE) }, async () => {
  const sessionRoot = mkdtempSync(path.join(tmpdir(), "moder-sdk-real-"));
  const client = new ModerClient({
    command: REAL_CORE,
    args: ["serve", "--stdio"],
    env: { MODER_SESSION_ROOT: sessionRoot },
  });
  try {
    client.start();
    const initialized = await client.initialize({
      protocolVersion: "mbp/1",
      clientInfo: { name: "moder-typescript-sdk-test", version: "0.1.10" },
      capabilities: { capabilityDiscovery: true },
    }, { sendOptional: true });
    assert.equal(initialized.protocolVersion, "mbp/1");
    assert.equal(initialized.serverInfo.name, "moder-core");
    assert.equal(typeof initialized.capabilities.streaming, "boolean");
  } finally {
    client.close();
    rmSync(sessionRoot, { recursive: true, force: true });
  }
});
