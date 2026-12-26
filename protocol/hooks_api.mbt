fn hook_audit_data(audit : @hooks.HookAudit, turn_id : String?) -> Json {
  let entries : Array[(String, Json)] = [
    ("event", Json::string(audit.event_name)),
    ("index", json_int(audit.index)),
    ("status", Json::string(audit.status)),
    ("exitCode", json_int(audit.exit_code)),
    ("durationMs", json_int(audit.duration_ms)),
  ]
  if !audit.reason.is_empty() {
    entries.push(("reason", Json::string(audit.reason)))
  }
  match turn_id {
    Some(value) => entries.push(("turnId", Json::string(value)))
    None => ()
  }
  make_object(entries)
}

async fn Server::queue_hook_audits(
  self : Server,
  session_id : String,
  turn_id : String?,
  audits : Array[@hooks.HookAudit],
) -> Unit {
  for audit in audits {
    match self.store.append_event(
      session_id,
      "hook/audited",
      hook_audit_data(audit, turn_id),
    ) {
      Some(event) => self.queue_pending_notification(event)
      None => ()
    }
  }
}

async fn Server::publish_hook_audits(
  self : Server,
  session_id : String,
  generation : UInt64,
  turn_id : String?,
  audits : Array[@hooks.HookAudit],
) -> Unit {
  for audit in audits {
    self.emit_event(
      session_id,
      generation,
      "hook/audited",
      hook_audit_data(audit, turn_id),
    )
  }
}

pub async fn Server::current_hook_runner(self : Server) -> @hooks.HookRunner {
  @hooks.HookRunner::load(
    self.workspace_root_path(),
    self.workspace_hooks_file(),
    self.workspace_hooks_trusted(),
  )
}

pub async fn Server::run_session_start_hook(
  self : Server,
  session_id : String,
  is_cancelled : () -> Bool,
) -> @hooks.HookOutcome {
  let runner = self.current_hook_runner()
  if !runner.is_active() {
    return @hooks.HookOutcome::empty()
  }
  let event : @hooks.HookEvent = {
    event_name: "SessionStart",
    session_id: session_id,
    turn_id: None,
    tool_name: None,
    call_id: None,
    tool_input: None,
    tool_output: None,
    error: None,
    prompt: None,
    response_text: None,
    mode: Some(self.workspace_default_mode()),
    workspace_root: self.workspace_root_path(),
  }
  let outcome = runner.run(event, is_cancelled)
  self.queue_hook_audits(session_id, None, outcome.audits)
  if outcome.contexts.length() > 0 {
    self.store_hook_contexts(session_id, outcome.contexts)
  }
  outcome
}

async fn Server::execute_user_prompt_hook(
  self : Server,
  session_id : String,
  text : String,
  mode : String,
  is_cancelled : () -> Bool,
) -> @hooks.HookOutcome {
  let runner = self.current_hook_runner()
  if !runner.is_active() {
    return @hooks.HookOutcome::empty()
  }
  let event : @hooks.HookEvent = {
    event_name: "UserPromptSubmit",
    session_id: session_id,
    turn_id: None,
    tool_name: None,
    call_id: None,
    tool_input: None,
    tool_output: None,
    error: None,
    prompt: Some(text),
    response_text: None,
    mode: Some(mode),
    workspace_root: self.workspace_root_path(),
  }
  runner.run(event, is_cancelled)
}

pub async fn Server::run_user_prompt_hook(
  self : Server,
  session_id : String,
  text : String,
  mode : String,
  is_cancelled : () -> Bool,
) -> @hooks.HookOutcome {
  let outcome = self.execute_user_prompt_hook(
    session_id,
    text,
    mode,
    is_cancelled,
  )
  self.queue_hook_audits(session_id, None, outcome.audits)
  outcome
}

pub async fn Server::run_lifecycle_hook(
  self : Server,
  session_id : String,
  generation : UInt64,
  event_name : String,
  turn_id : String?,
  error_message : String?,
  response_text : String?,
  is_cancelled : () -> Bool,
) -> @hooks.HookOutcome {
  let runner = self.current_hook_runner()
  if !runner.is_active() {
    return @hooks.HookOutcome::empty()
  }
  let event : @hooks.HookEvent = {
    event_name: event_name,
    session_id: session_id,
    turn_id: turn_id,
    tool_name: None,
    call_id: None,
    tool_input: None,
    tool_output: None,
    error: error_message,
    prompt: None,
    response_text: response_text,
    mode: Some(self.workspace_default_mode()),
    workspace_root: self.workspace_root_path(),
  }
  let outcome = runner.run(event, is_cancelled)
  self.publish_hook_audits(session_id, generation, turn_id, outcome.audits)
  outcome
}

pub async fn Server::run_pre_tool_hook(
  self : Server,
  session_id : String,
  generation : UInt64,
  turn_id : String,
  tool_name : String,
  call_id : String,
  input : Json,
  mode : String,
  is_cancelled : () -> Bool,
) -> @hooks.HookOutcome {
  let runner = self.current_hook_runner()
  if !runner.is_active() {
    return @hooks.HookOutcome::empty()
  }
  let event : @hooks.HookEvent = {
    event_name: "PreToolUse",
    session_id: session_id,
    turn_id: Some(turn_id),
    tool_name: Some(tool_name),
    call_id: Some(call_id),
    tool_input: Some(input),
    tool_output: None,
    error: None,
    prompt: None,
    response_text: None,
    mode: Some(mode),
    workspace_root: self.workspace_root_path(),
  }
  let outcome = runner.run(event, is_cancelled)
  self.publish_hook_audits(
    session_id,
    generation,
    Some(turn_id),
    outcome.audits,
  )
  outcome
}

pub async fn Server::run_post_tool_hook(
  self : Server,
  session_id : String,
  generation : UInt64,
  turn_id : String,
  tool_name : String,
  call_id : String,
  input : Json,
  ok : Bool,
  output : String,
  error_message : String,
  mode : String,
  is_cancelled : () -> Bool,
) -> @hooks.HookOutcome {
  let runner = self.current_hook_runner()
  if !runner.is_active() {
    return @hooks.HookOutcome::empty()
  }
  let event_name = if ok { "PostToolUse" } else { "PostToolUseFailure" }
  let event : @hooks.HookEvent = {
    event_name: event_name,
    session_id: session_id,
    turn_id: Some(turn_id),
    tool_name: Some(tool_name),
    call_id: Some(call_id),
    tool_input: Some(input),
    tool_output: Some(output),
    error: if ok || error_message.is_empty() {
      None
    } else {
      Some(error_message)
    },
    prompt: None,
    response_text: None,
    mode: Some(mode),
    workspace_root: self.workspace_root_path(),
  }
  let outcome = runner.run(event, is_cancelled)
  self.publish_hook_audits(
    session_id,
    generation,
    Some(turn_id),
    outcome.audits,
  )
  outcome
}

pub async fn Server::run_stop_hook(
  self : Server,
  session_id : String,
  generation : UInt64,
  turn_id : String,
  response_text : String,
  mode : String,
  is_cancelled : () -> Bool,
) -> @hooks.HookOutcome {
  let runner = self.current_hook_runner()
  if !runner.is_active() {
    return @hooks.HookOutcome::empty()
  }
  let event : @hooks.HookEvent = {
    event_name: "Stop",
    session_id: session_id,
    turn_id: Some(turn_id),
    tool_name: None,
    call_id: None,
    tool_input: None,
    tool_output: None,
    error: None,
    prompt: None,
    response_text: Some(response_text),
    mode: Some(mode),
    workspace_root: self.workspace_root_path(),
  }
  let outcome = runner.run(event, is_cancelled)
  self.publish_hook_audits(
    session_id,
    generation,
    Some(turn_id),
    outcome.audits,
  )
  outcome
}
