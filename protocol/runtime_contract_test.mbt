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
