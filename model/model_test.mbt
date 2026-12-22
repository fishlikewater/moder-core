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
    ErrorDelta(_) => ()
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

async test "stream_agent aggregates openai tool call deltas into ordered calls" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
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
      models: [{ id: "m1", context_window: 8192, max_output: 1024 }],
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
      models: [{ id: "m1", context_window: 8192, max_output: 1024 }],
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
      @json.parse("{\"role\":\"assistant\",\"content\":\"ASSISTANT_CONTEXT\",\"tool_calls\":[{\"id\":\"call_ctx\",\"type\":\"function\",\"function\":{\"name\":\"read_file\",\"arguments\":\"{\\\"path\\\":\\\"a.txt\\\"}\"}}]}"),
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
      models: [{ id: "m1", context_window: 8192, max_output: 1024 }],
      headers: Map([]),
    }
    let anthropic_config : @model.ProviderConfig = {
      id: "p_anthropic_roles",
      kind: "anthropic",
      base_url: "http://127.0.0.1:" + port.to_string(),
      api_key: "sk-test",
      models: [{ id: "m1", context_window: 8192, max_output: 1024 }],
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
    @test.assert_eq(captured.length(), 2)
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
    ErrorDelta(_) => ()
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
    models: [{ id: "m1", context_window: 8192, max_output: 1024 }],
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
      Failed(failure) => @test.assert_eq(failure.status, 200)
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
      _ => @test.fail("expected retryable stream read failure")
    }
    @test.assert_eq(deltas, ["半截"])
    @test.assert_eq(requests, 1)
  })
}
