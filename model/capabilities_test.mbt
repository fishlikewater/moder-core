async test "provider capability validation rejects unsupported vision before network" {
  let config : @model.ProviderConfig = {
    id: "p1",
    kind: "openai-compatible",
    base_url: "http://127.0.0.1:1/v1",
    api_key: "secret",
    models: [{ id: "text-only", context_window: 8192, max_output: 1024, capabilities: ["text"] }],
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
