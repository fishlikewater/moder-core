pub struct AgentRequest {
  config : ProviderConfig
  context_model : ProviderModel
  tools : Array[Json]
  options : ProviderRequestOptions
}

fn request_options_failure(message : String, code : String) -> ProviderFailure {
  {
    message: message,
    status: 0,
    retryable: false,
    category: "invalid_request",
    provider_code: Some(code),
  }
}

fn request_option_number(
  map : Map[String, Json],
  key : String,
  minimum : Double,
  maximum : Double,
) -> (Json?, ProviderFailure?) {
  match map.get(key) {
    None => (None, None)
    Some(value) =>
      match value {
        Number(number, ..) if number >= minimum && number <= maximum =>
          (Some(value), None)
        _ =>
          (
            None,
            Some(request_options_failure(
              "requestOptions." + key + " must be between " +
                minimum.to_string() + " and " + maximum.to_string(),
              "invalid_" + key,
            )),
          )
      }
  }
}

fn request_timeout_value(
  map : Map[String, Json],
  key : String,
) -> (Int?, ProviderFailure?) {
  match map.get(key) {
    None => (None, None)
    Some(Number(value, ..)) if value >= 1.0 && value <= 2147483647.0 &&
      value == value.to_int().to_double() =>
      (Some(value.to_int()), None)
    _ => (
      None,
      Some(request_options_failure(
        "requestOptions.timeouts." + key + " must be a positive integer",
        "invalid_timeout_" + key,
      )),
    )
  }
}

fn request_options_from_json(value : Json?) -> (ProviderRequestOptions, ProviderFailure?) {
  let options = ProviderRequestOptions::empty()
  match value {
    None => return (options, None)
    Some(Null) => return (options, None)
    Some(Object(map)) => {
      for key, _ in map {
        if key != "temperature" && key != "topP" && key != "maxOutputTokens" &&
          key != "reasoningEffort" && key != "toolChoice" &&
          key != "responseFormat" && key != "promptCache" &&
          key != "parallelToolCalls" && key != "timeouts" {
          return (
            options,
            Some(request_options_failure(
              "requestOptions 包含未支持的参数。",
              "unknown_request_option",
            )),
          )
        }
      }
      let (temperature, temperature_error) = request_option_number(map, "temperature", 0.0, 2.0)
      if temperature_error is Some(error) { return (options, Some(error)) }
      let (top_p, top_p_error) = request_option_number(map, "topP", 0.0, 1.0)
      if top_p_error is Some(error) { return (options, Some(error)) }
      let max_output_tokens = match map.get("maxOutputTokens") {
        None => None
        Some(Number(number, ..)) if number >= 1.0 && number <= 2147483647.0 &&
            number == number.to_int().to_double() =>
          Some(Json::number(number, repr=number.to_int().to_string()))
        _ => return (options, Some(request_options_failure(
          "requestOptions.maxOutputTokens must be a positive integer",
          "invalid_maxOutputTokens",
        )))
      }
      let reasoning_effort = match map.get("reasoningEffort") {
        None => None
        Some(String(value)) if value == "low" || value == "medium" || value == "high" => Some(value)
        _ => return (options, Some(request_options_failure(
          "requestOptions.reasoningEffort must be low, medium, or high",
          "invalid_reasoningEffort",
        )))
      }
      let tool_choice = match map.get("toolChoice") {
        None => None
        Some(String(value)) if value == "auto" || value == "none" || value == "required" => Some(Json::string(value))
        Some(Object(_)) => map.get("toolChoice")
        _ => return (options, Some(request_options_failure(
          "requestOptions.toolChoice must be auto, none, required, or an object",
          "invalid_toolChoice",
        )))
      }
      let response_format = match map.get("responseFormat") {
        None => None
        Some(Object(_)) => map.get("responseFormat")
        _ => return (options, Some(request_options_failure(
          "requestOptions.responseFormat must be an object",
          "invalid_responseFormat",
        )))
      }
      let prompt_cache = match map.get("promptCache") {
        None => None
        Some(String(value)) if value == "auto" || value == "disabled" => Some(value)
        _ => return (options, Some(request_options_failure(
          "requestOptions.promptCache must be auto or disabled",
          "invalid_promptCache",
        )))
      }
      let parallel_tool_calls = match map.get("parallelToolCalls") {
        None => None
        Some(True) => Some(true)
        Some(False) => Some(false)
        _ => return (options, Some(request_options_failure(
          "requestOptions.parallelToolCalls must be boolean",
          "invalid_parallelToolCalls",
        )))
      }
      let timeouts = match map.get("timeouts") {
        None => None
        Some(Object(timeout_map)) => {
          for key, _ in timeout_map {
            if key != "connectMs" && key != "firstContentMs" &&
              key != "idleMs" && key != "totalMs" {
              return (options, Some(request_options_failure(
                "requestOptions.timeouts 包含未支持的参数。",
                "unknown_timeout_option",
              )))
            }
          }
          let (connect, connect_error) = request_timeout_value(timeout_map, "connectMs")
          if connect_error is Some(error) { return (options, Some(error)) }
          let (first, first_error) = request_timeout_value(timeout_map, "firstContentMs")
          if first_error is Some(error) { return (options, Some(error)) }
          let (idle, idle_error) = request_timeout_value(timeout_map, "idleMs")
          if idle_error is Some(error) { return (options, Some(error)) }
          let (total, total_error) = request_timeout_value(timeout_map, "totalMs")
          if total_error is Some(error) { return (options, Some(error)) }
          let defaults = RequestTimeouts::default()
          Some({
            connect_ms: connect.unwrap_or(defaults.connect_ms),
            first_content_ms: first.unwrap_or(defaults.first_content_ms),
            idle_ms: idle.unwrap_or(defaults.idle_ms),
            total_ms: total.unwrap_or(defaults.total_ms),
          })
        }
        Some(_) => return (options, Some(request_options_failure(
          "requestOptions.timeouts must be an object",
          "invalid_timeouts",
        )))
      }
      (
        {
          temperature: temperature,
          top_p: top_p,
          max_output_tokens: max_output_tokens,
          reasoning_effort: reasoning_effort,
          tool_choice: tool_choice,
          response_format: response_format,
          prompt_cache: prompt_cache,
          parallel_tool_calls: parallel_tool_calls,
          timeouts: timeouts,
        },
        None,
      )
    }
    Some(_) => (
      options,
      Some(request_options_failure(
        "requestOptions must be an object",
        "invalid_requestOptions",
      )),
    )
  }
}

fn unsupported_capability_failure(capability : String) -> ProviderFailure {
  {
    message: "当前模型不支持 " + capability + " 能力，请更换模型或更新模型配置。",
    status: 0,
    retryable: false,
    category: "provider_capability",
    provider_code: Some(capability + "_not_supported"),
  }
}

fn validate_request_capabilities(
  model : ProviderModel,
  options : ProviderRequestOptions,
) -> ProviderFailure? {
  if options.reasoning_effort is Some(_) && !model.supports("reasoning") {
    return Some(unsupported_capability_failure("reasoning"))
  }
  if options.response_format is Some(_) && !model.supports("structuredOutput") {
    return Some(unsupported_capability_failure("structured_output"))
  }
  if options.prompt_cache is Some("auto") && !model.supports("promptCache") {
    return Some(unsupported_capability_failure("prompt_cache"))
  }
  if options.parallel_tool_calls is Some(true) && !model.supports("parallelToolCalls") {
    return Some(unsupported_capability_failure("parallel_tool_calls"))
  }
  None
}

fn validate_provider_adapter_options(
  config : ProviderConfig,
  options : ProviderRequestOptions,
) -> ProviderFailure? {
  if config.kind != "anthropic" {
    return None
  }
  if options.reasoning_effort is Some(_) {
    return Some(request_options_failure(
      "Anthropic adapter cannot map reasoningEffort without changing model semantics",
      "unsupported_reasoningEffort",
    ))
  }
  if options.response_format is Some(_) {
    return Some(request_options_failure(
      "Anthropic adapter does not support responseFormat in this protocol version",
      "unsupported_responseFormat",
    ))
  }
  if options.parallel_tool_calls is Some(_) {
    return Some(request_options_failure(
      "Anthropic adapter does not expose parallelToolCalls",
      "unsupported_parallelToolCalls",
    ))
  }
  if options.temperature is Some(Number(value, ..)) && value > 1.0 {
    return Some(request_options_failure(
      "Anthropic temperature must be between 0 and 1",
      "invalid_temperature",
    ))
  }
  None
}

fn named_tool_choice(fields : Map[String, Json]) -> String? {
  match fields.get("type") {
    None | Some(String("function")) | Some(String("tool")) => ()
    _ => return None
  }
  for key, _ in fields {
    if key != "type" && key != "function" && key != "name" {
      return None
    }
  }
  match (fields.get("name"), fields.get("function")) {
    (Some(String(name)), None) => Some(name)
    (None, Some(Object(nested))) if nested.length() == 1 => string_field(nested, "name")
    _ => None
  }
}

fn compile_tool_choice(
  kind : String,
  choice : Json,
  tools : Array[Json],
) -> Json? {
  match choice {
    String("none") => Some(choice)
    String("auto") if kind != "anthropic" => Some(choice)
    String("auto") | String("required") => {
      if tools.is_empty() { return None }
      if kind != "anthropic" { return Some(choice) }
      let value = if choice is String("auto") { "auto" } else { "any" }
      Some({ "type": Json::string(value) })
    }
    Object(fields) => {
      guard named_tool_choice(fields) is Some(name) && !name.trim().is_empty() else {
        return None
      }
      guard tools.any(tool => tool is Object(spec) && string_field(spec, "name") == Some(name)) else {
        return None
      }
      let label = Json::string(name)
      match kind {
        "anthropic" => Some({ "type": "tool", "name": label })
        "openai-responses" => Some({ "type": "function", "name": label })
        _ => Some({ "type": "function", "function": { "name": label } })
      }
    }
    _ => None
  }
}

fn compile_response_format(kind : String, format : Json) -> Json? {
  guard format is Object(fields) else { return None }
  match string_field(fields, "type") {
    Some("text") | Some("json_object") if fields.length() == 1 => return Some(format)
    Some("json_schema") => ()
    _ => return None
  }
  guard fields.length() == 2 && fields.get("json_schema") is Some(Object(definition)) else {
    return None
  }
  guard definition.get("name") is Some(String(name)) &&
    !name.is_empty() && name.length() <= 64 &&
    name.all(ch => ch.is_ascii_alphabetic() || ch.is_ascii_digit() || ch == '_' || ch == '-') &&
    definition.get("schema") is Some(Object(_)) else { return None }
  let entries : Array[(String, Json)] = [("type", Json::string("json_schema"))]
  for key, value in definition {
    match (key, value) {
      ("name", _) | ("schema", _) | ("description", String(_)) |
      ("strict", True) | ("strict", False) => entries.push((key, value))
      _ => return None
    }
  }
  if kind == "openai-responses" { Some(make_json_object(entries)) } else { Some(format) }
}

fn adapt_request_options(
  config : ProviderConfig,
  model : ProviderModel,
  tools : Array[Json],
  options : ProviderRequestOptions,
) -> Result[ProviderRequestOptions, ProviderFailure] {
  if config.kind == "anthropic" && options.prompt_cache is Some(_) {
    return Err(request_options_failure(
      "Anthropic adapter does not support promptCache in this protocol version",
      "unsupported_promptCache",
    ))
  }
  if validate_request_capabilities(model, options) is Some(error) { return Err(error) }
  if validate_provider_adapter_options(config, options) is Some(error) { return Err(error) }
  if options.max_output_tokens is Some(Number(value, ..)) &&
    ((model.max_output > 0 && value > model.max_output.to_double()) ||
    (model.context_window > 0 && value > model.context_window.to_double())) {
    return Err(request_options_failure(
      "requestOptions.maxOutputTokens 超出模型的输出或上下文上限。",
      "invalid_maxOutputTokens",
    ))
  }
  let tool_choice = match options.tool_choice {
    None => None
    Some(choice) => {
      guard compile_tool_choice(config.kind, choice, tools) is Some(mapped) else {
        return Err(request_options_failure(
          "requestOptions.toolChoice 必须指定当前可用的工具或受支持的选择策略。",
          "invalid_toolChoice",
        ))
      }
      Some(mapped)
    }
  }
  let response_format = match options.response_format {
    None => None
    Some(format) => {
      guard compile_response_format(config.kind, format) is Some(mapped) else {
        return Err(request_options_failure(
          "requestOptions.responseFormat 必须为 text、json_object 或有效的 json_schema 格式。",
          "invalid_responseFormat",
        ))
      }
      Some(mapped)
    }
  }
  Ok({ ..options, tool_choice, response_format })
}

pub fn ProviderConfig::compile_agent_request(
  self : ProviderConfig,
  model_id : String,
  tools : Array[Json],
  request_options : Json?,
) -> Result[AgentRequest, ProviderFailure] {
  let (parsed, error) = request_options_from_json(request_options)
  if error is Some(failure) { return Err(failure) }
  let model : ProviderModel = match self.find_model(model_id) {
    Some(value) => value
    None => {
      id: model_id,
      context_window: 0,
      max_output: 1024,
      capabilities: [],
      token_counter: "generic-v1",
      token_counter_explicit: false,
    }
  }
  if !tools.is_empty() && !model.supports("tools") {
    return Err(unsupported_capability_failure("tools"))
  }
  let options = match adapt_request_options(self, model, tools, parsed) {
    Ok(value) => value
    Err(error) => return Err(error)
  }
  let reserved = match options.max_output_tokens {
    Some(Number(value, ..)) => value.to_int()
    _ if self.kind == "anthropic" && model.max_output <= 0 => 1024
    _ => model.max_output
  }
  Ok({ config: self, context_model: { ..model, max_output: reserved }, tools, options })
}
