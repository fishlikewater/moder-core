fn status_int_field(obj_map : Map[String, Json], key : String) -> Int {
  match obj_map.get(key) {
    Some(Number(value, ..)) => value.to_int64().to_int()
    _ => 0
  }
}

fn status_string_field(obj_map : Map[String, Json], key : String) -> String {
  match obj_map.get(key) {
    Some(String(value)) => value
    _ => ""
  }
}

fn context_identity(provider_id : String, model_id : String) -> String {
  if provider_id.is_empty() {
    model_id
  } else {
    provider_id + "/" + model_id
  }
}

fn context_window_values(model : @model.ProviderModel) -> (Int, Int, Int) {
  let reserved = if model.max_output > 0 { model.max_output } else { 0 }
  let effective = if model.context_window > 0 {
    let remaining = model.context_window - reserved
    if remaining > 0 { remaining } else { 0 }
  } else {
    0
  }
  (model.context_window, effective, reserved)
}

pub fn current_session_budget(
  provider_id : String,
  model_id : String,
  model : @model.ProviderModel?,
  latest : Json,
) -> Json {
  let original = match latest {
    Object(map) => map.copy()
    _ => Map([])
  }
  let expected = context_identity(provider_id, model_id)
  let old_identity = status_string_field(original, "measurementModel")
  let has_measurement_identity = match original.get("measurementModel") {
    Some(String(_)) => true
    _ => false
  }
  let has_accounting_flag = match original.get("accountingComplete") {
    Some(True) | Some(False) => true
    _ => false
  }
  let accounting_complete = match original.get("accountingComplete") {
    Some(True) => true
    _ => false
  }
  let is_legacy_snapshot = !has_measurement_identity || !has_accounting_flag
  if old_identity == expected && !old_identity.is_empty() && !is_legacy_snapshot {
    return Json::object(original)
  }
  let original_source = status_string_field(original, "source")
  let original_measurement_source = status_string_field(
    original,
    "measurementSource",
  )
  let mut old_measured = status_int_field(original, "measuredPromptTokens")
  if old_measured <= 0 && original_measurement_source.is_empty() &&
    original_source == "provider-usage" {
    old_measured = status_int_field(original, "usedTokens")
  }
  let old_calibration_delta = status_int_field(original, "calibrationDeltaTokens")
  let old_profile = status_string_field(original, "counterProfile")
  let (window, effective, reserved) = match model {
    Some(value) => context_window_values(value)
    None => (0, 0, 0)
  }
  let current_profile = match model {
    Some(value) =>
      @context.TokenCounterProfile::from_name(value.token_counter).name()
    None =>
      if old_profile.is_empty() {
        "generic-v1"
      } else {
        old_profile
      }
  }
  let current_counter_source = match model {
    Some(value) =>
      if value.token_counter_explicit {
        "model-profile"
      } else {
        "generic-fallback"
      }
    None => "generic-fallback"
  }
  let projected = original.copy()
  projected.set("windowTokens", @model.json_int(window))
  projected.set("effectiveWindowTokens", @model.json_int(effective))
  projected.set("reservedOutputTokens", @model.json_int(reserved))
  projected.set(
    "windowSource",
    Json::string(if window > 0 { "configured" } else { "unknown" }),
  )
  projected.set("counterProfile", Json::string(current_profile))
  projected.set("counterSource", Json::string(current_counter_source))
  if is_legacy_snapshot {
    return stale_session_projection(
      projected,
      old_identity,
      old_measured,
      old_calibration_delta,
    )
  }
  if !old_identity.is_empty() {
    return stale_session_projection(
      projected,
      old_identity,
      old_measured,
      old_calibration_delta,
    )
  }
  if old_profile.is_empty() || old_profile != current_profile {
    let mismatch = stale_session_projection(
      projected,
      "",
      old_measured,
      old_calibration_delta,
    )
    return mismatch
  }
  if !accounting_complete {
    projected.set("usedTokens", @model.json_int(0))
    projected.set("remainingTokens", @model.json_int(0))
    projected.set("nextRequestBudgetTokens", @model.json_int(0))
    projected.set("incrementalTokens", @model.json_int(0))
    projected.set("measuredPromptTokens", @model.json_int(0))
    projected.set("calibrationDeltaTokens", @model.json_int(0))
    projected.set(
      "measurementSource",
      Json::string(if original_measurement_source.is_empty() {
        "none"
      } else {
        original_measurement_source
      }),
    )
    projected.set("measurementModel", Json::string(""))
    projected.set("source", Json::string("unknown"))
    projected.set("accountingComplete", Json::boolean(false))
    projected.set("estimated", Json::boolean(true))
    if status_string_field(projected, "imageAccountingSource").is_empty() {
      projected.set("imageAccountingSource", Json::string("none"))
    }
    return Json::object(projected)
  }
  let used = status_int_field(original, "usedTokens")
  let remaining = if window > 0 {
    let bounded = effective - used
    if bounded > 0 { bounded } else { 0 }
  } else {
    0
  }
  projected.set("usedTokens", @model.json_int(used))
  projected.set("remainingTokens", @model.json_int(remaining))
  projected.set("nextRequestBudgetTokens", @model.json_int(remaining))
  projected.set("measurementModel", Json::string(""))
  projected.set("measuredPromptTokens", @model.json_int(0))
  projected.set("incrementalTokens", @model.json_int(0))
  projected.set("calibrationDeltaTokens", @model.json_int(0))
  projected.set(
    "measurementSource",
    Json::string(if original_measurement_source.is_empty() {
      "none"
    } else {
      original_measurement_source
    }),
  )
  projected.set(
    "source",
    Json::string(if window > 0 { "core-estimate" } else { "unknown" }),
  )
  projected.set("accountingComplete", Json::boolean(true))
  projected.set("estimated", Json::boolean(true))
  if status_string_field(projected, "imageAccountingSource").is_empty() {
    projected.set("imageAccountingSource", Json::string("none"))
  }
  Json::object(projected)
}

fn stale_session_projection(
  projected : Map[String, Json],
  old_identity : String,
  old_measured : Int,
  old_calibration_delta : Int,
) -> Json {
  projected.set("usedTokens", @model.json_int(0))
  projected.set("remainingTokens", @model.json_int(0))
  projected.set("nextRequestBudgetTokens", @model.json_int(0))
  projected.set("incrementalTokens", @model.json_int(0))
  projected.set("measuredPromptTokens", @model.json_int(old_measured))
  projected.set(
    "calibrationDeltaTokens",
    @model.json_int(old_calibration_delta),
  )
  projected.set("measurementSource", Json::string("stale"))
  projected.set("measurementModel", Json::string(old_identity))
  projected.set("source", Json::string("unknown"))
  projected.set("accountingComplete", Json::boolean(false))
  projected.set("estimated", Json::boolean(true))
  if status_string_field(projected, "imageAccountingSource").is_empty() {
    projected.set("imageAccountingSource", Json::string("none"))
  }
  Json::object(projected)
}

pub fn post_compaction_budget(
  provider_kind : String,
  provider_id : String,
  model : @model.ProviderModel,
  latest : Json?,
  events : Array[@session.SessionEvent],
  summary : String,
  cutoff : Int,
) -> Json {
  let tracker = @context.ContextTracker::new(provider_kind, model)
  tracker.bind_provider(provider_id)
  let expected = context_identity(provider_id, model.id)
  let profile_name = @context.TokenCounterProfile::from_name(model.token_counter).name()
  let has_baseline = match latest {
    Some(Object(fields)) =>
      fields.get("accountingComplete") is Some(True) &&
      status_string_field(fields, "counterProfile") == profile_name &&
      snapshot_identity_matches(fields, expected)
    _ => false
  }
  if has_baseline {
    match latest {
      Some(Object(fields)) => {
        tracker.adopt_prompt_baseline(
          status_int_field(fields, "systemTokens"),
          status_int_field(fields, "toolTokens"),
        )
      }
      _ => ()
    }
  }
  let synthetic_session = if events.length() > 0 {
    events[events.length() - 1].session_id
  } else {
    ""
  }
  let synthetic_seq = if events.length() > 0 {
    events[events.length() - 1].seq + 1
  } else {
    1
  }
  let proposed = events.copy()
  proposed.push({
    seq: synthetic_seq,
    ts: @env.now(),
    session_id: synthetic_session,
    method_name: "summary",
    data: make_object([
      ("summary", Json::string(summary)),
      ("droppedBeforeSeq", json_int(cutoff)),
    ]),
  })
  let before_messages = @context.build_messages(events, "")
  let after_messages = @context.build_messages(proposed, "")
  tracker.reset(before_messages)
  let before = tracker.budget(model).estimated_prompt_tokens
  tracker.reset(after_messages)
  let after = tracker.budget(model).estimated_prompt_tokens
  if !has_baseline {
    tracker.mark_accounting_incomplete()
  }
  let budget = tracker.budget(model).with_compression(before, after)
  budget.to_json()
}

fn snapshot_identity_matches(
  fields : Map[String, Json],
  expected : String,
) -> Bool {
  match fields.get("measurementModel") {
    Some(String(identity)) if identity == expected => true
    Some(String(identity)) if identity.is_empty() =>
      status_string_field(fields, "measurementSource") == "none"
    _ => false
  }
}
