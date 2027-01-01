import assert from "node:assert/strict";
import test from "node:test";

import {
  TRACE_LIMITS,
  createRuntimeTrace,
  findSensitiveMarkers,
  summarizeTrials,
} from "../eval/runtime-trace.mjs";

const SECRET = "SYNTHETIC-TRACE-MARKER-7f3a";

function event(method, params) {
  return { jsonrpc: "2.0", method, params };
}

test("projects only whitelisted fields and anonymous identifiers", () => {
  let clock = 1000;
  const sessionId = `sess-${SECRET}`;
  const turnId = `turn-${SECRET}`;
  const callId = `call-${SECRET}`;
  const trace = createRuntimeTrace({
    scenario: "text-success",
    trial: 1,
    now: () => clock,
  });
  trace.noteHostRequest({ sessionId, method: "turn/start" });
  clock = 1010;
  trace.observeEvent(event("turn/started", {
    sessionId,
    seq: 1,
    ts: 1,
    turnId,
    inputText: SECRET,
  }));
  clock = 1020;
  trace.observeEvent(event("message/delta", {
    sessionId,
    seq: 2,
    ts: 2,
    turnId,
    channel: "text",
    delta: SECRET,
  }));
  trace.observeEvent(event("tool/started", {
    sessionId,
    seq: 3,
    ts: 3,
    turnId,
    callId,
    tool: "write_file",
    input: { path: `C:/secret/${SECRET}` },
  }));
  trace.observeEvent(event("tool/completed", {
    sessionId,
    seq: 4,
    ts: 4,
    turnId,
    callId,
    tool: "write_file",
    ok: false,
    output: SECRET,
    durationMs: 12,
    error: { code: "tool_failed", message: SECRET },
  }));
  trace.observeEvent(event("turn/completed", {
    sessionId,
    seq: 5,
    ts: 5,
    turnId,
    stopReason: "error",
    error: { code: "provider_error", message: SECRET },
  }));
  trace.observeEvent(event("unknown/event", { sessionId, payload: SECRET }));

  const result = trace.finish({
    businessSuccess: false,
    expectationMatched: true,
    requiredSignals: [
      "turnStarted",
      "turnCompleted",
      "text",
      "firstText",
      "tool",
      "toolCompleted",
    ],
  });
  const serialized = `${trace.serializeTrace()}${JSON.stringify(result)}`;
  assert.deepEqual(findSensitiveMarkers(serialized, [SECRET]), []);

  const started = trace.records.find((record) => record.type === "turn" && record.action === "started");
  assert.equal(started.turn, "turn-1");
  assert.equal(started.session, "session-1");
  assert.equal(started.inputText, undefined);
  assert.equal(started.hostInitiated, true);
  const failedTool = trace.records.find((record) => record.type === "tool" && record.action === "completed");
  assert.equal(failedTool.tool, "tool-1");
  assert.equal(failedTool.class, "write");
  assert.equal(failedTool.errorClass, "tool_failed");
  assert.equal(failedTool.output, undefined);
  assert.equal(result.stopReason, "error");
  assert.equal(result.errorClass, "provider_error");
  assert.equal(result.metrics.toolCalls, 1);
  assert.equal(result.metrics.toolsCompleted, 1);
  assert.deepEqual(result.metrics.firstTextMs, [20]);
  assert.equal(result.trace.ignoredEvents, 1);
  assert.deepEqual(result.missing, []);
  assert.equal(result.ok, true);
  assert.equal(serialized.includes(sessionId), false);
  assert.equal(serialized.includes(turnId), false);
  assert.equal(serialized.includes(callId), false);
});

test("separates retries from later model rounds and counts failed retries", () => {
  const trace = createRuntimeTrace({
    scenario: "retry-baseline",
    trial: 1,
    now: () => 0,
  });
  const sessionId = `sess-retry-${SECRET}`;
  const turnId = `turn-retry-${SECRET}`;
  trace.noteHostRequest({ sessionId, method: "turn/start" });
  trace.observeEvent(event("turn/started", { sessionId, seq: 1, ts: 1, turnId }));
  const binding = { sessionId, turnId };
  trace.recordProviderAttempt({ ...binding, roundId: `round-a-${SECRET}`, outcome: "retryable_failure" });
  trace.recordProviderAttempt({ ...binding, roundId: `round-a-${SECRET}`, outcome: "success" });
  trace.recordProviderAttempt({ ...binding, roundId: "round-b", outcome: "success" });
  trace.recordProviderAttempt({ ...binding, roundId: "round-c", outcome: "retryable_failure" });
  trace.recordProviderAttempt({ ...binding, roundId: "round-c", outcome: "fatal_failure" });
  trace.recordProviderAttempt({ ...binding, roundId: "round-c", outcome: "success" });
  trace.observeEvent(event("turn/completed", { sessionId, seq: 2, ts: 2, turnId, stopReason: "end_turn" }));

  const result = trace.finish({ businessSuccess: true, expectationMatched: true });
  assert.equal(result.metrics.requests, 6);
  assert.equal(result.metrics.modelRequests, 6);
  assert.equal(result.metrics.providerRounds, 3);
  assert.equal(result.metrics.retries, 3);
  assert.equal(result.metrics.invalidRetries, 1);
  assert.deepEqual(result.metrics.providerOutcomes, {
    retryable_failure: 2,
    success: 3,
    fatal_failure: 1,
  });
  assert.equal(result.ok, true);
  const attempts = trace.records.filter((record) => record.type === "provider");
  assert.deepEqual(attempts.map((record) => record.attempt), [1, 2, 1, 1, 2, 3]);
  assert.equal(attempts[0].round, "round-1");
  assert.equal(attempts[0].turn, "turn-1");
  assert.equal(attempts[0].operation, "model");
  assert.equal(trace.serializeTrace().includes(SECRET), false);
});

test("deduplicates usage and summaries by session and sequence", () => {
  const firstSession = "sess-usage-a";
  const secondSession = "sess-usage-b";
  const trace = createRuntimeTrace({ scenario: "usage", trial: 1, now: () => 0 });
  trace.noteHostRequest({ sessionId: firstSession });
  trace.noteHostRequest({ sessionId: secondSession });
  trace.observeEvent(event("turn/started", { sessionId: firstSession, seq: 1, ts: 1, turnId: "turn-a" }));
  trace.observeEvent(event("turn/started", { sessionId: secondSession, seq: 1, ts: 1, turnId: "turn-b" }));
  const firstUsage = {
    sessionId: firstSession,
    seq: 2,
    ts: 2,
    turnId: "turn-a",
    usage: { inputTokens: 999, outputTokens: 999, cacheReadTokens: 999, cacheWriteTokens: 999 },
    turnUsage: { inputTokens: 10, outputTokens: 5, cacheReadTokens: 3, cacheWriteTokens: 2 },
    usageComplete: true,
    providerTelemetry: [
      { firstTokenMs: 12, retries: 1, requestId: SECRET },
      { firstTokenMs: 8, retries: 0, requestId: SECRET },
    ],
  };
  trace.observeEvent(event("usage/updated", firstUsage));
  trace.observeEvent(event("usage/updated", firstUsage));
  trace.observeEvent(event("usage/updated", {
    sessionId: firstSession,
    seq: 3,
    ts: 3,
    turnId: "turn-a",
    turnUsage: { inputTokens: 1, outputTokens: 2, cacheReadTokens: 3, cacheWriteTokens: 4 },
    usageComplete: false,
    providerTelemetry: [{ retries: 2, requestId: SECRET }],
  }));
  trace.observeEvent(event("usage/updated", {
    sessionId: secondSession,
    seq: 2,
    ts: 2,
    turnId: "turn-b",
    turnUsage: { inputTokens: 20, outputTokens: 7, cacheReadTokens: 11, cacheWriteTokens: 5 },
    usageComplete: true,
    providerTelemetry: [{ retries: 0, firstTokenMs: 3 }],
  }));
  trace.observeEvent(event("summary", {
    sessionId: firstSession,
    seq: 7,
    ts: 7,
    summary: SECRET,
    droppedBeforeSeq: 3,
  }));
  trace.observeEvent(event("summary", {
    sessionId: firstSession,
    seq: 7,
    ts: 7,
    summary: SECRET,
    droppedBeforeSeq: 3,
  }));
  trace.observeEvent(event("summary", {
    sessionId: secondSession,
    seq: 7,
    ts: 7,
    summary: SECRET,
    droppedBeforeSeq: 2,
  }));
  assert.equal(trace.confirmCompaction({ sessionId: firstSession, summarySeq: 7 }), true);
  assert.equal(trace.confirmCompaction({ sessionId: secondSession, summarySeq: 7 }), true);
  assert.equal(trace.confirmCompaction({ sessionId: firstSession, summarySeq: 7 }), false);
  trace.observeEvent(event("turn/completed", { sessionId: firstSession, seq: 8, ts: 8, turnId: "turn-a", stopReason: "end_turn" }));
  trace.observeEvent(event("turn/completed", { sessionId: secondSession, seq: 8, ts: 8, turnId: "turn-b", stopReason: "end_turn" }));

  const result = trace.finish({
    businessSuccess: true,
    expectationMatched: true,
    requiredSignals: ["usage", "usageComplete", "compaction", "compactionConfirmed"],
  });
  assert.deepEqual(result.metrics.tokens, {
    inputTokens: 31,
    outputTokens: 14,
    cacheReadTokens: 17,
    cacheWriteTokens: 11,
  });
  assert.equal(result.metrics.usageComplete, false);
  assert.deepEqual(result.metrics.providerTelemetry, {
    entries: 4,
    retries: 3,
    firstTokenSamples: 3,
  });
  assert.equal(result.metrics.compactions, 2);
  assert.equal(result.metrics.confirmedCompactions, 2);
  assert.ok(result.issues.includes("duplicate_compaction_confirmation"));
  assert.ok(result.missing.includes("usage_incomplete"));
  assert.equal(result.ok, false);
  assert.deepEqual(findSensitiveMarkers(`${trace.serializeTrace()}${JSON.stringify(result)}`, [SECRET]), []);
});

test("does not turn an unreported zero usage sample into measured zero tokens", () => {
  const sessionId = "sess-cancelled";
  const turnId = "turn-cancelled";
  const trace = createRuntimeTrace({ scenario: "cancelled", trial: 1, now: () => 0 });
  trace.noteHostRequest({ sessionId, method: "turn/start" });
  trace.observeEvent(event("turn/started", { sessionId, seq: 1, ts: 1, turnId }));
  trace.recordProviderAttempt({ sessionId, turnId, roundId: "round-cancelled", outcome: "aborted" });
  trace.observeEvent(event("usage/updated", {
    sessionId,
    seq: 2,
    ts: 2,
    turnId,
    turnUsage: { inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0 },
    usageComplete: false,
  }));
  trace.observeEvent(event("session/updated", { session: { sessionId } }));
  trace.observeEvent(event("turn/completed", { sessionId, seq: 3, ts: 3, turnId, stopReason: "cancelled" }));
  const result = trace.finish({
    businessSuccess: false,
    expectationMatched: true,
    requiredSignals: ["turnStarted", "turnCompleted", "providerAttempts", "cancelledTurn"],
  });
  assert.equal(result.ok, true);
  assert.equal(result.metrics.tokens, null);
  assert.equal(result.metrics.usageComplete, null);
  assert.deepEqual(result.missing, ["usage_not_reported"]);
  assert.equal(result.trace.ignoredEvents, 1);
});

test("keeps known usage and marks a mixed unreported sample incomplete", () => {
  const snapshots = [];
  for (const order of ["reported-first", "unreported-first"]) {
    const sessionId = "sess-mixed-usage";
    const turnId = "turn-mixed-usage";
    const trace = createRuntimeTrace({ scenario: "usage", trial: 1, now: () => 0 });
    trace.observeEvent(event("turn/started", { sessionId, seq: 1, ts: 1, turnId }));
    trace.recordProviderAttempt({
      sessionId,
      turnId,
      roundId: "round-mixed-usage",
      outcome: "success",
    });
    const reported = {
      sessionId,
      seq: 2,
      ts: 2,
      turnId,
      turnUsage: { inputTokens: 30, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0 },
      usageComplete: true,
      providerTelemetry: [
        { firstTokenMs: 12, retries: 1, requestId: SECRET },
        { firstTokenMs: 8, retries: 0, requestId: SECRET },
      ],
    };
    const unreported = {
      sessionId,
      seq: 3,
      ts: 3,
      turnId,
      turnUsage: { inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0 },
      usageComplete: false,
      providerTelemetry: [{ retries: 2, requestId: SECRET }],
    };
    for (const sample of order === "reported-first" ? [reported, unreported] : [unreported, reported]) {
      trace.observeEvent(event("usage/updated", sample));
    }
    trace.observeEvent(event("turn/completed", {
      sessionId,
      seq: 4,
      ts: 4,
      turnId,
      stopReason: "end_turn",
    }));

    const result = trace.finish({
      businessSuccess: true,
      expectationMatched: true,
      requiredSignals: ["turnStarted", "turnCompleted", "providerAttempts", "usage", "usageComplete"],
    });
    assert.deepEqual(result.metrics.tokens, {
      inputTokens: 30,
      outputTokens: 0,
      cacheReadTokens: 0,
      cacheWriteTokens: 0,
    }, order);
    assert.equal(result.metrics.usageComplete, false, order);
    assert.deepEqual(result.metrics.providerTelemetry, {
      entries: 3,
      retries: 3,
      firstTokenSamples: 2,
    }, order);
    assert.ok(result.missing.includes("usage_incomplete"), order);
    assert.equal(result.ok, false, order);
    assert.deepEqual(findSensitiveMarkers(`${trace.serializeTrace()}${JSON.stringify(result)}`, [SECRET]), []);
    snapshots.push({
      ok: result.ok,
      issues: result.issues,
      missing: result.missing,
      tokens: result.metrics.tokens,
      usageComplete: result.metrics.usageComplete,
      providerTelemetry: result.metrics.providerTelemetry,
      usageRecords: trace.records.filter((record) => record.type === "usage"),
    });
  }
  assert.deepEqual(snapshots[1], snapshots[0]);
});

test("validates usage metadata and turn bindings before treating samples as unreported", () => {
  const sessionId = "sess-usage-invalid";
  const turnId = "turn-usage-invalid";
  function finishWith(overrides) {
    const trace = createRuntimeTrace({ scenario: "usage-invalid", trial: 1, now: () => 0 });
    trace.observeEvent(event("turn/started", { sessionId, seq: 1, ts: 1, turnId }));
    trace.observeEvent(event("usage/updated", {
      sessionId,
      seq: 2,
      ts: 2,
      turnId,
      turnUsage: { inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0 },
      usageComplete: false,
      ...overrides,
    }));
    trace.observeEvent(event("turn/completed", { sessionId, seq: 3, ts: 3, turnId, stopReason: "cancelled" }));
    const result = trace.finish({
      businessSuccess: false,
      expectationMatched: true,
      requiredSignals: ["turnStarted", "turnCompleted", "cancelledTurn"],
    });
    return { trace, result };
  }

  for (const overrides of [{ providerTelemetry: {} }, { turnId: 42 }]) {
    const { trace, result } = finishWith(overrides);
    assert.ok(result.issues.includes("invalid_event"));
    assert.equal(result.ok, false);
    assert.equal(result.metrics.tokens, null);
    assert.deepEqual(result.metrics.providerTelemetry, { entries: 0, retries: 0, firstTokenSamples: 0 });
    assert.equal(trace.records.some((record) => record.type === "usage"), false);
  }

  const valid = finishWith({ providerTelemetry: [{ retries: 2, firstTokenMs: 5, requestId: SECRET }] });
  assert.deepEqual(valid.result.issues, []);
  assert.equal(valid.result.ok, true);
  assert.equal(valid.result.metrics.tokens, null);
  assert.equal(valid.result.metrics.usageComplete, null);
  assert.deepEqual(valid.result.metrics.providerTelemetry, { entries: 1, retries: 2, firstTokenSamples: 1 });
  assert.ok(valid.result.missing.includes("usage_not_reported"));
  assert.equal(valid.trace.records.some((record) => record.type === "usage"), false);
  assert.deepEqual(findSensitiveMarkers(`${valid.trace.serializeTrace()}${JSON.stringify(valid.result)}`, [SECRET]), []);
});

test("validates repeated usage samples before ignoring duplicate sequences", () => {
  const sessionId = "sess-usage-duplicate";
  const turnId = "turn-usage-duplicate";
  const reported = {
    sessionId,
    seq: 2,
    ts: 2,
    turnId,
    turnUsage: { inputTokens: 30, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0 },
    usageComplete: true,
    providerTelemetry: [{ retries: 1, firstTokenMs: 5, requestId: SECRET }],
  };
  for (const { overrides, expectedIssues } of [
    { overrides: { providerTelemetry: {} }, expectedIssues: ["invalid_event"] },
    { overrides: { turnId: 42 }, expectedIssues: ["invalid_event"] },
    {
      overrides: { turnId: "turn-usage-duplicate-missing" },
      expectedIssues: ["invalid_event", "turn_unbound"],
    },
  ]) {
    const trace = createRuntimeTrace({ scenario: "usage-duplicate", trial: 1, now: () => 0 });
    trace.observeEvent(event("turn/started", { sessionId, seq: 1, ts: 1, turnId }));
    trace.observeEvent(event("usage/updated", reported));
    trace.observeEvent(event("usage/updated", { ...reported, ...overrides }));
    trace.observeEvent(event("usage/updated", reported));
    trace.observeEvent(event("turn/completed", { sessionId, seq: 3, ts: 3, turnId, stopReason: "end_turn" }));
    const result = trace.finish({
      businessSuccess: true,
      expectationMatched: true,
      requiredSignals: ["turnStarted", "turnCompleted", "usage", "usageComplete"],
    });
    assert.deepEqual(result.issues, expectedIssues, JSON.stringify(overrides));
    assert.equal(result.ok, false, JSON.stringify(overrides));
    assert.deepEqual(result.metrics.tokens, {
      inputTokens: 30,
      outputTokens: 0,
      cacheReadTokens: 0,
      cacheWriteTokens: 0,
    }, JSON.stringify(overrides));
    assert.equal(result.metrics.usageComplete, true, JSON.stringify(overrides));
    assert.deepEqual(result.metrics.providerTelemetry, {
      entries: 1,
      retries: 1,
      firstTokenSamples: 1,
    }, JSON.stringify(overrides));
    assert.equal(trace.records.filter((record) => record.type === "usage").length, 1);
    assert.deepEqual(findSensitiveMarkers(`${trace.serializeTrace()}${JSON.stringify(result)}`, [SECRET]), []);
  }
});

test("does not commit or consume a usage sequence for an unbound turn", () => {
  const sessionId = "sess-usage-unbound";
  const turnId = "turn-usage-unbound";
  const zero = { inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0 };
  const trace = createRuntimeTrace({ scenario: "usage-unbound", trial: 1, now: () => 0 });
  trace.observeEvent(event("turn/started", { sessionId, seq: 1, ts: 1, turnId }));
  trace.observeEvent(event("usage/updated", {
    sessionId,
    seq: 2,
    ts: 2,
    turnId,
    turnUsage: { ...zero, inputTokens: 30 },
    usageComplete: true,
  }));
  trace.observeEvent(event("usage/updated", {
    sessionId,
    seq: 3,
    ts: 3,
    turnId: "turn-usage-missing",
    turnUsage: zero,
    usageComplete: false,
    providerTelemetry: [{ retries: 9, firstTokenMs: 3, requestId: SECRET }],
  }));
  trace.observeEvent(event("usage/updated", {
    sessionId,
    seq: 3,
    ts: 3,
    turnId,
    turnUsage: { ...zero, inputTokens: 41 },
    usageComplete: true,
  }));
  trace.observeEvent(event("turn/completed", { sessionId, seq: 4, ts: 4, turnId, stopReason: "end_turn" }));
  const result = trace.finish({
    businessSuccess: true,
    expectationMatched: true,
    requiredSignals: ["turnStarted", "turnCompleted", "usage", "usageComplete"],
  });
  assert.deepEqual(result.issues, ["turn_unbound"]);
  assert.equal(result.ok, false);
  assert.deepEqual(result.metrics.tokens, {
    inputTokens: 71,
    outputTokens: 0,
    cacheReadTokens: 0,
    cacheWriteTokens: 0,
  });
  assert.equal(result.metrics.usageComplete, true);
  assert.deepEqual(result.metrics.providerTelemetry, {
    entries: 0,
    retries: 0,
    firstTokenSamples: 0,
  });
  assert.equal(result.missing.includes("usage_incomplete"), false);
  assert.equal(result.missing.includes("usage_not_reported"), false);
  assert.equal(trace.records.filter((record) => record.type === "usage").length, 2);
  assert.deepEqual(findSensitiveMarkers(`${trace.serializeTrace()}${JSON.stringify(result)}`, [SECRET]), []);
});

test("validates turn bindings before ignoring empty or reasoning deltas", () => {
  const cases = [
    { channel: "text", delta: "", turnId: 42, issue: "invalid_event" },
    { channel: "text", delta: "", turnId: "turn-delta-missing", issue: "turn_unbound" },
    { channel: "reasoning", delta: "ignored", turnId: 42, issue: "invalid_event" },
    { channel: "reasoning", delta: "ignored", turnId: "turn-delta-missing", issue: "turn_unbound" },
  ];
  for (const candidate of cases) {
    const sessionId = "sess-delta-binding";
    const turnId = "turn-delta-binding";
    const label = `${candidate.channel}:${String(candidate.turnId)}`;
    const trace = createRuntimeTrace({ scenario: "delta-binding", trial: 1, now: () => 0 });
    trace.noteHostRequest({ sessionId, method: "turn/start" });
    trace.observeEvent(event("turn/started", { sessionId, seq: 1, ts: 1, turnId }));
    trace.observeEvent(event("message/delta", {
      sessionId,
      seq: 2,
      ts: 2,
      turnId,
      channel: "text",
      delta: "visible",
    }));
    trace.observeEvent(event("message/delta", {
      sessionId,
      seq: 3,
      ts: 3,
      turnId: candidate.turnId,
      channel: candidate.channel,
      delta: candidate.delta,
    }));
    trace.observeEvent(event("turn/completed", { sessionId, seq: 4, ts: 4, turnId, stopReason: "end_turn" }));
    const result = trace.finish({
      businessSuccess: true,
      expectationMatched: true,
      requiredSignals: ["turnStarted", "turnCompleted", "text", "firstText"],
    });
    assert.deepEqual(result.issues, [candidate.issue], label);
    assert.equal(result.ok, false, label);
    assert.deepEqual(result.metrics.firstTextMs, [0], label);
    assert.equal(
      trace.records.filter((record) => record.type === "message" && record.action === "first_text").length,
      1,
      label,
    );
  }
});

test("rejects invalid text deltas while keeping empty text as a no-op", () => {
  function finishWithDeltas(deltas) {
    const sessionId = "sess-delta";
    const turnId = "turn-delta";
    const trace = createRuntimeTrace({ scenario: "delta", trial: 1, now: () => 0 });
    trace.noteHostRequest({ sessionId, method: "turn/start" });
    trace.observeEvent(event("turn/started", { sessionId, seq: 1, ts: 1, turnId }));
    for (const [index, delta] of deltas.entries()) {
      trace.observeEvent(event("message/delta", {
        sessionId,
        seq: index + 2,
        ts: index + 2,
        turnId,
        channel: "text",
        delta,
      }));
    }
    trace.observeEvent(event("turn/completed", {
      sessionId,
      seq: deltas.length + 2,
      ts: deltas.length + 2,
      turnId,
      stopReason: "end_turn",
    }));
    const result = trace.finish({
      businessSuccess: true,
      expectationMatched: true,
      requiredSignals: ["turnStarted", "turnCompleted", "text", "firstText"],
    });
    return { trace, result };
  }

  const emptyOnly = finishWithDeltas([""]);
  assert.equal(emptyOnly.result.ok, false);
  assert.deepEqual(emptyOnly.result.issues, []);
  assert.ok(emptyOnly.result.missing.includes("no_text_delta"));
  assert.ok(emptyOnly.result.missing.includes("no_first_text_sample"));
  assert.deepEqual(emptyOnly.result.metrics.firstTextMs, []);
  assert.equal(
    emptyOnly.trace.records.some((record) => record.type === "message" && record.action === "first_text"),
    false,
  );

  const emptyAfterText = finishWithDeltas(["ok", ""]);
  assert.equal(emptyAfterText.result.ok, true);
  assert.deepEqual(emptyAfterText.result.issues, []);
  assert.deepEqual(emptyAfterText.result.missing, []);
  assert.equal(
    emptyAfterText.trace.records.filter((record) => record.type === "message" && record.action === "first_text").length,
    1,
  );

  const invalidDelta = finishWithDeltas(["ok", 42]);
  assert.ok(invalidDelta.result.issues.includes("invalid_event"));
  assert.equal(invalidDelta.result.ok, false);
});

test("links first text, interruption, tools and approval waits to anonymous records", () => {
  let clock = 1000;
  const sessionId = `sess-timing-${SECRET}`;
  const turnId = `turn-timing-${SECRET}`;
  const callId = `call-timing-${SECRET}`;
  const trace = createRuntimeTrace({ scenario: "timing", trial: 1, now: () => clock });
  trace.noteHostRequest({ sessionId, method: "turn/start" });
  clock = 1050;
  trace.observeEvent(event("turn/started", { sessionId, seq: 1, ts: 1, turnId }));
  clock = 1100;
  trace.observeEvent(event("tool/started", {
    sessionId,
    seq: 2,
    ts: 2,
    turnId,
    callId,
    tool: "read_file",
    input: { path: `C:/secret/${SECRET}` },
  }));
  clock = 1150;
  trace.observeEvent(event("interaction/requested", {
    sessionId,
    seq: 3,
    ts: 3,
    turnId,
    callId,
    tool: "read_file",
    input: { path: `C:/secret/${SECRET}` },
    reason: SECRET,
  }));
  clock = 1250;
  trace.observeEvent(event("interaction/resolved", {
    sessionId,
    seq: 4,
    ts: 4,
    turnId,
    callId,
    tool: "read_file",
    decision: "allow",
  }));
  clock = 1300;
  trace.observeEvent(event("tool/completed", {
    sessionId,
    seq: 5,
    ts: 5,
    turnId,
    callId,
    tool: "read_file",
    ok: true,
    output: SECRET,
  }));
  clock = 1320;
  trace.observeEvent(event("message/delta", {
    sessionId,
    seq: 6,
    ts: 6,
    turnId,
    channel: "reasoning",
    delta: SECRET,
  }));
  clock = 1340;
  trace.observeEvent(event("message/delta", {
    sessionId,
    seq: 7,
    ts: 7,
    turnId,
    channel: "text",
    delta: SECRET,
  }));
  clock = 1400;
  trace.noteHostRequest({ sessionId, method: "turn/interrupt", turnId });
  clock = 1420;
  trace.observeEvent(event("turn/completed", { sessionId, seq: 8, ts: 8, turnId, stopReason: "cancelled" }));

  const result = trace.finish({
    businessSuccess: false,
    expectationMatched: true,
    requiredSignals: [
      "turnStarted",
      "turnCompleted",
      "text",
      "firstText",
      "cancel",
      "cancelledTurn",
      "approval",
      "approvalResolved",
      "approvalAllow",
      "tool",
      "toolCompleted",
    ],
  });
  assert.deepEqual(result.metrics.firstTextMs, [340]);
  assert.deepEqual(result.metrics.cancelMs, [20]);
  assert.deepEqual(result.metrics.approvalWaitMs, [100]);
  assert.deepEqual(result.metrics.toolDurationMs, [200]);
  assert.equal(result.metrics.toolCalls, 1);
  assert.equal(result.metrics.approvals, 1);
  assert.equal(result.metrics.turnsCancelled, 1);
  assert.equal(result.stopReason, "cancelled");
  assert.deepEqual(result.missing, []);
  assert.equal(result.ok, true);
  const resolved = trace.records.find((record) => record.type === "approval" && record.action === "resolved");
  assert.equal(resolved.decision, "allow");
  assert.equal(resolved.tool, "tool-1");
  assert.deepEqual(findSensitiveMarkers(`${trace.serializeTrace()}${JSON.stringify(result)}`, [SECRET]), []);
});

test("reports missing required measurements as null or absent with reasons", () => {
  const trace = createRuntimeTrace({ scenario: "missing", trial: 1, now: () => 0 });
  trace.observeEvent(event("turn/started", {
    sessionId: "sess-missing",
    seq: 1,
    ts: 1,
    turnId: "turn-missing",
  }));

  const result = trace.finish({
    businessSuccess: false,
    expectationMatched: false,
    requiredSignals: [
      "turnCompleted",
      "text",
      "firstText",
      "usage",
      "usageComplete",
      "cacheReadTokens",
      "cacheWriteTokens",
      "approval",
      "approvalResolved",
      "approvalAllow",
      "approvalDeny",
      "tool",
      "toolCompleted",
      "compaction",
      "compactionConfirmed",
      "cancel",
      "cancelledTurn",
      "goal",
      "goalPaused",
      "goalCompleted",
      "subagent",
      "subagentLinked",
      "subagentChildTurn",
      "providerAttempts",
      "peakRss",
    ],
  });
  assert.equal(result.ok, false);
  assert.ok(result.issues.includes("turn_without_terminal"));
  assert.deepEqual(result.metrics.firstTextMs, []);
  assert.deepEqual(result.metrics.cancelMs, []);
  assert.equal(result.metrics.tokens, null);
  assert.equal(result.metrics.usageComplete, null);
  assert.equal(result.metrics.peakRssKiB, null);
  assert.equal(result.metrics.peakRssSource, "unavailable");
  for (const reason of [
    "no_turn_completion",
    "no_text_delta",
    "no_first_text_sample",
    "no_usage",
    "no_cache_read_tokens",
    "no_cache_write_tokens",
    "no_approval_observed",
    "no_resolved_approval",
    "no_allow_approval",
    "no_deny_approval",
    "no_tool_observed",
    "no_completed_tool",
    "no_compaction_observed",
    "no_confirmed_compaction",
    "no_cancel_observed",
    "no_cancelled_turn",
    "no_goal_observed",
    "no_goal_paused",
    "no_goal_completed",
    "no_subagent_observed",
    "subagent_unlinked",
    "no_subagent_child_turn",
    "no_provider_attempts",
    "peak_rss_unavailable",
  ]) {
    assert.ok(result.missing.includes(reason), `missing ${reason}`);
  }
  assert.equal(result.metrics.requests, 0);
});

test("links goal, tool, subagent and child turn through anonymous aliases", () => {
  let clock = 100;
  const parentSession = `parent-${SECRET}`;
  const childSession = `child-${SECRET}`;
  const parentTurn = `turn-parent-${SECRET}`;
  const childTurn = `turn-child-${SECRET}`;
  const trace = createRuntimeTrace({ scenario: "goal-subagent", trial: 1, now: () => clock });
  trace.observeEvent(event("goal/updated", {
    sessionId: parentSession,
    seq: 1,
    ts: 1,
    goal: { status: "active", objective: SECRET },
  }));
  trace.noteHostRequest({ sessionId: parentSession, method: "turn/start" });
  clock = 110;
  trace.observeEvent(event("turn/started", { sessionId: parentSession, seq: 2, ts: 2, turnId: parentTurn }));
  trace.recordProviderAttempt({
    sessionId: parentSession,
    turnId: parentTurn,
    roundId: "parent-round-1",
    outcome: "success",
  });
  trace.observeEvent(event("tool/started", {
    sessionId: parentSession,
    seq: 3,
    ts: 3,
    turnId: parentTurn,
    callId: "task-call",
    tool: "task",
    input: { prompt: SECRET },
  }));
  trace.observeEvent(event("background/updated", {
    sessionId: parentSession,
    seq: 4,
    ts: 4,
    kind: "subagent",
    id: childSession,
    status: "running",
    parentTurnId: parentTurn,
    summary: SECRET,
  }));
  trace.observeEvent(event("turn/started", { sessionId: childSession, seq: 1, ts: 5, turnId: childTurn }));
  trace.recordProviderAttempt({
    sessionId: childSession,
    turnId: childTurn,
    roundId: "child-round-1",
    outcome: "success",
  });
  clock = 130;
  trace.observeEvent(event("message/delta", {
    sessionId: childSession,
    seq: 2,
    ts: 6,
    turnId: childTurn,
    channel: "text",
    delta: SECRET,
  }));
  trace.observeEvent(event("turn/completed", {
    sessionId: childSession,
    seq: 3,
    ts: 7,
    turnId: childTurn,
    stopReason: "end_turn",
  }));
  trace.observeEvent(event("background/updated", {
    sessionId: parentSession,
    seq: 5,
    ts: 8,
    kind: "subagent",
    id: childSession,
    status: "completed",
    parentTurnId: parentTurn,
    summary: SECRET,
  }));
  trace.observeEvent(event("tool/completed", {
    sessionId: parentSession,
    seq: 6,
    ts: 9,
    turnId: parentTurn,
    callId: "task-call",
    tool: "task",
    ok: true,
    output: SECRET,
  }));
  clock = 150;
  trace.observeEvent(event("message/delta", {
    sessionId: parentSession,
    seq: 7,
    ts: 10,
    turnId: parentTurn,
    channel: "text",
    delta: SECRET,
  }));
  trace.observeEvent(event("turn/completed", {
    sessionId: parentSession,
    seq: 8,
    ts: 11,
    turnId: parentTurn,
    stopReason: "end_turn",
  }));
  trace.observeEvent(event("goal/updated", {
    sessionId: parentSession,
    seq: 9,
    ts: 12,
    goal: { status: "paused", objective: SECRET },
  }));
  trace.observeEvent(event("goal/updated", {
    sessionId: parentSession,
    seq: 10,
    ts: 13,
    goal: { status: "completed", objective: SECRET },
  }));

  const result = trace.finish({
    businessSuccess: true,
    expectationMatched: true,
    requiredSignals: [
      "turnCompleted",
      "goal",
      "goalPaused",
      "goalCompleted",
      "subagent",
      "subagentLinked",
      "subagentChildTurn",
      "tool",
      "toolCompleted",
      "providerAttempts",
    ],
  });
  assert.equal(result.ok, true);
  assert.deepEqual(result.missing, []);
  assert.equal(result.metrics.goalUpdates, 3);
  assert.equal(result.metrics.goalStatuses.active, 1);
  assert.equal(result.metrics.goalStatuses.paused, 1);
  assert.equal(result.metrics.goalStatuses.completed, 1);
  assert.equal(result.metrics.subagents, 1);
  assert.equal(result.metrics.subagentLinked, 1);
  assert.equal(result.metrics.subagentChildTurns, 1);
  const startedTurns = trace.records.filter((record) => record.type === "turn" && record.action === "started");
  const parentStarted = startedTurns.find((record) => record.hostInitiated === true);
  const childStarted = startedTurns.find((record) => record.hostInitiated === false);
  assert.equal(parentStarted.goal, "goal-1");
  assert.equal(childStarted.goal, undefined);
  const backgroundRecord = trace.records.find((record) => record.type === "subagent");
  assert.equal(backgroundRecord.parentTurn, parentStarted.turn);
  assert.equal(backgroundRecord.childSession, childStarted.session);
  assert.equal(backgroundRecord.summary, undefined);
  assert.deepEqual(findSensitiveMarkers(`${trace.serializeTrace()}${JSON.stringify(result)}`, [SECRET]), []);
});

test("records compaction requests without pretending they belong to a turn", () => {
  const sessionId = `sess-compaction-${SECRET}`;
  const trace = createRuntimeTrace({ scenario: "compaction", trial: 1, now: () => 0 });
  trace.noteHostRequest({ sessionId, method: "turn/start" });
  trace.observeEvent(event("turn/started", { sessionId, seq: 1, ts: 1, turnId: "turn-history" }));
  trace.recordProviderAttempt({
    sessionId,
    turnId: "turn-history",
    roundId: "history-round",
    outcome: "success",
  });
  trace.observeEvent(event("turn/completed", { sessionId, seq: 2, ts: 2, turnId: "turn-history", stopReason: "end_turn" }));
  assert.equal(trace.recordProviderAttempt({
    sessionId,
    roundId: "compact-round",
    operation: "compaction",
    outcome: "success",
  }), true);
  trace.observeEvent(event("summary", {
    sessionId,
    seq: 7,
    ts: 7,
    summary: SECRET,
    droppedBeforeSeq: 3,
  }));
  assert.equal(trace.confirmCompaction({ sessionId, summarySeq: 7 }), true);

  const result = trace.finish({
    businessSuccess: true,
    expectationMatched: true,
    requiredSignals: ["compaction", "compactionConfirmed", "providerAttempts", "turnCompleted"],
  });
  assert.equal(result.ok, true);
  assert.equal(result.metrics.requests, 2);
  assert.equal(result.metrics.modelRequests, 1);
  assert.equal(result.metrics.compactionRequests, 1);
  assert.equal(result.metrics.compactions, 1);
  assert.equal(result.metrics.confirmedCompactions, 1);
  const attempts = trace.records.filter((record) => record.type === "provider");
  assert.equal(attempts[1].operation, "compaction");
  assert.equal(attempts[1].turn, null);
  assert.equal(attempts[1].session, "session-1");
  const committed = trace.records.find((record) => record.type === "compaction" && record.action === "committed");
  assert.equal(committed.session, attempts[1].session);
  assert.equal(committed.summarySeq, 7);
  assert.deepEqual(findSensitiveMarkers(`${trace.serializeTrace()}${JSON.stringify(result)}`, [SECRET]), []);

  const wrong = createRuntimeTrace({ scenario: "compaction", trial: 1, now: () => 0 });
  wrong.observeEvent(event("summary", {
    sessionId: "session-a",
    seq: 7,
    ts: 7,
    summary: SECRET,
    droppedBeforeSeq: 3,
  }));
  assert.equal(wrong.confirmCompaction({ sessionId: "session-b", summarySeq: 7 }), false);
  assert.equal(wrong.confirmCompaction({ sessionId: "session-a", summarySeq: 99 }), false);
  assert.ok(wrong.issues.has("compaction_unconfirmed"));
});

test("validates repeated summaries before ignoring duplicate sequences or committing state", () => {
  const sessionId = "sess-summary-duplicate";
  const turnId = "turn-summary-duplicate";
  function runSummary(samples) {
    const trace = createRuntimeTrace({ scenario: "summary-duplicate", trial: 1, now: () => 0 });
    trace.observeEvent(event("turn/started", { sessionId, seq: 1, ts: 1, turnId }));
    for (const fields of samples) {
      trace.observeEvent(event("summary", { sessionId, seq: 2, ts: 2, ...fields }));
    }
    trace.observeEvent(event("turn/completed", { sessionId, seq: 3, ts: 3, turnId, stopReason: "end_turn" }));
    const result = trace.finish({
      businessSuccess: true,
      expectationMatched: true,
      requiredSignals: ["turnStarted", "turnCompleted"],
    });
    const committed = trace.records.filter((record) => record.type === "compaction" && record.action === "committed");
    return { trace, result, committed };
  }

  const legal = runSummary([{ droppedBeforeSeq: 1 }, { droppedBeforeSeq: 1 }]);
  assert.equal(legal.result.ok, true);
  assert.deepEqual(legal.result.issues, []);
  assert.equal(legal.result.metrics.compactions, 1);
  assert.equal(legal.committed.length, 1);
  assert.equal(legal.committed[0].droppedBeforeSeq, 1);

  const malformedDuplicate = runSummary([{ droppedBeforeSeq: 1 }, { droppedBeforeSeq: "bad" }]);
  assert.deepEqual(malformedDuplicate.result.issues, ["invalid_event"]);
  assert.equal(malformedDuplicate.result.ok, false);
  assert.equal(malformedDuplicate.result.metrics.compactions, 1);
  assert.equal(malformedDuplicate.committed.length, 1);
  assert.equal(malformedDuplicate.committed[0].droppedBeforeSeq, 1);
  assert.equal(malformedDuplicate.trace.confirmCompaction({ sessionId, summarySeq: 2 }), true);

  const recovered = runSummary([{ droppedBeforeSeq: "bad" }, { droppedBeforeSeq: 1 }]);
  assert.deepEqual(recovered.result.issues, ["invalid_event"]);
  assert.equal(recovered.result.ok, false);
  assert.equal(recovered.result.metrics.compactions, 1);
  assert.equal(recovered.committed.length, 1);
  assert.equal(recovered.committed[0].droppedBeforeSeq, 1);
  assert.equal(recovered.trace.confirmCompaction({ sessionId, summarySeq: 2 }), true);

  function runAfterUnseenSummary(includeInvalid) {
    const trace = createRuntimeTrace({ scenario: "summary-unseen", trial: 1, now: () => 0 });
    if (includeInvalid) {
      trace.observeEvent(event("summary", {
        sessionId: "sess-summary-rejected",
        seq: 2,
        ts: 1,
        droppedBeforeSeq: 0,
      }));
    }
    trace.observeEvent(event("turn/started", {
      sessionId: "sess-summary-valid",
      seq: 1,
      ts: 2,
      turnId: "turn-summary-valid",
    }));
    trace.observeEvent(event("turn/completed", {
      sessionId: "sess-summary-valid",
      seq: 2,
      ts: 3,
      turnId: "turn-summary-valid",
      stopReason: "end_turn",
    }));
    const result = trace.finish({
      businessSuccess: true,
      expectationMatched: true,
      requiredSignals: ["turnStarted", "turnCompleted"],
    });
    const started = trace.records.find((record) => record.type === "turn" && record.action === "started");
    return { trace, result, started };
  }

  const control = runAfterUnseenSummary(false);
  const malformedFirst = runAfterUnseenSummary(true);
  assert.equal(control.result.ok, true);
  assert.deepEqual(control.result.issues, []);
  assert.equal(control.result.metrics.compactions, 0);
  assert.equal(control.started.session, "session-1");
  assert.equal(malformedFirst.result.ok, false);
  assert.deepEqual(malformedFirst.result.issues, ["invalid_event"]);
  assert.equal(malformedFirst.result.metrics.compactions, 0);
  assert.equal(malformedFirst.started.session, control.started.session);
  assert.equal(malformedFirst.trace.records.some((record) => record.type === "compaction"), false);
  assert.equal(malformedFirst.trace.lookup("session", "sess-summary-rejected"), null);
});

test("rejects malformed known events without allocating session aliases", () => {
  const cases = [
    {
      label: "turn/started invalid turnId",
      method: "turn/started",
      fields: { turnId: 42 },
    },
    {
      label: "usage/updated invalid sample",
      method: "usage/updated",
      fields: { turnUsage: null, usageComplete: true },
    },
    {
      label: "goal/updated invalid status",
      method: "goal/updated",
      fields: { goal: { status: "unknown" } },
    },
    {
      label: "background/updated invalid parent",
      method: "background/updated",
      fields: { id: "job-invalid-parent", kind: "bash", status: "running", parentTurnId: 42 },
    },
    {
      label: "message/delta invalid channel",
      method: "message/delta",
      fields: { turnId: "missing-turn", channel: "audio", delta: "hidden" },
    },
    {
      label: "tool/completed unbound",
      method: "tool/completed",
      fields: { turnId: "missing-turn", callId: "missing-call", ok: true },
    },
    {
      label: "interaction/resolved unbound",
      method: "interaction/resolved",
      fields: { turnId: "missing-turn", callId: "missing-call", decision: "allow" },
    },
  ];
  const mismatches = [];
  for (const [index, candidate] of cases.entries()) {
    const rejectedSession = `sess-rejected-${index}`;
    const validSession = `sess-valid-${index}`;
    const trace = createRuntimeTrace({ scenario: "invalid-alias", trial: 1, now: () => 0 });
    trace.observeEvent(event(candidate.method, {
      sessionId: rejectedSession,
      seq: 2,
      ts: 1,
      ...candidate.fields,
    }));
    trace.observeEvent(event("turn/started", { sessionId: validSession, seq: 1, ts: 2, turnId: "turn-valid" }));
    trace.observeEvent(event("turn/completed", {
      sessionId: validSession,
      seq: 2,
      ts: 3,
      turnId: "turn-valid",
      stopReason: "end_turn",
    }));
    const result = trace.finish({
      businessSuccess: true,
      expectationMatched: true,
      requiredSignals: ["turnStarted", "turnCompleted"],
    });
    const started = trace.records.find((record) => record.type === "turn" && record.action === "started");
    const observed = {
      label: candidate.label,
      ok: result.ok,
      issues: result.issues,
      session: started.session,
      rejectedAlias: trace.lookup("session", rejectedSession),
    };
    if (observed.ok !== false || observed.issues.length === 0 || observed.session !== "session-1"
      || observed.rejectedAlias !== null) {
      mismatches.push(observed);
    }
  }
  assert.deepEqual(mismatches, []);
});

test("rejects malformed completions before committing terminal state", () => {
  const toolTrace = createRuntimeTrace({ scenario: "invalid-tool", trial: 1, now: () => 0 });
  toolTrace.observeEvent(event("turn/started", { sessionId: "sess-tool", seq: 1, ts: 1, turnId: "turn-tool" }));
  toolTrace.observeEvent(event("tool/started", {
    sessionId: "sess-tool",
    seq: 2,
    ts: 2,
    turnId: "turn-tool",
    callId: "call-tool",
    tool: "read_file",
  }));
  toolTrace.observeEvent(event("tool/completed", {
    sessionId: "sess-tool",
    seq: 3,
    ts: 3,
    turnId: "turn-tool",
    callId: "call-tool",
    ok: true,
    durationMs: "bad",
  }));
  toolTrace.observeEvent(event("turn/completed", {
    sessionId: "sess-tool",
    seq: 4,
    ts: 4,
    turnId: "turn-tool",
    stopReason: "end_turn",
  }));
  const toolResult = toolTrace.finish({ requiredSignals: ["turnStarted", "turnCompleted"] });
  assert.ok(toolResult.issues.includes("invalid_event"));
  assert.equal(toolResult.ok, false);
  assert.equal(toolResult.metrics.toolCalls, 1);
  assert.equal(toolResult.metrics.toolsCompleted, 0);
  assert.ok(toolResult.issues.includes("tool_without_terminal"));
  assert.equal(toolTrace.records.some((record) => record.type === "tool" && record.action === "completed"), false);

  const approvalTrace = createRuntimeTrace({ scenario: "invalid-approval", trial: 1, now: () => 0 });
  approvalTrace.observeEvent(event("turn/started", { sessionId: "sess-approval", seq: 1, ts: 1, turnId: "turn-approval" }));
  approvalTrace.observeEvent(event("interaction/requested", {
    sessionId: "sess-approval",
    seq: 2,
    ts: 2,
    turnId: "turn-approval",
    callId: "call-approval",
  }));
  approvalTrace.observeEvent(event("interaction/resolved", {
    sessionId: "sess-approval",
    seq: 3,
    ts: 3,
    turnId: "turn-approval",
    callId: "call-approval",
    decision: "maybe",
  }));
  approvalTrace.observeEvent(event("turn/completed", {
    sessionId: "sess-approval",
    seq: 4,
    ts: 4,
    turnId: "turn-approval",
    stopReason: "end_turn",
  }));
  const approvalResult = approvalTrace.finish({ requiredSignals: ["turnStarted", "turnCompleted"] });
  assert.ok(approvalResult.issues.includes("invalid_approval_decision"));
  assert.equal(approvalResult.ok, false);
  assert.deepEqual(approvalResult.metrics.approvalDecisions, {});
  assert.ok(approvalResult.issues.includes("approval_unresolved"));
  assert.equal(
    approvalTrace.records.some((record) => record.type === "approval" && record.action === "resolved"),
    false,
  );

  const turnTrace = createRuntimeTrace({ scenario: "invalid-stop", trial: 1, now: () => 0 });
  turnTrace.observeEvent(event("turn/started", { sessionId: "sess-stop", seq: 1, ts: 1, turnId: "turn-stop" }));
  turnTrace.observeEvent(event("turn/completed", {
    sessionId: "sess-stop",
    seq: 2,
    ts: 2,
    turnId: "turn-stop",
    stopReason: "unknown",
  }));
  const turnResult = turnTrace.finish({ requiredSignals: ["turnStarted", "turnCompleted"] });
  assert.ok(turnResult.issues.includes("invalid_stop_reason"));
  assert.equal(turnResult.ok, false);
  assert.equal(turnResult.stopReason, null);
  assert.equal(turnResult.metrics.turnsCompleted, 0);
  assert.ok(turnResult.issues.includes("turn_without_terminal"));
  assert.equal(turnTrace.records.some((record) => record.type === "turn" && record.action === "completed"), false);

  const backgroundTrace = createRuntimeTrace({ scenario: "invalid-background", trial: 1, now: () => 0 });
  backgroundTrace.observeEvent(event("turn/started", { sessionId: "sess-bg", seq: 1, ts: 1, turnId: "turn-bg" }));
  backgroundTrace.observeEvent(event("background/updated", {
    sessionId: "sess-bg",
    seq: 2,
    ts: 2,
    id: "job-retry",
    kind: "bash",
    status: "running",
    parentTurnId: 42,
  }));
  assert.equal(
    backgroundTrace.records.filter((record) => record.type === "job" && record.status === "running").length,
    0,
  );
  backgroundTrace.observeEvent(event("background/updated", {
    sessionId: "sess-bg",
    seq: 3,
    ts: 3,
    id: "job-retry",
    kind: "bash",
    status: "running",
  }));
  assert.equal(
    backgroundTrace.records.filter((record) => record.type === "job" && record.status === "running").length,
    1,
  );
  backgroundTrace.observeEvent(event("turn/completed", {
    sessionId: "sess-bg",
    seq: 4,
    ts: 4,
    turnId: "turn-bg",
    stopReason: "end_turn",
  }));
  const backgroundResult = backgroundTrace.finish({ requiredSignals: ["turnStarted", "turnCompleted"] });
  assert.ok(backgroundResult.issues.includes("invalid_event"));
  assert.equal(backgroundResult.ok, false);
  assert.equal(
    backgroundTrace.records.filter((record) => record.type === "job" && record.status === "running").length,
    1,
  );
});

test("validates completed message structure before recording completion", () => {
  const run = (message, includeMessage = true) => {
    const trace = createRuntimeTrace({ scenario: "message-schema", trial: 1, now: () => 0 });
    const ids = { sessionId: "sess-message", turnId: "turn-message" };
    trace.observeEvent(event("turn/started", { ...ids, seq: 1, ts: 1 }));
    const completed = { ...ids, seq: 2, ts: 2 };
    if (includeMessage) {
      completed.message = message;
    }
    trace.observeEvent(event("message/completed", completed));
    trace.observeEvent(event("turn/completed", { ...ids, seq: 3, ts: 3, stopReason: "end_turn" }));
    const trial = trace.finish({
      businessSuccess: true,
      expectationMatched: true,
      requiredSignals: ["turnStarted", "turnCompleted"],
    });
    return {
      trial,
      summary: summarizeTrials([trial]),
      trace,
      completionLines: trace.serializeTrace().split("\n").filter((line) => (
        line.includes('"type":"message"') && line.includes('"action":"completed"')
      )).length,
      serialized: `${trace.serializeTrace()}${JSON.stringify(trial)}`,
    };
  };

  const valid = run({
    messageId: `msg-${SECRET}`,
    role: "assistant",
    parts: [
      { type: "reasoning", text: `reasoning ${SECRET}` },
      { type: "text", text: `text ${SECRET}` },
      { type: "tool_call", callId: `call-${SECRET}`, tool: `tool-${SECRET}`, input: { secret: SECRET } },
    ],
  });
  assert.equal(valid.trial.ok, true);
  assert.deepEqual(valid.trial.issues, []);
  assert.equal(valid.completionLines, 1);
  assert.equal(valid.summary.passedTrials, 1);
  assert.deepEqual(findSensitiveMarkers(valid.serialized, [SECRET]), []);
  assert.deepEqual(
    valid.trace.records.filter((record) => record.type === "message"),
    [{ trial: 1, scenario: "message-schema", type: "message", action: "completed", turn: "turn-1" }],
  );

  const emptyParts = run({ messageId: "msg-empty", role: "assistant", parts: [] });
  assert.equal(emptyParts.trial.ok, true);
  assert.equal(emptyParts.completionLines, 1);
  const minimalTool = run({
    messageId: "msg-tool",
    role: "assistant",
    parts: [{ type: "tool_call", callId: "call-tool", tool: "shell" }],
  });
  assert.equal(minimalTool.trial.ok, true);
  assert.equal(minimalTool.completionLines, 1);

  const sparseParts = [];
  sparseParts[1] = { type: "text", text: "ok" };
  const malformed = [
    { label: "missing message", message: undefined, includeMessage: false },
    { label: "null message", message: null },
    { label: "scalar message", message: SECRET },
    { label: "missing messageId", message: { role: "assistant", parts: [] } },
    { label: "empty messageId", message: { messageId: "", role: "assistant", parts: [] } },
    { label: "non-string messageId", message: { messageId: 42, role: "assistant", parts: [] } },
    { label: "wrong role", message: { messageId: `msg-${SECRET}`, role: "user", parts: [] } },
    { label: "missing parts", message: { messageId: `msg-${SECRET}`, role: "assistant" } },
    { label: "non-array parts", message: { messageId: `msg-${SECRET}`, role: "assistant", parts: SECRET } },
    { label: "sparse parts", message: { messageId: `msg-${SECRET}`, role: "assistant", parts: sparseParts } },
    { label: "null part", message: { messageId: `msg-${SECRET}`, role: "assistant", parts: [null] } },
    { label: "missing part type", message: { messageId: `msg-${SECRET}`, role: "assistant", parts: [{ text: SECRET }] } },
    { label: "unknown part type", message: { messageId: `msg-${SECRET}`, role: "assistant", parts: [{ type: "audio", text: SECRET }] } },
    { label: "missing text payload", message: { messageId: `msg-${SECRET}`, role: "assistant", parts: [{ type: "text" }] } },
    { label: "non-string text payload", message: { messageId: `msg-${SECRET}`, role: "assistant", parts: [{ type: "text", text: 42 }] } },
    { label: "missing callId", message: { messageId: `msg-${SECRET}`, role: "assistant", parts: [{ type: "tool_call", tool: "shell" }] } },
    { label: "empty tool", message: { messageId: `msg-${SECRET}`, role: "assistant", parts: [{ type: "tool_call", callId: "call-tool", tool: "" }] } },
    { label: "non-object input", message: { messageId: `msg-${SECRET}`, role: "assistant", parts: [{ type: "tool_call", callId: "call-tool", tool: "shell", input: SECRET }] } },
  ];
  for (const candidate of malformed) {
    const observed = run(candidate.message, candidate.includeMessage ?? true);
    assert.equal(observed.trial.ok, false, candidate.label);
    assert.deepEqual(observed.trial.issues, ["invalid_event"], candidate.label);
    assert.equal(observed.completionLines, 0, candidate.label);
    assert.equal(observed.summary.passedTrials, 0, candidate.label);
    assert.equal(observed.summary.allOk, false, candidate.label);
    assert.equal(observed.summary.scenarios[0].passedTrials, 0, candidate.label);
    assert.equal(observed.summary.scenarios[0].passRate, 0, candidate.label);
    assert.deepEqual(findSensitiveMarkers(observed.serialized, [SECRET]), [], candidate.label);
  }
});

test("rejects type-coerced identifiers without committing tool or approval state", () => {
  const trace = createRuntimeTrace({ scenario: "identifier-types", trial: 1, now: () => 0 });
  trace.observeEvent(event("turn/started", {
    sessionId: "sess-types",
    seq: 1,
    ts: 1,
    turnId: "42",
  }));
  trace.observeEvent(event("tool/started", {
    sessionId: "sess-types",
    seq: 2,
    ts: 2,
    turnId: "42",
    callId: "call-tool",
    tool: "read_file",
  }));
  trace.observeEvent(event("tool/completed", {
    sessionId: "sess-types",
    seq: 3,
    ts: 3,
    turnId: 42,
    callId: "call-tool",
    ok: true,
  }));
  trace.observeEvent(event("interaction/requested", {
    sessionId: "sess-types",
    seq: 4,
    ts: 4,
    turnId: "42",
    callId: "call-approval",
  }));
  trace.observeEvent(event("interaction/resolved", {
    sessionId: "sess-types",
    seq: 5,
    ts: 5,
    turnId: 42,
    callId: "call-approval",
    decision: "allow",
  }));
  trace.observeEvent(event("turn/completed", {
    sessionId: "sess-types",
    seq: 6,
    ts: 6,
    turnId: "42",
    stopReason: "end_turn",
  }));
  const result = trace.finish({ requiredSignals: ["turnStarted", "turnCompleted"] });
  assert.ok(result.issues.includes("invalid_event"));
  assert.ok(result.issues.includes("tool_without_terminal"));
  assert.ok(result.issues.includes("approval_unresolved"));
  assert.equal(result.metrics.toolsCompleted, 0);
  assert.deepEqual(result.metrics.approvalDecisions, {});
  assert.equal(result.metrics.turnsCompleted, 1);
  assert.equal(trace.records.some((record) => record.type === "tool" && record.action === "completed"), false);
  assert.equal(trace.records.some((record) => record.type === "approval" && record.action === "resolved"), false);
});

test("validates repeated completion events before ignoring duplicates", () => {
  const toolTrace = createRuntimeTrace({ scenario: "duplicate-tool", trial: 1, now: () => 0 });
  toolTrace.observeEvent(event("turn/started", {
    sessionId: "sess-tool-duplicate",
    seq: 1,
    ts: 1,
    turnId: "turn-tool-duplicate",
  }));
  toolTrace.observeEvent(event("tool/started", {
    sessionId: "sess-tool-duplicate",
    seq: 2,
    ts: 2,
    turnId: "turn-tool-duplicate",
    callId: "call-tool-duplicate",
    tool: "read_file",
  }));
  toolTrace.observeEvent(event("tool/completed", {
    sessionId: "sess-tool-duplicate",
    seq: 3,
    ts: 3,
    turnId: "turn-tool-duplicate",
    callId: "call-tool-duplicate",
    ok: true,
    durationMs: 10,
  }));
  toolTrace.observeEvent(event("tool/completed", {
    sessionId: "sess-tool-duplicate",
    seq: 4,
    ts: 4,
    turnId: "turn-tool-duplicate",
    callId: "call-tool-duplicate",
    ok: true,
    durationMs: "bad",
  }));
  toolTrace.observeEvent(event("turn/completed", {
    sessionId: "sess-tool-duplicate",
    seq: 5,
    ts: 5,
    turnId: "turn-tool-duplicate",
    stopReason: "end_turn",
  }));
  const toolResult = toolTrace.finish({ requiredSignals: ["turnStarted", "turnCompleted", "toolCompleted"] });
  assert.ok(toolResult.issues.includes("invalid_event"));
  assert.equal(toolResult.metrics.toolsCompleted, 1);
  assert.equal(
    toolTrace.records.filter((record) => record.type === "tool" && record.action === "completed").length,
    1,
  );

  const approvalTrace = createRuntimeTrace({ scenario: "duplicate-approval", trial: 1, now: () => 0 });
  approvalTrace.observeEvent(event("turn/started", {
    sessionId: "sess-approval-duplicate",
    seq: 1,
    ts: 1,
    turnId: "turn-approval-duplicate",
  }));
  approvalTrace.observeEvent(event("interaction/requested", {
    sessionId: "sess-approval-duplicate",
    seq: 2,
    ts: 2,
    turnId: "turn-approval-duplicate",
    callId: "call-approval-duplicate",
  }));
  approvalTrace.observeEvent(event("interaction/resolved", {
    sessionId: "sess-approval-duplicate",
    seq: 3,
    ts: 3,
    turnId: "turn-approval-duplicate",
    callId: "call-approval-duplicate",
    decision: "allow",
  }));
  approvalTrace.observeEvent(event("interaction/resolved", {
    sessionId: "sess-approval-duplicate",
    seq: 4,
    ts: 4,
    turnId: "turn-approval-duplicate",
    callId: "call-approval-duplicate",
    decision: "maybe",
  }));
  approvalTrace.observeEvent(event("turn/completed", {
    sessionId: "sess-approval-duplicate",
    seq: 5,
    ts: 5,
    turnId: "turn-approval-duplicate",
    stopReason: "end_turn",
  }));
  const approvalResult = approvalTrace.finish({ requiredSignals: ["turnStarted", "turnCompleted", "approvalAllow"] });
  assert.ok(approvalResult.issues.includes("invalid_approval_decision"));
  assert.deepEqual(approvalResult.metrics.approvalDecisions, { allow: 1 });
  assert.equal(
    approvalTrace.records.filter((record) => record.type === "approval" && record.action === "resolved").length,
    1,
  );

  const turnTrace = createRuntimeTrace({ scenario: "duplicate-turn", trial: 1, now: () => 0 });
  turnTrace.observeEvent(event("turn/started", {
    sessionId: "sess-turn-duplicate",
    seq: 1,
    ts: 1,
    turnId: "turn-duplicate",
  }));
  turnTrace.observeEvent(event("turn/completed", {
    sessionId: "sess-turn-duplicate",
    seq: 2,
    ts: 2,
    turnId: "turn-duplicate",
    stopReason: "end_turn",
  }));
  turnTrace.observeEvent(event("turn/completed", {
    sessionId: "sess-turn-duplicate",
    seq: 3,
    ts: 3,
    turnId: "turn-duplicate",
    stopReason: "unknown",
  }));
  const turnResult = turnTrace.finish({ requiredSignals: ["turnStarted", "turnCompleted"] });
  assert.ok(turnResult.issues.includes("invalid_stop_reason"));
  assert.equal(turnResult.stopReason, "end_turn");
  assert.equal(turnResult.metrics.turnsCompleted, 1);
  assert.equal(
    turnTrace.records.filter((record) => record.type === "turn" && record.action === "completed").length,
    1,
  );

  const backgroundTrace = createRuntimeTrace({ scenario: "duplicate-background", trial: 1, now: () => 0 });
  backgroundTrace.observeEvent(event("turn/started", {
    sessionId: "sess-background-duplicate",
    seq: 1,
    ts: 1,
    turnId: "turn-background-duplicate",
  }));
  backgroundTrace.observeEvent(event("background/updated", {
    sessionId: "sess-background-duplicate",
    seq: 2,
    ts: 2,
    id: "job-duplicate",
    kind: "bash",
    status: "running",
  }));
  backgroundTrace.observeEvent(event("background/updated", {
    sessionId: "sess-background-duplicate",
    seq: 3,
    ts: 3,
    id: "job-duplicate",
    kind: "bash",
    status: "running",
    parentTurnId: 42,
  }));
  backgroundTrace.observeEvent(event("turn/completed", {
    sessionId: "sess-background-duplicate",
    seq: 4,
    ts: 4,
    turnId: "turn-background-duplicate",
    stopReason: "end_turn",
  }));
  const backgroundResult = backgroundTrace.finish({ requiredSignals: ["turnStarted", "turnCompleted"] });
  assert.ok(backgroundResult.issues.includes("invalid_event"));
  assert.equal(
    backgroundTrace.records.filter((record) => record.type === "job" && record.status === "running").length,
    1,
  );
});

test("rejects provider round mismatches before allocating aliases", () => {
  const trace = createRuntimeTrace({ scenario: "provider-alias", trial: 1, now: () => 0 });
  assert.equal(trace.recordProviderAttempt({
    sessionId: "sess-original",
    turnId: "turn-original",
    roundId: "round-shared",
    outcome: "success",
  }), true);
  assert.equal(trace.lookup("session", "sess-original"), "session-1");
  assert.equal(trace.lookup("turn", "sess-original\u0000turn-original"), "turn-1");
  assert.equal(trace.recordProviderAttempt({
    sessionId: "sess-conflict",
    turnId: "turn-conflict",
    roundId: "round-shared",
    outcome: "success",
  }), false);
  assert.equal(trace.lookup("session", "sess-conflict"), null);
  assert.equal(trace.lookup("turn", "sess-conflict\u0000turn-conflict"), null);
  assert.ok(trace.issues.has("provider_round_mismatch"));
  trace.observeEvent(event("turn/started", {
    sessionId: "sess-valid",
    seq: 1,
    ts: 1,
    turnId: "turn-valid",
  }));
  const started = trace.records.find((record) => record.type === "turn" && record.action === "started");
  assert.equal(started.session, "session-2");
  assert.equal(started.turn, "turn-2");

  const oversized = createRuntimeTrace({ scenario: "provider-bounds", trial: 1, now: () => 0 });
  assert.equal(oversized.recordProviderAttempt({
    sessionId: "sess-oversized",
    turnId: "x".repeat(4097),
    roundId: "round-oversized",
    outcome: "success",
  }), false);
  assert.equal(oversized.lookup("round", "round-oversized"), null);
  assert.equal(oversized.lookup("session", "sess-oversized"), null);
  assert.ok(oversized.issues.has("invalid_provider_attempt"));
});

test("rejects unbound background parents before committing state or aliases", () => {
  const trace = createRuntimeTrace({ scenario: "background-binding", trial: 1, now: () => 0 });
  trace.observeEvent(event("turn/started", {
    sessionId: "sess-parent",
    seq: 1,
    ts: 1,
    turnId: "turn-parent",
  }));
  const baselineRecords = trace.records.length;

  trace.observeEvent(event("background/updated", {
    sessionId: "sess-parent",
    seq: 2,
    ts: 2,
    kind: "subagent",
    id: "child-rejected",
    status: "running",
    parentTurnId: "turn-missing",
  }));
  assert.ok(trace.issues.has("subagent_parent_unbound"));
  assert.equal(trace.lookup("subagent", "child-rejected"), null);
  assert.equal(trace.lookup("session", "child-rejected"), null);
  assert.equal(trace.records.length, baselineRecords);

  trace.observeEvent(event("background/updated", {
    sessionId: "sess-parent",
    seq: 3,
    ts: 3,
    kind: "subagent",
    id: "child-rejected",
    status: "running",
    parentTurnId: "turn-parent",
  }));
  const subagentUpdates = trace.records.filter((record) => record.type === "subagent");
  const parentTurn = trace.lookup("turn", "sess-parent\u0000turn-parent");
  assert.equal(subagentUpdates.length, 1);
  assert.equal(subagentUpdates[0].parentTurn, parentTurn);
  assert.equal(trace.lookup("session", "child-rejected"), subagentUpdates[0].childSession);

  trace.observeEvent(event("background/updated", {
    sessionId: "sess-parent",
    seq: 4,
    ts: 4,
    kind: "bash",
    id: "job-rejected",
    status: "running",
    parentTurnId: "turn-missing",
  }));
  assert.ok(trace.issues.has("job_parent_unbound"));
  assert.equal(trace.lookup("job", "job-rejected"), null);
  assert.equal(trace.records.filter((record) => record.type === "job").length, 0);

  trace.observeEvent(event("background/updated", {
    sessionId: "sess-parent",
    seq: 5,
    ts: 5,
    kind: "bash",
    id: "job-rejected",
    status: "running",
    parentTurnId: "turn-parent",
  }));
  const jobUpdates = trace.records.filter((record) => record.type === "job");
  assert.equal(jobUpdates.length, 1);
  assert.equal(jobUpdates[0].parentTurn, parentTurn);

  trace.observeEvent(event("turn/completed", {
    sessionId: "sess-parent",
    seq: 6,
    ts: 6,
    turnId: "turn-parent",
    stopReason: "end_turn",
  }));
  const result = trace.finish({ requiredSignals: ["turnStarted", "turnCompleted"] });
  assert.equal(result.ok, false);
  assert.equal(result.metrics.subagents, 1);
  assert.equal(result.metrics.subagentLinked, 1);
});

test("requires an actually started parent turn before committing background updates", () => {
  for (const kind of ["subagent", "bash"]) {
    const trace = createRuntimeTrace({ scenario: "reserved-parent", trial: 1, now: () => 0 });
    const sessionId = "sess-parent";
    const parentTurnId = "turn-parent";
    const childId = "child-reserved";
    const backgroundType = kind === "subagent" ? "subagent" : "job";
    assert.equal(trace.recordProviderAttempt({
      sessionId,
      turnId: parentTurnId,
      roundId: "round-reserved",
      outcome: "success",
    }), true);
    assert.notEqual(trace.lookup("turn", `${sessionId}\u0000${parentTurnId}`), null);

    const recordsBeforeUpdate = trace.records.length;
    const update = {
      sessionId,
      seq: 1,
      ts: 1,
      kind,
      id: childId,
      status: "running",
      parentTurnId,
    };
    trace.observeEvent(event("background/updated", update));
    const unboundIssue = kind === "subagent" ? "subagent_parent_unbound" : "job_parent_unbound";
    assert.ok(trace.issues.has(unboundIssue), kind);
    assert.equal(trace.lookup(backgroundType, childId), null, kind);
    if (kind === "subagent") {
      assert.equal(trace.lookup("session", childId), null, kind);
    }
    assert.equal(trace.records.length, recordsBeforeUpdate, kind);

    trace.observeEvent(event("turn/started", {
      sessionId,
      seq: 2,
      ts: 2,
      turnId: parentTurnId,
    }));
    const recordsAfterStart = trace.records.length;
    trace.observeEvent(event("background/updated", { ...update, seq: 3, ts: 3 }));
    const updates = trace.records.filter((record) => record.type === backgroundType);
    assert.equal(updates.length, 1, kind);
    assert.equal(updates[0].parentTurn, trace.lookup("turn", `${sessionId}\u0000${parentTurnId}`), kind);
    assert.equal(trace.records.length, recordsAfterStart + 1, kind);
    if (kind === "subagent") {
      assert.equal(trace.lookup("session", childId), updates[0].childSession);
    }
    trace.observeEvent(event("turn/completed", {
      sessionId,
      seq: 4,
      ts: 4,
      turnId: parentTurnId,
      stopReason: "end_turn",
    }));
    const result = trace.finish({ requiredSignals: ["turnStarted", "turnCompleted"] });
    assert.equal(result.ok, false, kind);
    assert.deepEqual(result.issues, [unboundIssue], kind);
  }
});

test("rejects identifiers containing the internal delimiter before aliasing", () => {
  const trace = createRuntimeTrace({ scenario: "identifier-delimiter", trial: 1, now: () => 0 });
  trace.observeEvent(event("turn/started", {
    sessionId: "a\u0000b",
    seq: 1,
    ts: 1,
    turnId: "c",
  }));
  trace.observeEvent(event("turn/started", {
    sessionId: "a",
    seq: 2,
    ts: 2,
    turnId: "b\u0000c",
  }));
  assert.ok(trace.issues.has("invalid_event"));
  assert.equal(trace.lookup("session", "a\u0000b"), null);
  assert.equal(trace.lookup("session", "a"), null);
  assert.equal(trace.lookup("turn", "a\u0000b\u0000c"), null);

  trace.observeEvent(event("turn/started", {
    sessionId: "a",
    seq: 3,
    ts: 3,
    turnId: "plain",
  }));
  const started = trace.records.filter((record) => record.type === "turn" && record.action === "started");
  assert.equal(started.length, 1);
  assert.equal(started[0].session, "session-1");
  assert.equal(started[0].turn, "turn-1");

  trace.observeEvent(event("tool/started", {
    sessionId: "a",
    seq: 4,
    ts: 4,
    turnId: "plain",
    callId: "call\u0000injected",
    tool: "read_file",
  }));
  assert.equal(trace.records.filter((record) => record.type === "tool").length, 0);
  assert.equal(trace.recordProviderAttempt({
    sessionId: "a",
    turnId: "plain",
    roundId: "round\u0000injected",
    outcome: "success",
  }), false);
  assert.ok(trace.issues.has("invalid_provider_attempt"));
  assert.equal(trace.lookup("round", "round\u0000injected"), null);
});

test("fails closed on malformed events, mismatched bindings and record overflow", () => {
  const trace = createRuntimeTrace({ scenario: "bounds", trial: 1, now: () => 0 });
  trace.observeEvent(null);
  trace.observeEvent({ method: "turn/started", params: null });
  trace.observeEvent(event("turn/started", { sessionId: 7, seq: 1, ts: 1, turnId: "turn-1" }));
  trace.noteHostRequest({ sessionId: "sess-bounds", method: "turn/start" });
  trace.observeEvent(event("turn/started", { sessionId: "sess-bounds", seq: 1, ts: 1, turnId: "turn-bounds" }));
  assert.equal(trace.recordProviderAttempt({
    sessionId: "sess-bounds",
    turnId: "turn-bounds",
    roundId: "round-invalid",
    outcome: "maybe",
  }), false);
  assert.equal(trace.recordProviderAttempt({
    sessionId: "sess-bounds",
    turnId: "turn-bounds",
    roundId: "round-wrong-operation",
    operation: "compaction",
    outcome: "success",
  }), false);
  assert.equal(trace.recordProviderAttempt({
    sessionId: "sess-bounds",
    roundId: "round-wrong-operation",
    outcome: "success",
  }), false);
  assert.equal(trace.recordProviderAttempt({
    sessionId: "sess-other",
    turnId: "turn-other",
    roundId: "round-mismatch",
    outcome: "success",
  }), true);
  trace.noteHostRequest({ sessionId: "sess-other", method: "turn/start" });
  trace.observeEvent(event("turn/started", { sessionId: "sess-other", seq: 1, ts: 1, turnId: "turn-other" }));
  assert.equal(trace.recordProviderAttempt({
    sessionId: "sess-bounds",
    turnId: "turn-bounds",
    roundId: "round-mismatch",
    outcome: "success",
  }), false);
  assert.equal(trace.recordProviderAttempt({
    sessionId: "sess-ghost",
    turnId: "turn-ghost",
    roundId: "round-ghost",
    outcome: "success",
  }), true);
  trace.observeEvent(event("background/updated", {
    sessionId: "sess-bounds",
    seq: 2,
    ts: 2,
    kind: "other",
    id: "unknown",
    status: "running",
  }));
  trace.observeEvent(event("background/updated", {
    sessionId: "sess-bounds",
    seq: 3,
    ts: 3,
    kind: "subagent",
    id: "child-missing-parent",
    status: "running",
    parentTurnId: "turn-not-seen",
  }));
  trace.noteHostRequest({ sessionId: "sess-interrupt", method: "turn/start" });
  trace.observeEvent(event("turn/started", { sessionId: "sess-interrupt", seq: 1, ts: 1, turnId: "turn-interrupt" }));
  trace.noteHostRequest({ sessionId: "sess-interrupt", method: "turn/interrupt", turnId: "turn-interrupt" });
  trace.observeEvent(event("turn/completed", {
    sessionId: "sess-interrupt",
    seq: 2,
    ts: 2,
    turnId: "turn-interrupt",
    stopReason: "end_turn",
  }));
  for (let index = 0; index < 600; index += 1) {
    trace.observeEvent(event("turn/started", {
      sessionId: "sess-bounds",
      seq: index + 4,
      ts: 3,
      turnId: `turn-${index}`,
    }));
  }

  trace.issue(SECRET);
  const result = trace.finish({
    businessSuccess: false,
    expectationMatched: false,
    requiredSignals: [SECRET, "constructor", "turnCompleted"],
  });
  for (const code of [
    "invalid_event",
    "invalid_provider_attempt",
    "provider_round_mismatch",
    "provider_turn_unbound",
    "invalid_background_kind",
    "subagent_parent_unbound",
    "interrupt_without_cancelled_terminal",
    "trace_truncated",
    "invalid_issue_code",
    "invalid_required_signal",
  ]) {
    assert.ok(result.issues.includes(code), `missing issue ${code}`);
  }
  assert.equal(result.trace.truncated, true);
  assert.equal(result.trace.records, TRACE_LIMITS.maxRecords);
  assert.ok(result.trace.dropped > 0);
  assert.equal(result.ok, false);
  assert.deepEqual(result.requiredSignals, ["turnCompleted"]);
  assert.equal(findSensitiveMarkers(JSON.stringify(result), [SECRET]).length, 0);
  assert.ok(Buffer.byteLength(trace.serializeTrace(), "utf8") <= TRACE_LIMITS.maxBytes);
});

test("records and validates peak RSS provenance", () => {
  function completeTrace(options) {
    const sessionId = "sess-rss";
    const turnId = "turn-rss";
    const trace = createRuntimeTrace({ scenario: "rss", trial: 1, now: () => 0 });
    trace.noteHostRequest({ sessionId, method: "turn/start" });
    trace.observeEvent(event("turn/started", { sessionId, seq: 1, ts: 1, turnId }));
    trace.recordProviderAttempt({ sessionId, turnId, roundId: "round-rss", outcome: "success" });
    trace.observeEvent(event("turn/completed", { sessionId, seq: 2, ts: 2, turnId, stopReason: "end_turn" }));
    return trace.finish({
      businessSuccess: true,
      expectationMatched: true,
      requiredSignals: ["turnCompleted", "providerAttempts", "peakRss"],
      ...options,
    });
  }
  const valid = completeTrace({ peakRssKiB: 4096, peakRssSource: "gnu-time" });
  assert.equal(valid.ok, true);
  assert.equal(valid.metrics.peakRssKiB, 4096);
  assert.equal(valid.metrics.peakRssSource, "gnu-time");

  const unsupported = completeTrace({ peakRssKiB: null, peakRssSource: "unsupported_platform" });
  assert.equal(unsupported.ok, false);
  assert.ok(unsupported.missing.includes("peak_rss_unavailable"));
  assert.equal(unsupported.metrics.peakRssKiB, null);
  assert.equal(unsupported.metrics.peakRssSource, "unsupported_platform");

  const forged = completeTrace({ peakRssKiB: 4096, peakRssSource: "unsupported_platform" });
  assert.ok(forged.issues.includes("invalid_peak_rss_source"));
  assert.equal(forged.metrics.peakRssKiB, null);
  assert.equal(forged.ok, false);

  const invalid = completeTrace({ peakRssKiB: 0, peakRssSource: "gnu-time" });
  assert.ok(invalid.issues.includes("invalid_peak_rss"));
  assert.equal(invalid.ok, false);
});

test("summarizes repeated trials with independent success rates and sample counts", () => {
  function runTextTrial({ scenario, trial, textDelay, stopReason, peakRssKiB = null, peakRssSource = null }) {
    let clock = 100;
    const sessionId = "sess-summary";
    const turnId = "turn-summary";
    const trace = createRuntimeTrace({ scenario, trial, now: () => clock });
    trace.noteHostRequest({ sessionId, method: "turn/start" });
    clock = 100 + textDelay;
    trace.observeEvent(event("turn/started", { sessionId, seq: 1, ts: 1, turnId }));
    trace.recordProviderAttempt({ sessionId, turnId, roundId: "round-summary", outcome: "success" });
    trace.observeEvent(event("message/delta", {
      sessionId,
      seq: 2,
      ts: 2,
      turnId,
      channel: "text",
      delta: "ok",
    }));
    trace.observeEvent(event("usage/updated", {
      sessionId,
      seq: 3,
      ts: 3,
      turnId,
      turnUsage: {
        inputTokens: trial * 10,
        outputTokens: trial,
        cacheReadTokens: 0,
        cacheWriteTokens: 0,
      },
      usageComplete: true,
    }));
    trace.observeEvent(event("turn/completed", { sessionId, seq: 4, ts: 4, turnId, stopReason }));
    return trace.finish({
      businessSuccess: stopReason === "end_turn",
      expectationMatched: true,
      requiredSignals: [
        "turnStarted",
        "turnCompleted",
        "text",
        "firstText",
        "usage",
        "usageComplete",
        "providerAttempts",
      ],
      peakRssKiB,
      peakRssSource,
    });
  }

  const summary = summarizeTrials([
    runTextTrial({ scenario: "text", trial: 1, textDelay: 100, stopReason: "end_turn", peakRssKiB: 2048, peakRssSource: "gnu-time" }),
    runTextTrial({ scenario: "text", trial: 2, textDelay: 200, stopReason: "error", peakRssSource: "unavailable" }),
  ]);
  const scenario = summary.scenarios[0];
  assert.equal(summary.trialCount, 2);
  assert.equal(summary.passedTrials, 2);
  assert.equal(summary.allOk, true);
  assert.equal(scenario.trials, 2);
  assert.equal(scenario.passedTrials, 2);
  assert.equal(scenario.businessSuccessRate, 0.5);
  assert.equal(scenario.expectationMatchRate, 1);
  assert.deepEqual(scenario.stopReasons, { end_turn: 1, error: 1 });
  assert.deepEqual(scenario.latency.firstTextMs, {
    unit: "ms",
    samples: 2,
    median: 150,
    min: 100,
    max: 200,
  });
  assert.deepEqual(scenario.peakRssKiB, {
    unit: "KiB",
    samples: 1,
    median: 2048,
    min: 2048,
    max: 2048,
  });
  assert.deepEqual(scenario.tokens, {
    samples: 2,
    inputTokens: 30,
    outputTokens: 3,
    cacheReadTokens: 0,
    cacheWriteTokens: 0,
  });
  assert.equal(scenario.usageCompleteTrials, 2);
  assert.deepEqual(scenario.missing, {});
  assert.equal(scenario.counts.requests, 2);
  assert.equal(scenario.counts.modelRequests, 2);
});

test("summarization rejects malformed trial results instead of coercing them", () => {
  assert.throws(() => summarizeTrials([]), /non-empty array/);
  assert.throws(() => summarizeTrials([{ schemaVersion: 99, scenario: "text" }]), /invalid trial result/);
  const valid = createRuntimeTrace({ scenario: "summary", trial: 1, now: () => 0 });
  valid.observeEvent(event("turn/started", { sessionId: "s", seq: 1, ts: 1, turnId: "t" }));
  valid.observeEvent(event("turn/completed", { sessionId: "s", seq: 2, ts: 2, turnId: "t", stopReason: "end_turn" }));
  const trial = valid.finish({ businessSuccess: true, expectationMatched: true });
  assert.equal(summarizeTrials([trial]).scenarioCount, 1);
  const emptyLatency = summarizeTrials([trial]).scenarios[0].latency;
  for (const key of ["firstTextMs", "cancelMs", "approvalWaitMs", "toolDurationMs"]) {
    assert.deepEqual(emptyLatency[key], { unit: "ms", samples: 0, median: null, min: null, max: null });
  }
  const denseLatency = summarizeTrials([{
    ...trial,
    metrics: {
      ...trial.metrics,
      firstTextMs: [10, 2],
      cancelMs: [7],
      approvalWaitMs: [8, 4, 6],
      toolDurationMs: [3, 9],
    },
  }]).scenarios[0].latency;
  assert.deepEqual(denseLatency.firstTextMs, { unit: "ms", samples: 2, median: 6, min: 2, max: 10 });
  assert.deepEqual(denseLatency.cancelMs, { unit: "ms", samples: 1, median: 7, min: 7, max: 7 });
  assert.deepEqual(denseLatency.approvalWaitMs, { unit: "ms", samples: 3, median: 6, min: 4, max: 8 });
  assert.deepEqual(denseLatency.toolDurationMs, { unit: "ms", samples: 2, median: 6, min: 3, max: 9 });
  const knownDiagnostics = summarizeTrials([{
    ...trial,
    ok: false,
    missing: ["invalid_required_signal", "usage_incomplete", "usage_not_reported"],
    issues: ["invalid_event", "invalid_issue_code", "trace_truncated"],
  }]).scenarios[0];
  assert.deepEqual(knownDiagnostics.missing, {
    invalid_required_signal: 1,
    usage_incomplete: 1,
    usage_not_reported: 1,
  });
  assert.deepEqual(knownDiagnostics.issues, {
    invalid_event: 1,
    invalid_issue_code: 1,
    trace_truncated: 1,
  });
  const mixedLatency = Array(2);
  mixedLatency[1] = 5;
  const mixedMissing = Array(2);
  mixedMissing[1] = "turn_unbound";
  const mixedIssues = Array(2);
  mixedIssues[1] = "invalid_event";
  const invalidVariants = [
    { ...trial, scenario: SECRET },
    { ...trial, stopReason: SECRET },
    { ...trial, missing: [SECRET] },
    { ...trial, issues: [{ toString: () => SECRET }] },
    { ...trial, missing: ["synthetic_credential_q7p6m5"] },
    { ...trial, issues: ["synthetic_credential_q7p6m5"] },
    { ...trial, missing: Array(1) },
    { ...trial, missing: mixedMissing },
    { ...trial, issues: Array(1) },
    { ...trial, issues: mixedIssues },
    { ...trial, metrics: { ...trial.metrics, tokens: { inputTokens: -1 } } },
    { ...trial, metrics: { ...trial.metrics, firstTextMs: ["1"] } },
    { ...trial, ok: "true" },
    { ...trial, metrics: { ...trial.metrics, requests: "1" } },
    { ...trial, metrics: { ...trial.metrics, usageComplete: true } },
    { ...trial, metrics: {
      ...trial.metrics,
      tokens: { inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0 },
      usageComplete: null,
    } },
  ];
  for (const key of [
    "requests",
    "modelRequests",
    "compactionRequests",
    "retries",
    "invalidRetries",
    "providerRounds",
    "turnsStarted",
    "turnsCompleted",
    "turnsSucceeded",
    "turnsCancelled",
    "turnsFailed",
    "toolCalls",
    "toolsCompleted",
    "approvals",
    "compactions",
    "confirmedCompactions",
    "goalUpdates",
    "subagents",
    "subagentLinked",
    "subagentChildTurns",
  ]) {
    invalidVariants.push({ ...trial, metrics: { ...trial.metrics, [key]: "1" } });
  }
  for (const key of ["firstTextMs", "cancelMs", "approvalWaitMs", "toolDurationMs"]) {
    invalidVariants.push(
      { ...trial, metrics: { ...trial.metrics, [key]: Array(1) } },
      { ...trial, metrics: { ...trial.metrics, [key]: mixedLatency } },
    );
  }
  for (const invalid of invalidVariants) {
    assert.throws(() => summarizeTrials([invalid]), /invalid trial result/);
  }
});
