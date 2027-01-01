import { Buffer } from "node:buffer";

export const TRACE_SCHEMA_VERSION = 1;
export const TRACE_LIMITS = Object.freeze({
  maxRecords: 512,
  maxBytes: 256 * 1024,
});

const SCENARIO_PATTERN = /^[a-z0-9][a-z0-9-]{0,47}$/;
const MAX_DURATION_MS = 2_147_483_647;
const MAX_KEY_LENGTH = 4096;

const STOP_REASONS = new Set(["end_turn", "max_steps", "cancelled", "error"]);
const GOAL_STATUSES = new Set(["active", "paused", "completed", "failed", "cancelled"]);
const BACKGROUND_KINDS = new Set(["bash", "subagent"]);
const BACKGROUND_STATUSES = new Set(["running", "completed", "failed", "cancelled"]);
const APPROVAL_DECISIONS = new Set(["allow", "allow_always", "deny", "cancelled"]);
const PROVIDER_OUTCOMES = new Set(["success", "retryable_failure", "fatal_failure", "aborted"]);
const PROVIDER_OPERATIONS = new Set(["model", "compaction"]);
const RSS_SOURCES = new Set(["gnu-time", "unsupported_platform", "unavailable"]);
const OBSERVED_EVENT_METHODS = new Set([
  "turn/started",
  "message/delta",
  "message/completed",
  "tool/started",
  "tool/completed",
  "interaction/requested",
  "interaction/resolved",
  "goal/updated",
  "background/updated",
  "summary",
  "usage/updated",
  "turn/completed",
]);
const ERROR_CLASSES = new Set([
  "provider_error",
  "context_overflow",
  "budget_exhausted",
  "permission_denied",
  "tool_failed",
  "internal_error",
  "invalid_request",
  "invalid_arguments",
  "not_found",
  "timeout",
  "rate_limit",
  "auth",
  "network",
  "cancelled",
]);
const MISSING_CODES = new Set([
  "invalid_required_signal",
  "no_aborted_provider_attempt",
  "no_allow_approval",
  "no_approval_observed",
  "no_cache_read_tokens",
  "no_cache_write_tokens",
  "no_cancel_observed",
  "no_cancelled_turn",
  "no_completed_tool",
  "no_compaction_observed",
  "no_confirmed_compaction",
  "no_deny_approval",
  "no_first_text_sample",
  "no_goal_completed",
  "no_goal_observed",
  "no_goal_paused",
  "no_invalid_retry_observed",
  "no_provider_attempts",
  "no_provider_failure",
  "no_resolved_approval",
  "no_retry_observed",
  "no_subagent_child_turn",
  "no_subagent_observed",
  "no_text_delta",
  "no_tool_observed",
  "no_turn_completion",
  "no_turn_started",
  "no_usage",
  "peak_rss_unavailable",
  "subagent_unlinked",
  "usage_incomplete",
  "usage_not_reported",
]);
export const SCENARIO_FAILURE_CODES = Object.freeze([
  "aborted_attempt_timeout",
  "cleanup_failed",
  "compaction_summary_timeout",
  "expectation_mismatch",
  "goal_complete_timeout",
  "goal_pause_timeout",
  "invalid_scenario",
  "invalid_server_info",
  "invalid_trial_options",
  "measurement_failed",
  "provider_attempt_timeout",
  "provider_bind_failed",
  "provider_cleanup_failed",
  "provider_configuration_failed",
  "provider_protocol_violation",
  "provider_request_timeout",
  "scenario_execution_failed",
  "shutdown_failed",
  "terminal_timeout",
]);
export const KNOWN_ISSUE_CODES = Object.freeze([
  ...SCENARIO_FAILURE_CODES,
  "approval_unbound",
  "approval_unresolved",
  "compaction_unconfirmed",
  "duplicate_approval",
  "duplicate_approval_completion",
  "duplicate_compaction_confirmation",
  "duplicate_tool",
  "duplicate_tool_completion",
  "duplicate_turn",
  "duplicate_turn_completion",
  "host_dispatch_unbound",
  "interrupt_turn_unbound",
  "interrupt_without_cancelled_terminal",
  "invalid_approval_decision",
  "invalid_background_kind",
  "invalid_background_status",
  "invalid_channel",
  "invalid_event",
  "invalid_goal_status",
  "invalid_issue_code",
  "invalid_peak_rss",
  "invalid_peak_rss_source",
  "invalid_provider_attempt",
  "invalid_required_signal",
  "invalid_stop_reason",
  "job_parent_unbound",
  "metric_overflow",
  "provider_round_mismatch",
  "provider_turn_unbound",
  "subagent_parent_unbound",
  "tool_unbound",
  "tool_without_terminal",
  "trace_truncated",
  "turn_unbound",
  "turn_without_terminal",
]);
const ISSUE_CODES = new Set(KNOWN_ISSUE_CODES);

const TOOL_CLASS_BY_NAME = new Map([
  ["write_file", "write"],
  ["edit_file", "write"],
  ["apply_patch", "write"],
  ["delete_file", "write"],
  ["move_file", "write"],
  ["read_file", "read"],
  ["list_dir", "read"],
  ["glob", "read"],
  ["grep", "read"],
  ["search", "read"],
  ["shell", "shell"],
  ["run_shell", "shell"],
  ["execute_command", "shell"],
  ["background_shell", "shell"],
  ["task", "task"],
]);

const DEFAULT_REQUIRED_SIGNALS = Object.freeze(["turnStarted", "turnCompleted", "providerAttempts"]);

function isPlainObject(value) {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function isDenseArray(value, predicate) {
  if (!Array.isArray(value)) {
    return false;
  }
  for (let index = 0; index < value.length; index += 1) {
    if (!Object.prototype.hasOwnProperty.call(value, index) || !predicate(value[index])) {
      return false;
    }
  }
  return true;
}

function boundedInt(value, min = 0, max = MAX_DURATION_MS) {
  if (!Number.isSafeInteger(value) || value < min || value > max) {
    return null;
  }
  return value;
}

function enumOf(value, allowed) {
  return typeof value === "string" && allowed.has(value) ? value : null;
}

function boundedKey(value) {
  return typeof value === "string" && value.length > 0 && value.length <= MAX_KEY_LENGTH;
}

function rawIdentifier(value) {
  return boundedKey(value) && !value.includes("\u0000") ? value : null;
}

function isSchemaText(value) {
  return typeof value === "string" && value.length > 0;
}

function isMessagePart(value) {
  if (
    !isPlainObject(value)
    || !Object.prototype.hasOwnProperty.call(value, "type")
    || typeof value.type !== "string"
  ) {
    return false;
  }
  if (value.type === "text" || value.type === "reasoning") {
    return Object.prototype.hasOwnProperty.call(value, "text") && typeof value.text === "string";
  }
  if (value.type !== "tool_call") {
    return false;
  }
  return Object.prototype.hasOwnProperty.call(value, "callId")
    && isSchemaText(value.callId)
    && Object.prototype.hasOwnProperty.call(value, "tool")
    && isSchemaText(value.tool)
    && (value.input === undefined || isPlainObject(value.input));
}

function isCompletedMessage(value) {
  return isPlainObject(value)
    && Object.prototype.hasOwnProperty.call(value, "messageId")
    && isSchemaText(value.messageId)
    && Object.prototype.hasOwnProperty.call(value, "role")
    && value.role === "assistant"
    && Object.prototype.hasOwnProperty.call(value, "parts")
    && isDenseArray(value.parts, isMessagePart);
}

function toolClassOf(name) {
  if (typeof name !== "string") {
    return "other";
  }
  return TOOL_CLASS_BY_NAME.get(name) ?? "other";
}

function errorClassOf(code) {
  if (typeof code !== "string" || !ERROR_CLASSES.has(code)) {
    return "other";
  }
  return code;
}

function parseUsageSample(params) {
  const turnUsage = params.turnUsage;
  if (!isPlainObject(turnUsage) || typeof params.usageComplete !== "boolean") {
    return null;
  }
  const tokens = {
    inputTokens: boundedInt(turnUsage.inputTokens),
    outputTokens: boundedInt(turnUsage.outputTokens),
    cacheReadTokens: boundedInt(turnUsage.cacheReadTokens),
    cacheWriteTokens: boundedInt(turnUsage.cacheWriteTokens),
  };
  if (Object.values(tokens).includes(null)) {
    return null;
  }
  const seq = boundedInt(params.seq, 1, MAX_DURATION_MS);
  if (seq === null) {
    return null;
  }
  return {
    seq,
    usageComplete: params.usageComplete,
    tokens,
  };
}

function parseProviderTelemetry(value) {
  const totals = { entries: 0, retries: 0, firstTokenSamples: 0 };
  if (value === undefined) {
    return totals;
  }
  if (!Array.isArray(value)) {
    return null;
  }
  for (const entry of value) {
    if (!isPlainObject(entry)) {
      return null;
    }
    totals.entries += 1;
    if (entry.retries !== undefined) {
      const retries = boundedInt(entry.retries);
      if (retries === null) {
        return null;
      }
      totals.retries += retries;
    }
    if (entry.firstTokenMs !== undefined) {
      if (boundedInt(entry.firstTokenMs) === null) {
        return null;
      }
      totals.firstTokenSamples += 1;
    }
  }
  return totals;
}

function turnKeyOf(sessionRaw, turnRaw) {
  return `${sessionRaw}\u0000${turnRaw}`;
}

function toolKeyOf(sessionRaw, turnRaw, callRaw) {
  return `${turnKeyOf(sessionRaw, turnRaw)}\u0000${callRaw}`;
}

function createAliasRegistry() {
  const aliases = new Map();
  const counts = new Map();
  return {
    intern(kind, raw) {
      if (!boundedKey(raw)) {
        return null;
      }
      const key = `${kind}\u0000${raw}`;
      const existing = aliases.get(key);
      if (existing !== undefined) {
        return existing;
      }
      const next = (counts.get(kind) ?? 0) + 1;
      counts.set(kind, next);
      const alias = `${kind}-${next}`;
      aliases.set(key, alias);
      return alias;
    },
    lookup(kind, raw) {
      if (!boundedKey(raw)) {
        return null;
      }
      return aliases.get(`${kind}\u0000${raw}`) ?? null;
    },
  };
}

function describeSamples(values, unit) {
  if (values.length === 0) {
    return { unit, samples: 0, median: null, min: null, max: null };
  }
  const sorted = [...values].sort((left, right) => left - right);
  const middle = Math.floor(sorted.length / 2);
  const median = sorted.length % 2 === 1
    ? sorted[middle]
    : (sorted[middle - 1] + sorted[middle]) / 2;
  return {
    unit,
    samples: sorted.length,
    median,
    min: sorted[0],
    max: sorted[sorted.length - 1],
  };
}

class RuntimeTrace {
  constructor({ scenario, trial = 1, now = () => performance.now() } = {}) {
    if (typeof now !== "function") {
      throw new TypeError("now must be a function");
    }
    this.scenario = typeof scenario === "string" && SCENARIO_PATTERN.test(scenario)
      ? scenario
      : "unnamed";
    this.trial = boundedInt(trial, 1, 1000) ?? 1;
    this.now = now;
    this.aliases = createAliasRegistry();
    this.records = [];
    this.bytes = 0;
    this.truncated = false;
    this.dropped = 0;
    this.ignoredEvents = 0;
    this.issues = new Set();
    this.turns = new Map();
    this.turnOrder = [];
    this.lastCompletedTurn = null;
    this.pendingTurnStarts = new Map();
    this.interruptSentAt = new Map();
    this.interruptSettled = new Set();
    this.textDeltas = 0;
    this.tools = new Map();
    this.approvals = new Map();
    this.approvalDecisions = new Map();
    this.goalAliasBySession = new Map();
    this.goalStatusBySession = new Map();
    this.goalTransitions = 0;
    this.goalStatusCounts = new Map();
    this.backgroundStatus = new Map();
    this.subagentRelations = new Map();
    this.summarySeqs = new Set();
    this.summarySessionAliases = new Set();
    this.confirmedCompactionKeys = new Set();
    this.confirmedCompactions = 0;
    this.usageSeqs = new Set();
    this.usageEvents = 0;
    this.usageNotReported = false;
    this.tokenTotals = {
      inputTokens: 0,
      outputTokens: 0,
      cacheReadTokens: 0,
      cacheWriteTokens: 0,
    };
    this.usageComplete = true;
    this.providerTelemetry = { entries: 0, retries: 0, firstTokenSamples: 0 };
    this.providerAttempts = [];
    this.providerRounds = new Map();
    this.providerOutcomeCounts = new Map();
    this.cancelSamples = [];
    this.peakRssKiB = null;
    this.peakRssSource = "unavailable";
    this.pushRecord({
      type: "trial",
      action: "started",
      trial: this.trial,
      scenario: this.scenario,
    });
  }

  issue(code) {
    this.issues.add(ISSUE_CODES.has(code) ? code : "invalid_issue_code");
  }

  pushRecord(record) {
    if (this.records.length >= TRACE_LIMITS.maxRecords) {
      this.truncated = true;
      this.dropped += 1;
      this.issue("trace_truncated");
      return;
    }
    const payload = {
      trial: this.trial,
      scenario: this.scenario,
      ...record,
    };
    const line = `${JSON.stringify(payload)}\n`;
    const size = Buffer.byteLength(line, "utf8");
    if (this.bytes + size > TRACE_LIMITS.maxBytes) {
      this.truncated = true;
      this.dropped += 1;
      this.issue("trace_truncated");
      return;
    }
    this.bytes += size;
    this.records.push(payload);
  }

  intern(kind, raw) {
    return this.aliases.intern(kind, raw);
  }

  lookup(kind, raw) {
    return this.aliases.lookup(kind, raw);
  }

  turnAliasFor(sessionRaw, turnRaw) {
    return this.intern("turn", turnKeyOf(sessionRaw, turnRaw));
  }

  lookupTurn(sessionRaw, turnRaw) {
    return this.lookup("turn", turnKeyOf(sessionRaw, turnRaw));
  }

  turnFor(params) {
    if (!isPlainObject(params)) {
      this.issue("invalid_event");
      return null;
    }
    const sessionId = rawIdentifier(params.sessionId);
    const turnId = rawIdentifier(params.turnId);
    if (!sessionId || !turnId) {
      this.issue("invalid_event");
      return null;
    }
    const key = turnKeyOf(sessionId, turnId);
    if (key.length > MAX_KEY_LENGTH) {
      this.issue("invalid_event");
      return null;
    }
    const state = this.turns.get(key);
    if (!state) {
      this.issue("turn_unbound");
      return null;
    }
    return state;
  }

  observeEvent(frame) {
    if (!isPlainObject(frame) || typeof frame.method !== "string" || !isPlainObject(frame.params)) {
      this.issue("invalid_event");
      return;
    }
    const method = frame.method;
    const params = frame.params;
    if (!OBSERVED_EVENT_METHODS.has(method)) {
      this.ignoredEvents += 1;
      return;
    }
    const sessionId = rawIdentifier(params.sessionId);
    if (!sessionId) {
      this.issue("invalid_event");
      return;
    }
    if (method === "summary") {
      this.observeSummary(params, sessionId);
      return;
    }
    const at = this.now();
    if (method === "turn/started") {
      this.observeTurnStarted(params, sessionId);
      return;
    }
    if (method === "message/delta") {
      this.observeMessageDelta(params, at);
      return;
    }
    if (method === "message/completed") {
      this.observeMessageCompleted(params);
      return;
    }
    if (method === "tool/started") {
      this.observeToolStarted(params, at);
      return;
    }
    if (method === "tool/completed") {
      this.observeToolCompleted(params, at);
      return;
    }
    if (method === "interaction/requested") {
      this.observeInteractionRequested(params, at);
      return;
    }
    if (method === "interaction/resolved") {
      this.observeInteractionResolved(params, at);
      return;
    }
    if (method === "goal/updated") {
      this.observeGoalUpdated(params, sessionId);
      return;
    }
    if (method === "background/updated") {
      this.observeBackgroundUpdated(params, sessionId);
      return;
    }
    if (method === "usage/updated") {
      this.observeUsageUpdated(params, sessionId);
      return;
    }
    if (method === "turn/completed") {
      this.observeTurnCompleted(params, at);
      return;
    }
    this.ignoredEvents += 1;
  }

  observeTurnStarted(params, sessionId) {
    const turnId = rawIdentifier(params.turnId);
    if (!turnId) {
      this.issue("invalid_event");
      return;
    }
    const key = turnKeyOf(sessionId, turnId);
    if (key.length > MAX_KEY_LENGTH) {
      this.issue("invalid_event");
      return;
    }
    if (this.turns.has(key)) {
      this.issue("duplicate_turn");
      return;
    }
    const session = this.intern("session", sessionId);
    const turn = this.turnAliasFor(sessionId, turnId);
    if (!session || !turn) {
      this.issue("invalid_event");
      return;
    }
    const queue = this.pendingTurnStarts.get(sessionId) ?? [];
    const dispatchAt = queue.length > 0 ? queue.shift() : null;
    if (queue.length === 0) {
      this.pendingTurnStarts.delete(sessionId);
    } else {
      this.pendingTurnStarts.set(sessionId, queue);
    }
    const goal = this.goalAliasBySession.get(sessionId) ?? null;
    this.turns.set(key, {
      alias: turn,
      session: session,
      sessionRaw: sessionId,
      turnRaw: turnId,
      dispatchAt,
      firstTextAt: null,
      completedAt: null,
      stopReason: null,
      errorClass: null,
      textDeltas: 0,
      toolCalls: 0,
    });
    this.turnOrder.push(key);
    const record = {
      type: "turn",
      action: "started",
      turn,
      session,
      hostInitiated: dispatchAt !== null,
    };
    if (goal) {
      record.goal = goal;
    }
    this.pushRecord(record);
  }

  observeMessageDelta(params, at) {
    const channel = params.channel ?? "text";
    if (typeof channel !== "string") {
      this.issue("invalid_event");
      return;
    }
    if (channel !== "text" && channel !== "reasoning") {
      this.issue("invalid_channel");
      return;
    }
    if (typeof params.delta !== "string") {
      this.issue("invalid_event");
      return;
    }
    const turn = this.turnFor(params);
    if (!turn) {
      return;
    }
    if (channel === "reasoning" || params.delta.length === 0) {
      return;
    }
    turn.textDeltas += 1;
    this.textDeltas += 1;
    if (turn.firstTextAt === null) {
      turn.firstTextAt = at;
      this.pushRecord({ type: "message", action: "first_text", turn: turn.alias });
    }
  }

  observeMessageCompleted(params) {
    if (!isCompletedMessage(params.message)) {
      this.issue("invalid_event");
      return;
    }
    const turn = this.turnFor(params);
    if (turn) {
      this.pushRecord({ type: "message", action: "completed", turn: turn.alias });
    }
  }

  observeToolStarted(params, at) {
    const callId = rawIdentifier(params.callId);
    if (!callId) {
      this.issue("invalid_event");
      return;
    }
    const turn = this.turnFor(params);
    if (!turn) {
      return;
    }
    const key = toolKeyOf(params.sessionId, params.turnId, callId);
    if (key.length > MAX_KEY_LENGTH) {
      this.issue("invalid_event");
      return;
    }
    if (this.tools.has(key)) {
      this.issue("duplicate_tool");
      return;
    }
    const tool = this.intern("tool", key);
    if (!tool) {
      this.issue("invalid_event");
      return;
    }
    const toolClass = toolClassOf(params.tool);
    this.tools.set(key, {
      alias: tool,
      turn: turn.alias,
      toolClass,
      startedAt: at,
      durationMs: null,
      completed: false,
    });
    turn.toolCalls += 1;
    this.pushRecord({ type: "tool", action: "started", tool, turn: turn.alias, class: toolClass });
  }

  observeToolCompleted(params, at) {
    const callId = rawIdentifier(params.callId);
    const turnId = rawIdentifier(params.turnId);
    if (!callId || !turnId) {
      this.issue("invalid_event");
      return;
    }
    const key = toolKeyOf(params.sessionId, turnId, callId);
    if (key.length > MAX_KEY_LENGTH) {
      this.issue("invalid_event");
      return;
    }
    const state = this.tools.get(key);
    if (!state) {
      this.issue("tool_unbound");
      return;
    }
    if (typeof params.ok !== "boolean") {
      this.issue("invalid_event");
      return;
    }
    const reported = boundedInt(params.durationMs);
    if (params.durationMs !== undefined && reported === null) {
      this.issue("invalid_event");
      return;
    }
    if (state.completed) {
      this.issue("duplicate_tool_completion");
      return;
    }
    const elapsed = boundedInt(Math.max(0, Math.round(at - state.startedAt)));
    const durationMs = elapsed ?? reported ?? 0;
    state.completed = true;
    state.durationMs = durationMs;
    const record = {
      type: "tool",
      action: "completed",
      tool: state.alias,
      class: state.toolClass,
      turn: state.turn,
      ok: params.ok,
      durationMs,
    };
    if (!params.ok) {
      record.errorClass = errorClassOf(isPlainObject(params.error) ? params.error.code : undefined);
    }
    this.pushRecord(record);
  }

  observeInteractionRequested(params, at) {
    const callId = rawIdentifier(params.callId);
    if (!callId) {
      this.issue("invalid_event");
      return;
    }
    const turn = this.turnFor(params);
    if (!turn) {
      return;
    }
    const key = toolKeyOf(params.sessionId, params.turnId, callId);
    if (key.length > MAX_KEY_LENGTH) {
      this.issue("invalid_event");
      return;
    }
    if (this.approvals.has(key)) {
      this.issue("duplicate_approval");
      return;
    }
    const approval = this.intern("approval", key);
    if (!approval) {
      this.issue("invalid_event");
      return;
    }
    const tool = this.tools.get(key)?.alias ?? null;
    this.approvals.set(key, {
      alias: approval,
      tool,
      turn: turn.alias,
      requestedAt: at,
      waitMs: null,
      resolved: false,
      decision: null,
    });
    const record = { type: "approval", action: "requested", approval, turn: turn.alias };
    if (tool) {
      record.tool = tool;
    }
    this.pushRecord(record);
  }

  observeInteractionResolved(params, at) {
    const callId = rawIdentifier(params.callId);
    const turnId = rawIdentifier(params.turnId);
    if (!callId || !turnId) {
      this.issue("invalid_event");
      return;
    }
    const key = toolKeyOf(params.sessionId, turnId, callId);
    if (key.length > MAX_KEY_LENGTH) {
      this.issue("invalid_event");
      return;
    }
    const state = this.approvals.get(key);
    if (!state) {
      this.issue("approval_unbound");
      return;
    }
    const decision = enumOf(params.decision, APPROVAL_DECISIONS);
    if (decision === null) {
      this.issue("invalid_approval_decision");
      return;
    }
    if (state.resolved) {
      this.issue("duplicate_approval_completion");
      return;
    }
    state.resolved = true;
    state.waitMs = boundedInt(Math.max(0, Math.round(at - state.requestedAt))) ?? 0;
    state.decision = decision;
    this.approvalDecisions.set(decision, (this.approvalDecisions.get(decision) ?? 0) + 1);
    const record = {
      type: "approval",
      action: "resolved",
      approval: state.alias,
      turn: state.turn,
      decision,
      waitMs: state.waitMs,
    };
    if (state.tool) {
      record.tool = state.tool;
    }
    this.pushRecord(record);
  }

  observeGoalUpdated(params, sessionId) {
    if (!isPlainObject(params.goal) || typeof params.goal.status !== "string") {
      this.issue("invalid_event");
      return;
    }
    const status = enumOf(params.goal.status, GOAL_STATUSES);
    if (status === null) {
      this.issue("invalid_goal_status");
      return;
    }
    if (this.goalStatusBySession.get(sessionId) === status) {
      return;
    }
    const goal = this.goalAliasBySession.get(sessionId) ?? this.intern("goal", sessionId);
    const session = this.intern("session", sessionId);
    if (!goal || !session) {
      this.issue("invalid_event");
      return;
    }
    this.goalAliasBySession.set(sessionId, goal);
    this.goalStatusBySession.set(sessionId, status);
    this.goalTransitions += 1;
    this.goalStatusCounts.set(status, (this.goalStatusCounts.get(status) ?? 0) + 1);
    this.pushRecord({ type: "goal", action: "updated", goal, session, status });
  }

  observeBackgroundUpdated(params, sessionId) {
    const id = rawIdentifier(params.id);
    if (!id) {
      this.issue("invalid_event");
      return;
    }
    const kind = enumOf(params.kind, BACKGROUND_KINDS);
    if (kind === null) {
      this.issue("invalid_background_kind");
      return;
    }
    const status = enumOf(params.status, BACKGROUND_STATUSES);
    if (status === null) {
      this.issue("invalid_background_status");
      return;
    }
    let parentTurn = null;
    if (params.parentTurnId !== undefined) {
      const parentTurnId = rawIdentifier(params.parentTurnId);
      if (!parentTurnId || turnKeyOf(sessionId, parentTurnId).length > MAX_KEY_LENGTH) {
        this.issue("invalid_event");
        return;
      }
      const boundParent = this.turns.get(turnKeyOf(sessionId, parentTurnId));
      if (!boundParent) {
        this.issue(kind === "subagent" ? "subagent_parent_unbound" : "job_parent_unbound");
        return;
      }
      parentTurn = boundParent.alias;
    }
    const key = `${kind}\u0000${id}`;
    if (this.backgroundStatus.get(key) === status) {
      return;
    }
    const session = this.intern("session", sessionId);
    if (!session) {
      this.issue("invalid_event");
      return;
    }
    if (kind === "subagent") {
      const subagent = this.intern("subagent", id);
      const childSession = this.intern("session", id);
      if (!subagent || !childSession) {
        this.issue("invalid_event");
        return;
      }
      this.backgroundStatus.set(key, status);
      const relation = this.subagentRelations.get(id) ?? {
        subagent,
        childSession,
        parentSession: session,
        parentTurn: null,
        status: null,
      };
      relation.status = status;
      if (parentTurn) {
        relation.parentTurn = parentTurn;
      }
      relation.parentSession = session;
      this.subagentRelations.set(id, relation);
      const record = {
        type: "subagent",
        action: "updated",
        subagent,
        childSession,
        session,
        status,
      };
      if (relation.parentTurn) {
        record.parentTurn = relation.parentTurn;
      }
      this.pushRecord(record);
      return;
    }
    const job = this.intern("job", id);
    if (!job) {
      this.issue("invalid_event");
      return;
    }
    this.backgroundStatus.set(key, status);
    const record = { type: "job", action: "updated", job, session, status };
    if (parentTurn) {
      record.parentTurn = parentTurn;
    }
    this.pushRecord(record);
  }

  observeSummary(params, sessionId) {
    const seq = boundedInt(params.seq, 1, MAX_DURATION_MS);
    if (seq === null) {
      this.issue("invalid_event");
      return;
    }
    let dropped = null;
    if (params.droppedBeforeSeq !== undefined) {
      dropped = boundedInt(params.droppedBeforeSeq, 1, MAX_DURATION_MS);
      if (dropped === null) {
        this.issue("invalid_event");
        return;
      }
    }
    const key = `${sessionId}\u0000${seq}`;
    if (this.summarySeqs.has(key)) {
      return;
    }
    const session = this.intern("session", sessionId);
    if (!session) {
      this.issue("invalid_event");
      return;
    }
    this.summarySeqs.add(key);
    this.summarySessionAliases.add(session);
    const record = { type: "compaction", action: "committed", session, summarySeq: seq };
    if (dropped !== null) {
      record.droppedBeforeSeq = dropped;
    }
    this.pushRecord(record);
  }

  observeUsageUpdated(params, sessionId) {
    const sample = parseUsageSample(params);
    if (sample === null) {
      this.issue("invalid_event");
      return;
    }
    const telemetry = parseProviderTelemetry(params.providerTelemetry);
    if (telemetry === null) {
      this.issue("invalid_event");
      return;
    }
    let turn = null;
    if (params.turnId !== undefined) {
      const turnId = rawIdentifier(params.turnId);
      if (!turnId || turnKeyOf(sessionId, turnId).length > MAX_KEY_LENGTH) {
        this.issue("invalid_event");
        return;
      } else {
        const state = this.turns.get(turnKeyOf(sessionId, turnId));
        turn = state?.alias ?? null;
        if (turn === null) {
          if (this.usageSeqs.has(`${sessionId}\u0000${sample.seq}`)) {
            this.issue("invalid_event");
          }
          this.issue("turn_unbound");
          return;
        }
      }
    }
    const key = `${sessionId}\u0000${sample.seq}`;
    if (this.usageSeqs.has(key)) {
      return;
    }
    const session = this.intern("session", sessionId);
    if (!session) {
      this.issue("invalid_event");
      return;
    }
    this.recordUsageSample(sample, telemetry, turn, session, key);
  }

  recordUsageSample(sample, telemetry, turn, session, key) {
    this.usageSeqs.add(key);
    this.usageComplete = this.usageComplete && sample.usageComplete;
    for (const field of Object.keys(this.providerTelemetry)) {
      this.providerTelemetry[field] += telemetry[field];
    }
    const { tokens } = sample;
    const unreportedZero = !sample.usageComplete
      && tokens.inputTokens + tokens.outputTokens + tokens.cacheReadTokens + tokens.cacheWriteTokens === 0;
    if (unreportedZero) {
      this.usageNotReported = true;
      return;
    }
    this.usageEvents += 1;
    for (const field of Object.keys(this.tokenTotals)) {
      const next = this.tokenTotals[field] + tokens[field];
      if (!Number.isSafeInteger(next)) {
        this.issue("metric_overflow");
      } else {
        this.tokenTotals[field] = next;
      }
    }
    this.pushRecord({
      type: "usage",
      action: "updated",
      session,
      turn,
      complete: sample.usageComplete,
      inputTokens: tokens.inputTokens,
      outputTokens: tokens.outputTokens,
      cacheReadTokens: tokens.cacheReadTokens,
      cacheWriteTokens: tokens.cacheWriteTokens,
    });
  }

  observeTurnCompleted(params, at) {
    const turn = this.turnFor(params);
    if (!turn) {
      return;
    }
    if (typeof params.stopReason !== "string") {
      this.issue("invalid_event");
      return;
    }
    const stopReason = enumOf(params.stopReason, STOP_REASONS);
    if (stopReason === null) {
      this.issue("invalid_stop_reason");
      return;
    }
    if (turn.completedAt !== null) {
      this.issue("duplicate_turn_completion");
      return;
    }
    turn.completedAt = at;
    turn.stopReason = stopReason;
    if (isPlainObject(params.error)) {
      turn.errorClass = errorClassOf(params.error.code);
    }
    const record = {
      type: "turn",
      action: "completed",
      turn: turn.alias,
      stopReason: turn.stopReason,
      ok: turn.stopReason === "end_turn",
    };
    if (turn.errorClass) {
      record.errorClass = turn.errorClass;
    }
    this.pushRecord(record);
    this.lastCompletedTurn = turn;
    if (stopReason === "cancelled") {
      const key = turnKeyOf(params.sessionId, params.turnId);
      const interruptAt = this.interruptSentAt.get(key);
      if (interruptAt !== undefined) {
        const cancelMs = boundedInt(Math.max(0, Math.round(at - interruptAt)));
        if (cancelMs !== null) {
          this.cancelSamples.push(cancelMs);
          this.interruptSettled.add(key);
        }
      }
    }
  }

  noteHostRequest({ sessionId, method = "turn/start", turnId } = {}) {
    const session = rawIdentifier(sessionId);
    if (!session) {
      return false;
    }
    if (method === "turn/start") {
      const queue = this.pendingTurnStarts.get(session) ?? [];
      queue.push(this.now());
      this.pendingTurnStarts.set(session, queue);
      return true;
    }
    if (method === "turn/interrupt") {
      const turn = rawIdentifier(turnId);
      if (!turn || turnKeyOf(session, turn).length > MAX_KEY_LENGTH) {
        return false;
      }
      if (!this.turnAliasFor(session, turn)) {
        return false;
      }
      this.interruptSentAt.set(turnKeyOf(session, turn), this.now());
      return true;
    }
    return false;
  }

  recordProviderAttempt({ sessionId, turnId = null, roundId, outcome, operation = "model" } = {}) {
    const sessionRaw = rawIdentifier(sessionId);
    const roundRaw = rawIdentifier(roundId);
    if (!sessionRaw || !roundRaw) {
      this.issue("invalid_provider_attempt");
      return false;
    }
    const normalizedOutcome = enumOf(outcome, PROVIDER_OUTCOMES);
    const normalizedOperation = enumOf(operation, PROVIDER_OPERATIONS);
    if (normalizedOutcome === null || normalizedOperation === null) {
      this.issue("invalid_provider_attempt");
      return false;
    }
    let turnRaw = null;
    if (normalizedOperation === "model") {
      turnRaw = rawIdentifier(turnId);
      if (!turnRaw || turnKeyOf(sessionRaw, turnRaw).length > MAX_KEY_LENGTH) {
        this.issue("invalid_provider_attempt");
        return false;
      }
    }
    if (normalizedOperation === "compaction" && turnId !== null && turnId !== undefined) {
      this.issue("invalid_provider_attempt");
      return false;
    }
    const existingRound = this.lookup("round", roundRaw);
    const existing = existingRound === null ? null : this.providerRounds.get(existingRound);
    if (existing) {
      const existingSession = this.lookup("session", sessionRaw);
      const existingTurn = normalizedOperation === "model" ? this.lookupTurn(sessionRaw, turnRaw) : null;
      if (existing.session !== existingSession || existing.turn !== existingTurn
        || existing.operation !== normalizedOperation) {
        this.issue("provider_round_mismatch");
        return false;
      }
    }
    const round = this.intern("round", roundRaw);
    const session = this.intern("session", sessionRaw);
    const turn = normalizedOperation === "model" ? this.turnAliasFor(sessionRaw, turnRaw) : null;
    if (!round || !session || (normalizedOperation === "model" && !turn)) {
      this.issue("invalid_provider_attempt");
      return false;
    }
    const attempt = (existing?.attempts ?? 0) + 1;
    const binding = normalizedOperation === "model" ? turnKeyOf(sessionRaw, turnRaw) : null;
    this.providerRounds.set(round, {
      attempts: attempt,
      session,
      turn,
      operation: normalizedOperation,
    });
    this.providerAttempts.push({
      round,
      attempt,
      outcome: normalizedOutcome,
      operation: normalizedOperation,
      session,
      turn,
      binding,
    });
    this.providerOutcomeCounts.set(
      normalizedOutcome,
      (this.providerOutcomeCounts.get(normalizedOutcome) ?? 0) + 1,
    );
    this.pushRecord({
      type: "provider",
      action: "attempt",
      round,
      attempt,
      outcome: normalizedOutcome,
      operation: normalizedOperation,
      session,
      turn,
    });
    return true;
  }

  confirmCompaction({ sessionId, summarySeq } = {}) {
    const seq = boundedInt(summarySeq, 1, MAX_DURATION_MS);
    if (typeof sessionId !== "string" || sessionId.length === 0 || seq === null) {
      this.issue("compaction_unconfirmed");
      return false;
    }
    const key = `${sessionId}\u0000${seq}`;
    if (!this.summarySeqs.has(key)) {
      this.issue("compaction_unconfirmed");
      return false;
    }
    if (this.confirmedCompactionKeys.has(key)) {
      this.issue("duplicate_compaction_confirmation");
      return false;
    }
    this.confirmedCompactionKeys.add(key);
    this.confirmedCompactions += 1;
    const session = this.intern("session", sessionId);
    this.pushRecord({ type: "compaction", action: "confirmed", session, summarySeq: seq });
    return true;
  }

  finish({
    businessSuccess = false,
    expectationMatched = false,
    requiredSignals = DEFAULT_REQUIRED_SIGNALS,
    peakRssKiB = null,
    peakRssSource = null,
  } = {}) {
    this.finishRss(peakRssKiB, peakRssSource);

    const firstTextSamples = [];
    for (const key of this.turnOrder) {
      const turn = this.turns.get(key);
      if (turn.firstTextAt !== null && turn.dispatchAt !== null) {
        const sample = boundedInt(Math.max(0, Math.round(turn.firstTextAt - turn.dispatchAt)));
        if (sample !== null) {
          firstTextSamples.push(sample);
        }
      }
      if (turn.completedAt === null) {
        this.issue("turn_without_terminal");
      }
    }

    for (const tool of this.tools.values()) {
      if (!tool.completed) {
        this.issue("tool_without_terminal");
      }
    }
    for (const approval of this.approvals.values()) {
      if (!approval.resolved) {
        this.issue("approval_unresolved");
      }
    }
    for (const queue of this.pendingTurnStarts.values()) {
      if (queue.length > 0) {
        this.issue("host_dispatch_unbound");
      }
    }
    for (const key of this.interruptSentAt.keys()) {
      if (!this.turns.has(key)) {
        this.issue("interrupt_turn_unbound");
      } else if (!this.interruptSettled.has(key)) {
        this.issue("interrupt_without_cancelled_terminal");
      }
    }
    for (const attempt of this.providerAttempts) {
      if (attempt.operation !== "model") {
        continue;
      }
      const turn = this.turns.get(attempt.binding);
      if (!turn || turn.session !== attempt.session) {
        this.issue("provider_turn_unbound");
      }
    }

    const toolDurations = [...this.tools.values()]
      .filter((tool) => tool.durationMs !== null)
      .map((tool) => tool.durationMs);
    const approvalWaits = [...this.approvals.values()]
      .filter((approval) => approval.waitMs !== null)
      .map((approval) => approval.waitMs);

    let completedTurns = 0;
    let cancelledTurns = 0;
    let errorTurns = 0;
    let successTurns = 0;
    for (const turn of this.turns.values()) {
      if (turn.completedAt === null) {
        continue;
      }
      completedTurns += 1;
      if (turn.stopReason === "cancelled") {
        cancelledTurns += 1;
      } else if (turn.stopReason === "error") {
        errorTurns += 1;
      } else if (turn.stopReason === "end_turn") {
        successTurns += 1;
      }
    }

    const retries = this.providerAttempts.filter((attempt) => attempt.attempt > 1).length;
    const invalidRetries = this.providerAttempts.filter(
      (attempt) => attempt.attempt > 1
        && (attempt.outcome === "retryable_failure" || attempt.outcome === "fatal_failure"),
    ).length;
    const completedTools = [...this.tools.values()].filter((tool) => tool.completed).length;
    const allowDecisions = (this.approvalDecisions.get("allow") ?? 0)
      + (this.approvalDecisions.get("allow_always") ?? 0);
    const denyDecisions = this.approvalDecisions.get("deny") ?? 0;
    const subagentList = [...this.subagentRelations.values()];
    const subagentLinked = subagentList.filter((relation) => relation.parentTurn !== null).length;
    const subagentWithChildTurn = subagentList.filter((relation) => {
      for (const turn of this.turns.values()) {
        if (turn.session === relation.childSession && turn.completedAt !== null) {
          return true;
        }
      }
      return false;
    }).length;
    const modelAttempts = this.providerAttempts.filter((attempt) => attempt.operation === "model").length;
    const compactionAttempts = this.providerAttempts.filter((attempt) => attempt.operation === "compaction").length;
    const outcomeCount = (name) => this.providerOutcomeCounts.get(name) ?? 0;

    const signalMissing = {
      turnStarted: this.turnOrder.length > 0 ? null : "no_turn_started",
      turnCompleted: this.lastCompletedTurn !== null ? null : "no_turn_completion",
      text: this.textDeltas > 0 ? null : "no_text_delta",
      firstText: firstTextSamples.length > 0 ? null : "no_first_text_sample",
      usage: this.usageEvents > 0 ? null : "no_usage",
      usageComplete: this.usageEvents === 0
        ? "no_usage"
        : (this.usageComplete ? null : "usage_incomplete"),
      cacheReadTokens: this.tokenTotals.cacheReadTokens > 0 ? null : "no_cache_read_tokens",
      cacheWriteTokens: this.tokenTotals.cacheWriteTokens > 0 ? null : "no_cache_write_tokens",
      approval: this.approvals.size > 0 ? null : "no_approval_observed",
      approvalResolved: approvalWaits.length > 0 ? null : "no_resolved_approval",
      approvalAllow: allowDecisions > 0 ? null : "no_allow_approval",
      approvalDeny: denyDecisions > 0 ? null : "no_deny_approval",
      tool: this.tools.size > 0 ? null : "no_tool_observed",
      toolCompleted: completedTools > 0 ? null : "no_completed_tool",
      compaction: this.summarySeqs.size > 0 ? null : "no_compaction_observed",
      compactionConfirmed: this.confirmedCompactions > 0 ? null : "no_confirmed_compaction",
      cancel: this.cancelSamples.length > 0 ? null : "no_cancel_observed",
      cancelledTurn: cancelledTurns > 0 ? null : "no_cancelled_turn",
      goal: this.goalTransitions > 0 ? null : "no_goal_observed",
      goalPaused: (this.goalStatusCounts.get("paused") ?? 0) > 0 ? null : "no_goal_paused",
      goalCompleted: (this.goalStatusCounts.get("completed") ?? 0) > 0 ? null : "no_goal_completed",
      subagent: subagentList.length > 0 ? null : "no_subagent_observed",
      subagentLinked: subagentLinked > 0 ? null : "subagent_unlinked",
      subagentChildTurn: subagentWithChildTurn > 0 ? null : "no_subagent_child_turn",
      providerAttempts: this.providerAttempts.length > 0 ? null : "no_provider_attempts",
      retry: retries > 0 ? null : "no_retry_observed",
      invalidRetry: invalidRetries > 0 ? null : "no_invalid_retry_observed",
      providerAborted: outcomeCount("aborted") > 0 ? null : "no_aborted_provider_attempt",
      providerFailure: this.lastCompletedTurn?.stopReason === "error"
        && this.lastCompletedTurn?.errorClass !== null
        ? null
        : "no_provider_failure",
      peakRss: this.peakRssKiB !== null ? null : "peak_rss_unavailable",
    };

    const missing = [];
    const requiredMissing = new Set();
    const safeRequiredSignals = [];
    if (!Array.isArray(requiredSignals)) {
      this.issue("invalid_required_signal");
    } else {
      for (const signal of requiredSignals) {
        if (typeof signal !== "string" || !Object.prototype.hasOwnProperty.call(signalMissing, signal)) {
          this.issue("invalid_required_signal");
          requiredMissing.add("invalid_required_signal");
          continue;
        }
        safeRequiredSignals.push(signal);
        const reason = signalMissing[signal];
        if (reason !== null) {
          requiredMissing.add(reason);
        }
      }
    }
    for (const reason of requiredMissing) {
      missing.push(reason);
    }
    const usageIncomplete = this.usageEvents > 0 && !this.usageComplete;
    if (usageIncomplete && !missing.includes("usage_incomplete")) {
      missing.push("usage_incomplete");
    }
    if (this.usageEvents === 0 && this.usageNotReported && !missing.includes("usage_not_reported")) {
      missing.push("usage_not_reported");
    }

    const issues = [...this.issues].sort();
    const stopReason = this.lastCompletedTurn?.stopReason ?? null;
    return {
      schemaVersion: TRACE_SCHEMA_VERSION,
      scenario: this.scenario,
      trial: this.trial,
      ok: !this.truncated && issues.length === 0 && this.lastCompletedTurn !== null
        && requiredMissing.size === 0 && !usageIncomplete,
      businessSuccess: businessSuccess === true,
      expectationMatched: expectationMatched === true,
      stopReason,
      errorClass: this.lastCompletedTurn?.errorClass ?? null,
      requiredSignals: safeRequiredSignals,
      missing,
      issues,
      metrics: {
        requests: this.providerAttempts.length,
        modelRequests: modelAttempts,
        compactionRequests: compactionAttempts,
        retries,
        invalidRetries,
        providerRounds: this.providerRounds.size,
        providerOutcomes: Object.fromEntries(this.providerOutcomeCounts),
        turnsStarted: this.turnOrder.length,
        turnsCompleted: completedTurns,
        turnsSucceeded: successTurns,
        turnsCancelled: cancelledTurns,
        turnsFailed: errorTurns,
        toolCalls: this.tools.size,
        toolsCompleted: completedTools,
        approvals: this.approvals.size,
        approvalDecisions: Object.fromEntries(this.approvalDecisions),
        compactions: this.summarySeqs.size,
        confirmedCompactions: this.confirmedCompactions,
        goalUpdates: this.goalTransitions,
        goalStatuses: Object.fromEntries(this.goalStatusCounts),
        subagents: subagentList.length,
        subagentLinked,
        subagentChildTurns: subagentWithChildTurn,
        firstTextMs: firstTextSamples,
        cancelMs: [...this.cancelSamples],
        approvalWaitMs: approvalWaits,
        toolDurationMs: toolDurations,
        tokens: this.usageEvents === 0 ? null : { ...this.tokenTotals },
        usageComplete: this.usageEvents === 0 ? null : this.usageComplete,
        providerTelemetry: { ...this.providerTelemetry },
        peakRssKiB: this.peakRssKiB,
        peakRssSource: this.peakRssSource,
      },
      trace: {
        schemaVersion: TRACE_SCHEMA_VERSION,
        records: this.records.length,
        bytes: this.bytes,
        truncated: this.truncated,
        dropped: this.dropped,
        ignoredEvents: this.ignoredEvents,
      },
    };
  }

  finishRss(peakRssKiB, peakRssSource) {
    const hasValue = peakRssKiB !== null && peakRssKiB !== undefined;
    const source = peakRssSource === null || peakRssSource === undefined
      ? (hasValue ? "unavailable" : "unavailable")
      : peakRssSource;
    if (!RSS_SOURCES.has(source)) {
      this.issue("invalid_peak_rss_source");
      this.peakRssSource = "unavailable";
      return;
    }
    if (hasValue) {
      const validPeak = boundedInt(peakRssKiB, 1, Number.MAX_SAFE_INTEGER);
      if (validPeak === null) {
        this.issue("invalid_peak_rss");
        return;
      }
      if (source !== "gnu-time") {
        this.issue("invalid_peak_rss_source");
        return;
      }
      this.peakRssKiB = validPeak;
      this.peakRssSource = source;
      return;
    }
    if (source === "gnu-time") {
      this.issue("invalid_peak_rss");
      this.peakRssSource = "unavailable";
      return;
    }
    this.peakRssSource = source;
  }

  serializeTrace() {
    return this.records.map((record) => `${JSON.stringify(record)}\n`).join("");
  }
}

export function createRuntimeTrace(options = {}) {
  return new RuntimeTrace(options);
}

export function summarizeTrials(trials) {
  if (!Array.isArray(trials) || trials.length === 0) {
    throw new TypeError("trials must be a non-empty array");
  }
  const countKeys = [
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
  ];
  const groups = new Map();
  for (const trial of trials) {
    if (
      !isPlainObject(trial)
      || trial.schemaVersion !== TRACE_SCHEMA_VERSION
      || typeof trial.scenario !== "string"
      || !SCENARIO_PATTERN.test(trial.scenario)
      || typeof trial.ok !== "boolean"
      || typeof trial.businessSuccess !== "boolean"
      || typeof trial.expectationMatched !== "boolean"
      || !isPlainObject(trial.metrics)
      || (trial.stopReason !== null && !STOP_REASONS.has(trial.stopReason))
      || !isDenseArray(trial.missing, (code) => MISSING_CODES.has(code))
      || !isDenseArray(trial.issues, (code) => ISSUE_CODES.has(code))
    ) {
      throw new TypeError("invalid trial result");
    }
    const metrics = trial.metrics;
    const tokenMetrics = metrics.tokens;
    if (
      !countKeys.every((key) => Number.isSafeInteger(metrics[key]) && metrics[key] >= 0)
      || (tokenMetrics !== null && !isPlainObject(tokenMetrics))
      || (isPlainObject(tokenMetrics) && !["inputTokens", "outputTokens", "cacheReadTokens", "cacheWriteTokens"]
        .every((key) => Number.isSafeInteger(tokenMetrics[key]) && tokenMetrics[key] >= 0))
      || (typeof metrics.usageComplete !== "boolean" && metrics.usageComplete !== null)
      || (tokenMetrics === null ? metrics.usageComplete !== null : metrics.usageComplete === null)
      || !["firstTextMs", "cancelMs", "approvalWaitMs", "toolDurationMs"]
        .every((key) => isDenseArray(metrics[key], (value) => Number.isSafeInteger(value) && value >= 0))
      || (metrics.peakRssKiB !== null && !(Number.isSafeInteger(metrics.peakRssKiB) && metrics.peakRssKiB > 0))
    ) {
      throw new TypeError("invalid trial result");
    }
    let group = groups.get(trial.scenario);
    if (!group) {
      group = {
        scenario: trial.scenario,
        trials: 0,
        passedTrials: 0,
        businessSuccesses: 0,
        expectationMatches: 0,
        stopReasons: new Map(),
        counts: Object.fromEntries(countKeys.map((key) => [key, 0])),
        tokens: { samples: 0, inputTokens: 0, outputTokens: 0, cacheReadTokens: 0, cacheWriteTokens: 0 },
        usageCompleteTrials: 0,
        firstTextMs: [],
        cancelMs: [],
        approvalWaitMs: [],
        toolDurationMs: [],
        peakRssKiB: [],
        missing: new Map(),
        issues: new Map(),
      };
      groups.set(trial.scenario, group);
    }
    group.trials += 1;
    if (trial.ok === true) {
      group.passedTrials += 1;
    }
    if (trial.businessSuccess === true) {
      group.businessSuccesses += 1;
    }
    if (trial.expectationMatched === true) {
      group.expectationMatches += 1;
    }
    const reason = trial.stopReason === null ? "none" : trial.stopReason;
    group.stopReasons.set(reason, (group.stopReasons.get(reason) ?? 0) + 1);
    for (const key of countKeys) {
      group.counts[key] += metrics[key];
    }
    if (tokenMetrics !== null) {
      group.tokens.samples += 1;
      for (const key of ["inputTokens", "outputTokens", "cacheReadTokens", "cacheWriteTokens"]) {
        group.tokens[key] += tokenMetrics[key];
      }
    }
    if (metrics.usageComplete === true) {
      group.usageCompleteTrials += 1;
    }
    for (const key of ["firstTextMs", "cancelMs", "approvalWaitMs", "toolDurationMs"]) {
      group[key].push(...metrics[key]);
    }
    if (metrics.peakRssKiB !== null) {
      group.peakRssKiB.push(metrics.peakRssKiB);
    }
    for (const reasonCode of trial.missing) {
      group.missing.set(reasonCode, (group.missing.get(reasonCode) ?? 0) + 1);
    }
    for (const code of trial.issues) {
      group.issues.set(code, (group.issues.get(code) ?? 0) + 1);
    }
  }

  const scenarios = [...groups.values()].map((group) => ({
    scenario: group.scenario,
    trials: group.trials,
    passedTrials: group.passedTrials,
    passRate: group.trials === 0 ? null : group.passedTrials / group.trials,
    businessSuccesses: group.businessSuccesses,
    businessSuccessRate: group.trials === 0 ? null : group.businessSuccesses / group.trials,
    expectationMatches: group.expectationMatches,
    expectationMatchRate: group.trials === 0 ? null : group.expectationMatches / group.trials,
    stopReasons: Object.fromEntries(group.stopReasons),
    counts: { ...group.counts },
    tokens: { ...group.tokens },
    usageCompleteTrials: group.usageCompleteTrials,
    latency: {
      firstTextMs: describeSamples(group.firstTextMs, "ms"),
      cancelMs: describeSamples(group.cancelMs, "ms"),
      approvalWaitMs: describeSamples(group.approvalWaitMs, "ms"),
      toolDurationMs: describeSamples(group.toolDurationMs, "ms"),
    },
    peakRssKiB: describeSamples(group.peakRssKiB, "KiB"),
    missing: Object.fromEntries(group.missing),
    issues: Object.fromEntries(group.issues),
  }));

  return {
    schemaVersion: TRACE_SCHEMA_VERSION,
    allOk: trials.every((trial) => trial.ok === true),
    scenarioCount: scenarios.length,
    trialCount: trials.length,
    passedTrials: trials.filter((trial) => trial.ok === true).length,
    scenarios,
  };
}

export function findSensitiveMarkers(text, markers) {
  if (typeof text !== "string" || !Array.isArray(markers)) {
    return [];
  }
  return markers.filter((marker) => typeof marker === "string" && marker.length > 0 && text.includes(marker));
}
