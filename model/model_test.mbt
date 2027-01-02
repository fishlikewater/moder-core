async fn recorded_stream(kind : String, body : String) -> @model.ModelOutcome {
  let mut outcome : @model.ModelOutcome = Cancelled
  @async.with_task_group(group => {
    let upstream = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    group.spawn_bg(no_wait=true, async fn() {
      upstream.run_forever(async fn(_, conn) {
        let _ = conn.text.read_all()
        conn.send_response(200, "OK")
        conn.text.write(body)
        conn.end_response()
      })
    })
    let config = retry_test_config(upstream.local_addr().port)
    outcome = @model.stream_chat(
      { ..config, kind }, "m1", "hello", "",
      async fn(_, _) { @async.sleep(0) }, () => false,
    )
  })
  outcome
}

async test "stream termination keeps explicit failure ahead of transport completion" {
  for (kind, body, code) in [
    ("openai-compatible", "data: {\"choices\":[{\"delta\":{\"content\":\"half\"},\"finish_reason\":\"length\"}]}\n\ndata: [DONE]\n\n", "length"),
    ("openai-compatible", "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"content_filter\"}]}\n\ndata: [DONE]\n\n", "content_filter"),
    ("openai-compatible", "data: {\"choices\":[{\"delta\":{\"refusal\":\"no\"},\"finish_reason\":\"stop\"}]}\n\ndata: [DONE]\n\n", "refusal"),
    ("openai-compatible", "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n", "incomplete_tool_call"),
    ("openai-compatible", "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"t1\",\"function\":{\"name\":\"glob\",\"arguments\":\"{\\\"pattern\\\":\"}}]},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n", "incomplete_tool_call"),
    ("anthropic", "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"max_tokens\"},\"usage\":{\"output_tokens\":13}}\n\ndata: {\"type\":\"message_stop\"}\n\n", "max_tokens"),
    ("anthropic", "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"model_context_window_exceeded\"}}\n\ndata: {\"type\":\"message_stop\"}\n\n", "model_context_window_exceeded"),
    ("anthropic", "data: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"refusal\"}}\n\ndata: {\"type\":\"message_stop\"}\n\n", "refusal"),
    ("openai-responses", "data: {\"type\":\"response.incomplete\",\"response\":{\"status\":\"incomplete\",\"incomplete_details\":{\"reason\":\"max_output_tokens\"},\"usage\":{\"input_tokens\":17,\"output_tokens\":3}}}\n\n", "max_output_tokens"),
    ("openai-responses", "data: {\"type\":\"response.incomplete\",\"response\":{\"status\":\"incomplete\",\"incomplete_details\":{\"reason\":\"content_filter\"}}}\n\n", "content_filter"),
    ("openai-responses", "data: {\"type\":\"response.incomplete\",\"response\":{\"status\":\"incomplete\",\"incomplete_details\":{\"reason\":\"opaque-private-value\"}}}\n\n", "response_incomplete"),
    ("openai-responses", "data: {\"type\":\"response.refusal.delta\",\"delta\":\"no\"}\n\ndata: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\"}}\n\n", "refusal"),
    ("openai-responses", "data: {\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"output\":[{\"type\":\"message\",\"content\":[{\"type\":\"refusal\",\"refusal\":\"no\"}]}]}}\n\n", "refusal"),
    ("openai-responses", "data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"context_length_exceeded\",\"message\":\"over limit\"}}}\n\n", "context_length_exceeded"),
  ] {
    let error = match recorded_stream(kind, body) {
      Failed(error) => error
      FailedWithUsage(error, _) => error
      _ => fail(kind + " reported success for " + code)
    }
    @test.assert_eq(error.provider_code, Some(code))
    @test.assert_eq(error.retryable, false)
    @test.assert_eq(error.message.contains("opaque-private-value"), false)
  }
}

async test "stream termination keeps usage embedded in the last text frame" {
  let frame = "data: {\"choices\":[{\"delta\":{\"content\":\"done\"},\"finish_reason\":\"stop\"}],\"usage\":{\"prompt_tokens\":18,\"completion_tokens\":6}}\n\n"
  guard recorded_stream("openai-compatible", frame) is Ok(result) else { fail("missing terminal result") }
  assert_eq(result.input_tokens, 18)
  assert_eq(result.output_tokens, 6)
  assert_eq(result.text, "done")
}

async test "stream failure preserves usage received before the failure" {
  let body = "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":19,\"completion_tokens\":4}}\n\ndata: {\"error\":{\"message\":\"stream broke\"}}\n\n"
  match recorded_stream("openai-compatible", body) {
    FailedWithUsage(failure, usage) => {
      @test.assert_eq(failure.status, 200)
      @test.assert_eq(usage.input_tokens, 19)
      @test.assert_eq(usage.output_tokens, 4)
      @test.assert_eq(usage.complete, true)
    }
    Failed(_) => @test.fail("stream usage was discarded")
    _ => @test.fail("expected stream failure")
  }
}

async test "stream cancellation preserves usage received before cancellation" {
  @async.with_task_group(group => {
    let upstream = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    group.spawn_bg(no_wait=true, async fn() {
      upstream.run_forever(async fn(_request, conn) {
        conn.send_response(200, "OK")
        conn.text.write("data: {\"choices\":[],\"usage\":{\"prompt_tokens\":12,\"completion_tokens\":3}}\n\n")
        conn.flush_partial_data()
        @async.sleep(20)
        conn.text.write("data: {\"choices\":[{\"delta\":{\"content\":\"late\"}}]}\n\n")
        conn.flush_partial_data()
        @async.sleep(100)
        conn.end_response()
      })
    })
    let config : @model.ProviderConfig = {
      id: "p_cancel_usage",
      kind: "openai-compatible",
      base_url: "http://127.0.0.1:" + upstream.local_addr().port.to_string(),
      api_key: "sk-test",
      models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }],
      headers: Map([]),
    }
    let mut cancelled = false
    let outcome = @model.stream_chat(
      config,
      "m1",
      "hello",
      "",
      async fn(channel, _delta) {
        if channel == "text" { cancelled = true }
        @async.sleep(0)
      },
      fn() { cancelled },
    )
    match outcome {
      CancelledWithUsage(usage) => {
        @test.assert_eq(usage.input_tokens, 12)
        @test.assert_eq(usage.output_tokens, 3)
        @test.assert_eq(usage.complete, true)
      }
      _ => @test.fail("expected cancellation with provider usage")
    }
  })
}

async test "stream termination supports explicit empty and inline Anthropic tool inputs" {
  for input in ["{}", "{\"path\":\"a.txt\"}"] {
    let stream = "data: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"tool_use\",\"id\":\"c1\",\"name\":\"read_file\",\"input\":" + input + "}}\n\ndata: {\"type\":\"content_block_stop\",\"index\":0}\n\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"tool_use\"}}\n\ndata: {\"type\":\"message_stop\"}\n\n"
    guard recorded_stream("anthropic", stream) is Ok(step) else { fail("complete input rejected") }
    assert_eq(step.tool_calls.length(), 1)
    assert_eq(step.tool_calls[0].arguments, input)
  }
}

async test "stream termination preserves usage and accepts complete tool calls" {
  let chat = "data: {\"choices\":[{\"delta\":{\"content\":\"ok\"},\"finish_reason\":\"stop\"}]}\n\ndata: {\"choices\":[],\"usage\":{\"prompt_tokens\":14,\"completion_tokens\":7}}\n\ndata: [DONE]\n\n"
  guard recorded_stream("openai-compatible", chat) is Ok(result) else { fail("chat stop") }
  @test.assert_eq(result.text, "ok")
  @test.assert_eq(result.input_tokens, 14)
  @test.assert_eq(result.output_tokens, 7)
  let tool = "data: {\"type\":\"content_block_start\",\"index\":0,\"content_block\":{\"type\":\"tool_use\",\"id\":\"t1\",\"name\":\"glob\",\"input\":{}}}\n\ndata: {\"type\":\"content_block_delta\",\"index\":0,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"pattern\\\":\\\"*\\\"}\"}}\n\ndata: {\"type\":\"message_delta\",\"delta\":{\"stop_reason\":\"tool_use\"},\"usage\":{\"output_tokens\":7}}\n\ndata: {\"type\":\"message_stop\"}\n\n"
  guard recorded_stream("anthropic", tool) is Ok(step) else { fail("tool handoff") }
  @test.assert_eq(step.tool_calls.length(), 1)
  @test.assert_eq(step.tool_calls[0].name, "glob")
  @test.assert_eq(step.output_tokens, 7)
}

test "openai SSE data parses text reasoning usage done and error" {
  match @model.openai_parse_data("{\"choices\":[{\"delta\":{\"content\":\"你好\"}}]}") {
    TextDelta(text) => @test.assert_eq(text, "你好")
    _ => @test.fail("expected text delta")
  }
  match @model.openai_parse_data("{\"choices\":[{\"delta\":{\"reasoning_content\":\"思考\"}}]}") {
    ReasoningDelta(text) => @test.assert_eq(text, "思考")
    _ => @test.fail("expected reasoning delta")
  }
  match @model.openai_parse_data("{\"choices\":[],\"usage\":{\"prompt_tokens\":12,\"completion_tokens\":5}}") {
    UsageDelta(Some(12), Some(5), _, _) => ()
    _ => @test.fail("expected usage delta")
  }
  match @model.openai_parse_data("[DONE]") {
    Done => ()
    _ => @test.fail("expected done")
  }
  match @model.openai_parse_data("{\"error\":{\"message\":\"boom\"}}") {
    ErrorDelta(message) => @test.assert_eq(message, "boom")
    _ => @test.fail("expected error delta")
  }
  match @model.openai_parse_data("not json") {
    Noop => ()
    _ => @test.fail("expected noop")
  }
}

test "openai SSE data parses tool call deltas" {
  match @model.openai_parse_data("{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":1,\"id\":\"call_1\",\"function\":{\"name\":\"read_file\",\"arguments\":\"{\\\"path\\\":\"}}]}}]}") {
    ToolCallDelta(index, call_id, name, arguments) => {
      @test.assert_eq(index, 1)
      @test.assert_eq(call_id, Some("call_1"))
      @test.assert_eq(name, Some("read_file"))
      @test.assert_eq(arguments, "{\"path\":")
    }
    _ => @test.fail("expected tool call delta")
  }
  match @model.openai_parse_data("{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":1,\"function\":{\"arguments\":\"\\\"a.txt\\\"}\"}}]}}]}") {
    ToolCallDelta(index, call_id, name, arguments) => {
      @test.assert_eq(index, 1)
      @test.assert_eq(call_id, None)
      @test.assert_eq(name, None)
      @test.assert_eq(arguments, "\"a.txt\"}")
    }
    _ => @test.fail("expected tool call arguments delta")
  }
}

test "openai SSE data parses multiple tool calls in one chunk" {
  match @model.openai_parse_data("{\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_a\",\"function\":{\"name\":\"read_file\",\"arguments\":\"{\"}},{\"index\":1,\"id\":\"call_b\",\"function\":{\"name\":\"shell\",\"arguments\":\"{\"}}]}}]}") {
    ToolCallsDelta(items) => {
      @test.assert_eq(items.length(), 2)
      @test.assert_eq(items[0].index, 0)
      @test.assert_eq(items[0].id, Some("call_a"))
      @test.assert_eq(items[0].name, Some("read_file"))
      @test.assert_eq(items[1].index, 1)
      @test.assert_eq(items[1].id, Some("call_b"))
      @test.assert_eq(items[1].name, Some("shell"))
    }
    _ => @test.fail("expected multiple tool call deltas")
  }
}

test "anthropic SSE data parses tool use start and json deltas" {
  match @model.anthropic_parse_data("{\"type\":\"content_block_start\",\"index\":2,\"content_block\":{\"type\":\"tool_use\",\"id\":\"toolu_1\",\"name\":\"write_file\"}}") {
    ToolCallDelta(index, call_id, name, arguments) => {
      @test.assert_eq(index, 2)
      @test.assert_eq(call_id, Some("toolu_1"))
      @test.assert_eq(name, Some("write_file"))
      @test.assert_eq(arguments, "")
    }
    _ => @test.fail("expected tool use start")
  }
  match @model.anthropic_parse_data("{\"type\":\"content_block_delta\",\"index\":2,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"path\\\":\\\"b.txt\\\"}\"}}") {
    ToolCallDelta(index, call_id, name, arguments) => {
      @test.assert_eq(index, 2)
      @test.assert_eq(call_id, None)
      @test.assert_eq(name, None)
      @test.assert_eq(arguments, "{\"path\":\"b.txt\"}")
    }
    _ => @test.fail("expected input json delta")
  }
}

test "responses SSE data parses text reasoning tool calls usage done and error" {
  match @model.responses_parse_data("{\"type\":\"response.output_text.delta\",\"delta\":\"你好\"}") {
    TextDelta(text) => @test.assert_eq(text, "你好")
    _ => @test.fail("expected responses text delta")
  }
  match @model.responses_parse_data("{\"type\":\"response.output_text.done\",\"text\":\"你好世界\"}") {
    TextFinal(text) => @test.assert_eq(text, "你好世界")
    _ => @test.fail("expected responses text final")
  }
  match @model.responses_parse_data("{\"type\":\"response.refusal.delta\",\"delta\":\"不能处理\"}") {
    TextDelta(text) => @test.assert_eq(text, "不能处理")
    _ => @test.fail("expected responses refusal delta")
  }
  match @model.responses_parse_data("{\"type\":\"response.reasoning_summary_text.delta\",\"delta\":\"思考\"}") {
    ReasoningDelta(text) => @test.assert_eq(text, "思考")
    _ => @test.fail("expected responses reasoning delta")
  }
  match @model.responses_parse_data("{\"type\":\"response.reasoning_text.done\",\"text\":\"完整推理\"}") {
    ReasoningFinal(text) => @test.assert_eq(text, "完整推理")
    _ => @test.fail("expected responses reasoning final")
  }
  match @model.responses_parse_data("{\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"id\":\"rs_1\",\"type\":\"reasoning\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"完整推理\"}],\"encrypted_content\":\"enc_1\"}}") {
    ReasoningItem(item) => {
      @test.assert_eq(item.stringify().contains("\"id\":\"rs_1\""), true)
      @test.assert_eq(
        item.stringify().contains("\"encrypted_content\":\"enc_1\""),
        true,
      )
    }
    _ => @test.fail("expected responses reasoning item")
  }
  match @model.responses_parse_data("{\"type\":\"response.output_item.added\",\"output_index\":2,\"item\":{\"type\":\"function_call\",\"id\":\"fc_1\",\"call_id\":\"call_1\",\"name\":\"read_file\",\"arguments\":\"\"}}") {
    ToolCallDelta(index, call_id, name, arguments) => {
      @test.assert_eq(index, 2)
      @test.assert_eq(call_id, Some("call_1"))
      @test.assert_eq(name, Some("read_file"))
      @test.assert_eq(arguments, "")
    }
    _ => @test.fail("expected responses function call start")
  }
  match @model.responses_parse_data("{\"type\":\"response.function_call_arguments.delta\",\"output_index\":2,\"item_id\":\"fc_1\",\"delta\":\"{\\\"path\\\":\"}") {
    ToolCallDelta(index, call_id, name, arguments) => {
      @test.assert_eq(index, 2)
      @test.assert_eq(call_id, None)
      @test.assert_eq(name, None)
      @test.assert_eq(arguments, "{\"path\":")
    }
    _ => @test.fail("expected responses function call arguments delta")
  }
  match @model.responses_parse_data("{\"type\":\"response.function_call_arguments.done\",\"output_index\":2,\"item_id\":\"fc_1\",\"arguments\":\"{\\\"path\\\":\\\"a.txt\\\"}\"}") {
    ToolCallFinal(index, call_id, name, arguments) => {
      @test.assert_eq(index, 2)
      @test.assert_eq(call_id, None)
      @test.assert_eq(name, None)
      @test.assert_eq(arguments, "{\"path\":\"a.txt\"}")
    }
    _ => @test.fail("expected responses function call arguments done")
  }
  match @model.responses_parse_data("{\"type\":\"response.output_item.done\",\"output_index\":1,\"item\":{\"type\":\"function_call\",\"id\":\"fc_2\",\"call_id\":\"call_2\",\"name\":\"shell\",\"arguments\":\"{\\\"command\\\":\\\"echo hi\\\"}\"}}") {
    ToolCallFinal(index, call_id, name, arguments) => {
      @test.assert_eq(index, 1)
      @test.assert_eq(call_id, Some("call_2"))
      @test.assert_eq(name, Some("shell"))
      @test.assert_eq(arguments, "{\"command\":\"echo hi\"}")
    }
    _ => @test.fail("expected responses function call done")
  }
  match @model.responses_parse_data("{\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"output_text\",\"text\":\"完整回复\"}]}}") {
    TextFinal(text) => @test.assert_eq(text, "完整回复")
    _ => @test.fail("expected responses message final")
  }
  match @model.responses_parse_data("{\"type\":\"response.completed\",\"response\":{\"usage\":{\"input_tokens\":12,\"output_tokens\":5,\"input_tokens_details\":{\"cached_tokens\":3,\"cache_write_tokens\":1}}}}") {
    UsageDelta(Some(12), Some(5), Some(3), Some(1)) => ()
    _ => @test.fail("expected responses usage delta")
  }
  match @model.responses_parse_data("{\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"server_error\",\"message\":\"boom\"}}}") {
    ErrorDelta(message) => @test.assert_eq(message, "boom")
    _ => @test.fail("expected responses failed error")
  }
  match @model.responses_parse_data("{\"type\":\"error\",\"code\":\"bad\",\"message\":\"bad request\"}") {
    ErrorDelta(message) => @test.assert_eq(message, "bad request")
    _ => @test.fail("expected responses error event")
  }
  match @model.responses_parse_data("[DONE]") {
    Done => ()
    _ => @test.fail("expected responses done")
  }
  match @model.responses_parse_data("not json") {
    Noop => ()
    _ => @test.fail("expected responses noop")
  }
}

async test "stream_agent aggregates openai tool call deltas into ordered calls" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured_user_agents : Array[String] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(request, conn) {
        match request.headers.get(@http.CaseInsensitiveString("User-Agent")) {
          Some(value) => captured_user_agents.push(value)
          None => ()
        }
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"id\":\"call_1\",\"function\":{\"name\":\"read_file\",\"arguments\":\"{\\\"path\\\":\"}},{\"index\":1,\"id\":\"call_2\",\"function\":{\"name\":\"shell\",\"arguments\":\"{\\\"command\\\":\"}}]}}]}\n\n",
        )
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"tool_calls\":[{\"index\":0,\"function\":{\"arguments\":\"\\\"a.txt\\\"}\"}},{\"index\":1,\"function\":{\"arguments\":\"\\\"echo hi\\\"}\"}}]}}]}\n\n",
        )
        conn.text.write(
          "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":11,\"completion_tokens\":4}}\n\n",
        )
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let config : @model.ProviderConfig = {
      id: "p_openai",
      kind: "openai-compatible",
      base_url: "http://127.0.0.1:" + port.to_string() + "/v1",
      api_key: "sk-test",
      models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }],
      headers: Map([]),
    }
    let messages = [
      @json.parse("{\"role\":\"user\",\"content\":\"hi\"}"),
    ]
    let tools = [
      @json.parse("{\"name\":\"read_file\",\"description\":\"read\",\"input_schema\":{\"type\":\"object\"}}"),
    ]
    let on_delta : async (String, String) -> Unit = async fn(_channel, _delta) {
      @async.sleep(0)
    }
    let never_cancelled = fn() { false }
    match @model.stream_agent(
      config,
      "m1",
      messages,
      tools,
      "system",
      on_delta,
      never_cancelled,
    ) {
      Ok(result) => {
        @test.assert_eq(result.input_tokens, 11)
        @test.assert_eq(result.output_tokens, 4)
        @test.assert_eq(result.tool_calls.length(), 2)
        @test.assert_eq(result.tool_calls[0].id, "call_1")
        @test.assert_eq(result.tool_calls[0].name, "read_file")
        @test.assert_eq(result.tool_calls[0].arguments, "{\"path\":\"a.txt\"}")
        @test.assert_eq(result.tool_calls[1].id, "call_2")
        @test.assert_eq(result.tool_calls[1].name, "shell")
        @test.assert_eq(result.tool_calls[1].arguments, "{\"command\":\"echo hi\"}")
      }
      _ => @test.fail("expected openai tool call result")
    }
    @test.assert_eq(captured_user_agents.length(), 1)
    @test.assert_eq(captured_user_agents[0], @platform.user_agent())
    @test.assert_eq(captured_user_agents[0].has_prefix("Moder/"), true)
  })
}

async test "stream_agent maps openai responses requests and aggregates events" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured_paths : Array[String] = []
    let captured : Array[Json] = []
    let captured_user_agents : Array[String] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(request, conn) {
        captured_paths.push(request.path)
        captured.push(@json.parse(conn.text.read_all()))
        match request.headers.get(@http.CaseInsensitiveString("User-Agent")) {
          Some(value) => captured_user_agents.push(value)
          None => ()
        }
        conn.send_response(200, "OK")
        conn.text.write(
          "event: response.created\ndata: {\"type\":\"response.created\",\"response\":{\"id\":\"resp_1\",\"status\":\"in_progress\",\"output\":[]}}\n\n",
        )
        conn.text.write(
          "event: response.reasoning_summary_text.delta\ndata: {\"type\":\"response.reasoning_summary_text.delta\",\"item_id\":\"rs_1\",\"output_index\":0,\"summary_index\":0,\"delta\":\"先读取\"}\n\n",
        )
        conn.text.write(
          "event: response.output_item.done\ndata: {\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":{\"id\":\"rs_1\",\"type\":\"reasoning\",\"summary\":[{\"type\":\"summary_text\",\"text\":\"先读取\"}],\"encrypted_content\":\"enc_1\"}}\n\n",
        )
        conn.text.write(
          "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"item_id\":\"msg_1\",\"output_index\":1,\"content_index\":0,\"delta\":\"你好\"}\n\n",
        )
        conn.text.write(
          "event: response.output_text.delta\ndata: {\"type\":\"response.output_text.delta\",\"item_id\":\"msg_1\",\"output_index\":1,\"content_index\":0,\"delta\":\"，世界\"}\n\n",
        )
        conn.text.write(
          "event: response.output_text.done\ndata: {\"type\":\"response.output_text.done\",\"item_id\":\"msg_1\",\"output_index\":1,\"content_index\":0,\"text\":\"你好，世界\"}\n\n",
        )
        conn.text.write(
          "event: response.output_item.added\ndata: {\"type\":\"response.output_item.added\",\"output_index\":2,\"item\":{\"id\":\"fc_1\",\"type\":\"function_call\",\"status\":\"in_progress\",\"call_id\":\"call_1\",\"name\":\"read_file\",\"arguments\":\"\"}}\n\n",
        )
        conn.text.write(
          "event: response.function_call_arguments.delta\ndata: {\"type\":\"response.function_call_arguments.delta\",\"item_id\":\"fc_1\",\"output_index\":2,\"delta\":\"{\\\"path\\\":\"}\n\n",
        )
        conn.text.write(
          "event: response.function_call_arguments.delta\ndata: {\"type\":\"response.function_call_arguments.delta\",\"item_id\":\"fc_1\",\"output_index\":2,\"delta\":\"\\\"a.txt\\\"}\"}\n\n",
        )
        conn.text.write(
          "event: response.function_call_arguments.done\ndata: {\"type\":\"response.function_call_arguments.done\",\"item_id\":\"fc_1\",\"output_index\":2,\"arguments\":\"{\\\"path\\\":\\\"a.txt\\\"}\"}\n\n",
        )
        conn.text.write(
          "event: response.output_item.added\ndata: {\"type\":\"response.output_item.added\",\"output_index\":3,\"item\":{\"id\":\"fc_2\",\"type\":\"function_call\",\"status\":\"in_progress\",\"call_id\":\"call_2\",\"name\":\"shell\",\"arguments\":\"\"}}\n\n",
        )
        conn.text.write(
          "event: response.function_call_arguments.delta\ndata: {\"type\":\"response.function_call_arguments.delta\",\"item_id\":\"fc_2\",\"output_index\":3,\"delta\":\"{\\\"command\\\":\\\"echo hi\\\"}\"}\n\n",
        )
        conn.text.write(
          "event: response.output_item.done\ndata: {\"type\":\"response.output_item.done\",\"output_index\":3,\"item\":{\"id\":\"fc_2\",\"type\":\"function_call\",\"status\":\"completed\",\"call_id\":\"call_2\",\"name\":\"shell\",\"arguments\":\"{\\\"command\\\":\\\"echo hi\\\"}\"}}\n\n",
        )
        conn.text.write(
          "event: response.completed\ndata: {\"type\":\"response.completed\",\"response\":{\"id\":\"resp_1\",\"status\":\"completed\",\"usage\":{\"input_tokens\":21,\"output_tokens\":8,\"input_tokens_details\":{\"cached_tokens\":4,\"cache_write_tokens\":0}}}}\n\n",
        )
        conn.end_response()
      })
    })
    let custom_headers : Map[String, String] = Map([])
    custom_headers.set("User-Agent", "custom-moder-client/9.9")
    let config : @model.ProviderConfig = {
      id: "p_responses",
      kind: "openai-responses",
      base_url: "http://127.0.0.1:" + port.to_string() + "/v1",
      api_key: "sk-test",
      models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }],
      headers: custom_headers,
    }
    let messages = [
      @json.parse("{\"role\":\"user\",\"content\":\"hi\"}"),
      @json.parse("{\"role\":\"assistant\",\"content\":\"working\",\"reasoning_items\":[{\"type\":\"reasoning\",\"id\":\"rs_prev\",\"summary\":[],\"encrypted_content\":\"enc_prev\"}],\"tool_calls\":[{\"id\":\"call_prev\",\"type\":\"function\",\"function\":{\"name\":\"read_file\",\"arguments\":\"{\\\"path\\\":\\\"prev.txt\\\"}\"}}]}"),
      @json.parse("{\"role\":\"tool\",\"tool_call_id\":\"call_prev\",\"content\":\"prev output\"}"),
    ]
    let tools = [
      @json.parse("{\"name\":\"read_file\",\"description\":\"read\",\"input_schema\":{\"type\":\"object\"}}"),
    ]
    let text_deltas : Array[String] = []
    let reasoning_deltas : Array[String] = []
    let on_delta : async (String, String) -> Unit = async fn(channel, delta) {
      if channel == "text" {
        text_deltas.push(delta)
      } else if channel == "reasoning" {
        reasoning_deltas.push(delta)
      }
      @async.sleep(0)
    }
    let outcome = @model.stream_agent(
      config,
      "m1",
      messages,
      tools,
      "SYSTEM_RULES",
      on_delta,
      fn() { false },
    )
    match outcome {
      Ok(result) => {
        @test.assert_eq(result.text, "你好，世界")
        @test.assert_eq(result.reasoning, "先读取")
        @test.assert_eq(result.reasoning_items.length(), 1)
        @test.assert_eq(
          result.reasoning_items[0].stringify().contains(
            "\"encrypted_content\":\"enc_1\"",
          ),
          true,
        )
        @test.assert_eq(result.input_tokens, 21)
        @test.assert_eq(result.output_tokens, 8)
        @test.assert_eq(result.cache_read_tokens, 4)
        @test.assert_eq(result.cache_write_tokens, 0)
        @test.assert_eq(result.tool_calls.length(), 2)
        @test.assert_eq(result.tool_calls[0].id, "call_1")
        @test.assert_eq(result.tool_calls[0].name, "read_file")
        @test.assert_eq(result.tool_calls[0].arguments, "{\"path\":\"a.txt\"}")
        @test.assert_eq(result.tool_calls[1].id, "call_2")
        @test.assert_eq(result.tool_calls[1].name, "shell")
        @test.assert_eq(
          result.tool_calls[1].arguments,
          "{\"command\":\"echo hi\"}",
        )
      }
      _ => @test.fail("expected responses tool call result")
    }
    @test.assert_eq(text_deltas, ["你好", "，世界"])
    @test.assert_eq(reasoning_deltas, ["先读取"])
    @test.assert_eq(captured.length(), 1)
    @test.assert_eq(captured_paths.length(), 1)
    @test.assert_eq(captured_paths[0], "/v1/responses")
    @test.assert_eq(captured_user_agents, ["custom-moder-client/9.9"])
    let request = captured[0]
    @test.assert_eq(model_test_string(request, "model"), "m1")
    @test.assert_eq(model_test_string(request, "instructions"), "SYSTEM_RULES")
    @test.assert_eq(model_test_bool(request, "stream"), true)
    @test.assert_eq(model_test_bool(request, "store"), false)
    @test.assert_eq(model_test_number(request, "max_output_tokens"), 1024.0)
    let include_items = model_test_array(request, "include")
    @test.assert_eq(include_items.length(), 1)
    @test.assert_eq(
      include_items[0].stringify() == "\"reasoning.encrypted_content\"",
      true,
    )
    let input_items = model_test_array(request, "input")
    @test.assert_eq(input_items.length(), 5)
    @test.assert_eq(model_test_string(input_items[0], "role"), "user")
    @test.assert_eq(model_test_string(input_items[0], "content"), "hi")
    @test.assert_eq(model_test_string(input_items[1], "type"), "reasoning")
    @test.assert_eq(model_test_string(input_items[1], "id"), "rs_prev")
    @test.assert_eq(
      model_test_string(input_items[1], "encrypted_content"),
      "enc_prev",
    )
    @test.assert_eq(model_test_string(input_items[2], "role"), "assistant")
    @test.assert_eq(model_test_string(input_items[2], "content"), "working")
    @test.assert_eq(model_test_string(input_items[3], "type"), "function_call")
    @test.assert_eq(model_test_string(input_items[3], "call_id"), "call_prev")
    @test.assert_eq(
      model_test_string(input_items[3], "arguments"),
      "{\"path\":\"prev.txt\"}",
    )
    @test.assert_eq(
      model_test_string(input_items[4], "type"),
      "function_call_output",
    )
    @test.assert_eq(model_test_string(input_items[4], "call_id"), "call_prev")
    @test.assert_eq(model_test_string(input_items[4], "output"), "prev output")
    let response_tools = model_test_array(request, "tools")
    @test.assert_eq(response_tools.length(), 1)
    @test.assert_eq(model_test_string(response_tools[0], "type"), "function")
    @test.assert_eq(model_test_string(response_tools[0], "name"), "read_file")
    @test.assert_eq(model_test_string(response_tools[0], "description"), "read")
    @test.assert_eq(
      response_tools[0].stringify().contains("\"parameters\""),
      true,
    )
  })
}

async test "stream_agent aggregates anthropic tool_use blocks into calls" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":7,\"output_tokens\":1}}}\n\n",
        )
        conn.text.write(
          "data: {\"type\":\"content_block_start\",\"index\":2,\"content_block\":{\"type\":\"tool_use\",\"id\":\"toolu_1\",\"name\":\"write_file\"}}\n\n",
        )
        conn.text.write(
          "data: {\"type\":\"content_block_delta\",\"index\":2,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"{\\\"path\\\":\\\"b.txt\\\",\"}}\n\n",
        )
        conn.text.write(
          "data: {\"type\":\"content_block_delta\",\"index\":2,\"delta\":{\"type\":\"input_json_delta\",\"partial_json\":\"\\\"content\\\":\\\"hi\\\"}\"}}\n\n",
        )
        conn.text.write(
          "data: {\"type\":\"message_delta\",\"usage\":{\"output_tokens\":5}}\n\n",
        )
        conn.text.write("data: {\"type\":\"message_stop\"}\n\n")
        conn.end_response()
      })
    })
    let config : @model.ProviderConfig = {
      id: "p_anthropic",
      kind: "anthropic",
      base_url: "http://127.0.0.1:" + port.to_string(),
      api_key: "sk-test",
      models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }],
      headers: Map([]),
    }
    let messages = [
      @json.parse("{\"role\":\"user\",\"content\":\"write\"}"),
    ]
    let tools = [
      @json.parse("{\"name\":\"write_file\",\"description\":\"write\",\"input_schema\":{\"type\":\"object\"}}"),
    ]
    let on_delta : async (String, String) -> Unit = async fn(_channel, _delta) {
      @async.sleep(0)
    }
    let never_cancelled = fn() { false }
    match @model.stream_agent(
      config,
      "m1",
      messages,
      tools,
      "system",
      on_delta,
      never_cancelled,
    ) {
      Ok(result) => {
        @test.assert_eq(result.input_tokens, 7)
        @test.assert_eq(result.output_tokens, 5)
        @test.assert_eq(result.tool_calls.length(), 1)
        @test.assert_eq(result.tool_calls[0].id, "toolu_1")
        @test.assert_eq(result.tool_calls[0].name, "write_file")
        @test.assert_eq(
          result.tool_calls[0].arguments,
          "{\"path\":\"b.txt\",\"content\":\"hi\"}",
        )
      }
      _ => @test.fail("expected anthropic tool call result")
    }
  })
}

fn model_test_string(value : Json, key : String) -> String {
  match value {
    Object(map) =>
      match map.get(key) {
        Some(String(text)) => text
        _ => ""
      }
    _ => ""
  }
}

fn model_test_array(value : Json, key : String) -> Array[Json] {
  match value {
    Object(map) =>
      match map.get(key) {
        Some(Array(items)) => items
        _ => []
      }
    _ => []
  }
}

fn model_test_bool(value : Json, key : String) -> Bool {
  match value {
    Object(map) =>
      match map.get(key) {
        Some(True) => true
        _ => false
      }
    _ => false
  }
}

fn model_test_number(value : Json, key : String) -> Double {
  match value {
    Object(map) =>
      match map.get(key) {
        Some(Number(number, ..)) => number
        _ => -1.0
      }
    _ => -1.0
  }
}

async test "provider request serializers preserve roles and tool result IDs" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        captured.push(@json.parse(conn.text.read_all()))
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n",
        )
        conn.text.write(
          "data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"ok\"}}\n\n",
        )
        conn.text.write("data: {\"type\":\"message_stop\"}\n\n")
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let messages = [
      @json.parse("{\"role\":\"user\",\"content\":\"USER_CONTEXT\"}"),
      @json.parse("{\"role\":\"assistant\",\"content\":\"ASSISTANT_CONTEXT\",\"reasoning_items\":[{\"type\":\"reasoning\",\"id\":\"rs_prev\",\"summary\":[],\"encrypted_content\":\"enc_prev\"}],\"tool_calls\":[{\"id\":\"call_ctx\",\"type\":\"function\",\"function\":{\"name\":\"read_file\",\"arguments\":\"{\\\"path\\\":\\\"a.txt\\\"}\"}}]}"),
      @json.parse("{\"role\":\"tool\",\"tool_call_id\":\"call_ctx\",\"content\":\"TOOL_CONTEXT\"}"),
    ]
    let on_delta : async (String, String) -> Unit = async fn(_channel, _delta) {
      @async.sleep(0)
    }
    let openai_config : @model.ProviderConfig = {
      id: "p_openai_roles",
      kind: "openai-compatible",
      base_url: "http://127.0.0.1:" + port.to_string() + "/v1",
      api_key: "sk-test",
      models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }],
      headers: Map([]),
    }
    let anthropic_config : @model.ProviderConfig = {
      id: "p_anthropic_roles",
      kind: "anthropic",
      base_url: "http://127.0.0.1:" + port.to_string(),
      api_key: "sk-test",
      models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }],
      headers: Map([]),
    }
    let responses_config : @model.ProviderConfig = {
      id: "p_responses_roles",
      kind: "openai-responses",
      base_url: "http://127.0.0.1:" + port.to_string() + "/v1",
      api_key: "sk-test",
      models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }],
      headers: Map([]),
    }
    let never_cancelled = fn() { false }
    let openai_outcome = @model.stream_agent(
      openai_config,
      "m1",
      messages,
      [],
      "SYSTEM_RULES",
      on_delta,
      never_cancelled,
    )
    match openai_outcome {
      Ok(_) => ()
      _ => @test.fail("expected OpenAI-compatible request to succeed")
    }
    let anthropic_outcome = @model.stream_agent(
      anthropic_config,
      "m1",
      messages,
      [],
      "SYSTEM_RULES",
      on_delta,
      never_cancelled,
    )
    match anthropic_outcome {
      Ok(_) => ()
      _ => @test.fail("expected Anthropic request to succeed")
    }
    let responses_outcome = @model.stream_agent(
      responses_config,
      "m1",
      messages,
      [],
      "SYSTEM_RULES",
      on_delta,
      never_cancelled,
    )
    match responses_outcome {
      Ok(_) => ()
      _ => @test.fail("expected Responses request to succeed")
    }
    @test.assert_eq(captured.length(), 3)
    let openai_messages = model_test_array(captured[0], "messages")
    @test.assert_eq(model_test_string(openai_messages[0], "role"), "system")
    @test.assert_eq(model_test_string(openai_messages[0], "content"), "SYSTEM_RULES")
    @test.assert_eq(model_test_string(openai_messages[1], "role"), "user")
    @test.assert_eq(model_test_string(openai_messages[1], "content"), "USER_CONTEXT")
    @test.assert_eq(model_test_string(openai_messages[2], "role"), "assistant")
    @test.assert_eq(openai_messages[2].stringify().contains("call_ctx"), true)
    @test.assert_eq(model_test_string(openai_messages[3], "role"), "tool")
    @test.assert_eq(
      model_test_string(openai_messages[3], "tool_call_id"),
      "call_ctx",
    )
    @test.assert_eq(model_test_string(openai_messages[3], "content"), "TOOL_CONTEXT")
    @test.assert_eq(openai_messages[0].stringify().contains("USER_CONTEXT"), false)
    @test.assert_eq(
      captured[0].stringify().contains("reasoning_items"),
      false,
    )
    @test.assert_eq(captured[0].stringify().contains("enc_prev"), false)

    @test.assert_eq(model_test_string(captured[1], "system"), "SYSTEM_RULES")
    let anthropic_messages = model_test_array(captured[1], "messages")
    @test.assert_eq(anthropic_messages.length(), 3)
    @test.assert_eq(model_test_string(anthropic_messages[0], "role"), "user")
    @test.assert_eq(
      anthropic_messages[0].stringify().contains("USER_CONTEXT"),
      true,
    )
    @test.assert_eq(model_test_string(anthropic_messages[1], "role"), "assistant")
    @test.assert_eq(anthropic_messages[1].stringify().contains("call_ctx"), true)
    @test.assert_eq(model_test_string(anthropic_messages[2], "role"), "user")
    @test.assert_eq(
      anthropic_messages[2].stringify().contains("tool_result"),
      true,
    )
    @test.assert_eq(anthropic_messages[2].stringify().contains("call_ctx"), true)
    @test.assert_eq(
      anthropic_messages[2].stringify().contains("TOOL_CONTEXT"),
      true,
    )
    @test.assert_eq(captured[1].stringify().contains("ASSISTANT_CONTEXT"), true)
    @test.assert_eq(captured[1].stringify().contains("enc_prev"), false)

    @test.assert_eq(model_test_string(captured[2], "instructions"), "SYSTEM_RULES")
    @test.assert_eq(model_test_string(captured[2], "messages"), "")
    let responses_input = model_test_array(captured[2], "input")
    @test.assert_eq(responses_input.length(), 5)
    @test.assert_eq(model_test_string(responses_input[0], "role"), "user")
    @test.assert_eq(model_test_string(responses_input[0], "content"), "USER_CONTEXT")
    @test.assert_eq(model_test_string(responses_input[1], "type"), "reasoning")
    @test.assert_eq(model_test_string(responses_input[1], "id"), "rs_prev")
    @test.assert_eq(
      model_test_string(responses_input[1], "encrypted_content"),
      "enc_prev",
    )
    @test.assert_eq(model_test_string(responses_input[2], "role"), "assistant")
    @test.assert_eq(
      model_test_string(responses_input[2], "content"),
      "ASSISTANT_CONTEXT",
    )
    @test.assert_eq(model_test_string(responses_input[3], "type"), "function_call")
    @test.assert_eq(model_test_string(responses_input[3], "call_id"), "call_ctx")
    @test.assert_eq(model_test_string(responses_input[3], "name"), "read_file")
    @test.assert_eq(
      model_test_string(responses_input[3], "arguments"),
      "{\"path\":\"a.txt\"}",
    )
    @test.assert_eq(
      model_test_string(responses_input[4], "type"),
      "function_call_output",
    )
    @test.assert_eq(model_test_string(responses_input[4], "call_id"), "call_ctx")
    @test.assert_eq(model_test_string(responses_input[4], "output"), "TOOL_CONTEXT")
  })
}

test "anthropic SSE data parses text usage stop and error" {
  match @model.anthropic_parse_data("{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"世界\"}}") {
    TextDelta(text) => @test.assert_eq(text, "世界")
    _ => @test.fail("expected text delta")
  }
  match @model.anthropic_parse_data("{\"type\":\"content_block_delta\",\"delta\":{\"type\":\"thinking_delta\",\"thinking\":\"推理\"}}") {
    ReasoningDelta(text) => @test.assert_eq(text, "推理")
    _ => @test.fail("expected reasoning delta")
  }
  match @model.anthropic_parse_data("{\"type\":\"message_start\",\"message\":{\"usage\":{\"input_tokens\":9,\"cache_read_input_tokens\":2}}}") {
    UsageDelta(Some(9), _, Some(2), _) => ()
    _ => @test.fail("expected usage delta")
  }
  match @model.anthropic_parse_data("{\"type\":\"message_stop\"}") {
    Done => ()
    _ => @test.fail("expected done")
  }
  match @model.anthropic_parse_data("{\"type\":\"error\",\"error\":{\"message\":\"bad\"}}") {
    ErrorDelta(message) => @test.assert_eq(message, "bad")
    _ => @test.fail("expected error delta")
  }
}

test "provider retry helpers parse retry-after and compute backoff" {
  @test.assert_eq(@model.parse_retry_after_ms("2"), 2000)
  @test.assert_eq(@model.parse_retry_after_ms(" 0 "), 0)
  @test.assert_eq(@model.parse_retry_after_ms("abc"), 0)
  @test.assert_eq(@model.parse_retry_after_ms("1.5"), 0)
  @test.assert_eq(@model.retry_delay_ms(1, 0), 100)
  @test.assert_eq(@model.retry_delay_ms(2, 0), 200)
  @test.assert_eq(@model.retry_delay_ms(3, 0), 400)
  @test.assert_eq(@model.retry_delay_ms(1, 1500), 1500)
}

fn retry_test_config(port : UInt16) -> @model.ProviderConfig {
  {
    id: "p_retry",
    kind: "openai-compatible",
    base_url: "http://127.0.0.1:" + port.to_string() + "/v1",
    api_key: "sk-retry-test",
    models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }],
    headers: Map([]),
  }
}

async test "stream_chat retries 429 and 5xx before succeeding" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        requests = requests + 1
        if requests == 1 {
          let headers : Map[@http.CaseInsensitiveString, String] = Map([])
          headers.set(@http.CaseInsensitiveString("Retry-After"), "0")
          conn.send_response(429, "Too Many Requests", extra_headers=headers)
          conn.end_response()
        } else if requests == 2 {
          conn.send_response(500, "Server Error")
          conn.end_response()
        } else {
          conn.send_response(200, "OK")
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"重试成功\"}}]}\n\n",
          )
          conn.text.write("data: [DONE]\n\n")
          conn.end_response()
        }
      })
    })
    let config = retry_test_config(port)
    let deltas : Array[String] = []
    let on_delta : async (String, String) -> Unit = async fn(_channel, delta) {
      deltas.push(delta)
      @async.sleep(0)
    }
    let outcome = @model.stream_chat(
      config,
      "m1",
      "hi",
      "sys",
      on_delta,
      fn() { false },
    )
    match outcome {
      Ok(result) => {
        @test.assert_eq(result.text, "重试成功")
        @test.assert_eq(deltas.length(), 1)
        @test.assert_eq(deltas[0], "重试成功")
      }
      _ => @test.fail("expected retry to succeed")
    }
    @test.assert_eq(requests, 3)
  })
}

async test "stream_chat stops after retry exhaustion with retryable failure" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        requests = requests + 1
        let headers : Map[@http.CaseInsensitiveString, String] = Map([])
        headers.set(@http.CaseInsensitiveString("Retry-After"), "0")
        conn.send_response(429, "Too Many Requests", extra_headers=headers)
        conn.end_response()
      })
    })
    let config = retry_test_config(port)
    let on_delta : async (String, String) -> Unit = async fn(_channel, _delta) {
      @async.sleep(0)
    }
    let outcome = @model.stream_chat(
      config,
      "m1",
      "hi",
      "sys",
      on_delta,
      fn() { false },
    )
    match outcome {
      Failed(failure) => {
        @test.assert_eq(failure.status, 429)
        @test.assert_eq(failure.category, "rate_limit")
        @test.assert_eq(failure.retryable, true)
      }
      _ => @test.fail("expected retryable failure after exhaustion")
    }
    @test.assert_eq(requests, 4)
  })
}

async test "stream_chat does not retry 400 401 or 403" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut status = 400
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        requests = requests + 1
        conn.send_response(status, "Rejected")
        conn.end_response()
      })
    })
    let config = retry_test_config(port)
    let on_delta : async (String, String) -> Unit = async fn(_channel, _delta) {
      @async.sleep(0)
    }
    let statuses = [400, 401, 403]
    let mut expected_requests = 0
    for code in statuses {
      status = code
      expected_requests = expected_requests + 1
      let outcome = @model.stream_chat(
        config,
        "m1",
        "hi",
        "sys",
        on_delta,
        fn() { false },
      )
      match outcome {
        Failed(failure) => {
          @test.assert_eq(failure.status, code)
          @test.assert_eq(failure.retryable, false)
        }
        _ => @test.fail("expected non-retryable failure")
      }
      @test.assert_eq(requests, expected_requests)
    }
  })
}

async test "stream_chat cancels during retry backoff without further requests" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        requests = requests + 1
        let headers : Map[@http.CaseInsensitiveString, String] = Map([])
        headers.set(@http.CaseInsensitiveString("Retry-After"), "5")
        conn.send_response(429, "Too Many Requests", extra_headers=headers)
        conn.end_response()
      })
    })
    let config = retry_test_config(port)
    let mut cancelled = false
    group.spawn_bg(no_wait=true, async fn() {
      @async.sleep(80)
      cancelled = true
    })
    let on_delta : async (String, String) -> Unit = async fn(_channel, _delta) {
      @async.sleep(0)
    }
    let outcome = @model.stream_chat(
      config,
      "m1",
      "hi",
      "sys",
      on_delta,
      fn() { cancelled },
    )
    match outcome {
      Cancelled => ()
      _ => @test.fail("expected cancellation during backoff")
    }
    @test.assert_eq(requests, 1)
  })
}

async test "stream_chat does not retry after streamed delta or stream error" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        requests = requests + 1
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"content\":\"半截\"}}]}\n\n",
        )
        conn.text.write(
          "data: {\"error\":{\"message\":\"stream broke\"}}\n\n",
        )
        conn.end_response()
      })
    })
    let config = retry_test_config(port)
    let deltas : Array[String] = []
    let on_delta : async (String, String) -> Unit = async fn(_channel, delta) {
      deltas.push(delta)
      @async.sleep(0)
    }
    let outcome = @model.stream_chat(
      config,
      "m1",
      "hi",
      "sys",
      on_delta,
      fn() { false },
    )
    match outcome {
      Failed(failure) => {
        @test.assert_eq(failure.status, 200)
        @test.assert_eq(failure.message.contains("stream broke"), true)
        @test.assert_eq(failure.retryable, false)
      }
      _ => @test.fail("expected stream error failure")
    }
    @test.assert_eq(deltas.length(), 1)
    @test.assert_eq(requests, 1)
  })
}

async test "stream_chat does not retry retryable stream failure after emitted delta" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        requests = requests + 1
        let headers : Map[@http.CaseInsensitiveString, String] = Map([])
        headers.set(@http.CaseInsensitiveString("Content-Length"), "1000")
        conn.send_response(200, "OK", extra_headers=headers)
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"content\":\"半截\"}}]}\n\n",
        )
        conn.flush_partial_data()
        conn.close()
      })
    })
    let config = retry_test_config(port)
    let deltas : Array[String] = []
    let on_delta : async (String, String) -> Unit = async fn(_channel, delta) {
      deltas.push(delta)
      @async.sleep(0)
    }
    let outcome = @model.stream_chat(
      config,
      "m1",
      "hi",
      "sys",
      on_delta,
      fn() { false },
    )
    match outcome {
      Failed(failure) => {
        @test.assert_eq(failure.status, 200)
        @test.assert_eq(failure.retryable, true)
      }
      FailedWithUsage(failure, _) => {
        @test.assert_eq(failure.status, 200)
        @test.assert_eq(failure.retryable, true)
      }
      _ => @test.fail("expected retryable stream read failure")
    }
    @test.assert_eq(deltas, ["半截"])
    @test.assert_eq(requests, 1)
  })
}
