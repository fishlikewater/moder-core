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

priv enum SelectedToolOrigin {
  OriginBuiltin(@tools.ToolDefinition)
  OriginMcp
  OriginHost(Json)
}

priv struct SelectedTool {
  name : String
  schema : Json?
  provider_spec : Json
  origin : SelectedToolOrigin
}

priv struct TurnToolSnapshot {
  tools : Array[SelectedTool]
  available_builtin_names : Array[String]
  available_mcp_names : Array[String]
  builtin_source_enabled : Bool
}

fn selected_builtin_tool(definition : @tools.ToolDefinition) -> SelectedTool {
  {
    name: definition.name,
    schema: Some(definition.input_schema),
    provider_spec: model_tool_spec(
      definition.name,
      definition.description,
      definition.input_schema,
    ),
    origin: OriginBuiltin(definition),
  }
}

fn selected_mcp_tool(spec : Json) -> SelectedTool? {
  let name = match host_tool_string(spec, "name") {
    Some(value) => value
    None => ""
  }
  if name.is_empty() {
    return None
  }
  let description = match host_tool_string(spec, "description") {
    Some(value) => value
    None => ""
  }
  let schema = match host_tool_schema(spec) {
    Some(value) => value
    None => make_obj([("type", Json::string("object"))])
  }
  Some({
    name: name,
    schema: Some(schema),
    provider_spec: model_tool_spec(name, description, schema),
    origin: OriginMcp,
  })
}

fn selected_host_tool(raw_tool : Json) -> SelectedTool? {
  let name = match host_tool_string(raw_tool, "name") {
    Some(value) => value
    None => ""
  }
  if name.is_empty() {
    return None
  }
  let description = match host_tool_string(raw_tool, "description") {
    Some(value) => value
    None => ""
  }
  let schema = host_tool_schema(raw_tool)
  let provider_schema = match schema {
    Some(value) => value
    None => make_obj([("type", Json::string("object"))])
  }
  Some({
    name: name,
    schema: schema,
    provider_spec: model_tool_spec(name, description, provider_schema),
    origin: OriginHost(raw_tool),
  })
}

async fn build_turn_tool_snapshot(
  server : @protocol.Server,
  job : @protocol.TurnJob,
  host_tools : Array[Json],
) -> TurnToolSnapshot {
  let available_builtin_names = server.available_builtin_tool_names()
  let mcp_specs = server.mcp_tool_specs()
  let available_mcp_names : Array[String] = []
  for spec in mcp_specs {
    match host_tool_string(spec, "name") {
      Some(name) =>
        if !name.is_empty() {
          available_mcp_names.push(name)
        }
      None => ()
    }
  }
  let builtin_enabled = server.session_tool_source_enabled(
    job.tool_sources,
    "builtin",
  )
  let mcp_enabled = server.session_tool_source_enabled(job.tool_sources, "mcp")
  let host_enabled = server.session_tool_source_enabled(job.tool_sources, "host")
  let tools : Array[SelectedTool] = []
  let seen : Map[String, Bool] = Map([])
  if builtin_enabled {
    for definition in @tools.builtin_tool_definitions() {
      if available_builtin_names.contains(definition.name) &&
        !seen.contains(definition.name) {
        seen.set(definition.name, true)
        tools.push(selected_builtin_tool(definition))
      }
    }
  }
  if mcp_enabled {
    for spec in mcp_specs {
      match selected_mcp_tool(spec) {
        Some(tool) =>
          if !seen.contains(tool.name) {
            seen.set(tool.name, true)
            tools.push(tool)
          }
        None => ()
      }
    }
  }
  if host_enabled {
    for raw_tool in host_tools {
      match selected_host_tool(raw_tool) {
        Some(tool) =>
          if !seen.contains(tool.name) {
            seen.set(tool.name, true)
            tools.push(tool)
          }
        None => ()
      }
    }
  }
  {
    tools: tools,
    available_builtin_names: available_builtin_names,
    available_mcp_names: available_mcp_names,
    builtin_source_enabled: builtin_enabled,
  }
}

fn snapshot_tool_specs(snapshot : TurnToolSnapshot) -> Array[Json] {
  let specs : Array[Json] = []
  for tool in snapshot.tools {
    specs.push(tool.provider_spec)
  }
  canonical_tool_specs(specs)
}

fn find_selected_tool(
  snapshot : TurnToolSnapshot,
  tool_name : String,
) -> SelectedTool? {
  let mut found : SelectedTool? = None
  let mut index = 0
  while found is None && index < snapshot.tools.length() {
    if snapshot.tools[index].name == tool_name {
      found = Some(snapshot.tools[index])
    }
    index = index + 1
  }
  found
}

fn selected_tool_source(tool : SelectedTool) -> String {
  match tool.origin {
    OriginBuiltin(_) => "builtin"
    OriginMcp => "mcp"
    OriginHost(raw_tool) =>
      match host_tool_string(raw_tool, "source") {
        Some(value) =>
          if value == "plugin" || value == "bridge" || value == "subagent" {
            value
          } else {
            "bridge"
          }
        None => "bridge"
      }
  }
}

fn selected_tool_is_builtin(tool : SelectedTool?) -> Bool {
  match tool {
    Some(value) =>
      match value.origin {
        OriginBuiltin(_) => true
        _ => false
      }
    None => false
  }
}

fn selected_tool_is_parallel_read(tool : SelectedTool) -> Bool {
  match tool.origin {
    OriginBuiltin(definition) =>
      definition.source == "builtin" && definition.category == "read"
    _ => false
  }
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

pub fn tool_policy_allows(
  name : String,
  allowlist : Array[String],
  denylist : Array[String],
) -> Bool {
  @tools.tool_policy_allows(name, allowlist, denylist)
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

async fn execute_selected_tool_call(
  server : @protocol.Server,
  job : @protocol.TurnJob,
  call : @model.ModelToolCall,
  selected_tool : SelectedTool?,
  snapshot : TurnToolSnapshot,
  is_cancelled : () -> Bool,
) -> Unit {
  let call_id = call.id
  let tool_name = match selected_tool {
    Some(tool) => tool.name
    None => call.name
  }
  let input = parse_tool_arguments(call.arguments)
  let public_input = public_tool_input(tool_name, input)
  let source = match selected_tool {
    Some(tool) => selected_tool_source(tool)
    None => "bridge"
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
  if selected_tool is None {
    let has_disabled_registration = snapshot.available_builtin_names.contains(tool_name) ||
      snapshot.available_mcp_names.contains(tool_name)
    if has_disabled_registration {
      finish_tool_event(
        server,
        job,
        call_id,
        tool_name,
        false,
        "",
        Some("permission_denied"),
        Some("tool source is disabled under agentProfile"),
        None,
        started_ms,
      )
    } else {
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
    }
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
  let schema_opt : Json? = match selected_tool {
    Some(tool) => tool.schema
    None => None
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
  if tool_name == "shell" && selected_tool_is_builtin(selected_tool) {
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
  if tool_name == "task" && selected_tool_is_builtin(selected_tool) {
    handle_subagent_task(server, job, call_id, input, started_ms, is_cancelled)
    return
  }
  if tool_name == "image_generate" && selected_tool_is_builtin(selected_tool) {
    handle_image_generate(server, job, call_id, input, started_ms, is_cancelled)
    return
  }
  match selected_tool {
    Some(tool) =>
      match tool.origin {
        OriginBuiltin(_) => {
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
        OriginMcp =>
          handle_mcp_tool_call(
            server,
            job,
            call_id,
            tool_name,
            input,
            started_ms,
            is_cancelled,
          )
        OriginHost(raw_tool) => {
          let timeout_ms = host_tool_timeout(raw_tool)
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
      }
    None => ()
  }
}

pub async fn execute_tool_call(
  server : @protocol.Server,
  job : @protocol.TurnJob,
  call : @model.ModelToolCall,
  host_tools : Array[Json],
  is_cancelled : () -> Bool,
) -> Unit {
  let snapshot = build_turn_tool_snapshot(server, job, host_tools)
  let selected_tool = find_selected_tool(snapshot, call.name)
  execute_selected_tool_call(
    server,
    job,
    call,
    selected_tool,
    snapshot,
    is_cancelled,
  )
}
