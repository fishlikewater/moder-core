fn pst_block_index(plan : @context.PromptPlan, id : String) -> Int {
  let ids = plan.block_ids()
  let mut index = 0
  while index < ids.length() {
    if ids[index] == id {
      return index
    }
    index += 1
  }
  -1
}

fn pst_field(value : Json, key : String) -> Json {
  match value {
    Object(map) =>
      match map.get(key) {
        Some(field) => field
        None => abort("missing JSON field: " + key)
      }
    _ => abort("expected JSON object while reading field: " + key)
  }
}

test "turn prompt plan keeps dynamic host text last and override effective" {
  let custom = @agent.build_turn_prompt_plan(
    true,
    "PROFILE_PROMPT",
    "TURN_OVERRIDE",
    "HOST_DYNAMIC",
    "WORKSPACE_RULE",
    "SKILLS_CATALOG",
  )
  assert_eq(
    custom.block_ids().join(",").to_string(),
    "host.system_prompt,invariant.safety,invariant.trust,host.context",
  )
  let custom_text = custom.render()
  assert_true(custom_text.has_prefix("TURN_OVERRIDE"))
  assert_true(custom_text.contains("General safety constraints"))
  assert_true(custom_text.contains("Instruction priority and trust boundaries"))
  assert_true(custom_text.has_suffix("HOST_DYNAMIC"))
  assert_eq(custom_text.contains("PROFILE_PROMPT"), false)
  assert_eq(custom_text.contains("WORKSPACE_RULE"), false)
  assert_eq(custom_text.contains("SKILLS_CATALOG"), false)

  let default_plan = @agent.build_turn_prompt_plan(
    false,
    "",
    "",
    "HOST_DYNAMIC",
    "WORKSPACE_RULE",
    "SKILLS_CATALOG",
  )
  let ids = default_plan.block_ids()
  assert_eq(ids[0], "core.identity")
  let core_index = pst_block_index(default_plan, "core.identity")
  let invariant_index = pst_block_index(default_plan, "invariant.safety")
  let workspace_index = pst_block_index(default_plan, "workspace.instructions")
  let skills_index = pst_block_index(default_plan, "skills.catalog")
  let host_index = pst_block_index(default_plan, "host.context")
  assert_true(core_index >= 0 && core_index < invariant_index)
  assert_true(invariant_index < workspace_index)
  assert_true(workspace_index < skills_index)
  assert_true(skills_index < host_index)
  assert_eq(host_index, ids.length() - 1)
  let default_text = default_plan.render()
  assert_true(default_text.has_prefix("You are Moder"))
  assert_true(default_text.contains("Workspace instructions:\nWORKSPACE_RULE"))
  assert_true(default_text.contains("Skills catalog:\nSKILLS_CATALOG"))
  assert_true(default_text.has_suffix("HOST_DYNAMIC"))
  assert_true(default_text.contains("General safety constraints"))
}

test "prompt snapshot reports only changed partition reasons" {
  let plan = @agent.build_turn_prompt_plan(
    true,
    "PROFILE_PROMPT",
    "",
    "HOST_DYNAMIC",
    "",
    "",
  )
  let tools : Array[Json] = []
  let first = @agent.build_prompt_snapshot(
    plan,
    tools,
    "openai-compatible",
    Some("auto"),
    None,
  )
  let same = @agent.build_prompt_snapshot(
    plan,
    tools,
    "openai-compatible",
    Some("auto"),
    Some(first),
  )
  match pst_field(same, "changeReasons") {
    Array(items) => assert_eq(items.length(), 0)
    _ => abort("changeReasons must be an array")
  }
  let changed = @agent.build_turn_prompt_plan(
    true,
    "PROFILE_PROMPT",
    "NEW_OVERRIDE",
    "HOST_DYNAMIC",
    "",
    "",
  )
  let next = @agent.build_prompt_snapshot(
    changed,
    tools,
    "openai-compatible",
    Some("auto"),
    Some(first),
  )
  match pst_field(next, "changeReasons") {
    Array(items) => {
      assert_eq(items.length(), 1)
      assert_eq(items[0].stringify(), Json::string("core").stringify())
    }
    _ => abort("changeReasons must be an array")
  }
}

fn pst_cache_snapshot(
  kind : String,
  model_id : String,
  request_options : Json?,
  capabilities : Array[String],
) -> Json? {
  let config : @model.ProviderConfig = {
    id: "p_cache",
    kind,
    base_url: "http://127.0.0.1:1/v1",
    api_key: "sk-test",
    models: [
      {
        id: model_id,
        context_window: 8192,
        max_output: 512,
        capabilities,
        token_counter: "generic-v1",
        token_counter_explicit: false,
      },
    ],
    headers: Map([]),
  }
  let prepared = config.compile_agent_request(model_id, [], request_options)
  let plan = @agent.build_turn_prompt_plan(true, "PROFILE", "", "", "", "")
  @agent.build_prepared_prompt_snapshot(
    plan,
    [],
    kind,
    request_options,
    prepared,
    None,
  )
}

test "pre-wire cache rejection keeps a truthful snapshot only for valid options" {
  let auto = pst_cache_snapshot(
    "anthropic",
    "m_anthropic",
    Some(Json::object({ "promptCache": Json::string("auto") })),
    ["text", "tools", "promptCache"],
  )
  guard auto is Some(snapshot) else { abort("Anthropic auto rejection must keep cache diagnostics") }
  let cache = pst_field(snapshot, "cache")
  assert_eq(pst_field(cache, "providerKind").stringify(), Json::string("anthropic").stringify())
  assert_eq(pst_field(cache, "optionSupported").stringify(), Json::boolean(false).stringify())
  assert_eq(pst_field(cache, "requested").stringify(), Json::string("auto").stringify())
  assert_eq(pst_field(cache, "wire").stringify(), Json::string("none").stringify())
  assert_eq(pst_field(cache, "key").stringify(), Json::string("").stringify())

  let disabled = pst_cache_snapshot(
    "anthropic",
    "m_anthropic",
    Some(Json::object({ "promptCache": Json::string("disabled") })),
    ["text", "tools", "promptCache"],
  )
  guard disabled is Some(snapshot_disabled) else { abort("Anthropic disabled rejection must keep cache diagnostics") }
  assert_eq(
    pst_field(pst_field(snapshot_disabled, "cache"), "requested").stringify(),
    Json::string("disabled").stringify(),
  )

  let invalid = pst_cache_snapshot(
    "anthropic",
    "m_anthropic",
    Some(Json::object({ "promptCache": Json::string("always") })),
    ["text", "tools", "promptCache"],
  )
  assert_eq(invalid, None)

  let invalid_null = pst_cache_snapshot(
    "anthropic",
    "m_anthropic",
    Some(Json::object({ "promptCache": Json::null() })),
    ["text", "tools", "promptCache"],
  )
  assert_eq(invalid_null, None)

  let capability_rejected = pst_cache_snapshot(
    "openai-compatible",
    "m_chat",
    Some(Json::object({ "promptCache": Json::string("auto") })),
    ["text", "tools"],
  )
  assert_eq(capability_rejected, None)

  let accepted = pst_cache_snapshot(
    "openai-compatible",
    "m_chat",
    Some(Json::object({ "promptCache": Json::string("auto") })),
    ["text", "tools", "promptCache"],
  )
  guard accepted is Some(snapshot_accepted) else { abort("supported cache option must keep snapshot") }
  assert_eq(
    pst_field(pst_field(snapshot_accepted, "cache"), "wire").stringify(),
    Json::string("prompt-cache-key").stringify(),
  )
}

async test "zero usage reports keep prompt plan diagnostics" {
  let root = @fs.tmpdir(prefix="moder-prompt-plan-zero-usage-")
  let server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    root,
    true,
  )
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch {
        _ => ()
      }
    })
  }
  let plan = Json::object({ "version": Json::number(1.0) })
  let with_plan = @agent.turn_usage_payload(
    server,
    "missing_prewire_session",
    "turn_prewire",
    @agent.TurnUsageReport::{
      turn_usage: @session.Usage::zero(),
      usage_complete: true,
      current_context: None,
      provider_telemetry: [],
      prompt_plan: Some(plan),
    },
  )
  guard with_plan is Some(payload) else { abort("zero usage must keep prompt plan diagnostics") }
  assert_eq(pst_field(payload, "usageComplete"), Json::boolean(true))
  assert_eq(pst_field(payload, "promptPlan"), plan)
  assert_eq(
    @agent.turn_usage_payload(
      server,
      "missing_prewire_session",
      "turn_empty",
      @agent.TurnUsageReport::{
        turn_usage: @session.Usage::zero(),
        usage_complete: true,
        current_context: None,
        provider_telemetry: [],
        prompt_plan: None,
      },
    ),
    None,
  )
}
