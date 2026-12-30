test "tool policy matches wildcards and denylist takes precedence" {
  assert_eq(@agent.tool_policy_allows("read_file", [], []), true)
  assert_eq(@agent.tool_policy_allows("shell", [], []), true)
  assert_eq(@agent.tool_policy_allows("read_file", ["read_file"], []), true)
  assert_eq(@agent.tool_policy_allows("shell", ["read_file"], []), false)
  assert_eq(@agent.tool_policy_allows("anything", ["*"], []), true)
  assert_eq(@agent.tool_policy_allows("anything", [], ["*"]), false)
  assert_eq(
    @agent.tool_policy_allows("plugin__browser__open", ["plugin__browser__*"], []),
    true,
  )
  assert_eq(
    @agent.tool_policy_allows(
      "plugin__browser__open",
      ["plugin__browser__*"],
      ["plugin__browser__open"],
    ),
    false,
  )
  assert_eq(
    @agent.tool_policy_allows("plugin__browser__close", ["plugin__browser__*"], []),
    true,
  )
  let specs = [
    @json.parse("{\"name\":\"read_file\"}"),
    @json.parse("{\"name\":\"shell\"}"),
    @json.parse("{\"name\":\"plugin__browser__open\"}"),
  ]
  let filtered = @agent.filter_tool_specs_by_policy(
    specs,
    ["read_file", "plugin__browser__*"],
    ["plugin__browser__open"],
  )
  assert_eq(filtered.length(), 1)
  assert_eq(filtered[0].stringify().contains("read_file"), true)
}

async test "execute_tool_call blocks forbidden tools with permission_denied" {
  let root = @fs.tmpdir(prefix="moder-agent-policy-")
  let workspace = @fs.tmpdir(prefix="moder-agent-policy-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  @fs.write_text(@platform.path_join(workspace_norm, "note.txt"), "note-content")
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_pol\",\"root\":\"" +
    workspace_norm +
    "\"}}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_pol\",\"sessionId\":\"sess_policy_agent\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"subagent\",\"parentSessionId\":\"sess_parent\",\"toolPolicy\":{\"allowlist\":[\"read_file\"]}}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_policy_agent\",\"input\":{\"text\":\"策略测试\"}}}",
  )
  let job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected pending turn job")
  }
  let never_cancelled = fn() { false }
  let blocked : @model.ModelToolCall = {
    id: "call_blocked",
    name: "shell",
    arguments: "{\"command\":\"echo SHOULD_NOT_RUN\"}",
  }
  @agent.execute_tool_call(server, job, blocked, [], never_cancelled)
  let allowed : @model.ModelToolCall = {
    id: "call_allowed",
    name: "read_file",
    arguments: "{\"path\":\"note.txt\"}",
  }
  @agent.execute_tool_call(server, job, allowed, [], never_cancelled)
  let mut saw_blocked = false
  let mut saw_allowed = false
  for event in server.events("sess_policy_agent") {
    if event.method_name == "tool/completed" {
      match event.data {
        Object(map) => {
          let call_id = match map.get("callId") {
            Some(String(value)) => value
            _ => ""
          }
          if call_id == "call_blocked" {
            saw_blocked = true
            assert_eq(match map.get("ok") { Some(False) => true; _ => false }, true)
            match map.get("error") {
              Some(Object(error_map)) =>
                assert_eq(
                  match error_map.get("code") { Some(String("permission_denied")) => true; _ => false },
                  true,
                )
              _ => fail("expected blocked error object")
            }
            assert_eq(match map.get("output") { Some(String("")) => true; _ => false }, true)
          } else if call_id == "call_allowed" {
            saw_allowed = true
            assert_eq(match map.get("ok") { Some(True) => true; _ => false }, true)
            match map.get("output") {
              Some(String(value)) => assert_eq(value.contains("note-content"), true)
              _ => fail("expected allowed output")
            }
          }
        }
        _ => ()
      }
    }
  }
  assert_eq(saw_blocked, true)
  assert_eq(saw_allowed, true)
}

async test "run_turn injects workspace instructions and filters provider tools by policy" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body = conn.text.read_all()
        captured.push(@json.parse(body))
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"content\":\"完成\"}}]}\n\n",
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
      @platform.path_join(workspace_norm, "RULES.md"),
      "WORKSPACE-RULE-42",
    )
    let server = @protocol.Server::new("0.1.0", "win32", "x64", session_root, true)
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_prompt\",\"root\":\"" +
      workspace_norm +
      "\"}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"workspace/configure\",\"params\":{\"instructionsFiles\":[\"RULES.md\"]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_prompt\",\"sessionId\":\"sess_prompt\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"background\",\"parentSessionId\":\"sess_parent\",\"toolPolicy\":{\"allowlist\":[\"read_file\"]}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_prompt\",\"input\":{\"text\":\"检查提示和工具\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(job) => job
      None => fail("expected pending turn job")
    }
    @agent.run_turn(server, job)
    assert_eq(captured.length(), 1)
    let body = captured[0]
    match body {
      Object(map) => {
        match map.get("messages") {
          Some(Array(messages)) => {
            assert_eq(messages.length() > 0, true)
            match messages[0] {
              Object(system_msg) =>
                match system_msg.get("content") {
                  Some(String(content)) => {
                    assert_eq(content.contains("Workspace instructions:\nWORKSPACE-RULE-42"), true)
                  }
                  _ => fail("expected system message content")
                }
              _ => fail("expected system message object")
            }
          }
          _ => fail("expected messages array")
        }
        match map.get("tools") {
          Some(Array(tools)) => {
            assert_eq(tools.length(), 1)
            match tools[0] {
              Object(tool) =>
                match tool.get("function") {
                  Some(Object(func)) =>
                    assert_eq(
                      match func.get("name") { Some(String("read_file")) => true; _ => false },
                      true,
                    )
                  _ => fail("expected tool function")
                }
              _ => fail("expected tool object")
            }
          }
          _ => fail("expected tools array")
        }
      }
      _ => fail("expected provider request object")
    }
    assert_eq(@agent.tool_policy_allows("shell", ["read_file"], []), false)
  })
}

async test "execute_tool_call carries platform sandbox policy into shell tool" {
  let root = @fs.tmpdir(prefix="moder-agent-sandbox-root-")
  let workspace = @fs.tmpdir(prefix="moder-agent-sandbox-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_agent_sandbox\",\"root\":\"" +
    workspace_norm +
    "\"}}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_agent_sandbox\",\"sessionId\":\"sess_agent_sandbox\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_agent_sandbox\",\"input\":{\"text\":\"执行沙箱命令\"}}}",
  )
  let job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected pending turn job")
  }
  let policy : @permissions.ExecutionPolicy = {
    filesystem: "workspace",
    network: "deny",
    process: "restricted",
    environment: "stripped",
    sandbox: "platform",
    max_output_bytes: 4096,
    max_duration_ms: 15000,
    max_processes: 4,
  }
  assert_true(server.set_execution_policy(policy))
  let spec = @platform.resolve_sandbox_shell()
  let is_ps = spec.program.to_lower().contains("powershell") ||
    spec.program.to_lower().contains("pwsh")
  let command = if is_ps {
    "Set-Content -Path 'agent-sandbox.txt' -Value 'agent-sandbox-ok' -Encoding UTF8"
  } else {
    "printf 'agent-sandbox-ok' > agent-sandbox.txt"
  }
  let marker = @platform.path_join(workspace, "agent-sandbox.txt")
  let call : @model.ModelToolCall = {
    id: "call_agent_sandbox",
    name: "shell",
    arguments: "{\"command\":" + Json::string(command).stringify() + "}",
  }
  @agent.execute_tool_call(server, job, call, [], fn() { false })
  let mut saw_result = false
  for event in server.events("sess_agent_sandbox") {
    if event.method_name == "tool/completed" {
      match event.data {
        Object(map) => {
          let call_id = match map.get("callId") {
            Some(String(value)) => value
            _ => ""
          }
          if call_id == "call_agent_sandbox" {
            saw_result = true
            let ok = match map.get("ok") {
              Some(True) => true
              _ => false
            }
            if @platform.sandbox_available() {
              if !ok {
                fail("sandbox tool call failed: " + event.data.stringify())
              }
            } else {
              assert_false(ok)
              match map.get("error") {
                Some(Object(error_map)) =>
                  assert_eq(
                    match error_map.get("code") {
                      Some(String("sandbox_unavailable")) => true
                      _ => false
                    },
                    true,
                  )
                _ => fail("expected sandbox_unavailable error")
              }
            }
          }
        }
        _ => ()
      }
    }
  }
  assert_true(saw_result)
  if @platform.sandbox_available() {
    assert_true(@fs.read_text(@platform.to_os_path(marker)).contains("agent-sandbox-ok"))
  } else {
    assert_false(@fs.exists(@platform.to_os_path(marker)))
  }
}

async test "custom profile blocks disabled builtins before execution" {
  let root = @fs.tmpdir(prefix="moder-agent-source-policy-")
  let workspace = @fs.tmpdir(prefix="moder-agent-source-policy-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_source\",\"root\":\"" +
    workspace_norm +
    "\"},\"agentProfile\":{\"systemPrompt\":\"Business assistant\",\"toolSources\":[]}}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_source\",\"sessionId\":\"sess_source\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"root\"}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_source\",\"input\":{\"text\":\"Do not write a file\"}}}",
  )
  let job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected pending turn job")
  }
  let call : @model.ModelToolCall = {
    id: "call_disabled_builtin",
    name: "write_file",
    arguments: "{\"path\":\"should-not-exist.txt\",\"content\":\"unexpected\"}",
  }
  @agent.execute_tool_call(server, job, call, [], fn() { false })
  assert_eq(@fs.exists(@platform.path_join(workspace_norm, "should-not-exist.txt")), false)
  let mut saw_denied = false
  for event in server.events("sess_source") {
    if event.method_name == "tool/completed" {
      match event.data {
        Object(map) =>
          if (match map.get("callId") {
            Some(String("call_disabled_builtin")) => true
            _ => false
          }) {
            saw_denied = match map.get("error") {
              Some(Object(error)) =>
                match error.get("code") {
                  Some(String("permission_denied")) => true
                  _ => false
                }
              _ => false
            }
          }
        _ => ()
      }
    }
  }
  assert_eq(saw_denied, true)
}

async test "custom profile accepts only single-use allow decisions" {
  let root = @fs.tmpdir(prefix="moder-agent-single-approval-")
  let workspace = @fs.tmpdir(prefix="moder-agent-single-approval-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  let frames : Array[String] = []
  let sink : @protocol.FrameSink = async fn(frame : String) {
    @async.sleep(0)
    frames.push(frame)
  }
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let server = @protocol.Server::with_sink(
    "0.1.0",
    "win32",
    "x64",
    root,
    true,
    sink,
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_approval\",\"root\":\"" +
    workspace_norm +
    "\"},\"capabilities\":{\"hostInteractions\":true},\"agentProfile\":{\"systemPrompt\":\"Business assistant\",\"toolSources\":[\"builtin\"]}}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_approval\",\"sessionId\":\"sess_approval\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_approval\",\"input\":{\"text\":\"Write a report\"}}}",
  )
  let job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected pending approval turn")
  }
  let first_done = [false]
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, async fn() {
      @agent.execute_tool_call(
        server,
        job,
        { id: "call_persistent", name: "write_file", arguments: "{\"path\":\"persistent.txt\",\"content\":\"must not write\"}" },
        [],
        fn() { false },
      )
      first_done[0] = true
    })
    let mut ready = false
    let mut attempts = 0
    while !ready && attempts < 200 {
      for frame in frames {
        if frame.contains("host/interaction/request") && frame.contains("m-1") {
          ready = true
        }
      }
      if !ready {
        @async.sleep(10)
        attempts += 1
      }
    }
    assert_eq(ready, true)
    let _ = server.process_line(
      "{\"jsonrpc\":\"2.0\",\"id\":\"m-1\",\"result\":{\"decision\":\"allow_always\"}}",
    )
    let mut wait = 0
    while !first_done[0] && wait < 200 {
      @async.sleep(10)
      wait += 1
    }
  })
  assert_eq(first_done[0], true)
  assert_eq(@fs.exists(@platform.path_join(workspace_norm, "persistent.txt")), false)

  let second_done = [false]
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, async fn() {
      @agent.execute_tool_call(
        server,
        job,
        { id: "call_single", name: "write_file", arguments: "{\"path\":\"single.txt\",\"content\":\"explicit allow\"}" },
        [],
        fn() { false },
      )
      second_done[0] = true
    })
    let mut ready = false
    let mut attempts = 0
    while !ready && attempts < 200 {
      for frame in frames {
        if frame.contains("host/interaction/request") && frame.contains("m-2") {
          ready = true
        }
      }
      if !ready {
        @async.sleep(10)
        attempts += 1
      }
    }
    assert_eq(ready, true)
    let _ = server.process_line(
      "{\"jsonrpc\":\"2.0\",\"id\":\"m-2\",\"result\":{\"decision\":\"allow\"}}",
    )
    let mut wait = 0
    while !second_done[0] && wait < 200 {
      @async.sleep(10)
      wait += 1
    }
  })
  assert_eq(second_done[0], true)
  assert_eq(@fs.exists(@platform.path_join(workspace_norm, "single.txt")), true)

  let denied_done = [false]
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, async fn() {
      @agent.execute_tool_call(
        server,
        job,
        { id: "call_denied", name: "write_file", arguments: "{\"path\":\"denied.txt\",\"content\":\"must not write\"}" },
        [],
        fn() { false },
      )
      denied_done[0] = true
    })
    let mut ready = false
    let mut attempts = 0
    while !ready && attempts < 200 {
      for frame in frames {
        if frame.contains("host/interaction/request") && frame.contains("m-3") {
          ready = true
        }
      }
      if !ready {
        @async.sleep(10)
        attempts += 1
      }
    }
    assert_eq(ready, true)
    let _ = server.process_line(
      "{\"jsonrpc\":\"2.0\",\"id\":\"m-3\",\"result\":{\"decision\":\"deny\"}}",
    )
    let mut wait = 0
    while !denied_done[0] && wait < 200 {
      @async.sleep(10)
      wait += 1
    }
  })
  assert_eq(denied_done[0], true)
  assert_eq(@fs.exists(@platform.path_join(workspace_norm, "denied.txt")), false)

  let cancelled_done = [false]
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, async fn() {
      @agent.execute_tool_call(
        server,
        job,
        { id: "call_cancelled", name: "write_file", arguments: "{\"path\":\"cancelled.txt\",\"content\":\"must not write\"}" },
        [],
        fn() { false },
      )
      cancelled_done[0] = true
    })
    let mut ready = false
    let mut attempts = 0
    while !ready && attempts < 200 {
      for frame in frames {
        if frame.contains("host/interaction/request") && frame.contains("m-4") {
          ready = true
        }
      }
      if !ready {
        @async.sleep(10)
        attempts += 1
      }
    }
    assert_eq(ready, true)
    let _ = server.process_line(
      "{\"jsonrpc\":\"2.0\",\"id\":\"m-4\",\"result\":{\"decision\":\"cancelled\"}}",
    )
    let mut wait = 0
    while !cancelled_done[0] && wait < 200 {
      @async.sleep(10)
      wait += 1
    }
  })
  assert_eq(cancelled_done[0], true)
  assert_eq(@fs.exists(@platform.path_join(workspace_norm, "cancelled.txt")), false)
}

async test "custom profile denies approval without host interaction capability" {
  let root = @fs.tmpdir(prefix="moder-agent-no-interaction-")
  let workspace = @fs.tmpdir(prefix="moder-agent-no-interaction-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  let frames : Array[String] = []
  let sink : @protocol.FrameSink = async fn(frame : String) {
    @async.sleep(0)
    frames.push(frame)
  }
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let server = @protocol.Server::with_sink(
    "0.1.0",
    "win32",
    "x64",
    root,
    true,
    sink,
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_no_interaction\",\"root\":\"" +
    workspace_norm +
    "\"},\"agentProfile\":{\"systemPrompt\":\"Business assistant\",\"toolSources\":[\"builtin\"]}}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_no_interaction\",\"sessionId\":\"sess_no_interaction\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_no_interaction\",\"input\":{\"text\":\"Write a report\"}}}",
  )
  let job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected pending no-interaction turn")
  }
  @agent.execute_tool_call(
    server,
    job,
    { id: "call_no_interaction", name: "write_file", arguments: "{\"path\":\"no-interaction.txt\",\"content\":\"must not write\"}" },
    [],
    fn() { false },
  )
  assert_eq(@fs.exists(@platform.path_join(workspace_norm, "no-interaction.txt")), false)
  let mut requested_interaction = false
  for frame in frames {
    if frame.contains("host/interaction/request") {
      requested_interaction = true
    }
  }
  assert_eq(requested_interaction, false)
}

async test "custom profile fails closed when enabled tool sources collide" {
  let root = @fs.tmpdir(prefix="moder-agent-source-collision-")
  let workspace = @fs.tmpdir(prefix="moder-agent-source-collision-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_collision\",\"root\":\"" +
    workspace_norm +
    "\"},\"agentProfile\":{\"systemPrompt\":\"Business assistant\",\"toolSources\":[\"builtin\",\"host\"]}}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_collision\",\"sessionId\":\"sess_collision\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"root\"}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_collision\",\"input\":{\"text\":\"Do not use the colliding tool\"}}}",
  )
  let job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected pending collision turn")
  }
  let host_tools = [
    @json.parse(
      "{\"name\":\"write_file\",\"source\":\"business\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"content\":{\"type\":\"string\"}},\"required\":[\"path\",\"content\"]}}",
    ),
  ]
  let call : @model.ModelToolCall = {
    id: "call_source_collision",
    name: "write_file",
    arguments: "{\"path\":\"collision.txt\",\"content\":\"must not write\"}",
  }
  @agent.execute_tool_call(server, job, call, host_tools, fn() { false })
  assert_eq(@fs.exists(@platform.path_join(workspace_norm, "collision.txt")), false)
  let mut denied = false
  for event in server.events("sess_collision") {
    if event.method_name == "tool/completed" {
      match event.data {
        Object(map) =>
          if (match map.get("callId") {
            Some(String("call_source_collision")) => true
            _ => false
          }) {
            denied = match map.get("error") {
              Some(Object(error)) =>
                match error.get("code") {
                  Some(String("permission_denied")) => true
                  _ => false
                }
              _ => false
            }
          }
        _ => ()
      }
    }
  }
  assert_eq(denied, true)
}

fn tool_policy_event_string(event : @session.SessionEvent, key : String) -> String {
  match event.data {
    Object(map) =>
      match map.get(key) {
        Some(String(value)) => value
        _ => ""
      }
    _ => ""
  }
}

fn tool_policy_event_error_code(
  server : @protocol.Server,
  session_id : String,
  call_id : String,
) -> String {
  let mut found = ""
  for event in server.events(session_id) {
    if event.method_name == "tool/completed" &&
      tool_policy_event_string(event, "callId") == call_id {
      match event.data {
        Object(map) =>
          match map.get("error") {
            Some(Object(error)) =>
              match error.get("code") {
                Some(String(value)) => found = value
                _ => ()
              }
            _ => ()
          }
        _ => ()
      }
    }
  }
  found
}

async test "execute_tool_call enforces ordinary shell policy for foreground and background" {
  let root = @fs.tmpdir(prefix="moder-agent-shell-limits-root-")
  let workspace = @fs.tmpdir(prefix="moder-agent-shell-limits-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_agent_limits\",\"root\":\"" +
    workspace_norm +
    "\"}}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"maxDurationMs\":450,\"maxOutputBytes\":256}}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_agent_limits\",\"sessionId\":\"sess_agent_limits\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_agent_limits\",\"input\":{\"text\":\"检查 shell 限制\"}}}",
  )
  let job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected pending limit turn job")
  }
  let spec = @platform.resolve_shell()
  let lower = spec.program.to_lower()
  let is_ps = lower.contains("powershell") || lower.contains("pwsh")
  let sleep_command = if is_ps { "Start-Sleep -Seconds 5" } else { "sleep 5" }
  let foreground_args = "{\"command\":" +
    Json::string(sleep_command).stringify() +
    ",\"timeoutMs\":60000}"
  let foreground : @model.ModelToolCall = {
    id: "call_shell_policy_foreground",
    name: "shell",
    arguments: foreground_args,
  }
  @agent.execute_tool_call(server, job, foreground, [], fn() { false })
  assert_eq(
    tool_policy_event_error_code(
      server,
      "sess_agent_limits",
      "call_shell_policy_foreground",
    ),
    "timeout",
  )

  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"maxDurationMs\":5000}}}",
  )
  let background_args = "{\"command\":" +
    Json::string(sleep_command).stringify() +
    ",\"background\":true,\"timeoutMs\":250}"
  let background : @model.ModelToolCall = {
    id: "call_shell_policy_background",
    name: "shell",
    arguments: background_args,
  }
  @agent.execute_tool_call(server, job, background, [], fn() { false })
  let mut attempts = 0
  let mut timed_out = false
  while attempts < 200 && !timed_out {
    server.poll_background_jobs()
    for event in server.events("sess_agent_limits") {
      if event.method_name == "background/updated" &&
        tool_policy_event_string(event, "status") == "failed" &&
        tool_policy_event_string(event, "error").has_prefix("timeout:") {
        timed_out = true
      }
    }
    if !timed_out {
      @async.sleep(15)
      attempts += 1
    }
  }
  assert_true(timed_out)
}
