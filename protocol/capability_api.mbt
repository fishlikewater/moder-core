let capability_names : Array[String] = [
  "attachments",
  "media",
  "sandbox",
  "streaming",
  "text-generation",
  "tools",
  "vision",
  "session-replay",
]

fn capability_sources(values : Array[String]) -> Json {
  Json::array(values.map(value => Json::string(value)))
}

fn capability_append_source(fields : Map[String, Json], source : String) -> Unit {
  match fields.get("sources") {
    Some(Array(items)) => {
      let values : Array[Json] = items.copy()
      if !values.contains(Json::string(source)) {
        values.push(Json::string(source))
      }
      fields.set("sources", Json::array(values))
    }
    _ => ()
  }
}

fn capability_constraints(name : String) -> Json {
  let values : Array[String] = match name {
    "attachments" => ["turn attachment policy applies"]
    "media" => ["a configured media model and adapter are required"]
    "sandbox" => ["unsupported platforms fail closed", "filesystem and network policy are platform-enforced"]
    "streaming" => ["the selected provider must expose a streaming endpoint"]
    "text-generation" => ["a provider and model must be configured"]
    "tools" => ["the selected model must accept tool calls"]
    "vision" => ["the selected model must declare vision support"]
    "session-replay" => ["the session store must be available"]
    _ => []
  }
  Json::array(values.map(value => Json::string(value)))
}

fn capability_json(
  name : String,
  supported : Bool,
  available : Bool,
  reason : String,
  sources : Array[String],
  scope : String,
  methods : Array[String],
) -> Json {
  let fields : Map[String, Json] = Map([])
  fields.set("name", Json::string(name))
  fields.set("supported", Json::boolean(supported))
  fields.set("available", Json::boolean(available))
  fields.set("reason", Json::string(reason))
  fields.set("sources", capability_sources(sources))
  fields.set("scope", Json::string(scope))
  fields.set("constraints", capability_constraints(name))
  fields.set(
    "methods",
    Json::array(methods.map(value => Json::string(value))),
  )
  Json::object(fields)
}

fn capability_count_providers(self : Server) -> Int {
  let mut count = 0
  for _provider_id, _provider in self.providers {
    count += 1
  }
  count
}

fn capability_any_model_supports(
  self : Server,
  name : String,
) -> Bool {
  for _provider_id, provider in self.providers {
    for model in provider.models {
      if model.supports(name) {
        return true
      }
    }
  }
  false
}

fn capability_model_from_params(
  params : Map[String, Json],
) -> (String, String)? {
  match params.get("model") {
    Some(Object(model)) => {
      for key, _value in model {
        if key != "providerId" && key != "modelId" {
          return None
        }
      }
      let provider_id = match model.get("providerId") {
        Some(String(value)) if !value.trim().is_empty() => value
        _ => return None
      }
      let model_id = match model.get("modelId") {
        Some(String(value)) if !value.trim().is_empty() => value
        _ => return None
      }
      Some((provider_id, model_id))
    }
    None => None
    _ => None
  }
}

fn capability_parse_cursor(value : String) -> Int? {
  if value.is_empty() {
    return None
  }
  let maximum = capability_names.length()
  let mut parsed = 0
  for character in value {
    let code = character.to_int()
    if code < 48 || code > 57 {
      return None
    }
    let digit = code - 48
    if parsed > maximum / 10 ||
      (parsed == maximum / 10 && digit > maximum % 10) {
      return None
    }
    parsed = parsed * 10 + digit
  }
  Some(parsed)
}

fn capability_model_dependent(name : String) -> Bool {
  name == "streaming" ||
  name == "text-generation" ||
  name == "tools" ||
  name == "vision"
}

fn capability_has_configured_model(self : Server) -> Bool {
  for _provider_id, provider in self.providers {
    if !provider.models.is_empty() {
      return true
    }
  }
  false
}

fn capability_configuration_reason(self : Server) -> String {
  if capability_count_providers(self) == 0 {
    "provider_not_configured"
  } else if !capability_has_configured_model(self) {
    "model_not_configured"
  } else {
    ""
  }
}

fn capability_model_support_reason(self : Server, supported : Bool) -> String {
  if supported {
    ""
  } else {
    let configured_reason = capability_configuration_reason(self)
    if configured_reason.is_empty() {
      "model_capability_not_declared"
    } else {
      configured_reason
    }
  }
}

fn capability_model_declared_support(
  name : String,
  model : @model.ProviderModel,
  inherited : Bool,
) -> Bool {
  match name {
    "text-generation" => model.supports("text")
    "vision" => model.supports("vision")
    "tools" => model.supports("tools")
    _ => inherited
  }
}

fn Server::capability_list_entry(self : Server, name : String) -> Json {
  match name {
    "attachments" =>
      capability_json(
        name,
        true,
        true,
        "",
        ["core"],
        "core",
        ["turn/start", "turn/edit"],
      )
    "media" => {
      let available = !self.media_capabilities().is_empty()
      capability_json(
        name,
        true,
        available,
        if available {
          ""
        } else if capability_count_providers(self) == 0 {
          "provider_not_configured"
        } else {
          "media_model_not_configured"
        },
        ["core", "provider-config"],
        "runtime",
        ["media/capabilities", "media/generate"],
      )
    }
    "sandbox" => {
      let available = @platform.sandbox_available()
      capability_json(
        name,
        true,
        available,
        if available {
          ""
        } else {
          @platform.sandbox_unavailable_reason()
        },
        ["platform", "sandbox"],
        "platform",
        ["workspace/configure"],
      )
    }
    "streaming" =>
      capability_json(
        name,
        true,
        capability_has_configured_model(self),
        capability_configuration_reason(self),
        ["core", "provider-config", "model"],
        "core",
        ["turn/start", "session/compact"],
      )
    "text-generation" => {
      let available = capability_any_model_supports(self, "text")
      capability_json(
        name,
        true,
        available,
        capability_model_support_reason(self, available),
        ["core", "provider-config"],
        "runtime",
        ["turn/start"],
      )
    }
    "tools" => {
      let available = capability_any_model_supports(self, "tools")
      capability_json(
        name,
        true,
        available,
        capability_model_support_reason(self, available),
        ["core", "provider-config", "model"],
        "core",
        ["turn/start"],
      )
    }
    "vision" => {
      let available = capability_any_model_supports(self, "vision")
      capability_json(
        name,
        true,
        available,
        capability_model_support_reason(self, available),
        ["core", "provider-config", "model"],
        "runtime",
        ["turn/start"],
      )
    }
    "session-replay" =>
      capability_json(
        name,
        true,
        true,
        "",
        ["core", "session-store"],
        "core",
        ["session/load", "session/events"],
      )
    _ =>
      capability_json(
        name,
        false,
        false,
        "unknown_capability",
        ["core"],
        "core",
        [],
      )
  }
}

fn Server::capability_with_model(
  self : Server,
  capability : Json,
  name : String,
  provider_id : String,
  model_id : String,
) -> Json {
  if !capability_model_dependent(name) {
    return capability
  }
  let fields = match capability {
    Object(value) => value.copy()
    _ => Map([])
  }
  fields.set("scope", Json::string("model"))
  capability_append_source(fields, "model")
  match self.providers.get(provider_id) {
    None => {
      fields.set("available", Json::boolean(false))
      fields.set("reason", Json::string("provider_not_configured"))
    }
    Some(provider) =>
      match provider.find_model(model_id) {
        None => {
          fields.set("available", Json::boolean(false))
          fields.set("reason", Json::string("model_not_configured"))
        }
        Some(model) => {
          let inherited = match fields.get("available") {
            Some(True) => true
            _ => false
          }
          let available = capability_model_declared_support(
            name,
            model,
            inherited,
          )
          fields.set("available", Json::boolean(available))
          fields.set(
            "reason",
            Json::string(
              if available {
                ""
              } else {
                "model_capability_not_declared"
              },
            ),
          )
        }
      }
  }
  Json::object(fields)
}

fn capability_read_string(
  id : Json,
  params : Map[String, Json],
  field : String,
) -> (String?, Json?) {
  match params.get(field) {
    None => (None, None)
    Some(String(value)) if !value.trim().is_empty() => (Some(value), None)
    _ =>
      (
        None,
        Some(
          invalid_params_response(
            id,
            field,
            "expected a non-empty string",
            "invalid_params: " + field + " must be a non-empty string",
          ),
        ),
      )
  }
}

fn Server::capability_list_response(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
    for key, _value in params {
      if key != "cursor" && key != "limit" {
        return invalid_params_response(
          id,
          key,
          "unsupported field",
          "invalid_params: capabilities/list contains an unsupported field",
        )
      }
    }
    let start = match params.get("cursor") {
      None => 0
      Some(String(value)) =>
        match capability_parse_cursor(value) {
          Some(parsed) => parsed
          None =>
            return invalid_params_response(
              id,
              "cursor",
              "expected a non-negative decimal cursor",
              "invalid_params: cursor is invalid",
            )
        }
      Some(_) =>
        return invalid_params_response(
          id,
          "cursor",
          "expected a string",
          "invalid_params: cursor must be a string",
        )
    }
    let limit = match params.get("limit") {
      None => 64
      Some(Number(value, ..)) if value == value.to_int().to_double() => {
        let parsed = value.to_int()
        if parsed < 1 || parsed > 64 {
          return invalid_params_response(
            id,
            "limit",
            "expected an integer between 1 and 64",
            "invalid_params: limit is out of range",
          )
        }
        parsed
      }
      Some(_) =>
        return invalid_params_response(
          id,
          "limit",
          "expected an integer",
          "invalid_params: limit must be an integer",
        )
    }
    if start > capability_names.length() {
      return invalid_params_response(
        id,
        "cursor",
        "cursor is beyond the capability catalog",
        "invalid_params: cursor is out of range",
      )
    }
    let end = if start + limit > capability_names.length() {
      capability_names.length()
    } else {
      start + limit
    }
    let items : Array[Json] = []
    for index in start..<end {
      items.push(self.capability_list_entry(capability_names[index]))
    }
    let has_more = end < capability_names.length()
    let fields : Map[String, Json] = Map([])
    fields.set("capabilities", Json::array(items))
    fields.set("hasMore", Json::boolean(has_more))
    if has_more {
      fields.set("nextCursor", Json::string(end.to_string()))
    }
    return success_response(id, Json::object(fields))
}

async fn Server::capability_get_response(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
    for key, _value in params {
      if key != "name" && key != "sessionId" && key != "model" {
        return invalid_params_response(
          id,
          key,
          "unsupported field",
          "invalid_params: capabilities/get contains an unsupported field",
        )
      }
    }
    let (name, name_error) = capability_read_string(id, params, "name")
    match name_error {
      Some(error) => return error
      None => ()
    }
    let name = match name {
      Some(value) if capability_names.contains(value) => value
      Some(_) =>
        return invalid_params_response(
          id,
          "name",
          "unknown capability",
          "invalid_params: capability name is unknown",
        )
      None =>
        return invalid_params_response(
          id,
          "name",
          "field is required",
          "invalid_params: name is required",
        )
    }
    let (session_id, session_error) = capability_read_string(id, params, "sessionId")
    match session_error {
      Some(error) => return error
      None => ()
    }
    let mut session_tools_unavailable = false
    let session_model = match session_id {
      Some(value) =>
        match self.store.load_meta(value) {
          Some(meta) => {
            if name == "tools" &&
              !self.capability_session_has_tools(
                meta.tool_allowlist,
                meta.tool_denylist,
                meta.tool_sources,
              ) {
              session_tools_unavailable = true
            }
            Some((meta.provider_id, meta.model_id))
          }
          None =>
            return error_response(
              id,
              err_session_not_found,
              "session_not_found: session does not exist",
              make_object([("sessionId", Json::string(value))]),
            )
        }
      None => None
    }
    let explicit_model = capability_model_from_params(params)
    if params.contains("model") && explicit_model is None {
      return invalid_params_response(
        id,
        "model",
        "expected providerId and modelId",
        "invalid_params: model must contain non-empty providerId and modelId",
      )
    }
    let selected_model = match explicit_model {
      Some(value) => Some(value)
      None => session_model
    }
    let entry = self.capability_list_entry(name)
    let resolved = match selected_model {
      Some((provider_id, model_id)) =>
        self.capability_with_model(entry, name, provider_id, model_id)
      None =>
        match session_id {
          Some(_) => {
            let fields : Map[String, Json] = match entry {
              Object(value) => value.copy()
              _ => Map([])
            }
            fields.set("scope", Json::string("session"))
            Json::object(fields)
          }
          None => entry
        }
    }
    let resolved = match session_id {
      Some(_) => {
        let fields : Map[String, Json] = match resolved {
          Object(value) => value.copy()
          _ => Map([])
        }
        fields.set("scope", Json::string("session"))
        capability_append_source(fields, "session")
        capability_append_source(fields, "session-store")
        Json::object(fields)
      }
      None => resolved
    }
    let resolved = if name == "tools" && session_tools_unavailable {
      let fields : Map[String, Json] = match resolved {
        Object(value) => value.copy()
        _ => Map([])
      }
      fields.set("available", Json::boolean(false))
      fields.set("reason", Json::string("session_tool_policy"))
      Json::object(fields)
    } else {
      resolved
    }
    return success_response(
      id,
      make_object([("capability", resolved)]),
    )
}

fn capability_tool_name(spec : Json) -> String? {
  match spec {
    Object(map) =>
      match map.get("name") {
        Some(String(value)) if !value.trim().is_empty() => Some(value)
        _ => None
      }
    _ => None
  }
}

fn capability_denied_prefix_covers(
  prefix : String,
  denylist : Array[String],
) -> Bool {
  for pattern in denylist {
    if pattern == "*" {
      return true
    }
    if pattern.has_suffix("*") {
      let denied_prefix = pattern[:pattern.length() - 1].to_owned()
      if prefix.has_prefix(denied_prefix) {
        return true
      }
    }
  }
  false
}

fn capability_allow_pattern_possible(
  pattern : String,
  denylist : Array[String],
) -> Bool {
  if pattern.has_suffix("*") {
    let prefix = pattern[:pattern.length() - 1].to_owned()
    !capability_denied_prefix_covers(prefix, denylist)
  } else {
    @tools.tool_policy_allows(pattern, [pattern], denylist)
  }
}

fn capability_host_policy_has_candidate(
  allowlist : Array[String],
  denylist : Array[String],
) -> Bool {
  if denylist.contains("*") {
    return false
  }
  if allowlist.is_empty() {
    return true
  }
  for pattern in allowlist {
    if capability_allow_pattern_possible(pattern, denylist) {
      return true
    }
  }
  false
}

pub async fn Server::available_builtin_tool_names(self : Server) -> Array[String] {
  let names : Array[String] = []
  let include_skill = match self.agent_profile {
    Some(_) => false
    None => {
      let catalog = @skills.SkillCatalog::discover(
        self.workspace_root_path(),
        self.workspace_skills_dirs(),
      )
      !catalog.is_empty()
    }
  }
  for definition in @tools.builtin_tool_definitions() {
    if (definition.name == "Skill" && !include_skill) ||
      (definition.name == "image_generate" && !self.has_image_models()) {
      continue
    }
    names.push(definition.name)
  }
  names
}

fn Server::capability_mcp_tool_names(self : Server) -> Array[String] {
  let names : Array[String] = []
  for spec in self.mcp_tool_specs() {
    match capability_tool_name(spec) {
      Some(name) => names.push(name)
      None => ()
    }
  }
  names
}

async fn Server::capability_session_has_tools(
  self : Server,
  allowlist : Array[String],
  denylist : Array[String],
  sources : Array[String]?,
) -> Bool {
  if self.session_tool_source_enabled(sources, "builtin") {
    for name in self.available_builtin_tool_names() {
      if @tools.tool_policy_allows(name, allowlist, denylist) {
        return true
      }
    }
  }
  if self.session_tool_source_enabled(sources, "mcp") {
    for name in self.capability_mcp_tool_names() {
      if @tools.tool_policy_allows(name, allowlist, denylist) {
        return true
      }
    }
  }
  if self.session_tool_source_enabled(sources, "host") &&
    self.client_supports_plugin_tools() &&
    capability_host_policy_has_candidate(allowlist, denylist) {
    return true
  }
  false
}

async fn Server::handle_capability_api(
  self : Server,
  id : Json,
  method_name : String,
  params : Map[String, Json],
) -> Json? {
  if !self.client_capability_discovery {
    return Some(
      error_response(
        id,
        err_unsupported_capability,
        "unsupported_capability: capability discovery was not negotiated",
        make_object([("capability", Json::string("capabilityDiscovery"))]),
      ),
    )
  }
  if method_name == "capabilities/list" {
    return Some(self.capability_list_response(id, params))
  }
  if method_name == "capabilities/get" {
    return Some(self.capability_get_response(id, params))
  }
  None
}
