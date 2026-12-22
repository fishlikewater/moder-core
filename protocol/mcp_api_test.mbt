fn mcp_api_fake_script() -> String {
  let lines : Array[String] = [
    "const readline = require('node:readline');",
    "const rl = readline.createInterface({ input: process.stdin });",
    "function send(obj) { process.stdout.write(JSON.stringify(obj) + '\\n'); }",
    "rl.on('line', (line) => {",
    "  if (!line.trim()) return;",
    "  let msg;",
    "  try { msg = JSON.parse(line); } catch (e) { return; }",
    "  const id = msg.id;",
    "  if (msg.method === 'initialize') {",
    "    send({ jsonrpc: '2.0', id: id, result: { protocolVersion: '2024-11-05', capabilities: { tools: {} }, serverInfo: { name: 'fake', version: '1.0' } } });",
    "  } else if (msg.method === 'notifications/initialized') {",
    "  } else if (msg.method === 'tools/list') {",
    "    send({ jsonrpc: '2.0', id: id, result: { tools: [ { name: 'echo', description: 'Echo', inputSchema: { type: 'object' } } ] } });",
    "  }",
    "});",
  ]
  let builder = StringBuilder()
  for line in lines {
    builder.write_string(line)
    builder.write_string("\n")
  }
  builder.to_string()
}

fn mcp_api_init_line(id : Int, root : String) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":" +
  id.to_string() +
  ",\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_mcp\",\"root\":\"" +
  root +
  "\"}}}"
}

fn mcp_api_apply_line(
  id : Int,
  bad_script : String,
  script : String,
  enabled : Bool,
) -> String {
  let enabled_text = if enabled { "true" } else { "false" }
  "{\"jsonrpc\":\"2.0\",\"id\":" +
  id.to_string() +
  ",\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"bad\",\"transport\":\"stdio\",\"command\":\"" +
  bad_script +
  "\",\"args\":[],\"enabled\":true},{\"name\":\"fs\",\"transport\":\"stdio\",\"command\":\"node\",\"args\":[\"" +
  script +
  "\"],\"env\":{},\"enabled\":" +
  enabled_text +
  "}]}}"
}

async test "config mcp set validates applies diff and cleans connections" {
  let root = @fs.tmpdir(prefix="moder-protocol-mcp-")
  let workspace = @fs.tmpdir(prefix="moder-protocol-mcp-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let script = @platform.path_join(workspace_norm, "fake_mcp.cjs")
  let bad_script = @platform.path_join(workspace_norm, "missing_mcp_command")
  @fs.write_text(script, mcp_api_fake_script())
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, mcp_api_init_line(1, workspace_norm))

  let bad_shape = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/mcp/set\",\"params\":{\"servers\":\"x\"}}",
  )
  @test.assert_eq(json_error_code(bad_shape), -32602)
  let bad_transport = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"x\",\"transport\":\"pipe\"}]}}",
  )
  @test.assert_eq(json_error_code(bad_transport), -32602)
  let missing_command = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"x\",\"transport\":\"stdio\"}]}}",
  )
  @test.assert_eq(json_error_code(missing_command), -32602)
  let bad_url = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"x\",\"transport\":\"http\",\"url\":\"ftp://example\"}]}}",
  )
  @test.assert_eq(json_error_code(bad_url), -32602)
  let bad_args = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"x\",\"transport\":\"stdio\",\"command\":\"node\",\"args\":\"x\"}]}}",
  )
  @test.assert_eq(json_error_code(bad_args), -32602)
  let bad_headers = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"x\",\"transport\":\"http\",\"url\":\"http://127.0.0.1:1/mcp\",\"headers\":{\"a\":1}}]}}",
  )
  @test.assert_eq(json_error_code(bad_headers), -32602)
  let duplicate = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"x\",\"transport\":\"stdio\",\"command\":\"node\"},{\"name\":\"x\",\"transport\":\"stdio\",\"command\":\"node\"}]}}",
  )
  @test.assert_eq(json_error_code(duplicate), -32602)

  let applied = run_line(
    server,
    mcp_api_apply_line(9, bad_script, script, true),
  )
  let apply_result = json_field(applied, "result")
  @test.assert_eq(json_field(apply_result, "applied"), Json::boolean(true))
  let connected = json_field(apply_result, "connected")
  @test.assert_eq(connected.stringify(), "[\"fs\"]")
  let errors = json_field(apply_result, "errors")
  match errors {
    Array(items) => {
      @test.assert_eq(items.length(), 1)
      @test.assert_eq(json_string_field(items[0], "name"), "bad")
      @test.assert_eq(json_string_field(items[0], "message").is_empty(), false)
    }
    _ => fail("expected errors array")
  }
  @test.assert_eq(server.mcp_has_tool("mcp__fs__echo"), true)

  let status_before = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"mcp/status\",\"params\":{}}",
  )
  let status_items = json_field(json_field(status_before, "result"), "statuses")
  match status_items {
    Array(items) => {
      @test.assert_eq(items.length(), 2)
      let mut saw_connected = false
      let mut saw_failed = false
      for item in items {
        if json_string_field(item, "name") == "fs" {
          @test.assert_eq(json_string_field(item, "status"), "connected")
          @test.assert_eq(json_field(item, "toolCount"), Json::number(1.0))
          saw_connected = true
        } else if json_string_field(item, "name") == "bad" {
          @test.assert_eq(json_string_field(item, "status"), "failed")
          @test.assert_eq(json_string_field(item, "failureKind"), "process_start_failed")
          saw_failed = true
        }
      }
      @test.assert_eq(saw_connected, true)
      @test.assert_eq(saw_failed, true)
    }
    _ => fail("expected MCP status array")
  }

  let invalid_after_apply = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"x\",\"transport\":\"stdio\"}]}}",
  )
  @test.assert_eq(json_error_code(invalid_after_apply), -32602)
  @test.assert_eq(server.mcp_has_tool("mcp__fs__echo"), true)

  let disabled = run_line(
    server,
    mcp_api_apply_line(11, bad_script, script, false),
  )
  let disabled_result = json_field(disabled, "result")
  @test.assert_eq(json_field(disabled_result, "connected").stringify(), "[]")
  @test.assert_eq(server.mcp_has_tool("mcp__fs__echo"), false)
  let disabled_status = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"mcp/status\",\"params\":{}}",
  )
  let disabled_items = json_field(json_field(disabled_status, "result"), "statuses")
  match disabled_items {
    Array(items) => {
      let mut saw_disabled = false
      for item in items {
        if json_string_field(item, "name") == "fs" {
          @test.assert_eq(json_string_field(item, "status"), "disabled")
          saw_disabled = true
        }
      }
      @test.assert_eq(saw_disabled, true)
    }
    _ => fail("expected MCP status array")
  }

  let reenabled = run_line(
    server,
    mcp_api_apply_line(12, bad_script, script, true),
  )
  @test.assert_eq(
    json_field(json_field(reenabled, "result"), "connected").stringify(),
    "[\"fs\"]",
  )
  @test.assert_eq(server.mcp_has_tool("mcp__fs__echo"), true)

  let removed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[]}}",
  )
  @test.assert_eq(
    json_field(json_field(removed, "result"), "connected").stringify(),
    "[]",
  )
  @test.assert_eq(server.mcp_has_tool("mcp__fs__echo"), false)
  let removed_status = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":16,\"method\":\"mcp/status\",\"params\":{}}",
  )
  @test.assert_eq(
    json_field(json_field(removed_status, "result"), "statuses").stringify(),
    "[]",
  )
  server.close_mcp()
}

async test "custom profile rejects MCP configuration when MCP source is disabled" {
  let root = @fs.tmpdir(prefix="moder-protocol-mcp-disabled-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"agentProfile\":{\"systemPrompt\":\"Business assistant\",\"toolSources\":[\"host\"]}}}",
  )
  let response = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[]}}",
  )
  @test.assert_eq(json_error_code(response), -32008)
  @test.assert_eq(server.mcp_has_tool("mcp__fs__echo"), false)
}
