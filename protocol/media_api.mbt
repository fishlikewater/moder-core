pub(all) enum ImageGenerationTarget {
  Ready(@model.ProviderConfig, @media.ImageGenerationRequest)
  InvalidParams(String, String)
  Unavailable(String, String, String)
}

struct MediaJob {
  provider : @model.ProviderConfig
  state : MediaState
}

struct MediaState {
  job_id : String
  session_id : String
  generation : UInt64
  provider_id : String
  request : @media.ImageGenerationRequest
  mut status : String
  mut cancel_reason : String?
  created_at : UInt64
  mut started_at : UInt64?
  mut completed_at : UInt64?
  mut images : Array[@media.GeneratedImage]
  mut error : @model.ProviderFailure?
}

fn MediaState::model_json(self : MediaState) -> Json {
  make_object([
    ("providerId", Json::string(self.provider_id)),
    ("modelId", Json::string(self.request.model_id)),
  ])
}

fn MediaState::snapshot(self : MediaState) -> Json {
  let entries : Array[(String, Json)] = [
    ("jobId", Json::string(self.job_id)),
    ("sessionId", Json::string(self.session_id)),
    ("kind", Json::string("media")),
    ("status", Json::string(self.status)),
    ("model", self.model_json()),
    ("prompt", Json::string(self.request.prompt)),
    ("count", json_int(self.request.count)),
    ("createdAt", json_uint(self.created_at)),
    ("images", Json::array(self.images.map(image => image.to_json()))),
  ]
  if self.request.size is Some(value) {
    entries.push(("size", Json::string(value)))
  }
  if self.request.quality is Some(value) {
    entries.push(("quality", Json::string(value)))
  }
  if self.started_at is Some(value) {
    entries.push(("startedAt", json_uint(value)))
  }
  if self.completed_at is Some(value) {
    entries.push(("completedAt", json_uint(value)))
  }
  if self.error is Some(failure) {
    let data = provider_error_data(failure)
    data.set("code", Json::string(@media.media_failure_code(failure)))
    data.set("message", Json::string(failure.message))
    entries.push(("error", Json::object(data)))
  }
  make_object(entries)
}

pub fn Server::has_image_models(self : Server) -> Bool {
  !self.image_models.is_empty()
}

fn image_option(
  params : Map[String, Json],
  field : String,
  limit : Int,
) -> Result[String?, String] {
  match params.get(field) {
    None => Ok(None)
    Some(String(value)) if !value.trim().is_empty() && value.char_length() <= limit =>
      Ok(Some(value.trim().to_owned()))
    _ => Err(field + " must be a non-empty string up to " + limit.to_string() + " characters")
  }
}

pub fn Server::image_generation_target(
  self : Server,
  session_id : String,
  params : Map[String, Json],
  model : Json?,
) -> ImageGenerationTarget {
  let prompt = match image_option(params, "prompt", @media.max_prompt_chars) {
    Ok(Some(value)) => value
    Ok(None) => return InvalidParams("prompt", "prompt is required")
    Err(reason) => return InvalidParams("prompt", reason)
  }
  let count = match params.get("count") {
    None => 1
    Some(Number(value, ..)) if value >= 1.0 && value <= @media.max_image_count.to_double() &&
      value == value.to_int().to_double() => value.to_int()
    _ => return InvalidParams("count", "count must be an integer between 1 and 4")
  }
  let size = match image_option(params, "size", @media.max_size_chars) {
    Ok(value) => value
    Err(reason) => return InvalidParams("size", reason)
  }
  let quality = match image_option(params, "quality", @media.max_quality_chars) {
    Ok(value) => value
    Err(reason) => return InvalidParams("quality", reason)
  }
  let choice = match model {
    Some(Object(fields)) => fields
    None => Map([])
    _ => return InvalidParams("model", "model must be an object")
  }
  let meta = match self.store.get_meta(session_id) {
    Some(meta) => meta
    None => return Unavailable("", "", "session is not available")
  }
  let provider_id = match choice.get("providerId") {
    Some(String(value)) if !value.trim().is_empty() => value.trim().to_owned()
    None => meta.provider_id
    _ => return InvalidParams("model.providerId", "providerId must be a non-empty string")
  }
  let explicit = match choice.get("modelId") {
    Some(String(value)) if !value.trim().is_empty() => value.trim().to_owned()
    None => ""
    _ => return InvalidParams("model.modelId", "modelId must be a non-empty string")
  }
  let provider = match self.providers.get(provider_id) {
    Some(provider) => provider
    None => return Unavailable(provider_id, explicit, "image provider is not configured")
  }
  let models = match self.image_models.get(provider_id) {
    Some(models) if !models.is_empty() => models
    _ => return Unavailable(provider_id, explicit, "provider has no imageModels configured")
  }
  let model_id = if !explicit.is_empty() {
    if !models.contains(explicit) {
      return Unavailable(provider_id, explicit, "model is not configured in imageModels")
    }
    explicit
  } else if provider_id == meta.provider_id && models.contains(meta.model_id) {
    meta.model_id
  } else {
    models[0]
  }
  Ready(provider, { model_id, prompt, count, size, quality })
}

async fn Server::handle_media_generate(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  if read_session_id_param(params, id) is Some(response) {
    return response
  }
  let session_id = match params.get("sessionId") {
    Some(String(value)) => value
    _ => ""
  }
  self.store.ensure_loaded()
  if !self.store.exists(session_id) {
    return session_not_found_response(id, session_id)
  }
  let (provider, request) = match self.image_generation_target(session_id, params, params.get("model")) {
    Ready(provider, request) => (provider, request)
    InvalidParams(field, reason) =>
      return invalid_params_response(id, field, reason, "invalid_params: " + reason)
    Unavailable(provider_id, model_id, reason) =>
      return error_response(
        id, err_model_config_invalid, "model_config_invalid: " + reason,
        make_object([
          ("providerId", Json::string(provider_id)),
          ("modelId", Json::string(model_id)),
        ]),
      )
  }
  let job_id = self.next_id("media")
  let state : MediaState = {
    job_id,
    session_id,
    generation: self.session_generation(session_id),
    provider_id: provider.id,
    request,
    status: "queued",
    cancel_reason: None,
    created_at: @env.now(),
    started_at: None,
    completed_at: None,
    images: [],
    error: None,
  }
  match self.store.record_job_snapshot(state.snapshot(), None) {
    @session.JobRecordRecorded => {
      self.media_jobs.set(job_id, state)
      self.pending_media_jobs.push({ provider, state })
      success_response(id, make_object([
        ("accepted", Json::boolean(true)),
        ("jobId", Json::string(job_id)),
        ("sessionId", Json::string(session_id)),
        ("model", state.model_json()),
        ("status", Json::string(state.status)),
      ]))
    }
    _ =>
      error_response(
        id,
        err_internal_error,
        "internal_error: failed to persist media job",
        make_object([
          ("component", Json::string("media")),
          ("jobId", Json::string(job_id)),
        ]),
      )
  }
}

pub fn Server::cancel_media_job(
  self : Server,
  job_id : String,
  reason : String,
) -> Bool {
  match self.media_jobs.get(job_id) {
    Some(state) if state.completed_at is None => {
      if state.cancel_reason is None {
        state.cancel_reason = Some(reason)
      }
      true
    }
    _ => false
  }
}

async fn Server::cancel_media_job_persisted(
  self : Server,
  job_id : String,
  reason : String,
) -> JobCancelOutcome {
  match self.media_jobs.get(job_id) {
    Some(state) if state.completed_at is None => {
      match self.record_job_terminal(
        job_id,
        None,
        state.session_id,
        "media",
        "cancelled",
        Some(reason),
      ) {
        @session.JobRecordRecorded => {
          if state.cancel_reason is None {
            state.cancel_reason = Some(reason)
          }
          JobCancelled
        }
        @session.JobRecordAlreadyTerminal => JobCancelAlreadyTerminal
        @session.JobRecordFailed => JobCancelPersistFailed
      }
    }
    _ => JobCancelNotFound
  }
}

fn Server::cancel_media_jobs_for_session(self : Server, session_id : String) -> Unit {
  for _, state in self.media_jobs {
    if state.session_id == session_id && state.completed_at is None {
      state.cancel_reason = Some("session_deleted")
    }
  }
}

fn MediaState::cancel_failure(self : MediaState) -> @model.ProviderFailure {
  let message = match self.cancel_reason {
    Some("session_deleted") => "会话已删除，图片生成已取消。"
    Some("shutdown") => "服务正在关闭，图片生成已取消。"
    _ => "图片生成已取消。"
  }
  @media.media_failure(message, "cancelled")
}

async fn Server::finish_media_job(
  self : Server,
  state : MediaState,
  outcome : @media.ImageGenerationOutcome,
) -> Unit {
  match outcome {
    Ok(images) => {
      state.images = images
      state.status = "completed"
    }
    Failed(failure) => {
      state.error = Some(failure)
      state.status = "failed"
    }
    Cancelled => {
      state.error = Some(state.cancel_failure())
      state.status = "cancelled"
    }
  }
  state.completed_at = Some(@env.now())
  state.cancel_reason = None
  let _ = self.store.record_job_snapshot_best_effort(state.snapshot(), None)
  self.completed_media_ids.push(state.job_id)
  if self.completed_media_ids.length() > 256 {
    self.media_jobs.remove(self.completed_media_ids.remove(0))
  }
  self.emit_event(state.session_id, state.generation, "media/completed", state.snapshot())
}

pub async fn Server::complete_media_job(self : Server, job : MediaJob) -> Unit {
  let state = job.state
  if state.status != "queued" {
    return
  }
  let is_cancelled = () => state.cancel_reason is Some(_) ||
    !self.is_generation_current(state.session_id, state.generation) || self.is_shutdown_requested()
  if is_cancelled() {
    self.finish_media_job(state, Cancelled)
    return
  }
  state.status = "running"
  state.started_at = Some(@env.now())
  let started = match self.store.record_job_snapshot(state.snapshot(), None) {
    @session.JobRecordRecorded => true
    _ => false
  }
  let outcome = if !started {
    @media.ImageGenerationOutcome::Failed(
      @media.media_failure(
        "内部错误：无法保存媒体任务启动状态，请重试。",
        "internal_error",
      ),
    )
  } else {
    self.emit_event(
      state.session_id,
      state.generation,
      "media/started",
      state.snapshot(),
    )
    @media.generate_image(
      job.provider,
      state.request,
      self.session_directory(state.session_id),
      state.job_id,
      is_cancelled,
    )
  }
  self.finish_media_job(state, outcome)
}

async fn Server::dispatch_media(
  self : Server,
  id : Json,
  method_name : String,
  params : Map[String, Json],
) -> Json? {
  if method_name == "media/capabilities" {
    if params.length() > 0 {
      return Some(invalid_params_response(
        id,
        "params",
        "expected empty object",
        "invalid_params: media/capabilities does not accept parameters",
      ))
    }
    let image_supported = self.has_image_models()
    let image_kind_entries : Array[(String, Json)] = [
      ("kind", Json::string("image_generation")),
      ("supported", Json::boolean(image_supported)),
      ("method", Json::string("media/generate")),
    ]
    if !image_supported {
      image_kind_entries.push(("reason", Json::string("provider_not_configured")))
    }
    return Some(success_response(id, make_object([
      (
        "kinds",
        Json::array([
          make_object(image_kind_entries),
          make_object([
            ("kind", Json::string("image_edit")),
            ("supported", Json::boolean(false)),
            ("method", Json::string("media/edit")),
            ("reason", Json::string("provider_contract_unavailable")),
          ]),
          make_object([
            ("kind", Json::string("image_variation")),
            ("supported", Json::boolean(false)),
            ("method", Json::string("media/variation")),
            ("reason", Json::string("provider_contract_unavailable")),
          ]),
          make_object([
            ("kind", Json::string("video_generation")),
            ("supported", Json::boolean(false)),
            ("method", Json::string("media/video")),
            ("reason", Json::string("provider_contract_unavailable")),
          ]),
        ]),
      ),
    ])))
  }
  if method_name == "media/edit" ||
    method_name == "media/variation" ||
    method_name == "media/video" {
    let kind = if method_name == "media/edit" {
      "image_edit"
    } else if method_name == "media/variation" {
      "image_variation"
    } else {
      "video_generation"
    }
    return Some(error_response(
      id,
      err_unsupported_capability,
      "unsupported_capability: " + kind + " is not available from the configured providers",
      make_object([
        ("capability", Json::string("media." + kind)),
        ("reason", Json::string("provider_contract_unavailable")),
      ]),
    ))
  }
  if method_name == "media/generate" {
    return Some(self.handle_media_generate(id, params))
  }
  if method_name != "media/status" && method_name != "media/cancel" {
    return None
  }
  let job_id = match params.get("jobId") {
    Some(String(value)) if !value.trim().is_empty() => value.trim().to_owned()
    _ => return Some(invalid_params_response(
      id, "jobId", "expected non-empty string", "invalid_params: jobId must be a non-empty string",
    ))
  }
  let state = match self.media_jobs.get(job_id) {
    Some(state) => state
    None => return Some(error_response(
      id, err_media_job_not_found, "media_job_not_found: " + job_id,
      make_object([("jobId", Json::string(job_id))]),
    ))
  }
  if method_name == "media/status" {
    return Some(success_response(id, state.snapshot()))
  }
  let reason = match params.get("reason") {
    None => "cancelled_by_client"
    Some(String(value)) if !value.trim().is_empty() => value.trim().to_owned()
    _ => return Some(invalid_params_response(
      id, "reason", "expected non-empty string", "invalid_params: reason must be a non-empty string",
    ))
  }
  let status_before_cancel = state.status
  match self.cancel_media_job_persisted(job_id, reason) {
    JobCancelled =>
      Some(success_response(id, make_object([
        ("jobId", Json::string(job_id)),
        ("cancelled", Json::boolean(true)),
        ("status", Json::string(status_before_cancel)),
      ])))
    JobCancelPersistFailed =>
      Some(error_response(
        id,
        err_internal_error,
        "internal_error: failed to persist media cancellation",
        make_object([
          ("component", Json::string("media")),
          ("jobId", Json::string(job_id)),
        ]),
      ))
    JobCancelAlreadyTerminal =>
      Some(success_response(id, make_object([
        ("jobId", Json::string(job_id)),
        ("cancelled", Json::boolean(false)),
        ("status", Json::string(status_before_cancel)),
      ])))
    JobCancelNotFound =>
      Some(success_response(id, make_object([
        ("jobId", Json::string(job_id)),
        ("cancelled", Json::boolean(false)),
        ("status", Json::string(status_before_cancel)),
      ])))
  }
}
