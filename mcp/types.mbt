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

pub(all) struct McpResource {
  uri : String
  name : String
  description : String
  mime_type : String?
}

pub(all) struct McpPrompt {
  name : String
  description : String
  arguments : Json?
}

pub(all) enum McpRequestOutcome {
  McpResult(Json)
  McpError(String)
  McpUpstreamError(String)
  McpTimeout
  McpCancelled
  McpBroken(String)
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

pub fn sanitize_mcp_error_text(text : String) -> String {
  if mcp_content_error(text) is Some(_) {
    return "MCP JSON-RPC error"
  }
  let builder = StringBuilder()
  let mut count = 0
  for character in text.iter() {
    if count >= 512 {
      break
    }
    if character.is_ascii_control() {
      builder.write_char(' ')
    } else {
      builder.write_char(character)
    }
    count = count + 1
  }
  let cleaned = builder.to_string().trim().to_owned()
  if cleaned.is_empty() {
    "MCP JSON-RPC error"
  } else {
    cleaned
  }
}

pub fn jsonrpc_error_message(doc : Json) -> String? {
  match doc {
    Object(map) =>
      match map.get("error") {
        Some(Object(err)) =>
          match err.get("message") {
            Some(String(message)) if !message.trim().is_empty() =>
              Some(sanitize_mcp_error_text(message))
            _ => Some("MCP JSON-RPC error")
          }
        Some(String(message)) if !message.trim().is_empty() =>
          Some(sanitize_mcp_error_text(message))
        Some(_) => Some("MCP JSON-RPC error")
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

pub fn parse_mcp_resources(result : Json) -> Array[McpResource] {
  let resources : Array[McpResource] = []
  match result {
    Object(map) =>
      match map.get("resources") {
        Some(Array(items)) =>
          for item in items {
            match item {
              Object(resource) => {
                let uri = match resource.get("uri") { Some(String(value)) => value.trim().to_owned(); _ => "" }
                if mcp_check_metadata(uri, "resource uri", true) is None {
                  let name = match resource.get("name") { Some(String(value)) => value; _ => uri }
                  let description = match resource.get("description") { Some(String(value)) => value; _ => "" }
                  let mime_type = match resource.get("mimeType") { Some(String(value)) => Some(value); _ => None }
                  if mcp_check_metadata(name, "resource name", true) is Some(_) ||
                    mcp_check_metadata(description, "description", false) is Some(_) {
                    continue
                  }
                  if mime_type is Some(mime) && mcp_check_metadata(mime, "mimeType", false) is Some(_) {
                    continue
                  }
                  resources.push({ uri, name, description, mime_type })
                }
              }
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  resources
}

fn mcp_prompt_arguments(items : Array[Json]) -> Json? {
  if items.length() > mcp_max_result_items {
    return None
  }
  let arguments : Array[Json] = []
  for item in items {
    guard item is Object(fields) else { return None }
    guard fields.get("name") is Some(String(name)) else { return None }
    if mcp_check_metadata(name, "argument name", true) is Some(_) { return None }
    let entries = [("name", Json::string(name))]
    for key in ["description", "title"] {
      match fields.get(key) {
        None => ()
        Some(String(value)) if mcp_check_metadata(value, key, false) is None =>
          entries.push((key, Json::string(value)))
        _ => return None
      }
    }
    match fields.get("required") {
      Some(True) => entries.push(("required", Json::boolean(true)))
      Some(False) => entries.push(("required", Json::boolean(false)))
      None => ()
      _ => return None
    }
    arguments.push(mcp_make_object(entries))
  }
  Some(Json::array(arguments))
}

pub fn parse_mcp_prompts(result : Json) -> Array[McpPrompt] {
  let prompts : Array[McpPrompt] = []
  match result {
    Object(map) =>
      match map.get("prompts") {
        Some(Array(items)) =>
          for item in items {
            match item {
              Object(prompt) => {
                let name = match prompt.get("name") { Some(String(value)) => value.trim().to_owned(); _ => "" }
                if mcp_check_metadata(name, "prompt name", true) is None {
                  let description = match prompt.get("description") { Some(String(value)) => value; _ => "" }
                  if mcp_check_metadata(description, "description", false) is Some(_) { continue }
                  let arguments = match prompt.get("arguments") {
                    None => None
                    Some(Array(values)) => match mcp_prompt_arguments(values) {
                      Some(cleaned) => Some(cleaned)
                      None => continue
                    }
                    Some(_) => continue
                  }
                  prompts.push({ name, description, arguments })
                }
              }
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  prompts
}

pub fn parse_mcp_capabilities(result : Json) -> Array[String] {
  let capabilities : Array[String] = []
  match result {
    Object(map) =>
      match map.get("capabilities") {
        Some(Object(values)) => {
          for key, value in values {
            if key == "tools" || key == "resources" || key == "prompts" ||
              key == "logging" || key == "completions" || key == "sampling" {
              match value {
                Object(_) => capabilities.push(key)
                _ => ()
              }
            }
          }
        }
        _ => ()
      }
    _ => ()
  }
  capabilities
}

let mcp_max_result_bytes : Int = 256 * 1024
let mcp_max_text_bytes : Int = 64 * 1024
let mcp_max_metadata_chars : Int = 2048
let mcp_max_result_items : Int = 128
let mcp_max_content_blocks : Int = 32

priv enum McpBoundedResult {
  McpBoundedOk(Json)
  McpBoundedError(String)
}

fn mcp_content_error(text : String) -> String? {
  let lower = text.to_lower()
  if lower.contains(";base64,") || lower.contains("data:image/") ||
    lower.contains("data:audio/") || lower.contains("data:video/") ||
    lower.contains("ivborw0kggo") || lower.contains("/9j/4aa") {
    return Some("mcp_result_binary_unsupported: inline media data")
  }
  if lower.contains("?") {
    for marker in ["signature=", "?sig=", "&sig=", "token=", "api_key=", "api-key=", "?key=", "&key=", "credential="] {
      if lower.contains(marker) {
        return Some("mcp_result_sensitive_url: signed URL in MCP content")
      }
    }
  }
  if lower.contains("bearer ") || lower.contains("authorization:") ||
    lower.contains("x-api-key:") || lower.contains("sk-proj-") ||
    lower.contains("sk-ant-") || lower.contains("set-cookie:") {
    return Some("mcp_result_sensitive: credentials in MCP content")
  }
  None
}

fn mcp_check_metadata(
  value : String,
  label : String,
  required : Bool,
) -> String? {
  if value.length() > mcp_max_metadata_chars {
    return Some("mcp_result_too_large: " + label + " exceeds metadata limit")
  }
  if required && value.trim().is_empty() {
    return Some("invalid_mcp_result: " + label + " must be a non-empty string")
  }
  for character in value.iter() {
    if character.is_ascii_control() {
      return Some("invalid_mcp_result: " + label + " contains control characters")
    }
  }
  mcp_content_error(value)
}

fn mcp_check_text(value : String, label : String) -> String? {
  if value.length() > mcp_max_text_bytes || @utf8.encode(value).length() > mcp_max_text_bytes {
    return Some("mcp_result_too_large: " + label + " exceeds text limit")
  }
  mcp_content_error(value)
}

fn mcp_bounded_frame(value : Json) -> McpBoundedResult {
  if @utf8.encode(value.stringify()).length() > mcp_max_result_bytes {
    McpBoundedError(
      "mcp_result_too_large: MCP result exceeds the 256 KiB MBP frame limit",
    )
  } else {
    McpBoundedOk(value)
  }
}

fn mcp_sanitize_resource_read_result(result : Json) -> McpBoundedResult {
  let map = match result {
    Object(value) => value
    _ => return McpBoundedError("invalid_mcp_result: expected object result")
  }
  let contents = match map.get("contents") {
    Some(Array(items)) => items
    Some(_) => return McpBoundedError("invalid_mcp_result: contents must be an array")
    None => return McpBoundedError("invalid_mcp_result: resources/read result missing contents")
  }
  if contents.length() > mcp_max_result_items {
    return McpBoundedError("mcp_result_too_large: resources/read returned too many contents")
  }
  let sanitized : Array[Json] = []
  for item in contents {
    match mcp_text_resource(item) {
      McpBoundedOk(value) => sanitized.push(value)
      McpBoundedError(message) => return McpBoundedError(message)
    }
  }
  mcp_bounded_frame(mcp_make_object([("contents", Json::array(sanitized))]))
}

fn mcp_text_resource(resource : Json) -> McpBoundedResult {
  let map = match resource {
    Object(value) => value
    _ => return McpBoundedError("invalid_mcp_result: resource must be an object")
  }
  let uri = match map.get("uri") {
    Some(String(value)) => value
    _ => return McpBoundedError("invalid_mcp_result: expected resource uri")
  }
  match mcp_check_metadata(uri, "resource uri", true) {
    Some(message) => return McpBoundedError(message)
    None => ()
  }
  let entries : Array[(String, Json)] = [("uri", Json::string(uri))]
  match map.get("mimeType") {
    None => ()
    Some(String(value)) => {
      match mcp_check_metadata(value, "resource mimeType", false) {
        Some(message) => return McpBoundedError(message)
        None => ()
      }
      entries.push(("mimeType", Json::string(value)))
    }
    Some(_) =>
      return McpBoundedError("invalid_mcp_result: resource mimeType must be a string")
  }
  match map.get("blob") {
    None | Some(Null) => ()
    Some(_) =>
      return McpBoundedError(
        "mcp_result_binary_unsupported: binary resource blob",
      )
  }
  let text = match map.get("text") {
    Some(String(value)) => value
    _ => return McpBoundedError("invalid_mcp_result: resource must contain text")
  }
  match mcp_check_text(text, "resource text") {
    None => entries.push(("text", Json::string(text)))
    Some(message) => return McpBoundedError(message)
  }
  McpBoundedOk(mcp_make_object(entries))
}

fn mcp_sanitize_prompt_content_block(block : Json) -> McpBoundedResult {
  let map = match block {
    Object(value) => value
    _ => return McpBoundedError("invalid_mcp_result: prompt content must be an object")
  }
  let content_type = match map.get("type") {
    Some(String(value)) => value
    Some(_) =>
      return McpBoundedError("invalid_mcp_result: prompt content type must be a string")
    None =>
      return McpBoundedError("invalid_mcp_result: prompt content missing type")
  }
  match content_type {
    "text" => {
      let text = match map.get("text") {
        Some(String(value)) => value
        Some(_) =>
          return McpBoundedError("invalid_mcp_result: prompt text must be a string")
        None =>
          return McpBoundedError("invalid_mcp_result: prompt text content missing text")
      }
      match mcp_check_text(text, "prompt text") {
        Some(message) => McpBoundedError(message)
        None =>
          McpBoundedOk(
            mcp_make_object([
              ("type", Json::string("text")),
              ("text", Json::string(text)),
            ]),
          )
      }
    }
    "image" | "audio" =>
      McpBoundedError(
        "mcp_result_binary_unsupported: prompts/get cannot return image or audio content",
      )
    "resource" => {
      let resource = match map.get("resource") {
        Some(value) => value
        None =>
          return McpBoundedError("invalid_mcp_result: prompt resource content missing resource")
      }
      match mcp_text_resource(resource) {
        McpBoundedOk(value) =>
          McpBoundedOk(
            mcp_make_object([
              ("type", Json::string("resource")),
              ("resource", value),
            ]),
          )
        McpBoundedError(message) => McpBoundedError(message)
      }
    }
    "resource_link" => {
      let uri = match map.get("uri") {
        Some(String(value)) => value
        Some(_) =>
          return McpBoundedError("invalid_mcp_result: resource link uri must be a string")
        None =>
          return McpBoundedError("invalid_mcp_result: resource link missing uri")
      }
      match mcp_check_metadata(uri, "resource link uri", true) {
        Some(message) => return McpBoundedError(message)
        None => ()
      }
      let name = match map.get("name") {
        Some(String(value)) => value
        Some(_) =>
          return McpBoundedError("invalid_mcp_result: resource link name must be a string")
        None =>
          return McpBoundedError("invalid_mcp_result: resource link missing name")
      }
      match mcp_check_metadata(name, "resource link name", true) {
        Some(message) => return McpBoundedError(message)
        None => ()
      }
      let entries : Array[(String, Json)] = [
        ("type", Json::string("resource_link")),
        ("uri", Json::string(uri)),
        ("name", Json::string(name)),
      ]
      for key in ["title", "description", "mimeType"] {
        match map.get(key) {
          None => ()
          Some(String(value)) => {
            match mcp_check_metadata(value, "resource link " + key, false) {
              Some(message) => return McpBoundedError(message)
              None => ()
            }
            entries.push((key, Json::string(value)))
          }
          Some(_) =>
            return McpBoundedError(
              "invalid_mcp_result: resource link " + key + " must be a string",
            )
        }
      }
      McpBoundedOk(mcp_make_object(entries))
    }
    _ =>
      McpBoundedError(
        "mcp_result_unsupported_content: prompts/get returned an unsupported content type",
      )
  }
}

fn mcp_sanitize_prompt_content(content : Json) -> McpBoundedResult {
  match content {
    Object(_) => mcp_sanitize_prompt_content_block(content)
    Array(items) => {
      if items.length() > mcp_max_content_blocks {
        return McpBoundedError(
          "mcp_result_too_large: prompt message contains too many content blocks",
        )
      }
      let sanitized : Array[Json] = []
      for item in items {
        match mcp_sanitize_prompt_content_block(item) {
          McpBoundedOk(value) => sanitized.push(value)
          McpBoundedError(message) => return McpBoundedError(message)
        }
      }
      McpBoundedOk(Json::array(sanitized))
    }
    _ =>
      McpBoundedError("invalid_mcp_result: prompt content must be an object or array")
  }
}

fn mcp_sanitize_prompt_result(result : Json) -> McpBoundedResult {
  let map = match result {
    Object(value) => value
    _ => return McpBoundedError("invalid_mcp_result: expected object result")
  }
  let entries : Array[(String, Json)] = []
  match map.get("description") {
    None => ()
    Some(String(value)) => {
      match mcp_check_metadata(value, "prompt description", false) {
        Some(message) => return McpBoundedError(message)
        None => ()
      }
      entries.push(("description", Json::string(value)))
    }
    Some(_) =>
      return McpBoundedError("invalid_mcp_result: prompt description must be a string")
  }
  let messages = match map.get("messages") {
    Some(Array(items)) => items
    Some(_) => return McpBoundedError("invalid_mcp_result: prompt messages must be an array")
    None => return McpBoundedError("invalid_mcp_result: prompts/get result missing messages")
  }
  if messages.length() > mcp_max_result_items {
    return McpBoundedError("mcp_result_too_large: prompts/get returned too many messages")
  }
  let sanitized : Array[Json] = []
  for message in messages {
    let message_map = match message {
      Object(value) => value
      _ => return McpBoundedError("invalid_mcp_result: prompt message must be an object")
    }
    let role = match message_map.get("role") {
      Some(String(value)) => value
      Some(_) => return McpBoundedError("invalid_mcp_result: prompt role must be a string")
      None => return McpBoundedError("invalid_mcp_result: prompt message missing role")
    }
    if role != "user" && role != "assistant" {
      return McpBoundedError("invalid_mcp_result: expected user or assistant role")
    }
    let content = match message_map.get("content") {
      Some(value) => value
      None => return McpBoundedError("invalid_mcp_result: prompt message missing content")
    }
    match mcp_sanitize_prompt_content(content) {
      McpBoundedOk(value) =>
        sanitized.push(
          mcp_make_object([
            ("role", Json::string(role)),
            ("content", value),
          ]),
        )
      McpBoundedError(message) => return McpBoundedError(message)
    }
  }
  entries.push(("messages", Json::array(sanitized)))
  mcp_bounded_frame(mcp_make_object(entries))
}

pub fn bounded_mcp_request_result(
  method_name : String,
  result : Json,
) -> McpRequestOutcome {
  let sanitized = if method_name == "resources/read" {
    mcp_sanitize_resource_read_result(result)
  } else if method_name == "prompts/get" {
    mcp_sanitize_prompt_result(result)
  } else {
    return McpResult(result)
  }
  match sanitized {
    McpBoundedOk(value) => McpResult(value)
    McpBoundedError(message) => McpError(message)
  }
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
