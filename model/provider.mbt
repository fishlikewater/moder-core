fn trim_url(base_url : String) -> String {
  let trimmed = base_url.trim().to_owned()
  let stripped = trimmed.trim_end(chars="/").to_owned()
  if stripped.is_empty() {
    trimmed
  } else {
    stripped
  }
}

fn openai_url(base_url : String) -> String {
  let base = trim_url(base_url)
  if base.has_suffix("/chat/completions") {
    base
  } else {
    base + "/chat/completions"
  }
}

fn anthropic_url(base_url : String) -> String {
  let base = trim_url(base_url)
  if base.has_suffix("/messages") {
    base
  } else if base.has_suffix("/v1") {
    base + "/messages"
  } else {
    base + "/v1/messages"
  }
}

fn openai_responses_url(base_url : String) -> String {
  let base = trim_url(base_url)
  if base.has_suffix("/responses") {
    base
  } else if base.has_suffix("/v1") {
    base + "/responses"
  } else {
    base + "/v1/responses"
  }
}

fn json_obj_entries(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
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
          key != "parallelToolCalls" {
          return (
            options,
            Some(request_options_failure(
              "不支持 requestOptions." + key,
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
        Some(Number(number, ..)) if number >= 1.0 && number == number.to_int().to_double() =>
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

fn add_common_openai_options(
  entries : Array[(String, Json)],
  options : ProviderRequestOptions,
) -> Unit {
  match options.temperature {
    Some(value) => entries.push(("temperature", value))
    None => ()
  }
  match options.top_p {
    Some(value) => entries.push(("top_p", value))
    None => ()
  }
  match options.max_output_tokens {
    Some(value) => entries.push(("max_tokens", value))
    None => ()
  }
  match options.tool_choice {
    Some(value) => entries.push(("tool_choice", value))
    None => ()
  }
  match options.response_format {
    Some(value) => entries.push(("response_format", value))
    None => ()
  }
  match options.parallel_tool_calls {
    Some(value) => entries.push(("parallel_tool_calls", Json::boolean(value)))
    None => ()
  }
  match options.prompt_cache {
    Some("auto") => entries.push(("prompt_cache_key", Json::string("moder")))
    _ => ()
  }
}

fn openai_tool_schema(tool : Json) -> Json {
  match tool {
    Object(map) => {
      let name = match string_field(map, "name") {
        Some(value) => value
        None => ""
      }
      let description = match string_field(map, "description") {
        Some(value) => value
        None => ""
      }
      let schema = match map.get("input_schema") {
        Some(value) => value
        None => json_obj_entries([("type", Json::string("object"))])
      }
      json_obj_entries([
        ("type", Json::string("function")),
        (
          "function",
          json_obj_entries([
            ("name", Json::string(name)),
            ("description", Json::string(description)),
            ("parameters", schema),
          ]),
        ),
      ])
    }
    _ => Json::null()
  }
}

fn openai_responses_tool_schema(tool : Json) -> Json {
  match tool {
    Object(map) => {
      let name = match string_field(map, "name") {
        Some(value) => value
        None => ""
      }
      let description = match string_field(map, "description") {
        Some(value) => value
        None => ""
      }
      let schema = match map.get("input_schema") {
        Some(value) => value
        None => json_obj_entries([("type", Json::string("object"))])
      }
      json_obj_entries([
        ("type", Json::string("function")),
        ("name", Json::string(name)),
        ("description", Json::string(description)),
        ("parameters", schema),
      ])
    }
    _ => Json::null()
  }
}

fn openai_responses_body_from_messages(
  model_id : String,
  messages : Array[Json],
  tools : Array[Json],
  system_text : String,
  max_tokens : Int,
  options : ProviderRequestOptions,
) -> Json {
  let input_items : Array[Json] = []
  for message in messages {
    match message {
      Object(map) => {
        let role = match string_field(map, "role") {
          Some(value) => value
          None => "user"
        }
        let content_value = json_content_value(map)
        let content = json_content_text(content_value)
        if role == "tool" {
          let call_id = match string_field(map, "tool_call_id") {
            Some(value) => value
            None => ""
          }
          input_items.push(
            json_obj_entries([
              ("type", Json::string("function_call_output")),
              ("call_id", Json::string(call_id)),
              ("output", Json::string(content)),
            ]),
          )
        } else if role == "assistant" {
          match map.get("reasoning_items") {
            Some(Array(items)) => {
              for item in items {
                match item {
                  Object(_) => input_items.push(item)
                  _ => ()
                }
              }
            }
            _ => ()
          }
          if !json_content_is_empty(content_value) {
            input_items.push(
              json_obj_entries([
                ("role", Json::string("assistant")),
                ("content", content_value),
              ]),
            )
          }
          match map.get("tool_calls") {
            Some(Array(calls)) => {
              for call in calls {
                match call {
                  Object(call_map) => {
                    let call_id = match string_field(call_map, "id") {
                      Some(value) => value
                      None => ""
                    }
                    match call_map.get("function") {
                      Some(Object(func)) => {
                        let name = match string_field(func, "name") {
                          Some(value) => value
                          None => ""
                        }
                        let arguments = match string_field(func, "arguments") {
                          Some(value) => value
                          None => ""
                        }
                        input_items.push(
                          json_obj_entries([
                            ("type", Json::string("function_call")),
                            ("call_id", Json::string(call_id)),
                            ("name", Json::string(name)),
                            ("arguments", Json::string(arguments)),
                          ]),
                        )
                      }
                      _ => ()
                    }
                  }
                  _ => ()
                }
              }
            }
            _ => ()
          }
        } else if role == "system" || role == "developer" {
          input_items.push(
            json_obj_entries([
              ("role", Json::string(role)),
              ("content", content_value),
            ]),
          )
        } else {
          input_items.push(
            json_obj_entries([
              ("role", Json::string("user")),
              ("content", content_value),
            ]),
          )
        }
      }
      _ => ()
    }
  }
  let entries : Array[(String, Json)] = [
    ("model", Json::string(model_id)),
    ("stream", Json::boolean(true)),
    ("store", Json::boolean(false)),
    ("include", Json::array([Json::string("reasoning.encrypted_content")])),
    ("input", Json::array(input_items)),
  ]
  if !system_text.is_empty() {
    entries.push(("instructions", Json::string(system_text)))
  }
  if max_tokens > 0 {
    entries.push(("max_output_tokens", json_int(max_tokens)))
  }
  match options.max_output_tokens {
    Some(value) => entries.push(("max_output_tokens", value))
    None => ()
  }
  match options.reasoning_effort {
    Some(value) => entries.push(("reasoning", json_obj_entries([("effort", Json::string(value))])) )
    None => ()
  }
  match options.temperature {
    Some(value) => entries.push(("temperature", value))
    None => ()
  }
  match options.top_p {
    Some(value) => entries.push(("top_p", value))
    None => ()
  }
  match options.tool_choice {
    Some(value) => entries.push(("tool_choice", value))
    None => ()
  }
  match options.parallel_tool_calls {
    Some(value) => entries.push(("parallel_tool_calls", Json::boolean(value)))
    None => ()
  }
  match options.prompt_cache {
    Some("auto") => entries.push(("prompt_cache_key", Json::string("moder")))
    _ => ()
  }
  if tools.length() > 0 {
    let converted : Array[Json] = []
    for tool in tools {
      converted.push(openai_responses_tool_schema(tool))
    }
    entries.push(("tools", Json::array(converted)))
  }
  json_obj_entries(entries)
}

fn openai_chat_message(message : Json) -> Json {
  match message {
    Object(map) =>
      if map.contains("reasoning_items") {
        let cleaned : Map[String, Json] = Map([])
        for key, value in map {
          if key != "reasoning_items" {
            cleaned.set(key, value)
          }
        }
        Json::object(cleaned)
      } else {
        message
      }
    _ => message
  }
}

fn openai_body_from_messages(
  model_id : String,
  messages : Array[Json],
  tools : Array[Json],
  system_text : String,
  options : ProviderRequestOptions,
) -> Json {
  let all_messages : Array[Json] = []
  if !system_text.is_empty() {
    all_messages.push(
      json_obj_entries([
        ("role", Json::string("system")),
        ("content", Json::string(system_text)),
      ]),
    )
  }
  for message in messages {
    all_messages.push(openai_chat_message(message))
  }
  let entries : Array[(String, Json)] = [
    ("model", Json::string(model_id)),
    ("stream", Json::boolean(true)),
    ("messages", Json::array(all_messages)),
    (
      "stream_options",
      json_obj_entries([("include_usage", Json::boolean(true))]),
    ),
  ]
  add_common_openai_options(entries, options)
  if tools.length() > 0 {
    let converted : Array[Json] = []
    for tool in tools {
      converted.push(openai_tool_schema(tool))
    }
    entries.push(("tools", Json::array(converted)))
  }
  json_obj_entries(entries)
}

fn anthropic_tool_schema(tool : Json) -> Json {
  match tool {
    Object(map) => {
      let name = match string_field(map, "name") {
        Some(value) => value
        None => ""
      }
      let description = match string_field(map, "description") {
        Some(value) => value
        None => ""
      }
      let schema = match map.get("input_schema") {
        Some(value) => value
        None => json_obj_entries([("type", Json::string("object"))])
      }
      json_obj_entries([
        ("name", Json::string(name)),
        ("description", Json::string(description)),
        ("input_schema", schema),
      ])
    }
    _ => Json::null()
  }
}

fn anthropic_tool_choice(value : Json) -> Json? {
  match value {
    String(choice) if choice == "auto" =>
      Some(json_obj_entries([("type", Json::string("auto"))]))
    String(choice) if choice == "required" =>
      Some(json_obj_entries([("type", Json::string("any"))]))
    String(choice) if choice == "none" => None
    Object(map) => {
      let name = match map.get("name") {
        Some(String(value)) => Some(value)
        _ =>
          match map.get("function") {
            Some(Object(function)) =>
              match function.get("name") {
                Some(String(value)) => Some(value)
                _ => None
              }
            _ => None
          }
      }
      match name {
        Some(value) if !value.trim().is_empty() =>
          Some(
            json_obj_entries([
              ("type", Json::string("tool")),
              ("name", Json::string(value)),
            ]),
          )
        _ => None
      }
    }
    _ => None
  }
}

fn parse_tool_arguments(arguments : String) -> Json {
  let trimmed = arguments.trim().to_owned()
  if trimmed.is_empty() {
    return json_obj_entries([])
  }
  try @json.parse(trimmed) catch { _ => json_obj_entries([]) }
}

fn json_content_value(map : Map[String, Json]) -> Json {
  match map.get("content") {
    Some(value) => value
    None => Json::string("")
  }
}

fn json_content_is_empty(value : Json) -> Bool {
  match value {
    String(text) => text.is_empty()
    Array(items) => items.length() == 0
    _ => true
  }
}

fn json_content_text(value : Json) -> String {
  match value {
    String(text) => text
    _ => ""
  }
}

fn copy_without_attachments(map : Map[String, Json]) -> Map[String, Json] {
  let cleaned : Map[String, Json] = Map([])
  for key, value in map {
    if key != "attachments" {
      cleaned.set(key, value)
    }
  }
  cleaned
}

fn media_input_failure() -> ProviderFailure {
  {
    message: "无法读取图片附件，请确认文件仍存在且当前进程有读取权限。",
    status: 0,
    retryable: false,
    category: "media_input_invalid",
    provider_code: None,
  }
}

priv struct CachedImage {
  mtime_ms : Int64
  size_bytes : Int
  mime : String
  encoded : String
}

let image_material_cache : Map[String, CachedImage] = Map([])

async fn read_image_data(
  attachment : Map[String, Json],
) -> (String, String)? {
  let path = match string_field(attachment, "path") {
    Some(value) if !value.is_empty() => value
    _ => return None
  }
  let mime = match string_field(attachment, "mime") {
    Some(value) if !value.is_empty() => value
    _ => "application/octet-stream"
  }
  let size_bytes = match attachment.get("sizeBytes") {
    Some(Number(value, ..)) => value.to_int64().to_int()
    _ => 0
  }
  let mtime_ms = try {
    Some(@fs.mtime(@platform.to_os_path(path)).msec())
  } catch {
    _ => None
  }
  match mtime_ms {
    Some(current_mtime) =>
      match image_material_cache.get(path) {
        Some(cached) =>
          if cached.mtime_ms == current_mtime &&
            cached.mime == mime &&
            (size_bytes == 0 || cached.size_bytes == size_bytes) {
            return Some((cached.mime, cached.encoded))
          }
        None => ()
      }
    None => return None
  }
  let bytes = try {
    Some(@fs.read_binary(@platform.to_os_path(path)))
  } catch {
    _ => None
  }
  let data = match bytes {
    Some(raw) => Some(@base64.encode(raw))
    None => None
  }
  match data {
    Some(encoded) => {
      match mtime_ms {
        Some(current_mtime) => {
          if image_material_cache.length() >= 64 {
            image_material_cache.clear()
          }
          image_material_cache.set(
            path,
            {
              mtime_ms: current_mtime,
              size_bytes: size_bytes,
              mime: mime,
              encoded: encoded,
            },
          )
        }
        None => ()
      }
      Some((mime, encoded))
    }
    None => None
  }
}

fn provider_image_block(
  kind : String,
  mime : String,
  encoded : String,
) -> Json {
  let data_url = "data:" + mime + ";base64," + encoded
  if kind == "openai-compatible" {
    json_obj_entries([
      ("type", Json::string("image_url")),
      (
        "image_url",
        json_obj_entries([("url", Json::string(data_url))]),
      ),
    ])
  } else if kind == "openai-responses" {
    json_obj_entries([
      ("type", Json::string("input_image")),
      ("image_url", Json::string(data_url)),
    ])
  } else {
    json_obj_entries([
      ("type", Json::string("image")),
      (
        "source",
        json_obj_entries([
          ("type", Json::string("base64")),
          ("media_type", Json::string(mime)),
          ("data", Json::string(encoded)),
        ]),
      ),
    ])
  }
}

fn provider_text_block(kind : String, text : String) -> Json {
  json_obj_entries([
    (
      "type",
      Json::string(if kind == "openai-responses" { "input_text" } else { "text" }),
    ),
    ("text", Json::string(text)),
  ])
}

async fn materialize_messages(
  kind : String,
  messages : Array[Json],
) -> (Array[Json], ProviderFailure?) {
  let result : Array[Json] = []
  for message in messages {
    match message {
      Object(map) =>
        match map.get("attachments") {
          Some(Array(items)) if items.length() > 0 => {
            let blocks : Array[Json] = []
            let mut found_image = false
            for item in items {
              match item {
                Object(attachment) => {
                  let mime = match string_field(attachment, "mime") {
                    Some(value) => value.to_lower()
                    None => ""
                  }
                  if mime.has_prefix("image/") {
                    found_image = true
                    match read_image_data(attachment) {
                      Some((resolved_mime, encoded)) =>
                        blocks.push(
                          provider_image_block(kind, resolved_mime, encoded),
                        )
                      None => return ([], Some(media_input_failure()))
                    }
                  }
                }
                _ => ()
              }
            }
            if found_image {
              let text = match string_field(map, "content") {
                Some(value) => value
                None => ""
              }
              let ordered_blocks : Array[Json] = []
              if !text.is_empty() {
                ordered_blocks.push(provider_text_block(kind, text))
              }
              for block in blocks {
                ordered_blocks.push(block)
              }
              let cleaned = copy_without_attachments(map)
              cleaned.set("content", Json::array(ordered_blocks))
              result.push(Json::object(cleaned))
            } else {
              result.push(Json::object(copy_without_attachments(map)))
            }
          }
          _ => result.push(message)
        }
      _ => result.push(message)
    }
  }
  (result, None)
}

fn anthropic_body_from_messages(
  model_id : String,
  messages : Array[Json],
  tools : Array[Json],
  system_text : String,
  max_tokens : Int,
  options : ProviderRequestOptions,
) -> Json {
  let roles : Array[String] = []
  let block_lists : Array[Array[Json]] = []
  for message in messages {
    match message {
      Object(map) => {
        let role = match string_field(map, "role") {
          Some(value) => value
          None => "user"
        }
        let content_value = json_content_value(map)
        if role == "tool" {
          let call_id = match string_field(map, "tool_call_id") {
            Some(value) => value
            None => ""
          }
          let block = json_obj_entries([
            ("type", Json::string("tool_result")),
            ("tool_use_id", Json::string(call_id)),
            ("content", Json::string(json_content_text(content_value))),
          ])
          if roles.length() > 0 && roles[roles.length() - 1] == "user" {
            block_lists[block_lists.length() - 1].push(block)
          } else {
            roles.push("user")
            block_lists.push([block])
          }
        } else if role == "assistant" {
          let blocks : Array[Json] = []
          match content_value {
            Array(items) => for item in items { blocks.push(item) }
            String(content) =>
              if !content.is_empty() {
                blocks.push(
                  json_obj_entries([
                    ("type", Json::string("text")),
                    ("text", Json::string(content)),
                  ]),
                )
              }
            _ => ()
          }
          match map.get("tool_calls") {
            Some(Array(calls)) => {
              for call in calls {
                match call {
                  Object(call_map) => {
                    let call_id = match string_field(call_map, "id") {
                      Some(value) => value
                      None => ""
                    }
                    match call_map.get("function") {
                      Some(Object(func)) => {
                        let name = match string_field(func, "name") {
                          Some(value) => value
                          None => ""
                        }
                        let arguments = match string_field(func, "arguments") {
                          Some(value) => value
                          None => ""
                        }
                        blocks.push(
                          json_obj_entries([
                            ("type", Json::string("tool_use")),
                            ("id", Json::string(call_id)),
                            ("name", Json::string(name)),
                            ("input", parse_tool_arguments(arguments)),
                          ]),
                        )
                      }
                      _ => ()
                    }
                  }
                  _ => ()
                }
              }
            }
            _ => ()
          }
          if roles.length() > 0 && roles[roles.length() - 1] == "assistant" {
            for block in blocks {
              block_lists[block_lists.length() - 1].push(block)
            }
          } else {
            roles.push("assistant")
            block_lists.push(blocks)
          }
        } else {
          let block = match content_value {
            Array(items) => Json::array(items)
            String(content) => Json::array([
              json_obj_entries([
                ("type", Json::string("text")),
                ("text", Json::string(content)),
              ]),
            ])
            _ => Json::array([])
          }
          if roles.length() > 0 && roles[roles.length() - 1] == "user" {
            match block {
              Array(items) => for item in items {
                block_lists[block_lists.length() - 1].push(item)
              }
              _ => ()
            }
          } else {
            roles.push("user")
            match block {
              Array(items) => block_lists.push(items)
              _ => block_lists.push([])
            }
          }
        }
      }
      _ => ()
    }
  }
  let converted_messages : Array[Json] = []
  let mut index = 0
  while index < roles.length() {
    converted_messages.push(
      json_obj_entries([
        ("role", Json::string(roles[index])),
        ("content", Json::array(block_lists[index])),
      ]),
    )
    index = index + 1
  }
  let entries : Array[(String, Json)] = [
    ("model", Json::string(model_id)),
    ("stream", Json::boolean(true)),
    ("max_tokens", json_int(if max_tokens > 0 { max_tokens } else { 1024 })),
    ("messages", Json::array(converted_messages)),
  ]
  if !system_text.is_empty() {
    entries.push(("system", Json::string(system_text)))
  }
  match options.temperature {
    Some(value) => entries.push(("temperature", value))
    None => ()
  }
  match options.top_p {
    Some(value) => entries.push(("top_p", value))
    None => ()
  }
  match options.max_output_tokens {
    Some(value) => entries.push(("max_tokens", value))
    None => ()
  }
  let tools_enabled = match options.tool_choice {
    Some(String(choice)) if choice == "none" => false
    _ => true
  }
  if tools_enabled && tools.length() > 0 {
    let converted_tools : Array[Json] = []
    for tool in tools {
      converted_tools.push(anthropic_tool_schema(tool))
    }
    entries.push(("tools", Json::array(converted_tools)))
  }
  match options.tool_choice {
    Some(value) if tools_enabled && tools.length() > 0 =>
      match anthropic_tool_choice(value) {
        Some(choice) => entries.push(("tool_choice", choice))
        None => ()
      }
    _ => ()
  }
  json_obj_entries(entries)
}

fn build_headers(config : ProviderConfig) -> Map[@http.CaseInsensitiveString, String] {
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  headers.set(@http.CaseInsensitiveString("Content-Type"), "application/json")
  headers.set(@http.CaseInsensitiveString("Accept"), "text/event-stream")
  headers.set(
    @http.CaseInsensitiveString("User-Agent"),
    @platform.user_agent(),
  )
  if config.kind == "anthropic" {
    if !config.api_key.is_empty() {
      headers.set(@http.CaseInsensitiveString("x-api-key"), config.api_key)
    }
    headers.set(
      @http.CaseInsensitiveString("anthropic-version"),
      "2023-06-01",
    )
  } else if !config.api_key.is_empty() {
    headers.set(
      @http.CaseInsensitiveString("Authorization"),
      "Bearer " + config.api_key,
    )
  }
  for key, value in config.headers {
    headers.set(@http.CaseInsensitiveString(key), value)
  }
  headers
}

fn apply_usage(
  input_tokens : Int,
  output_tokens : Int,
  cache_read : Int,
  cache_write : Int,
  delta : SseDelta,
) -> (Int, Int, Int, Int) {
  match delta {
    UsageDelta(input, output, read_cache, write_cache) => {
      let next_input = match input {
        Some(value) => value
        None => input_tokens
      }
      let next_output = match output {
        Some(value) => value
        None => output_tokens
      }
      let next_read = match read_cache {
        Some(value) => value
        None => cache_read
      }
      let next_write = match write_cache {
        Some(value) => value
        None => cache_write
      }
      (next_input, next_output, next_read, next_write)
    }
    _ => (input_tokens, output_tokens, cache_read, cache_write)
  }
}

pub fn parse_retry_after_ms(value : String) -> Int {
  let trimmed = value.trim()
  if trimmed.is_empty() {
    return 0
  }
  let mut seconds = 0
  let mut index = 0
  while index < trimmed.length() {
    match trimmed.get_char(index) {
      Some(ch) => {
        let code = ch.to_int()
        if code < 48 || code > 57 {
          return 0
        }
        seconds = seconds * 10 + (code - 48)
        if seconds > 86400 {
          seconds = 86400
        }
      }
      None => return 0
    }
    index = index + 1
  }
  seconds * 1000
}

pub fn retry_delay_ms(attempt : Int, retry_after_ms : Int) -> Int {
  let mut backoff = 100
  let mut index = 1
  while index < attempt {
    backoff = backoff * 2
    index = index + 1
  }
  if retry_after_ms > backoff {
    retry_after_ms
  } else {
    backoff
  }
}

fn sse_payload(line : String) -> String? {
  let trimmed = line.trim().to_owned()
  match trimmed.split_once("data:") {
    Some((prefix, rest)) =>
      if prefix.is_empty() {
        Some(rest.trim().to_owned())
      } else {
        None
      }
    None => None
  }
}

priv struct PendingToolCall {
  index : Int
  mut id : String
  mut has_id : Bool
  mut name : String
  mut arguments : String
}

fn accumulate_tool_delta(
  pending : Array[PendingToolCall],
  index : Int,
  id : String?,
  name : String?,
  arguments : String,
) -> Unit {
  let mut found = false
  let mut position = 0
  while !found && position < pending.length() {
    if pending[position].index == index {
      found = true
      match id {
        Some(value) =>
          if !value.is_empty() && !pending[position].has_id {
            pending[position].id = value
            pending[position].has_id = true
          }
        None => ()
      }
      match name {
        Some(value) =>
          if !value.is_empty() && pending[position].name.is_empty() {
            pending[position].name = value
          }
        None => ()
      }
      if !arguments.is_empty() {
        pending[position].arguments = pending[position].arguments + arguments
      }
    }
    position = position + 1
  }
  if !found {
    let mut provided_id = false
    let initial_id = match id {
      Some(value) =>
        if !value.is_empty() {
          provided_id = true
          value
        } else {
          "call_" + index.to_string()
        }
      None => "call_" + index.to_string()
    }
    let initial_name = match name {
      Some(value) => value
      None => ""
    }
    pending.push({
      index: index,
      id: initial_id,
      has_id: provided_id,
      name: initial_name,
      arguments: arguments,
    })
  }
}

fn finalize_tool_call(
  pending : Array[PendingToolCall],
  index : Int,
  id : String?,
  name : String?,
  arguments : String,
) -> Unit {
  let mut found = false
  let mut position = 0
  while !found && position < pending.length() {
    if pending[position].index == index {
      found = true
    } else {
      position = position + 1
    }
  }
  if !found {
    let mut provided_id = false
    let initial_id = match id {
      Some(value) =>
        if !value.is_empty() {
          provided_id = true
          value
        } else {
          "call_" + index.to_string()
        }
      None => "call_" + index.to_string()
    }
    let initial_name = match name {
      Some(value) => value
      None => ""
    }
    pending.push({
      index: index,
      id: initial_id,
      has_id: provided_id,
      name: initial_name,
      arguments: arguments,
    })
    return
  }
  match id {
    Some(value) =>
      if !value.is_empty() && !pending[position].has_id {
        pending[position].id = value
        pending[position].has_id = true
      }
    None => ()
  }
  match name {
    Some(value) =>
      if !value.is_empty() && pending[position].name.is_empty() {
        pending[position].name = value
      }
    None => ()
  }
  if !arguments.is_empty() {
    pending[position].arguments = arguments
  }
}

fn ordered_tool_calls(pending : Array[PendingToolCall]) -> Array[ModelToolCall] {
  let result : Array[ModelToolCall] = []
  if pending.length() == 0 {
    return result
  }
  let mut max_index = 0
  for item in pending {
    if item.index > max_index {
      max_index = item.index
    }
  }
  let mut target = 0
  while target <= max_index {
    for item in pending {
      if item.index == target {
        let call_id = if item.id.is_empty() {
          "call_" + target.to_string()
        } else {
          item.id
        }
        result.push({
          id: call_id,
          name: item.name,
          arguments: item.arguments,
        })
      }
    }
    target = target + 1
  }
  result
}

async fn run_sse_stream(
  url : String,
  config : ProviderConfig,
  body : String,
  parse : (String) -> SseDelta,
  on_delta : async (String, String) -> Unit,
  is_cancelled : () -> Bool,
  retries : Int,
) -> (ModelOutcome, Int) {
  let started_at = @env.now()
  let conn = try @http.post_stream(url, headers=build_headers(config)) catch {
    _ =>
      return if @async.is_being_cancelled() || is_cancelled() {
        (Cancelled, 0)
      } else {
        (Failed(ProviderFailure::network(message="无法连接模型服务，请检查网络、代理和服务地址。")), 0)
      }
  }
  defer conn.close()
  let wrote = try {
    conn.write(@utf8.encode(body))
    true
  } catch {
    _ => false
  }
  if !wrote {
    return if @async.is_being_cancelled() || is_cancelled() {
      (Cancelled, 0)
    } else {
      (Failed(ProviderFailure::network(message="向模型服务发送请求失败，请检查网络后重试。")), 0)
    }
  }
  let resp = try conn.end_request() catch {
    _ =>
      return if @async.is_being_cancelled() || is_cancelled() {
        (Cancelled, 0)
      } else {
        (Failed(ProviderFailure::network()), 0)
      }
  }
  let status = resp.code.to_int()
  let request_id : String? = match resp.headers.get(@http.CaseInsensitiveString("x-request-id")) {
    Some(value) => Some(value)
    None => match resp.headers.get(@http.CaseInsensitiveString("request-id")) {
      Some(value) => Some(value)
      None => None
    }
  }
  if status < 200 || status >= 300 {
    let retry_after_ms = match resp.headers.get(@http.CaseInsensitiveString("Retry-After")) {
      Some(value) => parse_retry_after_ms(value)
      None => 0
    }
    let detail = http_error_detail(read_error_body(conn))
    if @async.is_being_cancelled() || is_cancelled() {
      return (Cancelled, 0)
    }
    return (Failed(provider_failure(status, detail, config)), retry_after_ms)
  }
  let text_buf = StringBuilder()
  let reasoning_buf = StringBuilder()
  let reasoning_items : Array[Json] = []
  let pending_tool_calls : Array[PendingToolCall] = []
  let mut input_tokens = 0
  let mut output_tokens = 0
  let mut cache_read = 0
  let mut cache_write = 0
  let mut error_event = false
  let mut saw_data = false
  let mut finished = false
  let mut first_token_ms : Int? = None
  let mut plain_error : String? = None
  while true {
    if @async.is_being_cancelled() || is_cancelled() {
      return (Cancelled, 0)
    }
    let line_opt = try conn.text.read_line() catch {
      _ =>
        return if @async.is_being_cancelled() || is_cancelled() {
          (Cancelled, 0)
        } else {
          (Failed(ProviderFailure::network(message="模型响应中断，请检查网络后重试。", status~)), 0)
        }
    }
    match line_opt {
      None => break
      Some(line) => {
        match sse_payload(line) {
          None => {
            let trimmed = line.trim()
            if trimmed.has_prefix("event:") {
              let event = trimmed[6:].trim()
              error_event = event == "error" || event == "response.failed"
            } else if trimmed.is_empty() {
              error_event = false
            } else if !saw_data && trimmed.has_prefix("{") {
              let json = if trimmed.has_suffix("}") {
                line
              } else {
                line + "\n" + read_error_body(conn)
              }
              if @async.is_being_cancelled() || is_cancelled() {
                return (Cancelled, 0)
              }
              return (Failed(provider_failure(status, response_detail(json), config)), 0)
            } else if !saw_data && !trimmed.has_prefix(":") &&
              !trimmed.has_prefix("id:") && !trimmed.has_prefix("retry:") {
              plain_error = if plain_error is None && line.length() <= 16384 {
                Some(line)
              } else {
                Some("")
              }
            }
          }
          Some(payload) => {
            if first_token_ms is None && !payload.trim().is_empty() {
              let elapsed = @env.now() - started_at
              first_token_ms = Some(if elapsed > 2147483647UL { 2147483647 } else { elapsed.to_int() })
            }
            saw_data = true
            if error_event {
              return (Failed(provider_failure(status, response_detail(payload), config)), 0)
            }
            if sse_finish_reason(payload) is Some(reason) && !reason.is_empty() {
              if reason == "incomplete" {
                return (Failed({
                  message: "模型服务未完成本次响应，请检查输出限制后重试。",
                  status, retryable: false, category: "provider_error",
                  provider_code: Some("response_incomplete"),
                }), 0)
              }
              finished = true
            }
            let delta = parse(payload)
            match delta {
              TextDelta(text) => {
                text_buf.write_string(text)
                on_delta("text", text)
              }
              TextFinal(full) => {
                let current = text_buf.to_string()
                if full.length() > current.length() && full.has_prefix(current) {
                  let suffix = full[current.length():].to_owned()
                  text_buf.write_string(suffix)
                  on_delta("text", suffix)
                }
              }
              ReasoningDelta(reasoning) => {
                reasoning_buf.write_string(reasoning)
                on_delta("reasoning", reasoning)
              }
              ReasoningFinal(full) => {
                let current = reasoning_buf.to_string()
                if full.length() > current.length() && full.has_prefix(current) {
                  let suffix = full[current.length():].to_owned()
                  reasoning_buf.write_string(suffix)
                  on_delta("reasoning", suffix)
                }
              }
              ReasoningItem(item) => {
                match item {
                  Object(item_map) => {
                    let full = responses_reasoning_text(item_map)
                    let current = reasoning_buf.to_string()
                    if full.length() > current.length() && full.has_prefix(current) {
                      let suffix = full[current.length():].to_owned()
                      reasoning_buf.write_string(suffix)
                      on_delta("reasoning", suffix)
                    }
                  }
                  _ => ()
                }
                reasoning_items.push(item)
              }
              ToolCallDelta(index, id, name, arguments) => {
                accumulate_tool_delta(
                  pending_tool_calls,
                  index,
                  id,
                  name,
                  arguments,
                )
              }
              ToolCallsDelta(items) => {
                for item in items {
                  accumulate_tool_delta(
                    pending_tool_calls,
                    item.index,
                    item.id,
                    item.name,
                    item.arguments,
                  )
                }
              }
              ToolCallFinal(index, id, name, arguments) => {
                finalize_tool_call(
                  pending_tool_calls,
                  index,
                  id,
                  name,
                  arguments,
                )
              }
              UsageDelta(_, _, _, _) => {
                let (next_input, next_output, next_read, next_write) = apply_usage(
                  input_tokens,
                  output_tokens,
                  cache_read,
                  cache_write,
                  delta,
                )
                input_tokens = next_input
                output_tokens = next_output
                cache_read = next_read
                cache_write = next_write
              }
              Done => {
                finished = true
                break
              }
              ErrorDelta(_) =>
                return (Failed(provider_failure(status, response_detail(payload), config)), 0)
              Noop => ()
            }
          }
        }
      }
    }
  }
  if @async.is_being_cancelled() || is_cancelled() {
    return (Cancelled, 0)
  }
  if !saw_data {
    let detail = response_detail(plain_error.unwrap_or(""))
    return (Failed(provider_failure(status, detail, config)), 0)
  }
  if !finished {
    return (Failed(ProviderFailure::network(message="模型响应流提前结束，未收到完成标记，请重试。", status~)), 0)
  }
  (
    Ok({
      text: text_buf.to_string(),
      reasoning: reasoning_buf.to_string(),
      reasoning_items: reasoning_items,
      input_tokens: input_tokens,
      output_tokens: output_tokens,
      cache_read_tokens: cache_read,
      cache_write_tokens: cache_write,
      status: status,
      tool_calls: ordered_tool_calls(pending_tool_calls),
      telemetry: {
        request_id: request_id,
        duration_ms: {
          let elapsed = @env.now() - started_at
          if elapsed > 2147483647UL { 2147483647 } else { elapsed.to_int() }
        },
        first_token_ms: first_token_ms,
        retries: retries,
      },
    }),
    0,
  )
}

async fn sleep_cancelable(ms : Int, is_cancelled : () -> Bool) -> Unit {
  let mut remaining = ms
  while remaining > 0 {
    if @async.is_being_cancelled() || is_cancelled() {
      return
    }
    let chunk = if remaining > 50 {
      50
    } else {
      remaining
    }
    @async.sleep(chunk)
    remaining = remaining - chunk
  }
}

async fn run_sse_with_retries(
  url : String,
  config : ProviderConfig,
  body : String,
  parse : (String) -> SseDelta,
  on_delta : async (String, String) -> Unit,
  is_cancelled : () -> Bool,
) -> ModelOutcome {
  let max_retries = 3
  let mut attempt = 0
  while true {
    if @async.is_being_cancelled() || is_cancelled() {
      return Cancelled
    }
    let mut emitted = false
    let tracked_on_delta : async (String, String) -> Unit = async fn(
      channel : String,
      delta : String,
    ) {
      emitted = true
      on_delta(channel, delta)
    }
    let (outcome, retry_after_ms) = run_sse_stream(
      url,
      config,
      body,
      parse,
      tracked_on_delta,
      is_cancelled,
      attempt,
    )
    match outcome {
      Failed(failure) =>
        if failure.retryable && !emitted && attempt < max_retries {
          attempt = attempt + 1
          let delay = retry_delay_ms(attempt, retry_after_ms)
          if delay > 0 {
            sleep_cancelable(delay, is_cancelled)
          }
          if @async.is_being_cancelled() || is_cancelled() {
            return Cancelled
          }
        } else {
          return Failed(failure)
        }
      other => return other
    }
  }
  Cancelled
}

async fn stream_sse(
  url : String,
  config : ProviderConfig,
  body : String,
  parse : (String) -> SseDelta,
  on_delta : async (String, String) -> Unit,
  is_cancelled : () -> Bool,
) -> ModelOutcome {
  if is_cancelled() {
    return Cancelled
  }
  let mut result : ModelOutcome? = None
  let _ = @async.handle_cancellation(async fn() {
    @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, async fn() {
        while !is_cancelled() {
          @async.sleep(20)
        }
        group.return_immediately()
      })
      result = Some(
        run_sse_with_retries(url, config, body, parse, on_delta, is_cancelled),
      )
    })
  })
  match result {
    Some(outcome) => outcome
    None => Cancelled
  }
}

fn messages_have_images(messages : Array[Json]) -> Bool {
  for message in messages {
    match message {
      Object(map) =>
        match map.get("attachments") {
          Some(Array(items)) =>
            for item in items {
              match item {
                Object(attachment) =>
                  match string_field(attachment, "mime") {
                    Some(mime) if mime.to_lower().has_prefix("image/") => return true
                    _ => ()
                  }
                _ => ()
              }
            }
          _ => ()
        }
      _ => ()
    }
  }
  false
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

fn validate_model_capabilities(
  config : ProviderConfig,
  model_id : String,
  messages : Array[Json],
  tools : Array[Json],
) -> ProviderFailure? {
  let model = match config.find_model(model_id) {
    Some(value) => value
    None => return None
  }
  if messages_have_images(messages) && !model.supports("vision") {
    return Some(unsupported_capability_failure("vision"))
  }
  if tools.length() > 0 && !model.supports("tools") {
    return Some(unsupported_capability_failure("tools"))
  }
  None
}

fn validate_request_capabilities(
  config : ProviderConfig,
  model_id : String,
  tools : Array[Json],
  options : ProviderRequestOptions,
) -> ProviderFailure? {
  let model = match config.find_model(model_id) {
    Some(value) => value
    None => return None
  }
  if options.reasoning_effort is Some(_) && !model.supports("reasoning") {
    return Some(unsupported_capability_failure("reasoning"))
  }
  if options.response_format is Some(_) && !model.supports("structuredOutput") {
    return Some(unsupported_capability_failure("structured_output"))
  }
  if options.prompt_cache is Some("auto") && !model.supports("promptCache") {
    return Some(unsupported_capability_failure("prompt_cache"))
  }
  if options.parallel_tool_calls is Some(true) &&
    tools.length() > 0 && !model.supports("parallelToolCalls") {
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
  if options.prompt_cache is Some(_) {
    return Some(request_options_failure(
      "Anthropic adapter does not support promptCache in this protocol version",
      "unsupported_promptCache",
    ))
  }
  if options.parallel_tool_calls is Some(_) {
    return Some(request_options_failure(
      "Anthropic adapter does not expose parallelToolCalls",
      "unsupported_parallelToolCalls",
    ))
  }
  match options.tool_choice {
    Some(String(choice)) if choice == "none" => None
    Some(value) =>
      if anthropic_tool_choice(value) is None {
        Some(request_options_failure(
          "Anthropic toolChoice must be auto, required, none, or name a tool",
          "invalid_anthropic_toolChoice",
        ))
      } else {
        None
      }
    _ => None
  }
}

pub async fn stream_agent_with_options(
  config : ProviderConfig,
  model_id : String,
  messages : Array[Json],
  tools : Array[Json],
  system_text : String,
  request_options : Json?,
  on_delta : async (String, String) -> Unit,
  is_cancelled : () -> Bool,
) -> ModelOutcome {
  let (options, options_error) = request_options_from_json(request_options)
  match options_error {
    Some(failure) => return Failed(failure)
    None => ()
  }
  match validate_model_capabilities(config, model_id, messages, tools) {
    Some(failure) => return Failed(failure)
    None => ()
  }
  match validate_request_capabilities(config, model_id, tools, options) {
    Some(failure) => return Failed(failure)
    None => ()
  }
  match validate_provider_adapter_options(config, options) {
    Some(failure) => return Failed(failure)
    None => ()
  }
  let max_tokens = match config.find_model(model_id) {
    Some(model) => model.max_output
    None => 1024
  }
  let (prepared_messages, materialize_error) = materialize_messages(config.kind, messages)
  match materialize_error {
    Some(failure) => return Failed(failure)
    None => ()
  }
  if config.kind == "anthropic" {
    stream_sse(
      anthropic_url(config.base_url),
      config,
      anthropic_body_from_messages(
        model_id,
        prepared_messages,
        tools,
        system_text,
        max_tokens,
        options,
      ).stringify(),
      anthropic_parse_data,
      on_delta,
      is_cancelled,
    )
  } else if config.kind == "openai-compatible" {
    stream_sse(
      openai_url(config.base_url),
      config,
      openai_body_from_messages(model_id, prepared_messages, tools, system_text, options).stringify(),
      openai_parse_data,
      on_delta,
      is_cancelled,
    )
  } else if config.kind == "openai-responses" {
    stream_sse(
      openai_responses_url(config.base_url),
      config,
      openai_responses_body_from_messages(
        model_id,
        prepared_messages,
        tools,
        system_text,
        max_tokens,
        options,
      ).stringify(),
      responses_parse_data,
      on_delta,
      is_cancelled,
    )
  } else {
    Failed({
      message: "不支持当前模型服务协议，请检查 Provider 配置。",
      status: 0,
      retryable: false,
      category: "invalid_request",
      provider_code: None,
    })
  }
}

pub async fn stream_agent(
  config : ProviderConfig,
  model_id : String,
  messages : Array[Json],
  tools : Array[Json],
  system_text : String,
  on_delta : async (String, String) -> Unit,
  is_cancelled : () -> Bool,
) -> ModelOutcome {
  stream_agent_with_options(
    config,
    model_id,
    messages,
    tools,
    system_text,
    None,
    on_delta,
    is_cancelled,
  )
}

pub async fn stream_chat_with_options(
  config : ProviderConfig,
  model_id : String,
  prompt : String,
  system_text : String,
  request_options : Json?,
  on_delta : async (String, String) -> Unit,
  is_cancelled : () -> Bool,
) -> ModelOutcome {
  let messages = [
    json_obj_entries([
      ("role", Json::string("user")),
      ("content", Json::string(prompt)),
    ]),
  ]
  stream_agent_with_options(
    config,
    model_id,
    messages,
    [],
    system_text,
    request_options,
    on_delta,
    is_cancelled,
  )
}

pub async fn stream_chat(
  config : ProviderConfig,
  model_id : String,
  prompt : String,
  system_text : String,
  on_delta : async (String, String) -> Unit,
  is_cancelled : () -> Bool,
) -> ModelOutcome {
  stream_chat_with_options(
    config,
    model_id,
    prompt,
    system_text,
    None,
    on_delta,
    is_cancelled,
  )
}
