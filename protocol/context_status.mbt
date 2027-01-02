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

fn status_has_string_field(obj_map : Map[String, Json], key : String) -> Bool {
  match obj_map.get(key) {
    Some(String(_)) => true
    _ => false
  }
}

fn status_has_bool_field(obj_map : Map[String, Json], key : String) -> Bool {
  match obj_map.get(key) {
    Some(True) | Some(False) => true
    _ => false
  }
}

fn snapshot_owner(fields : Map[String, Json]) -> String? {
  match fields.get("snapshotModel") {
    Some(String(identity)) =>
      if identity.is_empty() { None } else { Some(identity) }
    Some(_) => None
    None =>
      match fields.get("measurementModel") {
        Some(String(identity)) =>
          if identity.is_empty() { None } else { Some(identity) }
        _ => None
      }
  }
}

fn structured_owner_fields(
  fields : Map[String, Json],
  provider_key : String,
  model_key : String,
) -> (Bool, Bool, String, String) {
  match (fields.get(provider_key), fields.get(model_key)) {
    (None, None) => (false, false, "", "")
    (Some(String(provider)), Some(String(model))) =>
      (true, true, provider, model)
    _ => (true, false, "", "")
  }
}

fn identity_pair_matches(
  fields : Map[String, Json],
  provider_key : String,
  model_key : String,
  legacy_identity : String,
  provider_id : String,
  model_id : String,
) -> Bool {
  if model_id.is_empty() {
    return false
  }
  let expected = context_identity(provider_id, model_id)
  let (has_structured, structured_valid, owner_provider, owner_model) = structured_owner_fields(
    fields,
    provider_key,
    model_key,
  )
  if has_structured {
    return structured_valid &&
      owner_provider == provider_id &&
      owner_model == model_id &&
      (legacy_identity.is_empty() || legacy_identity == expected)
  }
  !provider_id.contains("/") &&
    !model_id.contains("/") &&
    !legacy_identity.is_empty() &&
    legacy_identity == expected
}

fn identity_pair_absent(
  fields : Map[String, Json],
  provider_key : String,
  model_key : String,
  legacy_identity : String,
) -> Bool {
  let (has_structured, structured_valid, owner_provider, owner_model) = structured_owner_fields(
    fields,
    provider_key,
    model_key,
  )
  if has_structured {
    return structured_valid &&
      owner_provider.is_empty() &&
      owner_model.is_empty() &&
      legacy_identity.is_empty()
  }
  legacy_identity.is_empty()
}

fn status_remaining(window : Int, effective : Int, used : Int) -> Int {
  if window <= 0 {
    0
  } else {
    let remaining = effective - used
    if remaining > 0 { remaining } else { 0 }
  }
}

fn ensure_image_accounting_source(projected : Map[String, Json]) -> Unit {
  if status_string_field(projected, "imageAccountingSource").is_empty() {
    projected.set("imageAccountingSource", Json::string("none"))
  }
}

fn project_current_model(
  projected : Map[String, Json],
  model : @model.ProviderModel?,
  old_profile : String,
) -> (Int, Int, String) {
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
  projected.set("windowTokens", @model.json_int(window))
  projected.set("effectiveWindowTokens", @model.json_int(effective))
  projected.set("reservedOutputTokens", @model.json_int(reserved))
  projected.set(
    "windowSource",
    Json::string(if window > 0 { "configured" } else { "unknown" }),
  )
  projected.set("counterProfile", Json::string(current_profile))
  projected.set("counterSource", Json::string(current_counter_source))
  (window, effective, current_profile)
}

fn complete_snapshot_projection(
  projected : Map[String, Json],
  provider_id : String,
  model_id : String,
  expected : String,
  window : Int,
  effective : Int,
) -> Json? {
  let measurement_source = status_string_field(projected, "measurementSource")
  let measurement_model = status_string_field(projected, "measurementModel")
  let estimated_prompt = status_int_field(projected, "estimatedPromptTokens")
  let measured = status_int_field(projected, "measuredPromptTokens")
  let incremental = status_int_field(projected, "incrementalTokens")
  let calibration = status_int_field(projected, "calibrationDeltaTokens")
  if measurement_source == "provider-usage" {
    if measurement_model.is_empty() ||
      !identity_pair_matches(
        projected,
        "measurementProviderId",
        "measurementModelId",
        measurement_model,
        provider_id,
        model_id,
      ) ||
      measured <= 0 || incremental < 0 {
      return None
    }
    let used = measured + incremental
    let remaining = status_remaining(window, effective, used)
    projected.set("usedTokens", @model.json_int(used))
    projected.set("remainingTokens", @model.json_int(remaining))
    projected.set("nextRequestBudgetTokens", @model.json_int(remaining))
    projected.set("measuredPromptTokens", @model.json_int(measured))
    projected.set("incrementalTokens", @model.json_int(incremental))
    projected.set("calibrationDeltaTokens", @model.json_int(calibration))
    projected.set("measurementSource", Json::string("provider-usage"))
    projected.set("measurementModel", Json::string(expected))
    projected.set("measurementProviderId", Json::string(provider_id))
    projected.set("measurementModelId", Json::string(model_id))
    projected.set(
      "source",
      Json::string(if window > 0 { "provider-usage" } else { "unknown" }),
    )
    projected.set("accountingComplete", Json::boolean(true))
    projected.set("estimated", Json::boolean(incremental > 0))
    ensure_image_accounting_source(projected)
    return Some(Json::object(projected))
  }
  if measurement_source == "none" {
    if !identity_pair_absent(
      projected,
      "measurementProviderId",
      "measurementModelId",
      measurement_model,
    ) ||
      measured != 0 || incremental != 0 || calibration != 0 ||
      estimated_prompt < 0 {
      return None
    }
    let used = estimated_prompt
    let remaining = status_remaining(window, effective, used)
    projected.set("usedTokens", @model.json_int(used))
    projected.set("remainingTokens", @model.json_int(remaining))
    projected.set("nextRequestBudgetTokens", @model.json_int(remaining))
    projected.set("measuredPromptTokens", @model.json_int(0))
    projected.set("incrementalTokens", @model.json_int(0))
    projected.set("calibrationDeltaTokens", @model.json_int(0))
    projected.set("measurementSource", Json::string("none"))
    projected.set("measurementModel", Json::string(""))
    projected.set("measurementProviderId", Json::string(""))
    projected.set("measurementModelId", Json::string(""))
    projected.set(
      "source",
      Json::string(if window > 0 { "core-estimate" } else { "unknown" }),
    )
    projected.set("accountingComplete", Json::boolean(true))
    projected.set("estimated", Json::boolean(true))
    ensure_image_accounting_source(projected)
    return Some(Json::object(projected))
  }
  None
}

fn incomplete_session_projection(
  projected : Map[String, Json],
  measurement_source : String,
  old_identity : String,
  old_measured : Int,
  old_calibration_delta : Int,
) -> Json {
  if measurement_source != "none" {
    return stale_session_projection(
      projected,
      old_identity,
      old_measured,
      old_calibration_delta,
    )
  }
  projected.set("usedTokens", @model.json_int(0))
  projected.set("remainingTokens", @model.json_int(0))
  projected.set("nextRequestBudgetTokens", @model.json_int(0))
  projected.set("incrementalTokens", @model.json_int(0))
  projected.set("measuredPromptTokens", @model.json_int(0))
  projected.set("calibrationDeltaTokens", @model.json_int(0))
  projected.set("measurementSource", Json::string("none"))
  projected.set("measurementModel", Json::string(""))
  projected.set("measurementProviderId", Json::string(""))
  projected.set("measurementModelId", Json::string(""))
  projected.set("source", Json::string("unknown"))
  projected.set("accountingComplete", Json::boolean(false))
  projected.set("estimated", Json::boolean(true))
  ensure_image_accounting_source(projected)
  Json::object(projected)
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
  let projected = original.copy()
  let (window, effective, current_profile) = project_current_model(
    projected,
    model,
    old_profile,
  )
  let is_legacy_snapshot = !status_has_string_field(
    original,
    "measurementModel",
  ) ||
    !status_has_bool_field(original, "accountingComplete")
  if is_legacy_snapshot {
    return stale_session_projection(
      projected,
      old_identity,
      old_measured,
      old_calibration_delta,
    )
  }
  let owner = snapshot_owner(original)
  match owner {
    Some(value) => projected.set("snapshotModel", Json::string(value))
    None => ()
  }
  let model_available = match model {
    Some(_) => true
    None => false
  }
  let owner_matches = model_available &&
    snapshot_identity_matches(original, provider_id, model_id)
  let profile_matches = !old_profile.is_empty() &&
    old_profile == current_profile
  if !owner_matches || !profile_matches {
    return stale_session_projection(
      projected,
      old_identity,
      old_measured,
      old_calibration_delta,
    )
  }
  let accounting_complete = match original.get("accountingComplete") {
    Some(True) => true
    _ => false
  }
  if !accounting_complete {
    return incomplete_session_projection(
      projected,
      original_measurement_source,
      old_identity,
      old_measured,
      old_calibration_delta,
    )
  }
  match complete_snapshot_projection(
    projected,
    provider_id,
    model_id,
    expected,
    window,
    effective,
  ) {
    Some(value) => value
    None =>
      stale_session_projection(
        projected,
        old_identity,
        old_measured,
        old_calibration_delta,
      )
  }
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
  ensure_image_accounting_source(projected)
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
  let profile_name = @context.TokenCounterProfile::from_name(model.token_counter).name()
  let has_baseline = match latest {
    Some(Object(fields)) =>
      fields.get("accountingComplete") is Some(True) &&
      status_string_field(fields, "counterProfile") == profile_name &&
      snapshot_identity_matches(fields, provider_id, model.id)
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
  provider_id : String,
  model_id : String,
) -> Bool {
  let legacy_identity = match snapshot_owner(fields) {
    Some(identity) => identity
    None => ""
  }
  identity_pair_matches(
    fields,
    "snapshotProviderId",
    "snapshotModelId",
    legacy_identity,
    provider_id,
    model_id,
  )
}
