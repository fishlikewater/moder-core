pub(all) struct PromptCachePlan {
  provider_kind : String
  option_supported : Bool
  requested : String
  wire : String
  key : String
}

pub fn prompt_cache_plan(
  provider_kind : String,
  requested : String?,
) -> PromptCachePlan {
  let requested_name = match requested {
    None => "omitted"
    Some(value) => value
  }
  let option_supported = provider_kind != "anthropic"
  let wire = if option_supported && requested == Some("auto") {
    "prompt-cache-key"
  } else {
    "none"
  }
  let key = if wire == "prompt-cache-key" { "moder" } else { "" }
  { provider_kind, option_supported, requested: requested_name, wire, key }
}

pub fn prompt_cache_request_key(
  provider_kind : String,
  requested : String?,
) -> String? {
  let plan = prompt_cache_plan(provider_kind, requested)
  if plan.wire == "prompt-cache-key" {
    Some(plan.key)
  } else {
    None
  }
}

pub fn prompt_cache_option_from_request_options(
  request_options : Json?,
) -> String? {
  match request_options {
    Some(Object(map)) =>
      match map.get("promptCache") {
        Some(String(value)) if value == "auto" || value == "disabled" => Some(value)
        _ => None
      }
    _ => None
  }
}
