fn string_field(obj : Map[String, Json], key : String) -> String? {
  match obj.get(key) {
    Some(String(value)) => Some(value)
    _ => None
  }
}

fn int_field(obj : Map[String, Json], key : String) -> Int? {
  match obj.get(key) {
    Some(Number(value, ..)) => Some(value.to_int64().to_int())
    _ => None
  }
}

pub fn openai_parse_data(data : String) -> SseDelta {
  let trimmed = data.trim().to_owned()
  if trimmed.is_empty() {
    return Noop
  }
  if trimmed == "[DONE]" {
    return Done
  }
  let doc = try @json.parse(trimmed) catch { _ => return Noop }
  match doc {
    Object(obj) => {
      match obj.get("error") {
        Some(_) => return ErrorDelta("provider stream error")
        None => ()
      }
      let mut text_delta : String? = None
      let mut reasoning_delta : String? = None
      let tool_deltas : Array[ToolCallDeltaItem] = []
      match obj.get("choices") {
        Some(Array(choices)) => {
          if choices.length() > 0 {
            match choices[0] {
              Object(choice) =>
                match choice.get("delta") {
                  Some(Object(delta)) => {
                    match string_field(delta, "content") {
                      Some(value) =>
                        if !value.is_empty() {
                          text_delta = Some(value)
                        }
                      None => ()
                    }
                    match string_field(delta, "reasoning_content") {
                      Some(value) =>
                        if !value.is_empty() {
                          reasoning_delta = Some(value)
                        }
                      None => ()
                    }
                    match delta.get("tool_calls") {
                      Some(Array(items)) => {
                        for item in items {
                          match item {
                            Object(call) => {
                              let index = match call.get("index") {
                                Some(Number(value, ..)) => value.to_int()
                                _ => 0
                              }
                              let call_id = string_field(call, "id")
                              let mut name : String? = None
                              let mut arguments : String? = None
                              match call.get("function") {
                                Some(Object(func)) => {
                                  name = string_field(func, "name")
                                  arguments = string_field(func, "arguments")
                                }
                                _ => ()
                              }
                              let args = match arguments {
                                Some(value) => value
                                None => ""
                              }
                              tool_deltas.push({
                                index: index,
                                id: call_id,
                                name: name,
                                arguments: args,
                              })
                            }
                            _ => ()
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
        }
        _ => ()
      }
      if tool_deltas.length() == 1 {
        let single = tool_deltas[0]
        return ToolCallDelta(single.index, single.id, single.name, single.arguments)
      } else if tool_deltas.length() > 1 {
        return ToolCallsDelta(tool_deltas)
      }
      match reasoning_delta {
        Some(value) => return ReasoningDelta(value)
        None => ()
      }
      match text_delta {
        Some(value) => return TextDelta(value)
        None => ()
      }
      match obj.get("usage") {
        Some(Object(usage)) => {
          let input_tokens = int_field(usage, "prompt_tokens")
          let output_tokens = int_field(usage, "completion_tokens")
          let mut cache_read : Int? = None
          match usage.get("prompt_tokens_details") {
            Some(Object(details)) => {
              cache_read = int_field(details, "cached_tokens")
            }
            _ => ()
          }
          let cache_write = int_field(usage, "cache_creation_tokens")
          if input_tokens is Some(_) ||
            output_tokens is Some(_) ||
            cache_read is Some(_) ||
            cache_write is Some(_) {
            return UsageDelta(input_tokens, output_tokens, cache_read, cache_write)
          }
        }
        _ => ()
      }
      Noop
    }
    _ => Noop
  }
}

fn anthropic_usage(
  obj : Map[String, Json],
) -> (Int?, Int?, Int?, Int?) {
  let input_tokens = int_field(obj, "input_tokens")
  let output_tokens = int_field(obj, "output_tokens")
  let cache_read = int_field(obj, "cache_read_input_tokens")
  let cache_write = int_field(obj, "cache_creation_input_tokens")
  (input_tokens, output_tokens, cache_read, cache_write)
}

pub fn anthropic_parse_data(data : String) -> SseDelta {
  let trimmed = data.trim().to_owned()
  if trimmed.is_empty() {
    return Noop
  }
  let doc = try @json.parse(trimmed) catch { _ => return Noop }
  match doc {
    Object(obj) => {
      let event_type = match string_field(obj, "type") {
        Some(value) => value
        None => ""
      }
      if event_type == "content_block_delta" {
        match obj.get("delta") {
          Some(Object(delta)) => {
            let delta_type = match string_field(delta, "type") {
              Some(value) => value
              None => ""
            }
            if delta_type == "text_delta" {
              match string_field(delta, "text") {
                Some(text) =>
                  if !text.is_empty() {
                    return TextDelta(text)
                  }
                None => ()
              }
            } else if delta_type == "thinking_delta" {
              match string_field(delta, "thinking") {
                Some(text) =>
                  if !text.is_empty() {
                    return ReasoningDelta(text)
                  }
                None => ()
              }
            } else if delta_type == "input_json_delta" {
              let index = match obj.get("index") {
                Some(Number(value, ..)) => value.to_int()
                _ => 0
              }
              let partial = match string_field(delta, "partial_json") {
                Some(value) => value
                None => ""
              }
              if !partial.is_empty() {
                return ToolCallDelta(index, None, None, partial)
              }
            }
          }
          _ => ()
        }
        return Noop
      }
      if event_type == "content_block_start" {
        match obj.get("content_block") {
          Some(Object(block)) => {
            let block_type = match string_field(block, "type") {
              Some(value) => value
              None => ""
            }
            if block_type == "tool_use" {
              let index = match obj.get("index") {
                Some(Number(value, ..)) => value.to_int()
                _ => 0
              }
              let block_id = match string_field(block, "id") {
                Some(value) => Some(value)
                None => None
              }
              let name = match string_field(block, "name") {
                Some(value) => Some(value)
                None => None
              }
              return ToolCallDelta(index, block_id, name, "")
            }
          }
          _ => ()
        }
        return Noop
      }
      if event_type == "message_start" {
        match obj.get("message") {
          Some(Object(message)) =>
            match message.get("usage") {
              Some(Object(usage)) => {
                let (input_tokens, output_tokens, cache_read, cache_write) = anthropic_usage(
                  usage,
                )
                return UsageDelta(input_tokens, output_tokens, cache_read, cache_write)
              }
              _ => ()
            }
          _ => ()
        }
        return Noop
      }
      if event_type == "message_delta" {
        match obj.get("usage") {
          Some(Object(usage)) => {
            let (input_tokens, output_tokens, cache_read, cache_write) = anthropic_usage(
              usage,
            )
            return UsageDelta(input_tokens, output_tokens, cache_read, cache_write)
          }
          _ => ()
        }
        return Noop
      }
      if event_type == "message_stop" {
        return Done
      }
      if event_type == "error" {
        return ErrorDelta("provider stream error")
      }
      Noop
    }
    _ => Noop
  }
}

fn string_field_or(
  obj : Map[String, Json],
  key : String,
  fallback : String,
) -> String {
  match string_field(obj, key) {
    Some(value) => value
    None => fallback
  }
}

fn int_field_or(obj : Map[String, Json], key : String, fallback : Int) -> Int {
  match int_field(obj, key) {
    Some(value) => value
    None => fallback
  }
}

fn responses_error_message(obj : Map[String, Json]) -> String {
  let direct = string_field_or(obj, "message", "")
  if !direct.is_empty() {
    return direct
  }
  match obj.get("error") {
    Some(Object(error_obj)) => {
      let nested = string_field_or(error_obj, "message", "")
      if !nested.is_empty() {
        nested
      } else {
        "provider stream error"
      }
    }
    Some(String(text)) =>
      if !text.is_empty() {
        text
      } else {
        "provider stream error"
      }
    _ => "provider stream error"
  }
}

fn responses_usage_delta(response_obj : Map[String, Json]) -> SseDelta {
  match response_obj.get("usage") {
    Some(Object(usage)) => {
      let input_tokens = match int_field(usage, "input_tokens") {
        Some(value) => Some(value)
        None => int_field(usage, "prompt_tokens")
      }
      let output_tokens = match int_field(usage, "output_tokens") {
        Some(value) => Some(value)
        None => int_field(usage, "completion_tokens")
      }
      let mut cache_read : Int? = None
      let mut cache_write : Int? = None
      match usage.get("input_tokens_details") {
        Some(Object(details)) => {
          cache_read = int_field(details, "cached_tokens")
          cache_write = int_field(details, "cache_write_tokens")
        }
        _ => ()
      }
      if input_tokens is Some(_) ||
        output_tokens is Some(_) ||
        cache_read is Some(_) ||
        cache_write is Some(_) {
        UsageDelta(input_tokens, output_tokens, cache_read, cache_write)
      } else {
        Noop
      }
    }
    _ => Noop
  }
}

fn responses_item_call_id(item : Map[String, Json]) -> String? {
  match string_field(item, "call_id") {
    Some(value) if !value.is_empty() => Some(value)
    _ =>
      match string_field(item, "id") {
        Some(value) if !value.is_empty() => Some(value)
        _ => None
      }
  }
}

fn responses_item_name(item : Map[String, Json]) -> String? {
  match string_field(item, "name") {
    Some(value) if !value.is_empty() => Some(value)
    _ => None
  }
}

fn responses_append_content_text(
  builder : StringBuilder,
  parts_value : Json?,
  text_type : String,
  text_key : String,
) -> Unit {
  match parts_value {
    Some(Array(parts)) => {
      for part in parts {
        match part {
          Object(part_obj) =>
            if string_field_or(part_obj, "type", "") == text_type {
              let text = string_field_or(part_obj, text_key, "")
              if !text.is_empty() {
                builder.write_string(text)
              }
            }
          _ => ()
        }
      }
    }
    _ => ()
  }
}

fn responses_reasoning_text(item : Map[String, Json]) -> String {
  let builder = StringBuilder()
  responses_append_content_text(
    builder,
    item.get("summary"),
    "summary_text",
    "text",
  )
  responses_append_content_text(
    builder,
    item.get("content"),
    "reasoning_text",
    "text",
  )
  builder.to_string()
}

pub fn responses_parse_data(data : String) -> SseDelta {
  let trimmed = data.trim().to_owned()
  if trimmed.is_empty() {
    return Noop
  }
  if trimmed == "[DONE]" {
    return Done
  }
  let doc = try @json.parse(trimmed) catch { _ => return Noop }
  match doc {
    Object(obj) => {
      let event_type = string_field_or(obj, "type", "")
      if event_type == "response.output_text.delta" ||
        event_type == "response.refusal.delta" {
        let delta = string_field_or(obj, "delta", "")
        if !delta.is_empty() {
          return TextDelta(delta)
        }
        return Noop
      }
      if event_type == "response.output_text.done" {
        let text = string_field_or(obj, "text", "")
        if !text.is_empty() {
          return TextFinal(text)
        }
        return Noop
      }
      if event_type == "response.refusal.done" {
        let text = string_field_or(obj, "refusal", "")
        if !text.is_empty() {
          return TextFinal(text)
        }
        return Noop
      }
      if event_type == "response.reasoning_summary_text.delta" ||
        event_type == "response.reasoning_text.delta" {
        let delta = string_field_or(obj, "delta", "")
        if !delta.is_empty() {
          return ReasoningDelta(delta)
        }
        return Noop
      }
      if event_type == "response.reasoning_summary_text.done" ||
        event_type == "response.reasoning_text.done" {
        let text = string_field_or(obj, "text", "")
        if !text.is_empty() {
          return ReasoningFinal(text)
        }
        return Noop
      }
      if event_type == "response.output_item.added" {
        match obj.get("item") {
          Some(Object(item)) =>
            if string_field_or(item, "type", "") == "function_call" {
              let output_index = int_field_or(obj, "output_index", 0)
              return ToolCallDelta(
                output_index,
                responses_item_call_id(item),
                responses_item_name(item),
                string_field_or(item, "arguments", ""),
              )
            }
          _ => ()
        }
        return Noop
      }
      if event_type == "response.function_call_arguments.delta" {
        let delta = string_field_or(obj, "delta", "")
        if !delta.is_empty() {
          return ToolCallDelta(
            int_field_or(obj, "output_index", 0),
            None,
            None,
            delta,
          )
        }
        return Noop
      }
      if event_type == "response.function_call_arguments.done" {
        let arguments = string_field_or(obj, "arguments", "")
        if !arguments.is_empty() {
          return ToolCallFinal(
            int_field_or(obj, "output_index", 0),
            None,
            None,
            arguments,
          )
        }
        return Noop
      }
      if event_type == "response.output_item.done" {
        match obj.get("item") {
          Some(Object(item)) => {
            let item_type = string_field_or(item, "type", "")
            let output_index = int_field_or(obj, "output_index", 0)
            if item_type == "function_call" {
              return ToolCallFinal(
                output_index,
                responses_item_call_id(item),
                responses_item_name(item),
                string_field_or(item, "arguments", ""),
              )
            }
            if item_type == "message" {
              let builder = StringBuilder()
              responses_append_content_text(
                builder,
                item.get("content"),
                "output_text",
                "text",
              )
              responses_append_content_text(
                builder,
                item.get("content"),
                "refusal",
                "refusal",
              )
              if !builder.is_empty() {
                return TextFinal(builder.to_string())
              }
            }
            if item_type == "reasoning" {
              let text = responses_reasoning_text(item)
              let encrypted = string_field_or(item, "encrypted_content", "")
              if !encrypted.is_empty() {
                return ReasoningItem(Json::object(item))
              }
              if !text.is_empty() {
                return ReasoningFinal(text)
              }
            }
          }
          _ => ()
        }
        return Noop
      }
      if event_type == "response.completed" || event_type == "response.incomplete" {
        match obj.get("response") {
          Some(Object(response_obj)) => return responses_usage_delta(response_obj)
          _ => return Noop
        }
      }
      if event_type == "response.failed" {
        match obj.get("response") {
          Some(Object(response_obj)) =>
            match response_obj.get("error") {
              Some(Object(error_obj)) => return ErrorDelta(
                responses_error_message(error_obj),
              )
              _ => return ErrorDelta("provider stream error")
            }
          _ => return ErrorDelta("provider stream error")
        }
      }
      if event_type == "error" || obj.contains("error") {
        return ErrorDelta(responses_error_message(obj))
      }
      Noop
    }
    _ => Noop
  }
}
