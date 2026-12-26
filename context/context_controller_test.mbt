test "context controller keeps unknown windows explicit" {
  let model = @model.ProviderModel::{ id: "unknown", context_window: 0, max_output: 0, capabilities: [] }
  let budget = @context.estimate_context("system", [], [], model)
  let decision = @context.ContextPolicy::default().decide(budget, false)
  assert_eq(decision.reason, "context_window_unknown")
}

test "context controller requests compaction before overflow" {
  let model = @model.ProviderModel::{ id: "small", context_window: 100, max_output: 0, capabilities: [] }
  let messages = [Json::string("x".repeat(400))]
  let budget = @context.estimate_context("", messages, [], model)
  let decision = @context.ContextPolicy::default().decide(budget, false)
  assert_eq(decision.reason, "context_overflow_requires_compaction")
}

test "context controller refuses a second over-window request" {
  let model = @model.ProviderModel::{ id: "small", context_window: 100, max_output: 0, capabilities: [] }
  let messages = [Json::string("x".repeat(600))]
  let budget = @context.estimate_context("", messages, [], model)
  let decision = @context.ContextPolicy::default().decide(budget, true)
  assert_eq(decision.reason, "context_overflow_after_compaction")
}
