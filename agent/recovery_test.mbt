async test "stream termination blocks truncated tool handoff and isolates its draft" {
  @async.with_task_group(group => {
    let upstream = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let requests : Array[String] = []
    group.spawn_bg(no_wait=true, async fn() {
      upstream.run_forever(async fn(_, conn) {
        requests.push(conn.text.read_all())
        conn.send_response(200, "OK")
        if requests.length() == 1 {
          conn.text.write("data: {\"choices\":[{\"delta\":{\"content\":\"DO_NOT_REPLAY\"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_bad\",\"function\":{\"name\":\"glob\",\"arguments\":\"{\\\"pattern\\\":\\\"*\\\"}\"}}]},\"finish_reason\":\"length\"}]}\n\ndata: {\"choices\":[],\"usage\":{\"prompt_tokens\":9,\"completion_tokens\":3}}\n\ndata: [DONE]\n\n")
        } else {
          conn.text.write("data: {\"choices\":[{\"delta\":{\"content\":\"independent\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n")
        }
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-truncated-tool-")
    defer { @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    }) }
    let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
    let _ = agent_bg_line(server, agent_bg_init_line(@platform.normalize_path(root)))
    let _ = agent_bg_line(server, agent_bg_provider_line(upstream.local_addr().port))
    let _ = agent_bg_line(server, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_cut\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"titleGenerationEnabled\":false}}")
    for index in 0..<2 {
      let _ = agent_bg_line(server, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_cut\",\"input\":{\"text\":\"hello\"}}}")
      guard server.take_pending_turn() is Some(job) else { fail("missing turn") }
      assert_true(@agent.run_turn_chain(server, job))
      assert_eq(requests.length(), index + 1)
    }
    let events = server.events("sess_cut")
    assert_false(requests[1].contains("DO_NOT_REPLAY"))
    assert_eq(events.count_if(event => event.method_name == "tool/started"), 0)
    assert_eq(events.count_if(event => event.method_name == "message/completed"), 1)
    let completions = events.filter(event => event.method_name == "turn/completed")
    assert_eq(completions.length(), 2)
    let failed = completions[0].data
    assert_eq(responses_test_string(failed, "stopReason"), "error")
    let details = agent_bg_json_field(failed, "completionDetails")
    assert_eq(responses_test_string(details, "reason"), "length")
    assert_eq(responses_test_string(details, "providerReason"), "length")
    assert_eq(agent_bg_json_field(details, "partial"), Json::boolean(true))
    assert_eq(agent_bg_json_field(details, "canContinue"), Json::boolean(true))
    assert_eq(responses_test_string(agent_bg_json_field(failed, "partialMessage"), "text"), "DO_NOT_REPLAY")
    let usage_events = events.filter(event => event.method_name == "usage/updated")
    assert_eq(usage_events.length(), 2)
    let usage_data = usage_events[0].data
    let turn_usage = agent_bg_json_field(usage_data, "turnUsage")
    assert_eq(agent_bg_json_field(turn_usage, "inputTokens"), @protocol.json_int(9))
    assert_eq(agent_bg_json_field(turn_usage, "outputTokens"), @protocol.json_int(3))
    assert_eq(agent_bg_json_field(usage_data, "usageComplete"), Json::boolean(true))
    assert_eq(agent_bg_json_field(usage_events[1].data, "usageComplete"), Json::boolean(false))
    assert_eq(responses_test_string(completions[1].data, "stopReason"), "end_turn")
    let success = agent_bg_json_field(completions[1].data, "completionDetails")
    assert_eq(responses_test_string(success, "reason"), "end_turn")
    assert_eq(responses_test_string(success, "providerReason"), "stop")
    assert_eq(agent_bg_json_field(success, "partial"), Json::boolean(false))
  })
}

async test "failed truncated and cancelled streams retain text without sending it back" {
  @async.with_task_group(group => {
    let upstream = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let requests : Array[String] = []
    group.spawn_bg(no_wait=true, async fn() {
      upstream.run_forever(async fn(_request, conn) {
        requests.push(conn.text.read_all())
        conn.send_response(200, "OK")
        if requests.length() == 4 {
          conn.text.write("data: {\"choices\":[{\"delta\":{\"content\":\"完整\"},\"finish_reason\":\"stop\"}]}\n\n")
        } else {
          for text in ["DRAFT_ONLY_", "正文"] {
            conn.text.write("data: {\"choices\":[{\"delta\":{\"content\":\"" + text + "\"}}]}\n\n")
          }
          if requests.length() == 1 {
            conn.text.write("data: {\"error\":{\"message\":\"upstream failed\"}}\n\n")
          } else if requests.length() == 3 {
            conn.flush_partial_data()
            @async.sleep(10000)
          }
        }
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-recovery-")
    defer { @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    }) }
    let completions : Array[Json] = []
    let mut deltas = 0
    let server = @protocol.Server::with_sink("0.1.0", "win32", "x64", root, true, async fn(frame) {
      @async.sleep(0)
      let doc = @json.parse(frame)
      match responses_test_string(doc, "method") {
        "turn/completed" => completions.push(agent_bg_json_field(doc, "params"))
        "message/delta" => deltas += 1
        _ => ()
      }
    })
    let _ = agent_bg_line(server, agent_bg_init_line(@platform.normalize_path(root)))
    let _ = agent_bg_line(server, agent_bg_provider_line(upstream.local_addr().port))
    let _ = agent_bg_line(server, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_partial\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}")
    for index in 0..<4 {
      let _ = agent_bg_line(server, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_partial\",\"input\":{\"text\":\"hello\"}}}")
      guard server.take_pending_turn() is Some(job) else { fail("missing turn") }
      let task = group.spawn(async fn() { @agent.run_turn_chain(server, job) })
      @async.with_timeout(5000, async fn() {
        if index == 2 {
          while deltas < 6 { @async.sleep(5) }
          let response = agent_bg_line(server, "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/interrupt\",\"params\":{\"sessionId\":\"sess_partial\"}}")
          assert_eq(agent_bg_json_field(agent_bg_json_field(response, "result"), "interrupted"), Json::boolean(true))
        }
        assert_eq(task.wait(), true)
      })
      assert_eq(requests.length(), index + 1)
      assert_eq(requests[index].contains("DRAFT_ONLY_"), false)
    }
    assert_eq(completions.length(), 4)
    let events = server.events("sess_partial")
    let stored = events.filter(event => event.method_name == "turn/completed")
    assert_eq(stored.length(), 4)
    assert_eq(events.count_if(event => event.method_name == "message/completed"), 1)
    for index, reason in ["error", "error", "cancelled", "end_turn"] {
      assert_eq(responses_test_string(completions[index], "stopReason"), reason)
      let details = agent_bg_json_field(completions[index], "completionDetails")
      let expected = ["error", "stream_interrupted", "cancelled", "end_turn"]
      assert_eq(responses_test_string(details, "reason"), expected[index])
      assert_eq(agent_bg_json_field(details, "partial"), Json::boolean(index != 3))
      assert_eq(agent_bg_json_field(details, "canContinue"), Json::boolean(index == 1))
      if reason == "end_turn" {
        assert_eq(stored[index].data.stringify().contains("partialMessage"), false)
      } else {
        let partial = agent_bg_json_field(completions[index], "partialMessage")
        assert_eq(agent_bg_json_field(stored[index].data, "partialMessage"), partial)
        assert_eq(responses_test_string(partial, "status"), if index == 2 { "cancelled" } else { "failed" })
        assert_eq(responses_test_string(partial, "text"), "DRAFT_ONLY_正文")
      }
    }
    assert_eq(responses_test_string(agent_bg_json_field(completions[1], "error"), "category"), "network_error")
  })
}
