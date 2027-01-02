pub fn make_json_object(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

pub fn json_int(value : Int) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

pub(all) struct ProviderModel {
  id : String
  context_window : Int
  max_output : Int
  capabilities : Array[String]
  token_counter : String
  token_counter_explicit : Bool
}

pub(all) struct ProviderRequestOptions {
  temperature : Json?
  top_p : Json?
  max_output_tokens : Json?
  reasoning_effort : String?
  tool_choice : Json?
  response_format : Json?
  prompt_cache : String?
  parallel_tool_calls : Bool?
  timeouts : RequestTimeouts?
}

pub(all) struct RequestTimeouts {
  connect_ms : Int
  first_content_ms : Int
  idle_ms : Int
  total_ms : Int
}

pub fn RequestTimeouts::default() -> RequestTimeouts {
  {
    connect_ms: 15000,
    first_content_ms: 90000,
    idle_ms: 120000,
    total_ms: 600000,
  }
}

pub fn ProviderRequestOptions::empty() -> ProviderRequestOptions {
  {
    temperature: None,
    top_p: None,
    max_output_tokens: None,
    reasoning_effort: None,
    tool_choice: None,
    response_format: None,
    prompt_cache: None,
    parallel_tool_calls: None,
    timeouts: None,
  }
}

pub fn ProviderModel::supports(self : ProviderModel, capability : String) -> Bool {
  self.capabilities.length() == 0 || self.capabilities.contains(capability)
}

pub(all) struct ProviderConfig {
  id : String
  kind : String
  base_url : String
  api_key : String
  models : Array[ProviderModel]
  headers : Map[String, String]
}

pub let media_protocol_family_openai_images : String = "openai-images"

pub fn is_valid_media_cancel_mode(mode : String) -> Bool {
  mode == "core" || mode == "provider" || mode == "unsupported"
}

pub(all) struct MediaOptionConstraint {
  key : String
  value_type : String
  required : Bool
  enum_values : Array[String]
  minimum : Int?
  maximum : Int?
  min_length : Int?
  max_length : Int?
  description : String?
}

pub fn MediaOptionConstraint::to_json(
  self : MediaOptionConstraint,
) -> Json {
  let entries : Array[(String, Json)] = [
    ("type", Json::string(self.value_type)),
  ]
  if self.required {
    entries.push(("required", Json::boolean(true)))
  }
  if !self.enum_values.is_empty() {
    entries.push(
      (
        "enum",
        Json::array(self.enum_values.map(value => Json::string(value))),
      ),
    )
  }
  if self.minimum is Some(value) {
    entries.push(("minimum", json_int(value)))
  }
  if self.maximum is Some(value) {
    entries.push(("maximum", json_int(value)))
  }
  if self.min_length is Some(value) {
    entries.push(("minLength", json_int(value)))
  }
  if self.max_length is Some(value) {
    entries.push(("maxLength", json_int(value)))
  }
  if self.description is Some(value) {
    entries.push(("description", Json::string(value)))
  }
  make_json_object(entries)
}

pub fn MediaOptionConstraint::validate(
  self : MediaOptionConstraint,
  value : Json,
) -> Result[Json, String] {
  if self.value_type == "string" {
    let text = match value {
      String(text) => text
      _ => return Err("must be a string")
    }
    let length = text.char_length()
    if self.min_length is Some(limit) && length < limit {
      return Err("must be at least " + limit.to_string() + " characters")
    }
    if self.max_length is Some(limit) && length > limit {
      return Err("must be at most " + limit.to_string() + " characters")
    }
    if !self.enum_values.is_empty() && !self.enum_values.contains(text) {
      let allowed = self.enum_values.join(", ").to_string()
      return Err("must be one of: " + allowed)
    }
    return Ok(value)
  }
  if self.value_type == "integer" {
    let number : Double = match value {
      Number(number, ..) => number
      _ => return Err("must be an integer")
    }
    if number < -2147483648.0 || number > 2147483647.0 ||
      number != number.to_int().to_double() {
      return Err("must be a 32-bit integer")
    }
    let parsed = number.to_int()
    if self.minimum is Some(limit) && parsed < limit {
      return Err("must be at least " + limit.to_string())
    }
    if self.maximum is Some(limit) && parsed > limit {
      return Err("must be at most " + limit.to_string())
    }
    return Ok(value)
  }
  if self.value_type == "boolean" {
    match value {
      True | False => return Ok(value)
      _ => return Err("must be a boolean")
    }
  }
  Err("has an unsupported option schema type")
}

pub(all) struct MediaModelCapability {
  model_id : String
  protocol_family : String
  kinds : Array[String]
  operations : Array[String]
  cancel_mode : String
  artifact_types : Array[String]
  options_schema : Array[MediaOptionConstraint]
}

pub fn MediaModelCapability::options_schema_json(
  self : MediaModelCapability,
) -> Json {
  let fields : Map[String, Json] = Map([])
  for option in self.options_schema {
    fields.set(option.key, option.to_json())
  }
  Json::object(fields)
}

pub fn MediaModelCapability::to_json(
  self : MediaModelCapability,
) -> Json {
  make_json_object([
    ("id", Json::string(self.model_id)),
    ("protocolFamily", Json::string(self.protocol_family)),
    (
      "kinds",
      Json::array(self.kinds.map(value => Json::string(value))),
    ),
    (
      "operations",
      Json::array(self.operations.map(value => Json::string(value))),
    ),
    ("cancel", Json::string(self.cancel_mode)),
    (
      "artifactTypes",
      Json::array(self.artifact_types.map(value => Json::string(value))),
    ),
    ("optionsSchema", self.options_schema_json()),
  ])
}

pub fn ProviderConfig::find_model(
  self : ProviderConfig,
  model_id : String,
) -> ProviderModel? {
  let mut found : ProviderModel? = None
  for model in self.models {
    if found is None && model.id == model_id {
      found = Some(model)
    }
  }
  found
}

pub(all) struct ModelToolCall {
  id : String
  name : String
  arguments : String
}

pub(all) struct StreamResult {
  text : String
  reasoning : String
  reasoning_items : Array[Json]
  input_tokens : Int
  output_tokens : Int
  cache_read_tokens : Int
  cache_write_tokens : Int
  status : Int
  tool_calls : Array[ModelToolCall]
  provider_reason : String?
  usage_complete : Bool
  telemetry : ProviderTelemetry
}

pub(all) struct ProviderUsage {
  input_tokens : Int
  output_tokens : Int
  cache_read_tokens : Int
  cache_write_tokens : Int
  complete : Bool
}

pub(all) struct ProviderTelemetry {
  request_id : String?
  duration_ms : Int
  first_token_ms : Int?
  retries : Int
}

pub(all) struct ProviderFailure {
  message : String
  status : Int
  retryable : Bool
  category : String
  provider_code : String?
}

pub(all) enum ModelOutcome {
  Ok(StreamResult)
  Cancelled
  CancelledWithUsage(ProviderUsage)
  Failed(ProviderFailure)
  FailedWithUsage(ProviderFailure, ProviderUsage)
}

pub(all) struct ToolCallDeltaItem {
  index : Int
  id : String?
  name : String?
  arguments : String
}

pub(all) enum SseDelta {
  TextDelta(String)
  TextFinal(String)
  ReasoningDelta(String)
  ReasoningFinal(String)
  ReasoningItem(Json)
  ToolCallDelta(Int, String?, String?, String)
  ToolCallsDelta(Array[ToolCallDeltaItem])
  ToolCallFinal(Int, String?, String?, String)
  UsageDelta(Int?, Int?, Int?, Int?)
  Done
  Noop
  ErrorDelta(String)
}
