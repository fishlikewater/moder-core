pub(all) struct AgentProfile {
  system_prompt : String
  tool_sources : Array[String]
}

fn parse_agent_profile(value : Json) -> AgentProfile? {
  let profile = match value {
    Object(obj) => obj
    _ => return None
  }
  let system_prompt = match profile.get("systemPrompt") {
    Some(String(text)) if !text.trim().is_empty() => text
    _ => return None
  }
  let tool_sources = match profile.get("toolSources") {
    Some(value) =>
      match @session.parse_json_string_array(value) {
        Some(values) => values
        None => return None
      }
    None => return None
  }
  let seen : Map[String, Bool] = Map([])
  for source in tool_sources {
    if (source != "builtin" && source != "host" && source != "mcp") ||
      seen.contains(source) {
      return None
    }
    seen.set(source, true)
  }
  Some({ system_prompt: system_prompt, tool_sources: tool_sources })
}

fn agent_profiles_equal(left : AgentProfile?, right : AgentProfile?) -> Bool {
  match (left, right) {
    (None, None) => true
    (Some(left_profile), Some(right_profile)) => {
      if left_profile.system_prompt != right_profile.system_prompt ||
        left_profile.tool_sources.length() != right_profile.tool_sources.length() {
        return false
      }
      for source in left_profile.tool_sources {
        if !right_profile.tool_sources.contains(source) {
          return false
        }
      }
      true
    }
    _ => false
  }
}

fn copy_tool_sources(sources : Array[String]?) -> Array[String]? {
  match sources {
    Some(values) => Some(values.copy())
    None => None
  }
}
