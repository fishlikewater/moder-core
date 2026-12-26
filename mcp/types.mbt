pub fn mcp_tool_name(server_name : String, tool_name : String) -> String {
  "mcp__" + server_name + "__" + tool_name
}

pub(all) struct McpServerConfig {
  name : String
  transport : String
  command : String
  args : Array[String]
  env : Map[String, String]
  cwd : String
  timeout_ms : Int
  url : String
  headers : Map[String, String]
  enabled : Bool
}

pub(all) struct McpServerStatus {
  name : String
  status : String
  transport : String
  tool_count : Int
  error_message : String?
  failure_kind : String?
  capabilities : Array[String]
}

pub(all) struct McpTool {
  name : String
  server : String
  original_name : String
  description : String
  input_schema : Json
  timeout_ms : Int
}

pub(all) struct McpToolCallResult {
  ok : Bool
  output : String
  error_code : String?
  error_message : String?
}

pub(all) struct McpConnectError {
  name : String
  message : String
}

pub(all) struct McpApplyResult {
  connected : Array[String]
  errors : Array[McpConnectError]
}

pub fn McpToolCallResult::success(output : String) -> McpToolCallResult {
  { ok: true, output: output, error_code: None, error_message: None }
}

pub fn McpToolCallResult::failure(
  code : String,
  message : String,
) -> McpToolCallResult {
  { ok: false, output: "", error_code: Some(code), error_message: Some(message) }
}

fn failure_with_output(
  code : String,
  message : String,
  output : String,
) -> McpToolCallResult {
  {
    ok: false,
    output: output,
    error_code: Some(code),
    error_message: Some(message),
  }
}

fn string_map_equal(
  a : Map[String, String],
  b : Map[String, String],
) -> Bool {
  if a.length() != b.length() {
    return false
  }
  for key, value in a {
    match b.get(key) {
      Some(other) =>
        if other != value {
          return false
        }
      None => return false
    }
  }
  true
}

fn string_array_equal(a : Array[String], b : Array[String]) -> Bool {
  if a.length() != b.length() {
    return false
  }
  let mut index = 0
  while index < a.length() {
    if a[index] != b[index] {
      return false
    }
    index = index + 1
  }
  true
}

pub fn McpServerConfig::equals(
  self : McpServerConfig,
  other : McpServerConfig,
) -> Bool {
  self.enabled == other.enabled &&
  self.transport == other.transport &&
  self.command == other.command &&
  self.url == other.url &&
  self.cwd == other.cwd &&
  self.timeout_ms == other.timeout_ms &&
  string_array_equal(self.args, other.args) &&
  string_map_equal(self.env, other.env) &&
  string_map_equal(self.headers, other.headers)
}

fn mcp_make_object(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn mcp_string_field(map : Map[String, Json], key : String) -> String? {
  match map.get(key) {
    Some(String(value)) => Some(value)
    _ => None
  }
}

fn mcp_int_field(map : Map[String, Json], key : String) -> Int? {
  match map.get(key) {
    Some(Number(value, ..)) => Some(value.to_int64().to_int())
    _ => None
  }
}

pub fn jsonrpc_id_matches(id : Json, expected : Int) -> Bool {
  match id {
    Number(value, ..) =>
      value == value.to_int64().to_double() &&
      value.to_int64().to_int() == expected
    String(text) => text == expected.to_string()
    _ => false
  }
}

pub fn jsonrpc_error_message(doc : Json) -> String? {
  match doc {
    Object(map) =>
      match map.get("error") {
        Some(Object(err)) =>
          match err.get("message") {
            Some(String(message)) => Some(message)
            _ => Some(doc.stringify())
          }
        Some(String(message)) => Some(message)
        Some(_) => Some(doc.stringify())
        None => None
      }
    _ => None
  }
}

pub fn parse_mcp_tools(result : Json, server_name : String) -> Array[McpTool] {
  let tools : Array[McpTool] = []
  match result {
    Object(map) =>
      match map.get("tools") {
        Some(Array(items)) => {
          for item in items {
            match item {
              Object(tool_map) => {
                let original_name = match tool_map.get("name") {
                  Some(String(value)) => value.trim().to_owned()
                  _ => ""
                }
                if !original_name.is_empty() {
                  let description = match mcp_string_field(tool_map, "description") {
                    Some(value) => value
                    None => ""
                  }
                  let input_schema = match tool_map.get("inputSchema") {
                    Some(value) => value
                    None =>
                      match tool_map.get("input_schema") {
                        Some(value) => value
                        None =>
                          mcp_make_object([("type", Json::string("object"))])
                      }
                  }
                  let timeout_ms = match mcp_int_field(tool_map, "timeoutMs") {
                    Some(value) =>
                      if value > 0 && value <= 1800000 {
                        value
                      } else {
                        120000
                      }
                    None => 120000
                  }
                  tools.push({
                    name: mcp_tool_name(server_name, original_name),
                    server: server_name,
                    original_name: original_name,
                    description: description,
                    input_schema: input_schema,
                    timeout_ms: timeout_ms,
                  })
                }
              }
              _ => ()
            }
          }
        }
        _ => ()
      }
    _ => ()
  }
  tools
}

pub fn parse_mcp_capabilities(result : Json) -> Array[String] {
  let capabilities : Array[String] = []
  match result {
    Object(map) =>
      match map.get("capabilities") {
        Some(Object(values)) => {
          for key, _ in values {
            if key == "tools" || key == "resources" || key == "prompts" ||
              key == "logging" || key == "completions" || key == "sampling" {
              capabilities.push(key)
            }
          }
        }
        _ => ()
      }
    _ => ()
  }
  capabilities
}

fn join_text_parts(parts : Array[String], separator : String) -> String {
  let builder = StringBuilder()
  let mut index = 0
  while index < parts.length() {
    if index > 0 {
      builder.write_string(separator)
    }
    builder.write_string(parts[index])
    index = index + 1
  }
  builder.to_string()
}

pub fn parse_mcp_call_result(result : Json) -> McpToolCallResult {
  match result {
    Object(map) => {
      let is_error = match map.get("isError") {
        Some(True) => true
        _ => false
      }
      let parts : Array[String] = []
      let mut has_content = false
      match map.get("content") {
        Some(Array(items)) => {
          has_content = true
          for item in items {
            match item {
              Object(item_map) =>
                match item_map.get("type") {
                  Some(String("text")) =>
                    match item_map.get("text") {
                      Some(String(text)) => parts.push(text)
                      _ => ()
                    }
                  _ => parts.push(item.stringify())
                }
              _ => parts.push(item.stringify())
            }
          }
        }
        _ => ()
      }
      let mut output = join_text_parts(parts, "\n")
      if !has_content {
        match map.get("structuredContent") {
          Some(value) => output = value.stringify()
          None => output = result.stringify()
        }
      }
      if is_error {
        failure_with_output(
          "mcp_tool_error",
          if output.is_empty() {
            "MCP tool returned an error"
          } else {
            output
          },
          output,
        )
      } else {
        McpToolCallResult::success(output)
      }
    }
    _ => McpToolCallResult::failure("mcp_error", "MCP tool result malformed")
  }
}

pub fn parse_json_option(text : String) -> Json? {
  let doc = try @json.parse(text) catch { _ => return None }
  Some(doc)
}

pub fn parse_sse_messages(body : String) -> Array[Json] {
  let messages : Array[Json] = []
  let mut data_lines : Array[String] = []
  for raw_line in body.split("\n") {
    let line = raw_line.to_owned().trim_end(chars="\r").to_owned()
    if line.is_empty() {
      if data_lines.length() > 0 {
        let payload = join_text_parts(data_lines, "\n")
        match parse_json_option(payload) {
          Some(doc) => messages.push(doc)
          None => ()
        }
        data_lines = []
      }
    } else if line.has_prefix("data:") {
      let value = line[5:].trim().to_owned()
      data_lines.push(value)
    }
  }
  if data_lines.length() > 0 {
    let payload = join_text_parts(data_lines, "\n")
    match parse_json_option(payload) {
      Some(doc) => messages.push(doc)
      None => ()
    }
  }
  messages
}

pub fn select_jsonrpc_response(
  messages : Array[Json],
  expected : Int,
) -> Json? {
  for message in messages {
    match message {
      Object(map) =>
        match map.get("id") {
          Some(id_value) =>
            if jsonrpc_id_matches(id_value, expected) {
              return Some(message)
            }
          None => ()
        }
      _ => ()
    }
  }
  None
}
