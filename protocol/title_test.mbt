fn title_test_field(value : Json, key : String) -> Json {
  match value {
    Object(obj) =>
      match obj.get(key) {
        Some(field) => field
        None => abort("missing title test field: " + key)
      }
    _ => abort("expected object in title test: " + key)
  }
}

fn title_test_string(value : Json, key : String) -> String {
  match title_test_field(value, key) {
    String(text) => text
    _ => abort("expected string in title test: " + key)
  }
}

fn title_test_bool(value : Json, key : String) -> Bool {
  match title_test_field(value, key) {
    True => true
    False => false
    _ => abort("expected bool in title test: " + key)
  }
}

fn title_test_provider(base_url : String) -> @model.ProviderConfig {
  {
    id: "p1",
    kind: "openai-compatible",
    base_url: base_url,
    api_key: "sk-title-test-secret",
    models: [
      { id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false },
    ],
    headers: Map([]),
  }
}

fn title_test_session_updated_has(
  server : @protocol.Server,
  session_id : String,
  title : String,
  source : String,
) -> Bool {
  for event in server.events(session_id) {
    if event.method_name == "session/updated" {
      match event.data {
        Object(data) =>
          match data.get("session") {
            Some(Object(session)) =>
              match session.get("title") {
                Some(String(actual_title)) =>
                  match session.get("titleSource") {
                    Some(String(actual_source)) =>
                      if actual_title == title && actual_source == source {
                        return true
                      }
                    _ => ()
                  }
                _ => ()
              }
            _ => ()
          }
        _ => ()
      }
    }
  }
  false
}

async fn title_test_completed_turn_job(
  server : @protocol.Server,
  session_id : String,
  text : String,
) -> @protocol.TurnJob? {
  let start_line = "{\"jsonrpc\":\"2.0\",\"id\":300,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"" +
    session_id +
    "\",\"input\":{\"text\":\"" +
    text +
    "\"}}}"
  let started = run_line(server, start_line)
  match started {
    Object(_) => ()
    _ => return None
  }
  match server.take_pending_turn() {
    Some(job) => {
      server.complete_turn_for(job.session_id, job.turn_id, job.session_generation)
      Some(job)
    }
    None => None
  }
}

test "title sanitization parses json and cleans plain text" {
  @test.assert_eq(@protocol.sanitize_generated_title("{\"title\":\"修复登录页\"}"), Some("修复登录页"))
  @test.assert_eq(@protocol.sanitize_generated_title("```json\n{\"title\":\"  \\\"API 认证\\\"。 \"}\n```"), Some("API 认证"))
  @test.assert_eq(@protocol.sanitize_generated_title("Title: **登录修复**\n补充说明"), Some("登录修复"))
  @test.assert_eq(@protocol.sanitize_generated_title("   \n\t  "), None)
  let long_title = "测".repeat(120)
  match @protocol.sanitize_generated_title(long_title) {
    Some(value) => @test.assert_eq(value.length(), 100)
    None => fail("long title should keep 100 chars")
  }
}

async test "session title options and setTitle persist custom source" {
  let (server, root) = temp_session_server("moder-protocol-title-meta-")
  defer {
    @async.protect_from_cancel(async fn() {
      cleanup_root(root)
    })
  }
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let default_created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_default\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
  )
  let default_session = title_test_field(title_test_field(default_created, "result"), "session")
  @test.assert_eq(title_test_string(default_session, "title"), "New session")
  @test.assert_eq(title_test_string(default_session, "titleSource"), "default")
  @test.assert_eq(title_test_bool(default_session, "titleGenerationEnabled"), true)

  let custom_created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_custom\",\"title\":\"显式标题\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
  )
  let custom_session = title_test_field(title_test_field(custom_created, "result"), "session")
  @test.assert_eq(title_test_string(custom_session, "titleSource"), "custom")
  @test.assert_eq(title_test_bool(custom_session, "titleGenerationEnabled"), true)

  let disabled_created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_disabled\",\"titleGenerationEnabled\":false,\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
  )
  let disabled_session = title_test_field(title_test_field(disabled_created, "result"), "session")
  @test.assert_eq(title_test_bool(disabled_session, "titleGenerationEnabled"), false)
  @test.assert_eq(title_test_string(disabled_session, "titleSource"), "default")

  let child_created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_child\",\"kind\":\"background\",\"parentSessionId\":\"sess_default\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let child_session = title_test_field(title_test_field(child_created, "result"), "session")
  @test.assert_eq(title_test_bool(child_session, "titleGenerationEnabled"), false)

  let invalid_flag = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_bad_flag\",\"titleGenerationEnabled\":\"yes\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  @test.assert_eq(json_error_code(invalid_flag), -32602)
  @test.assert_eq(
    json_string_field(title_test_field(json_error(invalid_flag), "data"), "field"),
    "titleGenerationEnabled",
  )

  let empty_title = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/setTitle\",\"params\":{\"sessionId\":\"sess_default\",\"title\":\"   \"}}",
  )
  @test.assert_eq(json_error_code(empty_title), -32602)
  @test.assert_eq(
    json_string_field(title_test_field(json_error(empty_title), "data"), "field"),
    "title",
  )
  let missing_session = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/setTitle\",\"params\":{\"sessionId\":\"sess_missing_title\",\"title\":\"标题\"}}",
  )
  @test.assert_eq(json_error_code(missing_session), -32001)

  let renamed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/setTitle\",\"params\":{\"sessionId\":\"sess_default\",\"title\":\"  手动重命名  \"}}",
  )
  let renamed_result = title_test_field(renamed, "result")
  @test.assert_eq(title_test_string(renamed_result, "title"), "手动重命名")
  @test.assert_eq(title_test_string(renamed_result, "titleSource"), "custom")
  let loaded = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_default\"}}",
  )
  let loaded_session = title_test_field(title_test_field(loaded, "result"), "session")
  @test.assert_eq(title_test_string(loaded_session, "title"), "手动重命名")
  @test.assert_eq(title_test_string(loaded_session, "titleSource"), "custom")
  let meta_text = @fs.read_text(root + "/sess_default/meta.json")
  @test.assert_eq(meta_text.contains("\"title\":\"手动重命名\""), true)
  @test.assert_eq(meta_text.contains("\"titleSource\":\"custom\""), true)
  @test.assert_eq(
    title_test_session_updated_has(server, "sess_default", "手动重命名", "custom"),
    true,
  )
}

async test "title generation updates default root session and respects custom or disabled titles" {
  let (server, root) = temp_session_server("moder-protocol-title-gen-")
  let _ = run_line(server, init_request(1))
  let captured : Array[String] = []
  let mut fail_title_request = false
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body = conn.text.read_all()
        captured.push(body)
        if fail_title_request {
          conn.send_response(400, "Bad Request")
          conn.text.write("{\"error\":{\"message\":\"bad title request\"}}")
          conn.end_response()
        } else {
          conn.send_response(200, "OK")
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"{\\\"title\\\":\\\"修复登录页按钮\\\"}\"}}]}\n\n",
          )
          conn.text.write("data: [DONE]\n\n")
          conn.end_response()
        }
      })
    })
    let base_url = "http://127.0.0.1:" + port.to_string() + "/v1"
    let provider = title_test_provider(base_url)
    let _ = run_line(server, provider_set_with_url(2, base_url, "sk-title-test-secret"))
    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cr\",\"sessionId\":\"sess_auto\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
    )
    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cr\",\"sessionId\":\"sess_custom_gen\",\"title\":\"自定义\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
    )
    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cr\",\"sessionId\":\"sess_off_gen\",\"titleGenerationEnabled\":false,\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
    )

    let auto_job = match title_test_completed_turn_job(server, "sess_auto", "帮我修复登录页按钮样式") {
      Some(job) => job
      None => fail("auto turn should start")
    }
    let custom_job = match title_test_completed_turn_job(server, "sess_custom_gen", "自定义会话输入") {
      Some(job) => job
      None => fail("custom turn should start")
    }
    let off_job = match title_test_completed_turn_job(server, "sess_off_gen", "禁用标题输入") {
      Some(job) => job
      None => fail("disabled turn should start")
    }
    server.maybe_enqueue_title_generation(
      "sess_custom_gen",
      custom_job.session_generation,
      custom_job.text,
      custom_job.model_id,
      provider,
    )
    server.maybe_enqueue_title_generation(
      "sess_off_gen",
      off_job.session_generation,
      off_job.text,
      off_job.model_id,
      provider,
    )
    @test.assert_eq(server.take_pending_title() is None, true)

    server.maybe_enqueue_title_generation(
      "sess_auto",
      auto_job.session_generation,
      auto_job.text,
      auto_job.model_id,
      provider,
    )
    let title_job = match server.take_pending_title() {
      Some(job) => job
      None => fail("default root session should enqueue title job")
    }
    @test.assert_eq(title_job.session_id, "sess_auto")
    @test.assert_eq(captured.length(), 0)
    @protocol.run_title_generation(server, title_job)
    @test.assert_eq(captured.length(), 1)
    @test.assert_eq(captured[0].contains("Generate a concise title for this coding session."), true)
    @test.assert_eq(captured[0].contains("帮我修复登录页按钮样式"), true)

    let loaded = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_auto\"}}",
    )
    let session = title_test_field(title_test_field(loaded, "result"), "session")
    @test.assert_eq(title_test_string(session, "title"), "修复登录页按钮")
    @test.assert_eq(title_test_string(session, "titleSource"), "generated")
    @test.assert_eq(
      title_test_session_updated_has(server, "sess_auto", "修复登录页按钮", "generated"),
      true,
    )
    let meta_text = @fs.read_text(root + "/sess_auto/meta.json")
    @test.assert_eq(meta_text.contains("\"titleSource\":\"generated\""), true)

    let auto_job2 = match title_test_completed_turn_job(server, "sess_auto", "第二轮输入") {
      Some(job) => job
      None => fail("second turn should start")
    }
    server.maybe_enqueue_title_generation(
      "sess_auto",
      auto_job2.session_generation,
      auto_job2.text,
      auto_job2.model_id,
      provider,
    )
    @test.assert_eq(server.take_pending_title() is None, true)

    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cr\",\"sessionId\":\"sess_rename_race\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
    )
    let race_job = match title_test_completed_turn_job(server, "sess_rename_race", "重命名竞争输入") {
      Some(job) => job
      None => fail("race turn should start")
    }
    server.maybe_enqueue_title_generation(
      "sess_rename_race",
      race_job.session_generation,
      race_job.text,
      race_job.model_id,
      provider,
    )
    let race_title_job = match server.take_pending_title() {
      Some(job) => job
      None => fail("race session should enqueue title job")
    }
    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/setTitle\",\"params\":{\"sessionId\":\"sess_rename_race\",\"title\":\"用户手动标题\"}}",
    )
    let before_race = captured.length()
    @protocol.run_title_generation(server, race_title_job)
    @test.assert_eq(captured.length(), before_race)
    let race_loaded = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_rename_race\"}}",
    )
    let race_session = title_test_field(title_test_field(race_loaded, "result"), "session")
    @test.assert_eq(title_test_string(race_session, "title"), "用户手动标题")
    @test.assert_eq(title_test_string(race_session, "titleSource"), "custom")

    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cr\",\"sessionId\":\"sess_fail_title\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
    )
    let fail_job = match title_test_completed_turn_job(server, "sess_fail_title", "失败标题输入") {
      Some(job) => job
      None => fail("failure turn should start")
    }
    fail_title_request = true
    server.maybe_enqueue_title_generation(
      "sess_fail_title",
      fail_job.session_generation,
      fail_job.text,
      fail_job.model_id,
      provider,
    )
    let fail_title_job = match server.take_pending_title() {
      Some(job) => job
      None => fail("failure session should enqueue title job")
    }
    @protocol.run_title_generation(server, fail_title_job)
    let fail_loaded = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_fail_title\"}}",
    )
    let fail_session = title_test_field(title_test_field(fail_loaded, "result"), "session")
    @test.assert_eq(title_test_string(fail_session, "title"), "New session")
    @test.assert_eq(title_test_string(fail_session, "titleSource"), "default")

    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"session/delete\",\"params\":{\"sessionId\":\"sess_fail_title\"}}",
    )
    fail_title_request = false
    @protocol.run_title_generation(server, fail_title_job)
    let after_delete = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_fail_title\"}}",
    )
    @test.assert_eq(json_error_code(after_delete), -32001)
    @async.protect_from_cancel(async fn() {
      cleanup_root(root)
    })
  })
}
