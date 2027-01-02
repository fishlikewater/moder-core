fn cs_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn cs_model(
  id : String,
  window : Int,
  max_output : Int,
  counter : String,
  explicit : Bool,
) -> @model.ProviderModel {
  {
    id,
    context_window: window,
    max_output,
    capabilities: [],
    token_counter: counter,
    token_counter_explicit: explicit,
  }
}

fn cs_json_int(value : Json, key : String) -> Int {
  json_number_field(value, key).to_int()
}

fn current_session_budget(
  provider_id : String,
  model_id : String,
  model : @model.ProviderModel?,
  latest : Json,
) -> Json {
  @protocol.current_session_budget(provider_id, model_id, model, latest)
}

fn post_compaction_budget(
  provider_kind : String,
  provider_id : String,
  model : @model.ProviderModel,
  latest : Json?,
  events : Array[@session.SessionEvent],
  summary : String,
  cutoff : Int,
) -> Json {
  @protocol.post_compaction_budget(
    provider_kind,
    provider_id,
    model,
    latest,
    events,
    summary,
    cutoff,
  )
}

fn cs_snapshot(
  owner : String,
  identity : String,
  source : String,
  measurement_source : String,
  profile : String,
  accounting_complete : Bool,
  used : Int,
  measured : Int,
  calibration : Int,
) -> Json {
  cs_obj([
    ("windowTokens", @model.json_int(8192)),
    ("effectiveWindowTokens", @model.json_int(7168)),
    ("usedTokens", @model.json_int(used)),
    ("remainingTokens", @model.json_int(7168 - used)),
    ("measuredPromptTokens", @model.json_int(measured)),
    ("estimatedPromptTokens", @model.json_int(used)),
    ("incrementalTokens", @model.json_int(0)),
    ("calibrationDeltaTokens", @model.json_int(calibration)),
    ("nextRequestBudgetTokens", @model.json_int(7168 - used)),
    ("source", Json::string(source)),
    ("measurementSource", Json::string(measurement_source)),
    ("measurementModel", Json::string(identity)),
    ("snapshotModel", Json::string(owner)),
    ("counterProfile", Json::string(profile)),
    ("counterSource", Json::string("model-profile")),
    ("accountingComplete", Json::boolean(accounting_complete)),
    ("systemTokens", @model.json_int(10)),
    ("toolTokens", @model.json_int(20)),
    ("imageAccountingSource", Json::string("none")),
  ])
}

test "current session budget keeps current measurement and pure estimates distinct from stale legacy" {
  let compact = cs_model("m1", 8192, 1024, "compact-v1", true)
  let dense = cs_model("m1", 8192, 1024, "dense-v1", true)
  let measured = cs_snapshot(
    "p1/m1",
    "p1/m1",
    "provider-usage",
    "provider-usage",
    "compact-v1",
    true,
    700,
    700,
    20,
  )
  let same = current_session_budget("p1", "m1", Some(compact), measured)
  @test.assert_eq(cs_json_int(same, "usedTokens"), 700)
  @test.assert_eq(cs_json_int(same, "remainingTokens"), 6468)
  @test.assert_eq(
    json_string_field(same, "measurementSource"),
    "provider-usage",
  )
  @test.assert_eq(json_string_field(same, "measurementModel"), "p1/m1")
  @test.assert_eq(
    json_field(same, "accountingComplete"),
    Json::boolean(true),
  )

  let legacy = cs_obj([
    ("windowTokens", @model.json_int(4096)),
    ("effectiveWindowTokens", @model.json_int(3072)),
    ("usedTokens", @model.json_int(900)),
    ("remainingTokens", @model.json_int(2172)),
    ("source", Json::string("provider-usage")),
  ])
  let projected_legacy = current_session_budget("p1", "m1", Some(compact), legacy)
  @test.assert_eq(
    json_string_field(projected_legacy, "measurementSource"),
    "stale",
  )
  @test.assert_eq(json_string_field(projected_legacy, "measurementModel"), "")
  @test.assert_eq(
    json_field(projected_legacy, "accountingComplete"),
    Json::boolean(false),
  )
  @test.assert_eq(cs_json_int(projected_legacy, "usedTokens"), 0)
  @test.assert_eq(cs_json_int(projected_legacy, "remainingTokens"), 0)
  @test.assert_eq(cs_json_int(projected_legacy, "nextRequestBudgetTokens"), 0)
  @test.assert_eq(cs_json_int(projected_legacy, "windowTokens"), 8192)
  @test.assert_eq(
    json_string_field(projected_legacy, "windowSource"),
    "configured",
  )
  @test.assert_eq(
    json_string_field(projected_legacy, "counterProfile"),
    "compact-v1",
  )
  @test.assert_eq(
    json_string_field(projected_legacy, "counterSource"),
    "model-profile",
  )
  @test.assert_eq(json_string_field(projected_legacy, "source"), "unknown")

  let unknown = cs_model("m_unknown", 0, 1024, "generic-v1", false)
  let stale = current_session_budget("p1", "m_unknown", Some(unknown), measured)
  @test.assert_eq(json_string_field(stale, "measurementSource"), "stale")
  @test.assert_eq(json_string_field(stale, "measurementModel"), "p1/m1")
  @test.assert_eq(cs_json_int(stale, "measuredPromptTokens"), 700)
  @test.assert_eq(cs_json_int(stale, "calibrationDeltaTokens"), 20)
  @test.assert_eq(cs_json_int(stale, "windowTokens"), 0)
  @test.assert_eq(cs_json_int(stale, "effectiveWindowTokens"), 0)
  @test.assert_eq(cs_json_int(stale, "usedTokens"), 0)
  @test.assert_eq(cs_json_int(stale, "remainingTokens"), 0)
  @test.assert_eq(cs_json_int(stale, "nextRequestBudgetTokens"), 0)
  @test.assert_eq(json_string_field(stale, "windowSource"), "unknown")
  @test.assert_eq(json_string_field(stale, "counterProfile"), "generic-v1")
  @test.assert_eq(json_string_field(stale, "counterSource"), "generic-fallback")
  @test.assert_eq(
    json_field(stale, "accountingComplete"),
    Json::boolean(false),
  )
  @test.assert_eq(json_string_field(stale, "source"), "unknown")

  let pure = cs_snapshot(
    "p1/m1",
    "",
    "core-estimate",
    "none",
    "compact-v1",
    true,
    300,
    0,
    0,
  )
  let pure_same = current_session_budget("p1", "m1", Some(compact), pure)
  @test.assert_eq(json_string_field(pure_same, "measurementModel"), "")
  @test.assert_eq(json_string_field(pure_same, "measurementSource"), "none")
  @test.assert_eq(cs_json_int(pure_same, "usedTokens"), 300)
  @test.assert_eq(cs_json_int(pure_same, "remainingTokens"), 6868)
  @test.assert_eq(json_string_field(pure_same, "source"), "core-estimate")
  @test.assert_eq(
    json_field(pure_same, "accountingComplete"),
    Json::boolean(true),
  )
  let resized = cs_model("m1", 16384, 2048, "compact-v1", true)
  let pure_resized = current_session_budget("p1", "m1", Some(resized), pure)
  @test.assert_eq(cs_json_int(pure_resized, "windowTokens"), 16384)
  @test.assert_eq(cs_json_int(pure_resized, "effectiveWindowTokens"), 14336)
  @test.assert_eq(cs_json_int(pure_resized, "usedTokens"), 300)
  @test.assert_eq(cs_json_int(pure_resized, "remainingTokens"), 14036)
  @test.assert_eq(json_string_field(pure_resized, "source"), "core-estimate")
  @test.assert_eq(json_string_field(pure_resized, "measurementModel"), "")

  let switched = current_session_budget("p1", "m1", Some(dense), pure)
  @test.assert_eq(json_string_field(switched, "counterProfile"), "dense-v1")
  @test.assert_eq(cs_json_int(switched, "usedTokens"), 0)
  @test.assert_eq(cs_json_int(switched, "remainingTokens"), 0)
  @test.assert_eq(json_string_field(switched, "source"), "unknown")
  @test.assert_eq(
    json_field(switched, "accountingComplete"),
    Json::boolean(false),
  )
  @test.assert_eq(json_string_field(switched, "measurementModel"), "")

  let incomplete = cs_snapshot(
    "p1/m1",
    "",
    "unknown",
    "none",
    "compact-v1",
    false,
    0,
    0,
    0,
  )
  let incomplete_same = current_session_budget(
    "p1",
    "m1",
    Some(compact),
    incomplete,
  )
  @test.assert_eq(
    json_string_field(incomplete_same, "measurementSource"),
    "none",
  )
  @test.assert_eq(json_string_field(incomplete_same, "measurementModel"), "")
  @test.assert_eq(
    json_field(incomplete_same, "accountingComplete"),
    Json::boolean(false),
  )
  @test.assert_eq(cs_json_int(incomplete_same, "usedTokens"), 0)
  @test.assert_eq(json_string_field(incomplete_same, "source"), "unknown")
}

test "current session budget reprojects current window and invalidates a changed counter profile" {
  let measured = cs_snapshot(
    "p1/m1",
    "p1/m1",
    "provider-usage",
    "provider-usage",
    "generic-v1",
    true,
    1000,
    1000,
    35,
  )
  let unknown_model = cs_model("m1", 0, 512, "generic-v1", true)
  let unknown_window = current_session_budget(
    "p1",
    "m1",
    Some(unknown_model),
    measured,
  )
  @test.assert_eq(cs_json_int(unknown_window, "windowTokens"), 0)
  @test.assert_eq(cs_json_int(unknown_window, "effectiveWindowTokens"), 0)
  @test.assert_eq(cs_json_int(unknown_window, "reservedOutputTokens"), 512)
  @test.assert_eq(cs_json_int(unknown_window, "usedTokens"), 1000)
  @test.assert_eq(cs_json_int(unknown_window, "remainingTokens"), 0)
  @test.assert_eq(cs_json_int(unknown_window, "nextRequestBudgetTokens"), 0)
  @test.assert_eq(
    json_string_field(unknown_window, "windowSource"),
    "unknown",
  )
  @test.assert_eq(json_string_field(unknown_window, "source"), "unknown")
  @test.assert_eq(
    json_string_field(unknown_window, "measurementSource"),
    "provider-usage",
  )
  @test.assert_eq(
    json_string_field(unknown_window, "snapshotModel"),
    "p1/m1",
  )
  @test.assert_eq(
    json_field(unknown_window, "accountingComplete"),
    Json::boolean(true),
  )

  let expanded_model = cs_model("m1", 16384, 1024, "generic-v1", true)
  let expanded = current_session_budget(
    "p1",
    "m1",
    Some(expanded_model),
    measured,
  )
  @test.assert_eq(cs_json_int(expanded, "windowTokens"), 16384)
  @test.assert_eq(cs_json_int(expanded, "effectiveWindowTokens"), 15360)
  @test.assert_eq(cs_json_int(expanded, "reservedOutputTokens"), 1024)
  @test.assert_eq(cs_json_int(expanded, "usedTokens"), 1000)
  @test.assert_eq(cs_json_int(expanded, "remainingTokens"), 14360)
  @test.assert_eq(cs_json_int(expanded, "nextRequestBudgetTokens"), 14360)
  @test.assert_eq(json_string_field(expanded, "source"), "provider-usage")
  @test.assert_eq(
    json_string_field(expanded, "measurementSource"),
    "provider-usage",
  )

  let dense_model = cs_model("m1", 0, 512, "dense-v1", true)
  let dense = current_session_budget("p1", "m1", Some(dense_model), measured)
  @test.assert_eq(cs_json_int(dense, "windowTokens"), 0)
  @test.assert_eq(cs_json_int(dense, "effectiveWindowTokens"), 0)
  @test.assert_eq(cs_json_int(dense, "usedTokens"), 0)
  @test.assert_eq(cs_json_int(dense, "remainingTokens"), 0)
  @test.assert_eq(cs_json_int(dense, "nextRequestBudgetTokens"), 0)
  @test.assert_eq(cs_json_int(dense, "incrementalTokens"), 0)
  @test.assert_eq(cs_json_int(dense, "measuredPromptTokens"), 1000)
  @test.assert_eq(cs_json_int(dense, "calibrationDeltaTokens"), 35)
  @test.assert_eq(json_string_field(dense, "counterProfile"), "dense-v1")
  @test.assert_eq(json_string_field(dense, "counterSource"), "model-profile")
  @test.assert_eq(json_string_field(dense, "snapshotModel"), "p1/m1")
  @test.assert_eq(json_string_field(dense, "measurementModel"), "p1/m1")
  @test.assert_eq(json_string_field(dense, "measurementSource"), "stale")
  @test.assert_eq(json_string_field(dense, "source"), "unknown")
  @test.assert_eq(
    json_field(dense, "accountingComplete"),
    Json::boolean(false),
  )
}

test "snapshot ownership survives compaction and rejects same profile model switches" {
  let model_a = cs_model("m1", 8192, 512, "generic-v1", true)
  let measured = cs_snapshot(
    "p1/m1",
    "p1/m1",
    "provider-usage",
    "provider-usage",
    "generic-v1",
    true,
    1000,
    1000,
    35,
  )
  let pure = cs_snapshot(
    "p1/m1",
    "",
    "core-estimate",
    "none",
    "generic-v1",
    true,
    700,
    0,
    0,
  )
  let same = current_session_budget("p1", "m1", Some(model_a), pure)
  @test.assert_eq(json_string_field(same, "snapshotModel"), "p1/m1")
  @test.assert_eq(json_string_field(same, "measurementModel"), "")
  @test.assert_eq(json_string_field(same, "measurementSource"), "none")
  @test.assert_eq(cs_json_int(same, "usedTokens"), 700)
  @test.assert_eq(cs_json_int(same, "remainingTokens"), 6980)
  @test.assert_eq(cs_json_int(same, "nextRequestBudgetTokens"), 6980)
  @test.assert_eq(json_string_field(same, "source"), "core-estimate")
  @test.assert_eq(json_field(same, "accountingComplete"), Json::boolean(true))

  let resized_a = cs_model("m1", 4096, 256, "generic-v1", true)
  let resized = current_session_budget("p1", "m1", Some(resized_a), pure)
  @test.assert_eq(cs_json_int(resized, "windowTokens"), 4096)
  @test.assert_eq(cs_json_int(resized, "effectiveWindowTokens"), 3840)
  @test.assert_eq(cs_json_int(resized, "usedTokens"), 700)
  @test.assert_eq(cs_json_int(resized, "remainingTokens"), 3140)
  @test.assert_eq(cs_json_int(resized, "nextRequestBudgetTokens"), 3140)
  @test.assert_eq(json_string_field(resized, "measurementSource"), "none")
  @test.assert_eq(json_string_field(resized, "source"), "core-estimate")
  @test.assert_eq(json_field(resized, "accountingComplete"), Json::boolean(true))

  let model_b = cs_model("m2", 4096, 256, "generic-v1", true)
  let switched = current_session_budget("p1", "m2", Some(model_b), pure)
  @test.assert_eq(cs_json_int(switched, "windowTokens"), 4096)
  @test.assert_eq(cs_json_int(switched, "effectiveWindowTokens"), 3840)
  @test.assert_eq(cs_json_int(switched, "reservedOutputTokens"), 256)
  @test.assert_eq(cs_json_int(switched, "usedTokens"), 0)
  @test.assert_eq(cs_json_int(switched, "remainingTokens"), 0)
  @test.assert_eq(cs_json_int(switched, "nextRequestBudgetTokens"), 0)
  @test.assert_eq(json_string_field(switched, "counterProfile"), "generic-v1")
  @test.assert_eq(
    json_string_field(switched, "counterSource"),
    "model-profile",
  )
  @test.assert_eq(json_string_field(switched, "snapshotModel"), "p1/m1")
  @test.assert_eq(json_string_field(switched, "measurementModel"), "")
  @test.assert_eq(json_string_field(switched, "measurementSource"), "stale")
  @test.assert_eq(json_string_field(switched, "source"), "unknown")
  @test.assert_eq(
    json_field(switched, "accountingComplete"),
    Json::boolean(false),
  )

  let unowned = match pure {
    Object(map) => {
      let copy = map.copy()
      copy.remove("snapshotModel")
      Json::object(copy)
    }
    _ => pure
  }
  let unowned_switched = current_session_budget("p1", "m1", Some(model_a), unowned)
  @test.assert_eq(
    json_string_field(unowned_switched, "measurementSource"),
    "stale",
  )
  @test.assert_eq(cs_json_int(unowned_switched, "usedTokens"), 0)
  @test.assert_eq(cs_json_int(unowned_switched, "nextRequestBudgetTokens"), 0)
  @test.assert_eq(
    json_field(unowned_switched, "accountingComplete"),
    Json::boolean(false),
  )

  let unowned_measured = match measured {
    Object(map) => {
      let copy = map.copy()
      copy.remove("snapshotModel")
      Json::object(copy)
    }
    _ => measured
  }
  let measured_fallback = current_session_budget(
    "p1",
    "m1",
    Some(cs_model("m1", 8192, 512, "generic-v1", true)),
    unowned_measured,
  )
  @test.assert_eq(
    json_string_field(measured_fallback, "measurementSource"),
    "provider-usage",
  )
  @test.assert_eq(
    json_string_field(measured_fallback, "snapshotModel"),
    "p1/m1",
  )
  @test.assert_eq(cs_json_int(measured_fallback, "usedTokens"), 1000)
}

test "provider and model ids containing slashes cannot share serialized ownership" {
  let model = cs_model("a/m", 8192, 1024, "generic-v1", true)
  let other_model = cs_model("m", 8192, 1024, "generic-v1", true)
  let measured = cs_snapshot(
    "p/a/m",
    "p/a/m",
    "provider-usage",
    "provider-usage",
    "generic-v1",
    true,
    2476,
    2476,
    0,
  )
  let structured = match measured {
    Object(map) => {
      let copy = map.copy()
      copy.set("measurementProviderId", Json::string("p/a"))
      copy.set("measurementModelId", Json::string("m"))
      copy.set("snapshotProviderId", Json::string("p/a"))
      copy.set("snapshotModelId", Json::string("m"))
      Json::object(copy)
    }
    _ => measured
  }
  let same = current_session_budget("p/a", "m", Some(other_model), structured)
  @test.assert_eq(json_string_field(same, "measurementSource"), "provider-usage")
  @test.assert_eq(json_string_field(same, "snapshotProviderId"), "p/a")
  @test.assert_eq(json_string_field(same, "snapshotModelId"), "m")
  @test.assert_eq(json_string_field(same, "measurementProviderId"), "p/a")
  @test.assert_eq(json_string_field(same, "measurementModelId"), "m")
  @test.assert_eq(cs_json_int(same, "usedTokens"), 2476)

  let structured_collision = current_session_budget(
    "p",
    "a/m",
    Some(model),
    structured,
  )
  @test.assert_eq(
    json_string_field(structured_collision, "measurementSource"),
    "stale",
  )
  @test.assert_eq(
    json_field(structured_collision, "accountingComplete"),
    Json::boolean(false),
  )
  @test.assert_eq(cs_json_int(structured_collision, "usedTokens"), 0)
  @test.assert_eq(
    cs_json_int(structured_collision, "nextRequestBudgetTokens"),
    0,
  )
  @test.assert_eq(
    json_string_field(structured_collision, "snapshotProviderId"),
    "p/a",
  )
  @test.assert_eq(json_string_field(structured_collision, "snapshotModelId"), "m")
  @test.assert_eq(
    json_string_field(structured_collision, "measurementProviderId"),
    "p/a",
  )
  @test.assert_eq(
    json_string_field(structured_collision, "measurementModelId"),
    "m",
  )

  let stale_measured = current_session_budget("p", "a/m", Some(model), measured)
  @test.assert_eq(
    json_string_field(stale_measured, "measurementSource"),
    "stale",
  )
  @test.assert_eq(
    json_field(stale_measured, "accountingComplete"),
    Json::boolean(false),
  )
  @test.assert_eq(cs_json_int(stale_measured, "usedTokens"), 0)
  @test.assert_eq(cs_json_int(stale_measured, "nextRequestBudgetTokens"), 0)
  @test.assert_eq(json_string_field(stale_measured, "measurementModel"), "p/a/m")
  @test.assert_eq(json_string_field(stale_measured, "snapshotModel"), "p/a/m")

  let pure = cs_snapshot(
    "p/a/m",
    "",
    "core-estimate",
    "none",
    "generic-v1",
    true,
    1248,
    0,
    0,
  )
  let stale_pure = current_session_budget("p", "a/m", Some(model), pure)
  @test.assert_eq(
    json_string_field(stale_pure, "measurementSource"),
    "stale",
  )
  @test.assert_eq(
    json_field(stale_pure, "accountingComplete"),
    Json::boolean(false),
  )
  @test.assert_eq(cs_json_int(stale_pure, "usedTokens"), 0)
  @test.assert_eq(cs_json_int(stale_pure, "nextRequestBudgetTokens"), 0)
  @test.assert_eq(json_string_field(stale_pure, "snapshotModel"), "p/a/m")
}

test "post compaction budget does not invent a measurement identity" {
  let model = cs_model("m1", 8192, 1024, "generic-v1", true)
  let events : Array[@session.SessionEvent] = [
    {
      seq: 1,
      ts: 1UL,
      session_id: "sess_context_status",
      method_name: "turn/started",
      data: cs_obj([
        ("turnId", Json::string("turn_ctx")),
        ("inputText", Json::string("long original context text ".repeat(80))),
      ]),
    },
    {
      seq: 2,
      ts: 2UL,
      session_id: "sess_context_status",
      method_name: "message/completed",
      data: cs_obj([
        ("turnId", Json::string("turn_ctx")),
        (
          "message",
          cs_obj([
            ("messageId", Json::string("msg_ctx")),
            ("role", Json::string("assistant")),
            (
              "parts",
              Json::array([
                cs_obj([
                  ("type", Json::string("text")),
                  ("text", Json::string("long original assistant reply ".repeat(80))),
                ]),
              ]),
            ),
          ]),
        ),
      ]),
    },
    {
      seq: 3,
      ts: 3UL,
      session_id: "sess_context_status",
      method_name: "turn/completed",
      data: cs_obj([
        ("turnId", Json::string("turn_ctx")),
        ("stopReason", Json::string("end_turn")),
      ]),
    },
  ]
  let baseline = cs_obj([
    ("accountingComplete", Json::boolean(true)),
    ("measurementModel", Json::string("p1/m1")),
    ("measurementSource", Json::string("provider-usage")),
    ("counterProfile", Json::string("generic-v1")),
    ("systemTokens", @model.json_int(500)),
    ("toolTokens", @model.json_int(300)),
  ])
  let compacted = post_compaction_budget(
    "openai-compatible",
    "p1",
    model,
    Some(baseline),
    events,
    "short summary",
    4,
  )
  @test.assert_eq(json_string_field(compacted, "measurementModel"), "")
  @test.assert_eq(json_string_field(compacted, "measurementSource"), "none")
  @test.assert_eq(json_string_field(compacted, "snapshotModel"), "p1/m1")
  @test.assert_eq(json_string_field(compacted, "source"), "core-estimate")
  @test.assert_eq(
    json_field(compacted, "accountingComplete"),
    Json::boolean(true),
  )
  @test.assert_eq(cs_json_int(compacted, "systemTokens"), 500)
  @test.assert_eq(cs_json_int(compacted, "toolTokens"), 300)
  @test.assert_eq(cs_json_int(compacted, "measuredPromptTokens"), 0)
  @test.assert_eq(cs_json_int(compacted, "incrementalTokens"), 0)
  @test.assert_eq(cs_json_int(compacted, "calibrationDeltaTokens"), 0)
  @test.assert_eq(
    cs_json_int(compacted, "usedTokens"),
    cs_json_int(compacted, "estimatedPromptTokens"),
  )
  @test.assert_eq(
    cs_json_int(compacted, "nextRequestBudgetTokens"),
    cs_json_int(compacted, "remainingTokens"),
  )
  @test.assert_eq(
    cs_json_int(compacted, "remainingTokens"),
    7168 - cs_json_int(compacted, "usedTokens"),
  )
  let before = cs_json_int(compacted, "compressionBeforeTokens")
  let after = cs_json_int(compacted, "compressionAfterTokens")
  assert_true(before > after)
  @test.assert_eq(
    cs_json_int(compacted, "compressionSavingsTokens"),
    before - after,
  )
  @test.assert_eq(after, cs_json_int(compacted, "estimatedPromptTokens"))

  let preserved = current_session_budget(
    "p1",
    "m1",
    Some(model),
    compacted,
  )
  @test.assert_eq(json_string_field(preserved, "measurementModel"), "")
  @test.assert_eq(json_string_field(preserved, "measurementSource"), "none")
  @test.assert_eq(json_string_field(preserved, "snapshotModel"), "p1/m1")
  @test.assert_eq(
    json_field(preserved, "accountingComplete"),
    Json::boolean(true),
  )
  @test.assert_eq(
    cs_json_int(preserved, "usedTokens"),
    cs_json_int(compacted, "usedTokens"),
  )

  let second = post_compaction_budget(
    "openai-compatible",
    "p1",
    model,
    Some(compacted),
    events,
    "short summary",
    4,
  )
  @test.assert_eq(
    json_field(second, "accountingComplete"),
    Json::boolean(true),
  )
  @test.assert_eq(cs_json_int(second, "systemTokens"), 500)
  @test.assert_eq(cs_json_int(second, "toolTokens"), 300)
  @test.assert_eq(cs_json_int(second, "compressionBeforeTokens"), before)
  @test.assert_eq(cs_json_int(second, "compressionAfterTokens"), after)

  let model_b = cs_model("m2", 4096, 256, "generic-v1", true)
  let switched_baseline = post_compaction_budget(
    "openai-compatible",
    "p1",
    model_b,
    Some(compacted),
    events,
    "short summary",
    4,
  )
  @test.assert_eq(json_string_field(switched_baseline, "snapshotModel"), "p1/m2")
  @test.assert_eq(
    json_field(switched_baseline, "accountingComplete"),
    Json::boolean(false),
  )
  @test.assert_eq(cs_json_int(switched_baseline, "usedTokens"), 0)
  @test.assert_eq(cs_json_int(switched_baseline, "remainingTokens"), 0)
  @test.assert_eq(cs_json_int(switched_baseline, "nextRequestBudgetTokens"), 0)

  let ambiguous = cs_obj([
    ("accountingComplete", Json::boolean(true)),
    ("measurementModel", Json::string("p/a/m")),
    ("snapshotModel", Json::string("p/a/m")),
    ("measurementSource", Json::string("provider-usage")),
    ("counterProfile", Json::string("generic-v1")),
    ("systemTokens", @model.json_int(500)),
    ("toolTokens", @model.json_int(300)),
  ])
  let ambiguous_model = cs_model("a/m", 8192, 1024, "generic-v1", true)
  let ambiguous_compacted = post_compaction_budget(
    "openai-compatible",
    "p",
    ambiguous_model,
    Some(ambiguous),
    events,
    "short summary",
    4,
  )
  @test.assert_eq(
    json_field(ambiguous_compacted, "accountingComplete"),
    Json::boolean(false),
  )
  @test.assert_eq(cs_json_int(ambiguous_compacted, "usedTokens"), 0)
  @test.assert_eq(cs_json_int(ambiguous_compacted, "remainingTokens"), 0)
  @test.assert_eq(
    cs_json_int(ambiguous_compacted, "nextRequestBudgetTokens"),
    0,
  )

  let missing = post_compaction_budget(
    "openai-compatible",
    "p1",
    model,
    None,
    events,
    "short summary",
    4,
  )
  @test.assert_eq(json_string_field(missing, "measurementModel"), "")
  @test.assert_eq(json_string_field(missing, "measurementSource"), "none")
  @test.assert_eq(json_string_field(missing, "source"), "unknown")
  @test.assert_eq(
    json_field(missing, "accountingComplete"),
    Json::boolean(false),
  )
  @test.assert_eq(cs_json_int(missing, "usedTokens"), 0)
  @test.assert_eq(cs_json_int(missing, "remainingTokens"), 0)
  @test.assert_eq(cs_json_int(missing, "nextRequestBudgetTokens"), 0)
}

async test "session get projects model switches stale unknown and rebuilt measurements" {
  let root = @fs.tmpdir(prefix="moder-context-status-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch {
        _ => ()
      }
    })
  }
  let server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    root,
    true,
  )
  let _ = run_line(server, init_request(1))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_ctx\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-context-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024,\"tokenCounter\":\"compact-v1\"},{\"id\":\"m_unknown\",\"maxOutput\":1024},{\"id\":\"m3\",\"contextWindow\":16384,\"maxOutput\":2048,\"tokenCounter\":\"dense-v1\"}]}]}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_1\",\"sessionId\":\"sess_ctx\",\"model\":{\"providerId\":\"p_ctx\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let model1 = cs_model("m1", 8192, 1024, "compact-v1", true)
  let tracker1 = @context.ContextTracker::new("openai-compatible", model1)
  tracker1.bind_provider("p_ctx")
  tracker1.add_messages([cs_obj([
    ("role", Json::string("user")),
    ("content", Json::string("initial session input")),
  ])])
  tracker1.reconcile(
    "p_ctx",
    "m1",
    700,
    0,
    0,
    false,
    true,
  )
  let _ = server.store.append_event(
    "sess_ctx",
    "usage/updated",
    @session.make_json_object([
      (
        "usage",
        @session.Usage::{
          input_tokens: 700,
          output_tokens: 1,
          cache_read_tokens: 0,
          cache_write_tokens: 0,
        }.to_json(),
      ),
      ("context", tracker1.budget(model1).to_json()),
    ]),
  )
  let get_a = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_ctx\"}}",
  )
  let context_a = json_field(json_field(get_a, "result"), "context")
  @test.assert_eq(cs_json_int(context_a, "usedTokens"), 700)
  @test.assert_eq(
    json_string_field(context_a, "measurementModel"),
    "p_ctx/m1",
  )
  @test.assert_eq(
    json_string_field(context_a, "measurementSource"),
    "provider-usage",
  )
  @test.assert_eq(cs_json_int(context_a, "windowTokens"), 8192)

  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/setModel\",\"params\":{\"sessionId\":\"sess_ctx\",\"providerId\":\"p_ctx\",\"modelId\":\"m_unknown\"}}",
  )
  let get_unknown = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_ctx\"}}",
  )
  let context_unknown = json_field(json_field(get_unknown, "result"), "context")
  @test.assert_eq(
    json_string_field(context_unknown, "measurementSource"),
    "stale",
  )
  @test.assert_eq(
    json_string_field(context_unknown, "measurementModel"),
    "p_ctx/m1",
  )
  @test.assert_eq(cs_json_int(context_unknown, "measuredPromptTokens"), 700)
  @test.assert_eq(cs_json_int(context_unknown, "windowTokens"), 0)
  @test.assert_eq(cs_json_int(context_unknown, "effectiveWindowTokens"), 0)
  @test.assert_eq(cs_json_int(context_unknown, "usedTokens"), 0)
  @test.assert_eq(cs_json_int(context_unknown, "remainingTokens"), 0)
  @test.assert_eq(
    json_string_field(context_unknown, "windowSource"),
    "unknown",
  )
  @test.assert_eq(
    json_string_field(context_unknown, "counterProfile"),
    "generic-v1",
  )
  @test.assert_eq(
    json_string_field(context_unknown, "counterSource"),
    "generic-fallback",
  )
  @test.assert_eq(
    json_field(context_unknown, "accountingComplete"),
    Json::boolean(false),
  )
  @test.assert_eq(
    json_string_field(context_unknown, "source"),
    "unknown",
  )

  let model_unknown = cs_model("m_unknown", 0, 1024, "generic-v1", false)
  let tracker_unknown = @context.ContextTracker::new(
    "openai-compatible",
    model_unknown,
  )
  tracker_unknown.bind_provider("p_ctx")
  tracker_unknown.add_messages([cs_obj([
    ("role", Json::string("user")),
    ("content", Json::string("unknown window input")),
  ])])
  tracker_unknown.reconcile(
    "p_ctx",
    "m_unknown",
    400,
    0,
    0,
    false,
    true,
  )
  let _ = server.store.append_event(
    "sess_ctx",
    "usage/updated",
    @session.make_json_object([
      (
        "usage",
        @session.Usage::{
          input_tokens: 400,
          output_tokens: 1,
          cache_read_tokens: 0,
          cache_write_tokens: 0,
        }.to_json(),
      ),
      ("context", tracker_unknown.budget(model_unknown).to_json()),
    ]),
  )
  let get_unknown_rebuilt = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_ctx\"}}",
  )
  let context_unknown_rebuilt = json_field(
    json_field(get_unknown_rebuilt, "result"),
    "context",
  )
  @test.assert_eq(
    json_string_field(context_unknown_rebuilt, "measurementModel"),
    "p_ctx/m_unknown",
  )
  @test.assert_eq(
    json_string_field(context_unknown_rebuilt, "measurementSource"),
    "provider-usage",
  )
  @test.assert_eq(
    json_string_field(context_unknown_rebuilt, "source"),
    "unknown",
  )
  @test.assert_eq(cs_json_int(context_unknown_rebuilt, "windowTokens"), 0)
  @test.assert_eq(cs_json_int(context_unknown_rebuilt, "remainingTokens"), 0)
  @test.assert_eq(
    json_field(context_unknown_rebuilt, "accountingComplete"),
    Json::boolean(true),
  )
  @test.assert_eq(cs_json_int(context_unknown_rebuilt, "usedTokens"), 400)

  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/setModel\",\"params\":{\"sessionId\":\"sess_ctx\",\"providerId\":\"p_ctx\",\"modelId\":\"m3\"}}",
  )
  let get_stale_dense = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_ctx\"}}",
  )
  let context_stale_dense = json_field(
    json_field(get_stale_dense, "result"),
    "context",
  )
  @test.assert_eq(
    json_string_field(context_stale_dense, "measurementSource"),
    "stale",
  )
  @test.assert_eq(
    json_string_field(context_stale_dense, "measurementModel"),
    "p_ctx/m_unknown",
  )
  @test.assert_eq(cs_json_int(context_stale_dense, "windowTokens"), 16384)
  @test.assert_eq(
    cs_json_int(context_stale_dense, "effectiveWindowTokens"),
    14336,
  )
  @test.assert_eq(
    json_string_field(context_stale_dense, "counterProfile"),
    "dense-v1",
  )
  @test.assert_eq(
    json_string_field(context_stale_dense, "counterSource"),
    "model-profile",
  )
  @test.assert_eq(cs_json_int(context_stale_dense, "usedTokens"), 0)

  let model3 = cs_model("m3", 16384, 2048, "dense-v1", true)
  let tracker3 = @context.ContextTracker::new("openai-compatible", model3)
  tracker3.bind_provider("p_ctx")
  tracker3.add_messages([cs_obj([
    ("role", Json::string("user")),
    ("content", Json::string("dense model input")),
  ])])
  tracker3.reconcile(
    "p_ctx",
    "m3",
    500,
    0,
    0,
    false,
    true,
  )
  let _ = server.store.append_event(
    "sess_ctx",
    "usage/updated",
    @session.make_json_object([
      (
        "usage",
        @session.Usage::{
          input_tokens: 500,
          output_tokens: 1,
          cache_read_tokens: 0,
          cache_write_tokens: 0,
        }.to_json(),
      ),
      ("context", tracker3.budget(model3).to_json()),
    ]),
  )
  let get_dense = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_ctx\"}}",
  )
  let context_dense = json_field(json_field(get_dense, "result"), "context")
  @test.assert_eq(
    json_string_field(context_dense, "measurementModel"),
    "p_ctx/m3",
  )
  @test.assert_eq(
    json_string_field(context_dense, "measurementSource"),
    "provider-usage",
  )
  @test.assert_eq(
    json_string_field(context_dense, "source"),
    "provider-usage",
  )
  @test.assert_eq(cs_json_int(context_dense, "usedTokens"), 500)
  @test.assert_eq(cs_json_int(context_dense, "remainingTokens"), 13836)
  @test.assert_eq(
    json_field(context_dense, "accountingComplete"),
    Json::boolean(true),
  )
}
