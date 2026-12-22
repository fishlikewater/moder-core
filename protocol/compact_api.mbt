fn compact_error_provider(
  id : Json,
  status : Int,
  retryable : Bool,
  message : String,
) -> Json {
  error_response(
    id,
    err_provider_error,
    message,
    make_object([
      ("status", json_int(status)),
      ("retryable", Json::boolean(retryable)),
    ]),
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
  let noop : async (String, String) -> Unit = async fn(_channel, _delta) {
    @async.sleep(0)
  }
  let never_cancelled = fn() { false }
  let outcome = try {
    @model.stream_chat(
      provider,
      meta.model_id,
      prompt,
      "You are a concise conversation summarizer.",
      noop,
      never_cancelled,
    )
  } catch {
    _ =>
      @model.ModelOutcome::Failed({
        message: "provider request failed",
        status: 0,
        retryable: true,
      })
  }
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
      let _ = self.append_notified_event(
        session_id,
        "usage/updated",
        make_object([
          ("usage", session_usage.to_json()),
          ("turnUsage", turn_usage.to_json()),
        ]),
      )
      let summary_event = self.append_notified_event(
        session_id,
        "summary",
        make_object([
          ("summary", Json::string(summary)),
          ("droppedBeforeSeq", json_int(dropped_before)),
        ]),
      )
      let summary_seq = match summary_event {
        Some(event) => event.seq
        None => 0
      }
      self.queue_session_updated_compact(session_id)
      success_response(
        id,
        make_object([
          ("compacted", Json::boolean(true)),
          ("summarySeq", json_int(summary_seq)),
          ("droppedBeforeSeq", json_int(dropped_before)),
        ]),
      )
    }
    @model.ModelOutcome::Cancelled =>
      compact_error_provider(
        id,
        0,
        false,
        "provider_error: compaction cancelled",
      )
    @model.ModelOutcome::Failed(failure) =>
      compact_error_provider(
        id,
        failure.status,
        failure.retryable,
        "provider_error: " + failure.message,
      )
  }
}

async fn Server::queue_session_updated_compact(
  self : Server,
  session_id : String,
) -> Unit {
  match self.store.append_session_updated(session_id) {
    Some(event) => self.queue_pending_notification(event)
    None => ()
  }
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
    ]),
  )
}
