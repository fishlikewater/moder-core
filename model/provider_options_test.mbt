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
      models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }],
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
    models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }],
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

async test "chat reasoning and responses format reach the wire without exceeding model output" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let captured : Array[Json] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        captured.push(@json.parse(conn.text.read_all()))
        conn.send_response(200, "OK")
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let config : @model.ProviderConfig = {
      id: "p1",
      kind: "openai-compatible",
      base_url: "http://127.0.0.1:" + port.to_string() + "/v1",
      api_key: "sk-test",
      models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }],
      headers: Map([]),
    }
    let options = @json.parse(
      "{\"reasoningEffort\":\"high\",\"maxOutputTokens\":128,\"responseFormat\":{\"type\":\"json_object\"}}",
    )
    let chat = @model.stream_agent_with_options(
      config, "m1", [{ "role": "user", "content": "hello" }], [], "",
      Some(options), async fn(_, _) { @async.sleep(0) }, fn() { false },
    )
    match chat {
      @model.ModelOutcome::Ok(_) => ()
      _ => fail("expected chat success")
    }
    let responses = @model.stream_agent_with_options(
      { ..config, kind: "openai-responses" }, "m1",
      [{ "role": "user", "content": "hello" }], [], "",
      Some(options), async fn(_, _) { @async.sleep(0) }, fn() { false },
    )
    match responses {
      @model.ModelOutcome::Ok(_) => ()
      _ => fail("expected responses success")
    }
    assert_eq(captured.length(), 2)
    match captured[0] {
      Object(body) => {
        assert_eq(body.get("reasoning_effort"), Some(Json::string("high")))
        assert_eq(body.get("max_tokens"), Some(@model.json_int(128)))
        assert_eq(body.get("response_format"), Some(@json.parse("{\"type\":\"json_object\"}")))
      }
      _ => fail("expected chat request")
    }
    match captured[1] {
      Object(body) => {
        assert_eq(body.get("text"), Some(@json.parse("{\"format\":{\"type\":\"json_object\"}}")))
        assert_eq(body.get("max_output_tokens"), Some(@model.json_int(128)))
        assert_eq(body.get("reasoning"), Some(@json.parse("{\"effort\":\"high\"}")))
      }
      _ => fail("expected responses request")
    }
  })
}

async fn send_options(
  base_url : String,
  kind : String,
  options : Json,
) -> @model.ModelOutcome {
  let config : @model.ProviderConfig = {
    id: "p1",
    kind,
    base_url,
    api_key: "sk-test",
    models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }],
    headers: Map([]),
  }
  @model.stream_agent_with_options(
    config, "m1", [{ "role": "user", "content": "hello" }],
    [{ "name": "lookup", "input_schema": { "type": "object" } }], "",
    Some(options), async fn(_, _) { @async.sleep(0) }, fn() { false },
  )
}

async test "named tools and structured outputs use adapter wire shapes" {
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let url = "http://127.0.0.1:" + server.local_addr().port.to_string()
    let bodies : Array[Json] = []
    group.spawn_bg(no_wait=true, async fn() {
      server.run_forever(async fn(_, conn) {
        bodies.push(@json.parse(conn.text.read_all()))
        conn.send_response(200, "OK")
        if bodies.length() == 3 {
          conn.text.write("data: {\"type\":\"message_stop\"}\n\n")
        } else {
          conn.text.write("data: [DONE]\n\n")
        }
        conn.end_response()
      })
    })
    let named : Json = { "type": "function", "function": { "name": "lookup" } }
    let schema : Json = { "type": "object", "additionalProperties": false }
    let format : Json = {
      "type": "json_schema",
      "json_schema": { "name": "answer", "strict": true, "schema": schema },
    }
    for kind in ["openai-compatible", "openai-responses", "anthropic"] {
      let options = @model.make_json_object([
        ("temperature", Json::number(0.5)),
        ("topP", Json::number(0.7)),
        ("maxOutputTokens", @model.json_int(23)),
        ("toolChoice", named),
      ])
      if kind != "anthropic" && options is Object(fields) {
        fields.set("responseFormat", format)
        fields.set("promptCache", Json::string("auto"))
        fields.set("parallelToolCalls", Json::boolean(true))
      }
      match send_options(url, kind, options) {
        @model.ModelOutcome::Ok(_) => ()
        _ => fail("unexpected failure: " + kind)
      }
      guard bodies[bodies.length() - 1] is Object(body) else { fail("missing request") }
      assert_eq(body.get("temperature"), Some(Json::number(0.5)))
      assert_eq(body.get("top_p"), Some(Json::number(0.7)))
      if kind != "anthropic" {
        assert_eq(body.get("prompt_cache_key"), Some(Json::string("moder")))
        assert_eq(body.get("parallel_tool_calls"), Some(Json::boolean(true)))
      }
      if kind == "openai-responses" {
        let expected : Json = { "format": {
          "type": "json_schema", "name": "answer", "strict": true, "schema": schema,
        } }
        assert_eq(body.get("text"), Some(expected))
        assert_eq(body.get("response_format"), None)
        assert_eq(body.get("max_output_tokens"), Some(@model.json_int(23)))
        assert_eq(body.get("tool_choice"), Some({ "type": "function", "name": "lookup" }))
      } else {
        assert_eq(body.get("max_tokens"), Some(@model.json_int(23)))
        if kind == "anthropic" {
          assert_eq(body.get("tool_choice"), Some({ "type": "tool", "name": "lookup" }))
        } else {
          assert_eq(body.get("tool_choice"), Some(named))
          assert_eq(body.get("response_format"), Some(format))
        }
      }
    }
  })
}

async test "invalid request contracts never reach the wire" {
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let url = "http://127.0.0.1:" + server.local_addr().port.to_string()
    let received : Array[String] = []
    group.spawn_bg(no_wait=true, async fn() {
      server.run_forever(async fn(_, conn) {
        received.push(conn.text.read_all())
        conn.send_response(200, "OK")
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let invalid : Array[Json] = [
      { "maxOutputTokens": 1025 },
      { "maxOutputTokens": 1.5 },
      { "toolChoice": { "name": "missing" } },
      { "toolChoice": { "type": "function", "function": {} } },
      { "responseFormat": { "type": "json_schema", "json_schema": { "name": "x" } } },
      { "responseFormat": { "type": "json_schema", "json_schema": { "name": "x", "schema": {}, "strict": 1 } } },
      { "responseFormat": { "type": "unrecognized" } },
    ]
    for kind in ["openai-compatible", "openai-responses", "anthropic"] {
      for options in invalid {
        guard send_options(url, kind, options) is @model.ModelOutcome::Failed(error) else {
          fail(kind + " accepted " + options.stringify())
        }
        assert_eq(error.category, "invalid_request")
        assert_false(error.retryable)
      }
    }
    let unsupported : Array[Json] = [
      { "temperature": 1.1 }, { "reasoningEffort": "high" },
      { "promptCache": "auto" }, { "parallelToolCalls": false },
      { "responseFormat": { "type": "json_object" } },
    ]
    for options in unsupported {
      guard send_options(url, "anthropic", options) is @model.ModelOutcome::Failed(error) else {
        fail("Anthropic accepted " + options.stringify())
      }
      assert_eq(error.category, "invalid_request")
    }
    assert_eq(received.length(), 0)
  })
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
      models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }],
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
