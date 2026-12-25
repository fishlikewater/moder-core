fn agent_attach_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}


fn agent_attach_string_field(value : Json, key : String) -> String {
  match value {
    Object(map) =>
      match map.get(key) {
        Some(String(text)) => text
        _ => abort("missing string field: " + key)
      }
    _ => abort("expected object while reading field: " + key)
  }
}

fn agent_attach_user_content(captured : Json) -> String {
  match captured {
    Object(map) =>
      match map.get("messages") {
        Some(Array(messages)) => {
          let mut content = ""
          for message in messages {
            match message {
              Object(message_obj) => {
                let role = match message_obj.get("role") {
                  Some(String(value)) => value
                  _ => ""
                }
                if role == "user" {
                  match message_obj.get("content") {
                    Some(value) => content = value.stringify()
                    _ => ()
                  }
                }
              }
              _ => ()
            }
          }
          content
        }
        _ => ""
      }
    _ => ""
  }
}

async test "run_turn includes attachment metadata in event and model request" {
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
          "data: {\"choices\":[{\"delta\":{\"content\":\"附件完成\"}}]}\n\n",
        )
        conn.text.write(
          "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":17,\"completion_tokens\":3}}\n\n",
        )
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-attach-agent-root-")
    let workspace = @fs.tmpdir(prefix="moder-attach-agent-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    @fs.write_text(@platform.path_join(workspace_norm, "note.txt"), "note-body")
    @fs.write_text(@platform.path_join(workspace_norm, "data.bin"), "bin-body")
    @fs.write_text(@platform.path_join(workspace_norm, "pixel.png"), "hello")
    let expected_path = @platform.resolve_workspace_path(workspace_norm, "note.txt")
    let expected_bin_path = @platform.resolve_workspace_path(workspace_norm, "data.bin")
    let expected_image_path = @platform.resolve_workspace_path(workspace_norm, "pixel.png")
    let server = @protocol.Server::new("0.1.0", "win32", "x64", session_root, true)
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_attach\",\"root\":\"" +
      workspace_norm +
      "\"}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_attach\",\"sessionId\":\"sess_attach_agent\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let start = agent_attach_obj([
      ("jsonrpc", Json::string("2.0")),
      ("id", Json::number(4.0, repr="4")),
      ("method", Json::string("turn/start")),
      (
        "params",
        agent_attach_obj([
          ("sessionId", Json::string("sess_attach_agent")),
          (
            "input",
            agent_attach_obj([
              ("text", Json::string("查看附件")),
              (
                "attachments",
                Json::array([
                  agent_attach_obj([
                    ("kind", Json::string("file")),
                    ("path", Json::string("note.txt")),
                    ("mime", Json::string("text/plain")),
                    ("name", Json::string("note.txt")),
                  ]),
                  agent_attach_obj([
                    ("kind", Json::string("file")),
                    ("path", Json::string("data.bin")),
                  ]),
                  agent_attach_obj([
                    ("kind", Json::string("file")),
                    ("path", Json::string("pixel.png")),
                    ("mime", Json::string("image/png")),
                    ("name", Json::string("pixel.png")),
                  ]),
                ]),
              ),
            ]),
          ),
        ]),
      ),
    ]).stringify()
    let _ = server.handle_line(start)
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected attachment agent job")
    }
    @agent.run_turn(server, job)
    assert_eq(captured.length(), 1)
    assert_eq(captured[0].stringify().contains("data:image/png;base64,aGVsbG8="), true)
    let content = agent_attach_user_content(captured[0])
    assert_eq(content.contains("Attachments:"), true)
    assert_eq(
      content.contains("- note.txt (text/plain) [file]: " + expected_path),
      true,
    )
    assert_eq(
      content.contains(
        "- data.bin (application/octet-stream) [file]: " + expected_bin_path,
      ),
      true,
    )
    let mut found_attachments = false
    for event in server.events("sess_attach_agent") {
      if event.method_name == "turn/started" {
        match event.data {
          Object(map) =>
            match map.get("attachments") {
              Some(Array(items)) => {
                assert_eq(items.length(), 3)
                assert_eq(
                  agent_attach_string_field(items[0], "name"),
                  "note.txt",
                )
                assert_eq(
                  agent_attach_string_field(items[0], "path"),
                  expected_path,
                )
                assert_eq(
                  agent_attach_string_field(items[1], "name"),
                  "data.bin",
                )
                assert_eq(
                  agent_attach_string_field(items[1], "mime"),
                  "application/octet-stream",
                )
                assert_eq(
                  agent_attach_string_field(items[1], "path"),
                  expected_bin_path,
                )
                assert_eq(
                  agent_attach_string_field(items[2], "path"),
                  expected_image_path,
                )
                assert_eq(
                  agent_attach_string_field(items[2], "mime"),
                  "image/png",
                )
                assert_eq(items[2].stringify().contains("\"sizeBytes\":5"), true)
                found_attachments = true
              }
              _ => ()
            }
          _ => ()
        }
      }
    }
    assert_eq(found_attachments, true)
    let mut found_context = false
    for event in server.events("sess_attach_agent") {
      if event.method_name == "usage/updated" {
        if event.data.stringify().contains("\"source\":\"provider-usage\"") {
          found_context = true
        }
      }
    }
    assert_eq(found_context, true)
    let session_get = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_attach_agent\"}}",
    )
    match session_get {
      Some(text) => {
        let doc = @json.parse(text)
        match doc {
          Object(map) =>
            match map.get("result") {
              Some(result) =>
                assert_eq(
                  result.stringify().contains("\"source\":\"provider-usage\""),
                  true,
                )
              None => fail("session/get missing result")
            }
          _ => fail("session/get response must be an object")
        }
      }
      None => fail("session/get must return a response")
    }
  })
}
