pub(all) struct TurnJob {
  session_id : String
  session_generation : UInt64
  turn_id : String
  message_id : String
  text : String
  model_id : String
  mode : String
  system_text : String
  system_prompt : String
  provider : @model.ProviderConfig
  request_options : Json?
  tool_allowlist : Array[String]
  tool_denylist : Array[String]
  tool_sources : Array[String]?
  attachments : Array[@session.Attachment]
  goal_continuation : Bool
}

fn join_system_context(
  instructions : String,
  memory : String,
  skills : Array[String],
) -> String {
  let parts : Array[String] = []
  if !instructions.is_empty() {
    parts.push(instructions)
  }
  if !memory.is_empty() {
    parts.push(memory)
  }
  if skills.length() > 0 {
    let mut buffer = ""
    let mut index = 0
    while index < skills.length() {
      if index > 0 {
        buffer = buffer + "\n"
      }
      buffer = buffer + skills[index]
      index = index + 1
    }
    parts.push(buffer)
  }
  let mut out = ""
  let mut idx = 0
  while idx < parts.length() {
    if idx > 0 {
      out = out + "\n\n"
    }
    out = out + parts[idx]
    idx = idx + 1
  }
  out
}

fn Server::active_turn_conflict(
  self : Server,
  id : Json,
  session_id : String,
) -> Json? {
  match self.active_turns.get(session_id) {
    Some(active) =>
      Some(
        error_response(
          id,
          err_turn_conflict,
          "turn_conflict: session already has an active turn",
          make_object([
            ("sessionId", Json::string(session_id)),
            ("activeTurnId", Json::string(active.turn_id)),
          ]),
        ),
      )
    None =>
      match self.active_compacts.get(session_id) {
        Some(_) =>
          Some(
            error_response(
              id,
              err_turn_conflict,
              "turn_conflict: session is compacting",
              make_object([
                ("sessionId", Json::string(session_id)),
                ("reason", Json::string("compaction_active")),
              ]),
            ),
          )
        None => None
      }
  }
}

async fn Server::enqueue_turn(
  self : Server,
  id : Json,
  session_id : String,
  meta : @session.SessionMeta,
  text : String,
  params : Map[String, Json],
  attachments : Array[@session.Attachment],
  rewrite_source : Array[@session.SessionEvent]?,
  rewrite_index : Int,
) -> Json {
  match self.active_turn_conflict(id, session_id) {
    Some(response) => return response
    None => ()
  }
  let (provider_id, model_id) = match params.get("model") {
    Some(Object(model)) => {
      let provider_id = match model.get("providerId") {
        Some(String(value)) if !value.is_empty() => value
        _ =>
          return invalid_params_response(
            id,
            "model",
            "expected providerId and modelId",
            "invalid_params: model.providerId must be a string",
          )
      }
      let model_id = match model.get("modelId") {
        Some(String(value)) if !value.is_empty() => value
        _ =>
          return invalid_params_response(
            id,
            "model",
            "expected providerId and modelId",
            "invalid_params: model.modelId must be a string",
          )
      }
      (provider_id, model_id)
    }
    Some(_) =>
      return invalid_params_response(
        id,
        "model",
        "expected object",
        "invalid_params: model must be an object",
      )
    None => (meta.provider_id, meta.model_id)
  }
  match self.model_error(id, provider_id, model_id) {
    Some(response) => return response
    None => ()
  }
  let provider = match self.providers.get(provider_id) {
    Some(value) => value
    None => return session_not_found_response(id, session_id)
  }
  let mode = match params.get("mode") {
    Some(String(value)) =>
      if is_valid_mode(value) {
        value
      } else {
        return mode_invalid_response(id)
      }
    Some(_) => return mode_invalid_response(id)
    None => meta.mode
  }
  let request_options = match params.get("requestOptions") {
    None => None
    Some(value) => Some(value)
  }
  let mut system_prompt = ""
  let mut instructions = ""
  let mut memory = ""
  let skills : Array[String] = []
  match params.get("systemContext") {
    Some(Object(context)) => {
      match context.get("systemPrompt") {
        Some(String(value)) => system_prompt = value
        Some(_) =>
          return invalid_params_response(
            id,
            "systemContext",
            "systemPrompt must be a string",
            "invalid_params: systemContext.systemPrompt must be a string",
          )
        None => ()
      }
      match context.get("instructions") {
        Some(String(value)) => instructions = value
        Some(_) =>
          return invalid_params_response(
            id,
            "systemContext",
            "instructions must be a string",
            "invalid_params: systemContext.instructions must be a string",
          )
        None => ()
      }
      match context.get("memory") {
        Some(String(value)) => memory = value
        Some(_) =>
          return invalid_params_response(
            id,
            "systemContext",
            "memory must be a string",
            "invalid_params: systemContext.memory must be a string",
          )
        None => ()
      }
      match context.get("skillsCatalog") {
        Some(Array(items)) => {
          for item in items {
            match item {
              String(value) => skills.push(value)
              _ =>
                return invalid_params_response(
                  id,
                  "systemContext",
                  "skillsCatalog must be strings",
                  "invalid_params: systemContext.skillsCatalog must be strings",
                )
            }
          }
        }
        Some(_) =>
          return invalid_params_response(
            id,
            "systemContext",
            "skillsCatalog must be an array",
            "invalid_params: systemContext.skillsCatalog must be an array",
          )
        None => ()
      }
    }
    Some(_) =>
      return invalid_params_response(
        id,
        "systemContext",
        "expected object",
        "invalid_params: systemContext must be an object",
      )
    None => ()
  }
  let base_system_text = join_system_context(instructions, memory, skills)
  let hook_outcome = self.execute_user_prompt_hook(
    session_id,
    text,
    mode,
    fn() { false },
  )
  if hook_outcome.blocked {
    self.queue_hook_audits(session_id, None, hook_outcome.audits)
    return error_response(
      id,
      err_hook_blocked,
      "hook_blocked: UserPromptSubmit hook rejected the prompt",
      make_object([
        ("hook", Json::string("UserPromptSubmit")),
        (
          "reason",
          Json::string(
            if hook_outcome.reason.is_empty() {
              "blocked by hook"
            } else {
              hook_outcome.reason
            },
          ),
        ),
      ]),
    )
  }
  let system_text = if hook_outcome.contexts.length() > 0 {
    let builder = StringBuilder()
    builder.write_string(base_system_text)
    for context in hook_outcome.contexts {
      if !builder.is_empty() {
        builder.write_string("\n\n")
      }
      builder.write_string("Hook context:\n")
      builder.write_string(context)
    }
    builder.to_string()
  } else {
    base_system_text
  }
  let mut rewrite_original : Array[@session.SessionEvent]? = None
  match rewrite_source {
    Some(source) => {
      if !self.rewrite_history_before_turn(
        session_id,
        source,
        rewrite_index,
      ) {
        return error_response(
          id,
          err_internal_error,
          "internal_error: failed to persist turn history rewrite",
          make_object([
            ("component", Json::string("turn")),
            ("sessionId", Json::string(session_id)),
          ]),
        )
      }
      rewrite_original = Some(source)
    }
    None => ()
  }
  let turn_id = self.next_id("turn")
  let message_id = self.next_id("msg")
  let generation = self.session_generation(session_id)
  self.active_turns.set(session_id, {
    turn_id: turn_id,
    generation: generation,
    cancelled: false,
    goal_continuation: false,
  })
  self.pending_jobs.push({
    session_id: session_id,
    session_generation: generation,
    turn_id: turn_id,
    message_id: message_id,
    text: text,
    model_id: model_id,
    mode: mode,
    system_text: system_text,
    system_prompt: system_prompt,
    provider: provider,
    request_options: request_options,
    tool_allowlist: meta.tool_allowlist.copy(),
    tool_denylist: meta.tool_denylist.copy(),
    tool_sources: copy_tool_sources(meta.tool_sources),
    attachments: attachments,
    goal_continuation: false,
  })
  let persisted = match self.record_job_terminal(
    turn_id,
    None,
    session_id,
    "turn",
    "queued",
    None,
  ) {
    @session.JobRecordRecorded => true
    _ => false
  }
  if !persisted {
    let mut pending_index = 0
    while pending_index < self.pending_jobs.length() {
      if self.pending_jobs[pending_index].turn_id == turn_id {
        let _ = self.pending_jobs.remove(pending_index)
        break
      }
      pending_index = pending_index + 1
    }
    match self.active_turns.get(session_id) {
      Some(active) =>
        if active.turn_id == turn_id {
          self.active_turns.remove(session_id)
        }
      None => ()
    }
    match rewrite_original {
      Some(source) =>
        if !self.store.replace_events(session_id, source) {
          return error_response(
            id,
            err_internal_error,
            "internal_error: failed to persist turn job and restore history",
            make_object([
              ("component", Json::string("turn")),
              ("sessionId", Json::string(session_id)),
            ]),
          )
        }
      None => ()
    }
    return error_response(
      id,
      err_internal_error,
      "internal_error: failed to persist turn job",
      make_object([
        ("component", Json::string("turn")),
        ("sessionId", Json::string(session_id)),
      ]),
    )
  }
  match rewrite_original {
    Some(source) =>
      self.discard_stale_pending_notifications(
        session_id,
        history_kept_seq(source, rewrite_index),
      )
    None => ()
  }
  self.queue_hook_audits(session_id, None, hook_outcome.audits)
  success_response(
    id,
    make_object([
      ("turnId", Json::string(turn_id)),
      ("sessionId", Json::string(session_id)),
      ("accepted", Json::boolean(true)),
    ]),
  )
}

async fn Server::handle_turn_start(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  match read_session_id_param(params, id) {
    Some(response) => return response
    None => ()
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  self.store.ensure_loaded()
  if !self.store.exists(session_id) {
    return session_not_found_response(id, session_id)
  }
  let text = match params.get("input") {
    Some(Object(input)) =>
      match input.get("text") {
        Some(String(value)) => value
        _ =>
          return invalid_params_response(
            id,
            "input",
            "expected input.text string",
            "invalid_params: input.text must be a string",
          )
      }
    _ =>
      return invalid_params_response(
        id,
        "input",
        "expected input object",
        "invalid_params: input must be an object",
      )
  }
  let mut attachments : Array[@session.Attachment] = []
  match params.get("input") {
    Some(Object(input)) =>
      match input.get("attachments") {
        Some(Array(items)) =>
          match self.validate_attachments(id, items, "input") {
            (parsed, None) => attachments = parsed
            (_, Some(response)) => return response
          }
        Some(_) =>
          return invalid_params_response(
            id,
            "input",
            "attachments must be an array",
            "invalid_params: input.attachments must be an array",
          )
        None => ()
      }
    _ => ()
  }
  let meta = match self.store.get_meta(session_id) {
    Some(value) => value
    None => return session_not_found_response(id, session_id)
  }
  self.enqueue_turn(id, session_id, meta, text, params, attachments, None, 0)
}

fn find_turn_start_event(
  events : Array[@session.SessionEvent],
  turn_id : String,
) -> (@session.SessionEvent?, Int) {
  let mut index = 0
  while index < events.length() {
    let event = events[index]
    if event.method_name == "turn/started" {
      match event.data {
        Object(obj) =>
          match obj.get("turnId") {
            Some(String(value)) =>
              if value == turn_id {
                return (Some(event), index)
              }
            _ => ()
          }
        _ => ()
      }
    }
    index = index + 1
  }
  (None, -1)
}

fn event_input_text(event : @session.SessionEvent) -> String {
  match event.data {
    Object(obj) =>
      match obj.get("inputText") {
        Some(String(value)) => value
        _ => ""
      }
    _ => ""
  }
}

fn Server::discard_stale_pending_notifications(
  self : Server,
  session_id : String,
  last_valid_seq : Int,
) -> Unit {
  let kept : Array[Json] = []
  for note in self.pending_notifications {
    let mut drop = false
    match note {
      Object(obj) =>
        match obj.get("params") {
          Some(Object(params)) => {
            let note_session = match params.get("sessionId") {
              Some(String(value)) => value
              _ => ""
            }
            let note_seq = match params.get("seq") {
              Some(Number(value, ..)) => value.to_int64().to_int()
              _ => -1
            }
            if note_session == session_id && note_seq > last_valid_seq {
              drop = true
            }
          }
          _ => ()
        }
      _ => ()
    }
    if !drop {
      kept.push(note)
    }
  }
  self.pending_notifications = kept
}

async fn Server::rewrite_history_before_turn(
  self : Server,
  session_id : String,
  events : Array[@session.SessionEvent],
  target_index : Int,
) -> Bool {
  let prefix : Array[@session.SessionEvent] = []
  let mut index = 0
  while index < events.length() && index < target_index {
    prefix.push(events[index])
    index = index + 1
  }
  self.store.replace_events(session_id, prefix)
}

fn history_kept_seq(
  events : Array[@session.SessionEvent],
  target_index : Int,
) -> Int {
  if target_index <= 0 || events.is_empty() {
    0
  } else {
    let kept = if target_index < events.length() {
      target_index
    } else {
      events.length()
    }
    if kept > 0 {
      events[kept - 1].seq
    } else {
      0
    }
  }
}

fn validate_turn_id_param(
  params : Map[String, Json],
  id : Json,
) -> Json? {
  match params.get("turnId") {
    Some(String(value)) if !value.is_empty() => None
    Some(_) =>
      Some(
        invalid_params_response(
          id,
          "turnId",
          "expected non-empty string",
          "invalid_params: turnId must be a string",
        ),
      )
    None =>
      Some(
        invalid_params_response(
          id,
          "turnId",
          "required",
          "invalid_params: turnId is required",
        ),
      )
  }
}

async fn Server::handle_turn_rewrite(
  self : Server,
  id : Json,
  params : Map[String, Json],
  editing : Bool,
) -> Json {
  match read_session_id_param(params, id) {
    Some(response) => return response
    None => ()
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  self.store.ensure_loaded()
  if !self.store.exists(session_id) {
    return session_not_found_response(id, session_id)
  }
  match self.active_turn_conflict(id, session_id) {
    Some(response) => return response
    None => ()
  }
  match validate_turn_id_param(params, id) {
    Some(response) => return response
    None => ()
  }
  let turn_id = match params.get("turnId") {
    Some(String(value)) => value
    _ => ""
  }
  let mut replacement_text = ""
  if editing {
    replacement_text = match params.get("newText") {
      Some(String(value)) => value
      Some(_) =>
        return invalid_params_response(
          id,
          "newText",
          "expected string",
          "invalid_params: newText must be a string",
        )
      None =>
        return invalid_params_response(
          id,
          "newText",
          "required",
          "invalid_params: newText is required",
        )
    }
    match params.get("attachments") {
      Some(Array(_)) => ()
      Some(_) =>
        return invalid_params_response(
          id,
          "attachments",
          "must be an array",
          "invalid_params: attachments must be an array",
        )
      None => ()
    }
  }
  let replay = match self.store.load(session_id) {
    Some(value) => value
    None => return session_not_found_response(id, session_id)
  }
  let (found, target_index) = find_turn_start_event(replay.events, turn_id)
  let target_event = match found {
    Some(event) => event
    None =>
      return invalid_params_response(
        id,
        "turnId",
        "turn not found",
        "invalid_params: turnId not found",
      )
  }
  let meta = match self.store.get_meta(session_id) {
    Some(value) => value
    None => return session_not_found_response(id, session_id)
  }
  let text = if editing {
    replacement_text
  } else {
    event_input_text(target_event)
  }
  let mut attachments : Array[@session.Attachment] = []
  let mut inherited_attachments = true
  if editing {
    match params.get("attachments") {
      Some(Array(items)) => {
        match self.validate_attachments(id, items, "attachments") {
          (parsed, None) => {
            attachments = parsed
            inherited_attachments = false
          }
          (_, Some(response)) => return response
        }
      }
      Some(_) => ()
      None => ()
    }
  }
  if inherited_attachments {
    attachments = self.attachments_from_event(target_event)
  }
  self.enqueue_turn(
    id,
    session_id,
    meta,
    text,
    params,
    attachments,
    Some(replay.events),
    target_index,
  )
}

async fn Server::handle_turn_retry(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  self.handle_turn_rewrite(id, params, false)
}

async fn Server::handle_turn_edit(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  self.handle_turn_rewrite(id, params, true)
}

async fn Server::handle_turn_interrupt(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  match read_session_id_param(params, id) {
    Some(response) => return response
    None => ()
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  self.store.ensure_loaded()
  if !self.store.exists(session_id) {
    return session_not_found_response(id, session_id)
  }
  let requested_turn_id : String? = match params.get("turnId") {
    Some(String(value)) => Some(value)
    Some(_) =>
      return invalid_params_response(
        id,
        "turnId",
        "expected string",
        "invalid_params: turnId must be a string",
      )
    None => None
  }
  match self.active_turns.get(session_id) {
    Some(active) => {
      let matches = match requested_turn_id {
        Some(value) => value == active.turn_id
        None => true
      }
      if matches {
        match self.cancel_active_turn(
          session_id,
          active.turn_id,
          "turn_interrupted",
        ) {
          JobCancelled =>
            success_response(
              id,
              make_object([("interrupted", Json::boolean(true))]),
            )
          JobCancelPersistFailed =>
            error_response(
              id,
              err_internal_error,
              "internal_error: failed to persist turn interruption",
              make_object([
                ("component", Json::string("turn")),
                ("sessionId", Json::string(session_id)),
                ("turnId", Json::string(active.turn_id)),
              ]),
            )
          _ =>
            success_response(
              id,
              make_object([("interrupted", Json::boolean(false))]),
            )
        }
      } else {
        success_response(id, make_object([("interrupted", Json::boolean(false))]))
      }
    }
    None =>
      success_response(id, make_object([("interrupted", Json::boolean(false))]))
  }
}

async fn Server::dispatch_turn(
  self : Server,
  id : Json,
  method_name : String,
  params : Map[String, Json],
) -> Json? {
  if method_name == "turn/start" {
    return Some(self.handle_turn_start(id, params))
  }
  if method_name == "turn/interrupt" {
    return Some(self.handle_turn_interrupt(id, params))
  }
  if method_name == "turn/retry" {
    return Some(self.handle_turn_retry(id, params))
  }
  if method_name == "turn/edit" {
    return Some(self.handle_turn_edit(id, params))
  }
  None
}
