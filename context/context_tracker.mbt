pub(all) struct MeasurementAnchor {
  provider_id : String
  model_id : String
  measured_tokens : Int
  local_at_anchor : Int
}

pub(all) struct ContextTracker {
  provider_kind : String
  mut bound_provider_id : String
  bound_model_id : String
  profile : TokenCounterProfile
  profile_name : String
  counter_source : String
  mut system_tokens : Int
  mut tool_tokens : Int
  mut history_tokens : Int
  mut image_tokens : Int
  mut image_count : Int
  mut image_bytes : Int
  mut resolved_images : Int
  mut fallback_images : Int
  mut cache_read_tokens : Int
  mut cache_write_tokens : Int
  mut anchor : MeasurementAnchor?
  mut stale : Bool
  mut incomplete : Bool
  mut stale_provider : String
  mut stale_model : String
  mut stale_measured : Int
  mut stale_delta : Int
}

pub fn ContextTracker::new(
  provider_kind : String,
  model : @model.ProviderModel,
) -> ContextTracker {
  let profile = TokenCounterProfile::from_name(model.token_counter)
  {
    provider_kind: provider_kind,
    bound_provider_id: "",
    bound_model_id: model.id,
    profile,
    profile_name: profile.name(),
    counter_source: if model.token_counter_explicit {
      "model-profile"
    } else {
      "generic-fallback"
    },
    system_tokens: 0,
    tool_tokens: 0,
    history_tokens: 0,
    image_tokens: 0,
    image_count: 0,
    image_bytes: 0,
    resolved_images: 0,
    fallback_images: 0,
    cache_read_tokens: 0,
    cache_write_tokens: 0,
    anchor: None,
    stale: false,
    incomplete: false,
    stale_provider: "",
    stale_model: "",
    stale_measured: 0,
    stale_delta: 0,
  }
}

pub fn ContextTracker::bind_provider(
  self : ContextTracker,
  provider_id : String,
) -> Unit {
  self.bound_provider_id = provider_id
}

pub fn ContextTracker::adopt_prompt_baseline(
  self : ContextTracker,
  system_tokens : Int,
  tool_tokens : Int,
) -> Unit {
  self.system_tokens = non_negative(system_tokens)
  self.tool_tokens = non_negative(tool_tokens)
}

pub fn ContextTracker::mark_accounting_incomplete(self : ContextTracker) -> Unit {
  self.incomplete = true
}

pub fn ContextTracker::set_prompt(
  self : ContextTracker,
  system_text : String,
  tools : Array[Json],
) -> Unit {
  self.system_tokens = count_text_tokens(system_text, self.profile)
  self.tool_tokens = count_text_tokens(Json::array(tools).stringify(), self.profile)
}

fn tracker_message_tokens(
  profile : TokenCounterProfile,
  message : Json,
) -> Int {
  match message {
    Object(map) => {
      let cleaned = map.copy()
      cleaned.remove("attachments")
      count_text_tokens(Json::object(cleaned).stringify(), profile)
    }
    _ => count_text_tokens(message.stringify(), profile)
  }
}

fn tracker_image_stats(
  profile : TokenCounterProfile,
  provider_kind : String,
  messages : Array[Json],
) -> (Int, Int, Int, Int, Int) {
  let mut total_tokens = 0
  let mut count = 0
  let mut bytes = 0
  let mut resolved = 0
  let mut fallback = 0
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
                    let size_bytes = non_negative(
                      context_int_field(attachment, "sizeBytes"),
                    )
                    let width = context_int_field(attachment, "width")
                    let height = context_int_field(attachment, "height")
                    let detail = @model.effective_image_detail(
                      provider_kind,
                      context_string_field(attachment, "detail"),
                    )
                    count = count + 1
                    bytes = bytes + size_bytes
                    if width > 0 && height > 0 {
                      resolved = resolved + 1
                      total_tokens = total_tokens +
                        count_image_tokens(width, height, detail, profile)
                    } else {
                      fallback = fallback + 1
                      total_tokens = total_tokens + estimate_image_tokens(size_bytes)
                    }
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
  (total_tokens, count, bytes, resolved, fallback)
}

pub fn ContextTracker::add_messages(
  self : ContextTracker,
  messages : Array[Json],
) -> Unit {
  for message in messages {
    self.history_tokens = self.history_tokens +
      tracker_message_tokens(self.profile, message)
  }
  let (image_tokens, count, bytes, resolved, fallback) = tracker_image_stats(
    self.profile,
    self.provider_kind,
    messages,
  )
  self.image_tokens = self.image_tokens + image_tokens
  self.image_count = self.image_count + count
  self.image_bytes = self.image_bytes + bytes
  self.resolved_images = self.resolved_images + resolved
  self.fallback_images = self.fallback_images + fallback
}

pub fn ContextTracker::reset(
  self : ContextTracker,
  messages : Array[Json],
) -> Unit {
  self.history_tokens = 0
  self.image_tokens = 0
  self.image_count = 0
  self.image_bytes = 0
  self.resolved_images = 0
  self.fallback_images = 0
  self.cache_read_tokens = 0
  self.cache_write_tokens = 0
  self.anchor = None
  self.stale = false
  self.incomplete = false
  self.stale_provider = ""
  self.stale_model = ""
  self.stale_measured = 0
  self.stale_delta = 0
  self.add_messages(messages)
}

pub fn ContextTracker::mark_stale(self : ContextTracker) -> Unit {
  match self.anchor {
    Some(anchor) => {
      self.stale_provider = anchor.provider_id
      self.stale_model = anchor.model_id
      self.stale_measured = anchor.measured_tokens
      self.stale_delta = anchor.measured_tokens - anchor.local_at_anchor
    }
    None => ()
  }
  self.stale = true
  self.incomplete = true
  self.anchor = None
}

fn tracker_measurement_identity(
  provider_id : String,
  model_id : String,
) -> String {
  if provider_id.is_empty() {
    model_id
  } else {
    provider_id + "/" + model_id
  }
}

pub fn ContextTracker::reconcile(
  self : ContextTracker,
  provider_id : String,
  model_id : String,
  input_tokens : Int,
  cache_read_tokens : Int,
  cache_write_tokens : Int,
  cache_tokens_additive : Bool,
  usage_complete : Bool,
) -> Unit {
  let input = non_negative(input_tokens)
  let cache_read = non_negative(cache_read_tokens)
  let cache_write = non_negative(cache_write_tokens)
  let measured = if cache_tokens_additive {
    input + cache_read + cache_write
  } else {
    input
  }
  if !usage_complete || measured <= 0 {
    let had_anchor = match self.anchor {
      Some(_) => true
      None => self.stale
    }
    if had_anchor {
      self.mark_stale()
    } else {
      self.incomplete = true
    }
    return
  }
  if provider_id != self.bound_provider_id || model_id != self.bound_model_id {
    self.mark_stale()
    return
  }
  let local_value = self.local_total()
  self.anchor = Some({
    provider_id,
    model_id,
    measured_tokens: measured,
    local_at_anchor: local_value,
  })
  self.cache_read_tokens = cache_read
  self.cache_write_tokens = cache_write
  self.stale = false
  self.incomplete = false
  self.stale_provider = ""
  self.stale_model = ""
  self.stale_measured = 0
  self.stale_delta = 0
}

fn ContextTracker::local_total(self : ContextTracker) -> Int {
  self.system_tokens + self.tool_tokens + self.history_tokens + self.image_tokens
}

fn ContextTracker::image_accounting_source(self : ContextTracker) -> String {
  if self.image_count <= 0 {
    "none"
  } else if self.resolved_images > 0 && self.fallback_images > 0 {
    "mixed"
  } else if self.fallback_images > 0 {
    "bytes-fallback"
  } else {
    "resolution-detail"
  }
}

pub fn ContextTracker::budget(
  self : ContextTracker,
  model : @model.ProviderModel,
) -> ContextBudget {
  if model.id != self.bound_model_id ||
    TokenCounterProfile::from_name(model.token_counter).name() != self.profile_name {
    self.mark_stale()
  }
  let local_value = self.local_total()
  let reserved = if model.max_output > 0 { model.max_output } else { 0 }
  let effective = if model.context_window > 0 {
    non_negative(model.context_window - reserved)
  } else {
    0
  }
  let window_known = model.context_window > 0
  let complete = !self.incomplete
  let mut measurement_source = "none"
  let mut measurement_model = ""
  let mut measurement_provider_id = ""
  let mut measurement_model_id = ""
  let mut measured_prompt = 0
  let mut incremental = 0
  let mut calibration_delta = 0
  let mut used = local_value
  let mut source = if window_known { "core-estimate" } else { "unknown" }
  let mut estimated = true
  match self.anchor {
    Some(anchor) if complete => {
      measurement_source = "provider-usage"
      measurement_model = tracker_measurement_identity(
        anchor.provider_id,
        anchor.model_id,
      )
      measurement_provider_id = anchor.provider_id
      measurement_model_id = anchor.model_id
      measured_prompt = anchor.measured_tokens
      incremental = non_negative(local_value - anchor.local_at_anchor)
      calibration_delta = anchor.measured_tokens - anchor.local_at_anchor
      used = anchor.measured_tokens + incremental
      source = if window_known { "provider-usage" } else { "unknown" }
      estimated = incremental > 0
    }
    _ => {
      if self.stale {
        measurement_source = "stale"
        measurement_model = tracker_measurement_identity(
          self.stale_provider,
          self.stale_model,
        )
        measurement_provider_id = self.stale_provider
        measurement_model_id = self.stale_model
        measured_prompt = self.stale_measured
        calibration_delta = self.stale_delta
      }
    }
  }
  let remaining = if complete && window_known {
    bounded_remaining(effective, used)
  } else {
    0
  }
  if !complete {
    used = 0
    source = "unknown"
    estimated = true
  }
  {
    window_tokens: model.context_window,
    effective_window_tokens: effective,
    used_tokens: used,
    remaining_tokens: remaining,
    system_tokens: self.system_tokens,
    tool_tokens: self.tool_tokens,
    history_tokens: self.history_tokens,
    image_tokens: self.image_tokens,
    image_count: self.image_count,
    image_bytes: self.image_bytes,
    image_tokens_estimated: self.image_count > 0,
    cache_read_tokens: self.cache_read_tokens,
    cache_write_tokens: self.cache_write_tokens,
    compression_before_tokens: 0,
    compression_after_tokens: 0,
    compression_savings_tokens: 0,
    reserved_output_tokens: reserved,
    estimated,
    source,
    window_source: if window_known { "configured" } else { "unknown" },
    measurement_source,
    counter_profile: self.profile_name,
    counter_source: self.counter_source,
    measurement_model,
    snapshot_model: tracker_measurement_identity(
      self.bound_provider_id,
      model.id,
    ),
    measurement_provider_id,
    measurement_model_id,
    snapshot_provider_id: self.bound_provider_id,
    snapshot_model_id: model.id,
    estimated_prompt_tokens: local_value,
    measured_prompt_tokens: measured_prompt,
    incremental_tokens: incremental,
    calibration_delta_tokens: calibration_delta,
    next_request_budget_tokens: remaining,
    image_accounting_source: self.image_accounting_source(),
    accounting_complete: complete,
  }
}

pub fn estimate_context(
  system_text : String,
  messages : Array[Json],
  tools : Array[Json],
  model : @model.ProviderModel,
) -> ContextBudget {
  estimate_context_for_provider(
    "openai-compatible",
    system_text,
    messages,
    tools,
    model,
  )
}

pub fn estimate_context_for_provider(
  provider_kind : String,
  system_text : String,
  messages : Array[Json],
  tools : Array[Json],
  model : @model.ProviderModel,
) -> ContextBudget {
  let tracker = ContextTracker::new(provider_kind, model)
  tracker.set_prompt(system_text, tools)
  tracker.add_messages(messages)
  tracker.budget(model)
}
