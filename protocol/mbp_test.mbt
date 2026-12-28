fn parse_json(text : String) -> Json {
  try @json.parse(text) catch {
    _ => abort("test helper could not parse JSON: " + text)
  }
}

fn new_test_server(session_tool_policy : Bool) -> @protocol.Server {
  @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    session_tool_policy,
  )
}

async fn run_line(server : @protocol.Server, line : String) -> Json {
  match server.handle_line(line) {
    Some(text) => parse_json(text)
    None =>
      match server.take_pending_compact() {
        Some(job) => server.complete_compact_job(job)
        None =>
          match server.take_pending_mcp() {
            Some(job) => server.complete_mcp_job(job)
            None => abort("expected a protocol response line")
          }
      }
  }
}

fn json_field(value : Json, key : String) -> Json {
  match value {
    Object(obj) =>
      match obj.get(key) {
        Some(field) => field
        None => abort("missing JSON field: " + key)
      }
    _ => abort("expected JSON object while reading field: " + key)
  }
}

fn json_string_field(value : Json, key : String) -> String {
  match json_field(value, key) {
    String(text) => text
    _ => abort("expected string JSON field: " + key)
  }
}

fn json_number_field(value : Json, key : String) -> Double {
  match json_field(value, key) {
    Number(number, ..) => number
    _ => abort("expected number JSON field: " + key)
  }
}

fn json_error(response : Json) -> Json {
  json_field(response, "error")
}

fn json_error_code(response : Json) -> Int32 {
  match json_field(json_error(response), "code") {
    Number(code, ..) => code.to_int()
    _ => abort("error.code is not a number")
  }
}

fn init_request(id : Int) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":" +
  id.to_string() +
  ",\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"clientInfo\":{\"name\":\"moder-bridge\",\"version\":\"0.1.0\"},\"workspace\":{\"id\":\"ws_01\",\"root\":\"E:/work/project\"},\"capabilities\":{\"pluginTools\":true,\"hostInteractions\":true,\"product\":\"moder\"},\"config\":{\"language\":\"zh-CN\"}}}"
}

async test "initialize is gated and idempotent" {
  let server = new_test_server(true)
  @test.assert_eq(server.is_initialized(), false)
  let before = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"session/list\",\"params\":{\"workspaceId\":\"ws_01\"}}",
  )
  @test.assert_eq(json_error_code(before), -32000)
  @test.assert_eq(
    json_string_field(json_error(before), "message"),
    "not_initialized: initialize must be the first frame",
  )
  @test.assert_eq(
    json_string_field(json_field(json_error(before), "data"), "method"),
    "session/list",
  )
  let ping_before = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"server/ping\",\"params\":{}}",
  )
  @test.assert_eq(ping_before is Object(_), true)
  let first = run_line(server, init_request(3))
  @test.assert_eq(server.is_initialized(), true)
  @test.assert_eq(
    json_string_field(json_field(first, "result"), "protocolVersion"),
    "mbp/1",
  )
  let server_info = json_field(json_field(first, "result"), "serverInfo")
  @test.assert_eq(json_string_field(server_info, "name"), "moder-core")
  let capabilities = json_field(json_field(first, "result"), "capabilities")
  @test.assert_eq(
    json_field(capabilities, "sessionToolPolicy"),
    Json::boolean(true),
  )
  let second = run_line(server, init_request(4))
  @test.assert_eq(
    json_field(second, "result"),
    json_field(first, "result"),
  )
}

async test "protocol version and parameter validation" {
  let server = new_test_server(true)
  let bad_version = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/2\"}}",
  )
  @test.assert_eq(json_error_code(bad_version), -32012)
  @test.assert_eq(
    json_string_field(
      json_field(json_error(bad_version), "data"),
      "requested",
    ),
    "mbp/2",
  )
  @test.assert_eq(server.is_initialized(), false)
  let bad_params = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"initialize\",\"params\":{}}",
  )
  @test.assert_eq(json_error_code(bad_params), -32602)
  @test.assert_eq(
    json_string_field(json_field(json_error(bad_params), "data"), "field"),
    "protocolVersion",
  )
  @test.assert_eq(server.is_initialized(), false)
}

async test "agent profile negotiation is atomic and immutable" {
  let invalid_server = new_test_server(true)
  let invalid = run_line(
    invalid_server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"agentProfile\":{\"systemPrompt\":\"Business assistant\",\"toolSources\":\"host\"}}}",
  )
  @test.assert_eq(json_error_code(invalid), -32602)
  @test.assert_eq(invalid_server.is_initialized(), false)
  let still_gated = run_line(
    invalid_server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/list\",\"params\":{}}",
  )
  @test.assert_eq(json_error_code(still_gated), -32000)

  let server = new_test_server(true)
  let first = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"agentProfile\":{\"systemPrompt\":\"You are a report assistant.\",\"toolSources\":[\"host\"]}}}",
  )
  let result = json_field(first, "result")
  @test.assert_eq(json_field(result, "agentProfileApplied"), Json::boolean(true))
  @test.assert_eq(
    json_field(json_field(result, "capabilities"), "agentProfile"),
    Json::boolean(true),
  )
  let same = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"agentProfile\":{\"systemPrompt\":\"You are a report assistant.\",\"toolSources\":[\"host\"]}}}",
  )
  @test.assert_eq(json_field(same, "result"), result)
  let conflicting = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"agentProfile\":{\"systemPrompt\":\"A different identity.\",\"toolSources\":[]}}}",
  )
  @test.assert_eq(json_error_code(conflicting), -32602)
  @test.assert_eq(server.is_initialized(), true)
}

async test "envelope errors, notifications and id type echo" {
  let server = new_test_server(true)
  let parsed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"server/ping\"",
  )
  @test.assert_eq(json_error_code(parsed), -32700)
  @test.assert_eq(json_field(parsed, "id"), Json::null())
  @test.assert_eq(
    json_string_field(json_error(parsed), "message"),
    "parse_error: frame is not valid JSON",
  )
  let invalid = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":2}")
  @test.assert_eq(json_error_code(invalid), -32600)
  @test.assert_eq(json_field(invalid, "id"), Json::number(2))
  @test.assert_eq(
    json_string_field(json_error(invalid), "message"),
    "invalid_request: missing method",
  )
  let notification = "{\"jsonrpc\":\"2.0\",\"method\":\"session/updated\",\"params\":{\"sessionId\":\"s1\",\"seq\":1,\"ts\":1}}"
  match server.handle_line(notification) {
    None => ()
    Some(_) => @test.fail("notifications must not produce a response")
  }
  let string_id = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":\"m-9\",\"method\":\"server/ping\",\"params\":{}}",
  )
  @test.assert_eq(json_field(string_id, "id"), Json::string("m-9"))
  let init = run_line(server, init_request(10))
  @test.assert_eq(init is Object(_), true)
  let unknown = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"workflow/unknown\",\"params\":{}}",
  )
  @test.assert_eq(json_error_code(unknown), -32601)
  @test.assert_eq(
    json_string_field(json_error(unknown), "message"),
    "method_not_found: workflow/unknown",
  )
}

async test "server info, shutdown and session tool policy capability" {
  let server = new_test_server(false)
  let before_info = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"server/info\",\"params\":{}}",
  )
  @test.assert_eq(json_error_code(before_info), -32000)
  let init = run_line(server, init_request(2))
  @test.assert_eq(init is Object(_), true)
  let info = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"server/info\",\"params\":{}}",
  )
  let result = json_field(info, "result")
  @test.assert_eq(
    json_string_field(json_field(result, "serverInfo"), "name"),
    "moder-core",
  )
  let uptime = json_number_field(result, "uptimeMs")
  @test.assert_eq(uptime >= 0.0, true)
  let capability_rejected = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_01\",\"kind\":\"background\",\"parentSessionId\":\"sess_01\",\"toolPolicy\":{\"allowlist\":[\"read_file\"]}}}",
  )
  @test.assert_eq(json_error_code(capability_rejected), -32008)
  @test.assert_eq(
    json_string_field(
      json_field(json_error(capability_rejected), "data"),
      "capability",
    ),
    "sessionToolPolicy",
  )
  let shutdown = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"server/shutdown\",\"params\":{\"reason\":\"bridge_exit\"}}",
  )
  @test.assert_eq(json_field(shutdown, "result"), Json::empty_object())
  @test.assert_eq(server.is_shutdown_requested(), true)
}

async test "initialize ignores future capabilities and accepts JSON-RPC string ids" {
  let server = new_test_server(true)
  let init = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":\"init-1\",\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"capabilities\":{\"pluginTools\":false,\"futureCapability\":true}}}",
  )
  assert_eq(init is Object(_), true)
  let ping = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":\"req-2\",\"method\":\"server/ping\",\"params\":{}}",
  )
  assert_eq(json_field(ping, "id"), Json::string("req-2"))
  let invalid = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":\"\",\"method\":\"server/ping\",\"params\":{}}",
  )
  assert_eq(json_error_code(invalid), -32600)
  assert_eq(json_field(invalid, "id"), Json::null())
}

async test "frame limit uses UTF-8 byte length" {
  let server = new_test_server(true)
  let ascii_over = "a".repeat(8388609)
  let ascii_response = run_line(server, ascii_over)
  @test.assert_eq(json_error_code(ascii_response), -32009)
  @test.assert_eq(json_field(ascii_response, "id"), Json::null())
  @test.assert_eq(
    json_string_field(json_error(ascii_response), "message"),
    "payload_too_large: frame exceeds 8 MiB limit",
  )
  @test.assert_eq(
    json_number_field(json_field(json_error(ascii_response), "data"), "limit"),
    8388608.0,
  )
  let cjk_over = "中".repeat(2796203)
  @test.assert_eq(cjk_over.length() < 8388608, true)
  @test.assert_eq(
    @utf8.encode(cjk_over.to_string_view()).length() > 8388608,
    true,
  )
  let cjk_response = run_line(server, cjk_over)
  @test.assert_eq(json_error_code(cjk_response), -32009)
  @test.assert_eq(json_field(cjk_response, "id"), Json::null())
  @test.assert_eq(
    json_number_field(json_field(json_error(cjk_response), "data"), "limit"),
    8388608.0,
  )
}

async test "shutdown is accepted before initialize" {
  let server = new_test_server(true)
  let shutdown = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"server/shutdown\",\"params\":{}}",
  )
  @test.assert_eq(json_field(shutdown, "result"), Json::empty_object())
  @test.assert_eq(server.is_shutdown_requested(), true)
}
