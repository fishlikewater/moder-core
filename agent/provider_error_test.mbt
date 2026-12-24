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
