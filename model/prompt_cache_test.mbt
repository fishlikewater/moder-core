test "cache strategy is protocol specific" {
  for kind in ["openai-compatible", "openai-responses"] {
    let auto = @model.prompt_cache_plan(kind, Some("auto"))
    assert_eq(auto.provider_kind, kind)
    assert_eq(auto.option_supported, true)
    assert_eq(auto.requested, "auto")
    assert_eq(auto.wire, "prompt-cache-key")
    assert_eq(auto.key, "moder")
    assert_eq(@model.prompt_cache_request_key(kind, Some("auto")), Some("moder"))

    let disabled = @model.prompt_cache_plan(kind, Some("disabled"))
    assert_eq(disabled.option_supported, true)
    assert_eq(disabled.requested, "disabled")
    assert_eq(disabled.wire, "none")
    assert_eq(disabled.key, "")
    assert_eq(@model.prompt_cache_request_key(kind, Some("disabled")), None)

    let omitted = @model.prompt_cache_plan(kind, None)
    assert_eq(omitted.option_supported, true)
    assert_eq(omitted.requested, "omitted")
    assert_eq(omitted.wire, "none")
    assert_eq(omitted.key, "")
    assert_eq(@model.prompt_cache_request_key(kind, None), None)
  }

  for requested in [Some("auto"), Some("disabled"), None] {
    let plan = @model.prompt_cache_plan("anthropic", requested)
    assert_eq(plan.provider_kind, "anthropic")
    assert_eq(plan.option_supported, false)
    assert_eq(
      plan.requested,
      match requested {
        Some(value) => value
        None => "omitted"
      },
    )
    assert_eq(plan.wire, "none")
    assert_eq(plan.key, "")
    assert_eq(@model.prompt_cache_request_key("anthropic", requested), None)
  }
}

test "request option preview exposes only valid cache values" {
  assert_eq(
    @model.prompt_cache_option_from_request_options(Some(Json::object({ "promptCache": Json::string("auto") }))),
    Some("auto"),
  )
  assert_eq(
    @model.prompt_cache_option_from_request_options(Some(Json::object({ "promptCache": Json::string("disabled") }))),
    Some("disabled"),
  )
  assert_eq(
    @model.prompt_cache_option_from_request_options(Some(Json::object({}))),
    None,
  )
  assert_eq(
    @model.prompt_cache_option_from_request_options(Some(Json::object({ "promptCache": Json::string("always") }))),
    None,
  )
  assert_eq(
    @model.prompt_cache_option_from_request_options(Some(Json::object({ "promptCache": Json::number(1) }))),
    None,
  )
  assert_eq(@model.prompt_cache_option_from_request_options(Some(Json::string("auto"))), None)
  assert_eq(@model.prompt_cache_option_from_request_options(None), None)
}
