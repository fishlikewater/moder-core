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
  parseRpcId,
  RequestTimeoutError,
} from "../dist/src/client.js";

const REPOSITORY_ROOT = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "../../..",
);
const PLATFORM_DIRECTORIES = Object.freeze({
  "win32-x64": "win32-x64",
  "linux-x64": "linux-x64",
  "darwin-arm64": "darwin-arm64",
});
const PLATFORM_DIRECTORY = PLATFORM_DIRECTORIES[`${process.platform}-${process.arch}`];
const CORE_BINARY_NAME = process.platform === "win32" ? "moder-core.exe" : "moder-core";
const REAL_CORE_CANDIDATES = [
  ...(PLATFORM_DIRECTORY ? [path.join(REPOSITORY_ROOT, "dist", PLATFORM_DIRECTORY, CORE_BINARY_NAME)] : []),
  path.join(
    REPOSITORY_ROOT,
    "_build",
    "native",
    "release",
    "build",
    "cmd",
    "main",
    process.platform === "win32" ? "main.exe" : "main",
  ),
];
const EXPLICIT_REAL_CORE = process.env.MODER_CORE_BINARY;
const REAL_CORE = EXPLICIT_REAL_CORE ||
  REAL_CORE_CANDIDATES.find((candidate) => existsSync(candidate)) ||
  REAL_CORE_CANDIDATES[0];
const REQUIRE_NATIVE_SMOKE = process.env.MODER_REQUIRE_NATIVE_SMOKE === "1";
const REAL_CORE_SKIP_REASON =
  !EXPLICIT_REAL_CORE && !REQUIRE_NATIVE_SMOKE && !existsSync(REAL_CORE)
    ? `native Core binary not built at ${REAL_CORE_CANDIDATES.join(", ")}; run node scripts/build.mjs or set MODER_CORE_BINARY`
    : false;

function fakeCore(script, options = {}) {
  return new NdjsonTransport({
    command: process.execPath,
    args: ["--input-type=module", "-e", script],
    ...options,
  });
}

async function waitFor(predicate, message, timeoutMs = 3_000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    if (predicate()) {
      return;
    }
    await new Promise((resolve) => setTimeout(resolve, 5));
  }
  assert.fail(message);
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
    const parseReverseReply = () => {
      try {
        return JSON.parse(reverseReply);
      } catch {
        return null;
      }
    };
    await waitFor(
      () => seen.length === 1 && parseReverseReply() !== null,
      `reverse request reply was not captured: ${JSON.stringify(reverseReply)}`,
    );
    assert.equal(seen.length, 1);
    assert.deepEqual(parseReverseReply(), { tools: [] });
  } finally {
    client.close();
  }
});

test("reverse handlers returning non-objects send structured errors", async () => {
  const invalidResults = [
    ["null", "null"],
    ["number", "17"],
    ["string", "\"private-value\""],
    ["array", "[42]"],
    ["undefined", "undefined"],
  ];
  const transport = fakeCore(`
    let sentReverse = false;
    process.stdin.on("data", chunk => {
      for (const line of chunk.toString().split("\\n").filter(Boolean)) {
        const frame = JSON.parse(line);
        if (frame.method === "server/info") {
          process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:frame.id,result:{ok:true}}) + "\\n");
          if (!sentReverse) {
            sentReverse = true;
            ${invalidResults.map(([label], index) =>
              `process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:"m-${index + 1}",method:"host/test/${label}",params:{}}) + "\\n");`
            ).join("\n            ")}
          }
          continue;
        }
        if (frame.method === undefined) {
          process.stderr.write("reply:" + JSON.stringify(frame) + "\\n");
        }
      }
    });
  `);
  const client = new ModerClient(transport);
  const replies = new Map();
  let replyBuffer = "";
  transport.on("stderr", (chunk) => {
    replyBuffer += chunk;
    let newline = replyBuffer.indexOf("\n");
    while (newline !== -1) {
      const line = replyBuffer.slice(0, newline).trimEnd();
      replyBuffer = replyBuffer.slice(newline + 1);
      newline = replyBuffer.indexOf("\n");
      if (!line.startsWith("reply:")) continue;
      const frame = JSON.parse(line.slice(6));
      replies.set(frame.id, frame);
    }
  });
  for (const [label, value] of invalidResults) {
    client.onReverseRequest(`host/test/${label}`, () => value);
  }
  try {
    client.start();
    await client.request("server/info", {});
    await waitFor(
      () => replies.size === invalidResults.length,
      `invalid reverse results did not all receive errors: ${JSON.stringify([...replies.values()])}`,
    );
    for (const [index, [label]] of invalidResults.entries()) {
      const reply = replies.get(`m-${index + 1}`);
      assert.equal(reply.jsonrpc, "2.0", label);
      assert.equal(reply.id, `m-${index + 1}`, label);
      assert.equal(Object.hasOwn(reply, "result"), false, `${label}: invalid success result sent`);
      assert.equal(reply.error?.code, -32603, `${label}: error code`);
      assert.deepEqual(reply.error?.data, {}, `${label}: error data`);
      assert.equal(String(reply.error?.message).includes("private-value"), false, label);
    }
    const current = await client.request("server/info", {});
    assert.deepEqual(current, { ok: true });
    assert.equal(transport.isOpen, true);
    assert.equal(client.isInitialized, false);
  } finally {
    client.close();
  }
});

test("strict RPC IDs reject non-integers and empty strings", () => {
  assert.equal(parseRpcId(0), 0);
  assert.equal(parseRpcId(-2), -2);
  assert.equal(parseRpcId("request-1"), "request-1");
  assert.equal(parseRpcId(" "), " ");
  for (const invalid of [1.5, Number.NaN, Number.POSITIVE_INFINITY, "", null, true, {}, []]) {
    assert.equal(parseRpcId(invalid), null, `accepted invalid RPC ID: ${String(invalid)}`);
  }
});

test("invalid reverse request IDs receive invalid-request errors without invoking handlers", async () => {
  const transport = fakeCore(`
    let sentReverse = false;
    process.stdin.on("data", chunk => {
      for (const line of chunk.toString().split("\\n").filter(Boolean)) {
        const frame = JSON.parse(line);
        if (frame.method === "server/info") {
          process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:frame.id,result:{ok:true}}) + "\\n");
          if (!sentReverse) {
            sentReverse = true;
            process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:1.5,method:"host/test/decimal",params:{}}) + "\\n");
            process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:"",method:"host/test/empty",params:{}}) + "\\n");
            process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:null,method:"host/test/null",params:{}}) + "\\n");
          }
          continue;
        }
        if (frame.method === undefined) {
          process.stderr.write("reply:" + JSON.stringify(frame) + "\\n");
        }
      }
    });
  `);
  const client = new ModerClient(transport);
  const replies = [];
  let replyBuffer = "";
  transport.on("stderr", (chunk) => {
    replyBuffer += chunk;
    let newline = replyBuffer.indexOf("\n");
    while (newline !== -1) {
      const line = replyBuffer.slice(0, newline).trimEnd();
      replyBuffer = replyBuffer.slice(newline + 1);
      newline = replyBuffer.indexOf("\n");
      if (line.startsWith("reply:")) replies.push(JSON.parse(line.slice(6)));
    }
  });
  let calls = 0;
  for (const method of ["host/test/decimal", "host/test/empty", "host/test/null"]) {
    client.onReverseRequest(method, () => {
      calls += 1;
      return {};
    });
  }
  try {
    client.start();
    await client.request("server/info", {});
    await waitFor(() => replies.length === 3, `invalid reverse IDs missing errors: ${JSON.stringify(replies)}`);
    for (const reply of replies) {
      assert.equal(reply.jsonrpc, "2.0");
      assert.equal(reply.id, null);
      assert.equal(Object.hasOwn(reply, "result"), false);
      assert.equal(reply.error?.code, -32600);
      assert.deepEqual(reply.error?.data, { field: "id" });
    }
    assert.equal(calls, 0);
    assert.equal(transport.isOpen, true);
  } finally {
    client.close();
  }
});

test("stale reverse handlers cannot reply on a replaced child", async () => {
  for (const replacement of ["client-reconnect", "transport-restart"]) {
    for (const mode of ["resolve", "reject"]) {
      const label = `${replacement}/${mode}`;
    let release;
    const released = new Promise((resolve) => {
      release = resolve;
    });
    let markStarted;
    const started = new Promise((resolve) => {
      markStarted = resolve;
    });
    let reverseCalls = 0;
    const transport = fakeCore(`
      let sentReverse = false;
      process.stdin.on("data", chunk => {
        for (const line of chunk.toString().split("\\n").filter(Boolean)) {
          const frame = JSON.parse(line);
          if (frame.method === "server/info" && !sentReverse) {
            sentReverse = true;
            process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:frame.id,result:{pid:process.pid}}) + "\\n");
            process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:"reverse-" + process.pid,method:"host/tool/list",params:{sessionId:"s"}}) + "\\n");
            continue;
          }
          if (frame.method === undefined) {
            process.stderr.write("reply:" + String(frame.id) + "\\n");
            continue;
          }
          process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:frame.id,result:{pid:process.pid}}) + "\\n");
        }
      });
    `);
    let stderr = "";
    transport.on("stderr", (chunk) => {
      stderr += chunk;
    });
    const client = new ModerClient(transport);
    client.onReverseRequest("host/tool/list", async () => {
      reverseCalls += 1;
      if (reverseCalls === 1) {
        markStarted();
        await released;
        if (mode === "reject") {
          throw new Error("stale reverse failure");
        }
        return { source: "old" };
      }
      return { source: "new" };
    });
    try {
      client.start();
      const oldPid = transport.child?.pid;
      assert.equal(typeof oldPid, "number", `${label}: old child missing`);
      await client.request("server/info", {});
      await started;
      const initializeParams = {
        protocolVersion: "mbp/1",
        clientInfo: { name: "reverse-reconnect-test", version: "0.1.10" },
      };
      let second;
      if (replacement === "client-reconnect") {
        second = await client.reconnect(initializeParams);
      } else {
        transport.close();
        transport.start();
        second = await client.initialize(initializeParams);
      }
      const newPid = transport.child?.pid;
      assert.equal(typeof newPid, "number", `${label}: new child missing`);
      assert.notEqual(newPid, oldPid);
      assert.equal(second.pid, newPid);
      release();
      await new Promise((resolve) => setTimeout(resolve, 120));
      assert.doesNotMatch(stderr, new RegExp(`reply:reverse-${oldPid}(?:\\r?\\n|$)`));
      assert.equal(reverseCalls, 1, `${label}: old handler should run once`);
      assert.equal(client.isInitialized, true);
      assert.equal(transport.isOpen, true);
      const current = await client.request("server/info", {});
      assert.equal(current.pid, newPid);
      await waitFor(
        () => reverseCalls === 2 && stderr.includes(`reply:reverse-${newPid}`),
        `${label}: current connection reverse reply missing: ${JSON.stringify(stderr)}`,
      );
    } finally {
      release();
      client.close();
    }
    }
  }
});

test("reverse handlers completing after close do not send or reject", async () => {
  let release;
  const released = new Promise((resolve) => {
    release = resolve;
  });
  let markStarted;
  const started = new Promise((resolve) => {
    markStarted = resolve;
  });
  const transport = fakeCore(`
    let sentReverse = false;
    process.stdin.on("data", chunk => {
      for (const line of chunk.toString().split("\\n").filter(Boolean)) {
        const frame = JSON.parse(line);
        if (frame.method === "server/info" && !sentReverse) {
          sentReverse = true;
          process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:frame.id,result:{ok:true}}) + "\\n");
          process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:"closed-reverse",method:"host/tool/list",params:{}}) + "\\n");
        }
      }
    });
  `);
  const client = new ModerClient(transport);
  client.onReverseRequest("host/tool/list", async () => {
    markStarted();
    await released;
    return { late: true };
  });
  const unhandled = [];
  const captureUnhandled = (error) => {
    unhandled.push(error);
  };
  process.on("unhandledRejection", captureUnhandled);
  const originalSend = transport.send.bind(transport);
  let closed = false;
  const attempts = [];
  transport.send = (frame) => {
    attempts.push({ closed, id: frame.id });
    return originalSend(frame);
  };
  try {
    client.start();
    await client.request("server/info", {});
    await started;
    client.close();
    closed = true;
    release();
    await new Promise((resolve) => setTimeout(resolve, 120));
    assert.deepEqual(
      attempts.filter((attempt) => attempt.closed),
      [],
      "completed reverse handler attempted to send after close",
    );
    assert.deepEqual(unhandled, []);
  } finally {
    release();
    client.close();
    process.off("unhandledRejection", captureUnhandled);
  }
});

test("oversized reverse responses fail the transport without unhandled rejections", async () => {
  for (const mode of ["resolve", "reject"]) {
    let markStarted;
    const started = new Promise((resolve) => {
      markStarted = resolve;
    });
    const transport = fakeCore(`
      process.stdin.on("data", chunk => {
        for (const line of chunk.toString().split("\\n").filter(Boolean)) {
          const frame = JSON.parse(line);
          if (frame.method === "turn/start") {
            continue;
          }
          process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:frame.id,result:{ok:true}}) + "\\n");
          if (frame.method === "server/info") {
            process.stdout.write(JSON.stringify({jsonrpc:"2.0",id:"m-oversized",method:"host/tool/list",params:{}}) + "\\n");
          }
        }
      });
    `, { maxFrameBytes: 512 });
    const client = new ModerClient(transport);
    client.onReverseRequest("host/tool/list", async () => {
      markStarted();
      if (mode === "reject") {
        throw new Error("reverse failure ".repeat(80));
      }
      return { payload: "x".repeat(800) };
    });
    const errors = [];
    transport.on("error", (error) => errors.push(error));
    const unhandled = [];
    const captureUnhandled = (error) => {
      unhandled.push(error);
    };
    process.on("unhandledRejection", captureUnhandled);
    let pendingOutcome;
    try {
      client.start();
      await client.initialize({ protocolVersion: "mbp/1" });
      assert.equal(client.isInitialized, true, `${mode}: initialize did not settle`);
      const pending = client.request("turn/start", { sessionId: "s", input: "hello" });
      const pendingResult = pending.then(
        (value) => ({ status: "fulfilled", value }),
        (error) => ({ status: "rejected", error }),
      );
      await client.request("server/info", {});
      await started;
      await waitFor(
        () => !transport.isOpen && errors.length === 1,
        `${mode}: oversized reverse response did not close the transport: ${JSON.stringify(errors)}`,
      );
      pendingOutcome = await pendingResult;
      await new Promise((resolve) => setTimeout(resolve, 80));
      assert.equal(pendingOutcome.status, "rejected", `${mode}: pending side effect was not rejected`);
      assert.ok(
        pendingOutcome.error instanceof OutcomeUnknownError,
        `${mode}: expected OutcomeUnknownError, got ${String(pendingOutcome.error)}`,
      );
      assert.equal(pendingOutcome.error.method, "turn/start");
      assert.equal(errors.length, 1, `${mode}: expected one transport error`);
      assert.ok(
        errors[0] instanceof FrameTooLargeError,
        `${mode}: expected FrameTooLargeError, got ${String(errors[0])}`,
      );
      assert.equal(client.isInitialized, false, `${mode}: client stayed initialized`);
      assert.equal(transport.isOpen, false, `${mode}: transport stayed open`);
      assert.deepEqual(unhandled, [], `${mode}: oversized reverse response leaked a rejection`);
    } finally {
      client.close();
      process.off("unhandledRejection", captureUnhandled);
    }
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
    assert.throws(() => client.cancelRequest(1.5, "user"), /invalid RPC request ID/);
    assert.throws(() => client.cancelRequest("", "user"), /invalid RPC request ID/);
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

test("real moder core accepts a typed initialize handshake", { skip: REAL_CORE_SKIP_REASON }, async () => {
  assert.equal(
    existsSync(REAL_CORE),
    true,
    `native Core binary is required for the real handshake: ${REAL_CORE}`,
  );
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
