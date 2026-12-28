fn test_json_object(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn fake_stdio_mcp_script() -> String {
  let lines : Array[String] = [
    "const fs = require('node:fs');",
    "const readline = require('node:readline');",
    "const rl = readline.createInterface({ input: process.stdin });",
    "let initialized = false;",
    "function send(obj) { process.stdout.write(JSON.stringify(obj) + '\\n'); }",
    "process.stdout.on('error', () => process.exit(0));",
    "setInterval(() => {}, 1000);",
    "rl.on('line', (line) => {",
    "  if (!line.trim()) return;",
    "  let msg;",
    "  try { msg = JSON.parse(line); } catch (e) { return; }",
    "  if (process.env.MCP_RECEIPT_PATH) fs.appendFileSync(process.env.MCP_RECEIPT_PATH, line.trim() + '\\n', 'utf8');",
    "  const id = msg.id;",
    "  if (msg.method === 'initialize') {",
    "    send({ jsonrpc: '2.0', id: id, result: { protocolVersion: '2024-11-05', capabilities: { tools: {}, resources: {}, prompts: {} }, serverInfo: { name: 'fake', version: '1.0' } } });",
    "  } else if (msg.method === 'notifications/initialized') {",
    "    initialized = true;",
    "  } else if (msg.method === 'tools/list') {",
    "    send({ jsonrpc: '2.0', id: id, result: { tools: [",
    "      { name: 'echo', description: 'Echo text', inputSchema: { type: 'object', properties: { text: { type: 'string' } }, required: ['text'] } },",
    "      { name: 'fail', description: 'Fail', inputSchema: { type: 'object' } },",
    "      { name: 'rpcerr', description: 'RPC error', inputSchema: { type: 'object' } },",
    "      { name: 'slow', description: 'Slow', inputSchema: { type: 'object' }, timeoutMs: 1000 },",
    "      { name: 'handshake', description: 'Handshake state', inputSchema: { type: 'object' } },",
    "      { name: 'pid', description: 'Process id', inputSchema: { type: 'object' } },",
    "      { name: 'mode', description: 'Env mode', inputSchema: { type: 'object' } }",
    "    ] } });",
    "  } else if (msg.method === 'resources/list') {",
    "    send({ jsonrpc: '2.0', id: id, result: { resources: [ { uri: 'file:///fake-resource.txt', name: 'fake', description: 'Fake resource', mimeType: 'text/plain' } ] } });",
    "  } else if (msg.method === 'resources/read') {",
    "    send({ jsonrpc: '2.0', id: id, result: { contents: [ { uri: msg.params.uri, mimeType: 'text/plain', text: 'resource:' + msg.params.uri } ] } });",
    "  } else if (msg.method === 'prompts/list') {",
    "    send({ jsonrpc: '2.0', id: id, result: { prompts: [ { name: 'fake-prompt', description: 'Fake prompt', arguments: [ { name: 'who', required: false } ] } ] } });",
    "  } else if (msg.method === 'prompts/get') {",
    "    send({ jsonrpc: '2.0', id: id, result: { description: 'Fake prompt', messages: [ { role: 'user', content: { type: 'text', text: 'prompt:' + ((msg.params.arguments && msg.params.arguments.who) || '') } } ] } });",
    "  } else if (msg.method === 'tools/call') {",
    "    const name = msg.params.name;",
    "    const args = msg.params.arguments || {};",
    "    if (name === 'echo') {",
    "      send({ jsonrpc: '2.0', id: id, result: { content: [ { type: 'text', text: 'echo:' + String(args.text || '') } ], isError: false } });",
    "    } else if (name === 'fail') {",
    "      send({ jsonrpc: '2.0', id: id, result: { content: [ { type: 'text', text: 'boom' } ], isError: true } });",
    "    } else if (name === 'rpcerr') {",
    "      send({ jsonrpc: '2.0', id: id, error: { code: -32000, message: 'rpc-failed' } });",
    "    } else if (name === 'slow') {",
    "      setTimeout(() => send({ jsonrpc: '2.0', id: id, result: { content: [ { type: 'text', text: 'slow-done' } ] } }), 400);",
    "    } else if (name === 'handshake') {",
    "      send({ jsonrpc: '2.0', id: id, result: { content: [ { type: 'text', text: String(initialized) } ] } });",
    "    } else if (name === 'pid') {",
    "      send({ jsonrpc: '2.0', id: id, result: { content: [ { type: 'text', text: String(process.pid) } ] } });",
    "    } else if (name === 'mode') {",
    "      send({ jsonrpc: '2.0', id: id, result: { content: [ { type: 'text', text: String(process.env.MCP_MODE || 'default') } ] } });",
    "    }",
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

#cfg(platform="windows")
fn fake_windows_batch_mcp_script() -> String {
  let lines : Array[String] = [
    "const fs = require('node:fs');",
    "const readline = require('node:readline');",
    "const { execFileSync } = require('node:child_process');",
    "let parent = '';",
    "try {",
    "  const listing = execFileSync('tasklist', ['/FI', 'PID eq ' + process.ppid, '/FO', 'CSV', '/NH'], { encoding: 'utf8' });",
    "  parent = (listing.trim().split(',')[0] || '').replaceAll('\"', '');",
    "} catch {}",
    "fs.writeFileSync(process.env.MCP_RECEIPT_PATH, JSON.stringify({ cwd: process.cwd(), args: process.argv.slice(2), parent }), 'utf8');",
    "const rl = readline.createInterface({ input: process.stdin });",
    "const send = (obj) => process.stdout.write(JSON.stringify(obj) + '\\n');",
    "process.stdout.on('error', () => process.exit(0));",
    "setInterval(() => {}, 1000);",
    "rl.on('line', (line) => {",
    "  if (!line.trim()) return;",
    "  let msg;",
    "  try { msg = JSON.parse(line); } catch { return; }",
    "  if (msg.method === 'initialize') send({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: '2024-11-05', capabilities: { tools: {} }, serverInfo: { name: 'batch-fixture', version: '1.0' } } });",
    "  else if (msg.method === 'notifications/initialized') send({ jsonrpc: '2.0', method: 'notifications/initialized' });",
    "  else if (msg.method === 'tools/list') send({ jsonrpc: '2.0', id: msg.id, result: { tools: [{ name: 'probe', description: 'Probe', inputSchema: { type: 'object' } }] } });",
    "});",
  ]
  let builder = StringBuilder()
  for line in lines {
    builder.write_string(line)
    builder.write_string("\n")
  }
  builder.to_string()
}

#cfg(platform="windows")
fn first_non_empty_line(text : String) -> String {
  for raw in text.split("\n") {
    let line = raw.trim().to_owned()
    if !line.is_empty() {
      return line
    }
  }
  ""
}

#cfg(platform="windows")
fn windows_batch_shim(node_exe : String, script : String) -> String {
  "@echo off\r\n\"" + node_exe + "\" \"" + script + "\" %*\r\n"
}

#cfg(platform="windows")
fn windows_batch_test_config(
  name : String,
  command : String,
  args : Array[String],
  receipt_path : String,
  extra_env : Map[String, String],
) -> @mcp.McpServerConfig {
  let env = extra_env.copy()
  env.set("MCP_RECEIPT_PATH", receipt_path)
  {
    name: name,
    transport: "stdio",
    command: command,
    args: args,
    env: env,
    cwd: "",
    timeout_ms: 30000,
    url: "",
    headers: Map([]),
    enabled: true,
  }
}

#cfg(platform="windows")
async fn assert_windows_batch_receipt(
  receipt_path : String,
  expected_cwd : String,
  expected_args : Array[String],
  native : Bool,
) -> Unit {
  let text = @fs.read_text(receipt_path)
  let doc = @json.parse(text)
  match doc {
    Object(map) => {
      let mut cwd_matched = false
      match map.get("cwd") {
        Some(String(value)) =>
          if @platform.normalize_path(value) == @platform.normalize_path(expected_cwd) {
            cwd_matched = true
          }
        _ => ()
      }
      @test.assert_eq(cwd_matched, true)
      let mut args_matched = false
      match map.get("args") {
        Some(Array(items)) => {
          let mut equal = items.length() == expected_args.length()
          let mut index = 0
          while equal && index < items.length() {
            match items[index] {
              String(value) =>
                if value != expected_args[index] {
                  equal = false
                }
              _ => equal = false
            }
            index = index + 1
          }
          args_matched = equal
        }
        _ => ()
      }
      @test.assert_eq(args_matched, true)
      if native {
        let mut native_parent = false
        match map.get("parent") {
          Some(String(value)) =>
            if value.to_lower() != "cmd.exe" {
              native_parent = true
            }
          _ => ()
        }
        @test.assert_eq(native_parent, true)
      }
    }
    _ => @test.fail("expected receipt object")
  }
}

test "mcp helpers parse tools call results and sse messages" {
  @test.assert_eq(@mcp.mcp_tool_name("fs", "echo"), "mcp__fs__echo")
  let tools = @mcp.parse_mcp_tools(
    @json.parse("{\"tools\":[{\"name\":\"echo\",\"description\":\"Echo\",\"inputSchema\":{\"type\":\"object\"},\"timeoutMs\":500}]}"),
    "fs",
  )
  @test.assert_eq(tools.length(), 1)
  @test.assert_eq(tools[0].name, "mcp__fs__echo")
  @test.assert_eq(tools[0].original_name, "echo")
  @test.assert_eq(tools[0].timeout_ms, 500)
  let ok_result = @mcp.parse_mcp_call_result(
    @json.parse("{\"content\":[{\"type\":\"text\",\"text\":\"a\"},{\"type\":\"text\",\"text\":\"b\"}],\"isError\":false}"),
  )
  @test.assert_eq(ok_result.ok, true)
  @test.assert_eq(ok_result.output, "a\nb")
  let error_result = @mcp.parse_mcp_call_result(
    @json.parse("{\"content\":[{\"type\":\"text\",\"text\":\"bad\"}],\"isError\":true}"),
  )
  @test.assert_eq(error_result.ok, false)
  @test.assert_eq(error_result.output, "bad")
  @test.assert_eq(error_result.error_code, Some("mcp_tool_error"))
  let messages = @mcp.parse_sse_messages(
    "event: message\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"progress\",\"params\":{}}\n\nevent: message\ndata: {\"jsonrpc\":\"2.0\",\"id\":3,\"result\":{\"ok\":true}}\n\n",
  )
  @test.assert_eq(messages.length(), 2)
  match @mcp.select_jsonrpc_response(messages, 3) {
    Some(doc) =>
      @test.assert_eq(
        @mcp.jsonrpc_error_message(doc),
        None,
      )
    None => @test.fail("expected response id 3")
  }
  let error_doc = @json.parse("{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"message\":\"nope\"}}")
  @test.assert_eq(@mcp.jsonrpc_error_message(error_doc), Some("nope"))
  let missing_message = @json.parse("{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32601,\"data\":{\"secret\":\"peer-secret-marker\"}}}")
  @test.assert_eq(@mcp.jsonrpc_error_message(missing_message), Some("MCP JSON-RPC error"))
  let long_doc = StringBuilder()
  long_doc.write_string("{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"message\":\"")
  let mut long_index = 0
  while long_index < 600 {
    long_doc.write_char('x')
    long_index = long_index + 1
  }
  long_doc.write_string("\\nsecond line\"}}")
  let long_message = @json.parse(long_doc.to_string())
  match @mcp.jsonrpc_error_message(long_message) {
    Some(message) => {
      @test.assert_eq(message.char_length() <= 512, true)
      @test.assert_eq(message.contains("\n"), false)
    }
    None => @test.fail("error object should produce a bounded message")
  }
}

fn stdio_mode_config(
  name : String,
  script : String,
  enabled : Bool,
  mode_value : String,
) -> @mcp.McpServerConfig {
  let env : Map[String, String] = Map([])
  env.set("MCP_MODE", mode_value)
  {
    name: name,
    transport: "stdio",
    command: "node",
    args: [script],
    env: env,
    cwd: "",
    timeout_ms: 30000,
    url: "",
    headers: Map([]),
    enabled: enabled,
  }
}

async fn test_pid_alive(pid : String) -> Bool {
  if @platform.is_windows() {
    let spawned = try {
      Some(
        @process.run(
          "tasklist",
          ["/FI", "PID eq " + pid, "/NH"],
          stdout=@process.ProcessOutput::Collect,
          stderr=@process.ProcessOutput::Discard,
          accepted_exit_code=fn(_code) { true },
        ),
      )
    } catch {
      _ => None
    }
    match spawned {
      Some(result) => {
        let text = try result.stdout_text() catch { _ => "" }
        text.contains(pid)
      }
      None => false
    }
  } else {
    let spawned = try {
      Some(
        @process.run(
          "sh",
          ["-c", "kill -0 " + pid + " >/dev/null 2>&1"],
          stdout=@process.ProcessOutput::Discard,
          stderr=@process.ProcessOutput::Discard,
          accepted_exit_code=fn(_code) { true },
        ),
      )
    } catch {
      _ => None
    }
    match spawned {
      Some(result) => result.exit_code == 0
      None => false
    }
  }
}

async test "stdio manager applies diff isolates failures and calls tools" {
  let root = @fs.tmpdir(prefix="moder-mcp-stdio-")
  let root_norm = @platform.normalize_path(root)
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let script = @platform.path_join(root_norm, "fake_mcp.cjs")
  @fs.write_text(script, fake_stdio_mcp_script())
  let manager = @mcp.McpManager::new()
  defer {
    @async.protect_from_cancel(async fn() {
      manager.close_all()
    })
  }
  let bad_config : @mcp.McpServerConfig = {
    name: "bad",
    transport: "stdio",
    command: "moder-definitely-missing-mcp-command",
    args: [],
    env: Map([]),
    cwd: "",
    timeout_ms: 30000,
    url: "",
    headers: Map([]),
    enabled: true,
  }
  let fs_config = stdio_mode_config("fs", script, true, "one")
  let applied = manager.apply([bad_config, fs_config], root_norm)
  @test.assert_eq(applied.connected, ["fs"])
  @test.assert_eq(applied.errors.length(), 1)
  @test.assert_eq(applied.errors[0].name, "bad")
  @test.assert_eq(manager.has_tool("mcp__fs__echo"), true)
  @test.assert_eq(manager.has_tool("mcp__fs__missing"), false)
  @test.assert_eq(manager.tool_specs().length(), 7)
  let never_cancelled = fn() { false }
  let handshake = manager.call_tool(
    "mcp__fs__handshake",
    @json.parse("{}"),
    2000,
    never_cancelled,
  )
  @test.assert_eq(handshake.ok, true)
  @test.assert_eq(handshake.output, "true")
  let pid_result = manager.call_tool(
    "mcp__fs__pid",
    @json.parse("{}"),
    2000,
    never_cancelled,
  )
  @test.assert_eq(pid_result.ok, true)
  let pid1 = pid_result.output
  @test.assert_eq(pid1.is_empty(), false)
  let mode_one = manager.call_tool(
    "mcp__fs__mode",
    @json.parse("{}"),
    2000,
    never_cancelled,
  )
  @test.assert_eq(mode_one.ok, true)
  @test.assert_eq(mode_one.output, "one")
  let echo = manager.call_tool(
    "mcp__fs__echo",
    @json.parse("{\"text\":\"hi\"}"),
    2000,
    never_cancelled,
  )
  @test.assert_eq(echo.ok, true)
  @test.assert_eq(echo.output, "echo:hi")
  let failed = manager.call_tool(
    "mcp__fs__fail",
    @json.parse("{}"),
    2000,
    never_cancelled,
  )
  @test.assert_eq(failed.ok, false)
  @test.assert_eq(failed.error_code, Some("mcp_tool_error"))
  @test.assert_eq(failed.output, "boom")
  let rpc_error = manager.call_tool(
    "mcp__fs__rpcerr",
    @json.parse("{}"),
    2000,
    never_cancelled,
  )
  @test.assert_eq(rpc_error.ok, false)
  @test.assert_eq(rpc_error.error_code, Some("mcp_error"))
  @test.assert_eq(rpc_error.error_message, Some("rpc-failed"))
  let timeout_start = @env.now()
  let timed_out = manager.call_tool(
    "mcp__fs__slow",
    @json.parse("{}"),
    120,
    never_cancelled,
  )
  let timeout_elapsed = @env.now() - timeout_start
  @test.assert_eq(timed_out.ok, false)
  @test.assert_eq(timed_out.error_code, Some("timeout"))
  @test.assert_eq(timeout_elapsed < 1000UL, true)
  let after_timeout = manager.call_tool(
    "mcp__fs__echo",
    @json.parse("{\"text\":\"after\"}"),
    2000,
    never_cancelled,
  )
  @test.assert_eq(after_timeout.ok, true)
  @test.assert_eq(after_timeout.output, "echo:after")
  let cancel_start = @env.now()
  let cancel_check = fn() { @env.now() - cancel_start > 60UL }
  let cancelled = manager.call_tool(
    "mcp__fs__slow",
    @json.parse("{}"),
    2000,
    cancel_check,
  )
  let cancel_elapsed = @env.now() - cancel_start
  @test.assert_eq(cancelled.ok, false)
  @test.assert_eq(cancelled.error_code, Some("cancelled"))
  @test.assert_eq(cancel_elapsed < 1000UL, true)
  let after_cancel = manager.call_tool(
    "mcp__fs__echo",
    @json.parse("{\"text\":\"after-cancel\"}"),
    2000,
    never_cancelled,
  )
  @test.assert_eq(after_cancel.ok, true)
  @test.assert_eq(after_cancel.output, "echo:after-cancel")
  let repeated = manager.apply([fs_config], root_norm)
  @test.assert_eq(repeated.connected, ["fs"])
  @test.assert_eq(repeated.errors.length(), 0)
  let pid_same = manager.call_tool(
    "mcp__fs__pid",
    @json.parse("{}"),
    2000,
    never_cancelled,
  )
  @test.assert_eq(pid_same.ok, true)
  @test.assert_eq(pid_same.output, pid1)
  let changed_config = stdio_mode_config("fs", script, true, "two")
  let changed = manager.apply([changed_config], root_norm)
  @test.assert_eq(changed.connected, ["fs"])
  @test.assert_eq(changed.errors.length(), 0)
  let pid_changed = manager.call_tool(
    "mcp__fs__pid",
    @json.parse("{}"),
    2000,
    never_cancelled,
  )
  @test.assert_eq(pid_changed.ok, true)
  let pid2 = pid_changed.output
  @test.assert_eq(pid2 != pid1, true)
  let mode_two = manager.call_tool(
    "mcp__fs__mode",
    @json.parse("{}"),
    2000,
    never_cancelled,
  )
  @test.assert_eq(mode_two.output, "two")
  @test.assert_eq(test_pid_alive(pid1), false)
  @test.assert_eq(test_pid_alive(pid2), true)
  let disabled = manager.apply(
    [stdio_mode_config("fs", script, false, "two")],
    root_norm,
  )
  @test.assert_eq(disabled.connected.length(), 0)
  @test.assert_eq(manager.has_tool("mcp__fs__echo"), false)
  @test.assert_eq(test_pid_alive(pid2), false)
  let reenabled = manager.apply([changed_config], root_norm)
  @test.assert_eq(reenabled.connected, ["fs"])
  let pid_reenabled = manager.call_tool(
    "mcp__fs__pid",
    @json.parse("{}"),
    2000,
    never_cancelled,
  )
  let pid3 = pid_reenabled.output
  @test.assert_eq(pid3 != pid2, true)
  let echo_again = manager.call_tool(
    "mcp__fs__echo",
    @json.parse("{\"text\":\"again\"}"),
    2000,
    never_cancelled,
  )
  @test.assert_eq(echo_again.ok, true)
  @test.assert_eq(echo_again.output, "echo:again")
  manager.close_all()
  @test.assert_eq(test_pid_alive(pid3), false)
}

async test "cancelled stdio request waiting for connection lock is not sent" {
  let root = @fs.tmpdir(prefix="moder-mcp-lock-cancel-")
  let root_norm = @platform.normalize_path(root)
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let script = @platform.path_join(root_norm, "fake_mcp.cjs")
  let receipt_path = @platform.path_join(root_norm, "received_frames.jsonl")
  @fs.write_text(script, fake_stdio_mcp_script())
  let manager = @mcp.McpManager::new()
  defer {
    @async.protect_from_cancel(async fn() {
      manager.close_all()
    })
  }
  let env : Map[String, String] = Map([])
  env.set("MCP_MODE", "one")
  env.set("MCP_RECEIPT_PATH", receipt_path)
  let config : @mcp.McpServerConfig = {
    name: "fs",
    transport: "stdio",
    command: "node",
    args: [script],
    env,
    cwd: "",
    timeout_ms: 30000,
    url: "",
    headers: Map([]),
    enabled: true,
  }
  let applied = manager.apply(
    [config],
    root_norm,
  )
  @test.assert_eq(applied.connected, ["fs"])
  let mut slow_ok = false
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, async fn() {
      let slow = manager.call_tool(
        "mcp__fs__slow",
        @json.parse("{}"),
        2000,
        fn() { false },
      )
      slow_ok = slow.ok
    })
    @async.sleep(80)
    let started = @env.now()
    let waiting = manager.read_resource(
      "file:///fake-resource.txt",
      3000,
      fn() { @env.now() - started >= 140UL },
    )
    match waiting {
      @mcp.McpCancelled => ()
      _ => @test.fail("waiting resources/read must return cancelled")
    }
  })
  @test.assert_eq(slow_ok, true)
  let after = manager.call_tool(
    "mcp__fs__echo",
    @json.parse("{\"text\":\"after-cancel\"}"),
    2000,
    fn() { false },
  )
  @test.assert_eq(after.ok, true)
  @test.assert_eq(after.output, "echo:after-cancel")
  let received = @fs.read_text(receipt_path)
  @test.assert_eq(received.contains("\"method\":\"resources/list\""), true)
  @test.assert_eq(received.contains("\"method\":\"prompts/list\""), true)
  @test.assert_eq(received.contains("slow"), true)
  @test.assert_eq(received.contains("after-cancel"), true)
  @test.assert_eq(received.contains("\"method\":\"resources/read\""), false)
  manager.close_all()
}

#cfg(platform="windows")
async test "windows stdio mcp launches cmd bat shims and native exe" {
  let root = @fs.tmpdir(prefix="moder-mcp-win-batch-")
  let root_norm = @platform.normalize_path(root)
  let workspace = @platform.path_join(root_norm, "workspace with space")
  let nested = @platform.path_join(workspace, "nested")
  let bin_dir = @platform.path_join(root_norm, "bin with space")
  @fs.mkdir(workspace, recursive=true, allow_existing=true)
  @fs.mkdir(nested, recursive=true, allow_existing=true)
  @fs.mkdir(bin_dir, recursive=true, allow_existing=true)
  let original_path = @env.get_env_var("PATH")
  let original_pathext = @env.get_env_var("PATHEXT")
  let manager = @mcp.McpManager::new()
  defer {
    @async.protect_from_cancel(async fn() {
      manager.close_all()
      match original_path {
        Some(value) => @env.set_env_var("PATH", value)
        None => @env.unset_env_var("PATH")
      }
      match original_pathext {
        Some(value) => @env.set_env_var("PATHEXT", value)
        None => @env.unset_env_var("PATHEXT")
      }
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch {
        _ => ()
      }
    })
  }
  let where_result = @process.run(
    "where",
    ["node"],
    stdout=@process.ProcessOutput::Collect,
    stderr=@process.ProcessOutput::Discard,
  )
  let where_text = try where_result.stdout_text() catch { _ => "" }
  let node_exe = @platform.normalize_path(first_non_empty_line(where_text))
  @test.assert_eq(node_exe.is_empty(), false)
  let script = @platform.path_join(root_norm, "fake batch mcp.cjs")
  @fs.write_text(script, fake_windows_batch_mcp_script())
  let shim = windows_batch_shim(node_exe, script)
  let explicit_bat = @platform.path_join(bin_dir, "explicit tool.bat")
  let path_cmd = @platform.path_join(bin_dir, "batch-cmd.cmd")
  let path_bat = @platform.path_join(bin_dir, "batch-bat.bat")
  let relative_cmd = @platform.path_join(nested, "relative.cmd")
  @fs.write_text(explicit_bat, shim)
  @fs.write_text(path_cmd, shim)
  @fs.write_text(path_bat, shim)
  @fs.write_text(relative_cmd, shim)
  let path_value = match original_path {
    Some(value) => bin_dir + ";" + value
    None => bin_dir
  }
  @env.set_env_var("PATH", path_value)
  @env.set_env_var("PATHEXT", ".CMD;.BAT;.EXE;.COM")
  let expected_args : Array[String] = [
    "space value",
    "a&b",
    "q\"q",
    "%PATH%",
    "trail\\",
    "SAFE\"&echo INJECTED>canary.txt&rem \"",
    "a^b",
    "x(y)",
    "semi;colon",
    "comma,sep",
    "eq=sign",
    "bang!here",
    "",
  ]
  let explicit_receipt = @platform.path_join(root_norm, "explicit receipt.json")
  let path_cmd_receipt = @platform.path_join(root_norm, "path cmd receipt.json")
  let path_bat_receipt = @platform.path_join(root_norm, "path bat receipt.json")
  let relative_receipt = @platform.path_join(root_norm, "relative receipt.json")
  let native_receipt = @platform.path_join(root_norm, "native receipt.json")
  let poisoned_env : Map[String, String] = Map([])
  poisoned_env.set(
    "moder_internal_mcp_batch_line",
    "echo INJECTED>canary-env.txt",
  )
  let clean_env : Map[String, String] = Map([])
  let explicit_args : Array[String] = expected_args.copy()
  let path_cmd_args : Array[String] = expected_args.copy()
  let path_bat_args : Array[String] = expected_args.copy()
  let relative_args : Array[String] = expected_args.copy()
  let native_args : Array[String] = [script]
  for arg in expected_args {
    native_args.push(arg)
  }
  let configs : Array[@mcp.McpServerConfig] = [
    windows_batch_test_config(
      "explicit_bat",
      explicit_bat,
      explicit_args,
      explicit_receipt,
      poisoned_env,
    ),
    windows_batch_test_config(
      "path_cmd",
      "batch-cmd",
      path_cmd_args,
      path_cmd_receipt,
      poisoned_env,
    ),
    windows_batch_test_config(
      "path_bat",
      "batch-bat",
      path_bat_args,
      path_bat_receipt,
      poisoned_env,
    ),
    windows_batch_test_config(
      "relative_cmd",
      "nested/relative.cmd",
      relative_args,
      relative_receipt,
      poisoned_env,
    ),
    windows_batch_test_config(
      "native_exe",
      node_exe,
      native_args,
      native_receipt,
      clean_env,
    ),
  ]
  let applied = manager.apply(configs, workspace)
  @test.assert_eq(applied.errors.length(), 0)
  @test.assert_eq(applied.connected.length(), 5)
  @test.assert_eq(manager.has_tool("mcp__explicit_bat__probe"), true)
  @test.assert_eq(manager.has_tool("mcp__path_cmd__probe"), true)
  @test.assert_eq(manager.has_tool("mcp__path_bat__probe"), true)
  @test.assert_eq(manager.has_tool("mcp__relative_cmd__probe"), true)
  @test.assert_eq(manager.has_tool("mcp__native_exe__probe"), true)
  assert_windows_batch_receipt(
    explicit_receipt,
    workspace,
    expected_args,
    false,
  )
  assert_windows_batch_receipt(
    path_cmd_receipt,
    workspace,
    expected_args,
    false,
  )
  assert_windows_batch_receipt(
    path_bat_receipt,
    workspace,
    expected_args,
    false,
  )
  assert_windows_batch_receipt(
    relative_receipt,
    workspace,
    expected_args,
    false,
  )
  assert_windows_batch_receipt(
    native_receipt,
    workspace,
    expected_args,
    true,
  )
  let canary_path = @platform.path_join(workspace, "canary.txt")
  let canary_kind = try @fs.kind(@platform.to_os_path(canary_path)) catch {
    _ => @fs.FileKind::Unknown
  }
  @test.assert_eq(canary_kind != @fs.FileKind::Regular, true)
  let env_canary_path = @platform.path_join(workspace, "canary-env.txt")
  let env_canary_kind = try @fs.kind(@platform.to_os_path(env_canary_path)) catch {
    _ => @fs.FileKind::Unknown
  }
  @test.assert_eq(env_canary_kind != @fs.FileKind::Regular, true)
}

async fn test_http_respond(
  conn : @http.ServerConnection,
  status : Int32,
  content_type : String,
  body : String,
  session_id : String,
) -> Unit {
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  headers.set(@http.CaseInsensitiveString("Content-Type"), content_type)
  if !session_id.is_empty() {
    headers.set(
      @http.CaseInsensitiveString("Mcp-Session-Id"),
      session_id,
    )
  }
  conn.send_response(status, "OK", extra_headers=headers)
  if !body.is_empty() {
    conn.text.write(body)
  }
  conn.end_response()
}

async test "http manager applies session headers parses sse and maps errors" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut saw_custom_header = false
    let mut saw_session_header = false
    let mut saw_initialized = false
    let mut saw_user_agent = false
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(request, conn) {
        let body_text = conn.text.read_all()
        if request.path == "/bad" {
          test_http_respond(conn, 500, "application/json", "", "")
          return
        }
        let custom = match request.headers.get(
          @http.CaseInsensitiveString("x-mcp-test"),
        ) {
          Some(value) => value
          None => ""
        }
        if custom == "yes" {
          saw_custom_header = true
        }
        let user_agent = match request.headers.get(
          @http.CaseInsensitiveString("User-Agent"),
        ) {
          Some(value) => value
          None => ""
        }
        if user_agent == @platform.user_agent() {
          saw_user_agent = true
        }
        let session = match request.headers.get(
          @http.CaseInsensitiveString("Mcp-Session-Id"),
        ) {
          Some(value) => value
          None => ""
        }
        if session == "sess-http-1" {
          saw_session_header = true
        }
        let doc = @json.parse(body_text)
        match doc {
          Object(map) => {
            let method_name = match map.get("method") {
              Some(String(value)) => value
              _ => ""
            }
            let id_value = match map.get("id") {
              Some(value) => value
              None => Json::null()
            }
            if method_name == "initialize" {
              let response = test_json_object([
                ("jsonrpc", Json::string("2.0")),
                ("id", id_value),
                (
                  "result",
                  test_json_object([
                    ("protocolVersion", Json::string("2024-11-05")),
                    (
                      "capabilities",
                      test_json_object([("tools", test_json_object([]))]),
                    ),
                    (
                      "serverInfo",
                      test_json_object([
                        ("name", Json::string("http-fake")),
                        ("version", Json::string("1.0")),
                      ]),
                    ),
                  ]),
                ),
              ])
              test_http_respond(
                conn,
                200,
                "application/json",
                response.stringify(),
                "sess-http-1",
              )
            } else if method_name == "notifications/initialized" {
              saw_initialized = true
              test_http_respond(conn, 202, "application/json", "", "sess-http-1")
            } else if method_name == "tools/list" {
              let response = test_json_object([
                ("jsonrpc", Json::string("2.0")),
                ("id", id_value),
                (
                  "result",
                  test_json_object([
                    (
                      "tools",
                      Json::array([
                        test_json_object([
                          ("name", Json::string("echo")),
                          ("description", Json::string("HTTP echo")),
                          (
                            "inputSchema",
                            @json.parse("{\"type\":\"object\",\"properties\":{\"text\":{\"type\":\"string\"}}}"),
                          ),
                        ]),
                        test_json_object([
                          ("name", Json::string("fail")),
                          ("description", Json::string("HTTP fail")),
                          ("inputSchema", @json.parse("{\"type\":\"object\"}")),
                        ]),
                        test_json_object([
                          ("name", Json::string("slow")),
                          ("description", Json::string("HTTP slow")),
                          ("inputSchema", @json.parse("{\"type\":\"object\"}")),
                        ]),
                        test_json_object([
                          ("name", Json::string("http_error")),
                          ("description", Json::string("HTTP error")),
                          ("inputSchema", @json.parse("{\"type\":\"object\"}")),
                        ]),
                      ]),
                    ),
                  ]),
                ),
              ])
              let notification = test_json_object([
                ("jsonrpc", Json::string("2.0")),
                ("method", Json::string("notifications/progress")),
                ("params", test_json_object([])),
              ])
              let sse_body = "event: message\ndata: " +
                notification.stringify() +
                "\n\nevent: message\ndata: " +
                response.stringify() +
                "\n\n"
              test_http_respond(
                conn,
                200,
                "text/event-stream",
                sse_body,
                "sess-http-1",
              )
            } else if method_name == "tools/call" {
              let params = match map.get("params") {
                Some(Object(obj)) => obj
                _ => Map([])
              }
              let tool_name = match params.get("name") {
                Some(String(value)) => value
                _ => ""
              }
              let arguments = match params.get("arguments") {
                Some(Object(obj)) => obj
                _ => Map([])
              }
              let text = match arguments.get("text") {
                Some(String(value)) => value
                _ => ""
              }
              if tool_name == "slow" {
                @async.sleep(300)
              }
              if tool_name == "http_error" {
                test_http_respond(conn, 500, "application/json", "", "")
              } else {
                let (output, is_error) = if tool_name == "echo" {
                  ("httpecho:" + text, false)
                } else if tool_name == "fail" {
                  ("httpfail", true)
                } else {
                  ("slow-done", false)
                }
                let response = test_json_object([
                  ("jsonrpc", Json::string("2.0")),
                  ("id", id_value),
                  (
                    "result",
                    test_json_object([
                      (
                        "content",
                        Json::array([
                          test_json_object([
                            ("type", Json::string("text")),
                            ("text", Json::string(output)),
                          ]),
                        ]),
                      ),
                      ("isError", Json::boolean(is_error)),
                    ]),
                  ),
                ])
                test_http_respond(
                  conn,
                  200,
                  "application/json",
                  response.stringify(),
                  "sess-http-1",
                )
              }
            }
          }
          _ => ()
        }
      })
    })
    let manager = @mcp.McpManager::new()
    let good_headers : Map[String, String] = Map([])
    good_headers.set("x-mcp-test", "yes")
    let good_config : @mcp.McpServerConfig = {
      name: "httpfs",
      transport: "http",
      command: "",
      args: [],
      env: Map([]),
      cwd: "",
      timeout_ms: 30000,
      url: "http://127.0.0.1:" + port.to_string() + "/mcp",
      headers: good_headers,
      enabled: true,
    }
    let bad_config : @mcp.McpServerConfig = {
      name: "badhttp",
      transport: "http",
      command: "",
      args: [],
      env: Map([]),
      cwd: "",
      timeout_ms: 30000,
      url: "http://127.0.0.1:" + port.to_string() + "/bad",
      headers: Map([]),
      enabled: true,
    }
    let applied = manager.apply([bad_config, good_config], ".")
    @test.assert_eq(applied.connected, ["httpfs"])
    @test.assert_eq(applied.errors.length(), 1)
    @test.assert_eq(applied.errors[0].name, "badhttp")
    @test.assert_eq(saw_custom_header, true)
    @test.assert_eq(saw_user_agent, true)
    @test.assert_eq(saw_session_header, true)
    @test.assert_eq(saw_initialized, true)
    @test.assert_eq(manager.has_tool("mcp__httpfs__echo"), true)
    let never_cancelled = fn() { false }
    let echo = manager.call_tool(
      "mcp__httpfs__echo",
      @json.parse("{\"text\":\"hi\"}"),
      2000,
      never_cancelled,
    )
    @test.assert_eq(echo.ok, true)
    @test.assert_eq(echo.output, "httpecho:hi")
    let failed = manager.call_tool(
      "mcp__httpfs__fail",
      @json.parse("{}"),
      2000,
      never_cancelled,
    )
    @test.assert_eq(failed.ok, false)
    @test.assert_eq(failed.error_code, Some("mcp_tool_error"))
    @test.assert_eq(failed.output, "httpfail")
    let http_error = manager.call_tool(
      "mcp__httpfs__http_error",
      @json.parse("{}"),
      2000,
      never_cancelled,
    )
    @test.assert_eq(http_error.ok, false)
    @test.assert_eq(http_error.error_code, Some("mcp_error"))
    let timeout_start = @env.now()
    let timed_out = manager.call_tool(
      "mcp__httpfs__slow",
      @json.parse("{}"),
      100,
      never_cancelled,
    )
    let timeout_elapsed = @env.now() - timeout_start
    @test.assert_eq(timed_out.ok, false)
    @test.assert_eq(timed_out.error_code, Some("timeout"))
    @test.assert_eq(timeout_elapsed < 900UL, true)
    let after_timeout = manager.call_tool(
      "mcp__httpfs__echo",
      @json.parse("{\"text\":\"after-timeout\"}"),
      2000,
      never_cancelled,
    )
    @test.assert_eq(after_timeout.ok, true)
    @test.assert_eq(after_timeout.output, "httpecho:after-timeout")
    let disabled = manager.apply([], ".")
    @test.assert_eq(disabled.connected.length(), 0)
    @test.assert_eq(manager.has_tool("mcp__httpfs__echo"), false)
    manager.close_all()
  })
}

fn capability_limited_mcp_script(capabilities_js : String) -> String {
  let lines : Array[String] = [
    "const readline = require('node:readline');",
    "const rl = readline.createInterface({ input: process.stdin });",
    "const send = (obj) => process.stdout.write(JSON.stringify(obj) + '\\n');",
    "process.stdout.on('error', () => process.exit(0));",
    "rl.on('line', (line) => {",
    "  if (!line.trim()) return;",
    "  const msg = JSON.parse(line);",
    "  if (msg.method === 'initialize') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { protocolVersion: '2024-11-05', capabilities: " + capabilities_js + ", serverInfo: { name: 'limited', version: '1.0' } } });",
    "  } else if (msg.method === 'tools/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { tools: [{ name: 'echo', description: 'Echo', inputSchema: { type: 'object' } }] } });",
    "  } else if (msg.method === 'resources/list') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { resources: [{ uri: 'file:///only-resource.txt', name: 'only', description: 'Only resource', mimeType: 'text/plain' }] } });",
    "  } else if (msg.method === 'resources/read') {",
    "    send({ jsonrpc: '2.0', id: msg.id, result: { contents: [{ uri: msg.params.uri, mimeType: 'text/plain', text: 'resource payload' }] } });",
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
  builder.to_string()
}

async test "stdio mcp connects to resources-only and prompts-only servers" {
  let root = @fs.tmpdir(prefix="moder-mcp-capability-")
  let root_norm = @platform.normalize_path(root)
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let resources_script = @platform.path_join(root_norm, "resources_only.cjs")
  let prompts_script = @platform.path_join(root_norm, "prompts_only.cjs")
  @fs.write_text(resources_script, capability_limited_mcp_script("{ resources: {} }"))
  @fs.write_text(prompts_script, capability_limited_mcp_script("{ prompts: {} }"))
  let manager = @mcp.McpManager::new()
  defer {
    @async.protect_from_cancel(async fn() {
      manager.close_all()
    })
  }
  let resources_config : @mcp.McpServerConfig = {
    name: "resources_only",
    transport: "stdio",
    command: "node",
    args: [resources_script],
    env: Map([]),
    cwd: "",
    timeout_ms: 30000,
    url: "",
    headers: Map([]),
    enabled: true,
  }
  let prompts_config : @mcp.McpServerConfig = {
    name: "prompts_only",
    transport: "stdio",
    command: "node",
    args: [prompts_script],
    env: Map([]),
    cwd: "",
    timeout_ms: 30000,
    url: "",
    headers: Map([]),
    enabled: true,
  }
  let applied = manager.apply([resources_config, prompts_config], root_norm)
  @test.assert_eq(applied.errors.length(), 0)
  @test.assert_eq(applied.connected.length(), 2)
  @test.assert_eq(manager.has_tool("mcp__resources_only__echo"), false)
  @test.assert_eq(manager.has_tool("mcp__prompts_only__echo"), false)
  @test.assert_eq(manager.resource_snapshots().length(), 1)
  @test.assert_eq(manager.prompt_snapshots().length(), 1)
  @test.assert_eq(manager.has_capability("tools"), false)
  let never_cancelled = fn() { false }
  let resource = manager.read_resource(
    "file:///only-resource.txt",
    2000,
    never_cancelled,
  )
  match resource {
    @mcp.McpResult(value) =>
      @test.assert_eq(value.stringify().contains("resource payload"), true)
    _ => @test.fail("resources-only server should serve resources/read")
  }
  let prompt = manager.get_prompt(
    "only-prompt",
    @json.parse("{\"who\":\"Ada\"}"),
    2000,
    never_cancelled,
  )
  match prompt {
    @mcp.McpResult(value) =>
      @test.assert_eq(value.stringify().contains("prompt Ada"), true)
    _ => @test.fail("prompts-only server should serve prompts/get")
  }
}

async test "http mcp connects to resources-only server" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut tools_requested = false
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body_text = conn.text.read_all()
        let doc = @json.parse(body_text)
        match doc {
          Object(map) => {
            let method_name = match map.get("method") {
              Some(String(value)) => value
              _ => ""
            }
            let id_value = match map.get("id") {
              Some(value) => value
              None => Json::null()
            }
            if method_name == "initialize" {
              let result = test_json_object([
                ("protocolVersion", Json::string("2024-11-05")),
                ("capabilities", test_json_object([("resources", test_json_object([]))])),
                ("serverInfo", test_json_object([("name", Json::string("http-resources")), ("version", Json::string("1.0"))])),
              ])
              let response = test_json_object([
                ("jsonrpc", Json::string("2.0")),
                ("id", id_value),
                ("result", result),
              ])
              test_http_respond(conn, 200, "application/json", response.stringify(), "sess-http-2")
            } else if method_name == "notifications/initialized" {
              test_http_respond(conn, 202, "application/json", "", "sess-http-2")
            } else if method_name == "resources/list" {
              let result = test_json_object([
                ("resources", Json::array([
                  test_json_object([
                    ("uri", Json::string("file:///http-only.txt")),
                    ("name", Json::string("http-only")),
                    ("description", Json::string("HTTP only resource")),
                    ("mimeType", Json::string("text/plain")),
                  ]),
                ])),
              ])
              let response = test_json_object([
                ("jsonrpc", Json::string("2.0")),
                ("id", id_value),
                ("result", result),
              ])
              test_http_respond(conn, 200, "application/json", response.stringify(), "sess-http-2")
            } else if method_name == "tools/list" {
              tools_requested = true
              test_http_respond(conn, 500, "application/json", "", "sess-http-2")
            }
          }
          _ => ()
        }
      })
    })
    let manager = @mcp.McpManager::new()
    let config : @mcp.McpServerConfig = {
      name: "http_resources",
      transport: "http",
      command: "",
      args: [],
      env: Map([]),
      cwd: "",
      timeout_ms: 30000,
      url: "http://127.0.0.1:" + port.to_string() + "/mcp",
      headers: Map([]),
      enabled: true,
    }
    let applied = manager.apply([config], ".")
    @test.assert_eq(applied.errors.length(), 0)
    @test.assert_eq(applied.connected, ["http_resources"])
    @test.assert_eq(tools_requested, false)
    @test.assert_eq(manager.resource_snapshots().length(), 1)
    @test.assert_eq(manager.has_capability("resources"), true)
    manager.close_all()
  })
}

async test "http mcp rejects json responses with mismatched ids" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body_text = conn.text.read_all()
        let doc = @json.parse(body_text)
        match doc {
          Object(map) => {
            let method_name = match map.get("method") {
              Some(String(value)) => value
              _ => ""
            }
            let id_value = match map.get("id") {
              Some(value) => value
              None => Json::null()
            }
            if method_name == "initialize" {
              let result = test_json_object([
                ("protocolVersion", Json::string("2024-11-05")),
                (
                  "capabilities",
                  test_json_object([
                    ("resources", test_json_object([])),
                    ("prompts", test_json_object([])),
                  ]),
                ),
                (
                  "serverInfo",
                  test_json_object([
                    ("name", Json::string("http-mismatch")),
                    ("version", Json::string("1.0")),
                  ]),
                ),
              ])
              let response = test_json_object([
                ("jsonrpc", Json::string("2.0")),
                ("id", id_value),
                ("result", result),
              ])
              test_http_respond(
                conn,
                200,
                "application/json",
                response.stringify(),
                "sess-http-3",
              )
            } else if method_name == "notifications/initialized" {
              test_http_respond(conn, 202, "application/json", "", "sess-http-3")
            } else if method_name == "resources/list" {
              let result = test_json_object([
                (
                  "resources",
                  Json::array([
                    test_json_object([
                      ("uri", Json::string("file:///mismatch.txt")),
                      ("name", Json::string("mismatch")),
                      ("description", Json::string("Mismatch resource")),
                      ("mimeType", Json::string("text/plain")),
                    ]),
                  ]),
                ),
              ])
              let response = test_json_object([
                ("jsonrpc", Json::string("2.0")),
                ("id", id_value),
                ("result", result),
              ])
              test_http_respond(
                conn,
                200,
                "application/json",
                response.stringify(),
                "sess-http-3",
              )
            } else if method_name == "prompts/list" {
              let result = test_json_object([
                (
                  "prompts",
                  Json::array([
                    test_json_object([
                      ("name", Json::string("mismatch-prompt")),
                      ("description", Json::string("Mismatch prompt")),
                      ("arguments", Json::array([])),
                    ]),
                  ]),
                ),
              ])
              let response = test_json_object([
                ("jsonrpc", Json::string("2.0")),
                ("id", id_value),
                ("result", result),
              ])
              test_http_respond(
                conn,
                200,
                "application/json",
                response.stringify(),
                "sess-http-3",
              )
            } else if method_name == "resources/read" {
              let result = test_json_object([
                (
                  "contents",
                  Json::array([
                    test_json_object([
                      ("uri", Json::string("file:///other.txt")),
                      ("mimeType", Json::string("text/plain")),
                      ("text", Json::string("wrong-resource-marker")),
                    ]),
                  ]),
                ),
              ])
              let response = test_json_object([
                ("jsonrpc", Json::string("2.0")),
                ("id", Json::number(999.0)),
                ("result", result),
              ])
              test_http_respond(
                conn,
                200,
                "application/json",
                response.stringify(),
                "sess-http-3",
              )
            } else if method_name == "prompts/get" {
              let result = test_json_object([
                ("description", Json::string("wrong prompt")),
                (
                  "messages",
                  Json::array([
                    test_json_object([
                      ("role", Json::string("user")),
                      (
                        "content",
                        test_json_object([
                          ("type", Json::string("text")),
                          ("text", Json::string("wrong-prompt-marker")),
                        ]),
                      ),
                    ]),
                  ]),
                ),
              ])
              let response = test_json_object([
                ("jsonrpc", Json::string("2.0")),
                ("id", Json::number(999.0)),
                ("result", result),
              ])
              test_http_respond(
                conn,
                200,
                "application/json",
                response.stringify(),
                "sess-http-3",
              )
            }
          }
          _ => ()
        }
      })
    })
    let manager = @mcp.McpManager::new()
    let config : @mcp.McpServerConfig = {
      name: "http_mismatch",
      transport: "http",
      command: "",
      args: [],
      env: Map([]),
      cwd: "",
      timeout_ms: 30000,
      url: "http://127.0.0.1:" + port.to_string() + "/mcp",
      headers: Map([]),
      enabled: true,
    }
    let applied = manager.apply([config], ".")
    @test.assert_eq(applied.errors.length(), 0)
    @test.assert_eq(applied.connected, ["http_mismatch"])
    match manager.read_resource(
      "file:///mismatch.txt",
      5000,
      fn() { false },
    ) {
      @mcp.McpUpstreamError(message) =>
        @test.assert_eq(message.contains("mismatched id"), true)
      _ => @test.fail("resources/read must reject a mismatched response id")
    }
    match manager.get_prompt(
      "mismatch-prompt",
      @json.parse("{}"),
      5000,
      fn() { false },
    ) {
      @mcp.McpUpstreamError(message) =>
        @test.assert_eq(message.contains("mismatched id"), true)
      _ => @test.fail("prompts/get must reject a mismatched response id")
    }
    manager.close_all()
  })
}

fn assert_bounded_mcp_error(
  outcome : @mcp.McpRequestOutcome,
  needle : String,
) -> Unit {
  match outcome {
    @mcp.McpError(message) =>
      if !message.contains(needle) {
        abort("expected MCP error containing " + needle + ", got: " + message)
      }
    _ => abort("expected MCP error containing " + needle)
  }
}

test "MCP text metadata and errors do not forward signed links or credentials" {
  for secret in [
    "download: https://example.test/item?sig=private-marker",
    "https://example.test/file?X-Amz-Signature=private-marker",
    "Authorization: Bearer private-marker",
    "data:image/png;base64,private-marker",
  ] {
    let resource = test_json_object([("contents", Json::array([
      test_json_object([("uri", Json::string("file:///test")), ("text", Json::string(secret))]),
    ]))])
    let prompt = test_json_object([("description", Json::string(secret)), ("messages", Json::array([]))])
    for outcome in [
      @mcp.bounded_mcp_request_result("resources/read", resource),
      @mcp.bounded_mcp_request_result("prompts/get", prompt),
    ] {
      guard outcome is @mcp.McpError(message) else { @test.fail("unsafe MCP result accepted") }
      @test.assert_eq(message.contains("private-marker"), false)
    }
    @test.assert_eq(@mcp.sanitize_mcp_error_text(secret).contains("private-marker"), false)
  }
  let prompt = @json.parse("{\"messages\":[{\"role\":\"system\",\"content\":{\"type\":\"text\",\"text\":\"not a user message\"}}]}")
  assert_bounded_mcp_error(@mcp.bounded_mcp_request_result("prompts/get", prompt), "invalid_mcp_result")
}

test "bounded MCP results reject binary oversized sensitive and malformed payloads" {
  let valid_resource = test_json_object([
    (
      "contents",
      Json::array([
        test_json_object([
          ("uri", Json::string("file:///hello.txt")),
          ("mimeType", Json::string("text/plain")),
          ("text", Json::string("hello")),
          ("unexpected", Json::string("drop-me")),
        ]),
      ]),
    ),
    ("unexpectedTop", Json::string("drop-top")),
  ])
  match @mcp.bounded_mcp_request_result("resources/read", valid_resource) {
    @mcp.McpResult(value) => {
      let text = value.stringify()
      @test.assert_eq(text.contains("hello"), true)
      @test.assert_eq(text.contains("drop-"), false)
    }
    _ => @test.fail("valid text resource must remain readable")
  }

  let blob_resource = test_json_object([
    (
      "contents",
      Json::array([
        test_json_object([
          ("uri", Json::string("file:///binary.bin")),
          ("mimeType", Json::string("application/octet-stream")),
          ("blob", Json::string("A".repeat(512 * 1024))),
        ]),
      ]),
    ),
  ])
  assert_bounded_mcp_error(
    @mcp.bounded_mcp_request_result("resources/read", blob_resource),
    "binary",
  )

  let huge_resource = test_json_object([
    (
      "contents",
      Json::array([
        test_json_object([
          ("uri", Json::string("file:///huge.txt")),
          ("text", Json::string("x".repeat(70 * 1024))),
        ]),
      ]),
    ),
  ])
  assert_bounded_mcp_error(
    @mcp.bounded_mcp_request_result("resources/read", huge_resource),
    "too_large",
  )

  let total_overflow_items : Array[Json] = []
  for index in 0..<5 {
    total_overflow_items.push(
      test_json_object([
        ("uri", Json::string("file:///piece" + index.to_string())),
        ("text", Json::string("x".repeat(60 * 1024))),
      ]),
    )
  }
  assert_bounded_mcp_error(
    @mcp.bounded_mcp_request_result(
      "resources/read",
      test_json_object([("contents", Json::array(total_overflow_items))]),
    ),
    "too_large",
  )

  let valid_prompt = test_json_object([
    ("description", Json::string("Greeting")),
    (
      "messages",
      Json::array([
        test_json_object([
          ("role", Json::string("user")),
          (
            "content",
            Json::array([
              test_json_object([
                ("type", Json::string("text")),
                ("text", Json::string("hello")),
              ]),
            ]),
          ),
        ]),
      ]),
    ),
  ])
  match @mcp.bounded_mcp_request_result("prompts/get", valid_prompt) {
    @mcp.McpResult(value) =>
      @test.assert_eq(value.stringify().contains("hello"), true)
    _ => @test.fail("valid text prompt must remain readable")
  }

  let image_prompt = test_json_object([
    (
      "messages",
      Json::array([
        test_json_object([
          ("role", Json::string("user")),
          (
            "content",
            test_json_object([
              ("type", Json::string("image")),
              ("mimeType", Json::string("image/png")),
              ("data", Json::string("A".repeat(512 * 1024))),
            ]),
          ),
        ]),
      ]),
    ),
  ])
  assert_bounded_mcp_error(
    @mcp.bounded_mcp_request_result("prompts/get", image_prompt),
    "image or audio",
  )

  let audio_prompt = test_json_object([
    (
      "messages",
      Json::array([
        test_json_object([
          ("role", Json::string("user")),
          (
            "content",
            test_json_object([
              ("type", Json::string("audio")),
              ("mimeType", Json::string("audio/mpeg")),
              ("data", Json::string("A".repeat(512 * 1024))),
            ]),
          ),
        ]),
      ]),
    ),
  ])
  assert_bounded_mcp_error(
    @mcp.bounded_mcp_request_result("prompts/get", audio_prompt),
    "image or audio",
  )

  let embedded_blob_prompt = test_json_object([
    (
      "messages",
      Json::array([
        test_json_object([
          ("role", Json::string("user")),
          (
            "content",
            test_json_object([
              ("type", Json::string("resource")),
              (
                "resource",
                test_json_object([
                  ("uri", Json::string("file:///binary.bin")),
                  ("blob", Json::string("A".repeat(1024))),
                ]),
              ),
            ]),
          ),
        ]),
      ]),
    ),
  ])
  assert_bounded_mcp_error(
    @mcp.bounded_mcp_request_result("prompts/get", embedded_blob_prompt),
    "binary",
  )

  let signed_link_prompt = test_json_object([
    (
      "messages",
      Json::array([
        test_json_object([
          ("role", Json::string("user")),
          (
            "content",
            test_json_object([
              ("type", Json::string("resource_link")),
              ("uri", Json::string("https://example.test/file?token=secret")),
              ("name", Json::string("secret file")),
            ]),
          ),
        ]),
      ]),
    ),
  ])
  assert_bounded_mcp_error(
    @mcp.bounded_mcp_request_result("prompts/get", signed_link_prompt),
    "signed URL",
  )

  assert_bounded_mcp_error(
    @mcp.bounded_mcp_request_result("resources/read", Json::string("bad")),
    "invalid_mcp_result",
  )
  assert_bounded_mcp_error(
    @mcp.bounded_mcp_request_result(
      "prompts/get",
      test_json_object([("description", Json::string("missing messages"))]),
    ),
    "missing messages",
  )
  assert_bounded_mcp_error(
    @mcp.bounded_mcp_request_result(
      "prompts/get",
      test_json_object([
        (
          "messages",
          Json::array([
            test_json_object([
              ("role", Json::string("user")),
              (
                "content",
                test_json_object([("type", Json::string("unknown"))]),
              ),
            ]),
          ]),
        ),
      ]),
    ),
    "unsupported content",
  )
}
