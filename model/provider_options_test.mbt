async test "normalized request options reach the OpenAI compatible adapter" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        captured.push(@json.parse(conn.text.read_all()))
        conn.send_response(200, "OK")
        conn.text.write("data: {\"choices\":[{\"delta\":{\"content\":\"ok\"}}]}\n\n")
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let config : @model.ProviderConfig = {
      id: "p1",
      kind: "openai-compatible",
      base_url: "http://127.0.0.1:" + port.to_string() + "/v1",
      api_key: "sk-test",
      models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [] }],
      headers: Map([]),
    }
    let outcome = @model.stream_agent_with_options(
      config,
      "m1",
      [{ "role": "user", "content": "hello" }],
      [],
      "",
      Some(@json.parse("{\"temperature\":0.7,\"topP\":0.4,\"maxOutputTokens\":33,\"toolChoice\":\"none\",\"responseFormat\":{\"type\":\"json_object\"},\"promptCache\":\"auto\",\"parallelToolCalls\":false}")),
      async fn(_, _) { @async.sleep(0) },
      fn() { false },
    )
    match outcome {
      @model.ModelOutcome::Ok(_) => ()
      _ => fail("expected provider success")
    }
    assert_eq(captured.length(), 1)
    match captured[0] {
      Object(map) => {
        assert_eq(map.get("temperature"), Some(Json::number(0.7)))
        assert_eq(map.get("top_p"), Some(Json::number(0.4)))
        assert_eq(map.get("max_tokens"), Some(Json::number(33.0, repr="33")))
        assert_eq(map.get("tool_choice"), Some(Json::string("none")))
        assert_eq(map.get("prompt_cache_key"), Some(Json::string("moder")))
        assert_eq(map.get("parallel_tool_calls"), Some(Json::boolean(false)))
      }
      _ => fail("expected provider request object")
    }
  })
}

async test "unknown request options fail before opening a provider connection" {
  let config : @model.ProviderConfig = {
    id: "p1",
    kind: "openai-compatible",
    base_url: "http://127.0.0.1:1/v1",
    api_key: "sk-test",
    models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [] }],
    headers: Map([]),
  }
  let outcome = @model.stream_agent_with_options(
    config,
    "m1",
    [{ "role": "user", "content": "hello" }],
    [],
    "",
    Some(@json.parse("{\"unknown\":true}")),
    async fn(_, _) { @async.sleep(0) },
    fn() { false },
  )
  match outcome {
    @model.ModelOutcome::Failed(failure) => {
      assert_eq(failure.category, "invalid_request")
      assert_eq(failure.provider_code, Some("unknown_request_option"))
    }
    _ => fail("expected invalid request failure")
  }
}

async test "Anthropic maps tool choice and rejects options it cannot preserve" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        captured.push(@json.parse(conn.text.read_all()))
        conn.send_response(200, "OK")
        conn.text.write("data: {\"type\":\"message_start\",\"message\":{\"usage\":{}}}\n\n")
        conn.text.write("data: {\"type\":\"content_block_delta\",\"delta\":{\"type\":\"text_delta\",\"text\":\"ok\"}}\n\n")
        conn.text.write("data: {\"type\":\"message_stop\"}\n\n")
        conn.end_response()
      })
    })
    let config : @model.ProviderConfig = {
      id: "p1",
      kind: "anthropic",
      base_url: "http://127.0.0.1:" + port.to_string(),
      api_key: "sk-test",
      models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [] }],
      headers: Map([]),
    }
    let outcome = @model.stream_agent_with_options(
      config,
      "m1",
      [{ "role": "user", "content": "hello" }],
      [{ "name": "lookup", "description": "lookup", "input_schema": { "type": "object" } }],
      "",
      Some(@json.parse("{\"toolChoice\":\"required\"}")),
      async fn(_, _) { @async.sleep(0) },
      fn() { false },
    )
    match outcome {
      @model.ModelOutcome::Ok(_) => ()
      @model.ModelOutcome::Failed(failure) =>
        fail("expected Anthropic provider success: " + failure.message)
      _ => fail("expected Anthropic provider success: cancelled")
    }
    assert_eq(captured.length(), 1)
    match captured[0] {
      Object(map) =>
        match map.get("tool_choice") {
          Some(Object(choice)) => assert_eq(choice.get("type"), Some(Json::string("any")))
          _ => fail("expected Anthropic tool_choice")
        }
      _ => fail("expected provider request object")
    }
    let unsupported = @model.stream_agent_with_options(
      config,
      "m1",
      [{ "role": "user", "content": "hello" }],
      [],
      "",
      Some(@json.parse("{\"responseFormat\":{\"type\":\"json_object\"}}")),
      async fn(_, _) { @async.sleep(0) },
      fn() { false },
    )
    match unsupported {
      @model.ModelOutcome::Failed(failure) => {
        assert_eq(failure.provider_code, Some("unsupported_responseFormat"))
        assert_eq(captured.length(), 1)
      }
      _ => fail("expected unsupported Anthropic option")
    }
  })
}
