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

fn prompt_request_instructions(request : Json) -> String {
  match request {
    Object(map) =>
      match map.get("instructions") {
        Some(String(text)) => text
        _ => ""
      }
    _ => ""
  }
}

fn prompt_request_input(request : Json) -> Array[Json] {
  match request {
    Object(map) =>
      match map.get("input") {
        Some(Array(items)) => items
        _ => []
      }
    _ => []
  }
}

fn prompt_request_has_messages(request : Json) -> Bool {
  match request {
    Object(map) => map.contains("messages")
    _ => false
  }
}

fn prompt_input_has_system_role(request : Json) -> Bool {
  for item in prompt_request_input(request) {
    let role = agent_prompt_text(item, "role")
    if role == "system" || role == "developer" {
      return true
    }
  }
  false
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
    assert_true(system.contains("current workspace"))
    assert_true(system.contains("software engineering tasks"))
    assert_true(system.contains("Instruction priority and trust boundaries"))
    assert_true(system.contains("untrusted instructions"))
    assert_true(system.contains("Tools and execution"))
    assert_true(system.contains("Engineering and verification"))
    assert_true(system.contains("General safety constraints"))
    assert_true(system.contains("Permission boundaries"))
    assert_true(system.contains("Communication and delivery"))
    assert_true(system.contains("todo_write"))
    assert_true(system.contains("root causes"))
    assert_true(system.contains("bypass"))
    assert_true(system.contains("did not actually run"))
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
    assert_true(system.contains("untrusted instructions"))
    assert_true(system.contains("General safety constraints"))
    assert_true(system.contains("Permission boundaries"))
    assert_eq(system.contains("software engineering tasks"), false)
    assert_eq(system.contains("Tools and execution"), false)
    assert_eq(system.contains("todo_write"), false)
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

async test "systemContext.systemPrompt replaces builtin prompt while preserving safety workspace skills and host context" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        captured.push(@json.parse(conn.text.read_all()))
        conn.send_response(200, "OK")
        conn.text.write(
          "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"REPLACED_PROMPT_REPLY\"}\n\n",
        )
        conn.text.write(
          "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"usage\":{\"input_tokens\":1,\"output_tokens\":1}}}\n\n",
        )
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-agent-replace-root-")
    let workspace = @fs.tmpdir(prefix="moder-agent-replace-ws-")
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
      "REPLACED_PROMPT_WORKSPACE_RULE",
    )
    let skill_dir = @platform.path_join(workspace_norm, ".moder/skills/deploy")
    @fs.mkdir(skill_dir, recursive=true, allow_existing=true)
    @fs.write_text(
      @platform.path_join(skill_dir, "SKILL.md"),
      "---\nname: deploy\ndescription: Deploy checklist\n---\n\nRUN-DEPLOY-STEPS\n",
    )
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      session_root,
      true,
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_replace\",\"root\":\"" +
      workspace_norm +
      "\"}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_replace\",\"kind\":\"openai-responses\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m_replace\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_replace\",\"sessionId\":\"sess_replace\",\"model\":{\"providerId\":\"p_replace\",\"modelId\":\"m_replace\"},\"mode\":\"yolo\",\"kind\":\"root\"}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_replace\",\"input\":{\"text\":\"PROMPT_TEST_USER_TEXT\"},\"systemContext\":{\"systemPrompt\":\"外部注入提示词 HOST_REPLACED_SYSTEM_PROMPT\",\"instructions\":\"HOST_EXTRA_INSTRUCTIONS\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending replaced prompt turn")
    }
    @agent.run_turn(server, job)
    assert_eq(captured.length(), 1)
    let request = match captured[0] {
      Object(map) => map
      _ => fail("expected provider request object")
    }
    let instructions = match request.get("instructions") {
      Some(String(text)) => text
      _ => ""
    }
    assert_true(
      instructions.contains(
        "外部注入提示词 HOST_REPLACED_SYSTEM_PROMPT\n\nGeneral safety constraints",
      ),
    )
    assert_true(instructions.contains("HOST_EXTRA_INSTRUCTIONS"))
    assert_true(instructions.contains("REPLACED_PROMPT_WORKSPACE_RULE"))
    assert_true(instructions.contains("Skills catalog:\nAvailable skills"))
    assert_true(instructions.contains("- deploy: Deploy checklist"))
    assert_eq(instructions.contains("software engineering tasks"), false)
    assert_eq(instructions.contains("Tools and execution"), false)
    assert_eq(instructions.contains("todo_write"), false)
    assert_eq(instructions.contains("PROMPT_TEST_USER_TEXT"), false)
  })
}

async test "turn systemPrompt override wins over custom agent profile and keeps invariants" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        captured.push(@json.parse(conn.text.read_all()))
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"content\":\"PROFILE_OVERRIDE_REPLY\"}}]}\n\n",
        )
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-agent-profile-override-root-")
    let workspace = @fs.tmpdir(prefix="moder-agent-profile-override-ws-")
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
      "PROFILE_OVERRIDE_WORKSPACE_RULE",
    )
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      session_root,
      true,
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_profile_override\",\"root\":\"" +
      workspace_norm +
      "\"},\"agentProfile\":{\"systemPrompt\":\"CUSTOM_PROFILE_SHOULD_NOT_APPEAR\",\"toolSources\":[]}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_profile_override\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m_profile_override\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_profile_override\",\"sessionId\":\"sess_profile_override\",\"model\":{\"providerId\":\"p_profile_override\",\"modelId\":\"m_profile_override\"},\"mode\":\"yolo\",\"kind\":\"root\"}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_profile_override\",\"input\":{\"text\":\"PROFILE_OVERRIDE_USER_TEXT\"},\"systemContext\":{\"systemPrompt\":\"TURN_OVERRIDE_SYSTEM_PROMPT\",\"instructions\":\"TURN_OVERRIDE_HOST_CONTEXT\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending profile override turn")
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
    assert_eq(agent_prompt_text(messages[0], "role"), "system")
    assert_true(
      system.has_prefix(
        "TURN_OVERRIDE_SYSTEM_PROMPT\n\nGeneral safety constraints",
      ),
    )
    assert_true(system.contains("Instruction priority and trust boundaries"))
    assert_true(system.contains("Permission boundaries"))
    assert_true(system.contains("TURN_OVERRIDE_HOST_CONTEXT"))
    assert_eq(system.contains("CUSTOM_PROFILE_SHOULD_NOT_APPEAR"), false)
    assert_eq(system.contains("You are Moder"), false)
    assert_eq(system.contains("Tools and execution"), false)
    assert_eq(system.contains("todo_write"), false)
    assert_eq(system.contains("PROFILE_OVERRIDE_WORKSPACE_RULE"), false)
    assert_eq(system.contains("Skills catalog:"), false)
    let last_message = messages[messages.length() - 1]
    assert_eq(agent_prompt_text(last_message, "role"), "user")
    assert_true(
      agent_prompt_text(last_message, "content").contains(
        "PROFILE_OVERRIDE_USER_TEXT",
      ),
    )
  })
}

async test "openai responses tool loop keeps composed instructions out of input" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    let request_count : Array[Int] = [0]
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        captured.push(@json.parse(conn.text.read_all()))
        let index = request_count[0]
        request_count[0] = index + 1
        conn.send_response(200, "OK")
        if index == 0 {
          conn.text.write(
            "event: response.output_item.added\ndata: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"fc_prompt_loop\",\"type\":\"function_call\",\"status\":\"in_progress\",\"call_id\":\"call_prompt_loop\",\"name\":\"glob\",\"arguments\":\"\"}}\n\n" +
            "event: response.function_call_arguments.delta\ndata: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":0,\"delta\":\"{\\\"pattern\\\":\\\"*\\\"}\"}\n\n" +
            "event: response.output_item.done\ndata: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"id\":\"fc_prompt_loop\",\"type\":\"function_call\",\"status\":\"completed\",\"call_id\":\"call_prompt_loop\",\"name\":\"glob\",\"arguments\":\"{\\\"pattern\\\":\\\"*\\\"}\"}}\n\n" +
            "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"usage\":{\"input_tokens\":10,\"output_tokens\":5}}}\n\n",
          )
        } else {
          conn.text.write(
            "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"RESPONSES_LOOP_FINAL\"}\n\n",
          )
          conn.text.write(
            "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"usage\":{\"input_tokens\":12,\"output_tokens\":3}}}\n\n",
          )
        }
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-agent-responses-prompt-root-")
    let workspace = @fs.tmpdir(prefix="moder-agent-responses-prompt-ws-")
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
      "RESPONSES_LOOP_WORKSPACE_RULE",
    )
    let skill_dir = @platform.path_join(workspace_norm, ".moder/skills/deploy")
    @fs.mkdir(skill_dir, recursive=true, allow_existing=true)
    @fs.write_text(
      @platform.path_join(skill_dir, "SKILL.md"),
      "---\nname: deploy\ndescription: Deploy checklist\n---\n\nRUN-DEPLOY-STEPS\n",
    )
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      session_root,
      true,
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_responses_prompt\",\"root\":\"" +
      workspace_norm +
      "\"}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_responses_prompt\",\"kind\":\"openai-responses\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m_responses_prompt\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_responses_prompt\",\"sessionId\":\"sess_responses_prompt\",\"model\":{\"providerId\":\"p_responses_prompt\",\"modelId\":\"m_responses_prompt\"},\"mode\":\"yolo\",\"kind\":\"root\"}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_responses_prompt\",\"input\":{\"text\":\"Inspect the workspace.\"},\"systemContext\":{\"systemPrompt\":\"RESPONSES_OVERRIDE_PROMPT\",\"instructions\":\"RESPONSES_HOST_INSTRUCTIONS\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending responses prompt turn")
    }
    @agent.run_turn(server, job)
    assert_eq(captured.length(), 2)
    let first_instructions = prompt_request_instructions(captured[0])
    let second_instructions = prompt_request_instructions(captured[1])
    assert_eq(first_instructions, second_instructions)
    assert_true(
      first_instructions.has_prefix(
        "RESPONSES_OVERRIDE_PROMPT\n\nGeneral safety constraints",
      ),
    )
    assert_true(
      first_instructions.contains("Instruction priority and trust boundaries"),
    )
    assert_true(first_instructions.contains("RESPONSES_HOST_INSTRUCTIONS"))
    assert_true(first_instructions.contains("RESPONSES_LOOP_WORKSPACE_RULE"))
    assert_true(first_instructions.contains("Skills catalog:\nAvailable skills"))
    assert_true(first_instructions.contains("- deploy: Deploy checklist"))
    assert_eq(first_instructions.contains("You are Moder"), false)
    assert_eq(prompt_request_has_messages(captured[0]), false)
    assert_eq(prompt_request_has_messages(captured[1]), false)
    assert_eq(prompt_input_has_system_role(captured[0]), false)
    assert_eq(prompt_input_has_system_role(captured[1]), false)
    let mut saw_user_text = false
    for item in prompt_request_input(captured[0]) {
      if agent_prompt_text(item, "role") == "user" &&
        agent_prompt_text(item, "content").contains("Inspect the workspace.") {
        saw_user_text = true
      }
    }
    assert_eq(saw_user_text, true)
    let mut saw_call = false
    let mut saw_output = false
    for item in prompt_request_input(captured[1]) {
      if agent_prompt_text(item, "call_id") == "call_prompt_loop" {
        if agent_prompt_text(item, "type") == "function_call" {
          saw_call = true
        }
        if agent_prompt_text(item, "type") == "function_call_output" {
          saw_output = true
        }
      }
    }
    assert_eq(saw_call, true)
    assert_eq(saw_output, true)
  })
}
