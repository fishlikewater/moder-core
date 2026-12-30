fn goal_conflict_response(id : Json, session_id : String, reason : String) -> Json {
  let message = if reason == "goal_exists" {
    "turn_conflict: session already has an active goal"
  } else {
    "turn_conflict: session has no goal"
  }
  error_response(
    id,
    err_turn_conflict,
    message,
    make_object([
      ("sessionId", Json::string(session_id)),
      ("activeTurnId", Json::null()),
      ("reason", Json::string(reason)),
    ]),
  )
}

async fn Server::read_goal_session(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json? {
  match read_session_id_param(params, id) {
    Some(response) => return Some(response)
    None => ()
  }
  self.store.ensure_loaded()
  None
}

async fn Server::emit_goal_event(
  self : Server,
  session_id : String,
  goal : @session.Goal,
) -> Unit {
  match self.store.append_event(
    session_id,
    "goal/updated",
    make_object([("goal", match self.store.get_meta(session_id) {
      Some(meta) => meta.goal_json(goal)
      None => goal.to_json()
    })]),
  ) {
    Some(event) => self.queue_pending_notification(event)
    None => ()
  }
  self.queue_session_updated(session_id)
}

async fn Server::handle_goal_set(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  match self.read_goal_session(id, params) {
    Some(response) => return response
    None => ()
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  self.run_budget_lock.acquire()
  defer { self.run_budget_lock.release() }
  if self.active_turns.contains(session_id) &&
    !self.pending_jobs.iter().any(job => job.session_id == session_id && job.goal_continuation) {
    return goal_conflict_response(id, session_id, "goal_turn_active")
  }
  let meta = match self.store.get_meta(session_id) {
    Some(value) => value
    None => return session_not_found_response(id, session_id)
  }
  let objective = match params.get("objective") {
    Some(String(value)) =>
      if value.trim().is_empty() {
        return invalid_params_response(
          id,
          "objective",
          "expected non-empty string",
          "invalid_params: objective must be a non-empty string",
        )
      } else {
        value
      }
    _ =>
      return invalid_params_response(
        id,
        "objective",
        "expected non-empty string",
        "invalid_params: objective must be a string",
      )
  }
  let replace = match params.get("replace") {
    Some(True) => true
    Some(False) => false
    None => false
    Some(_) =>
      return invalid_params_response(
        id,
        "replace",
        "expected boolean",
        "invalid_params: replace must be a boolean",
      )
  }
  let existing = meta.goal
  match existing {
    Some(goal) =>
      if (goal.status == "active" || goal.status == "paused") && !replace {
        return goal_conflict_response(id, session_id, "goal_exists")
      }
    None => ()
  }
  let limits = match params.get("limits") {
    Some(value) => match parse_goal_limits(value, meta, @session.RunLimits::empty()) {
      Ok(limits) => limits
      Err(field) => return goal_limit_error(id, field)
    }
    None => @session.RunLimits::empty()
  }
  let now = @env.now()
  let created_at = match existing {
    Some(goal) => goal.created_at
    None => now
  }
  let next_goal : @session.Goal = {
    status: "active",
    objective: objective,
    created_at: created_at,
    updated_at: now,
    limits,
  }
  let previous_goal = meta.goal
  let previous_budget = meta.run_budget
  meta.goal = Some(next_goal)
  meta.run_budget = @session.RunBudget::empty()
  if !self.store.update_meta(session_id) {
    meta.goal = previous_goal
    meta.run_budget = previous_budget
    return error_response(
      id,
      err_internal_error,
      "internal_error: failed to persist goal",
      make_object([("component", Json::string("session"))]),
    )
  }
  if !self.cancel_pending_goal_continuation(session_id) {
    meta.goal = previous_goal
    meta.run_budget = previous_budget
    let rolled_back = self.store.update_meta(session_id)
    return error_response(
      id,
      err_internal_error,
      if rolled_back {
        "internal_error: failed to persist goal cancellation"
      } else {
        "internal_error: failed to persist goal cancellation and rollback"
      },
      make_object([
        ("component", Json::string("goal")),
        ("sessionId", Json::string(session_id)),
      ]),
    )
  }
  self.emit_goal_event(session_id, next_goal)
  success_response(id, make_object([("goal", meta.goal_json(next_goal))]))
}

async fn Server::handle_goal_status_transition(
  self : Server,
  id : Json,
  params : Map[String, Json],
  target_status : String,
) -> Json {
  match self.read_goal_session(id, params) {
    Some(response) => return response
    None => ()
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  self.run_budget_lock.acquire()
  defer { self.run_budget_lock.release() }
  let meta = match self.store.get_meta(session_id) {
    Some(value) => value
    None => return session_not_found_response(id, session_id)
  }
  let goal = match meta.goal {
    Some(value) if value.status == "active" || value.status == "paused" => value
    _ => return goal_conflict_response(id, session_id, "no_goal")
  }
  if target_status == "active" && !budget_can_resume(meta) {
    return error_response(id, err_turn_conflict, "budget_exhausted: increase limits before resuming", self.run_budget_error(session_id))
  }
  let next_goal : @session.Goal = { ..goal, status: target_status, updated_at: @env.now() }
  let previous_goal = meta.goal
  let previous_budget = meta.run_budget
  if target_status == "active" {
    meta.run_budget = { ..previous_budget, reason: None, limit: None,
      last_failure_hash: None, repeated_failures: 0 }
  }
  meta.goal = Some(next_goal)
  if !self.store.update_meta(session_id) {
    meta.goal = previous_goal
    meta.run_budget = previous_budget
    return error_response(
      id,
      err_internal_error,
      "internal_error: failed to persist goal",
      make_object([("component", Json::string("session"))]),
    )
  }
  if target_status == "paused" &&
    !self.cancel_pending_goal_continuation(session_id) {
    meta.goal = previous_goal
    meta.run_budget = previous_budget
    let rolled_back = self.store.update_meta(session_id)
    return error_response(
      id,
      err_internal_error,
      if rolled_back {
        "internal_error: failed to persist goal cancellation"
      } else {
        "internal_error: failed to persist goal cancellation and rollback"
      },
      make_object([
        ("component", Json::string("goal")),
        ("sessionId", Json::string(session_id)),
      ]),
    )
  }
  self.emit_goal_event(session_id, next_goal)
  success_response(id, make_object([("goal", meta.goal_json(next_goal))]))
}

async fn Server::handle_goal_clear(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  match self.read_goal_session(id, params) {
    Some(response) => return response
    None => ()
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  self.run_budget_lock.acquire()
  defer { self.run_budget_lock.release() }
  let meta = match self.store.get_meta(session_id) {
    Some(value) => value
    None => return session_not_found_response(id, session_id)
  }
  let goal = match meta.goal {
    Some(value) => value
    None => return success_response(id, make_object([("cleared", Json::boolean(false))]))
  }
  let cancelled : @session.Goal = { ..goal,
    status: "cancelled",
    objective: goal.objective,
    created_at: goal.created_at,
    updated_at: @env.now(),
  }
  let previous_goal = meta.goal
  meta.goal = None
  if !self.store.update_meta(session_id) {
    meta.goal = previous_goal
    return error_response(
      id,
      err_internal_error,
      "internal_error: failed to persist goal",
      make_object([("component", Json::string("session"))]),
    )
  }
  if !self.cancel_pending_goal_continuation(session_id) {
    meta.goal = previous_goal
    let rolled_back = self.store.update_meta(session_id)
    return error_response(
      id,
      err_internal_error,
      if rolled_back {
        "internal_error: failed to persist goal cancellation"
      } else {
        "internal_error: failed to persist goal cancellation and rollback"
      },
      make_object([
        ("component", Json::string("goal")),
        ("sessionId", Json::string(session_id)),
      ]),
    )
  }
  self.emit_goal_event(session_id, cancelled)
  success_response(id, make_object([("cleared", Json::boolean(true))]))
}

async fn Server::handle_goal_update(
  self : Server,
  id : Json,
  params : Map[String, Json],
  complete : Bool,
) -> Json {
  match self.read_goal_session(id, params) {
    Some(response) => return response
    None => ()
  }
  let session_id = match params.get("sessionId") { Some(String(value)) => value; _ => "" }
  self.run_budget_lock.acquire()
  defer { self.run_budget_lock.release() }
  let meta = match self.store.get_meta(session_id) {
    Some(value) => value
    None => return session_not_found_response(id, session_id)
  }
  let goal = match meta.goal {
    Some(value) if value.status == "active" || value.status == "paused" => value
    _ => return goal_conflict_response(id, session_id, "no_goal")
  }
  let limits = if complete { goal.limits } else {
    guard params.get("limits") is Some(value) else { return goal_limit_error(id, "limits") }
    match parse_goal_limits(value, meta, goal.limits) {
      Ok(limits) => limits
      Err(field) => return goal_limit_error(id, field)
    }
  }
  let mut next : @session.Goal = {
    ..goal, limits, status: if complete { "completed" } else { goal.status }, updated_at: @env.now(),
  }
  let previous_budget = meta.run_budget
  let mut became_paused = false
  if !complete && previous_budget.reason is None {
    let tentative = { ..meta, goal: Some(next), run_budget: previous_budget }
    match budget_exhausted_limit(tentative) {
      Some(limit) => {
        if next.status == "active" {
          next = { ..next, status: "paused", updated_at: @env.now() }
          became_paused = true
        }
        meta.run_budget = { ..previous_budget, reason: Some("budget_exhausted"), limit: Some(limit) }
      }
      None => ()
    }
  }
  meta.goal = Some(next)
  if !self.store.update_meta(session_id) {
    meta.goal = Some(goal)
    meta.run_budget = previous_budget
    return error_response(id, err_internal_error, "internal_error: failed to persist goal", make_object([("component", Json::string("goal"))]))
  }
  if complete && !self.cancel_pending_goal_continuation(session_id) {
    return error_response(id, err_internal_error, "internal_error: failed to cancel goal continuation", make_object([("component", Json::string("goal"))]))
  }
  if became_paused && !self.cancel_pending_goal_continuation(session_id) {
    meta.goal = Some(goal)
    meta.run_budget = previous_budget
    let rolled_back = self.store.update_meta(session_id)
    return error_response(
      id,
      err_internal_error,
      if rolled_back { "internal_error: failed to cancel goal continuation" } else { "internal_error: failed to cancel goal continuation and rollback" },
      make_object([("component", Json::string("goal"))]),
    )
  }
  self.emit_goal_event(session_id, next)
  success_response(id, make_object([("goal", meta.goal_json(next))]))
}

async fn Server::dispatch_goal(
  self : Server,
  id : Json,
  method_name : String,
  params : Map[String, Json],
) -> Json? {
  if method_name == "goal/set" {
    return Some(self.handle_goal_set(id, params))
  }
  if method_name == "goal/pause" {
    return Some(self.handle_goal_status_transition(id, params, "paused"))
  }
  if method_name == "goal/resume" {
    return Some(self.handle_goal_status_transition(id, params, "active"))
  }
  if method_name == "goal/clear" {
    return Some(self.handle_goal_clear(id, params))
  }
  if method_name == "goal/update" || method_name == "goal/complete" {
    return Some(self.handle_goal_update(id, params, method_name == "goal/complete"))
  }
  None
}
