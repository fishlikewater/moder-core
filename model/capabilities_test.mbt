test "explicit capability restrictions apply even without a tool catalog" {
  let config : @model.ProviderConfig = {
    id: "p1", kind: "openai-responses", base_url: "", api_key: "",
    models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: ["text"], token_counter: "generic-v1", token_counter_explicit: false }],
    headers: Map([]),
  }
  let cases : Array[(Json, String)] = [
    ({ "reasoningEffort": "high" }, "reasoning_not_supported"),
    ({ "responseFormat": { "type": "json_object" } }, "structured_output_not_supported"),
    ({ "promptCache": "auto" }, "prompt_cache_not_supported"),
    ({ "parallelToolCalls": true }, "parallel_tool_calls_not_supported"),
  ]
  for example in cases {
    guard config.compile_agent_request("m1", [], Some(example.0)) is Err(error) else {
      fail("expected declared capability rejection")
    }
    assert_eq(error.category, "provider_capability")
    assert_eq(error.provider_code, Some(example.1))
  }
}

test "anthropic rejects every explicit prompt cache option before capability checks" {
  let tool : Json = {
    "name": "lookup",
    "description": "lookup",
    "input_schema": { "type": "object" },
  }
  let cases : Array[(Array[String], Array[Json])] = [
    (["text"], []),
    (["text"], [tool]),
    (["text", "tools"], [tool]),
    (["text", "tools", "promptCache"], [tool]),
  ]
  for example in cases {
    let config : @model.ProviderConfig = {
      id: "p1", kind: "anthropic", base_url: "", api_key: "",
      models: [{ id: "m1", context_window: 8192, max_output: 1024, capabilities: example.0, token_counter: "generic-v1", token_counter_explicit: false }],
      headers: Map([]),
    }
    for requested in ["auto", "disabled"] {
      guard config.compile_agent_request(
        "m1",
        example.1,
        Some({ "promptCache": Json::string(requested) }),
      ) is Err(error) else {
        fail("expected anthropic adapter rejection")
      }
      assert_eq(error.category, "invalid_request")
      assert_eq(error.provider_code, Some("unsupported_promptCache"))
    }
    guard config.compile_agent_request(
      "m1",
      example.1,
      Some({ "promptCache": Json::string("always") }),
    ) is Err(invalid) else {
      fail("expected invalid prompt cache option rejection")
    }
    assert_eq(invalid.category, "invalid_request")
    assert_eq(invalid.provider_code, Some("invalid_promptCache"))
  }
}

async test "provider capability validation rejects unsupported vision before network" {
  let config : @model.ProviderConfig = {
    id: "p1",
    kind: "openai-compatible",
    base_url: "http://127.0.0.1:1/v1",
    api_key: "secret",
    models: [{ id: "text-only", context_window: 8192, max_output: 1024, capabilities: ["text"], token_counter: "generic-v1", token_counter_explicit: false }],
    headers: Map([]),
  }
  let attachment = @model.make_json_object([
    ("mime", Json::string("image/png")),
    ("path", Json::string("missing.png")),
  ])
  let message = @model.make_json_object([
    ("role", Json::string("user")),
    ("content", Json::string("look")),
    ("attachments", Json::array([attachment])),
  ])
  let noop : async (String, String) -> Unit = async fn(_channel, _delta) {
    @async.sleep(0)
  }
  let outcome = @model.stream_agent(
    config,
    "text-only",
    [message],
    [],
    "",
    noop,
    fn() { false },
  )
  match outcome {
    @model.ModelOutcome::Failed(failure) => {
      assert_eq(failure.category, "provider_capability")
      assert_eq(failure.provider_code, Some("vision_not_supported"))
    }
    _ => fail("unsupported vision must fail before network")
  }
}
