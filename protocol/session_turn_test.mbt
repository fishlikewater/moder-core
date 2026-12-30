async fn temp_session_server(prefix : String) -> (@protocol.Server, String) {
  let root = @fs.tmpdir(prefix=prefix)
  let server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    root,
    true,
  )
  (server, root)
}

async fn cleanup_root(root : String) -> Unit {
  let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
}

fn configure_provider_line(id : Int) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":" +
  id.to_string() +
  ",\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-test-secret\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024},{\"id\":\"m2\"}]}]}}"
}

async test "session methods persist and validate per contract" {
  let (server, root) = temp_session_server("moder-protocol-session-")
  defer {
    @async.protect_from_cancel(async fn() {
      cleanup_root(root)
    })
  }
  let init = run_line(server, init_request(1))
  @test.assert_eq(init is Object(_), true)
  let provider_set = run_line(server, configure_provider_line(2))
  let provider_result = json_field(provider_set, "result")
  @test.assert_eq(json_field(provider_result, "applied"), Json::boolean(true))
  @test.assert_eq(
    json_field(provider_result, "providers"),
    Json::array([Json::string("p1")]),
  )
  let create_line = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_test_1\",\"title\":\"修复登录页\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}"
  let created = run_line(server, create_line)
  let created_session = json_field(json_field(created, "result"), "session")
  @test.assert_eq(json_string_field(created_session, "sessionId"), "sess_test_1")
  @test.assert_eq(json_string_field(created_session, "status"), "idle")
  @test.assert_eq(json_string_field(created_session, "mode"), "build")
  @test.assert_eq(json_string_field(created_session, "kind"), "root")
  @test.assert_eq(json_field(created_session, "parentSessionId"), Json::null())
  @test.assert_eq(json_number_field(created_session, "lastSeq"), 0.0)
  @test.assert_eq(json_number_field(created_session, "createdAt") > 0.0, true)
  let duplicate = run_line(server, create_line)
  @test.assert_eq(json_error_code(duplicate), -32602)
  @test.assert_eq(
    json_string_field(json_field(json_error(duplicate), "data"), "field"),
    "sessionId",
  )
  let bad_mode = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/setMode\",\"params\":{\"sessionId\":\"sess_test_1\",\"mode\":\"turbo\"}}",
  )
  @test.assert_eq(json_error_code(bad_mode), -32602)
  @test.assert_eq(
    json_string_field(json_error(bad_mode), "message"),
    "invalid_params: mode must be one of plan|build|edit|yolo|guarded",
  )
  @test.assert_eq(
    json_string_field(json_field(json_error(bad_mode), "data"), "reason"),
    "expected one of plan|build|edit|yolo|guarded",
  )
  let missing_model = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/setModel\",\"params\":{\"sessionId\":\"sess_test_1\",\"providerId\":\"p_missing\",\"modelId\":\"m_missing\"}}",
  )
  @test.assert_eq(json_error_code(missing_model), -32006)
  @test.assert_eq(
    json_string_field(json_error(missing_model), "message"),
    "model_config_invalid: provider p_missing is not configured",
  )
  let set_mode = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/setMode\",\"params\":{\"sessionId\":\"sess_test_1\",\"mode\":\"plan\"}}",
  )
  @test.assert_eq(json_field(json_field(set_mode, "result"), "mode"), Json::string("plan"))
  let set_model = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/setModel\",\"params\":{\"sessionId\":\"sess_test_1\",\"providerId\":\"p1\",\"modelId\":\"m2\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(json_field(set_model, "result"), "model"), "modelId"),
    "m2",
  )
  let get = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_test_1\"}}",
  )
  let get_result = json_field(get, "result")
  @test.assert_eq(json_string_field(json_field(get_result, "session"), "mode"), "plan")
  @test.assert_eq(
    json_number_field(json_field(get_result, "usage"), "totalTokens"),
    0.0,
  )
  let listed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/list\",\"params\":{\"workspaceId\":\"ws_1\",\"limit\":1}}",
  )
  @test.assert_eq(
    json_field(json_field(listed, "result"), "sessions") is Array(items) && items.length() == 1,
    true,
  )
  let page1 = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_test_1\",\"fromSeq\":1,\"limit\":1}}",
  )
  let page1_result = json_field(page1, "result")
  @test.assert_eq(json_number_field(page1_result, "nextSeq"), 2.0)
  @test.assert_eq(json_field(page1_result, "hasMore"), Json::boolean(true))
  @test.assert_eq(json_number_field(page1_result, "lastDurableSeq"), 2.0)
  let all_events = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_test_1\",\"fromSeq\":1,\"limit\":20}}",
  )
  match json_field(json_field(all_events, "result"), "events") {
    Array(items) => {
      @test.assert_eq(items.length(), 2)
      let mut expected_seq = 1
      for item in items {
        @test.assert_eq(json_number_field(item, "seq"), expected_seq.to_double())
        @test.assert_eq(json_string_field(item, "method"), "session/updated")
        let snapshot = json_field(json_field(item, "data"), "session")
        @test.assert_eq(
          json_number_field(snapshot, "lastSeq"),
          expected_seq.to_double(),
        )
        @test.assert_eq(
          json_number_field(snapshot, "updatedAt"),
          json_number_field(item, "ts"),
        )
        expected_seq += 1
      }
    }
    _ => @test.fail("session/events must return events array")
  }
  let missing_model_session = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":16,\"method\":\"session/setModel\",\"params\":{\"sessionId\":\"sess_missing_model\",\"providerId\":\"p_missing\",\"modelId\":\"m_missing\"}}",
  )
  @test.assert_eq(json_error_code(missing_model_session), -32001)
  @test.assert_eq(
    json_string_field(json_error(missing_model_session), "message"),
    "session_not_found: sess_missing_model",
  )
  let load = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"session/load\",\"params\":{\"sessionId\":\"sess_test_1\"}}",
  )
  let replay = json_field(json_field(load, "result"), "replay")
  @test.assert_eq(json_string_field(replay, "status"), "ok")
  @test.assert_eq(json_number_field(replay, "lastSeq"), 2.0)
  let delete = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"session/delete\",\"params\":{\"sessionId\":\"sess_test_1\"}}",
  )
  @test.assert_eq(
    json_field(json_field(delete, "result"), "deleted"),
    Json::boolean(true),
  )
  let after_delete = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_test_1\"}}",
  )
  @test.assert_eq(json_error_code(after_delete), -32001)
  @test.assert_eq(
    json_string_field(json_error(after_delete), "message"),
    "session_not_found: sess_test_1",
  )
  let missing_mode = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"session/setMode\",\"params\":{\"sessionId\":\"sess_missing_mode\",\"mode\":\"plan\"}}",
  )
  @test.assert_eq(json_error_code(missing_mode), -32001)
}

async test "turn start conflict interrupt and model validation" {
  let (server, root) = temp_session_server("moder-protocol-turn-")
  defer {
    @async.protect_from_cancel(async fn() {
      cleanup_root(root)
    })
  }
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_turn_1\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let start = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_turn_1\",\"input\":{\"text\":\"你好\"}}}",
  )
  let start_result = json_field(start, "result")
  let turn_id = json_string_field(start_result, "turnId")
  @test.assert_eq(json_string_field(start_result, "sessionId"), "sess_turn_1")
  @test.assert_eq(json_field(start_result, "accepted"), Json::boolean(true))
  match server.take_pending_turn() {
    Some(job) => {
      @test.assert_eq(job.session_id, "sess_turn_1")
      @test.assert_eq(job.turn_id, turn_id)
      @test.assert_eq(job.model_id, "m1")
      @test.assert_eq(job.text, "你好")
    }
    None => @test.fail("turn/start must enqueue a turn job")
  }
  let conflict = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_turn_1\",\"input\":{\"text\":\"再来\"}}}",
  )
  @test.assert_eq(json_error_code(conflict), -32002)
  @test.assert_eq(
    json_string_field(json_error(conflict), "message"),
    "turn_conflict: session already has an active turn",
  )
  @test.assert_eq(
    json_string_field(json_field(json_error(conflict), "data"), "activeTurnId"),
    turn_id,
  )
  let wrong_interrupt = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"turn/interrupt\",\"params\":{\"sessionId\":\"sess_turn_1\",\"turnId\":\"turn_other\"}}",
  )
  @test.assert_eq(
    json_field(json_field(wrong_interrupt, "result"), "interrupted"),
    Json::boolean(false),
  )
  let interrupt = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"turn/interrupt\",\"params\":{\"sessionId\":\"sess_turn_1\",\"turnId\":\"" +
    turn_id +
    "\"}}",
  )
  @test.assert_eq(
    json_field(json_field(interrupt, "result"), "interrupted"),
    Json::boolean(true),
  )
  @test.assert_eq(
    server.is_turn_cancelled("sess_turn_1", turn_id),
    true,
  )
  server.complete_turn("sess_turn_1", turn_id)
  let idle_interrupt = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"turn/interrupt\",\"params\":{\"sessionId\":\"sess_turn_1\"}}",
  )
  @test.assert_eq(
    json_field(json_field(idle_interrupt, "result"), "interrupted"),
    Json::boolean(false),
  )
  let default_created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_no_model\"}}",
  )
  let default_model = json_field(
    json_field(json_field(default_created, "result"), "session"),
    "model",
  )
  @test.assert_eq(json_string_field(default_model, "providerId"), "p1")
  @test.assert_eq(json_string_field(default_model, "modelId"), "m1")
  let bad_turn_mode = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":17,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_turn_1\",\"input\":{\"text\":\"hi\"},\"mode\":\"turbo\"}}",
  )
  @test.assert_eq(json_error_code(bad_turn_mode), -32602)
  @test.assert_eq(
    json_string_field(json_error(bad_turn_mode), "message"),
    "invalid_params: mode must be one of plan|build|edit|yolo|guarded",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"config/providers/set\",\"params\":{\"providers\":[]}}",
  )
  let bad_model = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_no_model\",\"input\":{\"text\":\"hi\"}}}",
  )
  @test.assert_eq(json_error_code(bad_model), -32006)
  let missing_session = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_missing\",\"input\":{\"text\":\"hi\"}}}",
  )
  @test.assert_eq(json_error_code(missing_session), -32001)
  let bad_input = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_turn_1\",\"input\":{}}}",
  )
  @test.assert_eq(json_error_code(bad_input), -32602)
  let create_without_provider = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_no_provider\"}}",
  )
  @test.assert_eq(json_error_code(create_without_provider), -32006)
  @test.assert_eq(
    json_string_field(json_error(create_without_provider), "message"),
    "model_config_invalid: session has no configured model",
  )
}

async test "openai responses provider kind and system prompt override validate" {
  let (server, root) = temp_session_server("moder-protocol-responses-")
  defer {
    @async.protect_from_cancel(async fn() {
      cleanup_root(root)
    })
  }
  let _ = run_line(server, init_request(1))
  let provider_set = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_resp\",\"kind\":\"openai-responses\",\"baseUrl\":\"https://api.openai.com/v1\",\"apiKey\":\"sk-test-secret\",\"models\":[{\"id\":\"m_resp\",\"contextWindow\":128000,\"maxOutput\":4096}]}]}}",
  )
  @test.assert_eq(
    json_field(json_field(provider_set, "result"), "applied"),
    Json::boolean(true),
  )
  @test.assert_eq(
    json_field(json_field(provider_set, "result"), "providers").stringify(),
    "[\"p_resp\"]",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_resp\",\"sessionId\":\"sess_resp\",\"model\":{\"providerId\":\"p_resp\",\"modelId\":\"m_resp\"}}}",
  )
  let start = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_resp\",\"input\":{\"text\":\"use host prompt\"},\"systemContext\":{\"systemPrompt\":\"HOST_OVERRIDE_PROMPT\",\"instructions\":\"HOST_CONTEXT\"}}}",
  )
  let turn_id = json_string_field(json_field(start, "result"), "turnId")
  match server.take_pending_turn() {
    Some(job) => {
      @test.assert_eq(job.system_prompt, "HOST_OVERRIDE_PROMPT")
      @test.assert_eq(job.provider.kind, "openai-responses")
      @test.assert_eq(job.system_text.contains("HOST_CONTEXT"), true)
    }
    None => fail("expected responses override turn job")
  }
  server.complete_turn("sess_resp", turn_id)
  let invalid = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_resp\",\"input\":{\"text\":\"bad\"},\"systemContext\":{\"systemPrompt\":123}}}",
  )
  @test.assert_eq(json_error_code(invalid), -32602)
  @test.assert_eq(
    json_string_field(json_error(invalid), "message"),
    "invalid_params: systemContext.systemPrompt must be a string",
  )
  @test.assert_eq(
    json_string_field(json_field(json_error(invalid), "data"), "field"),
    "systemContext",
  )
}

async test "goal fork retry and edit control surface" {
  let (server, root) = temp_session_server("moder-protocol-control-")
  defer {
    @async.protect_from_cancel(async fn() {
      cleanup_root(root)
    })
  }
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_ctrl\",\"title\":\"控制面\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  @test.assert_eq(
    json_string_field(json_field(json_field(created, "result"), "session"), "sessionId"),
    "sess_ctrl",
  )
  let goal_set = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_ctrl\",\"objective\":\"完成登录修复\",\"replace\":false}}",
  )
  let goal_obj = json_field(json_field(goal_set, "result"), "goal")
  @test.assert_eq(json_string_field(goal_obj, "status"), "active")
  @test.assert_eq(json_string_field(goal_obj, "objective"), "完成登录修复")
  let goal_get = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_ctrl\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(json_field(goal_get, "result"), "goal"), "objective"),
    "完成登录修复",
  )
  let goal_conflict = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_ctrl\",\"objective\":\"另一个目标\",\"replace\":false}}",
  )
  @test.assert_eq(json_error_code(goal_conflict), -32002)
  @test.assert_eq(
    json_string_field(json_field(json_error(goal_conflict), "data"), "reason"),
    "goal_exists",
  )
  let goal_pause = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"goal/pause\",\"params\":{\"sessionId\":\"sess_ctrl\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(json_field(goal_pause, "result"), "goal"), "status"),
    "paused",
  )
  let restart_server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restart_server, init_request(1))
  let persisted = run_line(
    restart_server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_ctrl\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(json_field(persisted, "result"), "goal"), "status"),
    "paused",
  )
  let goal_resume = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"goal/resume\",\"params\":{\"sessionId\":\"sess_ctrl\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(json_field(goal_resume, "result"), "goal"), "status"),
    "active",
  )
  let goal_clear = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"goal/clear\",\"params\":{\"sessionId\":\"sess_ctrl\"}}",
  )
  @test.assert_eq(
    json_field(json_field(goal_clear, "result"), "cleared"),
    Json::boolean(true),
  )
  let cleared_get = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_ctrl\"}}",
  )
  match json_field(cleared_get, "result") {
    Object(result) => @test.assert_eq(result.contains("goal"), false)
    _ => @test.fail("session/get result must be an object")
  }
  let goal_clear_again = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"goal/clear\",\"params\":{\"sessionId\":\"sess_ctrl\"}}",
  )
  @test.assert_eq(
    json_field(json_field(goal_clear_again, "result"), "cleared"),
    Json::boolean(false),
  )
  let pause_no_goal = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"goal/pause\",\"params\":{\"sessionId\":\"sess_ctrl\"}}",
  )
  @test.assert_eq(json_error_code(pause_no_goal), -32002)
  @test.assert_eq(
    json_string_field(json_field(json_error(pause_no_goal), "data"), "reason"),
    "no_goal",
  )
  let missing_goal = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_missing\",\"objective\":\"x\"}}",
  )
  @test.assert_eq(json_error_code(missing_goal), -32001)
  let first_start = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":20,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_ctrl\",\"input\":{\"text\":\"第一轮\"}}}",
  )
  let first_turn = json_string_field(json_field(first_start, "result"), "turnId")
  let first_generation = match server.take_pending_turn() {
    Some(job) => {
      @test.assert_eq(job.text, "第一轮")
      job.session_generation
    }
    None => @test.fail("first turn job expected")
  }
  server.emit_event(
    "sess_ctrl",
    first_generation,
    "turn/started",
    Json::object(Map([
      ("turnId", Json::string(first_turn)),
      ("startedAt", @protocol.json_uint(@env.now())),
      ("inputText", Json::string("第一轮")),
    ])),
  )
  server.complete_turn_for("sess_ctrl", first_turn, first_generation)
  let second_start = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":21,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_ctrl\",\"input\":{\"text\":\"第二轮\"}}}",
  )
  let second_turn = json_string_field(json_field(second_start, "result"), "turnId")
  let second_generation = match server.take_pending_turn() {
    Some(job) => {
      @test.assert_eq(job.text, "第二轮")
      job.session_generation
    }
    None => @test.fail("second turn job expected")
  }
  server.emit_event(
    "sess_ctrl",
    second_generation,
    "turn/started",
    Json::object(Map([
      ("turnId", Json::string(second_turn)),
      ("startedAt", @protocol.json_uint(@env.now())),
      ("inputText", Json::string("第二轮")),
    ])),
  )
  server.complete_turn_for("sess_ctrl", second_turn, second_generation)
  let retry = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":22,\"method\":\"turn/retry\",\"params\":{\"sessionId\":\"sess_ctrl\",\"turnId\":\"" +
    first_turn +
    "\"}}",
  )
  let retry_turn = json_string_field(json_field(retry, "result"), "turnId")
  @test.assert_eq(
    json_field(json_field(retry, "result"), "accepted"),
    Json::boolean(true),
  )
  let retry_job = match server.take_pending_turn() {
    Some(job) => job
    None => @test.fail("retry must enqueue a turn job")
  }
  @test.assert_eq(retry_job.turn_id, retry_turn)
  @test.assert_eq(retry_job.text, "第一轮")
  server.emit_event(
    "sess_ctrl",
    retry_job.session_generation,
    "turn/started",
    Json::object(Map([
      ("turnId", Json::string(retry_turn)),
      ("startedAt", @protocol.json_uint(@env.now())),
      ("inputText", Json::string("第一轮")),
    ])),
  )
  server.complete_turn_for(
    "sess_ctrl",
    retry_turn,
    retry_job.session_generation,
  )
  let edit = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":23,\"method\":\"turn/edit\",\"params\":{\"sessionId\":\"sess_ctrl\",\"turnId\":\"" +
    retry_turn +
    "\",\"newText\":\"改过的输入\"}}",
  )
  let edit_turn = json_string_field(json_field(edit, "result"), "turnId")
  let edit_job = match server.take_pending_turn() {
    Some(job) => job
    None => @test.fail("edit must enqueue a turn job")
  }
  @test.assert_eq(edit_job.turn_id, edit_turn)
  @test.assert_eq(edit_job.text, "改过的输入")
  server.emit_event(
    "sess_ctrl",
    edit_job.session_generation,
    "turn/started",
    Json::object(Map([
      ("turnId", Json::string(edit_turn)),
      ("startedAt", @protocol.json_uint(@env.now())),
      ("inputText", Json::string("改过的输入")),
    ])),
  )
  server.complete_turn_for(
    "sess_ctrl",
    edit_turn,
    edit_job.session_generation,
  )
  let after_edit = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":24,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_ctrl\",\"fromSeq\":1,\"limit\":100}}",
  )
  let event_count = match json_field(json_field(after_edit, "result"), "events") {
    Array(items) => {
      let mut found_edit = false
      for item in items {
        @test.assert_eq(json_string_field(item, "method") == "turn/started" &&
          json_string_field(json_field(item, "data"), "turnId") == first_turn, false)
        @test.assert_eq(json_string_field(item, "method") == "turn/started" &&
          json_string_field(json_field(item, "data"), "turnId") == second_turn, false)
        if json_string_field(item, "method") == "turn/started" {
          if json_string_field(json_field(item, "data"), "turnId") == edit_turn {
            found_edit = true
          }
        }
      }
      @test.assert_eq(found_edit, true)
      items.length()
    }
    _ => @test.fail("events must be an array")
  }
  let current_get = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":25,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_ctrl\"}}",
  )
  let current = json_field(json_field(current_get, "result"), "session")
  let tail = json_number_field(current, "lastSeq")
  @test.assert_eq(tail > event_count.to_double(), true)
  @test.assert_eq(json_number_field(current, "lastDurableSeq"), tail)
  let bad_retry = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":26,\"method\":\"turn/retry\",\"params\":{\"sessionId\":\"sess_ctrl\",\"turnId\":\"turn_missing\"}}",
  )
  @test.assert_eq(json_error_code(bad_retry), -32602)
  let fork = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":27,\"method\":\"session/fork\",\"params\":{\"sessionId\":\"sess_ctrl\",\"fromSeq\":1,\"title\":\"控制面分支\"}}",
  )
  let fork_session = json_field(json_field(fork, "result"), "session")
  let fork_id = json_string_field(fork_session, "sessionId")
  @test.assert_eq(json_number_field(fork_session, "lastSeq"), 1.0)
  @test.assert_eq(json_string_field(fork_session, "title"), "控制面分支")
  @test.assert_eq(json_number_field(json_field(fork, "result"), "forkedFromSeq"), 1.0)
  let fork_events = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":28,\"method\":\"session/events\",\"params\":{\"sessionId\":\"" +
    fork_id +
    "\",\"fromSeq\":1,\"limit\":20}}",
  )
  match json_field(json_field(fork_events, "result"), "events") {
    Array(items) => {
      @test.assert_eq(items.length(), 1)
      @test.assert_eq(json_number_field(items[0], "seq"), 1.0)
      @test.assert_eq(json_string_field(items[0], "sessionId"), fork_id)
    }
    _ => @test.fail("fork events must be an array")
  }
  let bad_fork = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":29,\"method\":\"session/fork\",\"params\":{\"sessionId\":\"sess_ctrl\",\"fromSeq\":999}}",
  )
  @test.assert_eq(json_error_code(bad_fork), -32602)
  let active_start = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":30,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_ctrl\",\"input\":{\"text\":\"进行中\"}}}",
  )
  let active_turn = json_string_field(json_field(active_start, "result"), "turnId")
  let conflict_retry = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":31,\"method\":\"turn/retry\",\"params\":{\"sessionId\":\"sess_ctrl\",\"turnId\":\"" +
    edit_turn +
    "\"}}",
  )
  @test.assert_eq(json_error_code(conflict_retry), -32002)
  let conflict_edit = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":32,\"method\":\"turn/edit\",\"params\":{\"sessionId\":\"sess_ctrl\",\"turnId\":\"" +
    edit_turn +
    "\",\"newText\":\"冲突\"}}",
  )
  @test.assert_eq(json_error_code(conflict_edit), -32002)
  let active_job = match server.take_pending_turn() {
    Some(job) => job
    None => @test.fail("active turn job expected")
  }
  server.complete_turn_for(
    "sess_ctrl",
    active_turn,
    active_job.session_generation,
  )
}

async test "sparse replay empty page resumes after a process restart" {
  let (server, root) = temp_session_server("moder-replay-")
  defer { @async.protect_from_cancel(async fn() { cleanup_root(root) }) }
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_replay\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}")
  let _ = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_replay\",\"input\":{\"text\":\"hello\"}}}")
  guard server.take_pending_turn() is Some(job) else { fail("missing job") }
  server.set_status(job.session_id, job.session_generation, "busy")
  server.emit_session_updated(job.session_id, job.session_generation)
  let data = Json::object(Map([("turnId", Json::string(job.turn_id)), ("startedAt", @protocol.json_int(1))]))
  server.emit_event(job.session_id, job.session_generation, "turn/started", data)
  for text in ["partial", " text"] {
    server.emit_event(job.session_id, job.session_generation, "message/delta", Json::object(Map([
      ("turnId", Json::string(job.turn_id)), ("partId", Json::string("part_1")),
      ("channel", Json::string("text")), ("delta", Json::string(text)),
    ])))
  }
  let events = "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_replay\",\"fromSeq\":"
  let empty = json_field(run_line(server, events + "3}}"), "result")
  @test.assert_eq(json_number_field(empty, "nextSeq"), 3.0)
  @test.assert_eq(json_number_field(empty, "lastSeq"), 4.0)
  @test.assert_eq(json_number_field(empty, "lastDurableSeq"), 2.0)
  @test.assert_eq(json_field(empty, "hasMore"), Json::boolean(false))
  @test.assert_eq(json_field(empty, "resyncRequired"), Json::boolean(false))
  @test.assert_eq(json_field(empty, "events"), Json::array([]))
  let beyond = json_field(run_line(server, events + "999}}"), "result")
  @test.assert_eq(json_number_field(beyond, "nextSeq"), 3.0)
  @test.assert_eq(json_field(beyond, "resyncRequired"), Json::boolean(true))
  let fresh = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(fresh, init_request(1))
  let page = json_field(run_line(fresh, events + "5}}"), "result")
  guard json_field(page, "events") is Array(items) else { fail("missing events") }
  @test.assert_eq(items.length(), 1)
  @test.assert_eq(json_string_field(items[0], "method"), "turn/completed")
  let resumed = json_number_field(items[0], "seq")
  @test.assert_eq(resumed > 4.0, true)
  @test.assert_eq(json_number_field(page, "nextSeq"), resumed + 1.0)
  let loaded = run_line(fresh, "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/load\",\"params\":{\"sessionId\":\"sess_replay\"}}")
  let replay = json_field(json_field(loaded, "result"), "replay")
  @test.assert_eq(json_number_field(replay, "lastDurableSeq"), resumed)
  let recovery = json_field(replay, "recovery")
  @test.assert_eq(json_string_field(recovery, "interruptedTurnId"), job.turn_id)
  @test.assert_eq(json_field(recovery, "partialMessageAvailable"), Json::boolean(true))
  @test.assert_eq(json_field(recovery, "historyTruncated"), Json::boolean(false))
}

async test "failed retry and edit preserve durable history and remain retryable" {
  let (server, root) = temp_session_server("moder-turn-rewrite-tx-")
  defer { @async.protect_from_cancel(async fn() { cleanup_root(root) }) }
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_rewrite_tx\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let started = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_rewrite_tx\",\"input\":{\"text\":\"原始输入\"}}}",
  )
  let first_turn = json_string_field(json_field(started, "result"), "turnId")
  guard server.take_pending_turn() is Some(first_job) else {
    fail("missing original turn job")
  }
  server.emit_event(
    "sess_rewrite_tx",
    first_job.session_generation,
    "turn/started",
    Json::object(Map([
      ("turnId", Json::string(first_turn)),
      ("startedAt", @protocol.json_uint(@env.now())),
      ("inputText", Json::string("原始输入")),
    ])),
  )
  server.finish_turn(first_job, "end_turn")
  let before_get = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_rewrite_tx\"}}",
  )
  let before_last_seq = json_number_field(
    json_field(json_field(before_get, "result"), "session"),
    "lastSeq",
  )
  let before_last_durable_seq = json_number_field(
    json_field(json_field(before_get, "result"), "session"),
    "lastDurableSeq",
  )
  let before_page = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_rewrite_tx\",\"fromSeq\":1,\"limit\":100}}",
  )
  let before_events = json_field(json_field(before_page, "result"), "events").stringify()
  let events_path = root + "/sess_rewrite_tx/events.jsonl"
  let before_disk = @fs.read_text(events_path)
  let meta_path = root + "/sess_rewrite_tx/meta.json"
  let before_meta = @fs.read_text(meta_path)
  let blocked_meta = root + "/sess_rewrite_tx/meta.json.tmp"
  @fs.mkdir(blocked_meta, recursive=true, allow_existing=true)
  let meta_blocked_retry = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":30,\"method\":\"turn/retry\",\"params\":{\"sessionId\":\"sess_rewrite_tx\",\"turnId\":\"" +
    first_turn +
    "\"}}",
  )
  @test.assert_eq(json_error_code(meta_blocked_retry), -32603)
  @test.assert_eq(@fs.read_text(events_path), before_disk)
  @test.assert_eq(@fs.read_text(meta_path), before_meta)
  let after_meta_retry_get = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":31,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_rewrite_tx\"}}",
  )
  let after_meta_session = json_field(
    json_field(after_meta_retry_get, "result"),
    "session",
  )
  @test.assert_eq(
    json_number_field(after_meta_session, "lastSeq"),
    before_last_seq,
  )
  @test.assert_eq(
    json_number_field(after_meta_session, "lastDurableSeq"),
    before_last_durable_seq,
  )
  let after_meta_retry_page = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":32,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_rewrite_tx\",\"fromSeq\":1,\"limit\":100}}",
  )
  @test.assert_eq(
    json_field(json_field(after_meta_retry_page, "result"), "events").stringify(),
    before_events,
  )
  let meta_blocked_edit = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":33,\"method\":\"turn/edit\",\"params\":{\"sessionId\":\"sess_rewrite_tx\",\"turnId\":\"" +
    first_turn +
    "\",\"newText\":\"改过的输入\"}}",
  )
  @test.assert_eq(json_error_code(meta_blocked_edit), -32603)
  @test.assert_eq(@fs.read_text(events_path), before_disk)
  @test.assert_eq(@fs.read_text(meta_path), before_meta)
  let _ = try @fs.remove(blocked_meta, recursive=true, allow_missing=true) catch {
    _ => ()
  }
  let blocked = root + "/sess_rewrite_tx/jobs.json.tmp"
  @fs.mkdir(blocked, recursive=true, allow_existing=true)
  let blocked_retry = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":20,\"method\":\"turn/retry\",\"params\":{\"sessionId\":\"sess_rewrite_tx\",\"turnId\":\"" +
    first_turn +
    "\"}}",
  )
  @test.assert_eq(json_error_code(blocked_retry), -32603)
  @test.assert_eq(@fs.read_text(events_path), before_disk)
  let after_retry_page = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":21,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_rewrite_tx\",\"fromSeq\":1,\"limit\":100}}",
  )
  @test.assert_eq(
    json_field(json_field(after_retry_page, "result"), "events").stringify(),
    before_events,
  )
  let after_retry_get = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":22,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_rewrite_tx\"}}",
  )
  @test.assert_eq(
    json_number_field(
      json_field(json_field(after_retry_get, "result"), "session"),
      "lastSeq",
    ),
    before_last_seq,
  )
  let blocked_edit = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":23,\"method\":\"turn/edit\",\"params\":{\"sessionId\":\"sess_rewrite_tx\",\"turnId\":\"" +
    first_turn +
    "\",\"newText\":\"改过的输入\"}}",
  )
  @test.assert_eq(json_error_code(blocked_edit), -32603)
  @test.assert_eq(@fs.read_text(events_path), before_disk)
  let after_edit_page = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":24,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_rewrite_tx\",\"fromSeq\":1,\"limit\":100}}",
  )
  @test.assert_eq(
    json_field(json_field(after_edit_page, "result"), "events").stringify(),
    before_events,
  )
  let _ = try @fs.remove(blocked, recursive=true, allow_missing=true) catch {
    _ => ()
  }
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(1))
  let _ = run_line(restarted, configure_provider_line(2))
  let retried = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"turn/retry\",\"params\":{\"sessionId\":\"sess_rewrite_tx\",\"turnId\":\"" +
    first_turn +
    "\"}}",
  )
  @test.assert_eq(
    json_field(json_field(retried, "result"), "accepted"),
    Json::boolean(true),
  )
  let retry_turn = json_string_field(json_field(retried, "result"), "turnId")
  guard restarted.take_pending_turn() is Some(retry_job) else {
    fail("retry after restart must enqueue a turn job")
  }
  @test.assert_eq(retry_job.turn_id, retry_turn)
  @test.assert_eq(retry_job.text, "原始输入")
}

async test "stale turn cleanup cannot mutate recreated session" {
  let (server, root) = temp_session_server("moder-protocol-reuse-")
  defer {
    @async.protect_from_cancel(async fn() {
      cleanup_root(root)
    })
  }
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_reuse\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_reuse\",\"input\":{\"text\":\"旧回合\"}}}",
  )
  let mut old_generation : UInt64 = 0
  let mut old_turn_id = ""
  match server.take_pending_turn() {
    Some(job) => {
      old_generation = job.session_generation
      old_turn_id = job.turn_id
    }
    None => @test.fail("turn/start must enqueue an old turn job")
  }
  let deleted = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/delete\",\"params\":{\"sessionId\":\"sess_reuse\"}}",
  )
  @test.assert_eq(
    json_field(json_field(deleted, "result"), "deleted"),
    Json::boolean(true),
  )
  let recreated = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_reuse\",\"title\":\"重建会话\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  @test.assert_eq(
    json_number_field(json_field(json_field(recreated, "result"), "session"), "lastSeq"),
    0.0,
  )
  server.set_status("sess_reuse", old_generation, "busy")
  server.emit_event(
    "sess_reuse",
    old_generation,
    "turn/completed",
    Json::object(Map([
      ("turnId", Json::string(old_turn_id)),
      ("stopReason", Json::string("cancelled")),
    ])),
  )
  server.emit_session_updated("sess_reuse", old_generation)
  server.complete_turn_for("sess_reuse", old_turn_id, old_generation)
  let after_old_cleanup = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_reuse\"}}",
  )
  let after_old_session = json_field(json_field(after_old_cleanup, "result"), "session")
  @test.assert_eq(json_string_field(after_old_session, "status"), "idle")
  @test.assert_eq(json_number_field(after_old_session, "lastSeq"), 0.0)
  let after_old_events = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_reuse\",\"fromSeq\":1,\"limit\":20}}",
  )
  match json_field(json_field(after_old_events, "result"), "events") {
    Array(items) => @test.assert_eq(items.length(), 0)
    _ => @test.fail("session/events must return events array")
  }
  @test.assert_eq(
    json_number_field(json_field(after_old_events, "result"), "nextSeq"),
    1.0,
  )
  let new_start = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_reuse\",\"input\":{\"text\":\"新回合\"}}}",
  )
  let new_turn_id = json_string_field(json_field(new_start, "result"), "turnId")
  let mut new_generation : UInt64 = 0
  match server.take_pending_turn() {
    Some(job) => {
      new_generation = job.session_generation
      @test.assert_eq(job.turn_id, new_turn_id)
      @test.assert_eq(new_generation != old_generation, true)
    }
    None => @test.fail("turn/start must enqueue a new turn job")
  }
  server.set_status("sess_reuse", new_generation, "busy")
  server.complete_turn_for("sess_reuse", old_turn_id, old_generation)
  let active_check = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_reuse\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(json_field(active_check, "result"), "session"), "status"),
    "busy",
  )
  let conflict = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_reuse\",\"input\":{\"text\":\"冲突\"}}}",
  )
  @test.assert_eq(json_error_code(conflict), -32002)
  @test.assert_eq(
    json_string_field(json_field(json_error(conflict), "data"), "activeTurnId"),
    new_turn_id,
  )
  server.complete_turn_for("sess_reuse", new_turn_id, new_generation)
  let final_check = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_reuse\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(json_field(final_check, "result"), "session"), "status"),
    "idle",
  )
}

async test "derived session toolPolicy persists and is copied to turn jobs" {
  let (server, root) = temp_session_server("moder-protocol-policy-")
  defer {
    @async.protect_from_cancel(async fn() {
      cleanup_root(root)
    })
  }
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let derived = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_policy_derived\",\"title\":\"派生\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"background\",\"parentSessionId\":\"sess_parent\",\"toolPolicy\":{\"allowlist\":[\"read_file\",\"plugin__browser__*\"],\"denylist\":[\"plugin__browser__open\"]}}}",
  )
  let session = json_field(json_field(derived, "result"), "session")
  let policy = json_field(session, "toolPolicy")
  match policy {
    Object(map) => {
      @test.assert_eq(
        json_field(policy, "allowlist").stringify(),
        "[\"read_file\",\"plugin__browser__*\"]",
      )
      @test.assert_eq(
        json_field(policy, "denylist").stringify(),
        "[\"plugin__browser__open\"]",
      )
      @test.assert_eq(map.contains("allowlist"), true)
      @test.assert_eq(map.contains("denylist"), true)
    }
    _ => fail("expected toolPolicy object")
  }
  let started = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_policy_derived\",\"input\":{\"text\":\"策略回合\"}}}",
  )
  @test.assert_eq(json_field(json_field(started, "result"), "accepted"), Json::boolean(true))
  match server.take_pending_turn() {
    Some(job) => {
      @test.assert_eq(job.tool_allowlist, ["read_file", "plugin__browser__*"])
      @test.assert_eq(job.tool_denylist, ["plugin__browser__open"])
    }
    None => fail("expected pending policy turn job")
  }
  let root_session = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_policy_root\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"root\",\"toolPolicy\":{\"allowlist\":[\"read_file\"]}}}",
  )
  let root_session_json = json_field(json_field(root_session, "result"), "session")
  match root_session_json {
    Object(map) => @test.assert_eq(map.contains("toolPolicy"), false)
    _ => fail("expected root session object")
  }
  let bad_shape = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_policy_bad1\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"subagent\",\"toolPolicy\":[]}}",
  )
  @test.assert_eq(json_error_code(bad_shape), -32602)
  let bad_entry = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_policy_bad2\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"subagent\",\"toolPolicy\":{\"allowlist\":[\"\"]}}}",
  )
  @test.assert_eq(json_error_code(bad_entry), -32602)

  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(1))
  let loaded = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_policy_derived\"}}",
  )
  let loaded_session = json_field(json_field(loaded, "result"), "session")
  @test.assert_eq(
    json_field(json_field(loaded_session, "toolPolicy"), "allowlist").stringify(),
    "[\"read_file\",\"plugin__browser__*\"]",
  )
  @test.assert_eq(
    json_field(json_field(loaded_session, "toolPolicy"), "denylist").stringify(),
    "[\"plugin__browser__open\"]",
  )
}

async test "custom agent profile applies root tool policy and persists source cap" {
  let (server, root) = temp_session_server("moder-protocol-profile-policy-")
  defer {
    @async.protect_from_cancel(async fn() {
      cleanup_root(root)
    })
  }
  let init = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"agentProfile\":{\"systemPrompt\":\"Business assistant\",\"toolSources\":[\"host\"]}}}",
  )
  @test.assert_eq(json_field(json_field(init, "result"), "agentProfileApplied"), Json::boolean(true))
  let _ = run_line(server, configure_provider_line(2))
  let created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_profile\",\"sessionId\":\"sess_profile_root\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"root\",\"toolPolicy\":{\"allowlist\":[\"business_report\"],\"denylist\":[\"business_delete\"]}}}",
  )
  let session = json_field(json_field(created, "result"), "session")
  @test.assert_eq(
    json_field(json_field(session, "toolPolicy"), "allowlist").stringify(),
    "[\"business_report\"]",
  )
  @test.assert_eq(
    json_field(session, "toolSources").stringify(),
    "[\"host\"]",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_profile_root\",\"input\":{\"text\":\"Run a report\"}}}",
  )
  match server.take_pending_turn() {
    Some(job) => {
      @test.assert_eq(job.tool_allowlist, ["business_report"])
      @test.assert_eq(job.tool_denylist, ["business_delete"])
      @test.assert_eq(job.tool_sources, Some(["host"]))
    }
    None => fail("expected custom policy turn job")
  }
  let forked = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/fork\",\"params\":{\"sessionId\":\"sess_profile_root\",\"fromSeq\":0}}",
  )
  let forked_session = json_field(json_field(forked, "result"), "session")
  @test.assert_eq(
    json_field(forked_session, "toolSources").stringify(),
    "[\"host\"]",
  )
  @test.assert_eq(
    json_field(json_field(forked_session, "toolPolicy"), "allowlist").stringify(),
    "[\"business_report\"]",
  )
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"agentProfile\":{\"systemPrompt\":\"Business assistant\",\"toolSources\":[\"host\"]}}}",
  )
  let loaded = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_profile_root\"}}",
  )
  @test.assert_eq(
    json_field(
      json_field(json_field(loaded, "result"), "session"),
      "toolSources",
    ).stringify(),
    "[\"host\"]",
  )
}

async test "custom derived restrictions intersect parent and child policies" {
  let (server, root) = temp_session_server("moder-protocol-profile-derived-")
  defer {
    @async.protect_from_cancel(async fn() {
      cleanup_root(root)
    })
  }
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"agentProfile\":{\"systemPrompt\":\"Business assistant\",\"toolSources\":[\"host\"]}}}",
  )
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_profile\",\"sessionId\":\"sess_parent_profile\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"root\",\"toolPolicy\":{\"allowlist\":[\"business_report\"]}}}",
  )
  let child = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_profile\",\"sessionId\":\"sess_child_profile\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"subagent\",\"parentSessionId\":\"sess_parent_profile\",\"toolPolicy\":{\"allowlist\":[\"business_export\"]}}}",
  )
  let child_session = json_field(json_field(child, "result"), "session")
  @test.assert_eq(json_field(child_session, "toolSources").stringify(), "[]")
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_child_profile\",\"input\":{\"text\":\"Run the derived task\"}}}",
  )
  match server.take_pending_turn() {
    Some(job) => {
      @test.assert_eq(job.tool_sources, Some([]))
      @test.assert_eq(job.tool_allowlist, [])
    }
    None => fail("expected child policy turn job")
  }
}

async test "default allow-always decisions do not survive session generations" {
  let (server, root) = temp_session_server("moder-protocol-allow-generation-")
  defer {
    @async.protect_from_cancel(async fn() {
      cleanup_root(root)
    })
  }
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_gen\",\"sessionId\":\"sess_reused_allow\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"root\"}}",
  )
  @test.assert_eq(json_field(json_field(created, "result"), "session") is Object(_), true)
  server.remember_allow_always("sess_reused_allow", "shell")
  @test.assert_eq(server.is_allow_always("sess_reused_allow", "shell"), true)
  let deleted = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/delete\",\"params\":{\"sessionId\":\"sess_reused_allow\"}}",
  )
  @test.assert_eq(json_field(json_field(deleted, "result"), "deleted"), Json::boolean(true))
  let recreated = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_gen\",\"sessionId\":\"sess_reused_allow\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"root\"}}",
  )
  @test.assert_eq(json_field(json_field(recreated, "result"), "session") is Object(_), true)
  @test.assert_eq(server.is_allow_always("sess_reused_allow", "shell"), false)
}
async test "turn idempotency replays before checking busy and rejects changed input" {
  let root = @fs.tmpdir(prefix="moder-turn-receipt-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws\",\"sessionId\":\"sess_receipt\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}")
  let request = "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_receipt\",\"input\":{\"text\":\"hello\"},\"idempotencyKey\":\"key-1\"}}"
  let first = run_line(server, request)
  let turn_id = json_string_field(json_field(first, "result"), "turnId")
  let state = @fs.read_text(root + "/sess_receipt/history-state.json")
  @test.assert_eq(state.contains("3190387796.1769530227.2657971624.1548478963.885928671.731894966.4279981504.3581844804"), true)
  @test.assert_eq(state.contains("key-1"), false)
  @test.assert_eq(state.contains("hello"), false)
  let repeated = run_line(server, request)
  @test.assert_eq(json_string_field(json_field(repeated, "result"), "turnId"), turn_id)
  @test.assert_eq(json_field(json_field(repeated, "result"), "replayed"), Json::boolean(true))
  let _ = server.take_pending_turn()
  @test.assert_eq(server.take_pending_turn() is None, true)
  let changed = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_receipt\",\"input\":{\"text\":\"different\"},\"idempotencyKey\":\"key-1\"}}")
  @test.assert_eq(json_error_code(changed), -32602)
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(6))
  let replayed = run_line(restarted, request)
  @test.assert_eq(json_string_field(json_field(replayed, "result"), "turnId"), turn_id)
  @test.assert_eq(json_field(json_field(replayed, "result"), "replayed"), Json::boolean(true))
  @test.assert_eq(restarted.take_pending_turn() is None, true)
  let _ = run_line(restarted, configure_provider_line(7))
  let _ = run_line(restarted, "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/delete\",\"params\":{\"sessionId\":\"sess_receipt\"}}")
  let _ = run_line(restarted, "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws\",\"sessionId\":\"sess_receipt\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}")
  let recreated = run_line(restarted, request)
  @test.assert_eq(json_string_field(json_field(recreated, "result"), "turnId") == turn_id, false)
}

async test "concurrent identical turn requests enqueue exactly once" {
  let (server, root) = temp_session_server("moder-turn-concurrent-")
  defer { @async.protect_from_cancel(async fn() { cleanup_root(root) }) }
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws\",\"sessionId\":\"sess_parallel\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}")
  let request = "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_parallel\",\"input\":{\"text\":\"hello\"},\"idempotencyKey\":\"parallel\"}}"
  @async.with_task_group(group => {
    let first = group.spawn(async fn() { run_line(server, request) })
    let second = group.spawn(async fn() { run_line(server, request) })
    let first_result = json_field(first.wait(), "result")
    let second_result = json_field(second.wait(), "result")
    @test.assert_eq(json_string_field(first_result, "turnId"), json_string_field(second_result, "turnId"))
  })
  @test.assert_eq(server.take_pending_turn() is Some(_), true)
  @test.assert_eq(server.take_pending_turn() is None, true)
}

async test "edited history revisions reject stale cursors and replay removed targets" {
  let (server, root) = temp_session_server("moder-turn-revision-")
  defer { @async.protect_from_cancel(async fn() { cleanup_root(root) }) }
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws\",\"sessionId\":\"sess_revision\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}")
  let started = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_revision\",\"input\":{\"text\":\"original\"}}}")
  let original = json_string_field(json_field(started, "result"), "turnId")
  guard server.take_pending_turn() is Some(job) else { fail("missing job") }
  server.emit_event("sess_revision", job.session_generation, "turn/started", Json::object(Map([
    ("turnId", Json::string(original)), ("inputText", Json::string("original")),
  ])))
  server.finish_turn(job, "end_turn")
  let edit = "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/edit\",\"params\":{\"sessionId\":\"sess_revision\",\"turnId\":\"" + original + "\",\"newText\":\"edited\",\"idempotencyKey\":\"edit-1\"}}"
  let edited = run_line(server, edit)
  let replacement = json_string_field(json_field(edited, "result"), "turnId")
  guard server.take_pending_turn() is Some(next_job) else { fail("missing replacement") }
  server.finish_turn(next_job, "end_turn")
  let replayed = run_line(server, edit)
  @test.assert_eq(json_string_field(json_field(replayed, "result"), "turnId"), replacement)
  @test.assert_eq(server.take_pending_turn() is None, true)
  let stale = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_revision\",\"fromSeq\":1,\"historyRevision\":0}}")
  let page = json_field(stale, "result")
  @test.assert_eq(json_field(page, "resyncRequired"), Json::boolean(true))
  @test.assert_eq(json_field(page, "historyRevision"), @protocol.json_int(1))
  @test.assert_eq(json_field(page, "events"), Json::array([]))
  let conflict = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"turn/retry\",\"params\":{\"sessionId\":\"sess_revision\",\"turnId\":\"" + original + "\",\"idempotencyKey\":\"edit-1\"}}")
  @test.assert_eq(json_error_code(conflict), -32602)
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(8))
  let after_restart = run_line(restarted, edit)
  @test.assert_eq(json_string_field(json_field(after_restart, "result"), "turnId"), replacement)
  let forked = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/fork\",\"params\":{\"sessionId\":\"sess_revision\"}}")
  let fork_id = json_string_field(json_field(json_field(forked, "result"), "session"), "sessionId")
  let fork_start = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"" + fork_id + "\",\"input\":{\"text\":\"fork\"},\"idempotencyKey\":\"edit-1\"}}")
  @test.assert_eq(json_field(json_field(fork_start, "result"), "accepted"), Json::boolean(true))
  let fork_state = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"session/get\",\"params\":{\"sessionId\":\"" + fork_id + "\"}}")
  @test.assert_eq(json_field(json_field(fork_state, "result"), "historyRevision"), @protocol.json_int(0))
}
