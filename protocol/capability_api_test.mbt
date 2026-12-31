async test "capability discovery is negotiated and read-only" {
  let legacy = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    true,
  )
  let _ = run_line(
    legacy,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\"}}",
  )
  let rejected = run_line(
    legacy,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"capabilities/list\",\"params\":{}}",
  )
  @test.assert_eq(json_error_code(rejected), -32008)
  @test.assert_eq(
    json_string_field(json_field(json_error(rejected), "data"), "capability"),
    "capabilityDiscovery",
  )

  let server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    "C:/Users/<user>/.moder/sessions",
    true,
  )
  let initialized = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"capabilities\":{\"capabilityDiscovery\":true}}}",
  )
  @test.assert_eq(initialized is Object(_), true)

  let first = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"capabilities/list\",\"params\":{\"limit\":2}}",
  )
  let first_result = json_field(first, "result")
  @test.assert_eq(json_field(first_result, "hasMore"), Json::boolean(true))
  let first_items = match json_field(first_result, "capabilities") {
    Array(items) => items
    _ => abort("capabilities must be an array")
  }
  @test.assert_eq(first_items.length(), 2)
  let next_cursor = json_string_field(first_result, "nextCursor")
  @test.assert_eq(next_cursor, "2")

  let second = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"capabilities/list\",\"params\":{\"cursor\":\"2\",\"limit\":64}}",
  )
  let second_result = json_field(second, "result")
  @test.assert_eq(json_field(second_result, "hasMore"), Json::boolean(false))
  let all_items = match json_field(second_result, "capabilities") {
    Array(items) => items
    _ => abort("capabilities must be an array")
  }
  @test.assert_eq(all_items.length() >= 2, true)

  let sandbox = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"capabilities/get\",\"params\":{\"name\":\"sandbox\"}}",
  )
  let sandbox_capability = json_field(json_field(sandbox, "result"), "capability")
  @test.assert_eq(
    json_field(sandbox_capability, "available"),
    Json::boolean(@platform.sandbox_available()),
  )
  @test.assert_eq(
    json_field(sandbox_capability, "reason"),
    Json::string(@platform.sandbox_unavailable_reason()),
  )

  let invalid_cursor = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"capabilities/list\",\"params\":{\"cursor\":\"bad\"}}",
  )
  @test.assert_eq(json_error_code(invalid_cursor), -32602)
  let overflow_cursor = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"capabilities/list\",\"params\":{\"cursor\":\"4294967296\",\"limit\":2}}",
  )
  @test.assert_eq(json_error_code(overflow_cursor), -32602)

  let unknown = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"capabilities/get\",\"params\":{\"name\":\"does-not-exist\"}}",
  )
  @test.assert_eq(json_error_code(unknown), -32602)
  let invalid_model = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"capabilities/get\",\"params\":{\"name\":\"text-generation\",\"model\":{\"providerId\":\"p1\"}}}",
  )
  @test.assert_eq(json_error_code(invalid_model), -32602)
}

async test "capability discovery reflects configured provider and model context" {
  let root = @fs.tmpdir(prefix="moder-capability-discovery-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"capabilities\":{\"capabilityDiscovery\":true}}}",
  )
  let before = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"capabilities/get\",\"params\":{\"name\":\"text-generation\"}}",
  )
  let before_capability = json_field(json_field(before, "result"), "capability")
  @test.assert_eq(json_field(before_capability, "available"), Json::boolean(false))
  @test.assert_eq(
    json_field(before_capability, "reason"),
    Json::string("provider_not_configured"),
  )

  let configured = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":128,\"capabilities\":[\"text\"]}]}]}}",
  )
  @test.assert_eq(configured is Object(_), true)
  let created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_01\",\"sessionId\":\"sess_capability\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  @test.assert_eq(created is Object(_), true)

  let after = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"capabilities/get\",\"params\":{\"name\":\"text-generation\",\"sessionId\":\"sess_capability\"}}",
  )
  let after_capability = json_field(json_field(after, "result"), "capability")
  @test.assert_eq(json_field(after_capability, "available"), Json::boolean(true))
  @test.assert_eq(
    json_field(after_capability, "scope"),
    Json::string("session"),
  )
  match json_field(after_capability, "sources") {
    Array(values) => {
      @test.assert_eq(values.contains(Json::string("session")), true)
      @test.assert_eq(values.contains(Json::string("session-store")), true)
    }
    _ => @test.fail("session capability sources must be an array")
  }

  let by_model = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"capabilities/get\",\"params\":{\"name\":\"text-generation\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let by_model_capability = json_field(json_field(by_model, "result"), "capability")
  @test.assert_eq(
    json_field(by_model_capability, "scope"),
    Json::string("model"),
  )
  match json_field(by_model_capability, "sources") {
    Array(values) =>
      @test.assert_eq(values.contains(Json::string("model")), true)
    _ => @test.fail("model capability sources must be an array")
  }

  let missing_session = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"capabilities/get\",\"params\":{\"name\":\"text-generation\",\"sessionId\":\"missing\"}}",
  )
  @test.assert_eq(json_error_code(missing_session), -32001)
}

async test "capability reason distinguishes provider and model configuration" {
  let root = @fs.tmpdir(prefix="moder-capability-reason-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"capabilities\":{\"capabilityDiscovery\":true}}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[]}]}}",
  )
  let response = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"capabilities/get\",\"params\":{\"name\":\"text-generation\"}}",
  )
  let capability = json_field(json_field(response, "result"), "capability")
  @test.assert_eq(json_field(capability, "available"), Json::boolean(false))
  @test.assert_eq(
    json_field(capability, "reason"),
    Json::string("model_not_configured"),
  )
}

async test "capability probing does not create or repair a session root" {
  let parent = @fs.tmpdir(prefix="moder-capability-probe-")
  let root = parent + "/sessions"
  defer {
    let _ = try @fs.remove(parent, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"capabilities\":{\"capabilityDiscovery\":true}}}",
  )
  @test.assert_eq(@fs.exists(root), false)
  let response = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"capabilities/get\",\"params\":{\"name\":\"sandbox\"}}",
  )
  @test.assert_eq(response is Object(_), true)
  @test.assert_eq(@fs.exists(root), false)
}
