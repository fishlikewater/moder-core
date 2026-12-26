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

fn image_tokens_in_messages(messages : Array[Json]) -> Int {
  let mut total = 0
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
                    total = total + estimate_image_tokens(
                      context_int_field(attachment, "sizeBytes"),
                    )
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
  total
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
  reserved_output_tokens : Int
  estimated : Bool
  source : String
}

pub fn estimate_context(
  system_text : String,
  messages : Array[Json],
  tools : Array[Json],
  model : @model.ProviderModel,
) -> ContextBudget {
  let system_tokens = estimate_tokens(system_text)
  let tool_tokens = estimate_tokens(Json::array(tools).stringify())
  let meter = ContextMeter::new()
  meter.add_messages(messages)
  meter.budget(system_tokens, tool_tokens, model)
}

pub(all) struct ContextMeter {
  mut history_tokens : Int
  mut image_tokens : Int
}

pub fn ContextMeter::new() -> ContextMeter {
  { history_tokens: 0, image_tokens: 0 }
}

pub fn ContextMeter::add_messages(
  self : ContextMeter,
  messages : Array[Json],
) -> Unit {
  for message in messages {
    self.history_tokens = self.history_tokens +
      estimate_tokens(message.stringify())
  }
  self.image_tokens = self.image_tokens + image_tokens_in_messages(messages)
}

pub fn ContextMeter::reset(self : ContextMeter, messages : Array[Json]) -> Unit {
  self.history_tokens = 0
  self.image_tokens = 0
  self.add_messages(messages)
}

pub fn ContextMeter::budget(
  self : ContextMeter,
  system_tokens : Int,
  tool_tokens : Int,
  model : @model.ProviderModel,
) -> ContextBudget {
  let history_tokens = self.history_tokens
  let image_tokens = self.image_tokens
  let estimated_used = system_tokens + tool_tokens + history_tokens + image_tokens
  let reserved = if model.max_output > 0 { model.max_output } else { 0 }
  let effective = if model.context_window > 0 {
    non_negative(model.context_window - reserved)
  } else {
    0
  }
  {
    window_tokens: model.context_window,
    effective_window_tokens: effective,
    used_tokens: estimated_used,
    remaining_tokens: bounded_remaining(effective, estimated_used),
    system_tokens: system_tokens,
    tool_tokens: tool_tokens,
    history_tokens: history_tokens,
    image_tokens: image_tokens,
    reserved_output_tokens: reserved,
    estimated: true,
    source: if model.context_window > 0 { "core-estimate" } else { "unknown" },
  }
}

pub fn ContextBudget::reconcile(
  self : ContextBudget,
  input_tokens : Int,
) -> ContextBudget {
  if input_tokens <= 0 {
    return self
  }
  {
    ..self,
    used_tokens: input_tokens,
    remaining_tokens: bounded_remaining(self.effective_window_tokens, input_tokens),
    estimated: false,
    source: if self.window_tokens > 0 { "provider-usage" } else { "unknown" },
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
  map.set("reservedOutputTokens", @model.json_int(self.reserved_output_tokens))
  map.set("estimated", Json::boolean(self.estimated))
  map.set("source", Json::string(self.source))
  Json::object(map)
}
