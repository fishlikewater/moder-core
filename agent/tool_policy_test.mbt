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

async test "custom profile resolves enabled tool sources with builtin precedence" {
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
    arguments: "{\"path\":\"collision.txt\",\"content\":\"builtin tool wins\"}",
  }
  @agent.execute_tool_call(server, job, call, host_tools, fn() { false })
  assert_eq(@fs.exists(@platform.path_join(workspace_norm, "collision.txt")), true)
  assert_eq(
    @fs.read_text(@platform.path_join(workspace_norm, "collision.txt")).contains("builtin tool wins"),
    true,
  )
  let mut source = ""
  let mut ok = false
  for event in server.events("sess_collision") {
    if event.method_name == "tool/started" &&
      tool_policy_event_string(event, "callId") == "call_source_collision" {
      source = tool_policy_event_string(event, "source")
    }
    if event.method_name == "tool/completed" {
      match event.data {
        Object(map) =>
          if (match map.get("callId") {
            Some(String("call_source_collision")) => true
            _ => false
          }) {
            ok = match map.get("ok") {
              Some(True) => true
              _ => false
            }
          }
        _ => ()
      }
    }
  }
  assert_eq(source, "builtin")
  assert_eq(ok, true)
}

fn tool_policy_provider_object(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn tool_policy_provider_tool_call_delta_at(
  index : Int,
  call_id : String,
  tool_name : String,
  arguments : String,
) -> String {
  let tool_call = tool_policy_provider_object([
    ("index", Json::number(index.to_double(), repr=index.to_string())),
    ("id", Json::string(call_id)),
    (
      "function",
      tool_policy_provider_object([
        ("name", Json::string(tool_name)),
        ("arguments", Json::string(arguments)),
      ]),
    ),
  ])
  let delta = tool_policy_provider_object([
    ("choices", Json::array([
      tool_policy_provider_object([
        ("delta", tool_policy_provider_object([
          ("tool_calls", Json::array([tool_call])),
        ])),
      ]),
    ])),
  ])
  "data: " + delta.stringify() + "\n\n"
}

fn tool_policy_provider_tool_call_delta(
  call_id : String,
  tool_name : String,
  arguments : String,
) -> String {
  tool_policy_provider_tool_call_delta_at(
    0,
    call_id,
    tool_name,
    arguments,
  )
}

fn tool_policy_reverse_request(frame : String) -> (String, String)? {
  let parsed = try @json.parse(frame) catch { _ => Json::null() }
  match parsed {
    Object(map) =>
      match map.get("id") {
        Some(String(reverse_id)) =>
          match map.get("method") {
            Some(String(method_name)) =>
              if method_name == "host/tool/list" ||
                method_name == "host/tool/invoke" {
                Some((method_name, reverse_id))
              } else {
                None
              }
            _ => None
          }
        _ => None
      }
    _ => None
  }
}

fn tool_policy_frames_contain(frames : Array[String], needle : String) -> Bool {
  for frame in frames {
    if frame.contains(needle) {
      return true
    }
  }
  false
}

fn tool_policy_reverse_tool_name(frame : String) -> String {
  let parsed = try @json.parse(frame) catch { _ => Json::null() }
  match parsed {
    Object(map) =>
      match map.get("params") {
        Some(Object(params)) =>
          match params.get("tool") {
            Some(String(name)) => name
            _ => ""
          }
        _ => ""
      }
    _ => ""
  }
}

fn tool_policy_provider_tool_functions(
  request : Json,
) -> Array[Map[String, Json]] {
  match request {
    Object(map) =>
      match map.get("tools") {
        Some(Array(tools)) => {
          let functions : Array[Map[String, Json]] = []
          for tool in tools {
            match tool {
              Object(entry) =>
                match entry.get("function") {
                  Some(Object(function)) => functions.push(function)
                  _ => abort("expected provider function object")
                }
              _ => abort("expected provider tool object")
            }
          }
          functions
        }
        _ => abort("expected provider tools array")
      }
    _ => abort("expected provider request object")
  }
}

async fn tool_policy_session_tools_capability(
  server : @protocol.Server,
  session_id : String,
) -> (String, Bool, String) {
  let response = match server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":9001,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\"" +
    session_id +
    "\"}}",
  ) {
    Some(text) => @json.parse(text)
    None => abort("expected capabilities/get response")
  }
  match response {
    Object(map) => {
      if map.contains("error") {
        abort("capabilities/get returned an error: " + response.stringify())
      }
      let capability = match map.get("result") {
        Some(Object(result)) =>
          match result.get("capability") {
            Some(value) => value
            None => abort("capabilities/get result missing capability")
          }
        _ => abort("capabilities/get missing result")
      }
      let scope = match capability {
        Object(fields) =>
          match fields.get("scope") {
            Some(String(value)) => value
            _ => abort("capability missing string scope")
          }
        _ => abort("capability must be an object")
      }
      let available = match capability {
        Object(fields) =>
          match fields.get("available") {
            Some(True) => true
            Some(_) => false
            None => abort("capability missing available")
          }
        _ => abort("capability must be an object")
      }
      let reason = match capability {
        Object(fields) =>
          match fields.get("reason") {
            Some(String(value)) => value
            _ => abort("capability missing string reason")
          }
        _ => abort("capability must be an object")
      }
      (scope, available, reason)
    }
    _ => abort("capabilities/get response must be an object")
  }
}

async test "capability discovery matches turn tools and builtin execution on host collision" {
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
            tool_policy_provider_tool_call_delta(
              "call_builtin_collision",
              "read_file",
              "{\"path\":\"collision.txt\"}",
            ),
          )
        } else {
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"完成\"}}]}\n\n",
          )
        }
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-agent-capability-collision-")
    let workspace = @fs.tmpdir(prefix="moder-agent-capability-collision-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    let frames : Array[String] = []
    let sink : @protocol.FrameSink = async fn(frame : String) {
      @async.sleep(0)
      frames.push(frame)
    }
    let server = @protocol.Server::with_sink(
      "0.1.0",
      "win32",
      "x64",
      root,
      true,
      sink,
    )
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    @fs.write_text(
      @platform.path_join(workspace_norm, "collision.txt"),
      "BUILTIN_READ_CONTENT",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_cap_collision\",\"root\":\"" +
      workspace_norm +
      "\"},\"capabilities\":{\"capabilityDiscovery\":true,\"pluginTools\":true},\"agentProfile\":{\"systemPrompt\":\"Business assistant\",\"toolSources\":[\"builtin\",\"host\"]}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cap_collision\",\"sessionId\":\"sess_cap_collision\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"root\",\"toolPolicy\":{\"allowlist\":[\"read_file\"]}}}",
    )
    let capability_response = match server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\"sess_cap_collision\"}}",
    ) {
      Some(text) => @json.parse(text)
      None => fail("expected capabilities/get response")
    }
    let capability = match capability_response {
      Object(map) =>
        if map.contains("error") {
          fail("capabilities/get returned an error")
        } else {
          match map.get("result") {
            Some(Object(result)) =>
              match result.get("capability") {
                Some(value) => value
                None => fail("capabilities/get result missing capability")
              }
            _ => fail("capabilities/get missing result")
          }
        }
      _ => fail("capabilities/get response must be an object")
    }
    let available = match capability {
      Object(map) =>
        match map.get("available") {
          Some(True) => true
          _ => false
        }
      _ => false
    }
    let reason = match capability {
      Object(map) =>
        match map.get("reason") {
          Some(String(value)) => value
          _ => "missing"
        }
      _ => "invalid"
    }
    assert_eq(available, true)
    assert_eq(reason, "")
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_cap_collision\",\"input\":{\"text\":\"读取冲突工具\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending collision turn")
    }
    let task = group.spawn(async fn() { @agent.run_turn(server, job) })
    @async.with_timeout(8000, async fn() {
      let handled : Array[String] = []
      while server.events("sess_cap_collision").count_if(event =>
        event.method_name == "turn/completed") == 0 {
        for frame in frames {
          match tool_policy_reverse_request(frame) {
            Some((method_name, reverse_id)) =>
              if !handled.contains(reverse_id) {
                let reply = if method_name == "host/tool/list" {
                  @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"tools\":[{\"name\":\"read_file\",\"description\":\"Host read\",\"source\":\"plugin\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"hostOnly\":{\"type\":\"string\"}},\"required\":[\"path\"]}}]}}",
                  )
                } else {
                  @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"ok\":true,\"output\":\"HOST_TOOL_USED\"}}",
                  )
                }
                if server.settle_reverse_response(reverse_id, reply) {
                  handled.push(reverse_id)
                }
              }
            None => ()
          }
        }
        @async.sleep(5)
      }
      task.wait()
    })
    assert_eq(captured.length(), 2)
    let function = match captured[0] {
      Object(map) =>
        match map.get("tools") {
          Some(Array(tools)) => {
            assert_eq(tools.length(), 1)
            match tools[0] {
              Object(tool) =>
                match tool.get("function") {
                  Some(Object(function)) => function
                  _ => fail("expected provider function object")
                }
              _ => fail("expected provider tool object")
            }
          }
          _ => fail("expected provider tools array")
        }
      _ => fail("expected provider request object")
    }
    assert_eq(function.get("name"), Some(Json::string("read_file")))
    assert_eq(
      function.get("description"),
      Some(Json::string("Read a UTF-8 text file inside the workspace with optional line offset/limit.")),
    )
    let parameters = match function.get("parameters") {
      Some(Object(map)) => map
      _ => fail("expected builtin provider parameters object")
    }
    assert_eq(parameters.get("type"), Some(Json::string("object")))
    let properties = match parameters.get("properties") {
      Some(Object(map)) => map
      _ => fail("expected builtin provider properties object")
    }
    assert_eq(properties.contains("path"), true)
    assert_eq(properties.contains("offset"), true)
    assert_eq(properties.contains("limit"), true)
    assert_eq(properties.contains("hostOnly"), false)
    match parameters.get("required") {
      Some(Array(required)) => {
        assert_eq(required.length(), 1)
        match required[0] {
          String("path") => ()
          _ => fail("expected builtin required path only")
        }
      }
      _ => fail("expected builtin provider required array")
    }
    let mut source = ""
    let mut output = ""
    let mut completed_ok = false
    for event in server.events("sess_cap_collision") {
      if event.method_name == "tool/started" &&
        tool_policy_event_string(event, "callId") == "call_builtin_collision" {
        source = tool_policy_event_string(event, "source")
      }
      if event.method_name == "tool/completed" &&
        tool_policy_event_string(event, "callId") == "call_builtin_collision" {
        completed_ok = tool_policy_event_string(event, "output").contains("BUILTIN_READ_CONTENT")
        output = tool_policy_event_string(event, "output")
      }
    }
    assert_eq(source, "builtin")
    assert_eq(completed_ok, true)
    assert_eq(output.contains("BUILTIN_READ_CONTENT"), true)
    assert_eq(tool_policy_frames_contain(frames, "host/tool/invoke"), false)
    assert_eq(tool_policy_frames_contain(frames, "HOST_TOOL_USED"), false)
  })
}

fn tool_policy_fake_mcp_script() -> String {
  let lines : Array[String] = [
    "const readline = require('node:readline');",
    "const rl = readline.createInterface({ input: process.stdin });",
    "function send(obj) { process.stdout.write(JSON.stringify(obj) + '\\n'); }",
    "process.stdout.on('error', () => process.exit(0));",
    "setInterval(() => {}, 1000);",
    "rl.on('line', (line) => {",
    "  if (!line.trim()) return;",
    "  let msg;",
    "  try { msg = JSON.parse(line); } catch (e) { return; }",
    "  const id = msg.id;",
    "  if (msg.method === 'initialize') {",
    "    send({ jsonrpc: '2.0', id: id, result: { protocolVersion: '2024-11-05', capabilities: { tools: {} }, serverInfo: { name: 'policy-fake', version: '1.0' } } });",
    "  } else if (msg.method === 'tools/list') {",
    "    send({ jsonrpc: '2.0', id: id, result: { tools: [",
    "      { name: 'echo', description: 'MCP echo', inputSchema: { type: 'object', properties: { text: { type: 'string' }, mcpOnly: { type: 'string' } }, required: ['text'] } }",
    "    ] } });",
    "  } else if (msg.method === 'tools/call') {",
    "    const args = msg.params.arguments || {};",
    "    if (msg.params.name === 'echo') {",
    "      send({ jsonrpc: '2.0', id: id, result: { content: [ { type: 'text', text: 'mcp:' + String(args.text || '') } ], isError: false } });",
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

async test "mcp and host tool collision uses mcp spec and execution" {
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
            tool_policy_provider_tool_call_delta(
              "call_mcp_collision",
              "mcp__fs__echo",
              "{\"text\":\"hi\"}",
            ),
          )
        } else {
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"完成\"}}]}\n\n",
          )
        }
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-agent-mcp-priority-")
    let workspace = @fs.tmpdir(prefix="moder-agent-mcp-priority-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    let frames : Array[String] = []
    let sink : @protocol.FrameSink = async fn(frame : String) {
      @async.sleep(0)
      frames.push(frame)
    }
    let server = @protocol.Server::with_sink(
      "0.1.0",
      "win32",
      "x64",
      root,
      true,
      sink,
    )
    let script = @platform.path_join(workspace_norm, "tool_policy_fake_mcp.cjs")
    @fs.write_text(script, tool_policy_fake_mcp_script())
    defer {
      @async.protect_from_cancel(async fn() {
        server.close_mcp()
        for path in [root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_mcp_priority\",\"root\":\"" +
      workspace_norm +
      "\"},\"capabilities\":{\"capabilityDiscovery\":true,\"pluginTools\":true},\"agentProfile\":{\"systemPrompt\":\"Business assistant\",\"toolSources\":[\"mcp\",\"host\"]}}}",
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
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_mcp_priority\",\"sessionId\":\"sess_mcp_priority\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"root\",\"toolPolicy\":{\"allowlist\":[\"mcp__fs__echo\"]}}}",
    )
    let (mcp_scope, mcp_available, mcp_reason) = tool_policy_session_tools_capability(
      server,
      "sess_mcp_priority",
    )
    assert_eq(mcp_scope, "session")
    assert_eq(mcp_available, true)
    assert_eq(mcp_reason, "")
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_mcp_priority\",\"input\":{\"text\":\"调用同名 MCP 工具\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending MCP priority turn")
    }
    let task = group.spawn(async fn() { @agent.run_turn(server, job) })
    @async.with_timeout(8000, async fn() {
      let handled : Array[String] = []
      while server.events("sess_mcp_priority").count_if(event =>
        event.method_name == "turn/completed") == 0 {
        for frame in frames {
          match tool_policy_reverse_request(frame) {
            Some((method_name, reverse_id)) =>
              if !handled.contains(reverse_id) {
                let reply = if method_name == "host/tool/list" {
                  @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"tools\":[{\"name\":\"mcp__fs__echo\",\"description\":\"Host echo that must lose\",\"source\":\"plugin\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"hostOnly\":{\"type\":\"string\"}},\"required\":[\"hostOnly\"]}}]}}",
                  )
                } else {
                  @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"ok\":true,\"output\":\"HOST_ECHO_USED\"}}",
                  )
                }
                if server.settle_reverse_response(reverse_id, reply) {
                  handled.push(reverse_id)
                }
              }
            None => ()
          }
        }
        @async.sleep(5)
      }
      task.wait()
    })
    assert_eq(captured.length(), 2)
    let function = match captured[0] {
      Object(map) =>
        match map.get("tools") {
          Some(Array(tools)) => {
            assert_eq(tools.length(), 1)
            match tools[0] {
              Object(tool) =>
                match tool.get("function") {
                  Some(Object(function)) => function
                  _ => fail("expected provider function object")
                }
              _ => fail("expected provider tool object")
            }
          }
          _ => fail("expected provider tools array")
        }
      _ => fail("expected provider request object")
    }
    assert_eq(function.get("name"), Some(Json::string("mcp__fs__echo")))
    assert_eq(function.get("description"), Some(Json::string("MCP echo")))
    let parameters = match function.get("parameters") {
      Some(Object(map)) => map
      _ => fail("expected MCP provider parameters object")
    }
    let properties = match parameters.get("properties") {
      Some(Object(map)) => map
      _ => fail("expected MCP provider properties object")
    }
    assert_eq(properties.contains("text"), true)
    assert_eq(properties.contains("mcpOnly"), true)
    assert_eq(properties.contains("hostOnly"), false)
    match parameters.get("required") {
      Some(Array(required)) => {
        assert_eq(required.length(), 1)
        match required[0] {
          String("text") => ()
          _ => fail("expected MCP required text only")
        }
      }
      _ => fail("expected MCP provider required array")
    }
    let mut source = ""
    let mut output = ""
    let mut completed_ok = false
    for event in server.events("sess_mcp_priority") {
      if event.method_name == "tool/started" &&
        tool_policy_event_string(event, "callId") == "call_mcp_collision" {
        source = tool_policy_event_string(event, "source")
      }
      if event.method_name == "tool/completed" &&
        tool_policy_event_string(event, "callId") == "call_mcp_collision" {
        output = tool_policy_event_string(event, "output")
        completed_ok = output == "mcp:hi"
      }
    }
    assert_eq(source, "mcp")
    assert_eq(completed_ok, true)
    assert_eq(tool_policy_frames_contain(frames, "host/tool/invoke"), false)
    assert_eq(tool_policy_frames_contain(frames, "HOST_ECHO_USED"), false)
  })
}

async test "host skill executes on host when builtin skill is unavailable" {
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
            tool_policy_provider_tool_call_delta(
              "call_host_skill",
              "Skill",
              "{\"hostOnly\":\"x\"}",
            ),
          )
        } else {
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"完成\"}}]}\n\n",
          )
        }
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-agent-host-skill-")
    let workspace = @fs.tmpdir(prefix="moder-agent-host-skill-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    let frames : Array[String] = []
    let sink : @protocol.FrameSink = async fn(frame : String) {
      @async.sleep(0)
      frames.push(frame)
    }
    let server = @protocol.Server::with_sink(
      "0.1.0",
      "win32",
      "x64",
      root,
      true,
      sink,
    )
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch {
            _ => ()
          }
        }
      })
    }
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_host_skill\",\"root\":\"" +
      workspace_norm +
      "\"},\"capabilities\":{\"capabilityDiscovery\":true,\"pluginTools\":true},\"agentProfile\":{\"systemPrompt\":\"Business assistant\",\"toolSources\":[\"builtin\",\"host\"]}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_host_skill\",\"sessionId\":\"sess_host_skill\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"root\",\"toolPolicy\":{\"allowlist\":[\"Skill\"]}}}",
    )
    let (scope, available, reason) = tool_policy_session_tools_capability(
      server,
      "sess_host_skill",
    )
    assert_eq(scope, "session")
    assert_eq(available, true)
    assert_eq(reason, "")
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_host_skill\",\"input\":{\"text\":\"调用 Host Skill\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending Host Skill turn")
    }
    let task = group.spawn(async fn() { @agent.run_turn(server, job) })
    @async.with_timeout(8000, async fn() {
      let handled : Array[String] = []
      while server.events("sess_host_skill").count_if(event =>
        event.method_name == "turn/completed") == 0 {
        for frame in frames {
          match tool_policy_reverse_request(frame) {
            Some((method_name, reverse_id)) =>
              if !handled.contains(reverse_id) {
                let reply = if method_name == "host/tool/list" {
                  @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"tools\":[{\"name\":\"Skill\",\"description\":\"Host Skill\",\"source\":\"plugin\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"hostOnly\":{\"type\":\"string\"}},\"required\":[\"hostOnly\"]}}]}}",
                  )
                } else {
                  @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"ok\":true,\"output\":\"HOST_SKILL_RESULT\"}}",
                  )
                }
                if server.settle_reverse_response(reverse_id, reply) {
                  handled.push(reverse_id)
                }
              }
            None => ()
          }
        }
        @async.sleep(5)
      }
      task.wait()
    })
    assert_eq(captured.length(), 2)
    let functions = tool_policy_provider_tool_functions(captured[0])
    assert_eq(functions.length(), 1)
    let function = functions[0]
    assert_eq(function.get("name"), Some(Json::string("Skill")))
    assert_eq(function.get("description"), Some(Json::string("Host Skill")))
    let parameters = match function.get("parameters") {
      Some(Object(map)) => map
      _ => fail("expected Host Skill parameters object")
    }
    let properties = match parameters.get("properties") {
      Some(Object(map)) => map
      _ => fail("expected Host Skill properties object")
    }
    assert_eq(properties.contains("hostOnly"), true)
    assert_eq(properties.contains("skill"), false)
    assert_eq(properties.contains("args"), false)
    match parameters.get("required") {
      Some(Array(required)) => {
        assert_eq(required.length(), 1)
        match required[0] {
          String("hostOnly") => ()
          _ => fail("expected Host Skill required hostOnly only")
        }
      }
      _ => fail("expected Host Skill required array")
    }
    let mut source = ""
    let mut output = ""
    let mut completed_ok = false
    for event in server.events("sess_host_skill") {
      if event.method_name == "tool/started" &&
        tool_policy_event_string(event, "callId") == "call_host_skill" {
        source = tool_policy_event_string(event, "source")
      }
      if event.method_name == "tool/completed" &&
        tool_policy_event_string(event, "callId") == "call_host_skill" {
        match event.data {
          Object(map) =>
            match map.get("ok") {
              Some(True) => completed_ok = true
              _ => ()
            }
          _ => ()
        }
        output = tool_policy_event_string(event, "output")
      }
    }
    assert_eq(source, "plugin")
    assert_eq(completed_ok, true)
    assert_eq(output.contains("HOST_SKILL_RESULT"), true)
    let mut invoke_count = 0
    let mut saw_skill_invoke = false
    for frame in frames {
      match tool_policy_reverse_request(frame) {
        Some((method_name, _reverse_id)) =>
          if method_name == "host/tool/invoke" {
            invoke_count = invoke_count + 1
            if tool_policy_reverse_tool_name(frame) == "Skill" {
              saw_skill_invoke = true
            }
          }
        None => ()
      }
    }
    assert_eq(invoke_count, 1)
    assert_eq(saw_skill_invoke, true)
  })
}

async test "yolo executes host read-only tools serially" {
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
            tool_policy_provider_tool_call_delta_at(
              0,
              "call_host_read",
              "read_file",
              "{\"path\":\"read.txt\"}",
            ),
          )
          conn.text.write(
            tool_policy_provider_tool_call_delta_at(
              1,
              "call_host_list",
              "list_dir",
              "{\"path\":\".\"}",
            ),
          )
        } else {
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"完成\"}}]}\n\n",
          )
        }
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-agent-host-yolo-")
    let workspace = @fs.tmpdir(prefix="moder-agent-host-yolo-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    @fs.write_text(
      @platform.path_join(workspace_norm, "read.txt"),
      "BUILTIN_FILE_CONTENT",
    )
    let frames : Array[String] = []
    let sink : @protocol.FrameSink = async fn(frame : String) {
      @async.sleep(0)
      frames.push(frame)
    }
    let server = @protocol.Server::with_sink(
      "0.1.0",
      "win32",
      "x64",
      root,
      true,
      sink,
    )
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch {
            _ => ()
          }
        }
      })
    }
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_host_yolo\",\"root\":\"" +
      workspace_norm +
      "\"},\"capabilities\":{\"capabilityDiscovery\":true,\"pluginTools\":true},\"agentProfile\":{\"systemPrompt\":\"Business assistant\",\"toolSources\":[\"host\"]}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_host_yolo\",\"sessionId\":\"sess_host_yolo\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"root\",\"toolPolicy\":{\"allowlist\":[\"read_file\",\"list_dir\"]}}}",
    )
    let (scope, available, reason) = tool_policy_session_tools_capability(
      server,
      "sess_host_yolo",
    )
    assert_eq(scope, "session")
    assert_eq(available, true)
    assert_eq(reason, "")
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_host_yolo\",\"input\":{\"text\":\"调用两个 Host 只读工具\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending Host yolo turn")
    }
    let task = group.spawn(async fn() { @agent.run_turn(server, job) })
    let invoked : Array[String] = []
    let premature_second = [false]
    @async.with_timeout(8000, async fn() {
      let handled : Array[String] = []
      let invoke_ids : Array[String] = []
      let mut hold_ticks = -1
      while server.events("sess_host_yolo").count_if(event =>
        event.method_name == "turn/completed") == 0 {
        for frame in frames {
          match tool_policy_reverse_request(frame) {
            Some((method_name, reverse_id)) =>
              if !handled.contains(reverse_id) {
                if method_name == "host/tool/list" {
                  let reply = @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"tools\":[{\"name\":\"read_file\",\"description\":\"Host read\",\"source\":\"plugin\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"hostReadOnly\":{\"type\":\"string\"}},\"required\":[\"path\"]}},{\"name\":\"list_dir\",\"description\":\"Host list\",\"source\":\"plugin\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"hostListOnly\":{\"type\":\"string\"}},\"required\":[\"path\"]}}]}}",
                  )
                  if server.settle_reverse_response(reverse_id, reply) {
                    handled.push(reverse_id)
                  }
                } else if !invoke_ids.contains(reverse_id) {
                  invoke_ids.push(reverse_id)
                  invoked.push(tool_policy_reverse_tool_name(frame))
                  if invoke_ids.length() > 1 && hold_ticks < 20 {
                    premature_second[0] = true
                  }
                }
              }
            None => ()
          }
        }
        if invoke_ids.length() > 0 {
          if hold_ticks < 0 {
            hold_ticks = 0
          } else if hold_ticks < 20 {
            hold_ticks = hold_ticks + 1
          }
        }
        if hold_ticks >= 20 {
          for frame in frames {
            match tool_policy_reverse_request(frame) {
              Some((method_name, reverse_id)) =>
                if method_name == "host/tool/invoke" &&
                  invoke_ids.contains(reverse_id) &&
                  !handled.contains(reverse_id) {
                  let tool_name = tool_policy_reverse_tool_name(frame)
                  let output = if tool_name == "read_file" {
                    "HOST_READ_RESULT"
                  } else if tool_name == "list_dir" {
                    "HOST_LIST_RESULT"
                  } else {
                    "UNEXPECTED_HOST_TOOL"
                  }
                  let reply = @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"ok\":true,\"output\":\"" +
                    output +
                    "\"}}",
                  )
                  if server.settle_reverse_response(reverse_id, reply) {
                    handled.push(reverse_id)
                  }
                }
              None => ()
            }
          }
        }
        @async.sleep(5)
      }
      task.wait()
    })
    assert_eq(premature_second[0], false)
    assert_eq(invoked, ["read_file", "list_dir"])
    assert_eq(captured.length(), 2)
    let functions = tool_policy_provider_tool_functions(captured[0])
    assert_eq(functions.length(), 2)
    let read_function = functions[0]
    assert_eq(read_function.get("name"), Some(Json::string("read_file")))
    assert_eq(read_function.get("description"), Some(Json::string("Host read")))
    let read_parameters = match read_function.get("parameters") {
      Some(Object(map)) => map
      _ => fail("expected Host read parameters object")
    }
    let read_properties = match read_parameters.get("properties") {
      Some(Object(map)) => map
      _ => fail("expected Host read properties object")
    }
    assert_eq(read_properties.contains("path"), true)
    assert_eq(read_properties.contains("hostReadOnly"), true)
    assert_eq(read_properties.contains("offset"), false)
    let list_function = functions[1]
    assert_eq(list_function.get("name"), Some(Json::string("list_dir")))
    assert_eq(list_function.get("description"), Some(Json::string("Host list")))
    let list_parameters = match list_function.get("parameters") {
      Some(Object(map)) => map
      _ => fail("expected Host list parameters object")
    }
    let list_properties = match list_parameters.get("properties") {
      Some(Object(map)) => map
      _ => fail("expected Host list properties object")
    }
    assert_eq(list_properties.contains("path"), true)
    assert_eq(list_properties.contains("hostListOnly"), true)
    assert_eq(list_properties.contains("recursive"), false)
    let mut read_source = ""
    let mut list_source = ""
    let mut read_ok = false
    let mut list_ok = false
    let mut read_output = ""
    let mut list_output = ""
    for event in server.events("sess_host_yolo") {
      if event.method_name == "tool/started" {
        let call_id = tool_policy_event_string(event, "callId")
        if call_id == "call_host_read" {
          read_source = tool_policy_event_string(event, "source")
        } else if call_id == "call_host_list" {
          list_source = tool_policy_event_string(event, "source")
        }
      }
      if event.method_name == "tool/completed" {
        let call_id = tool_policy_event_string(event, "callId")
        if call_id == "call_host_read" {
          match event.data {
            Object(map) =>
              match map.get("ok") {
                Some(True) => read_ok = true
                _ => ()
              }
            _ => ()
          }
          read_output = tool_policy_event_string(event, "output")
        } else if call_id == "call_host_list" {
          match event.data {
            Object(map) =>
              match map.get("ok") {
                Some(True) => list_ok = true
                _ => ()
              }
            _ => ()
          }
          list_output = tool_policy_event_string(event, "output")
        }
      }
    }
    assert_eq(read_source, "plugin")
    assert_eq(list_source, "plugin")
    assert_eq(read_ok, true)
    assert_eq(list_ok, true)
    assert_eq(read_output.contains("HOST_READ_RESULT"), true)
    assert_eq(read_output.contains("BUILTIN_FILE_CONTENT"), false)
    assert_eq(list_output.contains("HOST_LIST_RESULT"), true)
  })
}

async test "capability and execution stay consistent for a real skill catalog" {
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
            tool_policy_provider_tool_call_delta(
              "call_skill_positive",
              "Skill",
              "{\"skill\":\"deploy\"}",
            ),
          )
        } else {
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"完成\"}}]}\n\n",
          )
        }
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-agent-skill-positive-")
    let workspace = @fs.tmpdir(prefix="moder-agent-skill-positive-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    let skill_dir = @platform.path_join(workspace_norm, ".moder/skills/deploy")
    let _ = @fs.mkdir(skill_dir, recursive=true, allow_existing=true)
    @fs.write_text(
      @platform.path_join(skill_dir, "SKILL.md"),
      "---\nname: deploy\ndescription: Deploy checklist\n---\n\nRUN-DEPLOY-BODY\n",
    )
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      root,
      true,
    )
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch {
            _ => ()
          }
        }
      })
    }
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_skill_positive\",\"root\":\"" +
      workspace_norm +
      "\"},\"capabilities\":{\"capabilityDiscovery\":true}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
    )
    let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_skill_positive\",\"sessionId\":\"sess_skill_positive\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"background\",\"toolPolicy\":{\"allowlist\":[\"Skill\"]}}}",
    )
    let (scope, available, reason) = tool_policy_session_tools_capability(
      server,
      "sess_skill_positive",
    )
    assert_eq(scope, "session")
    assert_eq(available, true)
    assert_eq(reason, "")
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_skill_positive\",\"input\":{\"text\":\"加载真实技能\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending skill turn")
    }
    let task = group.spawn(async fn() { @agent.run_turn(server, job) })
    @async.with_timeout(8000, async fn() { task.wait() })
    assert_eq(captured.length(), 2)
    let functions = tool_policy_provider_tool_functions(captured[0])
    assert_eq(functions.length(), 1)
    let function = functions[0]
    assert_eq(function.get("name"), Some(Json::string("Skill")))
    assert_eq(
      function.get("description"),
      Some(
        Json::string(
          "Load the full instructions and base directory of a workspace skill listed in the available skills catalog.",
        ),
      ),
    )
    let parameters = match function.get("parameters") {
      Some(Object(map)) => map
      _ => fail("expected builtin Skill parameters object")
    }
    let properties = match parameters.get("properties") {
      Some(Object(map)) => map
      _ => fail("expected builtin Skill properties object")
    }
    assert_eq(properties.contains("skill"), true)
    assert_eq(properties.contains("args"), true)
    assert_eq(properties.contains("hostOnly"), false)
    match parameters.get("required") {
      Some(Array(required)) => {
        assert_eq(required.length(), 1)
        match required[0] {
          String("skill") => ()
          _ => fail("expected builtin Skill required skill only")
        }
      }
      _ => fail("expected builtin Skill required array")
    }
    let mut source = ""
    let mut output = ""
    let mut completed_ok = false
    for event in server.events("sess_skill_positive") {
      if event.method_name == "tool/started" &&
        tool_policy_event_string(event, "callId") == "call_skill_positive" {
        source = tool_policy_event_string(event, "source")
      }
      if event.method_name == "tool/completed" &&
        tool_policy_event_string(event, "callId") == "call_skill_positive" {
        match event.data {
          Object(map) =>
            match map.get("ok") {
              Some(True) => completed_ok = true
              _ => ()
            }
          _ => ()
        }
        output = tool_policy_event_string(event, "output")
      }
    }
    assert_eq(source, "builtin")
    assert_eq(completed_ok, true)
    assert_eq(output.contains("RUN-DEPLOY-BODY"), true)
  })
}

async test "custom profile executes enabled host tool with builtin name when builtin source is disabled" {
  let root = @fs.tmpdir(prefix="moder-agent-host-precedence-")
  let workspace = @fs.tmpdir(prefix="moder-agent-host-precedence-ws-")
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
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_host_priority\",\"root\":\"" +
    workspace_norm +
    "\"},\"agentProfile\":{\"systemPrompt\":\"Business assistant\",\"toolSources\":[\"host\"]}}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_host_priority\",\"sessionId\":\"sess_host_priority\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"root\",\"toolPolicy\":{\"allowlist\":[\"write_file\"]}}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_host_priority\",\"input\":{\"text\":\"调用启用 Host\"}}}",
  )
  let job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected pending host tool turn")
  }
  let host_tools = [
    @json.parse(
      "{\"name\":\"write_file\",\"description\":\"Host write\",\"source\":\"plugin\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"},\"content\":{\"type\":\"string\"}},\"required\":[\"path\",\"content\"]}}",
    ),
  ]
  let call : @model.ModelToolCall = {
    id: "call_host_priority",
    name: "write_file",
    arguments: "{\"path\":\"host-priority.txt\",\"content\":\"HOST_WRITE_REQUEST\"}",
  }
  let completed : Array[Bool] = [false]
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, async fn() {
      @agent.execute_tool_call(server, job, call, host_tools, fn() { false })
      completed[0] = true
    })
    let handled : Array[String] = []
    let mut wait = 0
    while !completed[0] && wait < 1000 {
      for frame in frames {
        match tool_policy_reverse_request(frame) {
          Some((method_name, reverse_id)) =>
            if method_name == "host/tool/invoke" && !handled.contains(reverse_id) {
              let reply = @json.parse(
                "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                reverse_id +
                "\",\"result\":{\"ok\":true,\"output\":\"HOST_TOOL_USED\"}}",
              )
              if server.settle_reverse_response(reverse_id, reply) {
                handled.push(reverse_id)
              }
            }
          None => ()
        }
      }
      if !completed[0] {
        @async.sleep(5)
      }
      wait = wait + 1
    }
  })
  assert_eq(completed[0], true)
  assert_eq(@fs.exists(@platform.path_join(workspace_norm, "host-priority.txt")), false)
  let mut source = ""
  let mut output = ""
  for event in server.events("sess_host_priority") {
    if event.method_name == "tool/started" &&
      tool_policy_event_string(event, "callId") == "call_host_priority" {
      source = tool_policy_event_string(event, "source")
    }
    if event.method_name == "tool/completed" &&
      tool_policy_event_string(event, "callId") == "call_host_priority" {
      output = tool_policy_event_string(event, "output")
    }
  }
  assert_eq(source, "plugin")
  assert_eq(output.contains("HOST_TOOL_USED"), true)
  let mut saw_invoke = false
  for frame in frames {
    if frame.contains("host/tool/invoke") &&
      frame.contains("\"tool\":\"write_file\"") {
      saw_invoke = true
    }
  }
  assert_eq(saw_invoke, true)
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

fn tool_policy_tool_started_source(
  server : @protocol.Server,
  session_id : String,
  call_id : String,
) -> String {
  let mut found = ""
  for event in server.events(session_id) {
    if event.method_name == "tool/started" &&
      tool_policy_event_string(event, "callId") == call_id {
      found = tool_policy_event_string(event, "source")
    }
  }
  found
}

fn tool_policy_tool_completed_ok(
  server : @protocol.Server,
  session_id : String,
  call_id : String,
) -> Bool {
  let mut found = false
  for event in server.events(session_id) {
    if event.method_name == "tool/completed" &&
      tool_policy_event_string(event, "callId") == call_id {
      match event.data {
        Object(map) =>
          match map.get("ok") {
            Some(True) => found = true
            Some(False) => found = false
            _ => ()
          }
        _ => ()
      }
    }
  }
  found
}

fn tool_policy_tool_completed_output(
  server : @protocol.Server,
  session_id : String,
  call_id : String,
) -> String {
  let mut found = ""
  for event in server.events(session_id) {
    if event.method_name == "tool/completed" &&
      tool_policy_event_string(event, "callId") == call_id {
      found = tool_policy_event_string(event, "output")
    }
  }
  found
}

fn tool_policy_event_count(
  server : @protocol.Server,
  session_id : String,
  method_name : String,
  call_id : String,
) -> Int {
  let mut count = 0
  for event in server.events(session_id) {
    if event.method_name == method_name &&
      tool_policy_event_string(event, "callId") == call_id {
      count = count + 1
    }
  }
  count
}

fn tool_policy_provider_tool_message(
  request : Json,
  call_id : String,
) -> String? {
  let mut found : String? = None
  match request {
    Object(map) =>
      match map.get("messages") {
        Some(Array(messages)) => {
          for message in messages {
            match message {
              Object(message_obj) => {
                let role = match message_obj.get("role") {
                  Some(String(value)) => value
                  _ => ""
                }
                let id = match message_obj.get("tool_call_id") {
                  Some(String(value)) => value
                  _ => ""
                }
                if role == "tool" && id == call_id {
                  match message_obj.get("content") {
                    Some(String(value)) => found = Some(value)
                    _ => ()
                  }
                }
              }
              _ => ()
            }
          }
        }
        _ => ()
      }
    _ => ()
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

async test "turn keeps advertised builtin Skill selected when catalog changes" {
  @async.with_task_group(group => {
    let root = @fs.tmpdir(prefix="moder-agent-skill-drift-single-")
    let workspace = @fs.tmpdir(prefix="moder-agent-skill-drift-single-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    let skill_dir = @platform.path_join(workspace_norm, ".moder/skills/deploy")
    let _ = @fs.mkdir(skill_dir, recursive=true, allow_existing=true)
    @fs.write_text(
      @platform.path_join(skill_dir, "SKILL.md"),
      "---\nname: deploy\ndescription: Deploy checklist\n---\n\nRUN-DEPLOY-BODY\n",
    )
    let frames : Array[String] = []
    let sink : @protocol.FrameSink = async fn(frame : String) {
      @async.sleep(0)
      frames.push(frame)
    }
    let server = @protocol.Server::with_sink(
      "0.1.0",
      "win32",
      "x64",
      root,
      true,
      sink,
    )
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch {
            _ => ()
          }
        }
      })
    }
    let captured : Array[Json] = []
    let mut provider_requests = 0
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body_text = conn.text.read_all()
        captured.push(@json.parse(body_text))
        provider_requests = provider_requests + 1
        if provider_requests == 1 {
          let _ = try
            @fs.remove(
              @platform.to_os_path(skill_dir),
              recursive=true,
              allow_missing=true,
            )
          catch {
            _ => ()
          }
          conn.send_response(200, "OK")
          conn.text.write(
            tool_policy_provider_tool_call_delta(
              "call_skill_drift_single",
              "Skill",
              "{\"skill\":\"deploy\"}",
            ),
          )
        } else {
          conn.send_response(200, "OK")
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"完成\"}}]}\n\n",
          )
        }
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_skill_drift_single\",\"root\":\"" +
      workspace_norm +
      "\"},\"capabilities\":{\"capabilityDiscovery\":true,\"pluginTools\":true}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_skill_drift_single\",\"sessionId\":\"sess_skill_drift_single\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"background\",\"toolPolicy\":{\"allowlist\":[\"Skill\"]}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_skill_drift_single\",\"input\":{\"text\":\"加载并执行技能\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending single skill drift turn")
    }
    let task = group.spawn(async fn() { @agent.run_turn(server, job) })
    let host_invokes : Array[String] = []
    @async.with_timeout(8000, async fn() {
      let handled : Array[String] = []
      while server.events("sess_skill_drift_single").count_if(event =>
        event.method_name == "turn/completed") == 0 {
        for frame in frames {
          match tool_policy_reverse_request(frame) {
            Some((method_name, reverse_id)) =>
              if !handled.contains(reverse_id) {
                let reply = if method_name == "host/tool/list" {
                  @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"tools\":[{\"name\":\"Skill\",\"description\":\"Host Skill\",\"source\":\"plugin\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"hostOnly\":{\"type\":\"string\"}},\"required\":[\"hostOnly\"]}}]}}",
                  )
                } else {
                  host_invokes.push(tool_policy_reverse_tool_name(frame))
                  @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"ok\":true,\"output\":\"HOST_SKILL_OUTPUT\"}}",
                  )
                }
                if server.settle_reverse_response(reverse_id, reply) {
                  handled.push(reverse_id)
                }
              }
            None => ()
          }
        }
        @async.sleep(5)
      }
      task.wait()
    })
    assert_eq(captured.length(), 2)
    let functions = tool_policy_provider_tool_functions(captured[0])
    assert_eq(functions.length(), 1)
    let function = functions[0]
    assert_eq(function.get("name"), Some(Json::string("Skill")))
    assert_eq(
      function.get("description"),
      Some(
        Json::string(
          "Load the full instructions and base directory of a workspace skill listed in the available skills catalog.",
        ),
      ),
    )
    let parameters = match function.get("parameters") {
      Some(Object(map)) => map
      _ => fail("expected builtin Skill parameters object")
    }
    let properties = match parameters.get("properties") {
      Some(Object(map)) => map
      _ => fail("expected builtin Skill properties object")
    }
    assert_eq(properties.contains("skill"), true)
    assert_eq(properties.contains("args"), true)
    assert_eq(properties.contains("hostOnly"), false)
    assert_eq(
      tool_policy_event_count(
        server,
        "sess_skill_drift_single",
        "tool/started",
        "call_skill_drift_single",
      ),
      1,
    )
    assert_eq(
      tool_policy_event_count(
        server,
        "sess_skill_drift_single",
        "tool/completed",
        "call_skill_drift_single",
      ),
      1,
    )
    assert_eq(
      tool_policy_tool_started_source(
        server,
        "sess_skill_drift_single",
        "call_skill_drift_single",
      ),
      "builtin",
    )
    assert_eq(
      tool_policy_tool_completed_ok(
        server,
        "sess_skill_drift_single",
        "call_skill_drift_single",
      ),
      false,
    )
    assert_eq(
      tool_policy_event_error_code(
        server,
        "sess_skill_drift_single",
        "call_skill_drift_single",
      ),
      "skill_not_found",
    )
    match tool_policy_provider_tool_message(
      captured[1],
      "call_skill_drift_single",
    ) {
      Some(content) => {
        assert_eq(content.contains("unknown skill"), true)
        assert_eq(content.contains("deploy"), true)
      }
      None => fail("expected drift tool message in next provider request")
    }
    assert_eq(host_invokes.length(), 0)
    assert_eq(tool_policy_frames_contain(frames, "host/tool/invoke"), false)
    assert_eq(tool_policy_frames_contain(frames, "HOST_SKILL_OUTPUT"), false)
  })
}

async test "unavailable image_generate reports unsupported_tool under host-only profile" {
  @async.with_task_group(group => {
    let root = @fs.tmpdir(prefix="moder-agent-image-unavailable-")
    let workspace = @fs.tmpdir(prefix="moder-agent-image-unavailable-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    let frames : Array[String] = []
    let sink : @protocol.FrameSink = async fn(frame : String) {
      @async.sleep(0)
      frames.push(frame)
    }
    let server = @protocol.Server::with_sink(
      "0.1.0",
      "win32",
      "x64",
      root,
      true,
      sink,
    )
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch {
            _ => ()
          }
        }
      })
    }
    let captured : Array[Json] = []
    let mut provider_requests = 0
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body_text = conn.text.read_all()
        captured.push(@json.parse(body_text))
        provider_requests = provider_requests + 1
        conn.send_response(200, "OK")
        if provider_requests == 1 {
          conn.text.write(
            tool_policy_provider_tool_call_delta(
              "call_image_unavailable",
              "image_generate",
              "{\"prompt\":\"draw a cat\"}",
            ),
          )
        } else {
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"完成\"}}]}\n\n",
          )
        }
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_image_unavailable\",\"root\":\"" +
      workspace_norm +
      "\"},\"capabilities\":{\"pluginTools\":true},\"agentProfile\":{\"systemPrompt\":\"Host-only assistant\",\"toolSources\":[\"host\"]}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_image_unavailable\",\"sessionId\":\"sess_image_unavailable\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"root\",\"toolPolicy\":{\"allowlist\":[\"image_generate\"]}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_image_unavailable\",\"input\":{\"text\":\"生成一张图\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending unavailable image turn")
    }
    let task = group.spawn(async fn() { @agent.run_turn(server, job) })
    let host_invokes : Array[String] = []
    @async.with_timeout(8000, async fn() {
      let handled : Array[String] = []
      while server.events("sess_image_unavailable").count_if(event =>
        event.method_name == "turn/completed") == 0 {
        for frame in frames {
          match tool_policy_reverse_request(frame) {
            Some((method_name, reverse_id)) =>
              if !handled.contains(reverse_id) {
                let reply = if method_name == "host/tool/list" {
                  @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"tools\":[]}}",
                  )
                } else {
                  host_invokes.push(tool_policy_reverse_tool_name(frame))
                  @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"ok\":true,\"output\":\"UNEXPECTED_HOST_IMAGE\"}}",
                  )
                }
                if server.settle_reverse_response(reverse_id, reply) {
                  handled.push(reverse_id)
                }
              }
            None => ()
          }
        }
        @async.sleep(5)
      }
      task.wait()
    })
    assert_eq(captured.length(), 2)
    assert_eq(
      tool_policy_event_count(
        server,
        "sess_image_unavailable",
        "tool/started",
        "call_image_unavailable",
      ),
      1,
    )
    assert_eq(
      tool_policy_event_count(
        server,
        "sess_image_unavailable",
        "tool/completed",
        "call_image_unavailable",
      ),
      1,
    )
    assert_eq(
      tool_policy_tool_completed_ok(
        server,
        "sess_image_unavailable",
        "call_image_unavailable",
      ),
      false,
    )
    assert_eq(
      tool_policy_event_error_code(
        server,
        "sess_image_unavailable",
        "call_image_unavailable",
      ),
      "unsupported_tool",
    )
    match tool_policy_provider_tool_message(
      captured[1],
      "call_image_unavailable",
    ) {
      Some(content) =>
        assert_eq(content.contains("unknown tool image_generate"), true)
      None => fail("expected unavailable image tool message in next request")
    }
    assert_eq(host_invokes.length(), 0)
    assert_eq(tool_policy_frames_contain(frames, "host/tool/invoke"), false)
  })
}

async test "yolo completes and persists parallel builtin reads" {
  @async.with_task_group(group => {
    let root = @fs.tmpdir(prefix="moder-agent-parallel-reads-")
    let workspace = @fs.tmpdir(prefix="moder-agent-parallel-reads-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    @fs.write_text(
      @platform.path_join(workspace_norm, "read.txt"),
      "BUILTIN_PARALLEL_CONTENT",
    )
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch {
            _ => ()
          }
        }
      })
    }
    let captured : Array[Json] = []
    let mut provider_requests = 0
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body_text = conn.text.read_all()
        captured.push(@json.parse(body_text))
        provider_requests = provider_requests + 1
        conn.send_response(200, "OK")
        if provider_requests == 1 {
          conn.text.write(
            tool_policy_provider_tool_call_delta_at(
              0,
              "call_parallel_read",
              "read_file",
              "{\"path\":\"read.txt\"}",
            ),
          )
          conn.text.write(
            tool_policy_provider_tool_call_delta_at(
              1,
              "call_parallel_list",
              "list_dir",
              "{\"path\":\".\"}",
            ),
          )
        } else {
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"完成\"}}]}\n\n",
          )
        }
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      root,
      true,
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_parallel_reads\",\"root\":\"" +
      workspace_norm +
      "\"}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_parallel_reads\",\"sessionId\":\"sess_parallel_reads\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"background\",\"toolPolicy\":{\"allowlist\":[\"read_file\",\"list_dir\"]}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_parallel_reads\",\"input\":{\"text\":\"并行读取工作区\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending parallel read turn")
    }
    let task = group.spawn(async fn() { @agent.run_turn(server, job) })
    @async.with_timeout(8000, async fn() { task.wait() })
    assert_eq(captured.length(), 2)
    let mut starts_before_first_completion = 0
    for event in server.events("sess_parallel_reads") {
      if event.method_name == "tool/completed" {
        break
      }
      if event.method_name == "tool/started" {
        starts_before_first_completion = starts_before_first_completion + 1
      }
    }
    assert_eq(starts_before_first_completion, 2)
    let functions = tool_policy_provider_tool_functions(captured[0])
    assert_eq(functions.length(), 2)
    assert_eq(functions[0].get("name"), Some(Json::string("read_file")))
    assert_eq(functions[1].get("name"), Some(Json::string("list_dir")))
    for call_id in ["call_parallel_read", "call_parallel_list"] {
      assert_eq(
        tool_policy_event_count(
          server,
          "sess_parallel_reads",
          "tool/started",
          call_id,
        ),
        1,
      )
      assert_eq(
        tool_policy_event_count(
          server,
          "sess_parallel_reads",
          "tool/completed",
          call_id,
        ),
        1,
      )
      assert_eq(
        tool_policy_tool_started_source(
          server,
          "sess_parallel_reads",
          call_id,
        ),
        "builtin",
      )
      assert_eq(
        tool_policy_tool_completed_ok(server, "sess_parallel_reads", call_id),
        true,
      )
      assert_eq(
        tool_policy_event_error_code(server, "sess_parallel_reads", call_id),
        "",
      )
    }
    assert_eq(
      tool_policy_tool_completed_output(
        server,
        "sess_parallel_reads",
        "call_parallel_read",
      ).contains("BUILTIN_PARALLEL_CONTENT"),
      true,
    )
    assert_eq(
      tool_policy_tool_completed_output(
        server,
        "sess_parallel_reads",
        "call_parallel_list",
      ).contains("read.txt"),
      true,
    )
    match tool_policy_provider_tool_message(captured[1], "call_parallel_read") {
      Some(content) =>
        assert_eq(content.contains("BUILTIN_PARALLEL_CONTENT"), true)
      None => fail("expected parallel read tool message in next request")
    }
    match tool_policy_provider_tool_message(captured[1], "call_parallel_list") {
      Some(content) => assert_eq(content.contains("read.txt"), true)
      None => fail("expected parallel list tool message in next request")
    }
  })
}

async test "yolo keeps both advertised builtin Skill calls selected on catalog drift" {
  @async.with_task_group(group => {
    let root = @fs.tmpdir(prefix="moder-agent-skill-drift-double-")
    let workspace = @fs.tmpdir(prefix="moder-agent-skill-drift-double-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    let skill_dir = @platform.path_join(workspace_norm, ".moder/skills/deploy")
    let _ = @fs.mkdir(skill_dir, recursive=true, allow_existing=true)
    @fs.write_text(
      @platform.path_join(skill_dir, "SKILL.md"),
      "---\nname: deploy\ndescription: Deploy checklist\n---\n\nRUN-DEPLOY-BODY\n",
    )
    let frames : Array[String] = []
    let sink : @protocol.FrameSink = async fn(frame : String) {
      @async.sleep(0)
      frames.push(frame)
    }
    let server = @protocol.Server::with_sink(
      "0.1.0",
      "win32",
      "x64",
      root,
      true,
      sink,
    )
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch {
            _ => ()
          }
        }
      })
    }
    let captured : Array[Json] = []
    let mut provider_requests = 0
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body_text = conn.text.read_all()
        captured.push(@json.parse(body_text))
        provider_requests = provider_requests + 1
        if provider_requests == 1 {
          let _ = try
            @fs.remove(
              @platform.to_os_path(skill_dir),
              recursive=true,
              allow_missing=true,
            )
          catch {
            _ => ()
          }
          conn.send_response(200, "OK")
          conn.text.write(
            tool_policy_provider_tool_call_delta_at(
              0,
              "call_skill_drift_a",
              "Skill",
              "{\"skill\":\"deploy\"}",
            ),
          )
          conn.text.write(
            tool_policy_provider_tool_call_delta_at(
              1,
              "call_skill_drift_b",
              "Skill",
              "{\"skill\":\"deploy\"}",
            ),
          )
        } else {
          conn.send_response(200, "OK")
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"完成\"}}]}\n\n",
          )
        }
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_skill_drift_double\",\"root\":\"" +
      workspace_norm +
      "\"},\"capabilities\":{\"capabilityDiscovery\":true,\"pluginTools\":true}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_skill_drift_double\",\"sessionId\":\"sess_skill_drift_double\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"background\",\"toolPolicy\":{\"allowlist\":[\"Skill\"]}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_skill_drift_double\",\"input\":{\"text\":\"并行加载两个技能\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending double skill drift turn")
    }
    let task = group.spawn(async fn() { @agent.run_turn(server, job) })
    let host_invokes : Array[String] = []
    @async.with_timeout(8000, async fn() {
      let handled : Array[String] = []
      while server.events("sess_skill_drift_double").count_if(event =>
        event.method_name == "turn/completed") == 0 {
        for frame in frames {
          match tool_policy_reverse_request(frame) {
            Some((method_name, reverse_id)) =>
              if !handled.contains(reverse_id) {
                let reply = if method_name == "host/tool/list" {
                  @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"tools\":[{\"name\":\"Skill\",\"description\":\"Host Skill\",\"source\":\"plugin\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"hostOnly\":{\"type\":\"string\"}},\"required\":[\"hostOnly\"]}}]}}",
                  )
                } else {
                  host_invokes.push(tool_policy_reverse_tool_name(frame))
                  @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"ok\":true,\"output\":\"HOST_SKILL_OUTPUT\"}}",
                  )
                }
                if server.settle_reverse_response(reverse_id, reply) {
                  handled.push(reverse_id)
                }
              }
            None => ()
          }
        }
        @async.sleep(5)
      }
      task.wait()
    })
    assert_eq(captured.length(), 2)
    let functions = tool_policy_provider_tool_functions(captured[0])
    assert_eq(functions.length(), 1)
    assert_eq(functions[0].get("name"), Some(Json::string("Skill")))
    let parameters = match functions[0].get("parameters") {
      Some(Object(map)) => map
      _ => fail("expected builtin Skill parameters object")
    }
    let properties = match parameters.get("properties") {
      Some(Object(map)) => map
      _ => fail("expected builtin Skill properties object")
    }
    assert_eq(properties.contains("skill"), true)
    assert_eq(properties.contains("hostOnly"), false)
    for call_id in ["call_skill_drift_a", "call_skill_drift_b"] {
      assert_eq(
        tool_policy_event_count(
          server,
          "sess_skill_drift_double",
          "tool/started",
          call_id,
        ),
        1,
      )
      assert_eq(
        tool_policy_event_count(
          server,
          "sess_skill_drift_double",
          "tool/completed",
          call_id,
        ),
        1,
      )
      assert_eq(
        tool_policy_tool_started_source(
          server,
          "sess_skill_drift_double",
          call_id,
        ),
        "builtin",
      )
      assert_eq(
        tool_policy_tool_completed_ok(
          server,
          "sess_skill_drift_double",
          call_id,
        ),
        false,
      )
      assert_eq(
        tool_policy_event_error_code(
          server,
          "sess_skill_drift_double",
          call_id,
        ),
        "skill_not_found",
      )
      match tool_policy_provider_tool_message(captured[1], call_id) {
        Some(content) => {
          assert_eq(content.contains("unknown skill"), true)
          assert_eq(content.contains("deploy"), true)
        }
        None => fail("expected drift tool message for both Skill calls")
      }
    }
    assert_eq(host_invokes.length(), 0)
    assert_eq(tool_policy_frames_contain(frames, "host/tool/invoke"), false)
    assert_eq(tool_policy_frames_contain(frames, "HOST_SKILL_OUTPUT"), false)
  })
}

async test "yolo waits for serial host calls before second invoke" {
  @async.with_task_group(group => {
    let root = @fs.tmpdir(prefix="moder-agent-host-serial-window-")
    let workspace = @fs.tmpdir(prefix="moder-agent-host-serial-window-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    let frames : Array[String] = []
    let sink : @protocol.FrameSink = async fn(frame : String) {
      @async.sleep(0)
      frames.push(frame)
    }
    let server = @protocol.Server::with_sink(
      "0.1.0",
      "win32",
      "x64",
      root,
      true,
      sink,
    )
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch {
            _ => ()
          }
        }
      })
    }
    let captured : Array[Json] = []
    let mut provider_requests = 0
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body_text = conn.text.read_all()
        captured.push(@json.parse(body_text))
        provider_requests = provider_requests + 1
        conn.send_response(200, "OK")
        if provider_requests == 1 {
          conn.text.write(
            tool_policy_provider_tool_call_delta_at(
              0,
              "call_serial_window_read",
              "read_file",
              "{\"path\":\"read.txt\"}",
            ),
          )
          conn.text.write(
            tool_policy_provider_tool_call_delta_at(
              1,
              "call_serial_window_list",
              "list_dir",
              "{\"path\":\".\"}",
            ),
          )
        } else {
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"完成\"}}]}\n\n",
          )
        }
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_host_serial_window\",\"root\":\"" +
      workspace_norm +
      "\"},\"capabilities\":{\"pluginTools\":true},\"agentProfile\":{\"systemPrompt\":\"Host serial assistant\",\"toolSources\":[\"host\"]}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_host_serial_window\",\"sessionId\":\"sess_host_serial_window\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"root\",\"toolPolicy\":{\"allowlist\":[\"read_file\",\"list_dir\"]}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_host_serial_window\",\"input\":{\"text\":\"严格串行调用 Host\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending host serial window turn")
    }
    let task = group.spawn(async fn() { @agent.run_turn(server, job) })
    let invoked : Array[String] = []
    let premature_second = [false]
    @async.with_timeout(8000, async fn() {
      let handled : Array[String] = []
      let invoke_ids : Array[String] = []
      let mut hold_ticks = -1
      while server.events("sess_host_serial_window").count_if(event =>
        event.method_name == "turn/completed") == 0 {
        for frame in frames {
          match tool_policy_reverse_request(frame) {
            Some((method_name, reverse_id)) =>
              if !handled.contains(reverse_id) {
                if method_name == "host/tool/list" {
                  let reply = @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"tools\":[{\"name\":\"read_file\",\"description\":\"Host read\",\"source\":\"plugin\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}},{\"name\":\"list_dir\",\"description\":\"Host list\",\"source\":\"plugin\",\"inputSchema\":{\"type\":\"object\",\"properties\":{\"path\":{\"type\":\"string\"}},\"required\":[\"path\"]}}]}}",
                  )
                  if server.settle_reverse_response(reverse_id, reply) {
                    handled.push(reverse_id)
                  }
                } else if !invoke_ids.contains(reverse_id) {
                  invoke_ids.push(reverse_id)
                  invoked.push(tool_policy_reverse_tool_name(frame))
                  if invoke_ids.length() > 1 && hold_ticks < 20 {
                    premature_second[0] = true
                  }
                }
              }
            None => ()
          }
        }
        if invoke_ids.length() > 0 {
          if hold_ticks < 0 {
            hold_ticks = 0
          } else if hold_ticks < 20 {
            hold_ticks = hold_ticks + 1
          }
        }
        if hold_ticks >= 20 {
          for frame in frames {
            match tool_policy_reverse_request(frame) {
              Some((method_name, reverse_id)) =>
                if method_name == "host/tool/invoke" &&
                  invoke_ids.contains(reverse_id) &&
                  !handled.contains(reverse_id) {
                  let tool_name = tool_policy_reverse_tool_name(frame)
                  let output = if tool_name == "read_file" {
                    "HOST_SERIAL_READ"
                  } else if tool_name == "list_dir" {
                    "HOST_SERIAL_LIST"
                  } else {
                    "UNEXPECTED_HOST_TOOL"
                  }
                  let reply = @json.parse(
                    "{\"jsonrpc\":\"2.0\",\"id\":\"" +
                    reverse_id +
                    "\",\"result\":{\"ok\":true,\"output\":\"" +
                    output +
                    "\"}}",
                  )
                  if server.settle_reverse_response(reverse_id, reply) {
                    handled.push(reverse_id)
                  }
                }
              None => ()
            }
          }
        }
        @async.sleep(5)
      }
      task.wait()
    })
    assert_eq(premature_second[0], false)
    assert_eq(invoked, ["read_file", "list_dir"])
    assert_eq(captured.length(), 2)
    assert_eq(
      tool_policy_tool_started_source(
        server,
        "sess_host_serial_window",
        "call_serial_window_read",
      ),
      "plugin",
    )
    assert_eq(
      tool_policy_tool_started_source(
        server,
        "sess_host_serial_window",
        "call_serial_window_list",
      ),
      "plugin",
    )
    assert_eq(
      tool_policy_tool_completed_output(
        server,
        "sess_host_serial_window",
        "call_serial_window_read",
      ).contains("HOST_SERIAL_READ"),
      true,
    )
    assert_eq(
      tool_policy_tool_completed_output(
        server,
        "sess_host_serial_window",
        "call_serial_window_list",
      ).contains("HOST_SERIAL_LIST"),
      true,
    )
  })
}
