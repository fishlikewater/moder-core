fn mcp_api_fake_script() -> String {
  let lines : Array[String] = [
    "const readline = require('node:readline');",
    "process.stdout.on('error', () => {});",
    "const rl = readline.createInterface({ input: process.stdin });",
    "function send(obj) { process.stdout.write(JSON.stringify(obj) + '\\n'); }",
    "rl.on('line', (line) => {",
    "  if (!line.trim()) return;",
    "  let msg;",
    "  try { msg = JSON.parse(line); } catch (e) { return; }",
    "  const id = msg.id;",
    "  if (msg.method === 'initialize') {",
    "    send({ jsonrpc: '2.0', id: id, result: { protocolVersion: '2024-11-05', capabilities: { tools: {}, resources: {}, prompts: {} }, serverInfo: { name: 'fake', version: '1.0' } } });",
    "  } else if (msg.method === 'notifications/initialized') {",
    "  } else if (msg.method === 'tools/list') {",
    "    send({ jsonrpc: '2.0', id: id, result: { tools: [ { name: 'echo', description: 'Echo', inputSchema: { type: 'object' } } ] } });",
    "  } else if (msg.method === 'resources/list') {",
    "    send({ jsonrpc: '2.0', id: id, result: { resources: [ { uri: 'file:///hello.txt', name: 'hello', description: 'Greeting', mimeType: 'text/plain' }, { uri: 'file:///slow.txt', name: 'slow', description: 'Slow', mimeType: 'text/plain' } ] } });",
    "  } else if (msg.method === 'prompts/list') {",
    "    send({ jsonrpc: '2.0', id: id, result: { prompts: [ { name: 'greet', description: 'Greeting prompt', arguments: [ { name: 'name', required: true } ] } ] } });",
    "  } else if (msg.method === 'resources/read') {",
    "    if (msg.params.uri === 'file:///slow.txt') { setTimeout(() => send({ jsonrpc: '2.0', id: id, result: { contents: [ { uri: msg.params.uri, mimeType: 'text/plain', text: 'slow resource' } ] } }), 800); } else { send({ jsonrpc: '2.0', id: id, result: { contents: [ { uri: msg.params.uri, mimeType: 'text/plain', text: 'hello from resource' } ] } }); }",
    "  } else if (msg.method === 'prompts/get') {",
    "    send({ jsonrpc: '2.0', id: id, result: { description: 'Greeting prompt', messages: [ { role: 'user', content: { type: 'text', text: 'hello ' + (msg.params.arguments && msg.params.arguments.name || 'world') } } ] } });",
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

  let resources = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":17,\"method\":\"mcp/resources/list\",\"params\":{}}",
  )
  let resources_result = json_field(resources, "result")
  @test.assert_eq(
    json_field(resources_result, "resources").stringify().contains("file:///hello.txt"),
    true,
  )
  let resource = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":18,\"method\":\"mcp/resources/read\",\"params\":{\"uri\":\"file:///hello.txt\"}}",
  )
  let resource_result = json_field(resource, "result")
  @test.assert_eq(
    json_field(resource_result, "contents").stringify().contains("hello from resource"),
    true,
  )
  let prompts = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":19,\"method\":\"mcp/prompts/list\",\"params\":{}}",
  )
  let prompts_result = json_field(prompts, "result")
  @test.assert_eq(
    json_field(prompts_result, "prompts").stringify().contains("greet"),
    true,
  )
  let prompt = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":20,\"method\":\"mcp/prompts/get\",\"params\":{\"name\":\"greet\",\"arguments\":{\"name\":\"Ada\"}}}",
  )
  let prompt_result = json_field(prompt, "result")
  @test.assert_eq(
    json_field(prompt_result, "messages").stringify().contains("hello Ada"),
    true,
  )
  let pending = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":22,\"method\":\"mcp/resources/read\",\"params\":{\"uri\":\"file:///slow.txt\"}}",
  )
  @test.assert_eq(pending is None, true)
  let slow_job = match server.take_pending_mcp() {
    Some(job) => job
    None => fail("expected pending MCP request job")
  }
  let mut slow_response : String? = None
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, async fn() {
      slow_response = Some(server.complete_mcp_job(slow_job).stringify())
    })
    @async.sleep(60)
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"method\":\"request/cancel\",\"params\":{\"id\":22}}",
    )
    let mut waited = 0
    while slow_response is None && waited < 1200 {
      @async.sleep(20)
      waited = waited + 20
    }
  })
  match slow_response {
    Some(text) => {
      let cancelled = parse_json(text)
      @test.assert_eq(json_error_code(cancelled), -32007)
      @test.assert_eq(json_string_field(json_error(cancelled), "message"), "MCP request cancelled")
    }
    None => fail("expected cancellable MCP response")
  }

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
  let unsupported_resources = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":21,\"method\":\"mcp/resources/list\",\"params\":{}}",
  )
  @test.assert_eq(json_error_code(unsupported_resources), -32008)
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

async test "resources-only and prompts-only MCP servers work through MBP" {
  let root = @fs.tmpdir(prefix="moder-protocol-mcp-limited-")
  let workspace = @fs.tmpdir(prefix="moder-protocol-mcp-limited-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let script = @platform.path_join(workspace_norm, "limited_mcp.cjs")
  let lines : Array[String] = [
    "const readline = require('node:readline');",
    "const rl = readline.createInterface({ input: process.stdin });",
    "const send = (obj) => process.stdout.write(JSON.stringify(obj) + '\\n');",
    "process.stdout.on('error', () => process.exit(0));",
    "const mode = process.env.LIMITED_MODE || 'resources';",
    "rl.on('line', (line) => {",
    "  if (!line.trim()) return;",
    "  const msg = JSON.parse(line);",
    "  if (msg.method === 'initialize') {",
    "    const capabilities = mode === 'resources' ? { resources: {} } : { prompts: {} };",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: '2024-11-05', capabilities, serverInfo: { name: 'limited', version: '1.0' } } });",
    "  } else if (msg.method === 'resources/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { resources: [{ uri: 'file:///limited.txt', name: 'limited', description: 'Limited', mimeType: 'text/plain' }] } });",
    "  } else if (msg.method === 'resources/read') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { contents: [{ uri: msg.params.uri, mimeType: 'text/plain', text: 'limited resource' }] } });",
    "  } else if (msg.method === 'prompts/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { prompts: [{ name: 'only-prompt', description: 'Only prompt', arguments: [{ name: 'who', required: true }] }] } });",
    "  } else if (msg.method === 'prompts/get') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { description: 'Only prompt', messages: [{ role: 'user', content: { type: 'text', text: 'prompt ' + (msg.params.arguments && msg.params.arguments.who || '') } }] } });",
    "  }",
    "});",
  ]
  let builder = StringBuilder()
  for line in lines {
    builder.write_string(line)
    builder.write_string("\n")
  }
  @fs.write_text(script, builder.to_string())
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, mcp_api_init_line(1, workspace_norm))
  let applied = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"limited\",\"transport\":\"stdio\",\"command\":\"node\",\"args\":[\"" +
    script +
    "\"],\"env\":{\"LIMITED_MODE\":\"resources\"},\"enabled\":true}]}}",
  )
  let result = json_field(applied, "result")
  @test.assert_eq(result.stringify().contains("[\"limited\"]"), true)
  let listed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"mcp/resources/list\",\"params\":{}}",
  )
  @test.assert_eq(
    json_field(json_field(listed, "result"), "resources").stringify().contains("file:///limited.txt"),
    true,
  )
  let read = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"mcp/resources/read\",\"params\":{\"uri\":\"file:///limited.txt\"}}",
  )
  @test.assert_eq(
    json_field(read, "result").stringify().contains("limited resource"),
    true,
  )
  let unsupported = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"mcp/prompts/list\",\"params\":{}}",
  )
  @test.assert_eq(json_error_code(unsupported), -32008)
  let status = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"mcp/status\",\"params\":{}}",
  )
  @test.assert_eq(
    json_field(json_field(status, "result"), "statuses").stringify().contains("\"capabilities\":[\"resources\"]"),
    true,
  )

  let switched = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"limited\",\"transport\":\"stdio\",\"command\":\"node\",\"args\":[\"" +
    script +
    "\"],\"env\":{\"LIMITED_MODE\":\"prompts\"},\"enabled\":true}]}}",
  )
  let switched_result = json_field(switched, "result")
  @test.assert_eq(switched_result.stringify().contains("[\"limited\"]"), true)
  let prompts = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"mcp/prompts/list\",\"params\":{}}",
  )
  @test.assert_eq(
    json_field(json_field(prompts, "result"), "prompts").stringify().contains("only-prompt"),
    true,
  )
  let prompt = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"mcp/prompts/get\",\"params\":{\"name\":\"only-prompt\",\"arguments\":{\"who\":\"Ada\"}}}",
  )
  @test.assert_eq(
    json_field(prompt, "result").stringify().contains("prompt Ada"),
    true,
  )
  let no_resources = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"mcp/resources/list\",\"params\":{}}",
  )
  @test.assert_eq(json_error_code(no_resources), -32008)
  let prompt_status = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"mcp/status\",\"params\":{}}",
  )
  @test.assert_eq(
    json_field(json_field(prompt_status, "result"), "statuses").stringify().contains("\"capabilities\":[\"prompts\"]"),
    true,
  )
  server.close_mcp()
}

async test "MCP resource and prompt routing rejects ambiguity and honors server" {
  let root = @fs.tmpdir(prefix="moder-protocol-mcp-ambiguous-")
  let workspace = @fs.tmpdir(prefix="moder-protocol-mcp-ambiguous-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let script = @platform.path_join(workspace_norm, "ambiguous_mcp.cjs")
  let lines : Array[String] = [
    "const readline = require('node:readline');",
    "const rl = readline.createInterface({ input: process.stdin });",
    "const label = process.env.MCP_LABEL || 'unknown';",
    "const send = (obj) => process.stdout.write(JSON.stringify(obj) + '\\n');",
    "process.stdout.on('error', () => process.exit(0));",
    "rl.on('line', (line) => {",
    "  if (!line.trim()) return;",
    "  const msg = JSON.parse(line);",
    "  if (msg.method === 'initialize') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: '2024-11-05', capabilities: { resources: {}, prompts: {} }, serverInfo: { name: label, version: '1.0' } } });",
    "  } else if (msg.method === 'resources/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { resources: [{ uri: 'file:///duplicate.txt', name: 'duplicate', description: label, mimeType: 'text/plain' }] } });",
    "  } else if (msg.method === 'resources/read') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { contents: [{ uri: msg.params.uri, mimeType: 'text/plain', text: label + ' resource ' + msg.params.uri }] } });",
    "  } else if (msg.method === 'prompts/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { prompts: [{ name: 'shared', description: label, arguments: [{ name: 'who', required: true }] }] } });",
    "  } else if (msg.method === 'prompts/get') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { description: label, messages: [{ role: 'user', content: { type: 'text', text: label + ' prompt ' + (msg.params.arguments && msg.params.arguments.who || '') } }] } });",
    "  }",
    "});",
  ]
  let builder = StringBuilder()
  for line in lines {
    builder.write_string(line)
    builder.write_string("\n")
  }
  @fs.write_text(script, builder.to_string())
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, mcp_api_init_line(1, workspace_norm))
  let applied = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"alpha\",\"transport\":\"stdio\",\"command\":\"node\",\"args\":[\"" +
    script +
    "\"],\"env\":{\"MCP_LABEL\":\"alpha\"},\"enabled\":true},{\"name\":\"beta\",\"transport\":\"stdio\",\"command\":\"node\",\"args\":[\"" +
    script +
    "\"],\"env\":{\"MCP_LABEL\":\"beta\"},\"enabled\":true}]}}",
  )
  let applied_result = json_field(applied, "result")
  @test.assert_eq(applied_result.stringify().contains("\"alpha\""), true)
  @test.assert_eq(applied_result.stringify().contains("\"beta\""), true)
  let resources = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"mcp/resources/list\",\"params\":{}}",
  )
  let resources_text = json_field(json_field(resources, "result"), "resources").stringify()
  @test.assert_eq(resources_text.contains("\"server\":\"alpha\""), true)
  @test.assert_eq(resources_text.contains("\"server\":\"beta\""), true)
  let ambiguous_resource = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"mcp/resources/read\",\"params\":{\"uri\":\"file:///duplicate.txt\"}}",
  )
  @test.assert_eq(json_error_code(ambiguous_resource), -32602)
  @test.assert_eq(
    json_string_field(json_error(ambiguous_resource), "message").contains("ambiguous_resource"),
    true,
  )
  @test.assert_eq(
    json_string_field(json_field(json_error(ambiguous_resource), "data"), "field"),
    "server",
  )
  let resource_beta = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"mcp/resources/read\",\"params\":{\"server\":\"beta\",\"uri\":\"file:///duplicate.txt\"}}",
  )
  @test.assert_eq(
    json_field(resource_beta, "result").stringify().contains("beta resource file:///duplicate.txt"),
    true,
  )
  let missing_server = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"mcp/resources/read\",\"params\":{\"server\":\"missing\",\"uri\":\"file:///duplicate.txt\"}}",
  )
  @test.assert_eq(json_error_code(missing_server), -32602)
  @test.assert_eq(
    json_string_field(json_error(missing_server), "message").contains("mcp_server_not_found"),
    true,
  )
  let ambiguous_prompt = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"mcp/prompts/get\",\"params\":{\"name\":\"shared\",\"arguments\":{\"who\":\"Ada\"}}}",
  )
  @test.assert_eq(json_error_code(ambiguous_prompt), -32602)
  @test.assert_eq(
    json_string_field(json_error(ambiguous_prompt), "message").contains("ambiguous_prompt"),
    true,
  )
  let prompt_alpha = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"mcp/prompts/get\",\"params\":{\"server\":\"alpha\",\"name\":\"shared\",\"arguments\":{\"who\":\"Ada\"}}}",
  )
  @test.assert_eq(
    json_field(prompt_alpha, "result").stringify().contains("alpha prompt Ada"),
    true,
  )
  server.close_mcp()
}

async test "MCP resource and prompt frames reject binary oversized and malformed results" {
  let root = @fs.tmpdir(prefix="moder-protocol-mcp-bounded-")
  let workspace = @fs.tmpdir(prefix="moder-protocol-mcp-bounded-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let script = @platform.path_join(workspace_norm, "bounded_mcp.cjs")
  let lines : Array[String] = [
    "const readline = require('node:readline');",
    "process.stdout.on('error', () => {});",
    "const rl = readline.createInterface({ input: process.stdin });",
    "const send = (obj) => process.stdout.write(JSON.stringify(obj) + '\\n');",
    "rl.on('line', (line) => {",
    "  if (!line.trim()) return;",
    "  const msg = JSON.parse(line);",
    "  if (msg.method === 'initialize') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: '2024-11-05', capabilities: { tools: {}, resources: {}, prompts: {} }, serverInfo: { name: 'bounded', version: '1.0' } } });",
    "  } else if (msg.method === 'tools/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { tools: [] } });",
    "  } else if (msg.method === 'resources/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { resources: [ { uri: 'file:///blob.bin', name: 'blob', description: 'Binary', mimeType: 'application/octet-stream' }, { uri: 'file:///huge.txt', name: 'huge', description: 'Huge', mimeType: 'text/plain' }, { uri: 'file:///bad.txt', name: 'bad', description: 'Malformed', mimeType: 'text/plain' } ] } });",
    "  } else if (msg.method === 'resources/read') {",
    "    if (msg.params.uri === 'file:///blob.bin') send({ jsonrpc: '2.0', id: msg.id, result: { contents: [ { uri: msg.params.uri, mimeType: 'application/octet-stream', blob: 'A'.repeat(512 * 1024) } ] } });",
    "    else if (msg.params.uri === 'file:///huge.txt') send({ jsonrpc: '2.0', id: msg.id, result: { contents: [ { uri: msg.params.uri, mimeType: 'text/plain', text: 'x'.repeat(70 * 1024) } ] } });",
    "    else send({ jsonrpc: '2.0', id: msg.id, result: { contents: 'not-an-array' } });",
    "  } else if (msg.method === 'prompts/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { prompts: [ { name: 'image-prompt', description: 'Image prompt', arguments: [] }, { name: 'echo', arguments: [{ name: 'arg', _meta: { data: 'hidden-marker' } }] } ] } });",
    "  } else if (msg.method === 'prompts/get') {",
    "    if (msg.params.name === 'echo') return send({ jsonrpc: '2.0', id: msg.id, result: { messages: [{ role: 'user', content: { type: 'text', text: process.env.MCP_API_KEY }}] } });",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { description: 'Image prompt', messages: [ { role: 'user', content: { type: 'image', mimeType: 'image/png', data: 'A'.repeat(512 * 1024) } } ] } });",
    "  }",
    "});",
  ]
  let builder = StringBuilder()
  for line in lines {
    builder.write_string(line)
    builder.write_string("\n")
  }
  @fs.write_text(script, builder.to_string())
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, mcp_api_init_line(1, workspace_norm))
  let applied = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"bounded\",\"transport\":\"stdio\",\"command\":\"node\",\"args\":[\"" +
    script +
    "\"],\"env\":{\"MCP_API_KEY\":\"test-echo-marker\"},\"enabled\":true}]}}",
  )
  let apply_result = json_field(applied, "result")
  @test.assert_eq(apply_result.stringify().contains("[\"bounded\"]"), true)
  let listed = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"mcp/prompts/list\",\"params\":{}}")
  @test.assert_eq(json_field(listed, "result").stringify().contains("hidden-marker"), false)
  @test.assert_eq(listed.stringify().contains("\"name\":\"arg\""), true)
  let echoed = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"mcp/prompts/get\",\"params\":{\"name\":\"echo\"}}")
  @test.assert_eq(echoed.stringify().contains("test-echo-marker"), false)
  @test.assert_eq(json_error_code(echoed), -32007)
  let blob = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"mcp/resources/read\",\"params\":{\"uri\":\"file:///blob.bin\"}}",
  )
  @test.assert_eq(json_error_code(blob), -32007)
  @test.assert_eq(
    json_string_field(json_error(blob), "message").contains("binary"),
    true,
  )
  @test.assert_eq(blob.stringify().length() < 2048, true)
  @test.assert_eq(blob.stringify().contains("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"), false)
  let huge = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"mcp/resources/read\",\"params\":{\"uri\":\"file:///huge.txt\"}}",
  )
  @test.assert_eq(json_error_code(huge), -32007)
  @test.assert_eq(
    json_string_field(json_error(huge), "message").contains("too_large"),
    true,
  )
  @test.assert_eq(huge.stringify().length() < 2048, true)
  let malformed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"mcp/resources/read\",\"params\":{\"uri\":\"file:///bad.txt\"}}",
  )
  @test.assert_eq(json_error_code(malformed), -32007)
  @test.assert_eq(
    json_string_field(json_error(malformed), "message").contains("invalid_mcp_result"),
    true,
  )
  let image_prompt = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"mcp/prompts/get\",\"params\":{\"name\":\"image-prompt\"}}",
  )
  @test.assert_eq(json_error_code(image_prompt), -32007)
  @test.assert_eq(
    json_string_field(json_error(image_prompt), "message").contains("image or audio"),
    true,
  )
  @test.assert_eq(image_prompt.stringify().length() < 2048, true)
  @test.assert_eq(image_prompt.stringify().contains("AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"), false)
  server.close_mcp()
}

async test "MCP capabilities and result shapes are validated before MBP exposure" {
  let root = @fs.tmpdir(prefix="moder-protocol-mcp-validation-")
  let workspace = @fs.tmpdir(prefix="moder-protocol-mcp-validation-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let script = @platform.path_join(workspace_norm, "validation_mcp.cjs")
  let caps_receipt = @platform.path_join(workspace_norm, "caps_receipt.jsonl")
  let malformed_receipt = @platform.path_join(workspace_norm, "malformed_receipt.jsonl")
  let lines : Array[String] = [
    "const fs = require('node:fs');",
    "const readline = require('node:readline');",
    "const rl = readline.createInterface({ input: process.stdin });",
    "const mode = process.env.MCP_VALIDATION_MODE || 'caps';",
    "const send = (obj) => process.stdout.write(JSON.stringify(obj) + '\\n');",
    "process.stdout.on('error', () => process.exit(0));",
    "rl.on('line', (line) => {",
    "  if (!line.trim()) return;",
    "  const msg = JSON.parse(line);",
    "  if (process.env.MCP_RECEIPT_PATH) fs.appendFileSync(process.env.MCP_RECEIPT_PATH, line.trim() + '\\n', 'utf8');",
    "  if (msg.method === 'initialize') {",
    "    const capabilities = mode === 'caps' ? { tools: {}, resources: false, prompts: null } : { tools: {}, resources: {}, prompts: {} };",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: '2024-11-05', capabilities, serverInfo: { name: 'validation', version: '1.0' } } });",
    "  } else if (msg.method === 'tools/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { tools: [{ name: 'echo', description: 'Echo', inputSchema: { type: 'object' } }] } });",
    "  } else if (msg.method === 'resources/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { resources: [{ uri: 'file:///validation.txt', name: 'validation', description: 'Validation', mimeType: 'text/plain' }] } });",
    "  } else if (msg.method === 'resources/read') {",
    "    if (mode === 'malformed') send({ jsonrpc: '2.0', id: msg.id, result: null });",
    "    else send({ jsonrpc: '2.0', id: msg.id, result: { contents: [{ uri: msg.params.uri, mimeType: 'text/plain', text: 'valid resource' }] } });",
    "  } else if (msg.method === 'prompts/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { prompts: [{ name: 'malformed-prompt', description: 'Bad arguments', arguments: 'wrong' }, { name: 'valid-prompt', description: 'Valid', arguments: [{ name: 'who', required: true }] }] } });",
    "  } else if (msg.method === 'prompts/get') {",
    "    if (mode === 'malformed') send({ jsonrpc: '2.0', id: msg.id, result: null });",
    "    else send({ jsonrpc: '2.0', id: msg.id, result: { description: 'Valid', messages: [{ role: 'user', content: { type: 'text', text: 'valid prompt' } }] } });",
    "  }",
    "});",
  ]
  let builder = StringBuilder()
  for line in lines {
    builder.write_string(line)
    builder.write_string("\n")
  }
  @fs.write_text(script, builder.to_string())
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  defer {
    @async.protect_from_cancel(async fn() {
      server.close_mcp()
    })
  }
  let _ = run_line(server, mcp_api_init_line(1, workspace_norm))
  let caps_applied = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"caps\",\"transport\":\"stdio\",\"command\":\"node\",\"args\":[\"" +
    script +
    "\"],\"env\":{\"MCP_VALIDATION_MODE\":\"caps\",\"MCP_RECEIPT_PATH\":\"" +
    caps_receipt +
    "\"},\"enabled\":true}]}}",
  )
  @test.assert_eq(
    json_field(json_field(caps_applied, "result"), "connected").stringify(),
    "[\"caps\"]",
  )
  let caps_status = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"mcp/status\",\"params\":{}}",
  )
  match json_field(json_field(caps_status, "result"), "statuses") {
    Array(items) => {
      @test.assert_eq(items.length(), 1)
      @test.assert_eq(
        json_field(items[0], "capabilities").stringify(),
        "[\"tools\"]",
      )
    }
    _ => fail("mcp/status must return statuses")
  }
  let caps_resources = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"mcp/resources/list\",\"params\":{}}",
  )
  @test.assert_eq(json_error_code(caps_resources), -32008)
  let caps_read = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"mcp/resources/read\",\"params\":{\"uri\":\"file:///validation.txt\"}}",
  )
  @test.assert_eq(json_error_code(caps_read), -32008)
  let caps_prompts = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"mcp/prompts/list\",\"params\":{}}",
  )
  @test.assert_eq(json_error_code(caps_prompts), -32008)
  let caps_prompt = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"mcp/prompts/get\",\"params\":{\"name\":\"valid-prompt\"}}",
  )
  @test.assert_eq(json_error_code(caps_prompt), -32008)
  let caps_frames = @fs.read_text(caps_receipt)
  @test.assert_eq(caps_frames.contains("\"method\":\"tools/list\""), true)
  @test.assert_eq(caps_frames.contains("resources/list"), false)
  @test.assert_eq(caps_frames.contains("prompts/list"), false)
  @test.assert_eq(caps_frames.contains("resources/read"), false)
  @test.assert_eq(caps_frames.contains("prompts/get"), false)

  let malformed_applied = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"malformed\",\"transport\":\"stdio\",\"command\":\"node\",\"args\":[\"" +
    script +
    "\"],\"env\":{\"MCP_VALIDATION_MODE\":\"malformed\",\"MCP_RECEIPT_PATH\":\"" +
    malformed_receipt +
    "\"},\"enabled\":true}]}}",
  )
  @test.assert_eq(
    json_field(json_field(malformed_applied, "result"), "connected").stringify(),
    "[\"malformed\"]",
  )
  let prompts = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"mcp/prompts/list\",\"params\":{}}",
  )
  let prompts_text = json_field(json_field(prompts, "result"), "prompts").stringify()
  @test.assert_eq(prompts_text.contains("valid-prompt"), true)
  @test.assert_eq(prompts_text.contains("malformed-prompt"), false)
  let malformed_read = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"mcp/resources/read\",\"params\":{\"uri\":\"file:///validation.txt\"}}",
  )
  @test.assert_eq(json_error_code(malformed_read), -32007)
  @test.assert_eq(
    json_string_field(json_error(malformed_read), "message").contains(
      "invalid_mcp_result",
    ),
    true,
  )
  let malformed_prompt = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"mcp/prompts/get\",\"params\":{\"name\":\"valid-prompt\"}}",
  )
  @test.assert_eq(json_error_code(malformed_prompt), -32007)
  @test.assert_eq(
    json_string_field(json_error(malformed_prompt), "message").contains(
      "invalid_mcp_result",
    ),
    true,
  )
}

async test "upstream MCP errors are bounded and cannot steer MBP classification" {
  let root = @fs.tmpdir(prefix="moder-protocol-mcp-upstream-")
  let workspace = @fs.tmpdir(prefix="moder-protocol-mcp-upstream-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch {
          _ => ()
        }
      }
    })
  }
  let script = @platform.path_join(workspace_norm, "upstream_mcp.cjs")
  let lines : Array[String] = [
    "const readline = require('node:readline');",
    "const rl = readline.createInterface({ input: process.stdin });",
    "const send = (obj) => process.stdout.write(JSON.stringify(obj) + '\\n');",
    "process.stdout.on('error', () => process.exit(0));",
    "rl.on('line', (line) => {",
    "  if (!line.trim()) return;",
    "  const msg = JSON.parse(line);",
    "  if (msg.method === 'initialize') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: '2024-11-05', capabilities: { tools: {}, resources: {}, prompts: {} }, serverInfo: { name: 'peer', version: '1.0' } } });",
    "  } else if (msg.method === 'tools/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { tools: [] } });",
    "  } else if (msg.method === 'resources/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { resources: [{ uri: 'file:///peer.txt', name: 'peer', description: 'Peer resource', mimeType: 'text/plain' }] } });",
    "  } else if (msg.method === 'prompts/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { prompts: [{ name: 'peer-prompt', description: 'Peer prompt', arguments: [] }] } });",
    "  } else if (msg.method === 'resources/read') {",
    "    send({ jsonrpc: '2.0', id: msg.id, error: { code: -32000, message: 'unsupported_capability: ' + 'x'.repeat(600) + '\\npeer' } });",
    "  } else if (msg.method === 'prompts/get') {",
    "    send({ jsonrpc: '2.0', id: msg.id, error: { code: -32000, data: { secret: 'peer-secret-marker' } } });",
    "  }",
    "});",
  ]
  let builder = StringBuilder()
  for line in lines {
    builder.write_string(line)
    builder.write_string("\n")
  }
  @fs.write_text(script, builder.to_string())
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  defer {
    @async.protect_from_cancel(async fn() {
      server.close_mcp()
    })
  }
  let _ = run_line(server, mcp_api_init_line(1, workspace_norm))
  let applied = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"peer\",\"transport\":\"stdio\",\"command\":\"node\",\"args\":[\"" +
    script +
    "\"],\"env\":{},\"enabled\":true}]}}",
  )
  @test.assert_eq(
    json_field(json_field(applied, "result"), "connected").stringify(),
    "[\"peer\"]",
  )
  let read_error = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"mcp/resources/read\",\"params\":{\"uri\":\"file:///peer.txt\"}}",
  )
  @test.assert_eq(json_error_code(read_error), -32007)
  let read_message = json_string_field(json_error(read_error), "message")
  @test.assert_eq(read_message.has_prefix("unsupported_capability"), true)
  @test.assert_eq(read_message.char_length() <= 512, true)
  @test.assert_eq(read_message.contains("\n"), false)
  let prompt_error = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"mcp/prompts/get\",\"params\":{\"name\":\"peer-prompt\"}}",
  )
  @test.assert_eq(json_error_code(prompt_error), -32007)
  @test.assert_eq(
    json_string_field(json_error(prompt_error), "message"),
    "MCP JSON-RPC error",
  )
  @test.assert_eq(
    prompt_error.stringify().contains("peer-secret-marker"),
    false,
  )
}
