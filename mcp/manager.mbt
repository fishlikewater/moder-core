pub(all) struct McpEntry {
  config : McpServerConfig
  tools : Array[McpTool]
  resources : Array[McpResource]
  prompts : Array[McpPrompt]
  capabilities : Array[String]
  stdio : StdioConnection?
  http : HttpConnection?
  mut broken : Bool
}

pub struct McpManager {
  mut entries : Map[String, McpEntry]
  mut statuses : Map[String, McpServerStatus]
}

pub fn McpManager::new() -> McpManager {
  { entries: Map([]), statuses: Map([]) }
}

async fn close_entry(entry : McpEntry) -> Unit {
  match entry.stdio {
    Some(conn) => close_stdio(conn)
    None => ()
  }
}

async fn connect_entry(
  config : McpServerConfig,
  cwd : String,
  timeout_ms : Int,
) -> (McpEntry?, String) {
  if config.transport == "stdio" {
    let (conn_opt, tools, resources, prompts, capabilities, error_message) = stdio_connect(config, cwd, timeout_ms)
    match conn_opt {
      Some(conn) =>
        (
          Some({
            config: config,
            tools: tools,
            resources: resources,
            prompts: prompts,
            capabilities: capabilities,
            stdio: Some(conn),
            http: None,
            broken: false,
          }),
          "",
        )
      None => (None, error_message)
    }
  } else {
    let (conn_opt, tools, resources, prompts, capabilities, error_message) = http_connect(config, timeout_ms)
    match conn_opt {
      Some(conn) =>
        (
          Some({
            config: config,
            tools: tools,
            resources: resources,
            prompts: prompts,
            capabilities: capabilities,
            stdio: None,
            http: Some(conn),
            broken: false,
          }),
          "",
        )
      None => (None, error_message)
    }
  }
}

pub async fn McpManager::apply(
  self : McpManager,
  configs : Array[McpServerConfig],
  cwd : String,
) -> McpApplyResult {
  let desired : Map[String, McpServerConfig] = Map([])
  for config in configs {
    desired.set(config.name, config)
  }
  let removals : Array[String] = []
  for name, entry in self.entries {
    let remove = match desired.get(name) {
      Some(next) =>
        !next.enabled ||
        entry.broken ||
        !entry.config.equals(next)
      None => true
    }
    if remove {
      removals.push(name)
    }
  }
  for name in removals {
    match self.entries.get(name) {
      Some(entry) => close_entry(entry)
      None => ()
    }
    self.entries.remove(name)
  }
  let stale_statuses : Array[String] = []
  for name, _status in self.statuses {
    if !desired.contains(name) {
      stale_statuses.push(name)
    }
  }
  for name in stale_statuses {
    self.statuses.remove(name)
  }
  let connected : Array[String] = []
  let errors : Array[McpConnectError] = []
  for config in configs {
    if !config.enabled {
      self.statuses.set(config.name, {
        name: config.name,
        status: "disabled",
        transport: config.transport,
        tool_count: 0,
        error_message: None,
        failure_kind: None,
        capabilities: [],
      })
    } else {
      match self.entries.get(config.name) {
        Some(entry) => {
          connected.push(config.name)
          self.statuses.set(config.name, {
            name: config.name,
            status: "connected",
            transport: config.transport,
            tool_count: entry.tools.length(),
            error_message: None,
            failure_kind: None,
            capabilities: entry.capabilities,
          })
        }
        None => {
          let timeout_ms = if config.timeout_ms > 0 {
            config.timeout_ms
          } else {
            30000
          }
          let cwd = if config.cwd.is_empty() { cwd } else { config.cwd }
          let (entry_opt, connection_error) = connect_entry(
            config,
            cwd,
            timeout_ms,
          )
          let error_message = if config.echoes_secret(connection_error) {
            "MCP connection failed"
          } else { connection_error }
          match entry_opt {
            Some(entry) => {
              self.entries.set(config.name, entry)
              connected.push(config.name)
              self.statuses.set(config.name, {
                name: config.name,
                status: "connected",
                transport: config.transport,
                tool_count: entry.tools.length(),
                error_message: None,
                failure_kind: None,
                capabilities: entry.capabilities,
              })
            }
            None => {
              errors.push({
                name: config.name,
                message: error_message,
              })
              self.statuses.set(config.name, {
                name: config.name,
                status: "failed",
                transport: config.transport,
                tool_count: 0,
                error_message: Some(error_message),
                failure_kind: Some(mcp_connect_failure_kind(config, error_message)),
                capabilities: [],
              })
            }
          }
        }
      }
    }
  }
  { connected: connected, errors: errors }
}

fn mcp_connect_failure_kind(
  config : McpServerConfig,
  message : String,
) -> String {
  if message.contains("timed out") {
    "connection_timeout"
  } else if config.transport == "stdio" &&
    message == "failed to start MCP server" {
    "process_start_failed"
  } else if config.transport == "http" &&
    message == "MCP http request failed" {
    "network_unreachable"
  } else {
    "protocol_negotiation_failed"
  }
}

pub fn McpManager::status_snapshots(
  self : McpManager,
) -> Array[McpServerStatus] {
  let statuses : Array[McpServerStatus] = []
  for name, status in self.statuses {
    match self.entries.get(name) {
      Some(entry) if entry.broken =>
        statuses.push({
          name: name,
          status: "failed",
          transport: status.transport,
          tool_count: 0,
          error_message: Some("MCP server became unavailable"),
          failure_kind: Some("unexpected_disconnect"),
          capabilities: status.capabilities,
        })
      _ => statuses.push(status)
    }
  }
  statuses
}

fn find_tool_entry(
  self : McpManager,
  name : String,
) -> (String, McpTool)? {
  for server_name, entry in self.entries {
    for tool in entry.tools {
      if tool.name == name {
        return Some((server_name, tool))
      }
    }
  }
  None
}

fn McpServerConfig::echoes_secret(self : McpServerConfig, text : String) -> Bool {
  for fields in [self.headers, self.env] {
    for key, value in fields {
      let name = key.to_lower()
      if name.contains("auth") || name.contains("key") || name.contains("token") ||
        name.contains("secret") || name.contains("cookie") || name.contains("password") {
        for part in value.split(" ") {
          if !part.is_empty() && part != "Bearer" && part != "Basic" &&
            (text.contains(part) || text.contains(Json::string(part.to_owned()).stringify().trim(chars="\"").to_owned())) {
            return true
          }
        }
      }
    }
  }
  false
}

pub fn McpManager::resource_snapshots(self : McpManager) -> Array[Json] {
  let result : Array[Json] = []
  for server_name, entry in self.entries {
    for resource in entry.resources {
      let entries : Array[(String, Json)] = [
        ("server", Json::string(server_name)),
        ("uri", Json::string(resource.uri)),
        ("name", Json::string(resource.name)),
        ("description", Json::string(resource.description)),
      ]
      match resource.mime_type { Some(value) => entries.push(("mimeType", Json::string(value))); None => () }
      let snapshot = mcp_make_object(entries)
      if !entry.config.echoes_secret(snapshot.stringify()) { result.push(snapshot) }
    }
  }
  result
}

pub fn McpManager::prompt_snapshots(self : McpManager) -> Array[Json] {
  let result : Array[Json] = []
  for server_name, entry in self.entries {
    for prompt in entry.prompts {
      let entries : Array[(String, Json)] = [
        ("server", Json::string(server_name)),
        ("name", Json::string(prompt.name)),
        ("description", Json::string(prompt.description)),
      ]
      match prompt.arguments { Some(value) => entries.push(("arguments", value)); None => () }
      let snapshot = mcp_make_object(entries)
      if !entry.config.echoes_secret(snapshot.stringify()) { result.push(snapshot) }
    }
  }
  result
}

async fn request_entry(
  entry : McpEntry,
  method_name : String,
  params : Json,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> McpRequestOutcome {
  let outcome = match entry.stdio {
    Some(conn) => mcp_stdio_request(conn, method_name, params, timeout_ms, is_cancelled)
    None => match entry.http {
      Some(conn) => mcp_http_request(conn, method_name, params, timeout_ms, is_cancelled)
      None => McpBroken("MCP transport missing")
    }
  }
  match outcome {
    McpResult(value) if entry.config.echoes_secret(value.stringify()) =>
      McpError("mcp_result_sensitive: credentials in MCP content")
    McpUpstreamError(message) if entry.config.echoes_secret(message) =>
      McpUpstreamError("MCP JSON-RPC error")
    _ => outcome
  }
}

pub async fn McpManager::read_resource(
  self : McpManager,
  uri : String,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> McpRequestOutcome {
  let matches : Array[(String, McpEntry, McpResource)] = []
  for server_name, entry in self.entries {
    for resource in entry.resources {
      if resource.uri == uri {
        matches.push((server_name, entry, resource))
      }
    }
  }
  if matches.is_empty() {
    return McpError("resource_not_found")
  }
  if matches.length() > 1 {
    return McpError("ambiguous_resource: multiple MCP servers expose this uri; specify server")
  }
  let found = matches[0]
  if !found.1.capabilities.contains("resources") {
    return McpError("unsupported_capability: resources")
  }
  request_entry(
    found.1,
    "resources/read",
    mcp_make_object([("uri", Json::string(found.2.uri))]),
    timeout_ms,
    is_cancelled,
  )
}

pub async fn McpManager::read_resource_from(
  self : McpManager,
  server_name : String,
  uri : String,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> McpRequestOutcome {
  let entry = match self.entries.get(server_name) {
    Some(value) => value
    None => return McpError("mcp_server_not_found: " + server_name)
  }
  if !entry.capabilities.contains("resources") {
    return McpError("unsupported_capability: resources")
  }
  let mut found : McpResource? = None
  for resource in entry.resources {
    if resource.uri == uri {
      found = Some(resource)
      break
    }
  }
  let resource = match found {
    Some(value) => value
    None => return McpError("resource_not_found")
  }
  request_entry(
    entry,
    "resources/read",
    mcp_make_object([("uri", Json::string(resource.uri))]),
    timeout_ms,
    is_cancelled,
  )
}

pub async fn McpManager::get_prompt(
  self : McpManager,
  name : String,
  arguments : Json,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> McpRequestOutcome {
  let matches : Array[(String, McpEntry, McpPrompt)] = []
  for server_name, entry in self.entries {
    for prompt in entry.prompts {
      if prompt.name == name {
        matches.push((server_name, entry, prompt))
      }
    }
  }
  if matches.is_empty() {
    return McpError("prompt_not_found")
  }
  if matches.length() > 1 {
    return McpError("ambiguous_prompt: multiple MCP servers expose this prompt; specify server")
  }
  let found = matches[0]
  if !found.1.capabilities.contains("prompts") {
    return McpError("unsupported_capability: prompts")
  }
  request_entry(
    found.1,
    "prompts/get",
    mcp_make_object([
      ("name", Json::string(found.2.name)),
      ("arguments", arguments),
    ]),
    timeout_ms,
    is_cancelled,
  )
}

pub async fn McpManager::get_prompt_from(
  self : McpManager,
  server_name : String,
  name : String,
  arguments : Json,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> McpRequestOutcome {
  let entry = match self.entries.get(server_name) {
    Some(value) => value
    None => return McpError("mcp_server_not_found: " + server_name)
  }
  if !entry.capabilities.contains("prompts") {
    return McpError("unsupported_capability: prompts")
  }
  let mut found : McpPrompt? = None
  for prompt in entry.prompts {
    if prompt.name == name {
      found = Some(prompt)
      break
    }
  }
  let prompt = match found {
    Some(value) => value
    None => return McpError("prompt_not_found")
  }
  request_entry(
    entry,
    "prompts/get",
    mcp_make_object([
      ("name", Json::string(prompt.name)),
      ("arguments", arguments),
    ]),
    timeout_ms,
    is_cancelled,
  )
}

pub fn McpManager::has_tool(self : McpManager, name : String) -> Bool {
  match find_tool_entry(self, name) {
    Some(_) => true
    None => false
  }
}

pub fn McpManager::has_capability(self : McpManager, capability : String) -> Bool {
  for _name, entry in self.entries {
    if entry.capabilities.contains(capability) {
      return true
    }
  }
  false
}

pub fn McpManager::tool_schema(self : McpManager, name : String) -> Json? {
  match find_tool_entry(self, name) {
    Some((_, tool)) => Some(tool.input_schema)
    None => None
  }
}

pub fn McpManager::tool_specs(self : McpManager) -> Array[Json] {
  let specs : Array[Json] = []
  for _server_name, entry in self.entries {
    for tool in entry.tools {
      specs.push(
        mcp_make_object([
          ("name", Json::string(tool.name)),
          ("description", Json::string(tool.description)),
          ("input_schema", tool.input_schema),
        ]),
      )
    }
  }
  specs
}

pub async fn McpManager::call_tool(
  self : McpManager,
  name : String,
  input : Json,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> McpToolCallResult {
  let found = match find_tool_entry(self, name) {
    Some(value) => value
    None => return McpToolCallResult::failure("tool_not_found", "unknown MCP tool " + name)
  }
  let server_name = found.0
  let tool = found.1
  let entry = match self.entries.get(server_name) {
    Some(value) => value
    None => return McpToolCallResult::failure("mcp_unavailable", "MCP server is not connected")
  }
  if entry.broken {
    return McpToolCallResult::failure("mcp_unavailable", "MCP server is unavailable")
  }
  let effective_timeout = if timeout_ms > 0 {
    timeout_ms
  } else {
    tool.timeout_ms
  }
  let params = mcp_make_object([
    ("name", Json::string(tool.original_name)),
    ("arguments", input),
  ])
  let outcome = match entry.stdio {
    Some(conn) =>
      stdio_rpc(
        conn,
        "tools/call",
        params,
        effective_timeout,
        is_cancelled,
      )
    None =>
      match entry.http {
        Some(conn) =>
          http_rpc(
            conn,
            "tools/call",
            params,
            effective_timeout,
            is_cancelled,
          )
        None => RpcBroken("MCP transport missing")
      }
  }
  match outcome {
    RpcResult(result) => parse_mcp_call_result(result)
    RpcError(message) => McpToolCallResult::failure("mcp_error", message)
    RpcTimeout => McpToolCallResult::failure("timeout", "MCP tool call timed out")
    RpcCancelled => McpToolCallResult::failure("cancelled", "MCP tool call cancelled")
    RpcBroken(message) => {
      entry.broken = true
      McpToolCallResult::failure("mcp_unavailable", message)
    }
  }
}

pub async fn McpManager::close_all(self : McpManager) -> Unit {
  for _name, entry in self.entries {
    close_entry(entry)
  }
  self.entries = Map([])
  self.statuses = Map([])
}
