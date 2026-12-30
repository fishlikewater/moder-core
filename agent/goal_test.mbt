fn agent_goal_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn agent_goal_parse(text : String) -> Json {
  try @json.parse(text) catch { _ => abort("expected JSON response: " + text) }
}

async fn agent_goal_line(server : @protocol.Server, line : String) -> Json {
  match server.handle_line(line) {
    Some(text) => agent_goal_parse(text)
    None => fail("expected protocol response")
  }
}

fn agent_goal_init_line(workspace_norm : String) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_goal\",\"root\":\"" +
  workspace_norm +
  "\"}}}"
}

fn agent_goal_provider_line(port : UInt16) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
  port.to_string() +
  "/v1\",\"apiKey\":\"sk-test-goal\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}"
}


fn agent_goal_json_field(value : Json, key : String) -> Json {
  match value {
    Object(map) =>
      match map.get(key) {
        Some(field) => field
        None => abort("missing JSON field: " + key + " in " + value.stringify())
      }
    _ => abort("expected JSON object while reading field: " + key)
  }
}

fn agent_goal_string_field(value : Json, key : String) -> String {
  match agent_goal_json_field(value, key) {
    String(text) => text
    _ => abort("expected string JSON field: " + key)
  }
}

fn agent_goal_number_field(value : Json, key : String) -> Double {
  match agent_goal_json_field(value, key) {
    Number(number, ..) => number
    _ => abort("expected number JSON field: " + key)
  }
}

fn agent_goal_tool_delta(
  call_id : String,
  tool_name : String,
  arguments : String,
) -> String {
  let tool_call = agent_goal_obj([
    ("index", Json::number(0.0, repr="0")),
    ("id", Json::string(call_id)),
    (
      "function",
      agent_goal_obj([
        ("name", Json::string(tool_name)),
        ("arguments", Json::string(arguments)),
      ]),
    ),
  ])
  let delta = agent_goal_obj([
    ("choices", Json::array([
      agent_goal_obj([
        ("delta", agent_goal_obj([
          ("tool_calls", Json::array([tool_call])),
        ])),
      ]),
    ])),
  ])
  "data: " + delta.stringify() + "\n\n"
}

fn agent_goal_hook_script() -> String {
  let lines : Array[String] = [
    "let input = '';",
    "process.stdin.on('data', (chunk) => { input += chunk; });",
    "process.stdin.on('end', () => {",
    "  const action = process.argv[2] || 'allow';",
    "  let data = {};",
    "  try { data = JSON.parse(input); } catch (e) {}",
    "  if (action === 'allow') { console.log(JSON.stringify({ additionalContext: 'GOAL_CTX' })); }",
    "  else if (action === 'block') {",
    "    if (String(data.prompt || '').indexOf('阻断目标') >= 0) { console.log(JSON.stringify({ decision: 'block', reason: 'goal-blocked' })); }",
    "    else { console.log(JSON.stringify({ additionalContext: 'GOAL_CTX' })); }",
    "  }",
    "  else if (action === 'slow') { setTimeout(() => { console.log(JSON.stringify({ additionalContext: 'GOAL_SLOW' })); }, 250); }",
    "});",
  ]
  let builder = StringBuilder()
  for line in lines {
    builder.write_string(line)
    builder.write_string("\n")
  }
  builder.to_string()
}

fn agent_goal_hooks_json(script : String, action : String) -> String {
  let command = "node \"" + script + "\" " + action
  agent_goal_obj([
    (
      "hooks",
      agent_goal_obj([
        ("enabled", Json::boolean(true)),
        ("timeoutMs", Json::number(30000.0, repr="30000")),
        (
          "events",
          agent_goal_obj([
            (
              "UserPromptSubmit",
              Json::array([
                agent_goal_obj([
                  ("hooks", Json::array([
                    agent_goal_obj([
                      ("type", Json::string("command")),
                      ("command", Json::string(command)),
                    ]),
                  ])),
                ]),
              ]),
            ),
          ]),
        ),
      ]),
    ),
  ]).stringify()
}

async fn agent_goal_run_turn_until_end(
  server : @protocol.Server,
  session_id : String,
  text : String,
) -> @protocol.TurnJob {
  let start = agent_goal_obj([
    ("jsonrpc", Json::string("2.0")),
    ("id", Json::number(5.0, repr="5")),
    ("method", Json::string("turn/start")),
    (
      "params",
      agent_goal_obj([
        ("sessionId", Json::string(session_id)),
        ("input", agent_goal_obj([("text", Json::string(text))])),
      ]),
    ),
  ]).stringify()
  let response = agent_goal_line(server, start)
  match response {
    Object(obj) =>
      match obj.get("result") {
        Some(Object(_)) => ()
        _ => fail("turn/start must succeed")
      }
    _ => fail("turn/start response must be object")
  }
  match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected pending turn job")
  }
}

fn agent_goal_event_count(
  server : @protocol.Server,
  session_id : String,
  method_name : String,
  field : String,
  expected : String,
) -> Int {
  let mut count = 0
  for event in server.events(session_id) {
    if event.method_name == method_name {
      let mut matched = field.is_empty()
      if !matched {
        match event.data {
          Object(map) =>
            match map.get(field) {
              Some(String(value)) => matched = value == expected
              _ => ()
            }
          _ => ()
        }
      }
      if matched {
        count = count + 1
      }
    }
  }
  count
}

async test "active goal auto queues continuation and respects pause cancel limits" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut provider_requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        provider_requests = provider_requests + 1
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"content\":\"目标推进完成\"}}]}\n\n",
        )
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-goal-agent-root-")
    let workspace = @fs.tmpdir(prefix="moder-goal-agent-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let server = @protocol.Server::new("0.1.0", "win32", "x64", session_root, true)
    let _ = agent_goal_line(server, agent_goal_init_line(workspace_norm))
    let _ = agent_goal_line(server, agent_goal_provider_line(port))
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_goal\",\"sessionId\":\"sess_goal_agent\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_agent\",\"objective\":\"完成自动续跑目标\"}}",
    )
    let first_job = agent_goal_run_turn_until_end(
      server,
      "sess_goal_agent",
      "开始目标",
    )
    assert_eq(first_job.goal_continuation, false)
    @agent.run_turn(server, first_job)
    assert_eq(provider_requests, 1)
    let goal_job = match server.take_pending_turn() {
      Some(job) => job
      None => fail("active goal must queue continuation job")
    }
    assert_eq(goal_job.session_id, "sess_goal_agent")
    assert_eq(goal_job.text, "完成自动续跑目标")
    assert_eq(goal_job.model_id, "m1")
    assert_eq(goal_job.mode, "yolo")
    assert_eq(goal_job.goal_continuation, true)
    assert_eq(goal_job.attachments.length(), 0)
    assert_eq(
      agent_goal_event_count(
        server,
        "sess_goal_agent",
        "turn/completed",
        "stopReason",
        "end_turn",
      ),
      1,
    )
    let mut saw_goal_updated = false
    for event in server.events("sess_goal_agent") {
      if event.method_name == "goal/updated" {
        match event.data {
          Object(map) =>
            match map.get("goal") {
              Some(goal) => {
                assert_eq(
                  agent_goal_string_field(goal, "status"),
                  "active",
                )
                assert_eq(
                  agent_goal_string_field(goal, "objective"),
                  "完成自动续跑目标",
                )
                saw_goal_updated = true
              }
              None => ()
            }
          _ => ()
        }
      }
    }
    assert_eq(saw_goal_updated, true)

    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"goal/pause\",\"params\":{\"sessionId\":\"sess_goal_agent\"}}",
    )
    @agent.run_turn(server, goal_job)
    assert_eq(provider_requests, 2)
    assert_eq(server.take_pending_turn() is None, true)
    assert_eq(
      agent_goal_event_count(
        server,
        "sess_goal_agent",
        "turn/completed",
        "stopReason",
        "end_turn",
      ),
      2,
    )

    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_goal\",\"sessionId\":\"sess_goal_cancel\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_cancel\",\"objective\":\"取消目标\"}}",
    )
    let cancel_job = agent_goal_run_turn_until_end(
      server,
      "sess_goal_cancel",
      "开始并取消",
    )
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"turn/interrupt\",\"params\":{\"sessionId\":\"sess_goal_cancel\",\"turnId\":\"" +
      cancel_job.turn_id +
      "\"}}",
    )
    @agent.run_turn(server, cancel_job)
    assert_eq(provider_requests, 2)
    assert_eq(server.take_pending_turn() is None, true)
    assert_eq(
      agent_goal_event_count(
        server,
        "sess_goal_cancel",
        "turn/completed",
        "stopReason",
        "cancelled",
      ),
      1,
    )

    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_goal\",\"sessionId\":\"sess_goal_queue\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_queue\",\"objective\":\"待取消队列目标\"}}",
    )
    let queue_job = agent_goal_run_turn_until_end(
      server,
      "sess_goal_queue",
      "排队开始",
    )
    @agent.run_turn(server, queue_job)
    assert_eq(provider_requests, 3)
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"goal/pause\",\"params\":{\"sessionId\":\"sess_goal_queue\"}}",
    )
    assert_eq(server.take_pending_turn() is None, true)
    let resumed = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_goal_queue\",\"input\":{\"text\":\"暂停后用户回合\"}}}",
    )
    assert_eq(
      agent_goal_json_field(agent_goal_json_field(resumed, "result"), "accepted"),
      Json::boolean(true),
    )
    let _ = server.take_pending_turn()

    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_goal\",\"sessionId\":\"sess_goal_clear\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_clear\",\"objective\":\"待清除续跑目标\"}}",
    )
    let clear_job = agent_goal_run_turn_until_end(
      server,
      "sess_goal_clear",
      "准备清除",
    )
    @agent.run_turn(server, clear_job)
    assert_eq(provider_requests, 4)
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":16,\"method\":\"goal/clear\",\"params\":{\"sessionId\":\"sess_goal_clear\"}}",
    )
    assert_eq(server.take_pending_turn() is None, true)
    let after_clear = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":17,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_goal_clear\",\"input\":{\"text\":\"清除后用户回合\"}}}",
    )
    assert_eq(
      agent_goal_json_field(agent_goal_json_field(after_clear, "result"), "accepted"),
      Json::boolean(true),
    )
    let _ = server.take_pending_turn()
  })
}

async test "run_turn_chain consumes goal continuation and stops when paused" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let holder : Array[@protocol.Server?] = [None]
    let mut provider_requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        provider_requests = provider_requests + 1
        if provider_requests == 2 {
          match holder[0] {
            Some(server_ref) => {
              let _ = server_ref.handle_line(
                "{\"jsonrpc\":\"2.0\",\"id\":99,\"method\":\"goal/pause\",\"params\":{\"sessionId\":\"sess_goal_chain\"}}",
              )
            }
            None => ()
          }
        }
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"content\":\"链推进\"}}]}\n\n",
        )
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-goal-chain-root-")
    let workspace = @fs.tmpdir(prefix="moder-goal-chain-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let server = @protocol.Server::new("0.1.0", "win32", "x64", session_root, true)
    holder[0] = Some(server)
    let _ = agent_goal_line(server, agent_goal_init_line(workspace_norm))
    let _ = agent_goal_line(server, agent_goal_provider_line(port))
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_goal\",\"sessionId\":\"sess_goal_chain\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_chain\",\"objective\":\"链式完成目标\"}}",
    )
    let job = agent_goal_run_turn_until_end(
      server,
      "sess_goal_chain",
      "开始链目标",
    )
    let ok = @agent.run_turn_chain(server, job)
    assert_eq(ok, true)
    assert_eq(provider_requests, 2)
    assert_eq(server.take_pending_turn() is None, true)
    assert_eq(
      agent_goal_event_count(
        server,
        "sess_goal_chain",
        "turn/completed",
        "stopReason",
        "end_turn",
      ),
      2,
    )
    let mut saw_paused_goal = false
    for event in server.events("sess_goal_chain") {
      if event.method_name == "goal/updated" {
        match event.data {
          Object(map) =>
            match map.get("goal") {
              Some(Object(goal)) =>
                match goal.get("status") {
                  Some(String(value)) =>
                    if value == "paused" {
                      saw_paused_goal = true
                    }
                  _ => ()
                }
              _ => ()
            }
          _ => ()
        }
      }
    }
    assert_eq(saw_paused_goal, true)
  })
}

async test "goal continuation hooks apply context update timestamp emit frames and block" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut provider_requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        provider_requests = provider_requests + 1
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"content\":\"钩子完成\"}}]}\n\n",
        )
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-goal-hook-root-")
    let workspace = @fs.tmpdir(prefix="moder-goal-hook-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let moder_dir = @platform.path_join(workspace_norm, ".moder")
    @fs.mkdir(moder_dir, recursive=true, allow_existing=true)
    let script = @platform.path_join(moder_dir, "goal_hook.cjs")
    @fs.write_text(script, agent_goal_hook_script())
    let hooks_file = @platform.path_join(moder_dir, "hooks.json")
    @fs.write_text(hooks_file, agent_goal_hooks_json(script, "allow"))
    let frames : Array[String] = []
    let sink : @protocol.FrameSink = async fn(text : String) {
      @async.sleep(0)
      frames.push(text)
    }
    let server = @protocol.Server::with_sink(
      "0.1.0",
      "win32",
      "x64",
      session_root,
      true,
      sink,
    )
    let _ = agent_goal_line(server, agent_goal_init_line(workspace_norm))
    let _ = agent_goal_line(server, agent_goal_provider_line(port))
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"workspace/configure\",\"params\":{\"hooksTrusted\":true}}",
    )
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_goal\",\"sessionId\":\"sess_goal_hook\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let goal_set = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_hook\",\"objective\":\"钩子目标\"}}",
    )
    let before = agent_goal_number_field(
      agent_goal_json_field(agent_goal_json_field(goal_set, "result"), "goal"),
      "updatedAt",
    )
    let first_job = agent_goal_run_turn_until_end(
      server,
      "sess_goal_hook",
      "开始钩子",
    )
    @agent.run_turn(server, first_job)
    assert_eq(provider_requests, 1)
    let hook_job = match server.take_pending_turn() {
      Some(job) => job
      None => fail("allowed goal hook must still queue continuation")
    }
    assert_eq(hook_job.goal_continuation, true)
    assert_eq(hook_job.text, "钩子目标")
    assert_eq(hook_job.system_text.contains("Hook context:\nGOAL_CTX"), true)
    let goal_get = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_goal_hook\"}}",
    )
    let after_updated = agent_goal_number_field(
      agent_goal_json_field(agent_goal_json_field(goal_get, "result"), "goal"),
      "updatedAt",
    )
    assert_eq(after_updated > before, true)
    let mut saw_hook_frame = false
    for frame in frames {
      if frame.contains("\"method\":\"goal/updated\"") &&
        frame.contains("钩子目标") {
        saw_hook_frame = true
      }
    }
    assert_eq(saw_hook_frame, true)
    assert_eq(
      agent_goal_event_count(
        server,
        "sess_goal_hook",
        "hook/audited",
        "",
        "",
      ) >= 1,
      true,
    )
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"goal/pause\",\"params\":{\"sessionId\":\"sess_goal_hook\"}}",
    )
    assert_eq(server.take_pending_turn() is None, true)

    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_goal\",\"sessionId\":\"sess_goal_blocked\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    @fs.write_text(hooks_file, agent_goal_hooks_json(script, "block"))
    let blocked_set = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_blocked\",\"objective\":\"阻断目标\"}}",
    )
    let blocked_before = agent_goal_number_field(
      agent_goal_json_field(agent_goal_json_field(blocked_set, "result"), "goal"),
      "updatedAt",
    )
    let blocked_job = agent_goal_run_turn_until_end(
      server,
      "sess_goal_blocked",
      "开始阻断",
    )
    @agent.run_turn(server, blocked_job)
    assert_eq(provider_requests, 2)
    assert_eq(server.take_pending_turn() is None, true)
    let blocked_get = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_goal_blocked\"}}",
    )
    let blocked_goal = agent_goal_json_field(
      agent_goal_json_field(blocked_get, "result"),
      "goal",
    )
    assert_eq(agent_goal_string_field(blocked_goal, "status"), "active")
    let blocked_after = agent_goal_number_field(blocked_goal, "updatedAt")
    assert_eq(blocked_after > blocked_before, true)
    assert_eq(
      agent_goal_event_count(
        server,
        "sess_goal_blocked",
        "goal/updated",
        "",
        "",
      ) >= 1,
      true,
    )
    let mut saw_blocked_frame = false
    for frame in frames {
      if frame.contains("\"method\":\"goal/updated\"") &&
        frame.contains("阻断目标") {
        saw_blocked_frame = true
      }
    }
    assert_eq(saw_blocked_frame, true)
  })
}

async test "slow goal continuation hook with pause does not overwrite paused goal" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut provider_requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        provider_requests = provider_requests + 1
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"content\":\"慢钩子完成\"}}]}\n\n",
        )
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-goal-race-root-")
    let workspace = @fs.tmpdir(prefix="moder-goal-race-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let moder_dir = @platform.path_join(workspace_norm, ".moder")
    @fs.mkdir(moder_dir, recursive=true, allow_existing=true)
    let script = @platform.path_join(moder_dir, "goal_hook.cjs")
    @fs.write_text(script, agent_goal_hook_script())
    let hooks_file = @platform.path_join(moder_dir, "hooks.json")
    @fs.write_text(hooks_file, agent_goal_hooks_json(script, "slow"))
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      session_root,
      true,
    )
    let _ = agent_goal_line(server, agent_goal_init_line(workspace_norm))
    let _ = agent_goal_line(server, agent_goal_provider_line(port))
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"workspace/configure\",\"params\":{\"hooksTrusted\":true}}",
    )
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_goal\",\"sessionId\":\"sess_goal_race\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_race\",\"objective\":\"竞态目标\"}}",
    )
    let job = agent_goal_run_turn_until_end(
      server,
      "sess_goal_race",
      "启动慢钩子",
    )
    let mut paused = false
    group.spawn_bg(no_wait=true, async fn() {
      @async.sleep(80)
      let _ = agent_goal_line(
        server,
        "{\"jsonrpc\":\"2.0\",\"id\":30,\"method\":\"goal/pause\",\"params\":{\"sessionId\":\"sess_goal_race\"}}",
      )
      paused = true
    })
    @agent.run_turn(server, job)
    assert_eq(paused, true)
    assert_eq(provider_requests, 1)
    assert_eq(server.take_pending_turn() is None, true)
    let goal_get = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":31,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_goal_race\"}}",
    )
    assert_eq(
      agent_goal_string_field(
        agent_goal_json_field(
          agent_goal_json_field(goal_get, "result"),
          "goal",
        ),
        "status",
      ),
      "paused",
    )
  })
}

async test "goal does not queue on provider error or no progress" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut budget_requests = 0
    let mut retry_budget_requests = 0
    let mut compact_budget_requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body = conn.text.read_all()
        if body.contains("trigger-request-budget") {
          budget_requests = budget_requests + 1
          conn.send_response(200, "OK")
          conn.text.write(
            agent_goal_tool_delta(
              "call_budget",
              "read_file",
              "{\"path\":\"missing-budget.txt\"}",
            ),
          )
          conn.text.write("data: [DONE]\n\n")
          conn.end_response()
        } else if body.contains("trigger-retry-budget") {
          retry_budget_requests = retry_budget_requests + 1
          conn.send_response(500, "Internal Server Error")
          conn.end_response()
        } else if body.contains("trigger-compact-budget") {
          compact_budget_requests = compact_budget_requests + 1
          conn.send_response(200, "OK")
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n",
          )
          conn.text.write("data: [DONE]\n\n")
          conn.end_response()
        } else if body.contains("trigger-provider-error") {
          conn.send_response(400, "Bad Request")
          conn.end_response()
        } else if body.contains("trigger-max-steps") {
          conn.send_response(200, "OK")
          conn.text.write(
            agent_goal_tool_delta(
              "call_max_step",
              "read_file",
              "{\"path\":\"missing-max-step.txt\"}",
            ),
          )
          conn.text.write("data: [DONE]\n\n")
          conn.end_response()
        } else {
          conn.send_response(200, "OK")
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n",
          )
          conn.text.write("data: [DONE]\n\n")
          conn.end_response()
        }
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-goal-stop-root-")
    let workspace = @fs.tmpdir(prefix="moder-goal-stop-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      session_root,
      true,
    )
    let _ = agent_goal_line(server, agent_goal_init_line(workspace_norm))
    let _ = agent_goal_line(server, agent_goal_provider_line(port))
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_goal\",\"sessionId\":\"sess_goal_error\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let error_set = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_error\",\"objective\":\"错误目标\"}}",
    )
    let error_before = agent_goal_number_field(
      agent_goal_json_field(agent_goal_json_field(error_set, "result"), "goal"),
      "updatedAt",
    )
    let error_job = agent_goal_run_turn_until_end(
      server,
      "sess_goal_error",
      "trigger-provider-error",
    )
    @agent.run_turn(server, error_job)
    assert_eq(
      agent_goal_event_count(
        server,
        "sess_goal_error",
        "turn/completed",
        "stopReason",
        "error",
      ),
      1,
    )
    assert_eq(server.take_pending_turn() is None, true)
    let error_get = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_goal_error\"}}",
    )
    let error_goal = agent_goal_json_field(
      agent_goal_json_field(error_get, "result"),
      "goal",
    )
    assert_eq(agent_goal_string_field(error_goal, "status"), "active")
    assert_eq(agent_goal_number_field(error_goal, "updatedAt") == error_before, true)

    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_goal\",\"sessionId\":\"sess_goal_max\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let max_set = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_max\",\"objective\":\"步数目标\"}}",
    )
    let max_before = agent_goal_number_field(
      agent_goal_json_field(agent_goal_json_field(max_set, "result"), "goal"),
      "updatedAt",
    )
    let max_job = agent_goal_run_turn_until_end(
      server,
      "sess_goal_max",
      "trigger-max-steps",
    )
    @agent.run_turn(server, max_job)
    assert_eq(
      agent_goal_event_count(
        server,
        "sess_goal_max",
        "turn/completed",
        "stopReason",
        "error",
      ),
      1,
    )
    assert_eq(server.take_pending_turn() is None, true)
    let max_get = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_goal_max\"}}",
    )
    let max_goal = agent_goal_json_field(
      agent_goal_json_field(max_get, "result"),
      "goal",
    )
    assert_eq(agent_goal_string_field(max_goal, "status"), "paused")
    assert_eq(agent_goal_number_field(max_goal, "updatedAt") > max_before, true)

    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_goal\",\"sessionId\":\"sess_goal_budget\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_budget\",\"objective\":\"请求预算\",\"limits\":{\"maxModelRequests\":1}}}",
    )
    let budget_job = agent_goal_run_turn_until_end(server, "sess_goal_budget", "trigger-request-budget")
    @agent.run_turn(server, budget_job)
    assert_eq(budget_requests, 1)
    assert_eq(
      agent_goal_event_count(server, "sess_goal_budget", "turn/completed", "stopReason", "error"),
      1,
    )
    let budget_get = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_goal_budget\"}}",
    )
    let budget_goal = agent_goal_json_field(agent_goal_json_field(budget_get, "result"), "goal")
    assert_eq(agent_goal_string_field(budget_goal, "status"), "paused")

    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_goal\",\"sessionId\":\"sess_goal_retry_budget\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_retry_budget\",\"objective\":\"重试请求预算\",\"limits\":{\"maxModelRequests\":1}}}",
    )
    let retry_job = agent_goal_run_turn_until_end(server, "sess_goal_retry_budget", "trigger-retry-budget")
    @agent.run_turn(server, retry_job)
    assert_eq(retry_budget_requests, 1)
    assert_eq(
      agent_goal_event_count(server, "sess_goal_retry_budget", "turn/completed", "stopReason", "error"),
      1,
    )
    let retry_get = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_goal_retry_budget\"}}",
    )
    let retry_goal = agent_goal_json_field(agent_goal_json_field(retry_get, "result"), "goal")
    assert_eq(agent_goal_string_field(retry_goal, "status"), "paused")
    assert_eq(
      agent_goal_string_field(agent_goal_json_field(retry_goal, "budget"), "limit"),
      "maxModelRequests",
    )

    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_goal\",\"sessionId\":\"sess_goal_compact_budget\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_goal_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":16,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_compact_budget\",\"objective\":\"压缩请求预算\",\"limits\":{\"maxModelRequests\":1}}}",
    )
    let compact_job = agent_goal_run_turn_until_end(server, "sess_goal_compact_budget", "trigger-compact-budget")
    @agent.run_turn(server, compact_job)
    assert_eq(compact_budget_requests, 1)
    assert_eq(server.take_pending_turn() is None, true)
    let compact_response = match server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":17,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_goal_compact_budget\"}}",
    ) {
      Some(text) => agent_goal_parse(text)
      None =>
        match server.take_pending_compact() {
          Some(job) => server.complete_compact_job(job)
          None => fail("expected pending compact job")
        }
    }
    assert_eq(compact_response.stringify().contains("-32005"), true)
    assert_eq(compact_budget_requests, 1)
  })
}

async test "goal continuation skips when an active turn already exists" {
  let session_root = @fs.tmpdir(prefix="moder-goal-busy-root-")
  let workspace = @fs.tmpdir(prefix="moder-goal-busy-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [session_root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    session_root,
    true,
  )
  let _ = agent_goal_line(server, agent_goal_init_line(workspace_norm))
  let _ = agent_goal_line(server, agent_goal_provider_line(1))
  let _ = agent_goal_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_goal\",\"sessionId\":\"sess_goal_busy\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let busy_set = agent_goal_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_busy\",\"objective\":\"忙碌目标\"}}",
  )
  let busy_before = agent_goal_number_field(
    agent_goal_json_field(agent_goal_json_field(busy_set, "result"), "goal"),
    "updatedAt",
  )
  let job = agent_goal_run_turn_until_end(
    server,
    "sess_goal_busy",
    "占用回合",
  )
  server.schedule_goal_continuation("sess_goal_busy", job.session_generation)
  assert_eq(server.take_pending_turn() is None, true)
  let busy_get = agent_goal_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_goal_busy\"}}",
  )
  let busy_goal = agent_goal_json_field(
    agent_goal_json_field(busy_get, "result"),
    "goal",
  )
  assert_eq(agent_goal_number_field(busy_goal, "updatedAt") == busy_before, true)
}
