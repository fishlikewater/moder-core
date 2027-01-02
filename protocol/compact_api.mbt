pub(all) struct CompactJob {
  request_id : Json
  request_key : String
  job_id : String
  session_id : String
  generation : UInt64
  history_revision : Int
  provider : @model.ProviderConfig
  model_id : String
  prompt : String
  dropped_before : Int
  mut cancelled : Bool
}

fn compact_request_key(id : Json) -> String {
  match id {
    String(value) => "s:" + value
    Number(value, ..) => "n:" + value.to_int64().to_string()
    _ => "j:" + id.stringify()
  }
}

fn compact_output_limit(provider : @model.ProviderConfig, model_id : String) -> Int {
  match provider.find_model(model_id) {
    Some(model) if model.max_output > 0 && model.max_output < 1024 => model.max_output
    _ => 1024
  }
}

fn compact_token_limits(provider : @model.ProviderConfig, model_id : String) -> (Int, Int) {
  match provider.find_model(model_id) {
    Some(model) if model.context_window > 0 => {
      let available = model.context_window - compact_output_limit(provider, model_id)
      let prompt = if available > 128 { available - 128 } else { 0 }
      (if available > 0 { available * 60 / 100 } else { 0 }, prompt)
    }
    _ => (4096, 8192)
  }
}

fn compact_output_options(provider : @model.ProviderConfig, model_id : String) -> Json {
  let limit = compact_output_limit(provider, model_id)
  make_object([("maxOutputTokens", json_int(limit))])
}

fn compact_messages_tokens(
  provider : @model.ProviderConfig,
  model_id : String,
  messages : Array[Json],
) -> Int {
  let fallback_model : @model.ProviderModel = {
    id: model_id,
    context_window: 0,
    max_output: 0,
    capabilities: [],
    token_counter: "generic-v1",
    token_counter_explicit: false,
  }
  let model = match provider.find_model(model_id) {
    Some(value) => value
    None => fallback_model
  }
  @context.estimate_context_for_provider(
    provider.kind,
    "",
    messages,
    [],
    model,
  ).estimated_prompt_tokens
}

async fn Server::append_compaction_summary(
  self : Server,
  session_id : String,
  generation : UInt64,
  revision : Int,
  summary : String,
  cutoff : Int,
  automatic : Bool,
) -> @session.SessionEvent? {
  if summary.is_empty() || !self.is_generation_current(session_id, generation) ||
    self.store.history_revision(session_id) != revision { return None }
  let replay = match self.store.load(session_id) {
    Some(value) => value
    None => return None
  }
  if @context.latest_summary(replay.events) is Some((_, previous)) && cutoff <= previous {
    return None
  }
  let context = match self.providers.get(replay.meta.provider_id) {
    Some(provider) =>
      match provider.find_model(replay.meta.model_id) {
        Some(model) =>
          Some(
            post_compaction_budget(
              provider.kind,
              provider.id,
              model,
              self.store.latest_context(session_id),
              replay.events,
              summary,
              cutoff,
            ),
          )
        None => None
      }
    None => None
  }
  let entries : Array[(String, Json)] = [
    ("summary", Json::string(summary)),
    ("droppedBeforeSeq", json_int(cutoff)),
    ("automatic", Json::boolean(automatic)),
  ]
  match context {
    Some(value) => entries.push(("context", value))
    None => ()
  }
  self.store.append_event(
    session_id,
    "summary",
    make_object(entries),
  )
}

pub async fn Server::handle_session_compact(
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
  let replay = match self.store.load(session_id) {
    Some(value) => value
    None => return session_not_found_response(id, session_id)
  }
  match self.active_turn_conflict(id, session_id) {
    Some(response) => return response
    None => ()
  }
  let meta = match self.store.get_meta(session_id) {
    Some(value) => value
    None => return session_not_found_response(id, session_id)
  }
  let provider = match self.providers.get(meta.provider_id) {
    Some(value) => value
    None =>
      return model_config_invalid_response(
        id,
        meta.provider_id,
        meta.model_id,
        "model_config_invalid: provider " + meta.provider_id + " is not configured",
      )
  }
  let _ = match provider.find_model(meta.model_id) {
    Some(value) => value
    None =>
      return model_config_invalid_response(
        id,
        meta.provider_id,
        meta.model_id,
        "model_config_invalid: model " + meta.model_id + " is not configured",
      )
  }
  let events = replay.events
  let (target, prompt_limit) = compact_token_limits(provider, meta.model_id)
  let (prompt, dropped_before) = match @context.plan_compaction(events, target, prompt_limit, true) {
    Some(plan) => plan
    None => {
      if @context.latest_summary(events) is None &&
        !events.iter().any(event => event.method_name == "turn/started") {
        let (legacy_prompt, cutoff) = @context.compact_prompt(events, 0)
        if prompt_limit <= 0 || @context.estimate_tokens(legacy_prompt) > prompt_limit {
          return success_response(id, make_object([("compacted", Json::boolean(false))]))
        }
        (legacy_prompt, cutoff)
      } else {
        return success_response(id, make_object([("compacted", Json::boolean(false))]))
      }
    }
  }
  let request_key = compact_request_key(id)
  let generation = self.session_generation(session_id)
  let job_id = self.next_id("compact")
  let job : CompactJob = {
    request_id: id,
    request_key: request_key,
    job_id: job_id,
    session_id: session_id,
    generation: generation,
    history_revision: self.store.history_revision(session_id),
    provider: provider,
    model_id: meta.model_id,
    prompt: prompt,
    dropped_before: dropped_before,
    cancelled: false,
  }
  match self.record_job_terminal(
    job.job_id,
    Some(request_key),
    session_id,
    "compact",
    "queued",
    None,
  ) {
    @session.JobRecordRecorded => {
      self.active_compacts.set(session_id, job)
      self.compact_requests.set(request_key, job)
      self.pending_compact_jobs.push(job)
      let _ = self.run_lifecycle_hook(
        session_id,
        generation,
        "CompactionStart",
        None,
        None,
        None,
        fn() { false },
      )
      self.defer_response = true
      Json::null()
    }
    _ =>
      error_response(
        id,
        err_internal_error,
        "internal_error: failed to persist compact job",
        make_object([
          ("component", Json::string("compact")),
          ("sessionId", Json::string(session_id)),
        ]),
      )
  }
}

pub async fn Server::compact_for_turn(
  self : Server,
  session_id : String,
  generation : UInt64,
  provider : @model.ProviderConfig,
  model_id : String,
  target_tokens : Int,
  force : Bool,
  is_cancelled : () -> Bool,
) -> (Bool, @session.Usage, Bool) {
  let empty_usage = @session.Usage::zero()
  let _ = self.run_lifecycle_hook(
    session_id,
    generation,
    "CompactionStart",
    None,
    None,
    None,
    is_cancelled,
  )
  let replay = match self.store.load(session_id) {
    Some(value) => value
    None => {
      let _ = self.run_lifecycle_hook(
        session_id,
        generation,
        "CompactionEnd",
        None,
        Some("automatic compaction session missing"),
        None,
        is_cancelled,
      )
      return (false, empty_usage, false)
    }
  }
  let (_, prompt_limit) = compact_token_limits(provider, model_id)
  let revision = self.store.history_revision(session_id)
  let (prompt, dropped_before) = match @context.plan_compaction(replay.events, target_tokens, prompt_limit, force) {
    Some(plan) => plan
    None => return (false, empty_usage, true)
  }
  let outcome = try {
    self.stream_compaction(session_id, provider, model_id, prompt, is_cancelled)
  } catch {
    _ => @model.ModelOutcome::Failed(@model.ProviderFailure::network())
  }
  match outcome {
    @model.ModelOutcome::Ok(result) => {
      let summary = result.text.trim().to_owned()
      let proposed = replay.events.copy()
      proposed.push({
        seq: replay.last_seq + 1, ts: @env.now(), session_id,
        method_name: "summary",
        data: make_object([("summary", Json::string(summary)), ("droppedBeforeSeq", json_int(dropped_before))]),
      })
      let before = compact_messages_tokens(
        provider,
        model_id,
        @context.build_messages(replay.events, ""),
      )
      let after = compact_messages_tokens(
        provider,
        model_id,
        @context.build_messages(proposed, ""),
      )
      if summary.is_empty() || is_cancelled() || after >= before {
        let _ = self.run_lifecycle_hook(
          session_id,
          generation,
          "CompactionEnd",
          None,
          Some("automatic compaction returned an empty summary"),
          None,
          is_cancelled,
        )
        (false, compact_result_usage(result), result.usage_complete)
      } else {
        self.output_lock.acquire()
        let saved = if is_cancelled() { None } else {
          self.append_compaction_summary(session_id, generation, revision, summary, dropped_before, true)
        }
        self.publish_event(saved)
        self.output_lock.release()
        let _ = self.run_lifecycle_hook(
          session_id,
          generation,
          "CompactionEnd",
          None,
          None,
          None,
          is_cancelled,
        )
        (
          saved is Some(_),
          compact_result_usage(result),
          result.usage_complete,
        )
      }
    }
    @model.ModelOutcome::FailedWithUsage(_, usage) => {
      let _ = self.run_lifecycle_hook(
        session_id,
        generation,
        "CompactionEnd",
        None,
        Some("automatic compaction failed"),
        None,
        is_cancelled,
      )
      (
        false,
        compact_provider_usage(usage),
        usage.complete,
      )
    }
    @model.ModelOutcome::CancelledWithUsage(usage) => {
      let _ = self.run_lifecycle_hook(
        session_id,
        generation,
        "CompactionEnd",
        None,
        Some("automatic compaction cancelled"),
        None,
        is_cancelled,
      )
      (false, compact_provider_usage(usage), usage.complete)
    }
    _ => {
      let _ = self.run_lifecycle_hook(
        session_id,
        generation,
        "CompactionEnd",
        None,
        Some("automatic compaction failed"),
        None,
        is_cancelled,
      )
      (false, empty_usage, false)
    }
  }
}

fn Server::compact_cancelled_data() -> Json {
  make_object([("reason", Json::string("compaction_cancelled"))])
}

fn compact_result_usage(result : @model.StreamResult) -> @session.Usage {
  {
    input_tokens: result.input_tokens,
    output_tokens: result.output_tokens,
    cache_read_tokens: result.cache_read_tokens,
    cache_write_tokens: result.cache_write_tokens,
  }
}

fn compact_provider_usage(usage : @model.ProviderUsage) -> @session.Usage {
  {
    input_tokens: usage.input_tokens,
    output_tokens: usage.output_tokens,
    cache_read_tokens: usage.cache_read_tokens,
    cache_write_tokens: usage.cache_write_tokens,
  }
}

fn compact_outcome_usage(outcome : @model.ModelOutcome) -> (@session.Usage, Bool) {
  match outcome {
    @model.ModelOutcome::Ok(result) =>
      (compact_result_usage(result), result.usage_complete)
    @model.ModelOutcome::CancelledWithUsage(usage) =>
      (compact_provider_usage(usage), usage.complete)
    @model.ModelOutcome::FailedWithUsage(_, usage) =>
      (compact_provider_usage(usage), usage.complete)
    _ => (@session.Usage::zero(), false)
  }
}

pub async fn Server::complete_compact_job(
  self : Server,
  job : CompactJob,
) -> Json {
  let session_id = job.session_id
  let mut started = false
  let mut persist_failed = false
  match self.record_job_terminal(
    job.job_id,
    Some(job.request_key),
    session_id,
    "compact",
    "running",
    None,
  ) {
    @session.JobRecordRecorded => started = true
    @session.JobRecordFailed => persist_failed = true
    @session.JobRecordAlreadyTerminal => ()
  }
  let is_cancelled = () =>
    job.cancelled ||
    !self.is_generation_current(session_id, job.generation) ||
    self.is_shutdown_requested()
  let outcome = if !started {
    @model.ModelOutcome::Failed(@model.ProviderFailure::network())
  } else {
    try {
      self.stream_compaction(session_id, job.provider, job.model_id, job.prompt, is_cancelled)
    } catch {
      _ => @model.ModelOutcome::Failed(@model.ProviderFailure::network())
    }
  }
  self.output_lock.acquire()
  let (compact_usage, compact_usage_complete) = compact_outcome_usage(outcome)
  let notifications : Array[Json] = []
  if started && self.store.exists(session_id) && self.is_generation_current(session_id, job.generation) {
    let session_usage = self.store.usage(session_id).add(compact_usage)
    match self.store.append_event(
      session_id,
      "usage/updated",
      make_object([
        ("usage", session_usage.to_json()),
        ("turnUsage", compact_usage.to_json()),
        ("usageComplete", Json::boolean(compact_usage_complete)),
      ]),
    ) {
      Some(event) => notifications.push(event_notification_json(event))
      None => ()
    }
  }
  let response = if persist_failed {
    error_response(
      job.request_id,
      err_internal_error,
      "internal_error: failed to persist compact running state",
      make_object([
        ("component", Json::string("compact")),
        ("sessionId", Json::string(session_id)),
      ]),
    )
  } else if is_cancelled() {
    if !self.store.exists(session_id) {
      session_not_found_response(job.request_id, session_id)
    } else {
      error_response(
        job.request_id,
        err_cancelled,
        "cancelled: compaction cancelled",
        Server::compact_cancelled_data(),
      )
    }
  } else if !started {
    error_response(
      job.request_id,
      err_internal_error,
      "internal_error: compact job is already terminal",
      make_object([
        ("component", Json::string("compact")),
        ("sessionId", Json::string(session_id)),
      ]),
    )
  } else {
    match outcome {
      @model.ModelOutcome::Ok(result) => {
        let summary = result.text.trim().to_owned()
        let summary_event = self.append_compaction_summary(
          session_id,
          job.generation,
          job.history_revision,
          summary,
          job.dropped_before,
          false,
        )
        match summary_event {
          Some(event) => {
            notifications.push(event_notification_json(event))
            match self.store.append_session_updated(session_id) {
              Some(updated) => notifications.push(event_notification_json(updated))
              None => ()
            }
            let result_entries : Array[(String, Json)] = [
              ("compacted", Json::boolean(true)),
              ("summarySeq", json_int(event.seq)),
              ("droppedBeforeSeq", json_int(job.dropped_before)),
            ]
            match event.data {
              Object(fields) =>
                match fields.get("context") {
                  Some(Object(_) as context) =>
                    result_entries.push(("context", context))
                  _ => ()
                }
              _ => ()
            }
            success_response(job.request_id, make_object(result_entries))
          }
          None => error_response(
            job.request_id,
            err_internal_error,
            "compaction_not_committed: summary was empty, stale or could not be persisted",
            make_object([("component", Json::string("compact"))]),
          )
        }
      }
      @model.ModelOutcome::Cancelled | @model.ModelOutcome::CancelledWithUsage(_) =>
        error_response(
          job.request_id,
          err_cancelled,
          "cancelled: compaction cancelled",
          Server::compact_cancelled_data(),
        )
      @model.ModelOutcome::Failed(failure) =>
        error_response(
          job.request_id,
          err_provider_error,
          "provider_error: " + failure.message,
          Json::object(provider_error_data(failure)),
        )
      @model.ModelOutcome::FailedWithUsage(failure, _) =>
        error_response(
          job.request_id,
          err_provider_error,
          "provider_error: " + failure.message,
          Json::object(provider_error_data(failure)),
        )
    }
  }
  let _ = self.record_job_terminal_best_effort(
    job.job_id,
    Some(job.request_key),
    session_id,
    "compact",
    if job.cancelled || !self.is_generation_current(session_id, job.generation) {
      "cancelled"
    } else {
      match response {
        Object(map) =>
          match map.get("error") {
            Some(_) => "failed"
            None => "completed"
          }
        _ => "failed"
      }
    },
    None,
  )
  match self.active_compacts.get(session_id) {
    Some(current) =>
      if current.job_id == job.job_id {
        self.active_compacts.remove(session_id)
      }
    None => ()
  }
  self.compact_requests.remove(job.request_key)
  self.write_sink(response.stringify())
  for notification in notifications {
    self.write_sink(notification.stringify())
  }
  self.output_lock.release()
  let _ = self.run_lifecycle_hook(
    session_id,
    job.generation,
    "CompactionEnd",
    None,
    match response {
      Object(map) =>
        match map.get("error") {
          Some(_) => Some("compaction failed")
          None => None
        }
      _ => None
    },
    None,
    is_cancelled,
  )
  response
}

pub async fn Server::handle_session_rewind_files(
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
  let turn_id = match params.get("turnId") {
    Some(String(value)) =>
      if value.is_empty() {
        return invalid_params_response(
          id,
          "turnId",
          "expected non-empty string",
          "invalid_params: turnId must be a non-empty string",
        )
      } else {
        value
      }
    _ =>
      return invalid_params_response(
        id,
        "turnId",
        "expected string",
        "invalid_params: turnId must be a string",
      )
  }
  if !@tools.is_safe_checkpoint_turn_id(turn_id) {
    return invalid_params_response(
      id,
      "turnId",
      "expected safe turn identifier",
      "invalid_params: turnId contains unsafe path characters",
    )
  }
  let dry_run = match params.get("dryRun") {
    None => false
    Some(True) => true
    Some(False) => false
    Some(_) =>
      return invalid_params_response(
        id,
        "dryRun",
        "expected boolean",
        "invalid_params: dryRun must be a boolean",
      )
  }
  self.store.ensure_loaded()
  if !self.store.exists(session_id) {
    return session_not_found_response(id, session_id)
  }
  if self.active_turns.contains(session_id) {
    return error_response(
      id,
      err_turn_conflict,
      "turn_conflict: session has an active turn",
      make_object([
        ("sessionId", Json::string(session_id)),
        ("reason", Json::string("rewind_turn_active")),
      ]),
    )
  }
  let (turn_event, _) = find_turn_start_event(self.store.events(session_id), turn_id)
  if turn_event is None {
    return invalid_params_response(
      id,
      "turnId",
      "expected turn in session",
      "invalid_params: turnId does not identify a turn in this session",
    )
  }
  let session_dir = self.store.session_dir_path(session_id)
  let result = @tools.rewind_checkpoints(
    session_dir,
    turn_id,
    self.workspace_root,
    dry_run,
  )
  if !dry_run && result.restored.length() > 0 {
    match self.store.append_session_updated(session_id) {
      Some(event) => self.queue_pending_notification(event)
      None => ()
    }
  }
  let restored_json : Array[Json] = []
  for item in result.restored {
    restored_json.push(Json::string(item))
  }
  let failed_json : Array[Json] = []
  for item in result.failed {
    failed_json.push(Json::string(item))
  }
  let conflicts_json : Array[Json] = []
  for item in result.conflicts {
    conflicts_json.push(item.to_json())
  }
  let would_json : Array[Json] = []
  for item in result.would_restore {
    would_json.push(Json::string(item))
  }
  success_response(
    id,
    make_object([
      ("restored", Json::array(restored_json)),
      ("failed", Json::array(failed_json)),
      ("conflicts", Json::array(conflicts_json)),
      ("dryRun", Json::boolean(dry_run)),
      ("wouldRestore", Json::array(would_json)),
      (
        "notRestored",
        Json::array([Json::string("external_side_effects")]),
      ),
    ]),
  )
}
