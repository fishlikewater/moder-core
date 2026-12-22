fn agent_fake_mcp_script() -> String {
  let lines : Array[String] = [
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
    "  const id = msg.id;",
    "  if (msg.method === 'initialize') {",
    "    send({ jsonrpc: '2.0', id: id, result: { protocolVersion: '2024-11-05', capabilities: { tools: {} }, serverInfo: { name: 'fake', version: '1.0' } } });",
    "  } else if (msg.method === 'notifications/initialized') {",
    "    initialized = true;",
    "  } else if (msg.method === 'tools/list') {",
    "    send({ jsonrpc: '2.0', id: id, result: { tools: [",
    "      { name: 'echo', description: 'Echo', inputSchema: { type: 'object', properties: { text: { type: 'string' } }, required: ['text'] } },",
    "      { name: 'fail', description: 'Fail', inputSchema: { type: 'object' } },",
    "      { name: 'slow', description: 'Slow', inputSchema: { type: 'object' }, timeoutMs: 120 },",
    "      { name: 'hang', description: 'Hang', inputSchema: { type: 'object' }, timeoutMs: 5000 }",
    "    ] } });",
    "  } else if (msg.method === 'tools/call') {",
    "    const name = msg.params.name;",
    "    const args = msg.params.arguments || {};",
    "    if (name === 'echo') {",
    "      send({ jsonrpc: '2.0', id: id, result: { content: [ { type: 'text', text: 'echo:' + String(args.text || '') } ], isError: false } });",
    "    } else if (name === 'fail') {",
    "      send({ jsonrpc: '2.0', id: id, result: { content: [ { type: 'text', text: 'mcp-fail' } ], isError: true } });",
    "    } else if (name === 'slow') {",
    "      setTimeout(() => send({ jsonrpc: '2.0', id: id, result: { content: [ { type: 'text', text: 'slow-done' } ] } }), 400);",
    "    } else if (name === 'hang') {",
    "      setTimeout(() => send({ jsonrpc: '2.0', id: id, result: { content: [ { type: 'text', text: 'hang-done' } ] } }), 5000);",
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

fn agent_test_json_object(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn agent_tool_call_delta(
  call_id : String,
  tool_name : String,
  arguments : String,
) -> String {
  let tool_call = agent_test_json_object([
    ("index", Json::number(0.0, repr="0")),
    ("id", Json::string(call_id)),
    (
      "function",
      agent_test_json_object([
        ("name", Json::string(tool_name)),
        ("arguments", Json::string(arguments)),
      ]),
    ),
  ])
  let delta = agent_test_json_object([
    ("choices", Json::array([
      agent_test_json_object([
        ("delta", agent_test_json_object([
          ("tool_calls", Json::array([tool_call])),
        ])),
      ]),
    ])),
  ])
  "data: " + delta.stringify() + "\n\n"
}

async test "run_turn filters and executes mcp tools end to end" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    let mut provider_requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body_text = conn.text.read_all()
        captured.push(@json.parse(body_text))
        provider_requests = provider_requests + 1
        conn.send_response(200, "OK")
        if provider_requests == 1 {
          conn.text.write(
            agent_tool_call_delta(
              "call_mcp",
              "mcp__fs__echo",
              "{\"text\":\"hi\"}",
            ),
          )
        } else if provider_requests == 2 {
          conn.text.write(
            agent_tool_call_delta("call_mcp_fail", "mcp__fs__fail", "{}"),
          )
        } else if provider_requests == 3 {
          conn.text.write(
            agent_tool_call_delta("call_mcp_slow", "mcp__fs__slow", "{}"),
          )
        } else {
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"MCP完成\"}}]}\n\n",
          )
        }
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-agent-mcp-root-")
    let workspace = @fs.tmpdir(prefix="moder-agent-mcp-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    let server = @protocol.Server::new("0.1.0", "win32", "x64", session_root, true)
    defer {
      @async.protect_from_cancel(async fn() {
        server.close_mcp()
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let script = @platform.path_join(workspace_norm, "fake_mcp.cjs")
    @fs.write_text(script, agent_fake_mcp_script())
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_mcp_agent\",\"root\":\"" +
      workspace_norm +
      "\"}}}",
    )
    let mcp_response = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"fs\",\"transport\":\"stdio\",\"command\":\"node\",\"args\":[\"" +
      script +
      "\"],\"env\":{},\"enabled\":true}]}}",
    )
    match mcp_response {
      Some(text) =>
        assert_eq(text.contains("\"connected\":[\"fs\"]"), true)
      None => fail("expected config/mcp/set response")
    }
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_mcp_agent\",\"sessionId\":\"sess_mcp_agent\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"background\",\"parentSessionId\":\"sess_parent\",\"toolPolicy\":{\"allowlist\":[\"mcp__fs__echo\",\"mcp__fs__fail\",\"mcp__fs__slow\"]}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_mcp_agent\",\"input\":{\"text\":\"调用 MCP 工具\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(job) => job
      None => fail("expected pending turn job")
    }
    @agent.run_turn(server, job)
    assert_eq(captured.length(), 4)
    match captured[0] {
      Object(map) =>
        match map.get("tools") {
          Some(Array(tools)) => {
            assert_eq(tools.length(), 3)
            let mut saw_echo = false
            let mut saw_fail = false
            let mut saw_slow = false
            for tool in tools {
              match tool {
                Object(tool_obj) =>
                  match tool_obj.get("function") {
                    Some(Object(func)) =>
                      match func.get("name") {
                        Some(String("mcp__fs__echo")) => saw_echo = true
                        Some(String("mcp__fs__fail")) => saw_fail = true
                        Some(String("mcp__fs__slow")) => saw_slow = true
                        _ => ()
                      }
                    _ => ()
                  }
                _ => ()
              }
            }
            assert_eq(saw_echo, true)
            assert_eq(saw_fail, true)
            assert_eq(saw_slow, true)
          }
          _ => fail("expected tools array")
        }
      _ => fail("expected provider request object")
    }
    let mut saw_started = false
    let mut saw_echo = false
    let mut saw_fail = false
    let mut saw_slow = false
    let mut saw_turn_completed = false
    for event in server.events("sess_mcp_agent") {
      if event.method_name == "tool/started" {
        match event.data {
          Object(map) => {
            let tool = match map.get("tool") {
              Some(String(value)) => value
              _ => ""
            }
            let source = match map.get("source") {
              Some(String(value)) => value
              _ => ""
            }
            if tool == "mcp__fs__echo" && source == "mcp" {
              saw_started = true
            }
          }
          _ => ()
        }
      } else if event.method_name == "tool/completed" {
        match event.data {
          Object(map) => {
            let call_id = match map.get("callId") {
              Some(String(value)) => value
              _ => ""
            }
            let ok = match map.get("ok") {
              Some(True) => true
              _ => false
            }
            let output = match map.get("output") {
              Some(String(value)) => value
              _ => ""
            }
            let error_code = match map.get("error") {
              Some(Object(error_map)) =>
                match error_map.get("code") {
                  Some(String(value)) => value
                  _ => ""
                }
              _ => ""
            }
            if call_id == "call_mcp" {
              saw_echo = true
              assert_eq(ok, true)
              assert_eq(output, "echo:hi")
            } else if call_id == "call_mcp_fail" {
              saw_fail = true
              assert_eq(ok, false)
              assert_eq(output, "mcp-fail")
              assert_eq(error_code, "mcp_tool_error")
            } else if call_id == "call_mcp_slow" {
              saw_slow = true
              assert_eq(ok, false)
              assert_eq(error_code, "timeout")
            }
          }
          _ => ()
        }
      } else if event.method_name == "turn/completed" {
        match event.data {
          Object(map) => {
            let is_end = match map.get("stopReason") {
              Some(String("end_turn")) => true
              _ => false
            }
            if is_end {
              saw_turn_completed = true
            }
          }
          _ => ()
        }
      }
    }
    assert_eq(saw_started, true)
    assert_eq(saw_echo, true)
    assert_eq(saw_fail, true)
    assert_eq(saw_slow, true)
    assert_eq(saw_turn_completed, true)
  })
}

async test "execute_tool_call maps mcp cancellation to cancelled event" {
  let session_root = @fs.tmpdir(prefix="moder-agent-mcp-cancel-root-")
  let workspace = @fs.tmpdir(prefix="moder-agent-mcp-cancel-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  let server = @protocol.Server::new("0.1.0", "win32", "x64", session_root, true)
  defer {
    @async.protect_from_cancel(async fn() {
      server.close_mcp()
      for path in [session_root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let script = @platform.path_join(workspace_norm, "fake_mcp.cjs")
  @fs.write_text(script, agent_fake_mcp_script())
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_mcp_cancel\",\"root\":\"" +
    workspace_norm +
    "\"}}}",
  )
  let mcp_response = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"fs\",\"transport\":\"stdio\",\"command\":\"node\",\"args\":[\"" +
    script +
    "\"],\"env\":{},\"enabled\":true}]}}",
  )
  match mcp_response {
    Some(text) => assert_eq(text.contains("\"connected\":[\"fs\"]"), true)
    None => fail("expected config/mcp/set response")
  }
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_mcp_cancel\",\"sessionId\":\"sess_mcp_cancel\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"background\",\"parentSessionId\":\"sess_parent\",\"toolPolicy\":{\"allowlist\":[\"mcp__fs__hang\"]}}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_mcp_cancel\",\"input\":{\"text\":\"取消 MCP 工具\"}}}",
  )
  let job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected pending turn job")
  }
  let start = @env.now()
  let is_cancelled = fn() { @env.now() - start > 80UL }
  let call : @model.ModelToolCall = {
    id: "call_cancel",
    name: "mcp__fs__hang",
    arguments: "{}",
  }
  @agent.execute_tool_call(server, job, call, [], is_cancelled)
  let elapsed = @env.now() - start
  assert_eq(elapsed < 2000UL, true)
  let mut saw_cancelled = false
  for event in server.events("sess_mcp_cancel") {
    if event.method_name == "tool/completed" {
      match event.data {
        Object(map) => {
          let call_id = match map.get("callId") {
            Some(String(value)) => value
            _ => ""
          }
          if call_id == "call_cancel" {
            saw_cancelled = true
            assert_eq(match map.get("ok") { Some(False) => true; _ => false }, true)
            match map.get("error") {
              Some(Object(error_map)) =>
                assert_eq(
                  match error_map.get("code") { Some(String("cancelled")) => true; _ => false },
                  true,
                )
              _ => fail("expected cancelled error object")
            }
          }
        }
        _ => ()
      }
    }
  }
  assert_eq(saw_cancelled, true)
}
