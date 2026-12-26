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
  telemetry : ProviderTelemetry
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
  Failed(ProviderFailure)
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
