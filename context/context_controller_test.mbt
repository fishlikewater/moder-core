test "context controller keeps unknown windows explicit" {
  let model = @model.ProviderModel::{ id: "unknown", context_window: 0, max_output: 0, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }
  let budget = @context.estimate_context("system", [], [], model)
  let decision = @context.ContextPolicy::default().decide(budget, false)
  assert_eq(decision.reason, "context_window_unknown")
}

test "context controller requests compaction before overflow" {
  let model = @model.ProviderModel::{ id: "small", context_window: 100, max_output: 0, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }
  let messages = [Json::string("x".repeat(400))]
  let budget = @context.estimate_context("", messages, [], model)
  let decision = @context.ContextPolicy::default().decide(budget, false)
  assert_eq(decision.reason, "context_overflow_requires_compaction")
}

test "context controller refuses a second over-window request" {
  let model = @model.ProviderModel::{ id: "small", context_window: 100, max_output: 0, capabilities: [], token_counter: "generic-v1", token_counter_explicit: false }
  let messages = [Json::string("x".repeat(600))]
  let budget = @context.estimate_context("", messages, [], model)
  let decision = @context.ContextPolicy::default().decide(budget, true)
  assert_eq(decision.reason, "context_overflow_after_compaction")
}

test "context controller compaction gate follows the configured model counter profile" {
  let compact_model = @model.ProviderModel::{
    id: "compact-model",
    context_window: 1000,
    max_output: 0,
    capabilities: [],
    token_counter: "compact-v1",
    token_counter_explicit: true,
  }
  let dense_model = @model.ProviderModel::{
    id: "dense-model",
    context_window: 1000,
    max_output: 0,
    capabilities: [],
    token_counter: "dense-v1",
    token_counter_explicit: true,
  }
  let messages = [Json::object(Map([
    ("role", Json::string("user")),
    ("content", Json::string("中".repeat(700))),
  ]))]
  let compact_budget = @context.estimate_context("", messages, [], compact_model)
  let dense_budget = @context.estimate_context("", messages, [], dense_model)
  assert_eq(compact_budget.counter_profile, "compact-v1")
  assert_eq(dense_budget.counter_profile, "dense-v1")
  assert_true(dense_budget.used_tokens > compact_budget.used_tokens)
  assert_true(
    @context.context_used_percent(compact_budget) < 85 &&
    @context.context_used_percent(dense_budget) >= 85 &&
    @context.context_used_percent(dense_budget) < 100,
  )
  let compact_decision = @context.ContextPolicy::default().decide(
    compact_budget,
    false,
  )
  let dense_decision = @context.ContextPolicy::default().decide(
    dense_budget,
    false,
  )
  let compact_action = match compact_decision.action {
    @context.Continue => "continue"
    @context.Compact => "compact"
    @context.RetryAfterCompact => "retry_after_compact"
    @context.Overflow => "overflow"
  }
  let dense_action = match dense_decision.action {
    @context.Continue => "continue"
    @context.Compact => "compact"
    @context.RetryAfterCompact => "retry_after_compact"
    @context.Overflow => "overflow"
  }
  assert_eq(compact_action, "continue")
  assert_eq(compact_decision.reason, "within_context_budget")
  assert_eq(dense_action, "compact")
  assert_eq(dense_decision.reason, "context_compaction_required")
}
