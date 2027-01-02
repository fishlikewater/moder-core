let prompt_partition_ids : Array[String] = [
  "core",
  "invariants",
  "workspace",
  "skills",
  "tools",
  "host_context",
]

let prompt_partition_scopes : Array[String] = [
  "stable",
  "stable",
  "stable",
  "stable",
  "stable",
  "dynamic",
]

fn prompt_partition_json(
  id : String,
  scope : String,
  digest : String,
) -> Json {
  make_object([
    ("id", Json::string(id)),
    ("scope", Json::string(scope)),
    ("digest", Json::string(digest)),
  ])
}

fn prompt_cache_json(
  provider_kind : String,
  requested : String?,
) -> Json {
  let plan = @model.prompt_cache_plan(provider_kind, requested)
  make_object([
    ("providerKind", Json::string(plan.provider_kind)),
    ("optionSupported", Json::boolean(plan.option_supported)),
    ("requested", Json::string(plan.requested)),
    ("wire", Json::string(plan.wire)),
    ("key", Json::string(plan.key)),
  ])
}

fn prompt_prefix_digest(digests : Array[String]) -> String {
  let anchors : Array[Json] = []
  for index in 0..<5 {
    anchors.push(make_object([
      ("id", Json::string(prompt_partition_ids[index])),
      ("digest", Json::string(digests[index])),
    ]))
  }
  sha256_hex(canonical_turn_json(Json::array(anchors)))
}

fn prompt_is_hex_digest(text : String) -> Bool {
  let chars = text.to_array()
  if chars.length() != 64 {
    return false
  }
  for ch in chars {
    let code = ch.to_int()
    if !((code >= 48 && code <= 57) || (code >= 97 && code <= 102)) {
      return false
    }
  }
  true
}

fn prompt_exact_object(
  value : Json,
  keys : Array[String],
) -> Map[String, Json]? {
  match value {
    Object(map) => {
      let mut count = 0
      for key, _ in map {
        if !keys.contains(key) {
          return None
        }
        count += 1
      }
      if count != keys.length() {
        return None
      }
      Some(map)
    }
    _ => None
  }
}

fn prompt_string_field(
  map : Map[String, Json],
  key : String,
) -> String? {
  match map.get(key) {
    Some(String(value)) => Some(value)
    _ => None
  }
}

fn prompt_hex_field(
  map : Map[String, Json],
  key : String,
) -> String? {
  match prompt_string_field(map, key) {
    Some(value) if prompt_is_hex_digest(value) => Some(value)
    _ => None
  }
}

fn prompt_partition_digest(
  value : Json,
  expected_id : String,
  expected_scope : String,
) -> String? {
  guard prompt_exact_object(value, ["id", "scope", "digest"]) is Some(map) else {
    return None
  }
  if prompt_string_field(map, "id") != Some(expected_id) ||
    prompt_string_field(map, "scope") != Some(expected_scope) {
    return None
  }
  prompt_hex_field(map, "digest")
}

fn prompt_previous_cache(value : Json) -> Json? {
  guard prompt_exact_object(
    value,
    ["providerKind", "optionSupported", "requested", "wire", "key"],
  ) is Some(map) else {
    return None
  }
  let provider_kind = match prompt_string_field(map, "providerKind") {
    Some(kind) => {
      if kind == "openai-compatible" ||
        kind == "openai-responses" ||
        kind == "anthropic" {
        kind
      } else {
        return None
      }
    }
    _ => return None
  }
  let requested = match prompt_string_field(map, "requested") {
    Some(name) => {
      if name == "auto" || name == "disabled" || name == "omitted" {
        name
      } else {
        return None
      }
    }
    _ => return None
  }
  let _ = match map.get("optionSupported") {
    Some(True) => true
    Some(False) => false
    _ => return None
  }
  if prompt_string_field(map, "wire") !=
    Some(
      if provider_kind != "anthropic" && requested == "auto" {
        "prompt-cache-key"
      } else {
        "none"
      },
    ) ||
    prompt_string_field(map, "key") !=
    Some(
      if provider_kind != "anthropic" && requested == "auto" {
        "moder"
      } else {
        ""
      },
    ) {
    return None
  }
  let requested_option = if requested == "omitted" {
    None
  } else {
    Some(requested)
  }
  let expected = prompt_cache_json(provider_kind, requested_option)
  if canonical_turn_json(expected) != canonical_turn_json(value) {
    return None
  }
  Some(value)
}

fn prompt_reasons_shape(value : Json) -> Bool {
  let reasons = match value {
    Array(items) => items
    _ => return false
  }
  if reasons.length() == 1 && reasons[0] == Json::string("baseline") {
    return true
  }
  if reasons.length() > 7 {
    return false
  }
  let names = ["core", "invariants", "workspace", "skills", "tools", "host_context", "cache"]
  let mut last = -1
  for reason in reasons {
    let text = match reason {
      String(value) => value
      _ => return false
    }
    let mut index = 0
    let mut found = -1
    while index < names.length() {
      if names[index] == text {
        found = index
        break
      }
      index += 1
    }
    if found <= last {
      return false
    }
    last = found
  }
  true
}

fn prompt_valid_snapshot(value : Json) -> (Array[String], Json)? {
  let root = match prompt_exact_object(
    value,
    [
      "version",
      "stablePrefixDigest",
      "dynamicDigest",
      "partitions",
      "cache",
      "changeReasons",
    ],
  ) {
    Some(map) => map
    None => return None
  }
  let version_ok = match root.get("version") {
    Some(Number(value, ..)) => value == 1.0
    _ => false
  }
  if !version_ok {
    return None
  }
  guard root.get("partitions") is Some(Array(items)) else { return None }
  if items.length() != 6 {
    return None
  }
  let previous_digests : Array[String] = []
  for index in 0..<6 {
    guard prompt_partition_digest(
      items[index],
      prompt_partition_ids[index],
      prompt_partition_scopes[index],
    ) is Some(digest) else {
      return None
    }
    previous_digests.push(digest)
  }
  guard prompt_hex_field(root, "stablePrefixDigest") is Some(stable_digest) else {
    return None
  }
  if stable_digest != prompt_prefix_digest(previous_digests) {
    return None
  }
  guard prompt_hex_field(root, "dynamicDigest") is Some(dynamic_digest) else {
    return None
  }
  if dynamic_digest != previous_digests[5] {
    return None
  }
  guard root.get("cache") is Some(cache_value) else { return None }
  guard prompt_previous_cache(cache_value) is Some(previous_cache) else {
    return None
  }
  guard root.get("changeReasons") is Some(reasons_value) else { return None }
  if !prompt_reasons_shape(reasons_value) {
    return None
  }
  Some((previous_digests, previous_cache))
}

fn prompt_change_reasons(
  previous : Json?,
  current_digests : Array[String],
  current_cache : Json,
) -> Array[String] {
  let baseline : Array[String] = ["baseline"]
  let (previous_digests, previous_cache) = match previous {
    Some(value) =>
      match prompt_valid_snapshot(value) {
        Some(parts) => parts
        None => return baseline
      }
    None => return baseline
  }
  let reasons : Array[String] = []
  for index in 0..<6 {
    if previous_digests[index] != current_digests[index] {
      reasons.push(prompt_partition_ids[index])
    }
  }
  if canonical_turn_json(previous_cache) != canonical_turn_json(current_cache) {
    reasons.push("cache")
  }
  reasons
}

pub fn prompt_plan_snapshot(
  plan : @context.PromptPlan,
  tools : Array[Json],
  provider_kind : String,
  prompt_cache : String?,
  previous : Json?,
) -> Json {
  let digests : Array[String] = [
    sha256_hex(plan.render_rank(0)),
    sha256_hex(plan.render_rank(1)),
    sha256_hex(plan.render_rank(2)),
    sha256_hex(plan.render_rank(3)),
    sha256_hex(canonical_turn_json(Json::array(tools))),
    sha256_hex(plan.render_rank(4)),
  ]
  let partitions : Array[Json] = []
  for index in 0..<6 {
    partitions.push(prompt_partition_json(
      prompt_partition_ids[index],
      prompt_partition_scopes[index],
      digests[index],
    ))
  }
  let stable_prefix = prompt_prefix_digest(digests)
  let cache = prompt_cache_json(provider_kind, prompt_cache)
  let reasons = prompt_change_reasons(previous, digests, cache)
  let reason_values : Array[Json] = []
  for reason in reasons {
    reason_values.push(Json::string(reason))
  }
  make_object([
    ("version", json_int(1)),
    ("stablePrefixDigest", Json::string(stable_prefix)),
    ("dynamicDigest", Json::string(digests[5])),
    ("partitions", Json::array(partitions)),
    ("cache", cache),
    ("changeReasons", Json::array(reason_values)),
  ])
}
