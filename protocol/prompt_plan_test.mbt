fn pp_plan(workspace_text : String) -> @context.PromptPlan {
  let plan = @context.PromptPlan::new()
  plan.push(@context.PromptBlock::new(
    "core.test",
    @context.PromptLayer::Core,
    "",
    "CORE_PROMPT",
  ))
  plan.push(@context.PromptBlock::new(
    "invariant.safety",
    @context.PromptLayer::Invariant,
    "",
    "SAFETY_INVARIANT",
  ))
  plan.push(@context.workspace_instructions_block(workspace_text))
  plan.push(@context.skills_catalog_block("SKILLS_CATALOG"))
  plan.push(@context.host_context_block("HOST_CONTEXT"))
  plan
}

async test "session get returns the latest prompt plan" {
  let root = @fs.tmpdir(prefix="moder-prompt-plan-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch {
        _ => ()
      }
    })
  }
  let server = @protocol.Server::new("0.1.11", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_prompt\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-prompt-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_prompt\",\"sessionId\":\"sess_prompt\",\"model\":{\"providerId\":\"p_prompt\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
  )
  let first_plan = @protocol.prompt_plan_snapshot(
    pp_plan("WORKSPACE_V1"),
    [],
    "openai-compatible",
    Some("auto"),
    None,
  )
  let second_plan = @protocol.prompt_plan_snapshot(
    pp_plan("WORKSPACE_V2"),
    [],
    "openai-compatible",
    Some("auto"),
    Some(first_plan),
  )
  let usage = @session.Usage::{
    input_tokens: 20,
    output_tokens: 5,
    cache_read_tokens: 0,
    cache_write_tokens: 0,
  }.to_json()
  let _ = server.store.append_event(
    "sess_prompt",
    "usage/updated",
    @session.make_json_object([
      ("usage", usage),
      ("promptPlan", first_plan),
    ]),
  )
  let _ = server.store.append_event(
    "sess_prompt",
    "summary",
    @session.make_json_object([
      ("summary", Json::string("压缩摘要")),
      ("droppedBeforeSeq", Json::number(1.0, repr="1")),
    ]),
  )
  let _ = server.store.append_event(
    "sess_prompt",
    "usage/updated",
    @session.make_json_object([
      ("usage", usage),
      ("promptPlan", second_plan),
    ]),
  )
  let response = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_prompt\"}}",
  )
  let result = json_field(response, "result")
  let prompt_plan = json_field(result, "promptPlan")
  assert_eq(prompt_plan.stringify(), second_plan.stringify())
  match json_field(prompt_plan, "changeReasons") {
    Array(items) => {
      assert_eq(items.length(), 1)
      assert_eq(items[0].stringify(), Json::string("workspace").stringify())
    }
    _ => abort("changeReasons must be an array")
  }
  assert_eq(
    json_string_field(json_field(prompt_plan, "cache"), "wire"),
    "prompt-cache-key",
  )
}

async test "session get omits prompt plan for legacy sessions without snapshot" {
  let root = @fs.tmpdir(prefix="moder-prompt-plan-legacy-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch {
        _ => ()
      }
    })
  }
  let server = @protocol.Server::new("0.1.11", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_prompt\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-prompt-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_prompt\",\"sessionId\":\"sess_legacy\",\"model\":{\"providerId\":\"p_prompt\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
  )
  let response = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_legacy\"}}",
  )
  match json_field(response, "result") {
    Object(map) => assert_eq(map.get("promptPlan") is None, true)
    _ => abort("session/get result must be an object")
  }
}

fn pp_session_create_line(id : Int, session_id : String) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":" +
  id.to_string() +
  ",\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_prompt\",\"sessionId\":\"" +
  session_id +
  "\",\"model\":{\"providerId\":\"p_prompt\",\"modelId\":\"m1\"},\"mode\":\"build\"}}"
}

fn pp_session_get_line(id : Int, session_id : String) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":" +
  id.to_string() +
  ",\"method\":\"session/get\",\"params\":{\"sessionId\":\"" +
  session_id +
  "\"}}"
}

async test "session get omits malformed prompt plan after store reload" {
  let root = @fs.tmpdir(prefix="moder-prompt-plan-malformed-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch {
        _ => ()
      }
    })
  }
  let server = @protocol.Server::new("0.1.11", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let provider = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p_prompt\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-prompt-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}"
  let _ = run_line(server, provider)
  let valid_plan = @protocol.prompt_plan_snapshot(
    pp_plan("WORKSPACE_V1"),
    [],
    "openai-compatible",
    Some("auto"),
    None,
  )
  let usage = @session.Usage::{
    input_tokens: 20,
    output_tokens: 5,
    cache_read_tokens: 0,
    cache_write_tokens: 0,
  }.to_json()
  let malformed_cases : Array[(String, Json)] = [
    ("sess_malformed_object", { "version": 1 }),
    ("sess_malformed_null", Json::null()),
    ("sess_malformed_array", Json::array([])),
    ("sess_malformed_number", Json::number(5.0, repr="5")),
  ]
  let mut write_id = 3
  let mut index = 0
  while index < malformed_cases.length() {
    let (session_id, malformed) = malformed_cases[index]
    let _ = run_line(server, pp_session_create_line(write_id, session_id))
    write_id += 1
    let _ = server.store.append_event(
      session_id,
      "usage/updated",
      @session.make_json_object([
        ("usage", usage),
        ("promptPlan", valid_plan),
      ]),
    )
    let _ = server.store.append_event(
      session_id,
      "usage/updated",
      @session.make_json_object([
        ("usage", usage),
        ("promptPlan", malformed),
      ]),
    )
    index += 1
  }
  let restarted = @protocol.Server::new("0.1.11", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(1))
  let _ = run_line(restarted, provider)
  let mut read_id = 2
  index = 0
  while index < malformed_cases.length() {
    let (session_id, _) = malformed_cases[index]
    let response = run_line(restarted, pp_session_get_line(read_id, session_id))
    read_id += 1
    match json_field(response, "result") {
      Object(map) => assert_eq(map.get("promptPlan") is None, true)
      _ => abort("session/get result must be an object")
    }
    let previous = restarted.latest_prompt_plan(session_id)
    assert_eq(previous is None, true)
    let next_plan = @protocol.prompt_plan_snapshot(
      pp_plan("WORKSPACE_V1"),
      [],
      "openai-compatible",
      Some("auto"),
      previous,
    )
    match json_field(next_plan, "changeReasons") {
      Array(items) => {
        assert_eq(items.length(), 1)
        assert_eq(items[0], Json::string("baseline"))
      }
      _ => abort("changeReasons must be an array")
    }
    index += 1
  }
}
