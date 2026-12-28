pub(all) struct CompactJob {
  request_id : Json
  request_key : String
  job_id : String
  session_id : String
  generation : UInt64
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
  match provider.find_model(meta.model_id) {
    Some(_) => ()
    None =>
      return model_config_invalid_response(
        id,
        meta.provider_id,
        meta.model_id,
        "model_config_invalid: model " + meta.model_id + " is not configured",
      )
  }
  let events = replay.events
  let (prompt, dropped_before) = @context.compact_prompt(events, 8)
  let request_key = compact_request_key(id)
  let generation = self.session_generation(session_id)
  let job_id = self.next_id("compact")
  let job : CompactJob = {
    request_id: id,
    request_key: request_key,
    job_id: job_id,
    session_id: session_id,
    generation: generation,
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
) -> Bool {
  let _ = self.run_lifecycle_hook(
    session_id,
    generation,
    "CompactionStart",
    None,
    None,
    None,
    fn() { false },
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
        fn() { false },
      )
      return false
    }
  }
  let (prompt, dropped_before) = @context.compact_prompt(replay.events, 8)
  let noop : async (String, String) -> Unit = async fn(_channel, _delta) {
    @async.sleep(0)
  }
  let outcome = try {
    @model.stream_chat(
      provider,
      model_id,
      prompt,
      "You are a concise conversation summarizer.",
      noop,
      fn() { false },
    )
  } catch {
    _ => @model.ModelOutcome::Failed(@model.ProviderFailure::network())
  }
  match outcome {
    @model.ModelOutcome::Ok(result) => {
      let summary = result.text.trim().to_owned()
      if summary.is_empty() {
        let _ = self.run_lifecycle_hook(
          session_id,
          generation,
          "CompactionEnd",
          None,
          Some("automatic compaction returned an empty summary"),
          None,
          fn() { false },
        )
        false
      } else {
        self.emit_event(
          session_id,
          generation,
          "summary",
          make_object([
            ("summary", Json::string(summary)),
            ("droppedBeforeSeq", json_int(dropped_before)),
            ("automatic", Json::boolean(true)),
          ]),
        )
        let _ = self.run_lifecycle_hook(
          session_id,
          generation,
          "CompactionEnd",
          None,
          None,
          None,
          fn() { false },
        )
        true
      }
    }
    _ => {
      let _ = self.run_lifecycle_hook(
        session_id,
        generation,
        "CompactionEnd",
        None,
        Some("automatic compaction failed"),
        None,
        fn() { false },
      )
      false
    }
  }
}

fn Server::compact_cancelled_data() -> Json {
  make_object([("reason", Json::string("compaction_cancelled"))])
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
  let noop : async (String, String) -> Unit = async fn(_channel, _delta) {
    @async.sleep(0)
  }
  let is_cancelled = () =>
    job.cancelled ||
    !self.is_generation_current(session_id, job.generation) ||
    self.is_shutdown_requested()
  let outcome = if !started {
    @model.ModelOutcome::Failed(@model.ProviderFailure::network())
  } else {
    try {
      @model.stream_chat(
        job.provider,
        job.model_id,
        job.prompt,
        "You are a concise conversation summarizer.",
        noop,
        is_cancelled,
      )
    } catch {
      _ => @model.ModelOutcome::Failed(@model.ProviderFailure::network())
    }
  }
  self.output_lock.acquire()
  let notifications : Array[Json] = []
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
  } else if job.cancelled ||
    !self.is_generation_current(session_id, job.generation) {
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
        let turn_usage : @session.Usage = {
          input_tokens: result.input_tokens,
          output_tokens: result.output_tokens,
          cache_read_tokens: result.cache_read_tokens,
          cache_write_tokens: result.cache_write_tokens,
        }
        let session_usage = self.store.usage(session_id).add(turn_usage)
        match self.store.append_event(
          session_id,
          "usage/updated",
          make_object([
            ("usage", session_usage.to_json()),
            ("turnUsage", turn_usage.to_json()),
          ]),
        ) {
          Some(event) => notifications.push(event_notification_json(event))
          None => ()
        }
        let summary_event = self.store.append_event(
          session_id,
          "summary",
          make_object([
            ("summary", Json::string(summary)),
            ("droppedBeforeSeq", json_int(job.dropped_before)),
          ]),
        )
        let summary_seq = match summary_event {
          Some(event) => {
            notifications.push(event_notification_json(event))
            event.seq
          }
          None => 0
        }
        match self.store.append_session_updated(session_id) {
          Some(event) => notifications.push(event_notification_json(event))
          None => ()
        }
        success_response(
          job.request_id,
          make_object([
            ("compacted", Json::boolean(true)),
            ("summarySeq", json_int(summary_seq)),
            ("droppedBeforeSeq", json_int(job.dropped_before)),
          ]),
        )
      }
      @model.ModelOutcome::Cancelled =>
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
  self.store.ensure_loaded()
  if !self.store.exists(session_id) {
    return session_not_found_response(id, session_id)
  }
  let session_dir = self.store.session_dir_path(session_id)
  let (restored, failed) = @tools.restore_checkpoints(
    session_dir,
    turn_id,
    self.workspace_root,
  )
  match self.store.append_session_updated(session_id) {
    Some(event) => self.queue_pending_notification(event)
    None => ()
  }
  let restored_json : Array[Json] = []
  for item in restored {
    restored_json.push(Json::string(item))
  }
  let failed_json : Array[Json] = []
  for item in failed {
    failed_json.push(Json::string(item))
  }
  success_response(
    id,
    make_object([
      ("restored", Json::array(restored_json)),
      ("failed", Json::array(failed_json)),
      (
        "notRestored",
        Json::array([Json::string("external_side_effects")]),
      ),
    ]),
  )
}
