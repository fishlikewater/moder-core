fn obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn string_field(obj_map : Map[String, Json], key : String) -> String? {
  match obj_map.get(key) {
    Some(String(value)) => Some(value)
    _ => None
  }
}

fn int_field(obj_map : Map[String, Json], key : String) -> Int? {
  match obj_map.get(key) {
    Some(Number(value, ..)) => Some(value.to_int())
    _ => None
  }
}

pub fn estimate_tokens(text : String) -> Int {
  let chars = text.char_length()
  if chars <= 0 {
    0
  } else {
    (chars + 3) / 4
  }
}

pub fn latest_summary(
  events : Array[@session.SessionEvent],
) -> (String, Int)? {
  let mut found : (String, Int)? = None
  let mut index = events.length() - 1
  while found is None && index >= 0 {
    let event = events[index]
    if event.method_name == "summary" {
      match event.data {
        Object(map) => {
          let summary = match string_field(map, "summary") {
            Some(value) => value
            None => ""
          }
          let dropped = match int_field(map, "droppedBeforeSeq") {
            Some(value) => value
            None => 0
          }
          found = Some((summary, dropped))
        }
        _ => ()
      }
    }
    index = index - 1
  }
  found
}

fn assistant_message_from_completed(message : Json) -> Json? {
  match message {
    Object(map) => {
      let parts = match map.get("parts") {
        Some(Array(items)) => items
        _ => []
      }
      let text_builder = StringBuilder()
      let reasoning_items : Array[Json] = []
      let tool_calls : Array[Json] = []
      for part in parts {
        match part {
          Object(part_map) => {
            let part_type = match string_field(part_map, "type") {
              Some(value) => value
              None => ""
            }
            if part_type == "text" {
              match string_field(part_map, "text") {
                Some(text) => {
                  if !text_builder.is_empty() {
                    text_builder.write_string("\n")
                  }
                  text_builder.write_string(text)
                }
                None => ()
              }
            } else if part_type == "reasoning" {
              match part_map.get("reasoningItems") {
                Some(Array(items)) =>
                  for item in items {
                    reasoning_items.push(item)
                  }
                _ => ()
              }
            } else if part_type == "tool_call" {
              let call_id = match string_field(part_map, "callId") {
                Some(value) => value
                None => ""
              }
              let tool_name = match string_field(part_map, "tool") {
                Some(value) => value
                None => ""
              }
              let input_json = match part_map.get("input") {
                Some(input) => input
                None => Json::null()
              }
              tool_calls.push(
                obj([
                  ("id", Json::string(call_id)),
                  ("type", Json::string("function")),
                  (
                    "function",
                    obj([
                      ("name", Json::string(tool_name)),
                      ("arguments", Json::string(input_json.stringify())),
                    ]),
                  ),
                ]),
              )
            }
          }
          _ => ()
        }
      }
      let entries : Array[(String, Json)] = [
        ("role", Json::string("assistant")),
        ("content", Json::string(text_builder.to_string())),
      ]
      if tool_calls.length() > 0 {
        entries.push(("tool_calls", Json::array(tool_calls)))
      }
      if reasoning_items.length() > 0 {
        entries.push(("reasoning_items", Json::array(reasoning_items)))
      }
      Some(obj(entries))
    }
    _ => None
  }
}

pub fn message_from_completed(message : Json) -> Json? {
  assistant_message_from_completed(message)
}

fn tool_call_ids_from_message(message : Json) -> Array[String] {
  let ids : Array[String] = []
  match message {
    Object(map) =>
      match map.get("tool_calls") {
        Some(Array(calls)) =>
          for call in calls {
            match call {
              Object(call_map) =>
                match string_field(call_map, "id") {
                  Some(id) =>
                    if !id.is_empty() {
                      ids.push(id)
                    }
                  None => ()
                }
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  ids
}

fn flush_missing_tool_messages(
  messages : Array[Json],
  pending : Array[String],
) -> Unit {
  for call_id in pending {
    messages.push(
      obj([
        ("role", Json::string("tool")),
        ("tool_call_id", Json::string(call_id)),
        ("content", Json::string("tool call did not complete")),
      ]),
    )
  }
  pending.clear()
}

fn tool_completed_message(map : Map[String, Json]) -> Json {
  let call_id = match string_field(map, "callId") {
    Some(value) => value
    None => ""
  }
  let ok = match map.get("ok") {
    Some(True) => true
    Some(False) => false
    _ => false
  }
  let content = if ok {
    match string_field(map, "output") {
      Some(value) => value
      None => ""
    }
  } else {
    match map.get("error") {
      Some(Object(error_map)) =>
        match string_field(error_map, "message") {
          Some(value) => value
          None => "tool failed"
        }
      _ =>
        match string_field(map, "output") {
          Some(value) => value
          None => "tool failed"
        }
    }
  }
  obj([
    ("role", Json::string("tool")),
    ("tool_call_id", Json::string(call_id)),
    ("content", Json::string(content)),
  ])
}

fn turn_content_with_attachments(
  text : String,
  data : Map[String, Json],
) -> String {
  match data.get("attachments") {
    Some(Array(items)) =>
      if items.length() > 0 {
        let builder = StringBuilder()
        builder.write_string(text)
        builder.write_string("\n\nAttachments:")
        for item in items {
          match item {
            Object(attachment) => {
              let name = match string_field(attachment, "name") {
                Some(value) => value
                None => ""
              }
              let mime = match string_field(attachment, "mime") {
                Some(value) => value
                None => ""
              }
              let kind = match string_field(attachment, "kind") {
                Some(value) => value
                None => ""
              }
              let path = match string_field(attachment, "path") {
                Some(value) => value
                None => ""
              }
              builder.write_string("\n- ")
              builder.write_string(name)
              builder.write_string(" (")
              builder.write_string(mime)
              builder.write_string(") [")
              builder.write_string(kind)
              builder.write_string("]: ")
              builder.write_string(path)
            }
            _ => ()
          }
        }
        builder.to_string()
      } else {
        text
      }
    _ => text
  }
}

fn lower_bound_seq(
  events : Array[@session.SessionEvent],
  target : Int,
) -> Int {
  let mut low = 0
  let mut high = events.length()
  while low < high {
    let mid = low + (high - low) / 2
    if events[mid].seq < target {
      low = mid + 1
    } else {
      high = mid
    }
  }
  low
}

pub fn build_messages(
  events : Array[@session.SessionEvent],
  _system_text : String,
) -> Array[Json] {
  let messages : Array[Json] = []
  let summary = latest_summary(events)
  let dropped_before = match summary {
    Some((_text, dropped)) => dropped
    None => 0
  }
  match summary {
    Some((text, _)) =>
      if !text.is_empty() {
        messages.push(
          obj([
            ("role", Json::string("assistant")),
            (
              "content",
              Json::string("Summary of earlier conversation:\n" + text),
            ),
          ]),
        )
      }
    None => ()
  }
  let start = lower_bound_seq(events, dropped_before)
  let mut index = start
  let pending_tool_calls : Array[String] = []
  while index < events.length() {
    let event = events[index]
    if event.method_name == "turn/started" {
      if pending_tool_calls.length() > 0 {
        flush_missing_tool_messages(messages, pending_tool_calls)
      }
      match event.data {
        Object(map) =>
          match string_field(map, "inputText") {
            Some(text) => {
              let entries : Array[(String, Json)] = [
                ("role", Json::string("user")),
                (
                  "content",
                  Json::string(turn_content_with_attachments(text, map)),
                ),
              ]
              match map.get("attachments") {
                Some(Array(items)) if items.length() > 0 =>
                  entries.push(("attachments", Json::array(items)))
                _ => ()
              }
              messages.push(obj(entries))
            }
            None => ()
          }
        _ => ()
      }
    } else if event.method_name == "message/completed" {
      if pending_tool_calls.length() > 0 {
        flush_missing_tool_messages(messages, pending_tool_calls)
      }
      match event.data {
        Object(map) =>
          match map.get("message") {
            Some(message) =>
              match assistant_message_from_completed(message) {
                Some(assistant) => {
                  for call_id in tool_call_ids_from_message(assistant) {
                    pending_tool_calls.push(call_id)
                  }
                  messages.push(assistant)
                }
                None => ()
              }
            None => ()
          }
        _ => ()
      }
    } else if event.method_name == "tool/completed" {
      match event.data {
        Object(map) => {
          let call_id = match string_field(map, "callId") {
            Some(value) => value
            None => ""
          }
          let pending_index = pending_tool_calls.search(call_id)
          match pending_index {
            Some(position) => {
              let _ = pending_tool_calls.remove(position)
              messages.push(tool_completed_message(map))
            }
            None => ()
          }
        }
        _ => ()
      }
    }
    index = index + 1
  }
  if pending_tool_calls.length() > 0 {
    flush_missing_tool_messages(messages, pending_tool_calls)
  }
  messages
}

pub fn build_tool_messages(
  events : Array[@session.SessionEvent],
) -> Array[Json] {
  let messages : Array[Json] = []
  for event in events {
    if event.method_name == "tool/completed" {
      match event.data {
        Object(map) => messages.push(tool_completed_message(map))
        _ => ()
      }
    }
  }
  messages
}

pub fn latest_turn_events(
  events : Array[@session.SessionEvent],
) -> Array[@session.SessionEvent] {
  let mut start = -1
  let mut index = 0
  while index < events.length() {
    if events[index].method_name == "turn/started" {
      start = index
    }
    index = index + 1
  }
  if start <= 0 {
    return events
  }
  let result : Array[@session.SessionEvent] = []
  let mut position = start
  while position < events.length() {
    result.push(events[position])
    position = position + 1
  }
  result
}

pub fn build_system_prompt(
  base : String,
  system_text : String,
  _events : Array[@session.SessionEvent],
) -> String {
  let plan = PromptPlan::new()
  plan.push(PromptBlock::new("base", PromptLayer::Core, "", base))
  plan.push(host_context_block(system_text))
  plan.render()
}

pub fn build_system_prompt_with_workspace(
  base : String,
  system_text : String,
  _events : Array[@session.SessionEvent],
  workspace_instructions : String,
  skills_catalog : String,
) -> String {
  let plan = PromptPlan::new()
  plan.push(PromptBlock::new("base", PromptLayer::Core, "", base))
  plan.push(host_context_block(system_text))
  plan.push(workspace_instructions_block(workspace_instructions))
  plan.push(skills_catalog_block(skills_catalog))
  plan.render()
}

fn flatten_event_for_summary(event : @session.SessionEvent) -> String? {
  if event.method_name == "turn/started" {
    match event.data {
      Object(map) =>
        match string_field(map, "inputText") {
          Some(text) => Some("User: " + text)
          None => None
        }
      _ => None
    }
  } else if event.method_name == "message/completed" {
    match event.data {
      Object(map) =>
        match map.get("message") {
          Some(Object(message_map)) =>
            match message_map.get("parts") {
              Some(Array(parts)) => {
                let builder = StringBuilder()
                for part in parts {
                  match part {
                    Object(part_map) => {
                      let part_type = match string_field(part_map, "type") {
                        Some(value) => value
                        None => ""
                      }
                      if part_type == "text" {
                        match string_field(part_map, "text") {
                          Some(text) => builder.write_string(text)
                          None => ()
                        }
                      } else if part_type == "tool_call" {
                        let tool_name = match string_field(part_map, "tool") {
                          Some(value) => value
                          None => ""
                        }
                        builder.write_string("[tool_call " + tool_name + "]")
                      }
                    }
                    _ => ()
                  }
                }
                let text = builder.to_string()
                if text.is_empty() {
                  None
                } else {
                  Some("Assistant: " + text)
                }
              }
              _ => None
            }
          _ => None
        }
      _ => None
    }
  } else if event.method_name == "tool/completed" {
    match event.data {
      Object(map) => {
        let tool = match string_field(map, "tool") {
          Some(value) => value
          None => "tool"
        }
        let output = match string_field(map, "output") {
          Some(value) => value
          None => ""
        }
        Some("Tool(" + tool + "): " + output)
      }
      _ => None
    }
  } else if event.method_name == "summary" {
    match event.data {
      Object(map) =>
        match string_field(map, "summary") {
          Some(text) => Some("Previous summary: " + text)
          None => None
        }
      _ => None
    }
  } else {
    None
  }
}

fn compact_split_preserving_tool_pairing(
  events : Array[@session.SessionEvent],
  split_index : Int,
) -> Int {
  let mut boundary = 0
  let mut index = 0
  while index < events.length() && index <= split_index {
    if events[index].method_name == "turn/started" { boundary = index }
    index += 1
  }
  let mut following = split_index
  while following < events.length() {
    let method_name = events[following].method_name
    if method_name == "turn/started" { return following }
    if method_name == "message/completed" || method_name == "tool/completed" { break }
    following += 1
  }
  boundary
}

pub fn compact_prompt(
  events : Array[@session.SessionEvent],
  keep_recent : Int,
) -> (String, Int) {
  let last_seq = if events.length() > 0 {
    events[events.length() - 1].seq
  } else {
    0
  }
  let keep_count = if keep_recent < 0 { 0 } else { keep_recent }
  let raw_split_index = if events.length() > keep_count {
    events.length() - keep_count
  } else {
    events.length()
  }
  let split_index = compact_split_preserving_tool_pairing(
    events,
    raw_split_index,
  )
  let proposed = if split_index < events.length() {
    events[split_index].seq
  } else {
    last_seq + 1
  }
  let prior = latest_summary(events)
  let previous_cutoff = match prior { Some((_, cutoff)) => cutoff; None => 0 }
  let dropped_before = if proposed > previous_cutoff { proposed } else { previous_cutoff }
  (render_compaction(events, dropped_before, 0), dropped_before)
}

fn render_compaction(events : Array[@session.SessionEvent], dropped_before : Int, token_limit : Int) -> String {
  let prior = latest_summary(events)
  let previous_cutoff = match prior { Some((_, cutoff)) => cutoff; None => 0 }
  let builder = StringBuilder()
  builder.write_string(
    "Summarize the following conversation history concisely for future turns. Keep goals, decisions, file paths and unfinished work.\n\n",
  )
  if prior is Some((summary, _)) && !summary.is_empty() {
    builder.write_string("Previous summary: " + summary + "\n")
  }
  let mut index = lower_bound_seq(events, previous_cutoff)
  while index < events.length() {
    let event = events[index]
    let should_include = event.method_name != "summary" && event.seq < dropped_before
    if should_include {
      match flatten_event_for_summary(event) {
        Some(line) => {
          let bounded = if event.method_name == "tool/completed" && line.length() > 2048 {
            line[:2048].to_owned() + " [tool output truncated]"
          } else { line }
          builder.write_string(bounded)
          builder.write_string("\n")
        }
        None => ()
      }
    }
    index = index + 1
  }
  let prompt = builder.to_string()
  if token_limit > 0 && estimate_tokens(prompt) > token_limit {
    return ""
  }
  prompt
}
