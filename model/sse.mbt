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
