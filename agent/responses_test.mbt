fn responses_test_string(value : Json, key : String) -> String {
  match value {
    Object(map) =>
      match map.get(key) {
        Some(String(text)) => text
        _ => ""
      }
    _ => ""
  }
}

async test "openai responses reasoning items survive tool loop" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    let request_count : Array[Int] = [0]
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        captured.push(@json.parse(conn.text.read_all()))
        let index = request_count[0]
        request_count[0] = index + 1
        conn.send_response(200, "OK")
        if index == 0 {
          conn.text.write(
            "event: response.reasoning_summary_text.delta\ndata: {\"type\":\"response.reasoning_summary_text.delta\",\"output_index\":0,\"summary_index\":0,\"delta\":\"STEP_REASONING\"}\n\n",
          )
          conn.text.write(
            "event: response.output_item.done\ndata: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"id\":\"rs_step_1\",\"type\":\"reasoning\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"STEP_REASONING\"}],\"encrypted_content\":\"enc_step_1\"}}\n\n",
          )
          conn.text.write(
            "event: response.output_item.added\ndata: {\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":{\"id\":\"fc_1\",\"type\":\"function_call\",\"status\":\"in_progress\",\"call_id\":\"call_step_1\",\"name\":\"glob\",\"arguments\":\"\"}}\n\n",
          )
          conn.text.write(
            "event: response.function_call_arguments.delta\ndata: {\"type\":\"response.function_call_arguments.delta\",\"output_index\":1,\"delta\":\"{\\\"pattern\\\":\\\"*\\\"}\"}\n\n",
          )
          conn.text.write(
            "event: response.output_item.done\ndata: {\"type\":\"response.output_item.done\",\"output_index\":1,\"item\":{\"id\":\"fc_1\",\"type\":\"function_call\",\"status\":\"completed\",\"call_id\":\"call_step_1\",\"name\":\"glob\",\"arguments\":\"{\\\"pattern\\\":\\\"*\\\"}\"}}\n\n",
          )
          conn.text.write(
            "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"usage\":{\"input_tokens\":10,\"output_tokens\":5}}}\n\n",
          )
        } else {
          conn.text.write(
            "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"delta\":\"FINAL_REPLY\"}\n\n",
          )
          conn.text.write(
            "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"usage\":{\"input_tokens\":12,\"output_tokens\":3}}}\n\n",
          )
        }
        conn.end_response()
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-agent-responses-root-")
    let workspace = @fs.tmpdir(prefix="moder-agent-responses-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    @fs.write_text(
      @platform.path_join(workspace_norm, "note.txt"),
      "RESPONSES_LOOP_WORKSPACE_FILE",
    )
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      session_root,
      true,
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_responses\",\"root\":\"" +
      workspace_norm +
      "\"}}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_responses\",\"kind\":\"openai-responses\",\"baseUrl\":\"http://127.0.0.1:" +
      port.to_string() +
      "/v1\",\"apiKey\":\"sk-test\",\"models\":[{\"id\":\"m_responses\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_responses\",\"sessionId\":\"sess_responses\",\"model\":{\"providerId\":\"p_responses\",\"modelId\":\"m_responses\"},\"mode\":\"yolo\",\"kind\":\"root\"}}",
    )
    let _ = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_responses\",\"input\":{\"text\":\"List files\"}}}",
    )
    let job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected pending responses turn")
    }
    @agent.run_turn(server, job)
    assert_eq(captured.length(), 2)
    let second_request = match captured[1] {
      Object(map) => map
      _ => fail("expected second responses request object")
    }
    let input_items = match second_request.get("input") {
      Some(Array(items)) => items
      _ => []
    }
    let mut reasoning_found = false
    let mut call_seen = false
    let mut tool_output_found = false
    for item in input_items {
      let item_type = responses_test_string(item, "type")
      if item_type == "reasoning" &&
        responses_test_string(item, "id") == "rs_step_1" &&
        responses_test_string(item, "encrypted_content") == "enc_step_1" {
        reasoning_found = true
      }
      if item_type == "function_call" &&
        responses_test_string(item, "call_id") == "call_step_1" {
        call_seen = true
      }
      if item_type == "function_call_output" &&
        responses_test_string(item, "call_id") == "call_step_1" {
        tool_output_found = true
      }
    }
    assert_eq(reasoning_found, true)
    assert_eq(call_seen, true)
    assert_eq(tool_output_found, true)
    let store_value = match second_request.get("store") {
      Some(value) => value.stringify()
      None => ""
    }
    assert_eq(store_value, "false")
    let include_items = match second_request.get("include") {
      Some(Array(items)) => items
      _ => []
    }
    let mut include_found = false
    for item in include_items {
      if item.stringify() == "\"reasoning.encrypted_content\"" {
        include_found = true
      }
    }
    assert_eq(include_found, true)
  })
}

async test "context overflow compacts closed history once without replaying tools" {
  @async.with_task_group(group => {
    let upstream = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let requests : Array[String] = []
    group.spawn_bg(no_wait=true, async fn() {
      upstream.run_forever(async fn(_request, conn) {
        requests.push(conn.text.read_all())
        let count = requests.length()
        if count == 3 {
          conn.send_response(400, "Bad Request")
          conn.text.write("{\"error\":{\"code\":\"context_length_exceeded\",\"message\":\"context window exceeded\"}}")
        } else {
          conn.send_response(200, "OK")
          if count == 2 {
            conn.text.write(agent_bg_tool_delta("call_once", "glob", "{\"pattern\":\"*\"}"))
          } else {
            let content = if count == 1 { "old-history-marker ".repeat(150) }
              else if count == 4 { "compact digest" } else { "finished" }
            let frame = Json::object(Map([
              ("choices", Json::array([Json::object(Map([
                ("delta", Json::object(Map([("content", Json::string(content))]))),
                ("finish_reason", Json::string("stop")),
              ]))])),
            ]))
            conn.text.write("data: " + frame.stringify() + "\n\n")
          }
          conn.text.write("data: [DONE]\n\n")
        }
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-overflow-recovery-")
    defer { @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    }) }
    let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
    let _ = agent_bg_line(server, agent_bg_init_line(@platform.normalize_path(root)))
    let _ = agent_bg_line(server, agent_bg_provider_line(upstream.local_addr().port))
    let _ = agent_bg_line(server, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_overflow\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"titleGenerationEnabled\":false}}")
    for input in ["old question", "current question"] {
      let _ = agent_bg_line(server, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_overflow\",\"input\":{\"text\":\"" + input + "\"}}}")
      guard server.take_pending_turn() is Some(job) else { fail("missing turn") }
      assert_true(@agent.run_turn_chain(server, job))
    }
    assert_eq(requests.length(), 5)
    assert_true(requests[3].contains("Summarize the following conversation"))
    assert_true(requests[4].contains("compact digest"))
    assert_true(requests[4].contains("current question"))
    assert_eq(requests[4].contains("old-history-marker"), false)
    let events = server.events("sess_overflow")
    assert_eq(events.count_if(event => event.method_name == "tool/started"), 1)
    assert_eq(events.count_if(event => event.method_name == "summary"), 1)
    let completed = events.filter(event => event.method_name == "turn/completed")
    assert_eq(completed.length(), 2)
    assert_eq(responses_test_string(completed[1].data, "stopReason"), "end_turn")
  })
}
