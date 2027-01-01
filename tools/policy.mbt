fn tool_pattern_matches(name : String, pattern : String) -> Bool {
  if pattern.has_suffix("*") {
    let prefix = pattern[:pattern.length() - 1].to_owned()
    name.has_prefix(prefix)
  } else {
    name == pattern
  }
}

fn tool_matches_any(name : String, patterns : Array[String]) -> Bool {
  for pattern in patterns {
    if tool_pattern_matches(name, pattern) {
      return true
    }
  }
  false
}

pub fn tool_policy_allows(
  name : String,
  allowlist : Array[String],
  denylist : Array[String],
) -> Bool {
  if tool_matches_any(name, denylist) {
    return false
  }
  if allowlist.length() > 0 && !tool_matches_any(name, allowlist) {
    return false
  }
  true
}
