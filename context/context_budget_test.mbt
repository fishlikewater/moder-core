fn budget_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

test "context budget includes prompt tools history and image estimate" {
  let messages = [
    budget_obj([
      ("role", Json::string("user")),
      ("content", Json::string("请识别这张图片")),
      (
        "attachments",
        Json::array([
          budget_obj([
            ("mime", Json::string("image/png")),
            ("name", Json::string("photo.png")),
            ("sizeBytes", Json::number(1048576.0, repr="1048576")),
          ]),
        ]),
      ),
    ]),
  ]
  let tools = [budget_obj([("name", Json::string("read_file"))])]
  let model = @model.ProviderModel::{
    id: "vision-model",
    context_window: 4096,
    max_output: 512,
    capabilities: [],
    token_counter: "generic-v1",
    token_counter_explicit: false,
  }
  let budget = @context.estimate_context("You are helpful.", messages, tools, model)
  assert_eq(budget.window_tokens, 4096)
  assert_eq(budget.effective_window_tokens, 3584)
  assert_true(budget.system_tokens > 0)
  assert_true(budget.tool_tokens > 0)
  assert_true(budget.history_tokens > 0)
  assert_true(budget.image_tokens > 0)
  assert_true(budget.used_tokens > 0)
  assert_eq(budget.estimated, true)
  assert_eq(budget.source, "core-estimate")
  assert_eq(budget.image_count, 1)
  assert_eq(budget.image_bytes, 1048576)
  assert_eq(budget.image_tokens_estimated, true)
  assert_true(budget.to_json().stringify().contains("\"imageCount\":1"))
}

test "turn budget reserves the effective output without mutating the model" {
  let model : @model.ProviderModel = {
    id: "m1", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false,
  }
  let config : @model.ProviderConfig = {
    id: "p1", kind: "openai-responses", base_url: "", api_key: "",
    models: [model], headers: Map([]),
  }
  let meter = @context.ContextMeter::new()
  for kind in ["openai-compatible", "openai-responses", "anthropic"] {
    let provider = { ..config, kind }
    guard provider.compile_agent_request("m1", [], Some({ "maxOutputTokens": 23 })) is Ok(request) else {
      fail("expected valid maxOutputTokens")
    }
    let budget = meter.budget(100, 20, request.context_model)
    assert_eq(budget.reserved_output_tokens, 23)
    assert_eq(budget.remaining_tokens, 8192 - 23 - 120)
    guard provider.compile_agent_request("m1", [], None) is Ok(default_request) else {
      fail("expected legacy request")
    }
    assert_eq(meter.budget(100, 20, default_request.context_model).reserved_output_tokens, 1024)
  }
}

test "context budget reconciles provider input tokens without changing window" {
  let model = @model.ProviderModel::{
    id: "model",
    context_window: 128000,
    max_output: 4096,
    capabilities: [],
    token_counter: "generic-v1",
    token_counter_explicit: false,
  }
  let estimated = @context.estimate_context(
    "system",
    [budget_obj([("role", Json::string("user")), ("content", Json::string("hello"))])],
    [],
    model,
  )
  let actual = estimated.reconcile(321)
  assert_eq(actual.window_tokens, 128000)
  assert_eq(actual.used_tokens, 321)
  assert_eq(actual.remaining_tokens, 123583)
  assert_eq(actual.estimated, false)
  assert_eq(actual.source, "provider-usage")
}

test "provider usage records cache calibration and compression snapshots" {
  let model = @model.ProviderModel::{ id: "model", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }
  let estimated = @context.estimate_context(
    "system",
    [budget_obj([("role", Json::string("user")), ("content", Json::string("hello"))])],
    [],
    model,
  )
  let calibrated = estimated.reconcile_usage(321, 200, 30).with_compression(900, 321)
  assert_eq(calibrated.cache_read_tokens, 200)
  assert_eq(calibrated.cache_write_tokens, 30)
  assert_eq(calibrated.used_tokens, 321)
  assert_eq(calibrated.remaining_tokens, 6847)
  assert_eq(calibrated.compression_before_tokens, 900)
  assert_eq(calibrated.compression_after_tokens, 321)
  assert_eq(calibrated.compression_savings_tokens, 579)
  let json = calibrated.to_json().stringify()
  assert_true(json.contains("\"cacheReadTokens\":200"))
  assert_true(json.contains("\"compressionSavingsTokens\":579"))
  let anthropic = estimated.reconcile_provider_usage(321, 200, 30, true)
  assert_eq(anthropic.used_tokens, 551)
  assert_eq(anthropic.remaining_tokens, 6617)
  assert_eq(anthropic.cache_read_tokens, 200)
  assert_eq(anthropic.cache_write_tokens, 30)
  assert_eq(anthropic.source, "provider-usage")
}

test "image bytes are estimated separately from serialized attachment metadata" {
  let model = @model.ProviderModel::{ id: "vision", context_window: 8192, max_output: 0, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }
  let plain = budget_obj([
    ("role", Json::string("user")),
    ("content", Json::string("看图")),
  ])
  let with_image = budget_obj([
    ("role", Json::string("user")),
    ("content", Json::string("看图")),
    ("attachments", Json::array([
      budget_obj([
        ("mime", Json::string("image/png")),
        ("sizeBytes", Json::number(4096.0, repr="4096")),
      ]),
    ])),
  ])
  let plain_budget = @context.estimate_context("", [plain], [], model)
  let image_budget = @context.estimate_context("", [with_image], [], model)
  assert_eq(image_budget.history_tokens, plain_budget.history_tokens)
  assert_eq(image_budget.image_count, 1)
  assert_eq(image_budget.image_bytes, 4096)
  assert_true(image_budget.used_tokens > plain_budget.used_tokens)
}

test "context budget keeps unknown model window explicit" {
  let model = @model.ProviderModel::{ id: "custom", context_window: 0, max_output: 0, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }
  let budget = @context.estimate_context(
    "system",
    [budget_obj([("role", Json::string("user")), ("content", Json::string("hello"))])],
    [],
    model,
  )
  assert_eq(budget.window_tokens, 0)
  assert_eq(budget.remaining_tokens, 0)
  assert_eq(budget.source, "unknown")
  assert_eq(budget.to_json().stringify().contains("\"source\":\"unknown\""), true)
}

test "context meter accumulates history incrementally" {
  let model = @model.ProviderModel::{ id: "model", context_window: 8192, max_output: 1024, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }
  let meter = @context.ContextMeter::new()
  let first = [budget_obj([("role", Json::string("user")), ("content", Json::string("first"))])]
  let second = [budget_obj([("role", Json::string("assistant")), ("content", Json::string("second"))])]
  meter.add_messages(first)
  let one = meter.budget(10, 20, model)
  meter.add_messages(second)
  let two = meter.budget(10, 20, model)
  assert_eq(two.history_tokens > one.history_tokens, true)
  let full = @context.estimate_context(
    "",
    [first[0], second[0]],
    [],
    model,
  )
  assert_eq(two.history_tokens, full.history_tokens)
}
