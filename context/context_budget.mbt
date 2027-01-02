fn context_int_field(obj_map : Map[String, Json], key : String) -> Int {
  match obj_map.get(key) {
    Some(Number(value, ..)) => value.to_int64().to_int()
    _ => 0
  }
}

fn context_string_field(obj_map : Map[String, Json], key : String) -> String {
  match obj_map.get(key) {
    Some(String(value)) => value
    _ => ""
  }
}

fn non_negative(value : Int) -> Int {
  if value < 0 { 0 } else { value }
}

fn bounded_remaining(window : Int, used : Int) -> Int {
  if window <= 0 {
    0
  } else if used >= window {
    0
  } else {
    window - used
  }
}

pub fn estimate_image_tokens(size_bytes : Int) -> Int {
  let size = non_negative(size_bytes)
  if size <= 0 {
    256
  } else {
    let estimated = (size + 2047) / 2048
    if estimated < 256 {
      256
    } else if estimated > 4096 {
      4096
    } else {
      estimated
    }
  }
}

pub(all) struct ContextBudget {
  window_tokens : Int
  effective_window_tokens : Int
  used_tokens : Int
  remaining_tokens : Int
  system_tokens : Int
  tool_tokens : Int
  history_tokens : Int
  image_tokens : Int
  image_count : Int
  image_bytes : Int
  image_tokens_estimated : Bool
  cache_read_tokens : Int
  cache_write_tokens : Int
  compression_before_tokens : Int
  compression_after_tokens : Int
  compression_savings_tokens : Int
  reserved_output_tokens : Int
  estimated : Bool
  source : String
  window_source : String
  measurement_source : String
  counter_profile : String
  counter_source : String
  measurement_model : String
  snapshot_model : String
  measurement_provider_id : String
  measurement_model_id : String
  snapshot_provider_id : String
  snapshot_model_id : String
  estimated_prompt_tokens : Int
  measured_prompt_tokens : Int
  incremental_tokens : Int
  calibration_delta_tokens : Int
  next_request_budget_tokens : Int
  image_accounting_source : String
  accounting_complete : Bool
}

pub fn ContextBudget::reconcile(
  self : ContextBudget,
  input_tokens : Int,
) -> ContextBudget {
  self.reconcile_usage(input_tokens, 0, 0)
}

pub fn ContextBudget::reconcile_usage(
  self : ContextBudget,
  input_tokens : Int,
  cache_read_tokens : Int,
  cache_write_tokens : Int,
) -> ContextBudget {
  self.reconcile_provider_usage(
    input_tokens,
    cache_read_tokens,
    cache_write_tokens,
    false,
  )
}

pub fn ContextBudget::reconcile_provider_usage(
  self : ContextBudget,
  input_tokens : Int,
  cache_read_tokens : Int,
  cache_write_tokens : Int,
  cache_tokens_additive : Bool,
) -> ContextBudget {
  let input = non_negative(input_tokens)
  let cache_read = non_negative(cache_read_tokens)
  let cache_write = non_negative(cache_write_tokens)
  let used = if cache_tokens_additive {
    input + cache_read + cache_write
  } else {
    input
  }
  if used <= 0 {
    return self
  }
  {
    ..self,
    used_tokens: used,
    remaining_tokens: bounded_remaining(self.effective_window_tokens, used),
    next_request_budget_tokens: bounded_remaining(
      self.effective_window_tokens,
      used,
    ),
    cache_read_tokens: cache_read,
    cache_write_tokens: cache_write,
    estimated: false,
    source: if self.window_tokens > 0 { "provider-usage" } else { "unknown" },
    measurement_source: "provider-usage",
    measured_prompt_tokens: used,
    incremental_tokens: 0,
    calibration_delta_tokens: used - self.estimated_prompt_tokens,
    accounting_complete: true,
  }
}

pub fn ContextBudget::with_compression(
  self : ContextBudget,
  before_tokens : Int,
  after_tokens : Int,
) -> ContextBudget {
  let before = non_negative(before_tokens)
  let after = non_negative(after_tokens)
  {
    ..self,
    compression_before_tokens: before,
    compression_after_tokens: after,
    compression_savings_tokens: non_negative(before - after),
  }
}

pub fn ContextBudget::to_json(self : ContextBudget) -> Json {
  let map : Map[String, Json] = Map([])
  map.set("windowTokens", @model.json_int(self.window_tokens))
  map.set("effectiveWindowTokens", @model.json_int(self.effective_window_tokens))
  map.set("usedTokens", @model.json_int(self.used_tokens))
  map.set("remainingTokens", @model.json_int(self.remaining_tokens))
  map.set("systemTokens", @model.json_int(self.system_tokens))
  map.set("toolTokens", @model.json_int(self.tool_tokens))
  map.set("historyTokens", @model.json_int(self.history_tokens))
  map.set("imageTokens", @model.json_int(self.image_tokens))
  map.set("imageCount", @model.json_int(self.image_count))
  map.set("imageBytes", @model.json_int(self.image_bytes))
  map.set("imageTokensEstimated", Json::boolean(self.image_tokens_estimated))
  map.set("cacheReadTokens", @model.json_int(self.cache_read_tokens))
  map.set("cacheWriteTokens", @model.json_int(self.cache_write_tokens))
  map.set("compressionBeforeTokens", @model.json_int(self.compression_before_tokens))
  map.set("compressionAfterTokens", @model.json_int(self.compression_after_tokens))
  map.set("compressionSavingsTokens", @model.json_int(self.compression_savings_tokens))
  map.set("reservedOutputTokens", @model.json_int(self.reserved_output_tokens))
  map.set("estimated", Json::boolean(self.estimated))
  map.set("source", Json::string(self.source))
  map.set("windowSource", Json::string(self.window_source))
  map.set("measurementSource", Json::string(self.measurement_source))
  map.set("counterProfile", Json::string(self.counter_profile))
  map.set("counterSource", Json::string(self.counter_source))
  map.set("measurementModel", Json::string(self.measurement_model))
  map.set("snapshotModel", Json::string(self.snapshot_model))
  map.set("measurementProviderId", Json::string(self.measurement_provider_id))
  map.set("measurementModelId", Json::string(self.measurement_model_id))
  map.set("snapshotProviderId", Json::string(self.snapshot_provider_id))
  map.set("snapshotModelId", Json::string(self.snapshot_model_id))
  map.set("estimatedPromptTokens", @model.json_int(self.estimated_prompt_tokens))
  map.set("measuredPromptTokens", @model.json_int(self.measured_prompt_tokens))
  map.set("incrementalTokens", @model.json_int(self.incremental_tokens))
  map.set("calibrationDeltaTokens", @model.json_int(self.calibration_delta_tokens))
  map.set("nextRequestBudgetTokens", @model.json_int(self.next_request_budget_tokens))
  map.set("imageAccountingSource", Json::string(self.image_accounting_source))
  map.set("accountingComplete", Json::boolean(self.accounting_complete))
  Json::object(map)
}

pub(all) struct ContextMeter {
  mut history_tokens : Int
  mut image_tokens : Int
  mut image_count : Int
  mut image_bytes : Int
}

pub fn ContextMeter::new() -> ContextMeter {
  { history_tokens: 0, image_tokens: 0, image_count: 0, image_bytes: 0 }
}

fn message_tokens_without_attachments(message : Json) -> Int {
  match message {
    Object(map) => {
      let cleaned = map.copy()
      cleaned.remove("attachments")
      count_text_tokens(Json::object(cleaned).stringify(), GenericV1)
    }
    _ => count_text_tokens(message.stringify(), GenericV1)
  }
}

fn image_stats_in_messages(messages : Array[Json]) -> (Int, Int, Int) {
  let mut total_tokens = 0
  let mut count = 0
  let mut bytes = 0
  for message in messages {
    match message {
      Object(map) =>
        match map.get("attachments") {
          Some(Array(items)) =>
            for item in items {
              match item {
                Object(attachment) => {
                  let mime = context_string_field(attachment, "mime").to_lower()
                  if mime.has_prefix("image/") {
                    let size_bytes = non_negative(context_int_field(attachment, "sizeBytes"))
                    count = count + 1
                    bytes = bytes + size_bytes
                    total_tokens = total_tokens + estimate_image_tokens(size_bytes)
                  }
                }
                _ => ()
              }
            }
          _ => ()
        }
      _ => ()
    }
  }
  (total_tokens, count, bytes)
}

pub fn ContextMeter::add_messages(
  self : ContextMeter,
  messages : Array[Json],
) -> Unit {
  for message in messages {
    self.history_tokens = self.history_tokens + message_tokens_without_attachments(message)
  }
  let (image_tokens, image_count, image_bytes) = image_stats_in_messages(messages)
  self.image_tokens = self.image_tokens + image_tokens
  self.image_count = self.image_count + image_count
  self.image_bytes = self.image_bytes + image_bytes
}

pub fn ContextMeter::reset(self : ContextMeter, messages : Array[Json]) -> Unit {
  self.history_tokens = 0
  self.image_tokens = 0
  self.image_count = 0
  self.image_bytes = 0
  self.add_messages(messages)
}

pub fn ContextMeter::budget(
  self : ContextMeter,
  system_tokens : Int,
  tool_tokens : Int,
  model : @model.ProviderModel,
) -> ContextBudget {
  let estimated_used = system_tokens + tool_tokens + self.history_tokens +
    self.image_tokens
  let reserved = if model.max_output > 0 { model.max_output } else { 0 }
  let effective = if model.context_window > 0 {
    non_negative(model.context_window - reserved)
  } else {
    0
  }
  let remaining = bounded_remaining(effective, estimated_used)
  {
    window_tokens: model.context_window,
    effective_window_tokens: effective,
    used_tokens: estimated_used,
    remaining_tokens: remaining,
    system_tokens: system_tokens,
    tool_tokens: tool_tokens,
    history_tokens: self.history_tokens,
    image_tokens: self.image_tokens,
    image_count: self.image_count,
    image_bytes: self.image_bytes,
    image_tokens_estimated: self.image_count > 0,
    cache_read_tokens: 0,
    cache_write_tokens: 0,
    compression_before_tokens: 0,
    compression_after_tokens: 0,
    compression_savings_tokens: 0,
    reserved_output_tokens: reserved,
    estimated: true,
    source: if model.context_window > 0 { "core-estimate" } else { "unknown" },
    window_source: if model.context_window > 0 { "configured" } else { "unknown" },
    measurement_source: "none",
    counter_profile: "generic-v1",
    counter_source: "generic-fallback",
    measurement_model: "",
    snapshot_model: model.id,
    measurement_provider_id: "",
    measurement_model_id: "",
    snapshot_provider_id: "",
    snapshot_model_id: model.id,
    estimated_prompt_tokens: estimated_used,
    measured_prompt_tokens: 0,
    incremental_tokens: 0,
    calibration_delta_tokens: 0,
    next_request_budget_tokens: remaining,
    image_accounting_source: if self.image_count > 0 { "bytes-fallback" } else { "none" },
    accounting_complete: true,
  }
}
