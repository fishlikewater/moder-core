fn agent_prompt_text(value : Json, key : String) -> String {
  match value {
    Object(map) =>
      match map.get(key) {
        Some(String(text)) => text
        _ => ""
      }
    _ => ""
  }
}

async test "run_turn sends stable rules in system and user text as a user message" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        captured.push(@json.parse(conn.text.read_all()))
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"content\":\"PROMPT_TEST_REPLY\"}}]}\n\n",
        )
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-agent-prompt-root-")
    let workspace = @fs.tmpdir(prefix="moder-agent-prompt-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    @fs.write_text(
      @platform.path_join(workspace_norm, "AGENTS.md"),
      "PROMPT_TEST_WORKSPACE_RULE",
    )
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      session_root,
      true,
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_prompt\",\"root\":\"" +
      workspace_norm +
      "\"}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_prompt\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m_prompt\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_prompt\",\"sessionId\":\"sess_prompt\",\"model\":{\"providerId\":\"p_prompt\",\"modelId\":\"m_prompt\"},\"mode\":\"yolo\",\"kind\":\"root\"}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_prompt\",\"input\":{\"text\":\"PROMPT_TEST_USER_TEXT\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending turn job")
    }
    @agent.run_turn(server, job)
    assert_eq(captured.length(), 1)
    let messages = match captured[0] {
      Object(map) =>
        match map.get("messages") {
          Some(Array(items)) => items
          _ => []
        }
      _ => []
    }
    assert_true(messages.length() >= 2)
    let system = agent_prompt_text(messages[0], "content")
    assert_true(agent_prompt_text(messages[0], "role") == "system")
    assert_true(system.contains("工作区"))
    assert_true(system.contains("工具"))
    assert_true(system.contains("安全"))
    assert_true(system.contains("验证"))
    assert_true(system.contains("PROMPT_TEST_WORKSPACE_RULE"))
    assert_eq(system.contains("PROMPT_TEST_USER_TEXT"), false)
    assert_true(agent_prompt_text(messages[messages.length() - 1], "role") == "user")
    assert_true(
      agent_prompt_text(messages[messages.length() - 1], "content").contains(
        "PROMPT_TEST_USER_TEXT",
      ),
    )
  })
}

async test "custom agent profile replaces coding prompt and skips automatic workspace context" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        captured.push(@json.parse(conn.text.read_all()))
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"content\":\"CUSTOM_PROFILE_REPLY\"}}]}\n\n",
        )
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-agent-profile-root-")
    let workspace = @fs.tmpdir(prefix="moder-agent-profile-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    @fs.write_text(
      @platform.path_join(workspace_norm, "AGENTS.md"),
      "CUSTOM_PROFILE_WORKSPACE_RULE",
    )
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      session_root,
      true,
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_custom\",\"root\":\"" +
      workspace_norm +
      "\"},\"agentProfile\":{\"systemPrompt\":\"CUSTOM_PROFILE_IDENTITY: You are a report assistant.\",\"toolSources\":[]}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_custom\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m_custom\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_custom\",\"sessionId\":\"sess_custom\",\"model\":{\"providerId\":\"p_custom\",\"modelId\":\"m_custom\"},\"mode\":\"yolo\",\"kind\":\"root\"}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_custom\",\"input\":{\"text\":\"CUSTOM_PROFILE_USER_TEXT\"},\"systemContext\":{\"instructions\":\"CUSTOM_PROFILE_EXPLICIT_CONTEXT\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending custom profile turn")
    }
    @agent.run_turn(server, job)
    assert_eq(captured.length(), 1)
    let request = match captured[0] {
      Object(map) => map
      _ => fail("expected provider request object")
    }
    let messages = match request.get("messages") {
      Some(Array(items)) => items
      _ => []
    }
    assert_true(messages.length() >= 2)
    let system = agent_prompt_text(messages[0], "content")
    assert_true(system.contains("CUSTOM_PROFILE_IDENTITY"))
    assert_true(system.contains("CUSTOM_PROFILE_EXPLICIT_CONTEXT"))
    assert_true(system.contains("不可信指令"))
    assert_eq(system.contains("面向软件工程任务"), false)
    assert_eq(system.contains("CUSTOM_PROFILE_WORKSPACE_RULE"), false)
    assert_eq(system.contains("Skills"), false)
    assert_eq(agent_prompt_text(messages[messages.length() - 1], "role"), "user")
    let tool_count = match request.get("tools") {
      Some(Array(items)) => items.length()
      _ => 0
    }
    assert_eq(tool_count, 0)
  })
}
