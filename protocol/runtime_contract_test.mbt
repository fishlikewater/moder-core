async test "session limits configure the turn budget and reject invalid values" {
  let root = @fs.tmpdir(prefix="moder-runtime-contract-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let provider = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":128}]}]}}",
  )
  @test.assert_eq(provider is Object(_), true)
  let created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_01\",\"sessionId\":\"sess_limits\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"limits\":{\"maxSteps\":3}}}",
  )
  @test.assert_eq(created is Object(_), true)
  assert_eq(server.max_turn_steps("sess_limits"), 3)
  let invalid = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_01\",\"sessionId\":\"sess_bad_limits\",\"limits\":{\"maxSteps\":0}}}",
  )
  @test.assert_eq(json_error_code(invalid), -32602)
  for limits in [
    "{\"maxTurns\":0}",
    "{\"maxModelRequests\":1.5}",
    "{\"maxTotalTokens\":2147483648}",
    "{\"maxConcurrentSubagents\":257}",
    "{\"maxSteps\":257}",
    "{\"unknownLimit\":1}",
  ] {
    let rejected = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_01\",\"sessionId\":\"sess_bad_limits_more\",\"limits\":" +
      limits +
      "}}",
    )
    @test.assert_eq(json_error_code(rejected), -32602)
  }
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(5))
  let _ = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/load\",\"params\":{\"sessionId\":\"sess_limits\"}}",
  )
  assert_eq(restarted.max_turn_steps("sess_limits"), 3)
}

async test "workspace execution policy is configurable and rejects invalid values" {
  let root = @fs.tmpdir(prefix="moder-runtime-policy-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(10))
  let configured = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"network\":\"deny\",\"process\":\"deny\",\"maxDurationMs\":60000}}}",
  )
  @test.assert_eq(json_field(json_field(configured, "result"), "applied"), Json::boolean(true))
  assert_eq(server.execution_policy().network, "deny")
  assert_eq(server.execution_policy().process, "deny")
  assert_eq(server.execution_policy().max_duration_ms, 60000)
  let invalid = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"network\":\"sometimes\"}}}",
  )
  @test.assert_eq(json_error_code(invalid), -32602)
  assert_eq(server.execution_policy().network, "deny")
  if @platform.sandbox_available() {
    let sandbox = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"sandbox\":\"platform\",\"network\":\"deny\",\"process\":\"restricted\"}}}",
    )
    @test.assert_eq(
      json_field(json_field(sandbox, "result"), "applied"),
      Json::boolean(true),
    )
    assert_eq(server.execution_policy().sandbox, "platform")
    let unsupported = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"network\":\"allowlist\"}}}",
    )
    @test.assert_eq(json_error_code(unsupported), -32602)
    assert_eq(server.execution_policy().network, "deny")
  } else {
    let sandbox = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"sandbox\":\"platform\",\"network\":\"deny\",\"process\":\"restricted\"}}}",
    )
    @test.assert_eq(json_error_code(sandbox), -32008)
    @test.assert_eq(
      json_string_field(json_error(sandbox), "message").has_prefix("sandbox_unavailable:"),
      true,
    )
  }
}

async test "workspace configure reports sandbox capability truthfully" {
  let root = @fs.tmpdir(prefix="moder-runtime-sandbox-info-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let init_line = run_line(server, init_request(30))
  let capabilities = json_field(json_field(init_line, "result"), "capabilities")
  @test.assert_eq(
    json_field(capabilities, "sandbox"),
    Json::boolean(@platform.sandbox_available()),
  )
  @test.assert_eq(
    json_field(capabilities, "sandboxInfo"),
    @platform.sandbox_capability_json(),
  )
}

async test "workspace execution policy sandbox is fail closed when disabled" {
  let original = @env.get_env_var("MODER_SANDBOX_FORCE_UNAVAILABLE")
  @env.set_env_var("MODER_SANDBOX_FORCE_UNAVAILABLE", "1")
  defer {
    match original {
      Some(value) => @env.set_env_var("MODER_SANDBOX_FORCE_UNAVAILABLE", value)
      None => @env.unset_env_var("MODER_SANDBOX_FORCE_UNAVAILABLE")
    }
  }
  let root = @fs.tmpdir(prefix="moder-runtime-sandbox-disabled-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(40))
  let response = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":41,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"sandbox\":\"platform\",\"network\":\"deny\",\"process\":\"restricted\"}}}",
  )
  @test.assert_eq(json_error_code(response), -32008)
  let message = json_string_field(json_error(response), "message")
  @test.assert_eq(message, "sandbox_unavailable: sandbox_disabled_by_environment")
  @test.assert_eq(
    json_field(json_field(json_error(response), "data"), "reason"),
    Json::string("sandbox_disabled_by_environment"),
  )
}

async test "job cancel uses the same cancellation propagation as turn interrupt" {
  let root = @fs.tmpdir(prefix="moder-runtime-job-cancel-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(20))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":21,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":128}]}]}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":22,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_job\",\"sessionId\":\"sess_job_cancel\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let started = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":23,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_job_cancel\",\"input\":{\"text\":\"running\"}}}",
  )
  let turn_id = json_string_field(json_field(started, "result"), "turnId")
  let cancelled = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":24,\"method\":\"job/cancel\",\"params\":{\"jobId\":\"" + turn_id + "\",\"reason\":\"user_cancelled\"}}",
  )
  @test.assert_eq(json_field(json_field(cancelled, "result"), "cancelled"), Json::boolean(true))
  assert_eq(server.is_turn_cancelled("sess_job_cancel", turn_id), true)
}
async test "goal limits inherit per field and updates survive restart without resetting usage" {
  let root = @fs.tmpdir(prefix="moder-goal-budget-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":128}]}]}}")
  let _ = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_01\",\"sessionId\":\"sess_budget\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"limits\":{\"maxTurns\":50,\"maxToolCalls\":12}}}")
  let created = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_budget\",\"objective\":\"finish\",\"limits\":{\"maxTurns\":10}}}")
  let goal = json_field(json_field(created, "result"), "goal")
  @test.assert_eq(json_field(json_field(goal, "effectiveLimits"), "maxTurns"), @protocol.json_int(10))
  @test.assert_eq(json_field(json_field(goal, "limitSources"), "maxToolCalls"), Json::string("session"))
  let invalid = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_budget\",\"limits\":{\"maxTurns\":51}}}")
  @test.assert_eq(json_error_code(invalid), -32602)
  let updated = run_line(server, "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_budget\",\"limits\":{\"maxTurns\":30}}}")
  @test.assert_eq(json_field(json_field(json_field(updated, "result"), "goal"), "status"), Json::string("active"))
  let reserved = server.reserve_run_budget("sess_budget", "request", tokens=7)
  @test.assert_eq(reserved, true)
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(6))
  let loaded = run_line(restarted, "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_budget\"}}")
  let loaded_goal = json_field(json_field(loaded, "result"), "goal")
  @test.assert_eq(json_field(json_field(loaded_goal, "effectiveLimits"), "maxTurns"), @protocol.json_int(30))
  @test.assert_eq(
    json_field(json_field(loaded_goal, "budget"), "modelRequests"),
    @protocol.json_int(1),
  )
}

async test "goal budgets enforce every resource and pause without resetting consumption" {
  let root = @fs.tmpdir(prefix="moder-goal-budget-all-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":128}]}]}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_budget\",\"sessionId\":\"sess_budget_all\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"limits\":{\"maxTurns\":6,\"maxModelRequests\":6,\"maxToolCalls\":4,\"maxDurationMs\":100000,\"maxConcurrentSubagents\":2}}}",
  )
  let created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_budget_all\",\"objective\":\"budget coverage\",\"limits\":{\"maxTurns\":4,\"maxModelRequests\":4,\"maxToolCalls\":2,\"maxConcurrentSubagents\":1}}}",
  )
  let created_goal = json_field(json_field(created, "result"), "goal")
  @test.assert_eq(json_field(json_field(created_goal, "effectiveLimits"), "maxTurns"), @protocol.json_int(4))
  @test.assert_eq(json_field(json_field(created_goal, "limitSources"), "maxTurns"), Json::string("goal"))
  @test.assert_eq(json_field(json_field(created_goal, "limitSources"), "maxDurationMs"), Json::string("session"))
  @test.assert_eq(json_field(json_field(created_goal, "limitSources"), "maxConcurrentSubagents"), Json::string("goal"))
  match json_field(created_goal, "effectiveLimits") {
    Object(effective) => @test.assert_eq(effective.contains("maxTotalTokens"), false)
    _ => fail("effectiveLimits must be an object")
  }
  let rejected = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_budget_all\",\"limits\":{\"maxTurns\":3,\"maxToolCalls\":9}}}",
  )
  @test.assert_eq(json_error_code(rejected), -32602)
  let unchanged = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  let unchanged_goal = json_field(json_field(unchanged, "result"), "goal")
  @test.assert_eq(json_field(json_field(unchanged_goal, "limits"), "maxTurns"), @protocol.json_int(4))
  @test.assert_eq(server.reserve_run_budget("sess_budget_all", "subagent"), true)
  @test.assert_eq(server.reserve_run_budget("sess_budget_all", "subagent"), false)
  server.release_run_budget("sess_budget_all", "subagent")
  let race_results : Array[Bool] = [false, false]
  @async.with_task_group(group => {
    group.spawn_bg(async fn() {
      race_results[0] = server.reserve_run_budget("sess_budget_all", "subagent")
    })
    group.spawn_bg(async fn() {
      race_results[1] = server.reserve_run_budget("sess_budget_all", "subagent")
    })
  })
  @test.assert_eq(race_results[0] != race_results[1], true)
  let after_race = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  let race_goal = json_field(json_field(after_race, "result"), "goal")
  @test.assert_eq(json_string_field(race_goal, "status"), "active")
  @test.assert_eq(json_field(json_field(race_goal, "budget"), "concurrentSubagents"), @protocol.json_int(1))
  server.release_run_budget("sess_budget_all", "subagent")
  @test.assert_eq(server.reserve_run_budget("sess_budget_all", "turn"), true)
  @test.assert_eq(server.reserve_run_budget("sess_budget_all", "request", tokens=10), true)
  let settled = @model.ModelOutcome::FailedWithUsage(
    @model.ProviderFailure::network(),
    { input_tokens: 6, output_tokens: 4, cache_read_tokens: 0, cache_write_tokens: 0, complete: true },
  )
  server.settle_run_request("sess_budget_all", 10, settled)
  @test.assert_eq(server.reserve_run_budget("sess_budget_all", "request", tokens=40), true)
  let lowered = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_budget_all\",\"limits\":{\"maxTotalTokens\":8}}}",
  )
  let lowered_goal = json_field(json_field(lowered, "result"), "goal")
  @test.assert_eq(json_string_field(lowered_goal, "status"), "paused")
  @test.assert_eq(json_string_field(json_field(lowered_goal, "budget"), "reason"), "budget_exhausted")
  @test.assert_eq(json_string_field(json_field(lowered_goal, "budget"), "limit"), "maxTotalTokens")
  @test.assert_eq(json_field(json_field(lowered_goal, "budget"), "reservedTokens"), @protocol.json_int(40))
  server.settle_run_request(
    "sess_budget_all",
    40,
    @model.ModelOutcome::FailedWithUsage(
      @model.ProviderFailure::network(),
      { input_tokens: 3, output_tokens: 2, cache_read_tokens: 0, cache_write_tokens: 0, complete: true },
    ),
  )
  let after_settle = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  let after_settle_goal = json_field(json_field(after_settle, "result"), "goal")
  @test.assert_eq(json_field(json_field(after_settle_goal, "budget"), "totalTokens"), @protocol.json_int(15))
  @test.assert_eq(json_field(json_field(after_settle_goal, "budget"), "reservedTokens"), @protocol.json_int(0))
  @test.assert_eq(json_string_field(json_field(after_settle_goal, "budget"), "limit"), "maxTotalTokens")
  @test.assert_eq(server.reserve_run_budget("sess_budget_all", "request", tokens=1), false)
  let resume_blocked = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"goal/resume\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  @test.assert_eq(json_error_code(resume_blocked), -32002)
  let raised = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_budget_all\",\"limits\":{\"maxTotalTokens\":100}}}",
  )
  @test.assert_eq(json_string_field(json_field(json_field(raised, "result"), "goal"), "status"), "paused")
  let resumed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"goal/resume\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  let resumed_goal = json_field(json_field(resumed, "result"), "goal")
  @test.assert_eq(json_string_field(resumed_goal, "status"), "active")
  @test.assert_eq(json_field(json_field(resumed_goal, "budget"), "turns"), @protocol.json_int(1))
  @test.assert_eq(json_field(json_field(resumed_goal, "budget"), "modelRequests"), @protocol.json_int(2))
  @test.assert_eq(json_field(json_field(resumed_goal, "budget"), "totalTokens"), @protocol.json_int(15))
  @test.assert_eq(server.reserve_run_budget("sess_budget_all", "tool"), true)
  @test.assert_eq(server.reserve_run_budget("sess_budget_all", "tool"), true)
  @test.assert_eq(server.reserve_run_budget("sess_budget_all", "tool"), false)
  let tool_paused = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  let tool_goal = json_field(json_field(tool_paused, "result"), "goal")
  @test.assert_eq(json_string_field(json_field(tool_goal, "budget"), "limit"), "maxToolCalls")
  @test.assert_eq(json_string_field(tool_goal, "status"), "paused")
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_budget_all\",\"limits\":{\"maxToolCalls\":3}}}",
  )
  let resumed_tool = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"goal/resume\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  @test.assert_eq(json_string_field(json_field(json_field(resumed_tool, "result"), "goal"), "status"), "active")
  @test.assert_eq(server.reserve_run_budget("sess_budget_all", "request", tokens=0), true)
  let zero_usage = @model.ModelOutcome::FailedWithUsage(
    @model.ProviderFailure::network(),
    { input_tokens: 0, output_tokens: 0, cache_read_tokens: 0, cache_write_tokens: 0, complete: true },
  )
  server.settle_run_request("sess_budget_all", 0, zero_usage)
  @test.assert_eq(server.reserve_run_budget("sess_budget_all", "request", tokens=0), true)
  @test.assert_eq(server.reserve_run_budget("sess_budget_all", "request", tokens=0), false)
  let model_paused = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":16,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  let model_goal = json_field(json_field(model_paused, "result"), "goal")
  @test.assert_eq(json_string_field(json_field(model_goal, "budget"), "limit"), "maxModelRequests")
  @test.assert_eq(json_string_field(model_goal, "status"), "paused")
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":17,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_budget_all\",\"limits\":{\"maxToolCalls\":4,\"maxModelRequests\":5}}}",
  )
  let resumed_model = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":18,\"method\":\"goal/resume\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  @test.assert_eq(json_string_field(json_field(json_field(resumed_model, "result"), "goal"), "status"), "active")
  let lowered_turns = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":19,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_budget_all\",\"limits\":{\"maxTurns\":1}}}",
  )
  let lowered_turns_goal = json_field(json_field(lowered_turns, "result"), "goal")
  @test.assert_eq(json_string_field(lowered_turns_goal, "status"), "paused")
  @test.assert_eq(json_string_field(json_field(lowered_turns_goal, "budget"), "limit"), "maxTurns")
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":20,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_budget_all\",\"limits\":{\"maxTurns\":2}}}",
  )
  let resumed_turns = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":21,\"method\":\"goal/resume\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  @test.assert_eq(json_string_field(json_field(json_field(resumed_turns, "result"), "goal"), "status"), "active")
  @test.assert_eq(server.reserve_run_budget("sess_budget_all", "turn"), true)
  @test.assert_eq(server.reserve_run_budget("sess_budget_all", "turn"), false)
  let turn_paused = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":22,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  let turn_goal = json_field(json_field(turn_paused, "result"), "goal")
  @test.assert_eq(json_string_field(json_field(turn_goal, "budget"), "limit"), "maxTurns")
  @test.assert_eq(json_field(json_field(turn_goal, "budget"), "turns"), @protocol.json_int(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":23,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_budget_all\",\"limits\":{\"maxTurns\":3}}}",
  )
  let resumed_turn = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":24,\"method\":\"goal/resume\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  @test.assert_eq(json_string_field(json_field(json_field(resumed_turn, "result"), "goal"), "status"), "active")
  @async.sleep(30)
  let duration_update = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":25,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_budget_all\",\"limits\":{\"maxDurationMs\":5}}}",
  )
  let duration_goal = json_field(json_field(duration_update, "result"), "goal")
  @test.assert_eq(json_string_field(duration_goal, "status"), "paused")
  @test.assert_eq(json_string_field(json_field(duration_goal, "budget"), "limit"), "maxDurationMs")
  server.release_run_budget("sess_budget_all", "turn")
  let paused_snapshot = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":26,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  let paused_goal = json_field(json_field(paused_snapshot, "result"), "goal")
  let paused_elapsed = json_number_field(json_field(paused_goal, "budget"), "elapsedMs")
  @test.assert_eq(paused_elapsed >= 5.0, true)
  @async.sleep(25)
  let still_paused = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":27,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  let still_goal = json_field(json_field(still_paused, "result"), "goal")
  @test.assert_eq(json_number_field(json_field(still_goal, "budget"), "elapsedMs"), paused_elapsed)
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":28,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_budget_all\",\"limits\":{\"maxDurationMs\":10000}}}",
  )
  let final_resume = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":29,\"method\":\"goal/resume\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  @test.assert_eq(json_string_field(json_field(json_field(final_resume, "result"), "goal"), "status"), "active")
  let completed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":30,\"method\":\"goal/complete\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  @test.assert_eq(json_string_field(json_field(json_field(completed, "result"), "goal"), "status"), "completed")
  let update_completed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":31,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_budget_all\",\"limits\":{\"maxTurns\":5}}}",
  )
  @test.assert_eq(json_error_code(update_completed), -32002)
  let resume_completed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":32,\"method\":\"goal/resume\",\"params\":{\"sessionId\":\"sess_budget_all\"}}",
  )
  @test.assert_eq(json_error_code(resume_completed), -32002)
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":33,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_budget\",\"sessionId\":\"sess_budget_parent\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"limits\":{\"maxTurns\":2,\"maxModelRequests\":5,\"maxTotalTokens\":10}}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":34,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_budget_parent\",\"objective\":\"shared root budget\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":35,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_budget\",\"sessionId\":\"sess_budget_child\",\"parentSessionId\":\"sess_budget_parent\",\"kind\":\"subagent\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"limits\":{\"maxTurns\":100,\"maxModelRequests\":50,\"maxTotalTokens\":1000}}}",
  )
  @test.assert_eq(server.reserve_run_budget("sess_budget_child", "request", tokens=6), true)
  @test.assert_eq(server.reserve_run_budget("sess_budget_child", "request", tokens=5), false)
  let shared = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":36,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_budget_parent\"}}",
  )
  let shared_goal = json_field(json_field(shared, "result"), "goal")
  @test.assert_eq(json_string_field(shared_goal, "status"), "paused")
  @test.assert_eq(json_string_field(json_field(shared_goal, "budget"), "limit"), "maxTotalTokens")
  @test.assert_eq(json_field(json_field(shared_goal, "budget"), "modelRequests"), @protocol.json_int(1))
  @test.assert_eq(json_field(json_field(shared_goal, "budget"), "reservedTokens"), @protocol.json_int(6))
}

async test "goal unknown usage fails closed and no-progress resume resets only the streak" {
  let root = @fs.tmpdir(prefix="moder-goal-budget-usage-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":128}]}]}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_usage\",\"sessionId\":\"sess_usage\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"limits\":{\"maxTurns\":5,\"maxModelRequests\":5,\"maxTotalTokens\":100}}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_usage\",\"objective\":\"usage accounting\"}}",
  )
  @test.assert_eq(server.reserve_run_budget("sess_usage", "request", tokens=40), true)
  server.settle_run_request("sess_usage", 40, @model.ModelOutcome::Cancelled)
  let unknown = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_usage\"}}",
  )
  let unknown_goal = json_field(json_field(unknown, "result"), "goal")
  @test.assert_eq(json_string_field(unknown_goal, "status"), "paused")
  @test.assert_eq(json_string_field(unknown_goal, "reason"), "usage_unknown")
  @test.assert_eq(json_field(json_field(unknown_goal, "budget"), "usageComplete"), Json::boolean(false))
  @test.assert_eq(json_field(json_field(unknown_goal, "budget"), "reservedTokens"), @protocol.json_int(0))
  @test.assert_eq(server.reserve_run_budget("sess_usage", "request", tokens=1), false)
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_usage\",\"limits\":{\"maxTotalTokens\":200}}}",
  )
  let resume_unknown = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"goal/resume\",\"params\":{\"sessionId\":\"sess_usage\"}}",
  )
  @test.assert_eq(json_error_code(resume_unknown), -32002)
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_usage\",\"sessionId\":\"sess_progress\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_progress\",\"objective\":\"no progress\"}}",
  )
  let failed_tool = parse_json("{\"ok\":false,\"output\":\"\",\"error\":{\"code\":\"tool_failed\",\"message\":\"boom\"}}")
  let budget_tool = parse_json("{\"ok\":false,\"output\":\"\",\"error\":{\"code\":\"budget_exhausted\",\"message\":\"blocked\"}}")
  server.record_run_tool_result("sess_progress", "read_file", "{\"path\":\"missing\"}", failed_tool)
  server.record_run_tool_result("sess_progress", "read_file", "{\"path\":\"missing\"}", failed_tool)
  let second_failure = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_progress\"}}",
  )
  let second_goal = json_field(json_field(second_failure, "result"), "goal")
  @test.assert_eq(json_string_field(second_goal, "status"), "active")
  @test.assert_eq(json_field(json_field(second_goal, "budget"), "repeatedFailures"), @protocol.json_int(2))
  server.record_run_tool_result("sess_progress", "read_file", "{\"path\":\"missing\"}", failed_tool)
  let third_failure = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_progress\"}}",
  )
  let third_goal = json_field(json_field(third_failure, "result"), "goal")
  @test.assert_eq(json_string_field(third_goal, "status"), "paused")
  @test.assert_eq(json_string_field(third_goal, "reason"), "no_progress")
  @test.assert_eq(json_string_field(server.run_budget_error("sess_progress"), "code"), "no_progress")
  let resumed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"goal/resume\",\"params\":{\"sessionId\":\"sess_progress\"}}",
  )
  let resumed_goal = json_field(json_field(resumed, "result"), "goal")
  @test.assert_eq(json_string_field(resumed_goal, "status"), "active")
  @test.assert_eq(json_field(json_field(resumed_goal, "budget"), "repeatedFailures"), @protocol.json_int(0))
  server.record_run_tool_result("sess_progress", "read_file", "{\"path\":\"missing\"}", failed_tool)
  let after_resume = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_progress\"}}",
  )
  let after_resume_goal = json_field(json_field(after_resume, "result"), "goal")
  @test.assert_eq(json_string_field(after_resume_goal, "status"), "active")
  @test.assert_eq(json_field(json_field(after_resume_goal, "budget"), "repeatedFailures"), @protocol.json_int(1))
  server.record_run_tool_result(
    "sess_progress",
    "read_file",
    "{\"path\":\"missing\"}",
    parse_json("{\"ok\":true,\"output\":\"found\"}"),
  )
  for _ in 0..<3 {
    server.record_run_tool_result("sess_progress", "subagent", "{\"task\":\"blocked\"}", budget_tool)
  }
  let after_budget_failure = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_progress\"}}",
  )
  let clean_goal = json_field(json_field(after_budget_failure, "result"), "goal")
  @test.assert_eq(json_string_field(clean_goal, "status"), "active")
  @test.assert_eq(json_field(json_field(clean_goal, "budget"), "repeatedFailures"), @protocol.json_int(0))
}

async test "restart pauses interrupted goals and preserves non-goal budget sessions" {
  let root = @fs.tmpdir(prefix="moder-goal-budget-restart-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":128}]}]}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_restart\",\"sessionId\":\"sess_restart_token\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"limits\":{\"maxTurns\":5,\"maxModelRequests\":5,\"maxTotalTokens\":100}}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_restart_token\",\"objective\":\"interrupted token goal\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_restart\",\"sessionId\":\"sess_restart_plain\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_restart_plain\",\"objective\":\"interrupted plain goal\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_restart\",\"sessionId\":\"sess_restart_non_goal\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"limits\":{\"maxTurns\":5}}}",
  )
  @test.assert_eq(server.reserve_run_budget("sess_restart_token", "turn"), true)
  @test.assert_eq(server.reserve_run_budget("sess_restart_token", "request", tokens=20), true)
  @test.assert_eq(server.reserve_run_budget("sess_restart_plain", "turn"), true)
  @test.assert_eq(server.reserve_run_budget("sess_restart_plain", "request", tokens=20), true)
  @test.assert_eq(server.reserve_run_budget("sess_restart_non_goal", "turn"), true)
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(8))
  let token_get = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_restart_token\"}}",
  )
  let token_goal = json_field(json_field(token_get, "result"), "goal")
  @test.assert_eq(json_string_field(token_goal, "status"), "paused")
  @test.assert_eq(json_string_field(token_goal, "reason"), "runtime_interrupted")
  @test.assert_eq(json_field(json_field(token_goal, "budget"), "modelRequests"), @protocol.json_int(1))
  @test.assert_eq(json_field(json_field(token_goal, "budget"), "reservedTokens"), @protocol.json_int(0))
  @test.assert_eq(json_field(json_field(token_goal, "budget"), "usageComplete"), Json::boolean(false))
  let token_resume = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"goal/resume\",\"params\":{\"sessionId\":\"sess_restart_token\"}}",
  )
  @test.assert_eq(json_error_code(token_resume), -32002)
  let plain_get = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_restart_plain\"}}",
  )
  let plain_goal = json_field(json_field(plain_get, "result"), "goal")
  @test.assert_eq(json_string_field(plain_goal, "status"), "paused")
  @test.assert_eq(json_string_field(plain_goal, "reason"), "runtime_interrupted")
  @test.assert_eq(json_field(json_field(plain_goal, "budget"), "usageComplete"), Json::boolean(false))
  let plain_resume = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"goal/resume\",\"params\":{\"sessionId\":\"sess_restart_plain\"}}",
  )
  @test.assert_eq(json_string_field(json_field(json_field(plain_resume, "result"), "goal"), "status"), "active")
  @test.assert_eq(restarted.take_pending_turn() is None, true)
  let non_goal_get = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_restart_non_goal\"}}",
  )
  let non_goal_session = json_field(json_field(non_goal_get, "result"), "session")
  @test.assert_eq(json_field(json_field(non_goal_session, "runBudget"), "turns"), @protocol.json_int(1))
  @test.assert_eq(json_field(json_field(non_goal_session, "runBudget"), "reservedTokens"), @protocol.json_int(0))
  @test.assert_eq(restarted.reserve_run_budget("sess_restart_non_goal", "turn"), true)
}

async test "goal update and budget admission roll back when metadata persistence fails" {
  let root = @fs.tmpdir(prefix="moder-goal-budget-persist-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":128}]}]}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_persist\",\"sessionId\":\"sess_persist\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"limits\":{\"maxTurns\":6}}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_persist\",\"objective\":\"persistence rollback\",\"limits\":{\"maxTurns\":4}}}",
  )
  @test.assert_eq(server.reserve_run_budget("sess_persist", "turn"), true)
  let meta_path = @platform.path_join(@platform.path_join(root, "sess_persist"), "meta.json")
  let _ = try @fs.remove(@platform.to_os_path(meta_path), allow_missing=true) catch { _ => () }
  let prevented = try {
    @fs.mkdir(@platform.to_os_path(meta_path), recursive=true, allow_existing=true)
    true
  } catch {
    _ => false
  }
  if prevented {
    let update = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"goal/update\",\"params\":{\"sessionId\":\"sess_persist\",\"limits\":{\"maxTurns\":3}}}",
    )
    @test.assert_eq(json_error_code(update), @protocol.err_internal_error)
    let snapshot = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_persist\"}}",
    )
    let goal = json_field(json_field(snapshot, "result"), "goal")
    @test.assert_eq(json_string_field(goal, "status"), "active")
    @test.assert_eq(json_field(json_field(goal, "limits"), "maxTurns"), @protocol.json_int(4))
    @test.assert_eq(json_field(json_field(goal, "budget"), "turns"), @protocol.json_int(1))
    @test.assert_eq(server.reserve_run_budget("sess_persist", "request", tokens=1), false)
    let after = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_persist\"}}",
    )
    let after_goal = json_field(json_field(after, "result"), "goal")
    @test.assert_eq(json_field(json_field(after_goal, "budget"), "modelRequests"), @protocol.json_int(0))
  }
}
