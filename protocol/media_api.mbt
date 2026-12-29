pub(all) enum ImageGenerationTarget {
  Ready(
    @model.ProviderConfig,
    @media.MediaProviderAdapter,
    @media.MediaProviderCapability,
    @media.MediaRequest,
  )
  InvalidParams(String, String)
  Unavailable(String, String, String)
}

struct MediaIdempotencyEntry {
  job_id : String
  fingerprint : String
}

priv struct MediaFieldError {
  field : String
  reason : String
}

priv struct ParsedMediaFields {
  kind : @media.MediaKind
  operation : @media.MediaOperation
  prompt : String
  count : Int
  inputs : Array[@media.MediaInput]
  constraints : @media.MediaConstraints
  idempotency_key : String?
  provider_options : Map[String, Json]
}

priv enum MediaRequestTarget {
  TargetReady(
    @model.ProviderConfig,
    @model.MediaModelCapability,
    @media.MediaProviderCapability,
    @media.MediaRequest,
  )
  TargetInvalid(String, String)
  TargetModelConfig(String, String, String)
  TargetUnsupported(String, String)
}

priv struct MediaCancelDecision {
  outcome : String
  status : String
  mode : String
  accepted : Bool
  reason : String?
}

priv enum MediaJobOutcome {
  JobCompleted(Array[@media.GeneratedImage])
  JobFailed(@model.ProviderFailure)
  JobCancelled
  JobExpired
}

struct MediaJob {
  state : MediaState
}

struct MediaState {
  job_id : String
  session_id : String
  generation : UInt64
  provider : @model.ProviderConfig
  provider_id : String
  capability : @media.MediaProviderCapability
  adapter : @media.MediaProviderAdapter
  request : @media.MediaRequest
  mut status : String
  mut cancel_reason : String?
  created_at : UInt64
  mut started_at : UInt64?
  mut completed_at : UInt64?
  mut images : Array[@media.GeneratedImage]
  mut artifacts : Array[@media.GeneratedImage]
  mut provider_handle : @media.MediaProviderHandle?
  mut progress : @media.MediaProgress?
  request_digest : String?
  mut cancel_sent : Bool
  mut error : @model.ProviderFailure?
  mut next_poll_at : UInt64?
  mut transition_pending : Bool
}

async fn wait_media_transition(state : MediaState) -> Unit {
  while state.transition_pending {
    @async.sleep(1)
  }
}

fn schedule_media_poll_after(state : MediaState, delay_ms : Int) -> Unit {
  state.next_poll_at = Some(@env.now() + delay_ms.to_uint64())
}

fn media_operations_include(
  operations : Array[@media.MediaOperation],
  operation : @media.MediaOperation,
) -> Bool {
  for candidate in operations {
    if candidate.wire_name() == operation.wire_name() {
      return true
    }
  }
  false
}

fn media_state_failure(
  message : String,
  category : String,
  retryable? : Bool = false,
  status? : Int = 0,
) -> @model.ProviderFailure {
  @media.media_failure(message, category, retryable~, status~)
}

fn sanitize_media_cancel_reason(
  reason : String,
  provider : @model.ProviderConfig,
) -> String {
  let cleaned = @model.sanitize_provider_text(reason, provider).trim().to_owned()
  let builder = StringBuilder()
  let mut count = 0
  for ch in cleaned.iter() {
    if count == 128 {
      break
    }
    builder.write_char(ch)
    count += 1
  }
  let result = builder.to_string()
  if result.is_empty() { "cancelled_by_client" } else { result }
}

fn MediaState::model_json(self : MediaState) -> Json {
  make_object([
    ("providerId", Json::string(self.provider_id)),
    ("modelId", Json::string(self.request.model_id)),
  ])
}

fn MediaState::snapshot_with(
  self : MediaState,
  status : String,
  error : @model.ProviderFailure?,
  completed_at : UInt64?,
) -> Json {
  let entries : Array[(String, Json)] = [
    ("jobId", Json::string(self.job_id)),
    ("sessionId", Json::string(self.session_id)),
    ("kind", Json::string("media")),
    ("status", Json::string(status)),
    ("model", self.model_json()),
    ("prompt", Json::string(self.request.prompt)),
    ("count", json_int(self.request.count)),
    ("createdAt", json_uint(self.created_at)),
    (
      "images",
      Json::array(self.images.map(image => image.to_json())),
    ),
    (
      "artifacts",
      Json::array(self.artifacts.map(artifact => artifact.to_json())),
    ),
    ("mediaKind", Json::string(self.request.kind.wire_name())),
    (
      "operation",
      Json::string(self.request.operation.wire_name()),
    ),
    ("cancelMode", Json::string(self.capability.cancel_mode)),
  ]
  if self.request.constraints.size is Some(value) {
    entries.push(("size", Json::string(value)))
  }
  if self.request.constraints.quality is Some(value) {
    entries.push(("quality", Json::string(value)))
  }
  if self.request.constraints.aspect_ratio is Some(value) {
    entries.push(("aspectRatio", Json::string(value)))
  }
  if self.request.constraints.duration_seconds is Some(value) {
    entries.push(("durationSeconds", json_int(value)))
  }
  if !self.request.inputs.is_empty() {
    entries.push((
      "inputs",
      Json::array(self.request.inputs.map(input => input.to_json())),
    ))
  }
  if self.request.idempotency_key is Some(value) {
    entries.push(("idempotencyKey", Json::string(value)))
  }
  if self.started_at is Some(value) {
    entries.push(("startedAt", json_uint(value)))
  }
  if completed_at is Some(value) {
    entries.push(("completedAt", json_uint(value)))
  }
  if self.provider_handle is Some(value) {
    entries.push(("providerHandle", value.to_json()))
  }
  if self.progress is Some(value) {
    entries.push(("progress", value.to_json()))
  }
  if self.request_digest is Some(value) {
    entries.push(("requestDigest", Json::string(value)))
  }
  if error is Some(failure) {
    let safe = @model.sanitize_provider_failure(failure, self.provider)
    let data = provider_error_data(safe)
    data.set("code", Json::string(@media.media_failure_code(safe)))
    data.set("message", Json::string(safe.message))
    if safe.category == "cancelled" {
      match self.cancel_reason {
        Some(reason) =>
          data.set(
            "reason",
            Json::string(sanitize_media_cancel_reason(reason, self.provider)),
          )
        None => ()
      }
    }
    entries.push(("error", Json::object(data)))
  }
  make_object(entries)
}

fn MediaState::snapshot(self : MediaState) -> Json {
  self.snapshot_with(self.status, self.error, self.completed_at)
}

fn Server::declared_media_models(
  self : Server,
  provider_id : String,
) -> Array[@model.MediaModelCapability] {
  match self.media_models.get(provider_id) {
    Some(models) => models
    None => []
  }
}

pub fn Server::image_generation_target(
  self : Server,
  session_id : String,
  params : Map[String, Json],
  model : Json?,
) -> ImageGenerationTarget {
  let media_params : Map[String, Json] = Map([])
  for key, value in params {
    match key {
      "prompt"
      | "count"
      | "size"
      | "quality"
      | "constraints"
      | "providerOptions" => media_params.set(key, value)
      "providerId" | "modelId" => ()
      _ => return InvalidParams(key, "unknown parameter: " + key)
    }
  }
  let parsed = match parse_media_fields(
    media_params,
    Some(@media.MediaOperation::ImageGeneration),
  ) {
    Ok(value) => value
    Err(error) => return InvalidParams(error.field, error.reason)
  }
  let choice = match model {
    Some(Object(fields)) => fields
    None => params
    _ => return InvalidParams("model", "model must be an object")
  }
  let model_fields : Map[String, Json] = Map([])
  match choice.get("providerId") {
    Some(value) => model_fields.set("providerId", value)
    None => ()
  }
  match choice.get("modelId") {
    Some(value) => model_fields.set("modelId", value)
    None => ()
  }
  let model_value = if model_fields.is_empty() {
    None
  } else {
    Some(Json::object(model_fields))
  }
  match self.resolve_media_target(session_id, parsed, model_value) {
    TargetReady(provider, _model, capability, request) => {
      let adapter = match self.media_adapters.find(capability.protocol_family) {
        Some(adapter) => adapter
        None =>
          return Unavailable(
            provider.id,
            request.model_id,
            "provider_contract_unavailable",
          )
      }
      Ready(provider, adapter, capability, request)
    }
    TargetInvalid(field, reason) => InvalidParams(field, reason)
    TargetModelConfig(provider_id, model_id, reason) =>
      Unavailable(provider_id, model_id, reason)
    TargetUnsupported(_capability, reason) =>
      Unavailable("", "", reason)
  }
}

fn Server::has_declared_media_operation(
  self : Server,
  kind : @media.MediaKind,
  operation : @media.MediaOperation,
) -> Bool {
  for provider_id, models in self.media_models {
    if self.providers.contains(provider_id) {
      for model in models {
        if model.kinds.contains(kind.wire_name()) &&
          model.operations.contains(operation.wire_name()) {
          return true
        }
      }
    }
  }
  false
}

pub fn Server::has_capability(
  self : Server,
  kind : @media.MediaKind,
  operation : @media.MediaOperation,
) -> Bool {
  for provider_id, models in self.media_models {
    if self.providers.contains(provider_id) {
      for model in models {
        match self.media_adapters.capability_for_model(
          provider_id,
          model,
          kind,
          operation,
        ) {
          @media.MediaCapabilityResolution::Supported(_) => return true
          @media.MediaCapabilityResolution::Unsupported(_) => ()
        }
      }
    }
  }
  false
}

pub fn Server::has_image_models(self : Server) -> Bool {
  self.has_capability(
    @media.MediaKind::Image,
    @media.MediaOperation::ImageGeneration,
  )
}

pub fn Server::media_capabilities(
  self : Server,
) -> Array[@media.MediaProviderCapability] {
  let capabilities : Array[@media.MediaProviderCapability] = []
  for provider_id, models in self.media_models {
    if self.providers.contains(provider_id) {
      for model in models {
        for capability in self.media_adapters.capabilities_for_model(
          provider_id,
          model,
        ) {
          capabilities.push(capability)
        }
      }
    }
  }
  capabilities
}

fn Server::register_media_adapter(
  self : Server,
  adapter : @media.MediaProviderAdapter,
) -> Unit {
  self.media_adapters.register(adapter)
}

pub fn Server::register_media_provider_adapter(
  self : Server,
  adapter : @media.MediaProviderAdapter,
) -> Unit {
  self.register_media_adapter(adapter)
}

fn valid_media_option_key(key : String) -> Bool {
  if key.is_empty() || key.length() > 32 {
    return false
  }
  let mut first = true
  for ch in key.iter() {
    let code = ch.to_int()
    let is_alpha = (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122)
    let is_digit = code >= 48 && code <= 57
    if first {
      if !is_alpha {
        return false
      }
      first = false
    } else if !(is_alpha || is_digit || code == 95) {
      return false
    }
  }
  true
}

fn validate_media_param_keys(
  params : Map[String, Json],
  allowed : Array[String],
) -> Result[Unit, MediaFieldError] {
  for key, _ in params {
    if !allowed.contains(key) {
      return Err({
        field: key,
        reason: "unknown parameter: " + key,
      })
    }
  }
  Ok(())
}

fn parse_media_optional_string(
  params : Map[String, Json],
  field : String,
  limit : Int,
) -> Result[String?, MediaFieldError] {
  match params.get(field) {
    None => Ok(None)
    Some(String(value)) if !value.trim().is_empty() &&
      value.char_length() <= limit => Ok(Some(value.trim().to_owned()))
    _ =>
      Err({
        field,
        reason: field + " must be a non-empty string up to " +
        limit.to_string() +
        " characters",
      })
  }
}

fn parse_media_optional_int(
  params : Map[String, Json],
  field : String,
  minimum : Int,
  maximum : Int,
) -> Result[Int?, MediaFieldError] {
  match params.get(field) {
    None => Ok(None)
    Some(Number(value, ..)) if value >= minimum.to_double() &&
      value <= maximum.to_double() &&
      value == value.to_int().to_double() => Ok(Some(value.to_int()))
    _ =>
      Err({
        field,
        reason: field + " must be an integer between " + minimum.to_string() +
        " and " + maximum.to_string(),
      })
  }
}

fn parse_media_constraints(
  params : Map[String, Json],
  legacy_size : String?,
  legacy_quality : String?,
) -> Result[@media.MediaConstraints, MediaFieldError] {
  let mut size = legacy_size
  let mut quality = legacy_quality
  let mut aspect_ratio : String? = None
  let mut duration_seconds : Int? = None
  match params.get("constraints") {
    None => ()
    Some(Object(fields)) => {
      for key, _ in fields {
        if key != "size" && key != "quality" && key != "aspectRatio" &&
          key != "durationSeconds" {
          return Err({
            field: "constraints." + key,
            reason: "unknown constraints field: " + key,
          })
        }
      }
      match parse_media_optional_string(fields, "size", @media.max_size_chars) {
        Err(error) =>
          return Err({
            field: "constraints." + error.field,
            reason: error.reason,
          })
        Ok(value) =>
          match (legacy_size, value) {
            (Some(left), Some(right)) =>
              if left != right {
                return Err({
                  field: "constraints.size",
                  reason: "constraints.size conflicts with size",
                })
              }
            (None, Some(right)) => size = Some(right)
            _ => ()
          }
      }
      match parse_media_optional_string(fields, "quality", @media.max_quality_chars) {
        Err(error) =>
          return Err({
            field: "constraints." + error.field,
            reason: error.reason,
          })
        Ok(value) =>
          match (legacy_quality, value) {
            (Some(left), Some(right)) =>
              if left != right {
                return Err({
                  field: "constraints.quality",
                  reason: "constraints.quality conflicts with quality",
                })
              }
            (None, Some(right)) => quality = Some(right)
            _ => ()
          }
      }
      match parse_media_optional_string(
        fields,
        "aspectRatio",
        @media.max_aspect_ratio_chars,
      ) {
        Err(error) =>
          return Err({
            field: "constraints." + error.field,
            reason: error.reason,
          })
        Ok(value) => aspect_ratio = value
      }
      match parse_media_optional_int(
        fields,
        "durationSeconds",
        1,
        @media.max_duration_seconds,
      ) {
        Err(error) =>
          return Err({
            field: "constraints." + error.field,
            reason: error.reason,
          })
        Ok(value) => duration_seconds = value
      }
    }
    _ =>
      return Err({
        field: "constraints",
        reason: "constraints must be an object",
      })
  }
  Ok({
    size,
    quality,
    aspect_ratio,
    duration_seconds,
  })
}

fn parse_media_inputs_value(
  value : Json,
  field : String,
) -> Result[Array[@media.MediaInput], MediaFieldError] {
  let items = match value {
    Array(items) => items
    _ => return Err({ field, reason: field + " must be an array" })
  }
  if items.length() > @media.max_media_inputs {
    return Err({
      field,
      reason: field + " must contain at most " +
      @media.max_media_inputs.to_string() +
      " items",
    })
  }
  let inputs : Array[@media.MediaInput] = []
  for item in items {
    let fields = match item {
      Object(fields) => fields
      _ =>
        return Err({
          field,
          reason: field + " entries must be objects",
        })
    }
    for key, _ in fields {
      if key != "artifactPath" {
        return Err({
          field: field + "." + key,
          reason: "unknown input field: " + key,
        })
      }
    }
    let path = match fields.get("artifactPath") {
      Some(String(value)) if !value.trim().is_empty() &&
        value.char_length() <= 1024 => value.trim().to_owned()
      _ =>
        return Err({
          field: field + ".artifactPath",
          reason: "artifactPath must be a non-empty string up to 1024 characters",
        })
    }
    inputs.push({ artifact_path: path })
  }
  Ok(inputs)
}

fn parse_media_source_input(
  params : Map[String, Json],
) -> Result[@media.MediaInput?, MediaFieldError] {
  match params.get("source") {
    None => Ok(None)
    Some(Object(fields)) => {
      for key, _ in fields {
        if key != "artifactPath" {
          return Err({
            field: "source." + key,
            reason: "unknown source field: " + key,
          })
        }
      }
      match fields.get("artifactPath") {
        Some(String(value)) if !value.trim().is_empty() &&
          value.char_length() <= 1024 =>
          Ok(Some({ artifact_path: value.trim().to_owned() }))
        _ =>
          Err({
            field: "source.artifactPath",
            reason: "artifactPath must be a non-empty string up to 1024 characters",
          })
      }
    }
    _ => Err({ field: "source", reason: "source must be an object" })
  }
}

fn parse_media_provider_options(
  params : Map[String, Json],
) -> Result[Map[String, Json], MediaFieldError] {
  let options : Map[String, Json] = Map([])
  let value = match params.get("providerOptions") {
    None => return Ok(options)
    Some(Object(fields)) => fields
    _ =>
      return Err({
        field: "providerOptions",
        reason: "providerOptions must be an object",
      })
  }
  if value.length() > @media.max_provider_options {
    return Err({
      field: "providerOptions",
      reason: "providerOptions accepts at most " +
      @media.max_provider_options.to_string() +
      " options",
    })
  }
  for key, option_value in value {
    if !valid_media_option_key(key) {
      return Err({
        field: "providerOptions",
        reason: "providerOptions keys must be ASCII identifiers of at most 32 characters",
      })
    }
    match option_value {
      String(_) | Number(_, ..) | True | False => options.set(key, option_value)
      _ =>
        return Err({
          field: "providerOptions." + key,
          reason: "provider options must be string, integer, or boolean values",
        })
    }
  }
  Ok(options)
}

fn parse_media_idempotency_key(
  params : Map[String, Json],
) -> Result[String?, MediaFieldError] {
  match params.get("idempotencyKey") {
    None => Ok(None)
    Some(String(value)) => {
      let trimmed = value.trim().to_owned()
      if trimmed.is_empty() ||
        trimmed.char_length() > @media.max_idempotency_key_chars {
        return Err({
          field: "idempotencyKey",
          reason: "idempotencyKey must be a non-empty string up to " +
          @media.max_idempotency_key_chars.to_string() +
          " characters",
        })
      }
      for ch in trimmed.iter() {
        if ch.is_ascii_control() {
          return Err({
            field: "idempotencyKey",
            reason: "idempotencyKey must not contain control characters",
          })
        }
      }
      Ok(Some(trimmed))
    }
    _ =>
      Err({
        field: "idempotencyKey",
        reason: "idempotencyKey must be a non-empty string",
      })
  }
}

fn parse_media_fields(
  params : Map[String, Json],
  legacy_operation : @media.MediaOperation?,
) -> Result[ParsedMediaFields, MediaFieldError] {
  let allowed : Array[String] = [
    "sessionId",
    "prompt",
    "count",
    "size",
    "quality",
    "model",
    "kind",
    "operation",
    "inputs",
    "constraints",
    "idempotencyKey",
    "providerOptions",
  ]
  match legacy_operation {
    Some(operation) =>
      match operation {
        @media.MediaOperation::ImageEdit
        | @media.MediaOperation::ImageVariation =>
          allowed.push("source")
        _ => ()
      }
    None => ()
  }
  match validate_media_param_keys(params, allowed) {
    Err(error) => return Err(error)
    Ok(_) => ()
  }
  match legacy_operation {
    Some(operation) => {
      match params.get("kind") {
        None => ()
        Some(String(value)) =>
          if value.trim().to_owned() != operation.kind().wire_name() {
            return Err({
              field: "kind",
              reason: "kind conflicts with " + operation.operation_method(),
            })
          }
        Some(_) =>
          return Err({
            field: "kind",
            reason: "kind must be image or video",
          })
      }
      match params.get("operation") {
        None => ()
        Some(String(value)) =>
          if value.trim().to_owned() != operation.wire_name() {
            return Err({
              field: "operation",
              reason: "operation conflicts with " + operation.operation_method(),
            })
          }
        Some(_) =>
          return Err({
            field: "operation",
            reason: "operation must be a string",
          })
      }
    }
    None => ()
  }
  let prompt = match params.get("prompt") {
    Some(String(value)) if !value.trim().is_empty() &&
      value.char_length() <= @media.max_prompt_chars => value.trim().to_owned()
    _ =>
      return Err({
        field: "prompt",
        reason: "prompt must be a non-empty string up to 16000 characters",
      })
  }
  let (kind, operation) = match legacy_operation {
    Some(operation) => (operation.kind(), operation)
    None => {
      let kind_value = match params.get("kind") {
        None => None
        Some(String(value)) =>
          match @media.MediaKind::parse(value.trim().to_owned()) {
            Some(kind) => Some(kind)
            None =>
              return Err({
                field: "kind",
                reason: "kind must be image or video",
              })
          }
        _ =>
          return Err({
            field: "kind",
            reason: "kind must be image or video",
          })
      }
      let operation_value = match params.get("operation") {
        None => None
        Some(String(value)) =>
          match @media.MediaOperation::parse(value.trim().to_owned()) {
            Some(operation) => Some(operation)
            None =>
              return Err({
                field: "operation",
                reason: "operation must be image_generation, image_edit, image_variation, or video_generation",
              })
          }
        _ =>
          return Err({
            field: "operation",
            reason: "operation must be a string",
          })
      }
      match (kind_value, operation_value) {
        (Some(kind), Some(operation)) =>
          if operation.kind().wire_name() != kind.wire_name() {
            return Err({
              field: "operation",
              reason: "operation does not match kind",
            })
          } else {
            (kind, operation)
          }
        (Some(kind), None) =>
          (
            kind,
            match kind {
              @media.MediaKind::Image =>
                @media.MediaOperation::ImageGeneration
              @media.MediaKind::Video =>
                @media.MediaOperation::VideoGeneration
            },
          )
        (None, Some(operation)) => (operation.kind(), operation)
        (None, None) =>
          (
            @media.MediaKind::Image,
            @media.MediaOperation::ImageGeneration,
          )
      }
    }
  }
  let count = match parse_media_optional_int(
    params,
    "count",
    1,
    @media.max_image_count,
  ) {
    Ok(Some(value)) => value
    Ok(None) => 1
    Err(error) => return Err(error)
  }
  let legacy_size = match parse_media_optional_string(
    params,
    "size",
    @media.max_size_chars,
  ) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let legacy_quality = match parse_media_optional_string(
    params,
    "quality",
    @media.max_quality_chars,
  ) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let constraints = match parse_media_constraints(
    params,
    legacy_size,
    legacy_quality,
  ) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let source_input = match legacy_operation {
    Some(operation) =>
      match operation {
        @media.MediaOperation::ImageEdit
        | @media.MediaOperation::ImageVariation =>
          match parse_media_source_input(params) {
            Ok(value) => value
            Err(error) => return Err(error)
          }
        _ => None
      }
    None => None
  }
  let inputs = match (params.get("inputs"), source_input) {
    (Some(_), Some(_)) =>
      return Err({
        field: "inputs",
        reason: "inputs conflicts with source",
      })
    (Some(value), None) =>
      match parse_media_inputs_value(value, "inputs") {
        Ok(items) => items
        Err(error) => return Err(error)
      }
    (None, Some(input)) => [input]
    (None, None) => []
  }
  let idempotency_key = match parse_media_idempotency_key(params) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let provider_options = match parse_media_provider_options(params) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  Ok({
    kind,
    operation,
    prompt,
    count,
    inputs,
    constraints,
    idempotency_key,
    provider_options,
  })
}

fn find_media_option_constraint(
  capability : @media.MediaProviderCapability,
  key : String,
) -> @model.MediaOptionConstraint? {
  for constraint in capability.options_schema {
    if constraint.key == key {
      return Some(constraint)
    }
  }
  None
}

fn validate_media_constraints(
  capability : @media.MediaProviderCapability,
  constraints : @media.MediaConstraints,
) -> Result[Unit, MediaFieldError] {
  match constraints.size {
    Some(_) =>
      if !capability.constraints.contains("size") {
        return Err({
          field: "size",
          reason: "size constraint is not supported by the configured model",
        })
      }
    None => ()
  }
  match constraints.quality {
    Some(_) =>
      if !capability.constraints.contains("quality") {
        return Err({
          field: "quality",
          reason: "quality constraint is not supported by the configured model",
        })
      }
    None => ()
  }
  match constraints.aspect_ratio {
    Some(_) =>
      if !capability.constraints.contains("aspectRatio") {
        return Err({
          field: "aspectRatio",
          reason: "aspectRatio constraint is not supported by the configured model",
        })
      }
    None => ()
  }
  match constraints.duration_seconds {
    Some(_) =>
      if !capability.constraints.contains("durationSeconds") {
        return Err({
          field: "durationSeconds",
          reason: "durationSeconds constraint is not supported by the configured model",
        })
      }
    None => ()
  }
  Ok(())
}

fn validate_media_provider_options(
  capability : @media.MediaProviderCapability,
  options : Map[String, Json],
) -> Result[Unit, MediaFieldError] {
  for key, value in options {
    match find_media_option_constraint(capability, key) {
      None =>
        return Err({
          field: "providerOptions." + key,
          reason: "option is not declared by the configured model",
        })
      Some(constraint) =>
        match constraint.validate(value) {
          Ok(_) => ()
          Err(reason) =>
            return Err({
              field: "providerOptions." + key,
              reason,
            })
        }
    }
  }
  for constraint in capability.options_schema {
    if constraint.required && !options.contains(constraint.key) {
      return Err({
        field: "providerOptions." + constraint.key,
        reason: "is required by the configured model",
      })
    }
  }
  Ok(())
}

fn Server::resolve_media_target(
  self : Server,
  session_id : String,
  parsed : ParsedMediaFields,
  model : Json?,
) -> MediaRequestTarget {
  let choice = match model {
    None => Map([])
    Some(Object(fields)) => fields
    _ => return TargetInvalid("model", "model must be an object")
  }
  for key, _ in choice {
    if key != "providerId" && key != "modelId" {
      return TargetInvalid("model." + key, "unknown model field: " + key)
    }
  }
  let meta = match self.store.get_meta(session_id) {
    Some(meta) => meta
    None => return TargetModelConfig("", "", "session is not available")
  }
  let provider_id = match choice.get("providerId") {
    None => meta.provider_id
    Some(String(value)) if !value.trim().is_empty() => value.trim().to_owned()
    _ => return TargetInvalid("model.providerId", "providerId must be a non-empty string")
  }
  let explicit = match choice.get("modelId") {
    None => ""
    Some(String(value)) if !value.trim().is_empty() => value.trim().to_owned()
    _ => return TargetInvalid("model.modelId", "modelId must be a non-empty string")
  }
  let provider = match self.providers.get(provider_id) {
    Some(provider) => provider
    None =>
      return if media_operations_include(
        [@media.MediaOperation::ImageGeneration],
        parsed.operation,
      ) {
        TargetModelConfig(provider_id, explicit, "image provider is not configured")
      } else {
        TargetUnsupported(
          "media." + parsed.operation.wire_name(),
          "provider_contract_unavailable",
        )
      }
  }
  let models = self.declared_media_models(provider_id)
  if models.is_empty() {
    return if media_operations_include(
      [@media.MediaOperation::ImageGeneration],
      parsed.operation,
    ) {
      TargetModelConfig(
        provider_id,
        explicit,
        "provider has no imageModels configured",
      )
    } else {
      TargetUnsupported(
        "media." + parsed.operation.wire_name(),
        "provider_contract_unavailable",
      )
    }
  }
  let mut selected : @model.MediaModelCapability? = None
  let mut selected_capability : @media.MediaProviderCapability? = None
  let mut last_reason = "provider_contract_unavailable"
  if !explicit.is_empty() {
    let mut candidate : @model.MediaModelCapability? = None
    for model in models {
      if model.model_id == explicit {
        candidate = Some(model)
      }
    }
    match candidate {
      None =>
        return TargetModelConfig(
          provider_id,
          explicit,
          if media_operations_include(
            [@media.MediaOperation::ImageGeneration],
            parsed.operation,
          ) {
            "model is not configured in imageModels"
          } else {
            "model is not configured for media"
          },
        )
      Some(model) =>
        match self.media_adapters.capability_for_model(
          provider_id,
          model,
          parsed.kind,
          parsed.operation,
        ) {
          @media.MediaCapabilityResolution::Supported(capability) => {
            selected = Some(model)
            selected_capability = Some(capability)
          }
          @media.MediaCapabilityResolution::Unsupported(reason) => {
            last_reason = reason
          }
        }
    }
  } else {
    let ordered : Array[@model.MediaModelCapability] = []
    if media_operations_include(
      [@media.MediaOperation::ImageGeneration],
      parsed.operation,
    ) &&
      provider_id == meta.provider_id {
      for model in models {
        if model.model_id == meta.model_id {
          ordered.push(model)
        }
      }
    }
    for model in models {
      let mut duplicate = false
      for existing in ordered {
        if existing.model_id == model.model_id {
          duplicate = true
        }
      }
      if !duplicate {
        ordered.push(model)
      }
    }
    for model in ordered {
      if selected is None {
        match self.media_adapters.capability_for_model(
          provider_id,
          model,
          parsed.kind,
          parsed.operation,
        ) {
          @media.MediaCapabilityResolution::Supported(capability) => {
            selected = Some(model)
            selected_capability = Some(capability)
          }
          @media.MediaCapabilityResolution::Unsupported(reason) => {
            last_reason = reason
          }
        }
      }
    }
  }
  match (selected, selected_capability) {
    (Some(model), Some(capability)) =>
      match validate_media_constraints(capability, parsed.constraints) {
        Err(error) => TargetInvalid(error.field, error.reason)
        Ok(_) =>
          match validate_media_provider_options(
            capability,
            parsed.provider_options,
          ) {
        Err(error) => TargetInvalid(error.field, error.reason)
        Ok(_) => {
          let request : @media.MediaRequest = {
            kind: parsed.kind,
            operation: parsed.operation,
            model_id: model.model_id,
            prompt: parsed.prompt,
            count: parsed.count,
            inputs: parsed.inputs,
            constraints: parsed.constraints,
            idempotency_key: parsed.idempotency_key,
            provider_options: parsed.provider_options,
          }
          TargetReady(provider, model, capability, request)
        }
      }
      }
    _ =>
      TargetUnsupported(
        "media." + parsed.operation.wire_name(),
        last_reason,
      )
  }
}

fn media_request_fingerprint(
  provider_id : String,
  request : @media.MediaRequest,
) -> String {
  let parts : Array[String] = [
    provider_id,
    request.model_id,
    request.kind.wire_name(),
    request.operation.wire_name(),
    request.prompt,
    request.count.to_string(),
  ]
  match request.constraints.size {
    Some(value) => parts.push("s:" + value)
    None => parts.push("s:")
  }
  match request.constraints.quality {
    Some(value) => parts.push("q:" + value)
    None => parts.push("q:")
  }
  match request.constraints.aspect_ratio {
    Some(value) => parts.push("a:" + value)
    None => parts.push("a:")
  }
  match request.constraints.duration_seconds {
    Some(value) => parts.push("d:" + value.to_string())
    None => parts.push("d:")
  }
  for input in request.inputs {
    parts.push("i:" + input.artifact_path)
  }
  let option_keys : Array[String] = []
  for key, _ in request.provider_options {
    option_keys.push(key)
  }
  option_keys.sort()
  for key in option_keys {
    match request.provider_options.get(key) {
      Some(value) => parts.push("o:" + key + "=" + value.stringify())
      None => ()
    }
  }
  parts.join("\u{001F}").to_string()
}

fn media_request_digest(value : String) -> String {
  let bytes = @utf8.encode(value)
  let mut hash : UInt64 = 14695981039346656037UL
  let mut index = 0
  while index < bytes.length() {
    let byte = bytes.at(index).to_int().to_uint64()
    hash = (hash ^ byte) * 1099511628211UL
    index = index + 1
  }
  hash.to_string()
}

fn media_snapshot_model_id(snapshot : Json) -> (String, String)? {
  match snapshot {
    Object(fields) =>
      match fields.get("model") {
        Some(Object(model)) =>
          match (model.get("providerId"), model.get("modelId")) {
            (Some(String(provider_id)), Some(String(model_id))) =>
              Some((provider_id, model_id))
            _ => None
          }
        _ => None
      }
    _ => None
  }
}

fn media_snapshot_field(snapshot : Json, key : String) -> String? {
  match snapshot {
    Object(fields) =>
      match fields.get(key) {
        Some(String(value)) => Some(value)
        _ => None
      }
    _ => None
  }
}

fn media_snapshot_count(snapshot : Json) -> Int? {
  match snapshot {
    Object(fields) =>
      match fields.get("count") {
        Some(Number(value, ..)) if value == value.to_int().to_double() =>
          Some(value.to_int())
        _ => None
      }
    _ => None
  }
}

fn media_snapshot_matches_request(
  snapshot : Json,
  provider_id : String,
  request : @media.MediaRequest,
  fingerprint : String,
) -> Bool {
  match media_snapshot_field(snapshot, "requestDigest") {
    Some(stored) => return stored == media_request_digest(fingerprint)
    None => ()
  }
  if !request.provider_options.is_empty() {
    return false
  }
  let request_prompt = media_snapshot_field(snapshot, "prompt")
  let request_kind = media_snapshot_field(snapshot, "mediaKind")
  let request_operation = media_snapshot_field(snapshot, "operation")
  let request_count = media_snapshot_count(snapshot)
  let model = media_snapshot_model_id(snapshot)
  if request_prompt != Some(request.prompt) ||
    request_kind != Some(request.kind.wire_name()) ||
    request_operation != Some(request.operation.wire_name()) ||
    request_count != Some(request.count) {
    return false
  }
  match model {
    Some((snapshot_provider, snapshot_model)) =>
      if snapshot_provider != provider_id ||
        snapshot_model != request.model_id {
        return false
      }
    None => return false
  }
  let size_matches = match request.constraints.size {
    Some(value) => media_snapshot_field(snapshot, "size") == Some(value)
    None =>
      media_snapshot_field(snapshot, "size") is None
  }
  let quality_matches = match request.constraints.quality {
    Some(value) => media_snapshot_field(snapshot, "quality") == Some(value)
    None =>
      media_snapshot_field(snapshot, "quality") is None
  }
  let aspect_ratio_matches = match request.constraints.aspect_ratio {
    Some(value) =>
      media_snapshot_field(snapshot, "aspectRatio") == Some(value)
    None => media_snapshot_field(snapshot, "aspectRatio") is None
  }
  let duration_matches = match request.constraints.duration_seconds {
    Some(value) =>
      match snapshot {
        Object(fields) =>
          match fields.get("durationSeconds") {
            Some(Number(number, ..)) =>
              number == number.to_int().to_double() &&
              number.to_int() == value
            _ => false
          }
        _ => false
      }
    None =>
      match snapshot {
        Object(fields) => !fields.contains("durationSeconds")
        _ => false
      }
  }
  let inputs_match = match snapshot {
    Object(fields) =>
      match fields.get("inputs") {
        Some(Array(items)) if items.length() == request.inputs.length() => {
          let mut matches = true
          let mut index = 0
          while index < items.length() {
            match (items[index], request.inputs[index]) {
              (Object(input), expected) =>
                match input.get("artifactPath") {
                  Some(String(path)) if path == expected.artifact_path => ()
                  _ => matches = false
                }
              _ => matches = false
            }
            index = index + 1
          }
          matches
        }
        Some(_) => false
        None => request.inputs.is_empty()
      }
    _ => false
  }
  size_matches &&
  quality_matches &&
  aspect_ratio_matches &&
  duration_matches &&
  inputs_match
}

fn media_snapshot_replay_result(snapshot : Json) -> Json? {
  let job_id = media_snapshot_field(snapshot, "jobId")
  let session_id = media_snapshot_field(snapshot, "sessionId")
  let status = media_snapshot_field(snapshot, "status")
  match (job_id, session_id, status) {
    (Some(job_id), Some(session_id), Some(status)) => {
      let model = match snapshot {
        Object(fields) =>
          match fields.get("model") {
            Some(value) => value
            None => make_object([])
          }
        _ => make_object([])
      }
      let entries : Array[(String, Json)] = [
        ("accepted", Json::boolean(true)),
        ("jobId", Json::string(job_id)),
        ("sessionId", Json::string(session_id)),
        ("model", model),
        ("status", Json::string(status)),
        ("replayed", Json::boolean(true)),
      ]
      match media_snapshot_field(snapshot, "mediaKind") {
        Some(value) => entries.push(("mediaKind", Json::string(value)))
        None => ()
      }
      match media_snapshot_field(snapshot, "operation") {
        Some(value) => entries.push(("operation", Json::string(value)))
        None => ()
      }
      Some(make_object(entries))
    }
    _ => None
  }
}

fn media_state_replay_result(state : MediaState) -> Json {
  make_object([
    ("accepted", Json::boolean(true)),
    ("jobId", Json::string(state.job_id)),
    ("sessionId", Json::string(state.session_id)),
    ("model", state.model_json()),
    ("status", Json::string(state.status)),
    ("mediaKind", Json::string(state.request.kind.wire_name())),
    ("operation", Json::string(state.request.operation.wire_name())),
    ("replayed", Json::boolean(true)),
  ])
}

priv enum MediaIdempotencyLookup {
  IdempotencyAbsent
  IdempotencyReplay(Json)
  IdempotencyConflict
}

fn Server::lookup_media_idempotency(
  self : Server,
  session_id : String,
  provider_id : String,
  request : @media.MediaRequest,
  fingerprint : String,
) -> MediaIdempotencyLookup {
  let key = match request.idempotency_key {
    None => return IdempotencyAbsent
    Some(value) => value
  }
  let map_key = session_id + "\n" + key
  match self.media_idempotency.get(map_key) {
    Some(entry) => {
      if entry.fingerprint != fingerprint {
        return IdempotencyConflict
      }
      match self.media_jobs.get(entry.job_id) {
        Some(state) => return IdempotencyReplay(media_state_replay_result(state))
        None => ()
      }
      match self.store.find_job_snapshot(entry.job_id) {
        Some(snapshot) =>
          match media_snapshot_replay_result(snapshot) {
            Some(result) => return IdempotencyReplay(result)
            None => ()
          }
        None => ()
      }
      self.media_idempotency.remove(map_key)
    }
    None => ()
  }
  for snapshot in self.store.job_snapshots(Some(session_id)) {
    if media_snapshot_field(snapshot, "idempotencyKey") == Some(key) {
      if !media_snapshot_matches_request(
        snapshot,
        provider_id,
        request,
        fingerprint,
      ) {
        return IdempotencyConflict
      }
      match media_snapshot_field(snapshot, "jobId") {
        Some(job_id) => {
          self.media_idempotency.set(map_key, {
            job_id,
            fingerprint,
          })
          match media_snapshot_replay_result(snapshot) {
            Some(result) => return IdempotencyReplay(result)
            None => ()
          }
        }
        None => ()
      }
    }
  }
  IdempotencyAbsent
}

fn media_unsupported_response(
  id : Json,
  operation : @media.MediaOperation,
  reason : String,
) -> Json {
  error_response(
    id,
    err_unsupported_capability,
    "unsupported_capability: " +
    operation.wire_name() +
    " is not available from the configured providers",
    make_object([
      (
        "capability",
        Json::string("media." + operation.wire_name()),
      ),
      ("reason", Json::string(reason)),
    ]),
  )
}

async fn Server::create_media_job(
  self : Server,
  id : Json,
  session_id : String,
  provider : @model.ProviderConfig,
  capability : @media.MediaProviderCapability,
  request : @media.MediaRequest,
) -> Json {
  let adapter = match self.media_adapters.find(capability.protocol_family) {
    Some(adapter) => adapter
    None =>
      return media_unsupported_response(
        id,
        request.operation,
        "provider_contract_unavailable",
      )
  }
  let fingerprint = media_request_fingerprint(provider.id, request)
  match self.lookup_media_idempotency(
    session_id,
    provider.id,
    request,
    fingerprint,
  ) {
    IdempotencyReplay(result) => return success_response(id, result)
    IdempotencyConflict =>
      return invalid_params_response(
        id,
        "idempotencyKey",
        "idempotencyKey was already used with a different media request",
        "invalid_params: idempotencyKey was already used with a different media request",
      )
    IdempotencyAbsent => ()
  }
  let job_id = self.next_id("media")
  let request_digest = match request.idempotency_key {
    Some(_) => Some(media_request_digest(fingerprint))
    None => None
  }
  let state : MediaState = {
    job_id,
    session_id,
    generation: self.session_generation(session_id),
    provider,
    provider_id: provider.id,
    capability,
    adapter,
    request,
    status: "queued",
    cancel_reason: None,
    created_at: @env.now(),
    started_at: None,
    completed_at: None,
    images: [],
    artifacts: [],
    provider_handle: None,
    progress: None,
    request_digest,
    cancel_sent: false,
    error: None,
    next_poll_at: None,
    transition_pending: false,
  }
  match self.store.record_job_snapshot(state.snapshot(), None) {
    @session.JobRecordRecorded => {
      self.media_jobs.set(job_id, state)
      self.pending_media_jobs.push({ state: state })
      match request.idempotency_key {
        Some(key) =>
          self.media_idempotency.set(session_id + "\n" + key, {
            job_id,
            fingerprint,
          })
        None => ()
      }
      success_response(id, make_object([
        ("accepted", Json::boolean(true)),
        ("jobId", Json::string(job_id)),
        ("sessionId", Json::string(session_id)),
        ("model", state.model_json()),
        ("status", Json::string(state.status)),
        ("mediaKind", Json::string(request.kind.wire_name())),
        ("operation", Json::string(request.operation.wire_name())),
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
  let parsed = match parse_media_fields(params, None) {
    Ok(value) => value
    Err(error) =>
      return invalid_params_response(
        id,
        error.field,
        error.reason,
        "invalid_params: " + error.reason,
      )
  }
  if !media_operations_include(
    [@media.MediaOperation::ImageGeneration],
    parsed.operation,
  ) &&
    !self.has_capability(parsed.kind, parsed.operation) {
    return media_unsupported_response(
      id,
      parsed.operation,
      "provider_contract_unavailable",
    )
  }
  match self.resolve_media_target(session_id, parsed, params.get("model")) {
    TargetInvalid(field, reason) =>
      return invalid_params_response(
        id,
        field,
        reason,
        "invalid_params: " + reason,
      )
    TargetModelConfig(provider_id, model_id, reason) =>
      return error_response(
        id,
        err_model_config_invalid,
        "model_config_invalid: " + reason,
        make_object([
          ("providerId", Json::string(provider_id)),
          ("modelId", Json::string(model_id)),
        ]),
      )
    TargetUnsupported(capability, reason) =>
      return error_response(
        id,
        err_unsupported_capability,
        "unsupported_capability: " + capability + " is unavailable",
        make_object([
          ("capability", Json::string(capability)),
          ("reason", Json::string(reason)),
        ]),
      )
    TargetReady(provider, _model, capability, request) =>
      return self.create_media_job(
        id,
        session_id,
        provider,
        capability,
        request,
      )
  }
  error_response(id, err_internal_error, "internal_error", make_object([]))
}

async fn Server::handle_legacy_media_generate(
  self : Server,
  id : Json,
  params : Map[String, Json],
  operation : @media.MediaOperation,
) -> Json {
  if !self.has_capability(operation.kind(), operation) {
    return media_unsupported_response(
      id,
      operation,
      "provider_contract_unavailable",
    )
  }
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
  let parsed = match parse_media_fields(params, Some(operation)) {
    Ok(value) => value
    Err(error) =>
      return invalid_params_response(
        id,
        error.field,
        error.reason,
        "invalid_params: " + error.reason,
      )
  }
  match self.resolve_media_target(session_id, parsed, params.get("model")) {
    TargetInvalid(field, reason) =>
      return invalid_params_response(
        id,
        field,
        reason,
        "invalid_params: " + reason,
      )
    TargetModelConfig(provider_id, model_id, reason) =>
      return error_response(
        id,
        err_model_config_invalid,
        "model_config_invalid: " + reason,
        make_object([
          ("providerId", Json::string(provider_id)),
          ("modelId", Json::string(model_id)),
        ]),
      )
    TargetUnsupported(capability, reason) =>
      return error_response(
        id,
        err_unsupported_capability,
        "unsupported_capability: " + capability + " is unavailable",
        make_object([
          ("capability", Json::string(capability)),
          ("reason", Json::string(reason)),
        ]),
      )
    TargetReady(provider, _model, capability, request) =>
      return self.create_media_job(
        id,
        session_id,
        provider,
        capability,
        request,
      )
  }
  error_response(id, err_internal_error, "internal_error", make_object([]))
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

fn media_cancel_failure(
  kind : @media.MediaKind,
  reason : String?,
) -> @model.ProviderFailure {
  let image = match kind {
    @media.MediaKind::Image => true
    @media.MediaKind::Video => false
  }
  let message = match reason {
    Some("session_deleted") =>
      if image {
        "会话已删除，图片生成已取消。"
      } else {
        "会话已删除，媒体生成已取消。"
      }
    Some("shutdown") =>
      if image {
        "服务正在关闭，图片生成已取消。"
      } else {
        "服务正在关闭，媒体生成已取消。"
      }
    _ =>
      if image {
        "图片生成已取消。"
      } else {
        "媒体生成已取消。"
      }
  }
  @media.media_failure(message, "cancelled")
}

fn MediaState::cancel_failure(self : MediaState) -> @model.ProviderFailure {
  media_cancel_failure(self.request.kind, self.cancel_reason)
}

fn prepare_media_terminal(
  state : MediaState,
  outcome : MediaJobOutcome,
  completed_at : UInt64,
) -> MediaState {
  match outcome {
    JobCompleted(artifacts) => {
      let images : Array[@media.GeneratedImage] = match state.request.kind {
        @media.MediaKind::Image => artifacts
        @media.MediaKind::Video => []
      }
      {
        ..state,
        status: "completed",
        error: None,
        images,
        artifacts,
        completed_at: Some(completed_at),
        cancel_reason: None,
        cancel_sent: false,
        next_poll_at: None,
      }
    }
    JobFailed(failure) => {
      let error = Some(
        @model.sanitize_provider_failure(failure, state.provider),
      )
      {
        ..state,
        status: "failed",
        error,
        completed_at: Some(completed_at),
        cancel_reason: None,
        cancel_sent: false,
        next_poll_at: None,
      }
    }
    JobCancelled => {
      let error = Some(state.cancel_failure())
      {
        ..state,
        status: "cancelled",
        error,
        completed_at: Some(completed_at),
        cancel_sent: false,
        next_poll_at: None,
      }
    }
    JobExpired => {
      let error = Some(
        media_state_failure(
          "媒体任务已过期，未重新提交。",
          "expired",
        ),
      )
      {
        ..state,
        status: "expired",
        error,
        completed_at: Some(completed_at),
        cancel_reason: None,
        cancel_sent: false,
        next_poll_at: None,
      }
    }
  }
}

fn apply_media_terminal(state : MediaState, next : MediaState) -> Unit {
  state.status = next.status
  state.error = next.error
  state.images = next.images
  state.artifacts = next.artifacts
  state.completed_at = next.completed_at
  state.cancel_reason = next.cancel_reason
  state.cancel_sent = next.cancel_sent
  state.next_poll_at = next.next_poll_at
  state.provider_handle = next.provider_handle
  state.progress = next.progress
}

async fn Server::finalize_media_terminal(
  self : Server,
  state : MediaState,
) -> Unit {
  self.completed_media_ids.push(state.job_id)
  if self.completed_media_ids.length() > 256 {
    self.media_jobs.remove(self.completed_media_ids.remove(0))
  }
  self.emit_event(
    state.session_id,
    state.generation,
    "media/completed",
    state.snapshot(),
  )
}

async fn Server::finish_media_job(
  self : Server,
  state : MediaState,
  outcome : MediaJobOutcome,
) -> Unit {
  wait_media_transition(state)
  if state.completed_at is Some(_) ||
    !self.is_generation_current(state.session_id, state.generation) {
    return
  }
  let next = prepare_media_terminal(state, outcome, @env.now())
  state.transition_pending = true
  let _ = self.store.record_job_snapshot_best_effort(
    next.snapshot(),
    None,
  )
  state.transition_pending = false
  if state.completed_at is Some(_) ||
    !self.is_generation_current(state.session_id, state.generation) {
    return
  }
  apply_media_terminal(state, next)
  self.finalize_media_terminal(state)
}

async fn Server::finish_media_job_durable(
  self : Server,
  state : MediaState,
  outcome : MediaJobOutcome,
  completed_at : UInt64,
) -> @session.JobRecordOutcome {
  wait_media_transition(state)
  if state.completed_at is Some(_) {
    return @session.JobRecordAlreadyTerminal
  }
  if !self.is_generation_current(state.session_id, state.generation) {
    return @session.JobRecordFailed
  }
  let next = prepare_media_terminal(state, outcome, completed_at)
  state.transition_pending = true
  let recorded = self.store.record_job_snapshot(next.snapshot(), None)
  state.transition_pending = false
  match recorded {
    @session.JobRecordRecorded => {
      if state.completed_at is Some(_) ||
        !self.is_generation_current(state.session_id, state.generation) {
        return @session.JobRecordFailed
      }
      apply_media_terminal(state, next)
      self.finalize_media_terminal(state)
      @session.JobRecordRecorded
    }
    @session.JobRecordAlreadyTerminal => @session.JobRecordAlreadyTerminal
    @session.JobRecordFailed => @session.JobRecordFailed
  }
}

async fn Server::publish_media_updated(
  self : Server,
  state : MediaState,
  poll_after_ms? : Int,
) -> Unit {
  wait_media_transition(state)
  if state.completed_at is Some(_) ||
    !self.is_generation_current(state.session_id, state.generation) {
    return
  }
  if poll_after_ms is Some(_) {
    state.next_poll_at = Some(
      @env.now() + @media.max_provider_poll_after_ms.to_uint64(),
    )
  }
  state.transition_pending = true
  let _ = self.store.record_job_snapshot_best_effort(
    state.snapshot(),
    None,
  )
  state.transition_pending = false
  if state.completed_at is Some(_) ||
    !self.is_generation_current(state.session_id, state.generation) {
    return
  }
  self.emit_event(
    state.session_id,
    state.generation,
    "media/updated",
    state.snapshot(),
  )
  match poll_after_ms {
    Some(delay) =>
      if state.completed_at is None &&
        self.is_generation_current(state.session_id, state.generation) {
        schedule_media_poll_after(
          state,
          @media.normalize_media_poll_delay(Some(delay)),
        )
      }
    None => ()
  }
}

async fn Server::cancel_provider_state(
  self : Server,
  state : MediaState,
  reason : String,
) -> MediaCancelDecision {
  wait_media_transition(state)
  if state.completed_at is Some(_) {
    return {
      outcome: "already_terminal",
      status: state.status,
      mode: "provider",
      accepted: false,
      reason: None,
    }
  }
  if !self.is_generation_current(state.session_id, state.generation) {
    return {
      outcome: "not_found",
      status: state.status,
      mode: "provider",
      accepted: false,
      reason: Some("session_unavailable"),
    }
  }
  let handle = match state.provider_handle {
    Some(handle) => handle
    None =>
      return {
        outcome: "not_found",
        status: state.status,
        mode: "provider",
        accepted: false,
        reason: Some("provider_handle_missing"),
      }
  }
  let previous_reason = state.cancel_reason
  let previous_status = state.status
  let clean_reason = sanitize_media_cancel_reason(reason, state.provider)
  if state.cancel_sent && state.status == "cancel_requested" {
    return {
      outcome: "accepted",
      status: "cancel_requested",
      mode: "provider",
      accepted: true,
      reason: None,
    }
  }
  let already_requested = state.status == "cancel_requested"
  state.cancel_sent = true
  let result = try {
    (state.adapter.cancel)({
      provider: state.provider,
      capability: state.capability,
      handle,
      request: state.request,
    })
  } catch {
    _ =>
      @media.MediaCancelResult::Failed(
        media_state_failure(
          "媒体 Provider 取消调用失败。",
          "internal_error",
        ),
      )
  }
  wait_media_transition(state)
  if !self.is_generation_current(state.session_id, state.generation) {
    state.cancel_sent = false
    return {
      outcome: "not_found",
      status: state.status,
      mode: "provider",
      accepted: false,
      reason: Some("session_unavailable"),
    }
  }
  if state.completed_at is Some(_) {
    return {
      outcome: "already_terminal",
      status: state.status,
      mode: "provider",
      accepted: false,
      reason: None,
    }
  }
  match result {
    @media.MediaCancelResult::Accepted => {
      if already_requested {
        {
          outcome: "accepted",
          status: "cancel_requested",
          mode: "provider",
          accepted: true,
          reason: None,
        }
      } else {
        state.transition_pending = true
        state.status = "cancel_requested"
        state.cancel_reason = Some(clean_reason)
        let recorded = self.store.record_job_snapshot(state.snapshot(), None)
        match recorded {
          @session.JobRecordRecorded => {
            state.transition_pending = false
            if !self.is_generation_current(
              state.session_id,
              state.generation,
            ) {
              state.status = previous_status
              state.cancel_reason = previous_reason
              state.cancel_sent = false
              return {
                outcome: "not_found",
                status: state.status,
                mode: "provider",
                accepted: false,
                reason: Some("session_unavailable"),
              }
            }
            self.publish_media_updated(state)
            {
              outcome: "accepted",
              status: "cancel_requested",
              mode: "provider",
              accepted: true,
              reason: None,
            }
          }
          _ => {
            state.status = previous_status
            state.cancel_reason = previous_reason
            state.cancel_sent = false
            state.transition_pending = false
            {
              outcome: "persist_failed",
              status: state.status,
              mode: "provider",
              accepted: false,
              reason: Some("cancel_state_persist_failed"),
            }
          }
        }
      }
    }
    @media.MediaCancelResult::Cancelled => {
      state.cancel_reason = Some(clean_reason)
      match self.finish_media_job_durable(state, JobCancelled, @env.now()) {
        @session.JobRecordRecorded =>
          {
            outcome: "accepted",
            status: state.status,
            mode: "provider",
            accepted: true,
            reason: None,
          }
        @session.JobRecordAlreadyTerminal => {
          state.cancel_reason = previous_reason
          state.cancel_sent = false
          {
            outcome: "already_terminal",
            status: state.status,
            mode: "provider",
            accepted: false,
            reason: None,
          }
        }
        @session.JobRecordFailed => {
          state.cancel_reason = previous_reason
          state.cancel_sent = false
          {
            outcome: "persist_failed",
            status: state.status,
            mode: "provider",
            accepted: false,
            reason: Some("failed to persist media cancellation"),
          }
        }
      }
    }
    @media.MediaCancelResult::Unsupported => {
      state.cancel_sent = false
      state.cancel_reason = previous_reason
      {
        outcome: "unsupported",
        status: state.status,
        mode: "provider",
        accepted: false,
        reason: Some("provider_cancel_unsupported"),
      }
    }
    @media.MediaCancelResult::Failed(_) => {
      state.cancel_sent = false
      state.cancel_reason = previous_reason
      {
        outcome: "provider_failed",
        status: state.status,
        mode: "provider",
        accepted: false,
        reason: Some("provider_cancel_failed"),
      }
    }
  }
}

async fn Server::request_media_cancel(
  self : Server,
  job_id : String,
  reason : String,
) -> MediaCancelDecision {
  let state = match self.media_jobs.get(job_id) {
    Some(state) => state
    None => {
      return {
        outcome: "not_found",
        status: "",
        mode: "",
        accepted: false,
        reason: None,
      }
    }
  }
  wait_media_transition(state)
  let mode = state.capability.cancel_mode
  if state.completed_at is Some(_) {
    return {
      outcome: "already_terminal",
      status: state.status,
      mode,
      accepted: false,
      reason: None,
    }
  }
  if mode == "unsupported" {
    return {
      outcome: "unsupported",
      status: state.status,
      mode,
      accepted: false,
      reason: Some("provider_cancel_unsupported"),
    }
  }
  let effective_reason = match state.cancel_reason {
    Some(existing) =>
      sanitize_media_cancel_reason(existing, state.provider)
    None => sanitize_media_cancel_reason(reason, state.provider)
  }
  if mode == "core" {
    let status_before = state.status
    let candidate : MediaState = {
      ..state,
      cancel_reason: Some(effective_reason),
    }
    let next = prepare_media_terminal(candidate, JobCancelled, @env.now())
    state.transition_pending = true
    let recorded = self.store.record_job_snapshot(next.snapshot(), None)
    state.transition_pending = false
    return match recorded {
      @session.JobRecordRecorded => {
        if !self.is_generation_current(state.session_id, state.generation) {
          return {
            outcome: "not_found",
            status: state.status,
            mode,
            accepted: false,
            reason: Some("session_unavailable"),
          }
        }
        apply_media_terminal(state, next)
        self.finalize_media_terminal(state)
        {
          outcome: "accepted",
          status: status_before,
          mode,
          accepted: true,
          reason: None,
        }
      }
      @session.JobRecordAlreadyTerminal => {
        {
          outcome: "already_terminal",
          status: state.status,
          mode,
          accepted: false,
          reason: None,
        }
      }
      @session.JobRecordFailed => {
        {
          outcome: "persist_failed",
          status: state.status,
          mode,
          accepted: false,
          reason: Some("failed to persist media cancellation"),
        }
      }
    }
  }
  if state.provider_handle is Some(_) {
    return self.cancel_provider_state(state, effective_reason)
  }
  let previous_status = state.status
  if state.status == "queued" {
    let candidate : MediaState = {
      ..state,
      cancel_reason: Some(effective_reason),
    }
    let next = prepare_media_terminal(candidate, JobCancelled, @env.now())
    state.transition_pending = true
    let recorded = self.store.record_job_snapshot(next.snapshot(), None)
    state.transition_pending = false
    match recorded {
      @session.JobRecordRecorded => {
        if !self.is_generation_current(state.session_id, state.generation) {
          return {
            outcome: "not_found",
            status: state.status,
            mode,
            accepted: false,
            reason: Some("session_unavailable"),
          }
        }
        apply_media_terminal(state, next)
        self.finalize_media_terminal(state)
        {
          outcome: "accepted",
          status: previous_status,
          mode,
          accepted: true,
          reason: Some("provider_cancel_before_submit"),
        }
      }
      @session.JobRecordAlreadyTerminal => {
        {
          outcome: "already_terminal",
          status: state.status,
          mode,
          accepted: false,
          reason: None,
        }
      }
      @session.JobRecordFailed => {
        {
          outcome: "persist_failed",
          status: state.status,
          mode,
          accepted: false,
          reason: Some("failed to persist media cancellation"),
        }
      }
    }
  } else {
    let candidate : MediaState = {
      ..state,
      status: "cancel_requested",
      cancel_reason: Some(effective_reason),
    }
    state.transition_pending = true
    let recorded = self.store.record_job_snapshot(candidate.snapshot(), None)
    state.transition_pending = false
    match recorded {
      @session.JobRecordRecorded => {
        if !self.is_generation_current(state.session_id, state.generation) {
          return {
            outcome: "not_found",
            status: state.status,
            mode,
            accepted: false,
            reason: Some("session_unavailable"),
          }
        }
        state.status = "cancel_requested"
        state.cancel_reason = Some(effective_reason)
        self.publish_media_updated(state)
        {
          outcome: "accepted",
          status: previous_status,
          mode,
          accepted: true,
          reason: Some("provider_cancel_pending_submit"),
        }
      }
      @session.JobRecordAlreadyTerminal => {
        {
          outcome: "already_terminal",
          status: state.status,
          mode,
          accepted: false,
          reason: None,
        }
      }
      @session.JobRecordFailed => {
        {
          outcome: "persist_failed",
          status: state.status,
          mode,
          accepted: false,
          reason: Some("failed to persist media cancellation"),
        }
      }
    }
  }
}

async fn Server::cancel_media_job_persisted(
  self : Server,
  job_id : String,
  reason : String,
) -> JobCancelOutcome {
  let decision = self.request_media_cancel(job_id, reason)
  if decision.accepted {
    JobCancelled
  } else if decision.outcome == "already_terminal" {
    JobCancelAlreadyTerminal
  } else if decision.outcome == "persist_failed" {
    JobCancelPersistFailed
  } else {
    JobCancelNotFound
  }
}

fn Server::cancel_media_jobs_for_session(self : Server, session_id : String) -> Unit {
  for _, state in self.media_jobs {
    if state.session_id == session_id && state.completed_at is None {
      state.cancel_reason = Some(
        sanitize_media_cancel_reason("session_deleted", state.provider),
      )
    }
  }
}

fn Server::cleanup_media_session(self : Server, session_id : String) -> Unit {
  let removed : Array[String] = []
  for job_id, state in self.media_jobs {
    if state.session_id == session_id {
      removed.push(job_id)
    }
  }
  for job_id in removed {
    self.media_jobs.remove(job_id)
  }
  if !removed.is_empty() {
    let kept : Array[String] = []
    for job_id in self.completed_media_ids {
      if !removed.contains(job_id) {
        kept.push(job_id)
      }
    }
    self.completed_media_ids.clear()
    for job_id in kept {
      self.completed_media_ids.push(job_id)
    }
  }
  let mut index = 0
  while index < self.pending_media_jobs.length() {
    let item = self.pending_media_jobs[index]
    if item.state.session_id == session_id {
      let _ = self.pending_media_jobs.remove(index)
    } else {
      index = index + 1
    }
  }
  let prefix = session_id + "\n"
  let keys : Array[String] = []
  for key, _ in self.media_idempotency {
    if key.has_prefix(prefix) {
      keys.push(key)
    }
  }
  for key in keys {
    self.media_idempotency.remove(key)
  }
}

async fn Server::complete_pending_media_submit(
  self : Server,
  state : MediaState,
  handle : @media.MediaProviderHandle,
) -> Unit {
  wait_media_transition(state)
  if state.completed_at is Some(_) ||
    !self.is_generation_current(state.session_id, state.generation) {
    return
  }
  let provider_mode = state.capability.cancel_mode == "provider"
  let cancel_requested = match state.cancel_reason {
    Some(value) => Some(value)
    None =>
      if provider_mode && state.status == "cancel_requested" {
        Some("cancelled_by_client")
      } else {
        None
      }
  }
  let poll_delay = @media.normalize_media_poll_delay(handle.poll_after_ms)
  if cancel_requested is Some(_) && !provider_mode {
    let clean_reason = match cancel_requested {
      Some(value) =>
        sanitize_media_cancel_reason(value, state.provider)
      None => "cancelled_by_client"
    }
    let candidate : MediaState = {
      ..state,
      provider_handle: Some(handle),
      cancel_reason: Some(clean_reason),
    }
    let next = prepare_media_terminal(candidate, JobCancelled, @env.now())
    state.transition_pending = true
    let recorded = self.store.record_job_snapshot(next.snapshot(), None)
    state.transition_pending = false
    match recorded {
      @session.JobRecordRecorded => {
        apply_media_terminal(state, next)
        self.finalize_media_terminal(state)
      }
      @session.JobRecordAlreadyTerminal => ()
      @session.JobRecordFailed =>
        self.finish_media_job(state, JobCancelled)
    }
    return
  }
  if provider_mode && cancel_requested is Some(_) {
    let clean_reason = match cancel_requested {
      Some(value) =>
        sanitize_media_cancel_reason(value, state.provider)
      None => "cancelled_by_client"
    }
    let candidate : MediaState = {
      ..state,
      status: "cancel_requested",
      cancel_reason: Some(clean_reason),
      provider_handle: Some(handle),
    }
    state.transition_pending = true
    let recorded = self.store.record_job_snapshot(candidate.snapshot(), None)
    state.transition_pending = false
    match recorded {
      @session.JobRecordRecorded => {
        if !self.is_generation_current(state.session_id, state.generation) {
          return
        }
        state.status = "cancel_requested"
        state.cancel_reason = Some(clean_reason)
        state.provider_handle = Some(handle)
        self.publish_media_updated(state, poll_after_ms=poll_delay)
        let decision = self.cancel_provider_state(state, clean_reason)
        if state.completed_at is None && decision.outcome != "accepted" {
          if decision.outcome == "unsupported" {
            state.status = "submitted"
            state.cancel_reason = None
            self.publish_media_updated(state)
          } else if decision.outcome != "persist_failed" {
            state.status = "submitted"
            self.publish_media_updated(state)
          }
        }
      }
      _ =>
        self.finish_media_job(
          state,
          JobFailed(
            media_state_failure(
              "内部错误：无法保存媒体任务状态，请重试。",
              "internal_error",
            ),
          ),
        )
    }
  } else {
    let candidate : MediaState = {
      ..state,
      status: "submitted",
      progress: None,
      provider_handle: Some(handle),
    }
    state.transition_pending = true
    let recorded = self.store.record_job_snapshot(candidate.snapshot(), None)
    state.transition_pending = false
    match recorded {
      @session.JobRecordRecorded => {
        if !self.is_generation_current(state.session_id, state.generation) {
          return
        }
        state.status = "submitted"
        state.progress = None
        state.provider_handle = Some(handle)
        self.publish_media_updated(state, poll_after_ms=poll_delay)
      }
      _ =>
        self.finish_media_job(
          state,
          JobFailed(
            media_state_failure(
              "内部错误：无法保存媒体任务状态，请重试。",
              "internal_error",
            ),
          ),
        )
    }
  }
}

pub async fn Server::complete_media_job(self : Server, job : MediaJob) -> Unit {
  let state = job.state
  wait_media_transition(state)
  if state.status != "queued" ||
    !self.is_generation_current(state.session_id, state.generation) {
    return
  }
  let is_cancelled = () => state.cancel_reason is Some(_) ||
    !self.is_generation_current(state.session_id, state.generation) ||
    self.is_shutdown_requested()
  if is_cancelled() {
    self.finish_media_job(state, JobCancelled)
    return
  }
  state.status = "running"
  state.started_at = Some(@env.now())
  state.transition_pending = true
  let started = match self.store.record_job_snapshot(state.snapshot(), None) {
    @session.JobRecordRecorded => true
    _ => false
  }
  state.transition_pending = false
  if !started {
    self.finish_media_job(
      state,
      JobFailed(
        media_state_failure(
          "内部错误：无法保存媒体任务启动状态，请重试。",
          "internal_error",
        ),
      ),
    )
    return
  }
  self.emit_event(
    state.session_id,
    state.generation,
    "media/started",
    state.snapshot(),
  )
  let submitted = try {
    (state.adapter.submit)({
      provider: state.provider,
      capability: state.capability,
      request: state.request,
      session_dir: self.session_directory(state.session_id),
      stem: state.job_id,
      is_cancelled,
      timeout_ms: @media.default_media_timeout_ms,
    })
  } catch {
    _ =>
      @media.MediaSubmitResult::Failed(
        media_state_failure(
          "媒体 Provider 适配器执行失败。",
          "internal_error",
        ),
      )
  }
  wait_media_transition(state)
  if state.completed_at is Some(_) ||
    !self.is_generation_current(state.session_id, state.generation) {
    return
  }
  match submitted {
    @media.MediaSubmitResult::Completed(payloads) => {
      state.transition_pending = true
      let stored = @media.materialize_media_artifacts(
        state.request.kind,
        payloads,
        self.session_directory(state.session_id),
        state.job_id,
        state.capability.artifact_types,
        is_cancelled,
      )
      state.transition_pending = false
      match stored {
        @media.ArtifactMaterializeOutcome::Stored(artifacts) =>
          self.finish_media_job(state, JobCompleted(artifacts))
        @media.ArtifactMaterializeOutcome::Cancelled =>
          self.finish_media_job(state, JobCancelled)
        @media.ArtifactMaterializeOutcome::Failed(failure) =>
          self.finish_media_job(state, JobFailed(failure))
      }
    }
    @media.MediaSubmitResult::Pending(raw_handle) =>
      match @media.validate_media_provider_handle(raw_handle) {
        Ok(handle) =>
          self.complete_pending_media_submit(state, handle)
        Err(_) =>
          self.finish_media_job(
            state,
            JobFailed(
              media_state_failure(
                "Provider 返回了无效的任务句柄。",
                "invalid_response",
              ),
            ),
          )
      }
    @media.MediaSubmitResult::Cancelled =>
      self.finish_media_job(state, JobCancelled)
    @media.MediaSubmitResult::Failed(failure) =>
      if is_cancelled() {
        self.finish_media_job(state, JobCancelled)
      } else {
        self.finish_media_job(state, JobFailed(failure))
      }
  }
}

fn update_media_progress(
  state : MediaState,
  percent : Int?,
) -> Bool {
  match percent {
    None => false
    Some(value) =>
      match @media.MediaProgress::new(value) {
        None => false
        Some(progress) => {
          let changed = match state.progress {
            Some(current) => current.percent != progress.percent
            None => true
          }
          if changed {
            state.progress = Some(progress)
          }
          changed
        }
      }
  }
}

pub async fn Server::poll_media_job(self : Server, job_id : String) -> Unit {
  let state = match self.media_jobs.get(job_id) {
    Some(state) => state
    None => return
  }
  wait_media_transition(state)
  if state.completed_at is Some(_) ||
    !self.is_generation_current(state.session_id, state.generation) {
    return
  }
  let handle = match state.provider_handle {
    Some(handle) => handle
    None => return
  }
  if state.status != "submitted" && state.status != "running" &&
    state.status != "cancel_requested" {
    return
  }
  if state.capability.cancel_mode != "provider" &&
    state.cancel_reason is Some(_) {
    self.finish_media_job(state, JobCancelled)
    return
  }
  if state.capability.cancel_mode == "provider" &&
    (state.status != "cancel_requested" || !state.cancel_sent) {
    match state.cancel_reason {
      Some(reason) => {
        let decision = self.cancel_provider_state(state, reason)
        if state.completed_at is Some(_) || decision.outcome == "accepted" {
          return
        }
        if decision.outcome == "unsupported" {
          state.cancel_reason = None
          if state.status == "cancel_requested" {
            state.status = "submitted"
          }
          self.publish_media_updated(state)
        }
      }
      None => ()
    }
  }
  let is_cancelled = () => state.completed_at is Some(_) ||
    (state.cancel_reason is Some(_) &&
    state.capability.cancel_mode != "provider") ||
    !self.is_generation_current(state.session_id, state.generation) ||
    self.is_shutdown_requested()
  let polled = try {
    (state.adapter.poll)({
      provider: state.provider,
      capability: state.capability,
      handle,
      request: state.request,
      is_cancelled,
    })
  } catch {
    _ =>
      @media.MediaPollResult::Failed(
        media_state_failure(
          "媒体 Provider 轮询适配器执行失败。",
          "internal_error",
        ),
      )
  }
  wait_media_transition(state)
  if state.completed_at is Some(_) ||
    !self.is_generation_current(state.session_id, state.generation) {
    return
  }
  if state.capability.cancel_mode != "provider" &&
    state.cancel_reason is Some(_) {
    self.finish_media_job(state, JobCancelled)
    return
  }
  match polled {
    @media.MediaPollResult::Pending(update) => {
      let delay = @media.normalize_media_poll_delay(update.poll_after_ms)
      if update_media_progress(state, update.percent) {
        self.publish_media_updated(state, poll_after_ms=delay)
      } else {
        schedule_media_poll_after(state, delay)
      }
    }
    @media.MediaPollResult::Running(update) => {
      let delay = @media.normalize_media_poll_delay(update.poll_after_ms)
      let mut changed = false
      if state.status == "submitted" {
        state.status = "running"
        changed = true
      }
      if update_media_progress(state, update.percent) {
        changed = true
      }
      if changed {
        self.publish_media_updated(state, poll_after_ms=delay)
      } else {
        schedule_media_poll_after(state, delay)
      }
    }
    @media.MediaPollResult::Completed(payloads) => {
      state.transition_pending = true
      let stored = @media.materialize_media_artifacts(
        state.request.kind,
        payloads,
        self.session_directory(state.session_id),
        state.job_id,
        state.capability.artifact_types,
        is_cancelled,
      )
      state.transition_pending = false
      match stored {
        @media.ArtifactMaterializeOutcome::Stored(artifacts) =>
          self.finish_media_job(state, JobCompleted(artifacts))
        @media.ArtifactMaterializeOutcome::Cancelled =>
          self.finish_media_job(state, JobCancelled)
        @media.ArtifactMaterializeOutcome::Failed(failure) =>
          self.finish_media_job(state, JobFailed(failure))
      }
    }
    @media.MediaPollResult::Failed(failure) =>
      self.finish_media_job(state, JobFailed(failure))
    @media.MediaPollResult::Cancelled => {
      if state.cancel_reason is None {
        state.cancel_reason = Some("provider_cancelled")
      }
      self.finish_media_job(state, JobCancelled)
    }
    @media.MediaPollResult::Expired =>
      self.finish_media_job(state, JobExpired)
  }
}

pub async fn Server::poll_media_jobs(self : Server) -> Unit {
  let now = @env.now()
  let ids : Array[String] = []
  for job_id, state in self.media_jobs {
    if state.completed_at is None && !state.transition_pending &&
      state.provider_handle is Some(_) &&
      (state.status == "submitted" || state.status == "running" ||
      state.status == "cancel_requested") {
      let due = match state.next_poll_at {
        Some(value) =>
          if state.capability.cancel_mode != "provider" &&
            state.cancel_reason is Some(_) {
            now
          } else {
            value
          }
        None => now
      }
      if now >= due {
        ids.push(job_id)
      }
    }
  }
  for job_id in ids {
    self.poll_media_job(job_id)
  }
}

pub fn Server::next_media_poll_delay_ms(self : Server) -> Int? {
  let now = @env.now()
  let mut earliest : UInt64? = None
  for _, state in self.media_jobs {
    if state.completed_at is None && !state.transition_pending &&
      state.provider_handle is Some(_) &&
      (state.status == "submitted" || state.status == "running" ||
      state.status == "cancel_requested") {
      let due = match state.next_poll_at {
        Some(value) =>
          if state.capability.cancel_mode != "provider" &&
            state.cancel_reason is Some(_) {
            now
          } else {
            value
          }
        None => now
      }
      let current = match earliest {
        Some(value) => value
        None => due
      }
      if earliest is None || due < current {
        earliest = Some(due)
      }
    }
  }
  match earliest {
    Some(due) => if due <= now { Some(0) } else { Some((due - now).to_int()) }
    None => None
  }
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
    let capabilities = self.media_capabilities()
    let entries : Array[Json] = []
    for operation in [
      @media.MediaOperation::ImageGeneration,
      @media.MediaOperation::ImageEdit,
      @media.MediaOperation::ImageVariation,
      @media.MediaOperation::VideoGeneration,
    ] {
      let matching : Array[@media.MediaProviderCapability] = []
      for capability in capabilities {
        if media_operations_include(capability.operations, operation) {
          matching.push(capability)
        }
      }
      let kind_entries : Array[(String, Json)] = [
        ("kind", Json::string(operation.wire_name())),
        ("supported", Json::boolean(!matching.is_empty())),
        ("method", Json::string(operation.operation_method())),
      ]
      if matching.is_empty() {
        let reason = if media_operations_include(
          [@media.MediaOperation::ImageGeneration],
          operation,
        ) &&
          !self.has_declared_media_operation(
            operation.kind(),
            operation,
          ) {
          "provider_not_configured"
        } else {
          "provider_contract_unavailable"
        }
        kind_entries.push(("reason", Json::string(reason)))
      } else {
        kind_entries.push((
          "models",
          Json::array(matching.map(capability => capability.to_json())),
        ))
      }
      entries.push(make_object(kind_entries))
    }
    return Some(success_response(id, make_object([
      ("kinds", Json::array(entries)),
    ])))
  }
  if method_name == "media/edit" {
    return Some(
      self.handle_legacy_media_generate(
        id,
        params,
        @media.MediaOperation::ImageEdit,
      ),
    )
  }
  if method_name == "media/variation" {
    return Some(
      self.handle_legacy_media_generate(
        id,
        params,
        @media.MediaOperation::ImageVariation,
      ),
    )
  }
  if method_name == "media/video" {
    return Some(
      self.handle_legacy_media_generate(
        id,
        params,
        @media.MediaOperation::VideoGeneration,
      ),
    )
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
  let decision = self.request_media_cancel(job_id, reason)
  if decision.outcome == "persist_failed" {
    return Some(error_response(
      id,
      err_internal_error,
      "internal_error: failed to persist media cancellation",
      make_object([
        ("component", Json::string("media")),
        ("jobId", Json::string(job_id)),
      ]),
    ))
  }
  let cancel_entries : Array[(String, Json)] = [
    ("mode", Json::string(decision.mode)),
    ("accepted", Json::boolean(decision.accepted)),
  ]
  match decision.reason {
    Some(value) => cancel_entries.push(("reason", Json::string(value)))
    None => ()
  }
  Some(success_response(id, make_object([
    ("jobId", Json::string(job_id)),
    ("cancelled", Json::boolean(decision.accepted)),
    ("status", Json::string(decision.status)),
    ("cancel", make_object(cancel_entries)),
  ])))
}
