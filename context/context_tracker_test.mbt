fn tracker_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn tracker_message(content : String) -> Json {
  tracker_obj([
    ("role", Json::string("user")),
    ("content", Json::string(content)),
  ])
}

fn tracker_model(
  id : String,
  window : Int,
  counter : String,
  explicit : Bool,
) -> @model.ProviderModel {
  {
    id,
    context_window: window,
    max_output: 1024,
    capabilities: [],
    token_counter: counter,
    token_counter_explicit: explicit,
  }
}

test "token counter profiles are deterministic and distinguish Chinese code and JSON" {
  let chinese = "你好世界"
  assert_eq(@context.count_text_tokens(chinese, @context.GenericV1), 4)
  assert_eq(@context.count_text_tokens(chinese, @context.CompactV1), 3)
  assert_eq(@context.count_text_tokens(chinese, @context.DenseV1), 5)
  let code = "fn main() { return 42; }"
  let json_text = "{\"name\":\"value\",\"items\":[1,2,3]}"
  for sample in [chinese, code, json_text] {
    let generic = @context.count_text_tokens(sample, @context.GenericV1)
    let compact = @context.count_text_tokens(sample, @context.CompactV1)
    let dense = @context.count_text_tokens(sample, @context.DenseV1)
    assert_true(dense > generic)
    assert_true(generic > compact)
    assert_true(compact > 0)
    assert_eq(generic, @context.count_text_tokens(sample, @context.GenericV1))
  }
  assert_true(
    @context.count_text_tokens(code, @context.GenericV1) !=
    @context.count_text_tokens(json_text, @context.GenericV1),
  )
}

test "tracker exposes fallback and explicit model counter profiles" {
  let fallback = tracker_model("m", 8192, "generic-v1", false)
  let fallback_budget = @context.estimate_context("", [], [], fallback)
  assert_eq(fallback_budget.counter_profile, "generic-v1")
  assert_eq(fallback_budget.counter_source, "generic-fallback")
  assert_eq(fallback_budget.snapshot_model, "m")
  let explicit = tracker_model("m", 8192, "generic-v1", true)
  let explicit_budget = @context.estimate_context("", [], [], explicit)
  assert_eq(explicit_budget.counter_source, "model-profile")
  let compact = tracker_model("m", 8192, "compact-v1", true)
  let tracker = @context.ContextTracker::new("openai-compatible", compact)
  tracker.add_messages([tracker_message("你好世界")])
  let budget = tracker.budget(compact)
  assert_eq(budget.counter_profile, "compact-v1")
  let generic_tracker = @context.ContextTracker::new("openai-compatible", fallback)
  generic_tracker.add_messages([tracker_message("你好世界")])
  assert_true(
    budget.history_tokens < generic_tracker.budget(fallback).history_tokens,
  )
}

test "tracker anchors complete provider usage then measures only increments" {
  let model = tracker_model("m1", 8192, "generic-v1", true)
  let tracker = @context.ContextTracker::new("openai-compatible", model)
  tracker.bind_provider("p1")
  tracker.set_prompt("system", [])
  tracker.add_messages([tracker_message("hello")])
  let initial = tracker.budget(model)
  let local_before = initial.estimated_prompt_tokens
  assert_eq(initial.snapshot_model, "p1/m1")
  assert_eq(initial.measurement_source, "none")
  assert_eq(initial.used_tokens, local_before)
  assert_eq(initial.next_request_budget_tokens, initial.remaining_tokens)
  tracker.reconcile("p1", "m1", local_before + 200, 0, 0, false, true)
  let anchored = tracker.budget(model)
  assert_eq(anchored.snapshot_model, "p1/m1")
  assert_eq(anchored.measurement_source, "provider-usage")
  assert_eq(anchored.measurement_model, "p1/m1")
  assert_eq(anchored.calibration_delta_tokens, 200)
  assert_eq(anchored.measured_prompt_tokens, local_before + 200)
  assert_eq(anchored.incremental_tokens, 0)
  assert_eq(anchored.used_tokens, local_before + 200)
  assert_eq(anchored.remaining_tokens, 8192 - 1024 - local_before - 200)
  assert_eq(anchored.estimated, false)
  tracker.add_messages([tracker_message("a longer second message")])
  let incremental = tracker.budget(model)
  assert_true(incremental.estimated_prompt_tokens > local_before)
  assert_true(incremental.incremental_tokens > 0)
  assert_eq(incremental.used_tokens, anchored.used_tokens + incremental.incremental_tokens)
  assert_eq(incremental.estimated, true)
  assert_eq(incremental.measurement_source, "provider-usage")
  tracker.reconcile("p1", "m1", incremental.estimated_prompt_tokens + 100, 0, 0, false, true)
  let reanchored = tracker.budget(model)
  assert_eq(reanchored.incremental_tokens, 0)
  assert_eq(reanchored.calibration_delta_tokens, 100)
  assert_eq(reanchored.used_tokens, reanchored.measured_prompt_tokens)
}

test "missing usage never anchors and invalidates an old anchor" {
  let model = tracker_model("m1", 8192, "generic-v1", false)
  let fresh = @context.ContextTracker::new("openai-compatible", model)
  fresh.bind_provider("p1")
  fresh.add_messages([tracker_message("hello")])
  fresh.reconcile("p1", "m1", 0, 0, 0, false, false)
  let fresh_budget = fresh.budget(model)
  assert_eq(fresh_budget.measurement_source, "none")
  assert_eq(fresh_budget.accounting_complete, false)
  assert_eq(fresh_budget.remaining_tokens, 0)
  assert_eq(fresh_budget.used_tokens, 0)
  let tracker = @context.ContextTracker::new("openai-compatible", model)
  tracker.bind_provider("p1")
  tracker.add_messages([tracker_message("hello")])
  let local_before = tracker.budget(model).estimated_prompt_tokens
  tracker.reconcile("p1", "m1", local_before + 20, 0, 0, false, true)
  assert_eq(tracker.budget(model).measurement_source, "provider-usage")
  tracker.reconcile("p1", "m1", 0, 0, 0, false, false)
  let stale = tracker.budget(model)
  assert_eq(stale.measurement_source, "stale")
  assert_eq(stale.measured_prompt_tokens, local_before + 20)
  assert_eq(stale.accounting_complete, false)
  assert_eq(stale.used_tokens, 0)
  assert_eq(stale.remaining_tokens, 0)
  assert_eq(stale.next_request_budget_tokens, 0)
  assert_eq(stale.source, "unknown")
}

test "cache read and write do not reduce logical context under either provider convention" {
  let model = tracker_model("m1", 8192, "generic-v1", false)
  let baseline_tracker = @context.ContextTracker::new(
    "openai-compatible",
    model,
  )
  baseline_tracker.bind_provider("p1")
  baseline_tracker.reconcile("p1", "m1", 500, 0, 0, false, true)
  let baseline = baseline_tracker.budget(model)
  let cached_tracker = @context.ContextTracker::new(
    "openai-compatible",
    model,
  )
  cached_tracker.bind_provider("p1")
  cached_tracker.reconcile("p1", "m1", 500, 200, 30, false, true)
  let cached = cached_tracker.budget(model)
  assert_eq(cached.used_tokens, baseline.used_tokens)
  assert_true(cached.used_tokens >= 500)
  let anthropic = @context.ContextTracker::new("anthropic", model)
  anthropic.bind_provider("p1")
  anthropic.reconcile("p1", "m1", 500, 200, 30, true, true)
  let additive = anthropic.budget(model)
  assert_eq(additive.used_tokens, 730)
  assert_true(additive.used_tokens > baseline.used_tokens)
}

test "tracker marks model identity mismatch stale and reset clears measurement" {
  let model = tracker_model("m1", 8192, "generic-v1", false)
  let tracker = @context.ContextTracker::new("openai-compatible", model)
  tracker.bind_provider("p1")
  tracker.add_messages([tracker_message("hello")])
  let local_before = tracker.budget(model).estimated_prompt_tokens
  tracker.reconcile("p1", "m1", local_before + 50, 0, 0, false, true)
  tracker.reconcile("p2", "m1", local_before + 60, 0, 0, false, true)
  let stale = tracker.budget(model)
  assert_eq(stale.measurement_source, "stale")
  assert_eq(stale.accounting_complete, false)
  tracker.reset([tracker_message("short")])
  let reset_budget = tracker.budget(model)
  assert_eq(reset_budget.snapshot_model, "p1/m1")
  assert_eq(reset_budget.measurement_model, "")
  assert_eq(reset_budget.measurement_source, "none")
  assert_eq(reset_budget.accounting_complete, true)
  assert_eq(reset_budget.used_tokens, reset_budget.estimated_prompt_tokens)
  let compact = tracker_model("m1", 8192, "compact-v1", true)
  tracker.reconcile("p1", "m1", reset_budget.estimated_prompt_tokens + 10, 0, 0, false, true)
  let changed = tracker.budget(compact)
  assert_eq(changed.measurement_source, "stale")
  assert_eq(changed.accounting_complete, false)
}

test "unknown window is explicit and incomplete accounting never fakes remaining budget" {
  let model = tracker_model("unknown", 0, "generic-v1", false)
  let budget = @context.estimate_context("system", [], [], model)
  assert_eq(budget.window_source, "unknown")
  assert_eq(budget.source, "unknown")
  assert_eq(budget.remaining_tokens, 0)
  assert_eq(budget.next_request_budget_tokens, 0)
  let small = tracker_model("small", 100, "generic-v1", false)
  let incomplete = @context.estimate_context(
    "system that does not fit",
    [],
    [],
    small,
  )
  let tracker = @context.ContextTracker::new("openai-compatible", small)
  tracker.bind_provider("p1")
  tracker.add_messages([tracker_message("hello")])
  tracker.reconcile("p1", "small", 0, 0, 0, false, false)
  let decision = @context.ContextPolicy::default().decide(tracker.budget(small), false)
  assert_eq(decision.reason, "context_accounting_incomplete")
  let continued = match decision.action {
    @context.Continue => true
    _ => false
  }
  assert_eq(continued, true)
  assert_eq(incomplete.remaining_tokens, 0)
}

test "image estimates respond to resolution detail and provider semantics" {
  let low_64 = @context.count_image_tokens(64, 64, "low", @context.GenericV1)
  let auto_64 = @context.count_image_tokens(64, 64, "auto", @context.GenericV1)
  let high_64 = @context.count_image_tokens(64, 64, "high", @context.GenericV1)
  let auto_big = @context.count_image_tokens(2048, 2048, "auto", @context.GenericV1)
  assert_eq(low_64, 256)
  assert_eq(auto_64, 256)
  assert_true(high_64 > low_64)
  assert_true(auto_big > high_64)
  assert_true(
    @context.count_image_tokens(1024, 1024, "low", @context.GenericV1) <
    @context.count_image_tokens(1024, 1024, "high", @context.GenericV1),
  )
  assert_true(
    @context.count_image_tokens(2048, 2048, "auto", @context.DenseV1) >
    @context.count_image_tokens(2048, 2048, "auto", @context.GenericV1),
  )
  assert_eq(
    @context.count_image_tokens(2048, 2048, "high", @context.GenericV1),
    936,
  )
  assert_true(
    @context.count_image_tokens(100000, 100000, "high", @context.GenericV1) <= 4096,
  )
  let model = tracker_model("vision", 8192, "generic-v1", false)
  let attachment = tracker_obj([
    ("mime", Json::string("image/png")),
    ("sizeBytes", Json::number(4096.0, repr="4096")),
    ("width", Json::number(2048.0, repr="2048")),
    ("height", Json::number(2048.0, repr="2048")),
    ("detail", Json::string("high")),
  ])
  let message = tracker_obj([
    ("role", Json::string("user")),
    ("content", Json::string("look")),
    ("attachments", Json::array([attachment])),
  ])
  let openai = @context.estimate_context_for_provider(
    "openai-compatible",
    "",
    [message],
    [],
    model,
  )
  let anthropic = @context.estimate_context_for_provider(
    "anthropic",
    "",
    [message],
    [],
    model,
  )
  assert_eq(openai.image_tokens, 936)
  assert_eq(openai.image_accounting_source, "resolution-detail")
  assert_eq(anthropic.image_tokens, 936)
  let small_attachment = tracker_obj([
    ("mime", Json::string("image/png")),
    ("sizeBytes", Json::number(4096.0, repr="4096")),
    ("width", Json::number(512.0, repr="512")),
    ("height", Json::number(512.0, repr="512")),
    ("detail", Json::string("high")),
  ])
  let small_message = tracker_obj([
    ("role", Json::string("user")),
    ("content", Json::string("look")),
    ("attachments", Json::array([small_attachment])),
  ])
  let openai_small = @context.estimate_context_for_provider(
    "openai-compatible",
    "",
    [small_message],
    [],
    model,
  )
  let anthropic_small = @context.estimate_context_for_provider(
    "anthropic",
    "",
    [small_message],
    [],
    model,
  )
  assert_eq(openai_small.image_tokens, 426)
  assert_eq(anthropic_small.image_tokens, 256)
  let unknown_size = tracker_obj([
    ("mime", Json::string("image/png")),
    ("sizeBytes", Json::number(4096.0, repr="4096")),
  ])
  let unknown_message = tracker_obj([
    ("role", Json::string("user")),
    ("content", Json::string("look")),
    ("attachments", Json::array([unknown_size])),
  ])
  let fallback = @context.estimate_context(
    "",
    [unknown_message],
    [],
    model,
  )
  assert_eq(fallback.image_tokens, @context.estimate_image_tokens(4096))
  assert_eq(fallback.image_accounting_source, "bytes-fallback")
  let mixed_tracker = @context.ContextTracker::new("openai-compatible", model)
  mixed_tracker.add_messages([message, unknown_message])
  assert_eq(mixed_tracker.budget(model).image_accounting_source, "mixed")
}
