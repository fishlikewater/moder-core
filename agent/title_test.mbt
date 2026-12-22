fn agent_title_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn agent_title_parse(text : String) -> Json {
  try @json.parse(text) catch { _ => abort("agent title test invalid json") }
}

async fn agent_title_line(server : @protocol.Server, line : String) -> Json {
  match server.handle_line(line) {
    Some(text) => agent_title_parse(text)
    None => abort("agent title test expected response")
  }
}

fn agent_title_field(value : Json, key : String) -> Json {
  match value {
    Object(map) =>
      match map.get(key) {
        Some(field) => field
        None => abort("agent title test missing field: " + key)
      }
    _ => abort("agent title test expected object for: " + key)
  }
}

fn agent_title_string(value : Json, key : String) -> String {
  match agent_title_field(value, key) {
    String(text) => text
    _ => abort("agent title test expected string for: " + key)
  }
}

async fn agent_title_start_turn(
  server : @protocol.Server,
  session_id : String,
  text : String,
  id : Int,
) -> @protocol.TurnJob? {
  let frame = agent_title_obj([
    ("jsonrpc", Json::string("2.0")),
    ("id", Json::number(id.to_double(), repr=id.to_string())),
    ("method", Json::string("turn/start")),
    (
      "params",
      agent_title_obj([
        ("sessionId", Json::string(session_id)),
        (
          "input",
          agent_title_obj([("text", Json::string(text))]),
        ),
      ]),
    ),
  ]).stringify()
  let response = agent_title_line(server, frame)
  match response {
    Object(_) => server.take_pending_turn()
    _ => None
  }
}

async test "run_turn enqueues title generation only after successful default root turn" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[String] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body = conn.text.read_all()
        captured.push(body)
        if body.contains("Generate a concise title for this coding session.") {
          conn.send_response(200, "OK")
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"{\\\"title\\\":\\\"登录页标题\\\"}\"}}]}\n\n",
          )
          conn.text.write("data: [DONE]\n\n")
          conn.end_response()
        } else if body.contains("__title_fail_turn__") {
          conn.send_response(400, "Bad Request")
          conn.text.write("{\"error\":{\"message\":\"turn failed\"}}")
          conn.end_response()
        } else {
          conn.send_response(200, "OK")
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"主回复\"}}]}\n\n",
          )
          conn.text.write("data: [DONE]\n\n")
          conn.end_response()
        }
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-agent-title-root-")
    let workspace = @fs.tmpdir(prefix="moder-agent-title-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let server = @protocol.Server::new("0.1.0", "win32", "x64", session_root, true)
    let init_line = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_title\",\"root\":\"" +
      workspace_norm +
      "\"}}}"
    let _ = agent_title_line(server, init_line)
    let provider_line = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-agent-title-secret\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}"
    let _ = agent_title_line(server, provider_line)
    let _ = agent_title_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_title\",\"sessionId\":\"sess_agent_title\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
    )
    let _ = agent_title_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_title\",\"sessionId\":\"sess_agent_off\",\"titleGenerationEnabled\":false,\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
    )
    let _ = agent_title_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_title\",\"sessionId\":\"sess_agent_fail\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
    )

    let job = match agent_title_start_turn(server, "sess_agent_title", "帮我实现登录页", 6) {
      Some(value) => value
      None => fail("turn should be queued")
    }
    @agent.run_turn(server, job)
    let title_job = match server.take_pending_title() {
      Some(value) => value
      None => fail("successful default root turn should enqueue title job")
    }
    assert_eq(title_job.session_id, "sess_agent_title")
    assert_eq(title_job.user_text, "帮我实现登录页")
    assert_eq(captured.length(), 1)
    @protocol.run_title_generation(server, title_job)
    assert_eq(captured.length(), 2)
    let loaded = agent_title_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_agent_title\"}}",
    )
    let session = agent_title_field(agent_title_field(loaded, "result"), "session")
    assert_eq(agent_title_string(session, "title"), "登录页标题")
    assert_eq(agent_title_string(session, "titleSource"), "generated")

    let off_job = match agent_title_start_turn(server, "sess_agent_off", "禁用标题的回合", 8) {
      Some(value) => value
      None => fail("disabled turn should be queued")
    }
    @agent.run_turn(server, off_job)
    assert_eq(server.take_pending_title() is None, true)

    let fail_job = match agent_title_start_turn(server, "sess_agent_fail", "__title_fail_turn__", 9) {
      Some(value) => value
      None => fail("failing turn should be queued")
    }
    @agent.run_turn(server, fail_job)
    assert_eq(server.take_pending_title() is None, true)
    let fail_loaded = agent_title_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_agent_fail\"}}",
    )
    let fail_session = agent_title_field(agent_title_field(fail_loaded, "result"), "session")
    assert_eq(agent_title_string(fail_session, "title"), "New session")
    assert_eq(agent_title_string(fail_session, "titleSource"), "default")
  })
}
