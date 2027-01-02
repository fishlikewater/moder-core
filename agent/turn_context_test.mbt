fn tc_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn tc_message(role : String, content : String) -> Json {
  tc_obj([
    ("role", Json::string(role)),
    ("content", Json::string(content)),
  ])
}

fn tc_tool_call_message(call_id : String) -> Json {
  tc_obj([
    ("role", Json::string("assistant")),
    ("content", Json::string("")),
    (
      "tool_calls",
      Json::array([
        tc_obj([
          ("id", Json::string(call_id)),
          ("type", Json::string("function")),
          (
            "function",
            tc_obj([
              ("name", Json::string("read_file")),
              ("arguments", Json::string("{\"path\":\"fixture.txt\"}")),
            ]),
          ),
        ]),
      ]),
    ),
  ])
}

fn tc_tool_result_message(call_id : String, content : String) -> Json {
  tc_obj([
    ("role", Json::string("tool")),
    ("tool_call_id", Json::string(call_id)),
    ("content", Json::string(content)),
  ])
}

fn tc_model(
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

test "turn context follows anchor increments reanchors and final reply" {
  let model = tc_model("m1", 8192, "generic-v1", true)
  let state = @agent.TurnContextState::new(
    "system prompt",
    [],
    [tc_message("user", "initial request")],
    "openai-compatible",
    "p1",
    model,
  )
  let initial = state.budget(model)
  assert_eq(initial.measurement_source, "none")
  assert_eq(initial.used_tokens, initial.estimated_prompt_tokens)
  assert_eq(initial.accounting_complete, true)
  assert_eq(initial.remaining_tokens, 8192 - 1024 - initial.used_tokens)

  state.reconcile(
    "p1",
    "m1",
    initial.estimated_prompt_tokens + 200,
    0,
    0,
    false,
    true,
  )
  let anchored = state.budget(model)
  assert_eq(anchored.measurement_source, "provider-usage")
  assert_eq(anchored.measurement_model, "p1/m1")
  assert_eq(anchored.measured_prompt_tokens, initial.estimated_prompt_tokens + 200)
  assert_eq(anchored.incremental_tokens, 0)
  assert_eq(anchored.calibration_delta_tokens, 200)
  assert_eq(anchored.used_tokens, anchored.measured_prompt_tokens)
  assert_eq(anchored.estimated, false)

  state.add_messages([tc_tool_call_message("call_1")])
  let after_call = state.budget(model)
  assert_true(after_call.incremental_tokens > 0)
  assert_eq(
    after_call.used_tokens,
    anchored.used_tokens + after_call.incremental_tokens,
  )
  assert_eq(after_call.estimated, true)
  assert_eq(after_call.measurement_source, "provider-usage")

  state.add_messages([tc_tool_result_message("call_1", "tool fixture content")])
  let after_tool = state.budget(model)
  assert_true(after_tool.incremental_tokens > after_call.incremental_tokens)
  assert_eq(
    after_tool.estimated_prompt_tokens - after_tool.incremental_tokens,
    anchored.used_tokens - anchored.calibration_delta_tokens,
  )
  assert_eq(
    after_tool.estimated_prompt_tokens - after_tool.incremental_tokens,
    after_tool.measured_prompt_tokens - after_tool.calibration_delta_tokens,
  )

  state.reconcile(
    "p1",
    "m1",
    after_tool.estimated_prompt_tokens + 50,
    0,
    0,
    false,
    true,
  )
  let reanchored = state.budget(model)
  assert_eq(reanchored.incremental_tokens, 0)
  assert_eq(reanchored.calibration_delta_tokens, 50)
  assert_eq(reanchored.measured_prompt_tokens, after_tool.estimated_prompt_tokens + 50)
  assert_eq(reanchored.used_tokens, reanchored.measured_prompt_tokens)
  assert_eq(reanchored.estimated, false)

  state.add_messages([tc_message("assistant", "final response that adds context")])
  let final_budget = state.budget(model)
  assert_true(final_budget.incremental_tokens > 0)
  assert_eq(
    final_budget.used_tokens,
    reanchored.used_tokens + final_budget.incremental_tokens,
  )
  assert_eq(final_budget.estimated, true)
  assert_eq(final_budget.measurement_source, "provider-usage")
  assert_eq(
    final_budget.estimated_prompt_tokens - final_budget.incremental_tokens,
    final_budget.measured_prompt_tokens - final_budget.calibration_delta_tokens,
  )
  assert_eq(
    final_budget.next_request_budget_tokens,
    final_budget.remaining_tokens,
  )
  assert_eq(
    final_budget.remaining_tokens,
    8192 - 1024 - final_budget.used_tokens,
  )
}

test "turn context incomplete usage invalidates old and fresh accounting" {
  let model = tc_model("m1", 8192, "generic-v1", false)
  let fresh = @agent.TurnContextState::new(
    "system",
    [],
    [tc_message("user", "hello")],
    "openai-compatible",
    "p1",
    model,
  )
  fresh.reconcile("p1", "m1", 0, 0, 0, false, false)
  let fresh_budget = fresh.budget(model)
  assert_eq(fresh_budget.measurement_source, "none")
  assert_eq(fresh_budget.measurement_model, "")
  assert_eq(fresh_budget.accounting_complete, false)
  assert_eq(fresh_budget.used_tokens, 0)
  assert_eq(fresh_budget.remaining_tokens, 0)
  assert_eq(fresh_budget.source, "unknown")

  let state = @agent.TurnContextState::new(
    "system",
    [],
    [tc_message("user", "hello")],
    "openai-compatible",
    "p1",
    model,
  )
  let before = state.budget(model).estimated_prompt_tokens
  state.reconcile("p1", "m1", before + 40, 0, 0, false, true)
  state.reconcile("p1", "m1", 0, 0, 0, false, false)
  let stale = state.budget(model)
  assert_eq(stale.measurement_source, "stale")
  assert_eq(stale.measurement_model, "p1/m1")
  assert_eq(stale.measured_prompt_tokens, before + 40)
  assert_eq(stale.accounting_complete, false)
  assert_eq(stale.used_tokens, 0)
  assert_eq(stale.remaining_tokens, 0)
  assert_eq(stale.next_request_budget_tokens, 0)
  assert_eq(stale.source, "unknown")
}

test "turn context failed compaction does not leak savings and success resets anchor" {
  let model = tc_model("m1", 8192, "generic-v1", true)
  let long_text = "long context block ".repeat(300)
  let state = @agent.TurnContextState::new(
    "system",
    [],
    [tc_message("user", long_text)],
    "openai-compatible",
    "p1",
    model,
  )
  state.reconcile(
    "p1",
    "m1",
    state.budget(model).estimated_prompt_tokens + 25,
    0,
    0,
    false,
    true,
  )
  let before = state.budget(model).estimated_prompt_tokens
  let started = state.begin_compaction(model)
  assert_eq(started, before)
  let failed = state.budget(model)
  assert_eq(failed.compression_before_tokens, 0)
  assert_eq(failed.compression_after_tokens, 0)
  assert_eq(failed.compression_savings_tokens, 0)
  assert_eq(failed.measurement_source, "provider-usage")
  assert_eq(failed.used_tokens, failed.measured_prompt_tokens)

  let started_again = state.begin_compaction(model)
  assert_eq(started_again, before)
  let after = state.reset_after_compaction(
    [tc_message("assistant", "short summary")],
    model,
  )
  let committed = state.budget(model)
  assert_eq(committed.compression_before_tokens, before)
  assert_eq(committed.compression_after_tokens, after)
  assert_eq(committed.compression_savings_tokens, before - after)
  assert_true(committed.compression_savings_tokens > 0)
  assert_eq(committed.measurement_source, "none")
  assert_eq(committed.measurement_model, "")
  assert_eq(committed.measured_prompt_tokens, 0)
  assert_eq(committed.calibration_delta_tokens, 0)
  assert_eq(committed.accounting_complete, true)
  assert_eq(committed.used_tokens, committed.estimated_prompt_tokens)
  assert_eq(committed.source, "core-estimate")

  let committed_before = committed.compression_before_tokens
  let committed_after = committed.compression_after_tokens
  let _ = state.begin_compaction(model)
  let still_committed = state.budget(model)
  assert_eq(still_committed.compression_before_tokens, committed_before)
  assert_eq(still_committed.compression_after_tokens, committed_after)
  assert_eq(
    still_committed.compression_savings_tokens,
    committed_before - committed_after,
  )
}
