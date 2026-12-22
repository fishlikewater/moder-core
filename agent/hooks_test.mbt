fn agent_hooks_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn agent_hooks_num(value : Int) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

fn agent_hooks_script() -> String {
  let lines : Array[String] = [
    "const fs = require('fs');",
    "let input = '';",
    "process.stdin.on('data', (chunk) => { input += chunk; });",
    "process.stdin.on('end', () => {",
    "  const action = process.argv[2] || 'allow';",
    "  const logPath = process.argv[3] || '';",
    "  let data = {};",
    "  try { data = JSON.parse(input); } catch (e) {}",
    "  if (logPath) { try { fs.appendFileSync(logPath, JSON.stringify(data) + '\\n'); } catch (e) {} }",
    "  if (action === 'allow') { console.log(JSON.stringify({ additionalContext: 'CTX_' + data.hook_event_name })); }",
    "  else if (action === 'block') { console.log(JSON.stringify({ decision: 'block', reason: 'blocked-by-json' })); }",
    "});",
  ]
  let builder = StringBuilder()
  for line in lines {
    builder.write_string(line)
    builder.write_string("\n")
  }
  builder.to_string()
}

fn agent_hooks_cmd(script : String, action : String, log : String) -> Json {
  agent_hooks_obj([
    ("type", Json::string("command")),
    (
      "command",
      Json::string("node \"" + script + "\" " + action + " \"" + log + "\""),
    ),
  ])
}

fn agent_hooks_group(
  matcher : String,
  script : String,
  action : String,
  log : String,
) -> Json {
  let entries : Array[(String, Json)] = []
  if !matcher.is_empty() {
    entries.push(("matcher", Json::string(matcher)))
  }
  entries.push(("hooks", Json::array([agent_hooks_cmd(script, action, log)])))
  agent_hooks_obj(entries)
}

fn agent_hooks_config(
  script : String,
  log : String,
) -> String {
  let events = agent_hooks_obj([
    ("SessionStart", Json::array([
      agent_hooks_group("", script, "allow", log),
    ])),
    ("UserPromptSubmit", Json::array([
      agent_hooks_group("", script, "allow", log),
    ])),
    ("PreToolUse", Json::array([
      agent_hooks_group("shell", script, "block", log),
      agent_hooks_group("read_file", script, "allow", log),
    ])),
    ("PostToolUse", Json::array([
      agent_hooks_group("read_file", script, "allow", log),
    ])),
    ("PostToolUseFailure", Json::array([
      agent_hooks_group("read_file", script, "allow", log),
    ])),
    ("Stop", Json::array([
      agent_hooks_group("", script, "allow", log),
    ])),
  ])
  agent_hooks_obj([
    ("hooks", agent_hooks_obj([
      ("enabled", Json::boolean(true)),
      ("timeoutMs", agent_hooks_num(30000)),
      ("events", events),
    ])),
  ]).stringify()
}

fn agent_hooks_tool_call_delta(
  call_id : String,
  tool_name : String,
  arguments : String,
) -> String {
  let tool_call = agent_hooks_obj([
    ("index", Json::number(0.0, repr="0")),
    ("id", Json::string(call_id)),
    (
      "function",
      agent_hooks_obj([
        ("name", Json::string(tool_name)),
        ("arguments", Json::string(arguments)),
      ]),
    ),
  ])
  let delta = agent_hooks_obj([
    ("choices", Json::array([
      agent_hooks_obj([
        ("delta", agent_hooks_obj([
          ("tool_calls", Json::array([tool_call])),
        ])),
      ]),
    ])),
  ])
  "data: " + delta.stringify() + "\n\n"
}

fn agent_hooks_system_prompt(captured : Json) -> String {
  match captured {
    Object(map) =>
      match map.get("messages") {
        Some(Array(messages)) =>
          match messages[0] {
            Object(system_obj) =>
              match system_obj.get("content") {
                Some(String(content)) => content
                _ => ""
              }
            _ => ""
          }
        _ => ""
      }
    _ => ""
  }
}

fn agent_hooks_tool_messages(captured : Json) -> Array[String] {
  let contents : Array[String] = []
  match captured {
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
                if role == "tool" {
                  match message_obj.get("content") {
                    Some(String(value)) => contents.push(value)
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
  contents
}

async test "run_turn executes all hook lifecycle stages with block and contexts" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    let mut provider_requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body = conn.text.read_all()
        captured.push(@json.parse(body))
        provider_requests = provider_requests + 1
        conn.send_response(200, "OK")
        if provider_requests == 1 {
          conn.text.write(
            agent_hooks_tool_call_delta(
              "call_read",
              "read_file",
              "{\"path\":\"note.txt\"}",
            ),
          )
        } else if provider_requests == 2 {
          conn.text.write(
            agent_hooks_tool_call_delta(
              "call_shell",
              "shell",
              "{\"command\":\"echo SHOULD_NOT_RUN > blocked_marker.txt\"}",
            ),
          )
        } else if provider_requests == 3 {
          conn.text.write(
            agent_hooks_tool_call_delta(
              "call_missing",
              "read_file",
              "{\"path\":\"missing.txt\"}",
            ),
          )
        } else {
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"HOOK完成\"}}]}\n\n",
          )
        }
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-hooks-agent-root-")
    let workspace = @fs.tmpdir(prefix="moder-hooks-agent-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    @fs.write_text(@platform.path_join(workspace_norm, "note.txt"), "note-content")
    let moder_dir = @platform.path_join(workspace_norm, ".moder")
    @fs.mkdir(moder_dir, recursive=true, allow_existing=true)
    let script = @platform.path_join(moder_dir, "hook_action.cjs")
    @fs.write_text(script, agent_hooks_script())
    let log = @platform.path_join(moder_dir, "hook.log")
    @fs.write_text(@platform.path_join(moder_dir, "hooks.json"), agent_hooks_config(script, log))

    let server = @protocol.Server::new("0.1.0", "win32", "x64", session_root, true)
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_hooks\",\"root\":\"" +
      workspace_norm +
      "\"}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"workspace/configure\",\"params\":{\"hooksTrusted\":true}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_hooks\",\"sessionId\":\"sess_hooks_agent\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"root\"}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_hooks_agent\",\"input\":{\"text\":\"执行 hooks 生命周期\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(job) => job
      None => fail("expected pending turn job")
    }
    @agent.run_turn(server, job)
    assert_eq(captured.length(), 4)
    let prompt = agent_hooks_system_prompt(captured[0])
    assert_true(prompt.contains("Hook context:\nCTX_SessionStart"))
    assert_true(prompt.contains("Hook context:\nCTX_UserPromptSubmit"))
    let after_read = agent_hooks_tool_messages(captured[1])
    let read_result = after_read[after_read.length() - 1]
    assert_true(read_result.contains("note-content"))
    assert_true(read_result.contains("Hook context:\nCTX_PostToolUse"))
    let after_missing = agent_hooks_tool_messages(captured[3])
    let missing_result = after_missing[after_missing.length() - 1]
    assert_true(missing_result.contains("unable to read missing.txt"))
    assert_eq(
      try @fs.exists(@platform.path_join(workspace_norm, "blocked_marker.txt")) catch { _ => false },
      false,
    )

    let mut saw_read_ok = false
    let mut saw_shell_blocked = false
    let mut saw_missing_failed = false
    let mut saw_pre_allowed = false
    let mut saw_pre_blocked = false
    let mut saw_post_allowed = false
    let mut saw_post_failure = false
    let mut saw_session_start = false
    let mut saw_prompt = false
    let mut saw_stop = false
    for event in server.events("sess_hooks_agent") {
      if event.method_name == "hook/audited" {
        let event_name = match event.data {
          Object(map) =>
            match map.get("event") {
              Some(String(value)) => value
              _ => ""
            }
          _ => ""
        }
        let status = match event.data {
          Object(map) =>
            match map.get("status") {
              Some(String(value)) => value
              _ => ""
            }
          _ => ""
        }
        if event_name == "SessionStart" && status == "allowed" {
          saw_session_start = true
        } else if event_name == "UserPromptSubmit" && status == "allowed" {
          saw_prompt = true
        } else if event_name == "PreToolUse" && status == "allowed" {
          saw_pre_allowed = true
        } else if event_name == "PreToolUse" && status == "blocked" {
          saw_pre_blocked = true
        } else if event_name == "PostToolUse" && status == "allowed" {
          saw_post_allowed = true
        } else if event_name == "PostToolUseFailure" && status == "allowed" {
          saw_post_failure = true
        } else if event_name == "Stop" && status == "allowed" {
          let turn_id = match event.data {
            Object(map) =>
              match map.get("turnId") {
                Some(String(value)) => value
                _ => ""
              }
            _ => ""
          }
          if turn_id == job.turn_id {
            saw_stop = true
          }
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
            if call_id == "call_read" {
              assert_eq(ok, true)
              assert_true(output.contains("note-content"))
              assert_true(output.contains("Hook context:\nCTX_PostToolUse"))
              saw_read_ok = true
            } else if call_id == "call_shell" {
              assert_eq(ok, false)
              assert_eq(error_code, "hook_blocked")
              saw_shell_blocked = true
            } else if call_id == "call_missing" {
              assert_eq(ok, false)
              assert_eq(error_code, "file_not_found")
              assert_true(output.contains("Hook context:\nCTX_PostToolUseFailure"))
              saw_missing_failed = true
            }
          }
          _ => ()
        }
      }
    }
    assert_eq(saw_read_ok, true)
    assert_eq(saw_shell_blocked, true)
    assert_eq(saw_missing_failed, true)
    assert_eq(saw_pre_allowed, true)
    assert_eq(saw_pre_blocked, true)
    assert_eq(saw_post_allowed, true)
    assert_eq(saw_post_failure, true)
    assert_eq(saw_session_start, true)
    assert_eq(saw_prompt, true)
    assert_eq(saw_stop, true)
    let log_text = try @fs.read_text(log) catch { _ => "" }
    assert_true(log_text.contains("\"tool_name\":\"shell\""))
    assert_true(log_text.contains("\"tool_name\":\"read_file\""))
    assert_true(log_text.contains("\"hook_event_name\":\"Stop\""))
    assert_true(log_text.contains("\"responseText\":\"HOOK完成\""))
  })
}
