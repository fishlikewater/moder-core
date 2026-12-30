fn tool_json_string(map : Map[String, Json], key : String) -> String? {
  match map.get(key) {
    Some(String(value)) => Some(value)
    _ => None
  }
}

fn tool_json_int(map : Map[String, Json], key : String) -> Int? {
  match map.get(key) {
    Some(Number(value, ..)) => Some(value.to_int64().to_int())
    _ => None
  }
}

fn model_tool_spec(
  name : String,
  description : String,
  schema : Json,
) -> Json {
  make_obj([
    ("name", Json::string(name)),
    ("description", Json::string(description)),
    ("input_schema", schema),
  ])
}

fn builtin_tool_specs(server : @protocol.Server, include_skill : Bool) -> Array[Json] {
  let specs : Array[Json] = []
  for definition in @tools.builtin_tool_definitions() {
    if (definition.name == "Skill" && !include_skill) ||
      (definition.name == "image_generate" && !server.has_image_models()) {
      continue
    }
    specs.push(
      model_tool_spec(
        definition.name,
        definition.description,
        definition.input_schema,
      ),
    )
  }
  specs
}

fn host_tool_specs(host_tools : Array[Json]) -> Array[Json] {
  let specs : Array[Json] = []
  for tool in host_tools {
    match tool {
      Object(map) => {
        let name = match tool_json_string(map, "name") {
          Some(value) => value
          None => ""
        }
        if !name.is_empty() {
          let description = match tool_json_string(map, "description") {
            Some(value) => value
            None => ""
          }
          let schema = match map.get("inputSchema") {
            Some(value) => value
            None =>
              match map.get("input_schema") {
                Some(value) => value
                None => make_obj([("type", Json::string("object"))])
              }
          }
          specs.push(model_tool_spec(name, description, schema))
        }
      }
      _ => ()
    }
  }
  specs
}

fn find_host_tool(host_tools : Array[Json], name : String) -> Json? {
  let mut found : Json? = None
  let mut index = 0
  while found is None && index < host_tools.length() {
    match host_tools[index] {
      Object(map) =>
        match tool_json_string(map, "name") {
          Some(value) =>
            if value == name {
              found = Some(host_tools[index])
            }
          None => ()
        }
      _ => ()
    }
    index = index + 1
  }
  found
}

fn host_tool_string(tool : Json, key : String) -> String? {
  match tool {
    Object(map) => tool_json_string(map, key)
    _ => None
  }
}

fn host_tool_timeout(tool : Json) -> Int {
  match tool {
    Object(map) =>
      match tool_json_int(map, "timeoutMs") {
        Some(value) if value > 0 => value
        _ => 120000
      }
    _ => 120000
  }
}

fn host_tool_schema(tool : Json) -> Json? {
  match tool {
    Object(map) =>
      match map.get("inputSchema") {
        Some(value) => Some(value)
        None =>
          match map.get("input_schema") {
            Some(value) => Some(value)
            None => None
          }
      }
    _ => None
  }
}

fn parse_tool_arguments(arguments : String) -> Json {
  let trimmed = arguments.trim().to_owned()
  if trimmed.is_empty() {
    return make_obj([])
  }
  try @json.parse(trimmed) catch { _ => Json::null() }
}

fn public_tool_input(tool_name : String, input : Json) -> Json {
  if tool_name != "image_generate" {
    return input
  }
  match input {
    Object(fields) => {
      let copy = fields.copy()
      copy.remove("providerOptions")
      Json::object(copy)
    }
    _ => input
  }
}

fn json_error_object(code : String, message : String) -> Json {
  make_obj([
    ("code", Json::string(code)),
    ("message", Json::string(message)),
  ])
}

async fn emit_tool_progress(
  server : @protocol.Server,
  job : @protocol.TurnJob,
  call_id : String,
  tool_name : String,
  progress : Int,
  message : String,
) -> Unit {
  server.emit_event(
    job.session_id,
    job.session_generation,
    "tool/progress",
    make_obj([
      ("turnId", Json::string(job.turn_id)),
      ("callId", Json::string(call_id)),
      ("tool", Json::string(tool_name)),
      ("progress", Json::number(progress.to_double(), repr=progress.to_string())),
      ("message", Json::string(message)),
    ]),
  )
}

async fn finish_tool_event(
  server : @protocol.Server,
  job : @protocol.TurnJob,
  call_id : String,
  tool_name : String,
  ok : Bool,
  output : String,
  error_code : String?,
  error_message : String?,
  artifact_path : String?,
  started_ms : UInt64,
) -> Unit {
  emit_tool_progress(
    server,
    job,
    call_id,
    tool_name,
    100,
    if ok { "tool completed" } else { "tool failed" },
  )
  let now = @env.now()
  let duration_ms = if now >= started_ms {
    (now - started_ms).to_int()
  } else {
    0
  }
  let entries : Array[(String, Json)] = [
    ("turnId", Json::string(job.turn_id)),
    ("callId", Json::string(call_id)),
    ("tool", Json::string(tool_name)),
    ("ok", Json::boolean(ok)),
    ("output", Json::string(output)),
    ("durationMs", @protocol.json_int(duration_ms)),
  ]
  if !ok {
    let code = match error_code {
      Some(value) => value
      None => "tool_failed"
    }
    let message = match error_message {
      Some(value) => value
      None => "tool execution failed"
    }
    entries.push(("error", json_error_object(code, message)))
  }
  match artifact_path {
    Some(value) =>
      if !value.is_empty() {
        entries.push(("artifactPath", Json::string(value)))
      }
    None => ()
  }
  server.emit_event(
    job.session_id,
    job.session_generation,
    "tool/completed",
    make_obj(entries),
  )
}

async fn finish_tool_after_hooks(
  server : @protocol.Server,
  job : @protocol.TurnJob,
  call_id : String,
  tool_name : String,
  input : Json,
  ok : Bool,
  output : String,
  error_code : String?,
  error_message : String?,
  artifact_path : String?,
  started_ms : UInt64,
  is_cancelled : () -> Bool,
) -> Unit {
  let error_text = match error_message {
    Some(value) => value
    None => ""
  }
  let post = server.run_post_tool_hook(
    job.session_id,
    job.session_generation,
    job.turn_id,
    tool_name,
    call_id,
    input,
    ok,
    output,
    error_text,
    job.mode,
    is_cancelled,
  )
  let mut final_output = output
  if post.contexts.length() > 0 {
    let builder = StringBuilder()
    builder.write_string(final_output)
    for context in post.contexts {
      if !builder.is_empty() {
        builder.write_string("\n\n")
      }
      builder.write_string("Hook context:\n")
      builder.write_string(context)
    }
    final_output = builder.to_string()
  }
  finish_tool_event(
    server,
    job,
    call_id,
    tool_name,
    ok,
    final_output,
    error_code,
    error_message,
    artifact_path,
    started_ms,
  )
}

fn parse_host_tool_result(
  result : Json,
) -> (Bool, String, String?, String?, String?) {
  match result {
    Object(map) => {
      let ok = match map.get("ok") {
        Some(True) => true
        _ => false
      }
      let output = match tool_json_string(map, "output") {
        Some(value) => value
        None => ""
      }
      let artifact_path = tool_json_string(map, "artifactPath")
      if ok {
        (true, output, None, None, artifact_path)
      } else {
        let mut code : String? = None
        let mut message : String? = None
        match map.get("error") {
          Some(Object(error_map)) => {
            code = tool_json_string(error_map, "code")
            message = tool_json_string(error_map, "message")
          }
          Some(String(value)) => {
            message = Some(value)
          }
          _ => ()
        }
        (false, output, code, message, artifact_path)
      }
    }
    String(value) => (true, value, None, None, None)
    _ => (
      false,
      "",
      Some("host_tool_failed"),
      Some("host tool returned malformed result"),
      None,
    )
  }
}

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

pub fn filter_tool_specs_by_policy(
  specs : Array[Json],
  allowlist : Array[String],
  denylist : Array[String],
) -> Array[Json] {
  let filtered : Array[Json] = []
  for spec in specs {
    match spec {
      Object(map) =>
        match tool_json_string(map, "name") {
          Some(name) =>
            if tool_policy_allows(name, allowlist, denylist) {
              filtered.push(spec)
            }
          None => ()
        }
      _ => ()
    }
  }
  filtered
}

async fn active_skill_allows(
  server : @protocol.Server,
  job : @protocol.TurnJob,
  tool_name : String,
) -> Bool {
  if tool_name == "Skill" {
    return true
  }
  let events = server.events(job.session_id)
  let mut skill_name = ""
  let mut call_id = ""
  let mut index = events.length() - 1
  while index >= 0 && skill_name.is_empty() {
    let event = events[index]
    if event.method_name == "tool/completed" {
      match event.data {
        Object(map) => {
          let tool = match tool_json_string(map, "tool") {
            Some(value) => value
            None => ""
          }
          let ok = match map.get("ok") {
            Some(True) => true
            _ => false
          }
          if tool == "Skill" && ok {
            call_id = match tool_json_string(map, "callId") {
              Some(value) => value
              None => ""
            }
          }
        }
        _ => ()
      }
    }
    if !call_id.is_empty() && event.method_name == "tool/started" {
      match event.data {
        Object(map) => {
          let started_call = match tool_json_string(map, "callId") {
            Some(value) => value
            None => ""
          }
          if started_call == call_id {
            match map.get("input") {
              Some(Object(input)) =>
                match tool_json_string(input, "skill") {
                  Some(value) => skill_name = value
                  None => ()
                }
              _ => ()
            }
          }
        }
        _ => ()
      }
    }
    index = index - 1
  }
  if skill_name.is_empty() {
    return true
  }
  let catalog = @skills.SkillCatalog::discover(
    server.workspace_root_path(),
    server.workspace_skills_dirs(),
  )
  match catalog.find(skill_name) {
    Some(skill) if skill.allowed_tools.length() > 0 =>
      tool_policy_allows(tool_name, skill.allowed_tools, [])
    _ => true
  }
}

fn filter_ambiguous_tool_specs(specs : Array[Json]) -> Array[Json] {
  let counts : Map[String, Int] = Map([])
  for spec in specs {
    match spec {
      Object(map) =>
        match tool_json_string(map, "name") {
          Some(name) =>
            match counts.get(name) {
              Some(count) => counts.set(name, count + 1)
              None => counts.set(name, 1)
            }
          None => ()
        }
      _ => ()
    }
  }
  let filtered : Array[Json] = []
  for spec in specs {
    match spec {
      Object(map) =>
        match tool_json_string(map, "name") {
          Some(name) =>
            if counts.get(name) == Some(1) {
              filtered.push(spec)
            }
          None => ()
        }
      _ => ()
    }
  }
  filtered
}

async fn handle_mcp_tool_call(
  server : @protocol.Server,
  job : @protocol.TurnJob,
  call_id : String,
  tool_name : String,
  input : Json,
  started_ms : UInt64,
  is_cancelled : () -> Bool,
) -> Unit {
  let result = server.call_mcp_tool(
    tool_name,
    input,
    0,
    is_cancelled,
  )
  finish_tool_after_hooks(
    server,
    job,
    call_id,
    tool_name,
    input,
    result.ok,
    result.output,
    result.error_code,
    result.error_message,
    None,
    started_ms,
    is_cancelled,
  )
}

pub async fn execute_tool_call(
  server : @protocol.Server,
  job : @protocol.TurnJob,
  call : @model.ModelToolCall,
  host_tools : Array[Json],
  is_cancelled : () -> Bool,
) -> Unit {
  let call_id = call.id
  let tool_name = call.name
  let input = parse_tool_arguments(call.arguments)
  let public_input = public_tool_input(tool_name, input)
  let builtin_definition = if tool_name == "image_generate" && !server.has_image_models() {
    None
  } else {
    @tools.find_builtin_definition(tool_name)
  }
  let builtin_enabled = server.session_tool_source_enabled(job.tool_sources, "builtin")
  let builtin_def = if builtin_enabled { builtin_definition } else { None }
  let mcp_definition = server.mcp_has_tool(tool_name)
  let mcp_enabled = server.session_tool_source_enabled(job.tool_sources, "mcp")
  let mcp_tool = mcp_enabled && mcp_definition
  let host_tool = if server.session_tool_source_enabled(job.tool_sources, "host") {
    find_host_tool(host_tools, tool_name)
  } else {
    None
  }
  let registered_source_count = (if builtin_def is Some(_) { 1 } else { 0 }) +
    (if mcp_tool { 1 } else { 0 }) +
    (if host_tool is Some(_) { 1 } else { 0 })
  let source = match builtin_def {
    Some(_) => "builtin"
    None =>
      if mcp_tool {
        "mcp"
      } else {
        match host_tool {
          Some(tool) =>
            match host_tool_string(tool, "source") {
              Some(value) =>
                if value == "plugin" || value == "bridge" || value == "subagent" {
                  value
                } else {
                  "bridge"
                }
              None => "bridge"
            }
          None => "bridge"
        }
      }
  }
  let started_ms = @env.now()
  if !server.reserve_run_budget(job.session_id, "tool") {
    finish_tool_event(
      server, job, call_id, tool_name, false, "",
      Some("budget_exhausted"), Some("运行预算已耗尽，未执行工具。"), None, started_ms,
    )
    return
  }
  server.emit_event(
    job.session_id,
    job.session_generation,
    "tool/started",
    make_obj([
      ("turnId", Json::string(job.turn_id)),
      ("callId", Json::string(call_id)),
      ("tool", Json::string(tool_name)),
      ("source", Json::string(source)),
      ("input", public_input),
    ]),
  )
  emit_tool_progress(server, job, call_id, tool_name, 0, "tool started")
  if !tool_policy_allows(tool_name, job.tool_allowlist, job.tool_denylist) {
    finish_tool_event(
      server,
      job,
      call_id,
      tool_name,
      false,
      "",
      Some("permission_denied"),
      Some("tool is not allowed by session toolPolicy"),
      None,
      started_ms,
    )
    return
  }
  if !active_skill_allows(server, job, tool_name) {
    finish_tool_event(
      server,
      job,
      call_id,
      tool_name,
      false,
      "",
      Some("permission_denied"),
      Some("tool is not allowed by the active Skill"),
      None,
      started_ms,
    )
    return
  }
  if registered_source_count > 1 ||
    (builtin_definition is Some(_) && !builtin_enabled) ||
    (mcp_definition && !mcp_enabled) {
    finish_tool_event(
      server,
      job,
      call_id,
      tool_name,
      false,
      "",
      Some("permission_denied"),
      Some("tool source is disabled or ambiguous under agentProfile"),
      None,
      started_ms,
    )
    return
  }
  if builtin_def is None && !mcp_tool && host_tool is None {
    finish_tool_event(
      server,
      job,
      call_id,
      tool_name,
      false,
      "",
      Some("unsupported_tool"),
      Some("unknown tool " + tool_name),
      None,
      started_ms,
    )
    return
  }
  if is_cancelled() {
    finish_tool_event(
      server,
      job,
      call_id,
      tool_name,
      false,
      "",
      Some("cancelled"),
      Some("turn cancelled"),
      None,
      started_ms,
    )
    return
  }
  let schema_opt : Json? = match builtin_def {
    Some(definition) => Some(definition.input_schema)
    None =>
      if mcp_tool {
        server.mcp_tool_schema(tool_name)
      } else {
        match host_tool {
          Some(tool) => host_tool_schema(tool)
          None => None
        }
      }
  }
  match schema_opt {
    Some(schema) =>
      match @tools.validate_tool_input(schema, input) {
        Some(error) => {
          finish_tool_event(
            server,
            job,
            call_id,
            tool_name,
            false,
            "",
            Some("invalid_params"),
            Some(error),
            None,
            started_ms,
          )
          return
        }
        None => ()
      }
    None => ()
  }
  let pre_hook = server.run_pre_tool_hook(
    job.session_id,
    job.session_generation,
    job.turn_id,
    tool_name,
    call_id,
    public_input,
    job.mode,
    is_cancelled,
  )
  if pre_hook.blocked {
    let reason = if pre_hook.reason.is_empty() {
      "blocked by hook"
    } else {
      pre_hook.reason
    }
    finish_tool_event(
      server,
      job,
      call_id,
      tool_name,
      false,
      "",
      Some("hook_blocked"),
      Some(reason),
      None,
      started_ms,
    )
    return
  }
  let workspace_root = server.workspace_root()
  let decision = @permissions.evaluate_tool_with_execution_policy(
    job.mode,
    tool_name,
    public_input,
    workspace_root,
    server.execution_policy(),
  )
  let mut allowed = false
  let mut denial_code = "permission_denied"
  let mut denial_message = "permission denied"
  match decision {
    @permissions.PermissionDecision::Allow => {
      allowed = true
    }
    @permissions.PermissionDecision::Deny(reason) => {
      denial_code = if reason.has_prefix("sandbox_unavailable: ") {
        "sandbox_unavailable"
      } else if reason.has_prefix("sandbox_policy_unsupported: ") {
        "sandbox_policy_unsupported"
      } else {
        "permission_denied"
      }
      denial_message = reason
    }
    @permissions.PermissionDecision::Ask(reason) => {
      if !server.is_custom_agent() &&
        server.is_allow_always(job.session_id, tool_name) {
        allowed = true
      } else if !server.client_supports_host_interactions() {
        denial_code = "permission_denied"
        denial_message = "host interactions not enabled"
      } else {
        server.emit_event(
          job.session_id,
          job.session_generation,
          "interaction/requested",
          make_obj([
            ("turnId", Json::string(job.turn_id)),
            ("callId", Json::string(call_id)),
            ("tool", Json::string(tool_name)),
            ("input", public_input),
            ("reason", Json::string(reason)),
          ]),
        )
        let payload = make_obj([
          ("tool", Json::string(tool_name)),
          ("callId", Json::string(call_id)),
          ("input", public_input),
          ("reason", Json::string(reason)),
        ])
        let interaction = server.call_host_interaction(
          job.session_id,
          job.turn_id,
          "permission",
          payload,
          300000,
          is_cancelled,
        )
        let response_decision = match interaction {
          Object(map) =>
            match tool_json_string(map, "decision") {
              Some(value) => value
              None => "deny"
            }
          _ => "deny"
        }
        server.emit_event(
          job.session_id,
          job.session_generation,
          "interaction/resolved",
          make_obj([
            ("turnId", Json::string(job.turn_id)),
            ("callId", Json::string(call_id)),
            ("tool", Json::string(tool_name)),
            ("decision", Json::string(response_decision)),
          ]),
        )
        if !server.is_custom_agent() && response_decision == "allow_always" {
          server.remember_allow_always(job.session_id, tool_name)
          allowed = true
        } else if response_decision == "allow" {
          allowed = true
        } else if response_decision == "cancelled" {
          denial_code = "cancelled"
          denial_message = "interaction cancelled"
        } else {
          denial_code = "permission_denied"
          denial_message = "user denied permission"
        }
      }
    }
  }
  if !allowed {
    finish_tool_event(
      server,
      job,
      call_id,
      tool_name,
      false,
      "",
      Some(denial_code),
      Some(denial_message),
      None,
      started_ms,
    )
    return
  }
  if is_cancelled() {
    finish_tool_event(
      server,
      job,
      call_id,
      tool_name,
      false,
      "",
      Some("cancelled"),
      Some("turn cancelled"),
      None,
      started_ms,
    )
    return
  }
  let mut background_command : String? = None
  let mut background_timeout_ms = 120000
  if tool_name == "shell" && builtin_def is Some(_) {
    match input {
      Object(map) =>
        match map.get("background") {
          Some(True) => {
            match tool_json_string(map, "command") {
              Some(command) => background_command = Some(command)
              None => ()
            }
            match tool_json_int(map, "timeoutMs") {
              Some(value) if value > 0 => background_timeout_ms = value
              _ => ()
            }
          }
          _ => ()
        }
      _ => ()
    }
  }
  match background_command {
    Some(command) => {
      match server.start_background_shell(
        job.session_id,
        job.session_generation,
        job.turn_id,
        command,
        timeout_ms=background_timeout_ms,
      ) {
        (Some(message), None) =>
          finish_tool_after_hooks(
            server,
            job,
            call_id,
            tool_name,
            public_input,
            true,
            message,
            None,
            None,
            None,
            started_ms,
            is_cancelled,
          )
        (_, Some(message)) =>
          {
            let code = if message.has_prefix("sandbox_unavailable: ") {
              "sandbox_unavailable"
            } else if message.has_prefix("sandbox_policy_unsupported: ") {
              "sandbox_policy_unsupported"
            } else {
              "background_failed"
            }
            finish_tool_after_hooks(
              server,
              job,
              call_id,
              tool_name,
              public_input,
              false,
              "",
              Some(code),
              Some(message),
              None,
              started_ms,
              is_cancelled,
            )
          }
        _ =>
          finish_tool_after_hooks(
            server,
            job,
            call_id,
            tool_name,
            public_input,
            false,
            "",
            Some("background_failed"),
            Some("failed to start background shell"),
            None,
            started_ms,
            is_cancelled,
          )
      }
      return
    }
    None => ()
  }
  if tool_name == "task" && builtin_def is Some(_) {
    handle_subagent_task(server, job, call_id, input, started_ms, is_cancelled)
    return
  }
  if tool_name == "image_generate" && builtin_def is Some(_) {
    handle_image_generate(server, job, call_id, input, started_ms, is_cancelled)
    return
  }
  match builtin_def {
    Some(_) => {
      let ctx : @tools.ToolContext = {
        session_id: job.session_id,
        turn_id: job.turn_id,
        call_id: call_id,
        workspace_root: workspace_root,
        session_dir: server.session_directory(job.session_id),
        skills_dirs: server.workspace_skills_dirs(),
        execution_policy: server.execution_policy(),
      }
      let result = try {
        @tools.execute_builtin(ctx, tool_name, input, is_cancelled)
      } catch {
        _ =>
          @tools.ToolResult::failure(
            "tool_failed",
            "tool execution failed",
          )
      }
      if tool_name == "todo_write" && result.ok {
        server.emit_event(
          job.session_id,
          job.session_generation,
          "todo/updated",
          make_obj([
            ("turnId", Json::string(job.turn_id)),
            ("callId", Json::string(call_id)),
            ("todos", match input {
              Object(map) => match map.get("todos") {
                Some(value) => value
                None => Json::array([])
              }
              _ => Json::array([])
            }),
          ]),
        )
      }
      finish_tool_after_hooks(
        server,
        job,
        call_id,
        tool_name,
        public_input,
        result.ok,
        result.output,
        result.error_code,
        result.error_message,
        result.artifact_path,
        started_ms,
        is_cancelled,
      )
    }
    None =>
      if mcp_tool {
        handle_mcp_tool_call(
          server,
          job,
          call_id,
          tool_name,
          input,
          started_ms,
          is_cancelled,
        )
      } else {
        match host_tool {
          Some(tool) => {
            let timeout_ms = host_tool_timeout(tool)
            let raw_result = server.call_host_tool_invoke(
              job.session_id,
              job.turn_id,
              call_id,
              tool_name,
              input,
              timeout_ms,
              is_cancelled,
            )
            let (ok, output, error_code, error_message, artifact_path) = parse_host_tool_result(
              raw_result,
            )
            finish_tool_after_hooks(
              server,
              job,
              call_id,
              tool_name,
              public_input,
              ok,
              output,
              error_code,
              error_message,
              artifact_path,
              started_ms,
              is_cancelled,
            )
          }
          None => ()
        }
      }
  }
}
