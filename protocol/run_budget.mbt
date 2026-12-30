fn parse_goal_limits(
  value : Json,
  meta : @session.SessionMeta,
  previous : @session.RunLimits,
) -> Result[@session.RunLimits, String] {
  let parsed = match @session.RunLimits::parse(value, false) {
    Ok(limits) => limits
    Err(field) => return Err(field)
  }
  let merged = previous.values.copy()
  for name, limit in parsed.values {
    if meta.run_limits.values.get(name) is Some(parent) && limit > parent {
      return Err("limits." + name)
    }
    merged.set(name, limit)
  }
  Ok({ values: merged })
}

fn goal_limit_error(id : Json, field : String) -> Json {
  invalid_params_response(id, field, "expected a positive integer within the session limit", "invalid_params: " + field)
}

fn Server::budget_root(self : Server, session_id : String) -> String {
  let mut current = session_id
  let mut depth = 0
  while depth < 32 {
    match self.store.get_meta(current) {
      Some(meta) =>
        match meta.parent_session_id {
          Some(parent) if parent != current && self.store.get_meta(parent) is Some(_) => current = parent
          _ => return current
        }
      None => return current
    }
    depth += 1
  }
  current
}

fn budget_managed(meta : @session.SessionMeta) -> Bool {
  !meta.run_limits.values.is_empty() ||
  (meta.goal is Some(goal) && (goal.status == "active" || goal.status == "paused"))
}

fn budget_limits(meta : @session.SessionMeta) -> Map[String, Int] {
  meta.effective_limits().0
}

fn budget_add(left : Int, right : Int) -> Int {
  if right <= 0 { left }
  else if left > 2147483647 - right { 2147483647 }
  else { left + right }
}

fn budget_elapsed(budget : @session.RunBudget) -> Int {
  match budget.active_since {
    Some(since) => {
      let now = @env.now()
      let delta = if now > since { now - since } else { 0UL }
      budget_add(budget.elapsed_ms, if delta > 2147483647UL { 2147483647 } else { delta.to_int() })
    }
    None => budget.elapsed_ms
  }
}

fn budget_denial(
  meta : @session.SessionMeta,
  kind : String,
  tokens : Int,
) -> String? {
  let budget = meta.run_budget
  let limits = budget_limits(meta)
  if budget.reason is Some(_) { return Some(budget.limit.unwrap_or("budget_exhausted")) }
  if limits.get("maxDurationMs") is Some(limit) && budget_elapsed(budget) >= limit {
    return Some("maxDurationMs")
  }
  if kind == "checkTurn" {
    if limits.get("maxTurns") is Some(limit) && budget.turns >= limit { return Some("maxTurns") }
    if limits.get("maxModelRequests") is Some(limit) && budget.model_requests >= limit {
      return Some("maxModelRequests")
    }
    if limits.get("maxToolCalls") is Some(limit) && budget.tool_calls >= limit {
      return Some("maxToolCalls")
    }
    if limits.get("maxTotalTokens") is Some(limit) &&
      (!budget.usage_complete ||
      budget_add(budget.total_tokens, budget.reserved_tokens) >= limit) {
      return Some("maxTotalTokens")
    }
    return None
  }
  let (name, used) = match kind {
    "turn" => ("maxTurns", budget.turns)
    "request" => ("maxModelRequests", budget.model_requests)
    "tool" => ("maxToolCalls", budget.tool_calls)
    "subagent" => ("maxConcurrentSubagents", budget.concurrent_subagents)
    _ => ("", 0)
  }
  if limits.get(name) is Some(limit) && used >= limit { return Some(name) }
  if kind == "request" && limits.get("maxTotalTokens") is Some(limit) {
    if !budget.usage_complete { return Some("maxTotalTokens") }
    let committed = budget_add(budget.total_tokens, budget.reserved_tokens)
    if committed >= limit || tokens > limit - committed { return Some("maxTotalTokens") }
  }
  None
}

fn budget_exhausted_limit(meta : @session.SessionMeta) -> String? {
  let budget = meta.run_budget
  let limits = budget_limits(meta)
  if limits.get("maxTurns") is Some(limit) && budget.turns >= limit { return Some("maxTurns") }
  if limits.get("maxModelRequests") is Some(limit) && budget.model_requests >= limit {
    return Some("maxModelRequests")
  }
  if limits.get("maxToolCalls") is Some(limit) && budget.tool_calls >= limit {
    return Some("maxToolCalls")
  }
  if limits.get("maxDurationMs") is Some(limit) && budget_elapsed(budget) >= limit {
    return Some("maxDurationMs")
  }
  if limits.get("maxTotalTokens") is Some(limit) &&
    (!budget.usage_complete || budget_add(budget.total_tokens, budget.reserved_tokens) >= limit) {
    return Some("maxTotalTokens")
  }
  None
}

async fn Server::publish_budget_goal(self : Server, root : String) -> Unit {
  if self.store.get_meta(root) is Some(meta) && meta.goal is Some(goal) {
    self.emit_event(root, self.session_generation(root), "goal/updated", make_object([("goal", meta.goal_json(goal))]))
  }
}

pub async fn Server::reserve_run_budget(
  self : Server,
  session_id : String,
  kind : String,
  tokens? : Int = 0,
) -> Bool {
  self.run_budget_lock.acquire()
  let root = self.budget_root(session_id)
  let meta = match self.store.get_meta(root) {
    Some(value) => value
    None => { self.run_budget_lock.release(); return false }
  }
  if !budget_managed(meta) {
    self.run_budget_lock.release()
    return true
  }
  let previous = meta.run_budget
  let previous_goal = meta.goal
  if budget_denial(meta, kind, tokens) is Some(limit) {
    if previous.reason is Some(_) {
      self.run_budget_lock.release()
      return false
    }
    if kind == "subagent" && limit == "maxConcurrentSubagents" {
      self.run_budget_lock.release()
      return false
    }
    meta.run_budget = { ..previous, reason: Some("budget_exhausted"), limit: Some(limit) }
    if meta.goal is Some(goal) && goal.status == "active" {
      meta.goal = Some({ ..goal, status: "paused", updated_at: @env.now() })
    }
    let saved = self.store.update_meta(root)
    if !saved { meta.run_budget = previous; meta.goal = previous_goal }
    self.run_budget_lock.release()
    if saved { self.publish_budget_goal(root) }
    return false
  }
  if kind == "checkTurn" {
    self.run_budget_lock.release()
    return true
  }
  let next = match kind {
    "turn" => { ..previous, turns: budget_add(previous.turns, 1), active_since: match previous.active_since {
      Some(value) => Some(value)
      None => Some(@env.now())
    } }
    "request" => { ..previous, model_requests: budget_add(previous.model_requests, 1), reserved_tokens: budget_add(previous.reserved_tokens, tokens) }
    "tool" => { ..previous, tool_calls: budget_add(previous.tool_calls, 1) }
    "subagent" => { ..previous, concurrent_subagents: budget_add(previous.concurrent_subagents, 1) }
    _ => { self.run_budget_lock.release(); return false }
  }
  meta.run_budget = next
  let saved = self.store.update_meta(root)
  if !saved { meta.run_budget = previous }
  self.run_budget_lock.release()
  saved
}

fn budget_can_resume(meta : @session.SessionMeta) -> Bool {
  let previous = meta.run_budget
  meta.run_budget = { ..previous, reason: None, limit: None }
  let limits = budget_limits(meta)
  let budget = meta.run_budget
  let allowed =
    (limits.get("maxTurns") is None || budget.turns < limits.get("maxTurns").unwrap_or(2147483647)) &&
    (limits.get("maxModelRequests") is None || budget.model_requests < limits.get("maxModelRequests").unwrap_or(2147483647)) &&
    (limits.get("maxToolCalls") is None || budget.tool_calls < limits.get("maxToolCalls").unwrap_or(2147483647)) &&
    (limits.get("maxDurationMs") is None || budget_elapsed(budget) < limits.get("maxDurationMs").unwrap_or(2147483647)) &&
    (limits.get("maxTotalTokens") is None || (budget.usage_complete && budget_add(budget.total_tokens, budget.reserved_tokens) < limits.get("maxTotalTokens").unwrap_or(0)))
  meta.run_budget = previous
  allowed
}

pub fn Server::run_budget_expired(self : Server, session_id : String) -> Bool {
  let root = self.budget_root(session_id)
  if self.store.get_meta(root) is Some(meta) && budget_managed(meta) {
    if budget_limits(meta).get("maxDurationMs") is Some(limit) { return budget_elapsed(meta.run_budget) >= limit }
  }
  false
}

pub async fn Server::expire_run_budget(self : Server, session_id : String) -> Unit {
  if !self.run_budget_expired(session_id) { return }
  self.run_budget_lock.acquire()
  let root = self.budget_root(session_id)
  let mut saved = false
  if self.store.get_meta(root) is Some(meta) {
    let previous = meta.run_budget
    let previous_goal = meta.goal
    meta.run_budget = { ..previous, reason: Some("budget_exhausted"), limit: Some("maxDurationMs") }
    if meta.goal is Some(goal) && goal.status == "active" {
      meta.goal = Some({ ..goal, status: "paused", updated_at: @env.now() })
    }
    saved = self.store.update_meta(root)
    if !saved { meta.run_budget = previous; meta.goal = previous_goal }
  }
  self.run_budget_lock.release()
  if saved { self.publish_budget_goal(root) }
}

pub async fn Server::settle_run_request(
  self : Server,
  session_id : String,
  reserved : Int,
  outcome : @model.ModelOutcome,
) -> Unit {
  let (tokens, complete) = match outcome {
    @model.ModelOutcome::Ok(result) => (budget_add(result.input_tokens, result.output_tokens), result.usage_complete)
    @model.ModelOutcome::FailedWithUsage(_, usage) | @model.ModelOutcome::CancelledWithUsage(usage) =>
      (budget_add(usage.input_tokens, usage.output_tokens), usage.complete)
    _ => (0, false)
  }
  self.run_budget_lock.acquire()
  let root = self.budget_root(session_id)
  if self.store.get_meta(root) is Some(meta) && budget_managed(meta) {
    let previous = meta.run_budget
    let previous_goal = meta.goal
    let remaining = if previous.reserved_tokens >= reserved { previous.reserved_tokens - reserved } else { 0 }
    meta.run_budget = {
      ..previous, reserved_tokens: remaining, total_tokens: budget_add(previous.total_tokens, tokens),
      usage_complete: previous.usage_complete && complete,
    }
    let pause = !complete && budget_limits(meta).contains("maxTotalTokens") &&
      previous.reason is None
    let exhausted = budget_exhausted_limit(meta)
    if pause {
      meta.run_budget = { ..meta.run_budget, reason: Some("usage_unknown"), limit: Some("maxTotalTokens") }
      if meta.goal is Some(goal) && goal.status == "active" {
        meta.goal = Some({ ..goal, status: "paused", updated_at: @env.now() })
      }
    } else if exhausted is Some(limit) && previous.reason is None {
      meta.run_budget = { ..meta.run_budget, reason: Some("budget_exhausted"), limit: Some(limit) }
      if meta.goal is Some(goal) && goal.status == "active" {
        meta.goal = Some({ ..goal, status: "paused", updated_at: @env.now() })
      }
    }
    let saved = self.store.update_meta(root)
    if !saved { meta.run_budget = previous; meta.goal = previous_goal }
    self.run_budget_lock.release()
    if saved && (pause || (exhausted is Some(_) && previous.reason is None)) {
      self.publish_budget_goal(root)
    }
    return
  }
  self.run_budget_lock.release()
}

pub async fn Server::release_run_budget(self : Server, session_id : String, kind : String) -> Unit {
  self.run_budget_lock.acquire()
  let root = self.budget_root(session_id)
  if self.store.get_meta(root) is Some(meta) && budget_managed(meta) {
    let previous = meta.run_budget
    meta.run_budget = if kind == "turn" && root == session_id {
      { ..previous, elapsed_ms: budget_elapsed(previous), active_since: None }
    } else if kind == "subagent" && previous.concurrent_subagents > 0 {
      { ..previous, concurrent_subagents: previous.concurrent_subagents - 1 }
    } else { previous }
    if !self.store.update_meta(root) { meta.run_budget = previous }
  }
  self.run_budget_lock.release()
}

pub fn Server::run_budget_error(self : Server, session_id : String) -> Json {
  let root = self.budget_root(session_id)
  let fields : Array[(String, Json)] = [
    ("code", Json::string("budget_exhausted")),
    ("message", Json::string("运行预算已耗尽或无法确认，请检查预算并恢复目标。")),
    ("category", Json::string("budget")),
    ("retryable", Json::boolean(false)),
  ]
  if self.store.get_meta(root) is Some(meta) {
    if meta.run_budget.limit is Some(limit) { fields.push(("limit", Json::string(limit))) }
    if meta.run_budget.reason is Some("no_progress") {
      fields.set(0, ("code", Json::string("no_progress")))
      fields.set(1, ("message", Json::string("连续三次相同工具调用失败，目标已暂停。")))
    }
    if meta.run_budget.reason is Some("runtime_interrupted") {
      fields.set(0, ("code", Json::string("runtime_interrupted")))
      fields.set(1, ("message", Json::string("进程重启中断了未完成的运行，目标已暂停。")))
    }
    if meta.run_budget.reason is Some("usage_unknown") {
      fields.set(0, ("code", Json::string("usage_unknown")))
      fields.set(1, ("message", Json::string("上游用量不完整，无法确认 Token 预算余额，目标已暂停。")))
    }
  }
  make_object(fields)
}

pub fn Server::run_budget_stopped(self : Server, session_id : String) -> Bool {
  let root = self.budget_root(session_id)
  self.store.get_meta(root) is Some(meta) && meta.run_budget.reason is Some(_)
}

pub async fn Server::record_run_tool_result(
  self : Server,
  session_id : String,
  name : String,
  arguments : String,
  result : Json,
) -> Unit {
  guard result is Object(fields) else { return }
  let root = self.budget_root(session_id)
  self.run_budget_lock.acquire()
  let mut publish = false
  if self.store.get_meta(root) is Some(meta) && meta.goal is Some(goal) && goal.status == "active" {
    let previous = meta.run_budget
    let error_code = match fields.get("error") {
      Some(Object(error)) => match error.get("code") { Some(String(code)) => code; _ => "" }
      _ => ""
    }
    if error_code == "budget_exhausted" || error_code == "cancelled" {
      self.run_budget_lock.release()
      return
    }
    if fields.get("ok") is Some(False) {
      let input = try @json.parse(arguments) catch { _ => Json::string(arguments) }
      let fingerprint = turn_digest(canonical_turn_json(Json::array([
        Json::string(name), input, fields.get("error").unwrap_or(Json::null()),
        fields.get("output").unwrap_or(Json::null()),
      ])))
      let repeated = if previous.last_failure_hash is Some(previous_hash) && previous_hash == fingerprint {
        previous.repeated_failures + 1
      } else { 1 }
      meta.run_budget = { ..previous, last_failure_hash: Some(fingerprint), repeated_failures: repeated }
      if repeated >= 3 {
        meta.run_budget = { ..meta.run_budget, reason: Some("no_progress"), limit: None }
        meta.goal = Some({ ..goal, status: "paused", updated_at: @env.now() })
        publish = true
      }
    } else {
      meta.run_budget = { ..previous, last_failure_hash: None, repeated_failures: 0 }
    }
    if !self.store.update_meta(root) {
      meta.run_budget = previous
      meta.goal = Some(goal)
      publish = false
    }
  }
  self.run_budget_lock.release()
  if publish { self.publish_budget_goal(root) }
}

async fn Server::stream_compaction(
  self : Server,
  session_id : String,
  provider : @model.ProviderConfig,
  model_id : String,
  prompt : String,
  is_cancelled : () -> Bool,
) -> @model.ModelOutcome {
  let request = match provider.compile_agent_request(model_id, [], Some(compact_output_options(provider, model_id))) {
    Ok(value) => value
    Err(error) => return @model.ModelOutcome::Failed(error)
  }
  let messages = [make_object([("role", Json::string("user")), ("content", Json::string(prompt))])]
  let reserved = budget_add((prompt.char_length() + 3) / 4 + 32, compact_output_limit(provider, model_id))
  request.stream_governed(
    messages, "You are a concise conversation summarizer.",
    async fn(_channel, _delta) { @async.sleep(0) }, is_cancelled,
    async fn() { self.reserve_run_budget(session_id, "request", tokens=reserved) },
    async fn(outcome) { self.settle_run_request(session_id, reserved, outcome) },
  )
}
