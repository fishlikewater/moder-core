async test "provider failures reach the UI and replay without leaking credentials or ending the session" {
  @async.with_task_group(group => {
    let upstream = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      upstream.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        requests += 1
        if requests <= 2 {
          conn.send_response(429, "Too Many Requests")
          conn.text.write(
            "{\"error\":{\"code\":\"insufficient_quota\",\"message\":\"本月额度已耗尽: local-fixture-key\"}}",
          )
        } else {
          conn.send_response(200, "OK")
          conn.text.write("data: {\"type\":\"response.output_text.delta\",\"delta\":\"ok\"}\n\ndata: [DONE]\n\n")
        }
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-provider-error-")
    let workspace = @fs.tmpdir(prefix="moder-provider-ws-")
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let completions : Array[Json] = []
    let server = @protocol.Server::with_sink("0.1.0", "win32", "x64", root, true, async fn(frame) {
      @async.sleep(0)
      let doc = @json.parse(frame)
      if responses_test_string(doc, "method") == "turn/completed" {
        completions.push(agent_bg_json_field(doc, "params"))
      }
    })
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws\",\"root\":\"" +
      @platform.normalize_path(workspace) + "\"}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-responses\",\"baseUrl\":\"http://127.0.0.1:" +
      upstream.local_addr().port.to_string() +
      "/v1\",\"apiKey\":\"local-fixture-key\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws\",\"sessionId\":\"sess_err\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
    )
    let start = "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_err\",\"input\":{\"text\":\"hello\"}}}"
    let _ = server.handle_line(start)
    guard server.take_pending_turn() is Some(job) else { fail("missing first turn") }
    assert_eq(@agent.run_turn_chain(server, job), true)
    assert_eq(requests, 1)
    assert_eq(completions.length(), 1)
    assert_eq(responses_test_string(completions[0], "turnId"), job.turn_id)
    assert_eq(responses_test_string(completions[0], "stopReason"), "error")
    let error = agent_bg_json_field(completions[0], "error")
    assert_eq(responses_test_string(error, "code"), "provider_error")
    assert_eq(responses_test_string(error, "category"), "insufficient_quota")
    assert_eq(responses_test_string(error, "providerCode"), "insufficient_quota")
    assert_eq(agent_bg_json_field(error, "status"), @protocol.json_int(429))
    assert_eq(agent_bg_json_field(error, "retryable"), Json::boolean(false))
    assert_eq(responses_test_string(error, "message").contains("本月额度已耗尽"), true)
    assert_eq(error.stringify().contains("local-fixture-key"), false)
    let replay = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_err\"}}",
    )
    let result = agent_bg_json_field(replay, "result")
    guard agent_bg_json_field(result, "events") is Array(events) else { fail("missing events") }
    assert_eq(events.count_if(event => responses_test_string(event, "method") == "message/completed"), 0)
    let stored = events.filter(event => responses_test_string(event, "method") == "turn/completed")
    assert_eq(stored.length(), 1)
    assert_eq(agent_bg_json_field(agent_bg_json_field(stored[0], "data"), "error"), error)
    assert_eq(replay.stringify().contains("local-fixture-key"), false)
    let compact = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_err\"}}",
    )
    let compact_error = agent_bg_json_field(compact, "error")
    assert_eq(agent_bg_json_field(compact_error, "code"), @protocol.json_int(-32005))
    let data = agent_bg_json_field(compact_error, "data")
    for field in ["status", "retryable", "category", "providerCode"] {
      assert_eq(agent_bg_json_field(data, field), agent_bg_json_field(error, field))
    }
    assert_eq(compact.stringify().contains("local-fixture-key"), false)
    assert_eq(responses_test_string(compact_error, "message").contains("本月额度已耗尽"), true)
    let _ = server.handle_line(start)
    guard server.take_pending_turn() is Some(next) else { fail("session still busy") }
    assert_eq(@agent.run_turn_chain(server, next), true)
    assert_eq(completions.length(), 2)
    assert_eq(responses_test_string(completions[1], "stopReason"), "end_turn")
    assert_eq(requests, 3)
  })
}

async test "max steps usage keeps provider calibrated context" {
  @async.with_task_group(group => {
    let upstream = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let mut provider_requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      upstream.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        provider_requests += 1
        conn.send_response(200, "OK")
        conn.text.write(
          "event: response.output_item.added\ndata: {\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":{\"id\":\"fc_max\",\"type\":\"function_call\",\"status\":\"in_progress\",\"call_id\":\"call_max\",\"name\":\"glob\",\"arguments\":\"\"}}\n\n" +
          "event: response.function_call_arguments.delta\ndata: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":0,\"delta\":\"{\\\"pattern\\\":\\\"*\\\"}\"}\n\n" +
          "event: response.output_item.done\ndata: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"id\":\"fc_max\",\"type\":\"function_call\",\"status\":\"completed\",\"call_id\":\"call_max\",\"name\":\"glob\",\"arguments\":\"{\\\"pattern\\\":\\\"*\\\"}\"}}\n\n" +
          "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"usage\":{\"input_tokens\":900,\"output_tokens\":120,\"input_tokens_details\":{\"cached_tokens\":200,\"cache_write_tokens\":50}}}}\n\n",
        )
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-max-steps-context-")
    let workspace = @fs.tmpdir(prefix="moder-max-steps-context-ws-")
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_max\",\"root\":\"" +
      @platform.normalize_path(workspace) +
      "\"}}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-responses\",\"baseUrl\":\"http://127.0.0.1:" +
      upstream.local_addr().port.to_string() +
      "/v1\",\"apiKey\":\"max-steps-key\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_max\",\"sessionId\":\"sess_max_context\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"limits\":{\"maxSteps\":1}}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_max_context\",\"input\":{\"text\":\"run one tool step\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected max steps turn job")
    }
    assert_eq(@agent.run_turn_chain(server, job), true)
    assert_eq(provider_requests, 1)
    let replay = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_max_context\"}}",
    )
    let result = agent_bg_json_field(replay, "result")
    let events = match agent_bg_json_field(result, "events") {
      Array(items) => items
      _ => fail("events must be an array")
    }
    let completions = events.filter(event => responses_test_string(event, "method") == "turn/completed")
    assert_eq(completions.length(), 1)
    assert_eq(
      responses_test_string(agent_bg_json_field(completions[0], "data"), "stopReason"),
      "max_steps",
    )
    let usage_events = events.filter(event => responses_test_string(event, "method") == "usage/updated")
    assert_eq(usage_events.length(), 1)
    let usage_data = agent_bg_json_field(usage_events[0], "data")
    let turn_usage = agent_bg_json_field(usage_data, "turnUsage")
    assert_eq(agent_bg_json_field(turn_usage, "inputTokens"), @protocol.json_int(900))
    assert_eq(agent_bg_json_field(turn_usage, "cacheReadTokens"), @protocol.json_int(200))
    assert_eq(agent_bg_json_field(turn_usage, "cacheWriteTokens"), @protocol.json_int(50))
    let context = agent_bg_json_field(usage_data, "context")
    let incremental = agent_bg_json_field(context, "incrementalTokens")
    let measured = agent_bg_json_field(context, "measuredPromptTokens")
    let used = agent_bg_json_field(context, "usedTokens")
    assert_eq(measured, @protocol.json_int(900))
    assert_true(agent_bg_json_field(context, "nextRequestBudgetTokens") != Json::null())
    let incremental_value = match incremental {
      Number(value, ..) => value.to_int()
      _ => -1
    }
    assert_true(incremental_value > 0)
    assert_eq(used, @protocol.json_int(900 + incremental_value))
    assert_eq(
      agent_bg_json_field(context, "remainingTokens"),
      @protocol.json_int(7168 - 900 - incremental_value),
    )
    assert_eq(agent_bg_json_field(context, "cacheReadTokens"), @protocol.json_int(200))
    assert_eq(agent_bg_json_field(context, "cacheWriteTokens"), @protocol.json_int(50))
    assert_eq(agent_bg_json_field(context, "estimated"), Json::boolean(true))
    assert_eq(responses_test_string(context, "source"), "provider-usage")
    assert_eq(responses_test_string(context, "measurementSource"), "provider-usage")
  })
}

async test "turn start persistence failure finishes with an error before calling the provider" {
  @async.with_task_group(group => {
    let upstream = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let mut provider_requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      upstream.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        provider_requests += 1
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"type\":\"response.output_text.delta\",\"delta\":\"ok\"}\n\ndata: [DONE]\n\n",
        )
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-turn-start-fail-")
    let workspace = @fs.tmpdir(prefix="moder-turn-start-fail-ws-")
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_bg\",\"root\":\"" +
      @platform.normalize_path(workspace) +
      "\"}}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-responses\",\"baseUrl\":\"http://127.0.0.1:" +
      upstream.local_addr().port.to_string() +
      "/v1\",\"apiKey\":\"synthetic-turn-key\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_run_fail\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_run_fail\",\"input\":{\"text\":\"should not reach provider\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected turn job")
    }
    let blocked_path = root + "/sess_run_fail/jobs.json.tmp"
    @fs.mkdir(blocked_path, recursive=true, allow_existing=true)
    @agent.run_turn(server, job)
    assert_eq(provider_requests, 0)
    let pending = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_run_fail\"}}",
    )
    let pending_events = match agent_bg_json_field(agent_bg_json_field(pending, "result"), "events") {
      Array(items) => items
      _ => fail("events must be an array")
    }
    assert_eq(pending_events.count_if(event => responses_test_string(event, "method") == "turn/completed"), 0)
    let _ = try @fs.remove(blocked_path, recursive=true, allow_missing=true) catch { _ => () }
    server.finish_turn(job, "error")
    let replay = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_run_fail\"}}",
    )
    let events = match agent_bg_json_field(
      agent_bg_json_field(replay, "result"),
      "events",
    ) {
      Array(items) => items
      _ => fail("events must be an array")
    }
    let completions = events.filter(event => responses_test_string(event, "method") == "turn/completed")
    assert_eq(completions.length(), 1)
    let completion = agent_bg_json_field(completions[0], "data")
    assert_eq(responses_test_string(completion, "stopReason"), "error")
    let error = agent_bg_json_field(completion, "error")
    assert_eq(responses_test_string(error, "code"), "internal_error")
    assert_eq(
      responses_test_string(error, "message").contains(
        "failed to persist turn running state",
      ),
      true,
    )
    assert_eq(
      events.count_if(event => responses_test_string(event, "method") == "message/completed"),
      0,
    )
    assert_eq(
      events.count_if(event => responses_test_string(event, "method") == "turn/started"),
      0,
    )
    let status = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"job/status\",\"params\":{\"jobId\":\"" +
      job.turn_id +
      "\"}}",
    )
    let result = agent_bg_json_field(status, "result")
    assert_eq(responses_test_string(result, "status"), "failed")
    assert_eq(
      responses_test_string(result, "error").contains(
        "failed to persist turn running state",
      ),
      true,
    )
    let _ = try @fs.remove(blocked_path, recursive=true, allow_missing=true) catch {
      _ => ()
    }
  })
}
