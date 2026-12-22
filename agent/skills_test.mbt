fn skills_test_json_object(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn skills_tool_call_delta(call_id : String, tool_name : String, arguments : String) -> String {
  let tool_call = skills_test_json_object([
    ("index", Json::number(0.0, repr="0")),
    ("id", Json::string(call_id)),
    (
      "function",
      skills_test_json_object([
        ("name", Json::string(tool_name)),
        ("arguments", Json::string(arguments)),
      ]),
    ),
  ])
  let delta = skills_test_json_object([
    ("choices", Json::array([
      skills_test_json_object([
        ("delta", skills_test_json_object([
          ("tool_calls", Json::array([tool_call])),
        ])),
      ]),
    ])),
  ])
  "data: " + delta.stringify() + "\n\n"
}

fn skills_tool_names(captured : Json) -> Array[String] {
  let names : Array[String] = []
  match captured {
    Object(map) =>
      match map.get("tools") {
        Some(Array(tools)) => {
          for tool in tools {
            match tool {
              Object(tool_obj) =>
                match tool_obj.get("function") {
                  Some(Object(func)) =>
                    match func.get("name") {
                      Some(String(name)) => names.push(name)
                      _ => ()
                    }
                  _ => ()
                }
              _ => ()
            }
          }
        }
        _ => ()
      }
    _ => ()
  }
  names
}

fn skills_system_prompt(captured : Json) -> String {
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

fn skills_tool_messages(captured : Json) -> Array[String] {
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

async test "run_turn injects skills catalog and loads skill body on demand" {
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
            skills_tool_call_delta(
              "call_skill",
              "Skill",
              "{\"skill\":\"deploy\"}",
            ),
          )
        } else if provider_requests == 2 {
          conn.text.write(
            skills_tool_call_delta(
              "call_skill_missing",
              "Skill",
              "{\"skill\":\"missing\"}",
            ),
          )
        } else {
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"SKILL完成\"}}]}\n\n",
          )
        }
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-skills-agent-root-")
    let workspace = @fs.tmpdir(prefix="moder-skills-agent-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let skill_dir = @platform.path_join(workspace_norm, ".moder/skills/deploy")
    @fs.mkdir(skill_dir, recursive=true, allow_existing=true)
    @fs.write_text(
      @platform.path_join(skill_dir, "SKILL.md"),
      "---\nname: deploy\ndescription: Deploy checklist\nallowed-tools: [read_file, shell]\n---\n\nRUN-DEPLOY-STEPS\nSee checklist.md\n",
    )
    let server = @protocol.Server::new("0.1.0", "win32", "x64", session_root, true)
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_skill\",\"root\":\"" +
      workspace_norm +
      "\"}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_skill\",\"sessionId\":\"sess_skill\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"background\",\"parentSessionId\":\"sess_parent\"}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_skill\",\"input\":{\"text\":\"加载技能\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(job) => job
      None => fail("expected pending turn job")
    }
    @agent.run_turn(server, job)
    assert_eq(captured.length(), 3)
    let first_prompt = skills_system_prompt(captured[0])
    assert_true(
      first_prompt.contains(
        "Skills catalog:\nAvailable skills (load a skill with the Skill tool before using its instructions):\n- deploy: Deploy checklist",
      ),
    )
    let names = skills_tool_names(captured[0])
    assert_eq(names.contains("Skill"), true)
    let second_prompt = skills_system_prompt(captured[1])
    assert_false(second_prompt.contains("name: deploy\ndescription"))
    let tool_messages = skills_tool_messages(captured[1])
    assert_eq(tool_messages.length() > 0, true)
    let skill_result = tool_messages[tool_messages.length() - 1]
    assert_true(skill_result.contains("<skill_content name=\"deploy\">"))
    assert_true(skill_result.contains("RUN-DEPLOY-STEPS"))
    assert_true(skill_result.contains("Base directory for this skill: " + @platform.normalize_path(skill_dir)))
    assert_false(skill_result.contains("allowed-tools:"))
    let mut saw_started = false
    let mut saw_completed = false
    let mut saw_missing = false
    let mut saw_end_turn = false
    for event in server.events("sess_skill") {
      if event.method_name == "tool/started" {
        match event.data {
          Object(map) => {
            let tool = match map.get("tool") { Some(String(value)) => value; _ => "" }
            let source = match map.get("source") { Some(String(value)) => value; _ => "" }
            if tool == "Skill" && source == "builtin" {
              saw_started = true
            }
          }
          _ => ()
        }
      } else if event.method_name == "tool/completed" {
        match event.data {
          Object(map) => {
            let call_id = match map.get("callId") { Some(String(value)) => value; _ => "" }
            let ok = match map.get("ok") { Some(True) => true; _ => false }
            let output = match map.get("output") { Some(String(value)) => value; _ => "" }
            if call_id == "call_skill" {
              saw_completed = true
              assert_eq(ok, true)
              assert_true(output.contains("RUN-DEPLOY-STEPS"))
            } else if call_id == "call_skill_missing" {
              saw_missing = true
              assert_eq(ok, false)
              let error_code = match map.get("error") {
                Some(Object(error_map)) =>
                  match error_map.get("code") {
                    Some(String(value)) => value
                    _ => ""
                  }
                _ => ""
              }
              assert_eq(error_code, "skill_not_found")
            }
          }
          _ => ()
        }
      } else if event.method_name == "turn/completed" {
        match event.data {
          Object(map) =>
            match map.get("stopReason") {
              Some(String("end_turn")) => saw_end_turn = true
              _ => ()
            }
          _ => ()
        }
      }
    }
    assert_eq(saw_started, true)
    assert_eq(saw_completed, true)
    assert_eq(saw_missing, true)
    assert_eq(saw_end_turn, true)
  })
}

async test "run_turn hides Skill tool and catalog when workspace has no skills" {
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
          "data: {\"choices\":[{\"delta\":{\"content\":\"无技能\"}}]}\n\n",
        )
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-noskill-agent-root-")
    let workspace = @fs.tmpdir(prefix="moder-noskill-agent-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let server = @protocol.Server::new("0.1.0", "win32", "x64", session_root, true)
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_noskill\",\"root\":\"" +
      workspace_norm +
      "\"}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_noskill\",\"sessionId\":\"sess_noskill\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"root\"}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_noskill\",\"input\":{\"text\":\"普通回合\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(job) => job
      None => fail("expected pending turn job")
    }
    @agent.run_turn(server, job)
    assert_eq(captured.length(), 1)
    assert_false(skills_system_prompt(captured[0]).contains("Skills catalog:"))
    assert_eq(skills_tool_names(captured[0]).contains("Skill"), false)
  })
}
