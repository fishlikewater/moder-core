fn mcp_invalid_params(id : Json, field : String, message : String) -> Json {
  invalid_params_response(
    id,
    field,
    "invalid mcp server configuration",
    "invalid_params: " + message,
  )
}

fn mcp_read_string_map(
  id : Json,
  index : Int,
  obj : Map[String, Json],
  field : String,
) -> (Map[String, String], Json?) {
  let values : Map[String, String] = Map([])
  match obj.get(field) {
    Some(Object(map)) => {
      for key, value in map {
        match value {
          String(text) => values.set(key, text)
          _ =>
            return (
              values,
              Some(
                mcp_invalid_params(
                  id,
                  "servers[" + index.to_string() + "]." + field,
                  "servers[" + index.to_string() + "]." + field + " must contain strings",
                ),
              ),
            )
        }
      }
      (values, None)
    }
    Some(_) =>
      (
        values,
        Some(
          mcp_invalid_params(
            id,
            "servers[" + index.to_string() + "]." + field,
            "servers[" + index.to_string() + "]." + field + " must be an object",
          ),
        ),
      )
    None => (values, None)
  }
}

fn mcp_read_args(
  id : Json,
  index : Int,
  obj : Map[String, Json],
) -> (Array[String], Json?) {
  let values : Array[String] = []
  match obj.get("args") {
    Some(Array(items)) => {
      for item in items {
        match item {
          String(text) => values.push(text)
          _ =>
            return (
              values,
              Some(
                mcp_invalid_params(
                  id,
                  "servers[" + index.to_string() + "].args",
                  "servers[" + index.to_string() + "].args must contain strings",
                ),
              ),
            )
        }
      }
      (values, None)
    }
    Some(_) =>
      (
        values,
        Some(
          mcp_invalid_params(
            id,
            "servers[" + index.to_string() + "].args",
            "servers[" + index.to_string() + "].args must be an array",
          ),
        ),
      )
    None => (values, None)
  }
}

fn mcp_read_timeout(
  id : Json,
  index : Int,
  obj : Map[String, Json],
) -> (Int, Json?) {
  match obj.get("timeoutMs") {
    None => (30000, None)
    Some(Number(value, ..)) => {
      let whole = value.to_int64().to_double()
      if value <= 0.0 || value != whole || value > 1800000.0 {
        (
          30000,
          Some(
            mcp_invalid_params(
              id,
              "servers[" + index.to_string() + "].timeoutMs",
              "servers[" + index.to_string() + "].timeoutMs must be a positive integer no greater than 1800000",
            ),
          ),
        )
      } else {
        (whole.to_int(), None)
      }
    }
    Some(_) =>
      (
        30000,
        Some(
          mcp_invalid_params(
            id,
            "servers[" + index.to_string() + "].timeoutMs",
            "servers[" + index.to_string() + "].timeoutMs must be a number",
          ),
        ),
      )
  }
}

pub async fn Server::handle_mcp_set(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  if !self.tool_source_enabled("mcp") {
    return error_response(
      id,
      err_unsupported_capability,
      "unsupported_capability: MCP tools are disabled by agentProfile",
      make_object([("capability", Json::string("mcp"))]),
    )
  }
  let items = match params.get("servers") {
    Some(Array(values)) => values
    _ =>
      return invalid_params_response(
        id,
        "servers",
        "expected array",
        "invalid_params: servers must be an array",
      )
  }
  let configs : Array[@mcp.McpServerConfig] = []
  let seen : Map[String, Bool] = Map([])
  let mut index = 0
  while index < items.length() {
    let prefix = "servers[" + index.to_string() + "]."
    let obj = match items[index] {
      Object(map) => map
      _ =>
        return invalid_params_response(
          id,
          "servers",
          "expected server objects",
          "invalid_params: " + prefix + " must be an object",
        )
    }
    let name = match obj.get("name") {
      Some(String(value)) =>
        if value.trim().is_empty() {
          return mcp_invalid_params(id, prefix + "name", prefix + "name must be non-empty")
        } else {
          value.trim().to_owned()
        }
      _ => return mcp_invalid_params(id, prefix + "name", prefix + "name must be a string")
    }
    if seen.contains(name) {
      return mcp_invalid_params(
        id,
        prefix + "name",
        "duplicate MCP server name " + name,
      )
    }
    seen.set(name, true)
    let transport = match obj.get("transport") {
      Some(String(value)) =>
        if value == "stdio" || value == "http" {
          value
        } else {
          return mcp_invalid_params(
            id,
            prefix + "transport",
            prefix + "transport must be stdio or http",
          )
        }
      _ =>
        return mcp_invalid_params(
          id,
          prefix + "transport",
          prefix + "transport must be a string",
        )
    }
    let enabled = match obj.get("enabled") {
      Some(True) => true
      Some(False) => false
      None => true
      _ =>
        return mcp_invalid_params(
          id,
          prefix + "enabled",
          prefix + "enabled must be a boolean",
        )
    }
    let mut command = ""
    let mut url = ""
    let mut args : Array[String] = []
    let mut env : Map[String, String] = Map([])
    let mut headers : Map[String, String] = Map([])
    let mut cwd = ""
    let timeout_ms = match mcp_read_timeout(id, index, obj) {
      (value, None) => value
      (_, Some(response)) => return response
    }
    if transport == "stdio" {
      command = match obj.get("command") {
        Some(String(value)) =>
          if value.trim().is_empty() {
            return mcp_invalid_params(
              id,
              prefix + "command",
              prefix + "command must be non-empty for stdio",
            )
          } else {
            value.trim().to_owned()
          }
        _ =>
          return mcp_invalid_params(
            id,
            prefix + "command",
            prefix + "command must be a string for stdio",
          )
      }
      match mcp_read_args(id, index, obj) {
        (values, None) => args = values
        (_, Some(response)) => return response
      }
      match mcp_read_string_map(id, index, obj, "env") {
        (values, None) => env = values
        (_, Some(response)) => return response
      }
      cwd = match obj.get("cwd") {
        Some(String(value)) =>
          if value.trim().is_empty() {
            return mcp_invalid_params(
              id,
              prefix + "cwd",
              prefix + "cwd must be non-empty when provided",
            )
          } else {
            value.trim().to_owned()
          }
        Some(_) =>
          return mcp_invalid_params(
            id,
            prefix + "cwd",
            prefix + "cwd must be a string",
          )
        None => ""
      }
    } else {
      url = match obj.get("url") {
        Some(String(value)) =>
          if !value.has_prefix("http://") && !value.has_prefix("https://") {
            return mcp_invalid_params(
              id,
              prefix + "url",
              prefix + "url must use http or https",
            )
          } else {
            value.trim().to_owned()
          }
        _ =>
          return mcp_invalid_params(
            id,
            prefix + "url",
            prefix + "url must be a string for http",
          )
      }
      match mcp_read_string_map(id, index, obj, "headers") {
        (values, None) => headers = values
        (_, Some(response)) => return response
      }
    }
    configs.push({
      name: name,
      transport: transport,
      command: command,
      args: args,
      env: env,
      cwd: cwd,
      timeout_ms: timeout_ms,
      url: url,
      headers: headers,
      enabled: enabled,
    })
    index = index + 1
  }
  let result = self.mcp_manager.apply(configs, self.workspace_root())
  let connected : Array[Json] = []
  for name in result.connected {
    connected.push(Json::string(name))
  }
  let errors : Array[Json] = []
  for error in result.errors {
    errors.push(
      make_object([
        ("name", Json::string(error.name)),
        ("message", Json::string(error.message)),
      ]),
    )
  }
  success_response(
    id,
    make_object([
      ("applied", Json::boolean(true)),
      ("connected", Json::array(connected)),
      ("errors", Json::array(errors)),
    ]),
  )
}

pub fn Server::handle_mcp_status(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  if params.length() > 0 {
    return invalid_params_response(
      id,
      "params",
      "expected empty object",
      "invalid_params: mcp/status does not accept parameters",
    )
  }
  let statuses : Array[Json] = []
  for status in self.mcp_manager.status_snapshots() {
    let entries : Array[(String, Json)] = [
      ("name", Json::string(status.name)),
      ("status", Json::string(status.status)),
      ("transport", Json::string(status.transport)),
      ("toolCount", Json::number(status.tool_count.to_double())),
      ("capabilities", Json::array(status.capabilities.map(fn(value) { Json::string(value) }))),
    ]
    match status.error_message {
      Some(message) => entries.push(("error", Json::string(message)))
      None => ()
    }
    match status.failure_kind {
      Some(kind) => entries.push(("failureKind", Json::string(kind)))
      None => ()
    }
    statuses.push(make_object(entries))
  }
  success_response(id, make_object([("statuses", Json::array(statuses))]))
}

pub fn Server::mcp_tool_specs(self : Server) -> Array[Json] {
  self.mcp_manager.tool_specs()
}

pub fn Server::mcp_has_tool(self : Server, name : String) -> Bool {
  self.mcp_manager.has_tool(name)
}

pub fn Server::mcp_tool_schema(self : Server, name : String) -> Json? {
  self.mcp_manager.tool_schema(name)
}

pub async fn Server::call_mcp_tool(
  self : Server,
  name : String,
  input : Json,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> @mcp.McpToolCallResult {
  self.mcp_manager.call_tool(name, input, timeout_ms, is_cancelled)
}

pub async fn Server::close_mcp(self : Server) -> Unit {
  self.mcp_manager.close_all()
}
