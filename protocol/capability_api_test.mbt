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

async test "capability text-generation follows configured model capabilities" {
  let root = @fs.tmpdir(prefix="moder-capability-text-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"capabilities\":{\"capabilityDiscovery\":true}}}",
  )
  let configured = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m-vision\",\"contextWindow\":8192,\"maxOutput\":128,\"capabilities\":[\"vision\",\"tools\"]}]}]}}",
  )
  @test.assert_eq(configured is Object(_), true)

  let global_missing = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"capabilities/get\",\"params\":{\"name\":\"text-generation\"}}",
  )
  let global_capability = json_field(json_field(global_missing, "result"), "capability")
  @test.assert_eq(json_field(global_capability, "available"), Json::boolean(false))
  @test.assert_eq(
    json_field(global_capability, "reason"),
    Json::string("model_capability_not_declared"),
  )

  let explicit_missing = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"capabilities/get\",\"params\":{\"name\":\"text-generation\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m-vision\"}}}",
  )
  let explicit_capability = json_field(json_field(explicit_missing, "result"), "capability")
  @test.assert_eq(json_field(explicit_capability, "scope"), Json::string("model"))
  @test.assert_eq(json_field(explicit_capability, "available"), Json::boolean(false))
  @test.assert_eq(
    json_field(explicit_capability, "reason"),
    Json::string("model_capability_not_declared"),
  )

  let explicit_tools = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m-vision\"}}}",
  )
  let tools_capability = json_field(json_field(explicit_tools, "result"), "capability")
  @test.assert_eq(json_field(tools_capability, "available"), Json::boolean(true))
  @test.assert_eq(json_field(tools_capability, "reason"), Json::string(""))

  let explicit_vision = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"capabilities/get\",\"params\":{\"name\":\"vision\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m-vision\"}}}",
  )
  let vision_capability = json_field(json_field(explicit_vision, "result"), "capability")
  @test.assert_eq(json_field(vision_capability, "available"), Json::boolean(true))

  let created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_01\",\"sessionId\":\"sess_vision\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m-vision\"}}}",
  )
  @test.assert_eq(created is Object(_), true)
  let session_missing = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"capabilities/get\",\"params\":{\"name\":\"text-generation\",\"sessionId\":\"sess_vision\"}}",
  )
  let session_capability = json_field(json_field(session_missing, "result"), "capability")
  @test.assert_eq(json_field(session_capability, "scope"), Json::string("session"))
  @test.assert_eq(json_field(session_capability, "available"), Json::boolean(false))
  @test.assert_eq(
    json_field(session_capability, "reason"),
    Json::string("model_capability_not_declared"),
  )

  let empty_compat = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m-vision\",\"contextWindow\":8192,\"maxOutput\":128,\"capabilities\":[\"vision\",\"tools\"]},{\"id\":\"m-compat\",\"contextWindow\":8192,\"maxOutput\":128,\"capabilities\":[]}]}]}}",
  )
  @test.assert_eq(empty_compat is Object(_), true)
  let global_after = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"capabilities/get\",\"params\":{\"name\":\"text-generation\"}}",
  )
  let global_after_capability = json_field(json_field(global_after, "result"), "capability")
  @test.assert_eq(json_field(global_after_capability, "available"), Json::boolean(true))

  let explicit_still_missing = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"capabilities/get\",\"params\":{\"name\":\"text-generation\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m-vision\"}}}",
  )
  let still_missing_capability = json_field(
    json_field(explicit_still_missing, "result"),
    "capability",
  )
  @test.assert_eq(json_field(still_missing_capability, "available"), Json::boolean(false))
  let explicit_compat = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"capabilities/get\",\"params\":{\"name\":\"text-generation\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m-compat\"}}}",
  )
  let compat_capability = json_field(json_field(explicit_compat, "result"), "capability")
  @test.assert_eq(json_field(compat_capability, "available"), Json::boolean(true))
}

async test "capability session tools honor persisted policy and tool sources" {
  let root = @fs.tmpdir(prefix="moder-capability-tools-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"capabilities\":{\"capabilityDiscovery\":true}}}",
  )
  let configured = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":128,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
  )
  @test.assert_eq(configured is Object(_), true)

  let deny_all = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_01\",\"sessionId\":\"sess_deny_all\",\"kind\":\"background\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"toolPolicy\":{\"denylist\":[\"*\"]}}}",
  )
  @test.assert_eq(deny_all is Object(_), true)
  let deny_all_get = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_deny_all\"}}",
  )
  let deny_all_session = json_field(json_field(deny_all_get, "result"), "session")
  let deny_all_policy = json_field(deny_all_session, "toolPolicy")
  @test.assert_eq(
    json_field(deny_all_policy, "denylist"),
    Json::array([Json::string("*")]),
  )
  let deny_all_cap = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\"sess_deny_all\"}}",
  )
  let deny_all_value = json_field(json_field(deny_all_cap, "result"), "capability")
  @test.assert_eq(json_field(deny_all_value, "scope"), Json::string("session"))
  @test.assert_eq(json_field(deny_all_value, "available"), Json::boolean(false))
  @test.assert_eq(
    json_field(deny_all_value, "reason"),
    Json::string("session_tool_policy"),
  )

  let narrow_missing = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_01\",\"sessionId\":\"sess_narrow_missing\",\"kind\":\"background\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"toolPolicy\":{\"allowlist\":[\"plugin__missing\"]}}}",
  )
  @test.assert_eq(narrow_missing is Object(_), true)
  let narrow_missing_cap = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\"sess_narrow_missing\"}}",
  )
  let narrow_missing_value = json_field(
    json_field(narrow_missing_cap, "result"),
    "capability",
  )
  @test.assert_eq(
    json_field(narrow_missing_value, "available"),
    Json::boolean(false),
  )
  @test.assert_eq(
    json_field(narrow_missing_value, "reason"),
    Json::string("session_tool_policy"),
  )

  let allow_builtin = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_01\",\"sessionId\":\"sess_allow_builtin\",\"kind\":\"background\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"toolPolicy\":{\"allowlist\":[\"read_file\"]}}}",
  )
  @test.assert_eq(allow_builtin is Object(_), true)
  let allow_builtin_cap = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\"sess_allow_builtin\"}}",
  )
  let allow_builtin_value = json_field(
    json_field(allow_builtin_cap, "result"),
    "capability",
  )
  @test.assert_eq(
    json_field(allow_builtin_value, "available"),
    Json::boolean(true),
  )
  @test.assert_eq(json_field(allow_builtin_value, "reason"), Json::string(""))

  let allow_missing_skill = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_01\",\"sessionId\":\"sess_missing_skill\",\"kind\":\"background\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"toolPolicy\":{\"allowlist\":[\"Skill\"]}}}",
  )
  @test.assert_eq(allow_missing_skill is Object(_), true)
  let allow_missing_skill_cap = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\"sess_missing_skill\"}}",
  )
  let allow_missing_skill_value = json_field(
    json_field(allow_missing_skill_cap, "result"),
    "capability",
  )
  @test.assert_eq(
    json_field(allow_missing_skill_value, "available"),
    Json::boolean(false),
  )

  let profile_root = @fs.tmpdir(prefix="moder-capability-sources-")
  defer {
    let _ = try @fs.remove(profile_root, recursive=true, allow_missing=true) catch {
      _ => ()
    }
  }
  let profile_server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    profile_root,
    true,
  )
  let _ = run_line(
    profile_server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"capabilities\":{\"capabilityDiscovery\":true},\"agentProfile\":{\"systemPrompt\":\"Use only enabled tools\",\"toolSources\":[\"mcp\"]}}}",
  )
  let _ = run_line(
    profile_server,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":128,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
  )
  let mcp_only = run_line(
    profile_server,
    "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_01\",\"sessionId\":\"sess_mcp_only\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  @test.assert_eq(mcp_only is Object(_), true)
  let mcp_only_cap = run_line(
    profile_server,
    "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\"sess_mcp_only\"}}",
  )
  let mcp_only_value = json_field(
    json_field(mcp_only_cap, "result"),
    "capability",
  )
  @test.assert_eq(json_field(mcp_only_value, "available"), Json::boolean(false))
  @test.assert_eq(
    json_field(mcp_only_value, "reason"),
    Json::string("session_tool_policy"),
  )
}

async test "capability session tools report enabled MCP host and skill positives" {
  let root = @fs.tmpdir(prefix="moder-capability-positive-root-")
  let workspace = @fs.tmpdir(prefix="moder-capability-positive-ws-")
  let host_root = @fs.tmpdir(prefix="moder-capability-positive-host-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace, host_root] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch {
          _ => ()
        }
      }
    })
  }
  let skill_dir = @platform.path_join(workspace_norm, ".moder/skills/deploy")
  let _ = @fs.mkdir(skill_dir, recursive=true, allow_existing=true)
  @fs.write_text(
    @platform.path_join(skill_dir, "SKILL.md"),
    "---\nname: deploy\ndescription: Deploy checklist\n---\n\nDEPLOY-BODY\n",
  )
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  defer {
    @async.protect_from_cancel(async fn() { server.close_mcp() })
  }
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_positive\",\"root\":\"" +
    workspace_norm +
    "\"},\"capabilities\":{\"capabilityDiscovery\":true}}}",
  )
  let configured = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":128,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
  )
  @test.assert_eq(configured is Object(_), true)

  let skill_session = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_positive\",\"sessionId\":\"sess_positive_skill\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"background\",\"toolPolicy\":{\"allowlist\":[\"Skill\"]}}}",
  )
  @test.assert_eq(skill_session is Object(_), true)
  let skill_get = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\"sess_positive_skill\"}}",
  )
  let skill_capability = json_field(json_field(skill_get, "result"), "capability")
  @test.assert_eq(
    json_field(skill_capability, "scope"),
    Json::string("session"),
  )
  @test.assert_eq(
    json_field(skill_capability, "available"),
    Json::boolean(true),
  )
  @test.assert_eq(json_field(skill_capability, "reason"), Json::string(""))

  let script = @platform.path_join(workspace_norm, "capability_positive_mcp.cjs")
  @fs.write_text(script, mcp_api_fake_script())
  let mcp_applied = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"fs\",\"transport\":\"stdio\",\"command\":\"node\",\"args\":[\"" +
    script +
    "\"],\"env\":{},\"enabled\":true}]}}",
  )
  @test.assert_eq(
    json_field(json_field(mcp_applied, "result"), "applied"),
    Json::boolean(true),
  )
  let mcp_session = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_positive\",\"sessionId\":\"sess_positive_mcp\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"background\",\"toolPolicy\":{\"allowlist\":[\"mcp__fs__echo\"]}}}",
  )
  @test.assert_eq(mcp_session is Object(_), true)
  let mcp_get = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\"sess_positive_mcp\"}}",
  )
  let mcp_capability = json_field(json_field(mcp_get, "result"), "capability")
  @test.assert_eq(
    json_field(mcp_capability, "scope"),
    Json::string("session"),
  )
  @test.assert_eq(
    json_field(mcp_capability, "available"),
    Json::boolean(true),
  )
  @test.assert_eq(json_field(mcp_capability, "reason"), Json::string(""))

  let host_server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    host_root,
    true,
  )
  let _ = run_line(
    host_server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"capabilities\":{\"capabilityDiscovery\":true,\"pluginTools\":true},\"agentProfile\":{\"systemPrompt\":\"Host positive\",\"toolSources\":[\"host\"]}}}",
  )
  let host_configured = run_line(
    host_server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":128,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
  )
  @test.assert_eq(host_configured is Object(_), true)
  let host_session = run_line(
    host_server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_positive_host\",\"sessionId\":\"sess_positive_host\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"toolPolicy\":{\"allowlist\":[\"host_positive\"]}}}",
  )
  @test.assert_eq(host_session is Object(_), true)
  let host_get = run_line(
    host_server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\"sess_positive_host\"}}",
  )
  let host_capability = json_field(json_field(host_get, "result"), "capability")
  @test.assert_eq(
    json_field(host_capability, "scope"),
    Json::string("session"),
  )
  @test.assert_eq(
    json_field(host_capability, "available"),
    Json::boolean(true),
  )
  @test.assert_eq(json_field(host_capability, "reason"), Json::string(""))
}

async test "capability discovery params match pagination and nonblank runtime rules" {
  let root = @fs.tmpdir(prefix="moder-capability-params-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"capabilities\":{\"capabilityDiscovery\":true}}}",
  )
  for name in [
    "attachments",
    "media",
    "sandbox",
    "streaming",
    "text-generation",
    "tools",
    "vision",
    "session-replay",
  ] {
    let accepted = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"capabilities/get\",\"params\":{\"name\":\"" +
      name +
      "\"}}",
    )
    match accepted {
      Object(response) => {
        @test.assert_eq(response.contains("error"), false)
        let capability = json_field(json_field(accepted, "result"), "capability")
        @test.assert_eq(json_field(capability, "name"), Json::string(name))
      }
      _ => abort("known capability response must be a JSON object")
    }
  }
  for name in [
    "not-a-capability",
    "Not-A-Capability",
    "NOT-A-CAPABILITY",
    "Tools",
    "tools ",
    " tools",
    "not-a-capability ",
  ] {
    let rejected_name = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"capabilities/get\",\"params\":{\"name\":\"" +
      name +
      "\"}}",
    )
    @test.assert_eq(json_error_code(rejected_name), -32602)
  }
  let extra_model_field = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\",\"extra\":true}}}",
  )
  @test.assert_eq(json_error_code(extra_model_field), -32602)
  for cursor in ["abc", "9", "0009", "10", "-1", " 1", "1 "] {
    let rejected = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"capabilities/list\",\"params\":{\"cursor\":\"" +
      cursor +
      "\",\"limit\":1}}",
    )
    @test.assert_eq(json_error_code(rejected), -32602)
  }
  for cursor in ["0", "1", "8", "0001", "0000"] {
    let accepted = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"capabilities/list\",\"params\":{\"cursor\":\"" +
      cursor +
      "\",\"limit\":1}}",
    )
    match accepted {
      Object(response) => {
        @test.assert_eq(response.contains("error"), false)
        match response.get("result") {
          Some(Object(result)) => {
            let items = match result.get("capabilities") {
              Some(Array(values)) => values
              _ => abort("successful pagination result must contain capabilities array")
            }
            let expected_length = if cursor == "8" { 0 } else { 1 }
            @test.assert_eq(items.length(), expected_length)
            @test.assert_eq(
              json_field(Json::object(result), "hasMore"),
              Json::boolean(expected_length == 1),
            )
          }
          _ => abort("accepted cursor must return a JSON-RPC result object")
        }
      }
      _ => abort("capabilities/list response must be a JSON object")
    }
  }
  let leading_zeros = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"capabilities/list\",\"params\":{\"cursor\":\"0001\",\"limit\":1}}",
  )
  let leading_items = match json_field(json_field(leading_zeros, "result"), "capabilities") {
    Array(items) => items
    _ => abort("capabilities must be an array")
  }
  @test.assert_eq(leading_items.length(), 1)
  @test.assert_eq(json_field(leading_items[0], "name"), Json::string("media"))

  for blank in ["", "   ", "\\t\\n"] {
    let invalid_session = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\"" +
      blank +
      "\"}}",
    )
    @test.assert_eq(json_error_code(invalid_session), -32602)
    let invalid_provider = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"model\":{\"providerId\":\"" +
      blank +
      "\",\"modelId\":\"m1\"}}}",
    )
    @test.assert_eq(json_error_code(invalid_provider), -32602)
    let invalid_model = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"" +
      blank +
      "\"}}}",
    )
    @test.assert_eq(json_error_code(invalid_model), -32602)
  }
  let configured = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\" p1 \",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\" m1 \",\"contextWindow\":8192,\"maxOutput\":128,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
  )
  @test.assert_eq(configured is Object(_), true)
  let padded_model = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"model\":{\"providerId\":\" p1 \",\"modelId\":\" m1 \"}}}",
  )
  match padded_model {
    Object(response) =>
      @test.assert_eq(response.contains("error"), false)
    _ => abort("padded model response must be a JSON object")
  }
  let padded_capability = json_field(
    json_field(padded_model, "result"),
    "capability",
  )
  @test.assert_eq(
    json_field(padded_capability, "scope"),
    Json::string("model"),
  )
  @test.assert_eq(
    json_field(padded_capability, "available"),
    Json::boolean(true),
  )
  @test.assert_eq(
    json_field(padded_capability, "reason"),
    Json::string(""),
  )
  let padded_session_created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_01\",\"sessionId\":\" s1 \",\"model\":{\"providerId\":\" p1 \",\"modelId\":\" m1 \"}}}",
  )
  match padded_session_created {
    Object(response) =>
      @test.assert_eq(response.contains("error"), false)
    _ => abort("padded session creation response must be a JSON object")
  }
  let padded_session = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\" s1 \"}}",
  )
  match padded_session {
    Object(response) =>
      @test.assert_eq(response.contains("error"), false)
    _ => abort("padded session response must be a JSON object")
  }
  let padded_session_capability = json_field(
    json_field(padded_session, "result"),
    "capability",
  )
  @test.assert_eq(
    json_field(padded_session_capability, "scope"),
    Json::string("session"),
  )
  @test.assert_eq(
    json_field(padded_session_capability, "available"),
    Json::boolean(true),
  )
  @test.assert_eq(
    json_field(padded_session_capability, "reason"),
    Json::string(""),
  )
}

async test "capability nonblank accepts unicode beyond ascii trim and rejects ascii blanks" {
  let root = @fs.tmpdir(prefix="moder-capability-unicode-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"capabilities\":{\"capabilityDiscovery\":true}}}",
  )
  for blank in ["", " ", "\\t", "\\n", "\\r", " \\t\\r\\n "] {
    let invalid_session = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\"" +
      blank +
      "\"}}",
    )
    @test.assert_eq(json_error_code(invalid_session), -32602)
    let invalid_provider = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"model\":{\"providerId\":\"" +
      blank +
      "\",\"modelId\":\"m1\"}}}",
    )
    @test.assert_eq(json_error_code(invalid_provider), -32602)
    let invalid_model = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"" +
      blank +
      "\"}}}",
    )
    @test.assert_eq(json_error_code(invalid_model), -32602)
  }
  for escaped in [
    "\\u000B",
    "\\u000C",
    "\\u0085",
    "\\u00A0",
    "\\u1680",
    "\\u2000",
    "\\u2001",
    "\\u2002",
    "\\u2003",
    "\\u2004",
    "\\u2005",
    "\\u2006",
    "\\u2007",
    "\\u2008",
    "\\u2009",
    "\\u200A",
    "\\u2028",
    "\\u2029",
    "\\u202F",
    "\\u205F",
    "\\u3000",
    "\\uFEFF",
  ] {
    let case_root = @fs.tmpdir(prefix="moder-capability-unicode-case-")
    defer {
      let _ = try @fs.remove(case_root, recursive=true, allow_missing=true) catch { _ => () }
    }
    let case_server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      case_root,
      true,
    )
    let _ = run_line(
      case_server,
      "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"capabilities\":{\"capabilityDiscovery\":true}}}",
    )
    let configured = run_line(
      case_server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"" +
      escaped +
      "\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"" +
      escaped +
      "\",\"contextWindow\":8192,\"maxOutput\":128,\"capabilities\":[\"text\",\"tools\"]}]}]}}",
    )
    match configured {
      Object(response) => @test.assert_eq(response.contains("error"), false)
      _ => abort("unicode provider configuration response must be a JSON object")
    }
    let model_response = run_line(
      case_server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"model\":{\"providerId\":\"" +
      escaped +
      "\",\"modelId\":\"" +
      escaped +
      "\"}}}",
    )
    match model_response {
      Object(response) => @test.assert_eq(response.contains("error"), false)
      _ => abort("unicode model capability response must be a JSON object")
    }
    let model_capability = json_field(
      json_field(model_response, "result"),
      "capability",
    )
    @test.assert_eq(
      json_field(model_capability, "scope"),
      Json::string("model"),
    )
    @test.assert_eq(
      json_field(model_capability, "available"),
      Json::boolean(true),
    )
    @test.assert_eq(
      json_field(model_capability, "reason"),
      Json::string(""),
    )
    if escaped == "\\u000B" || escaped == "\\u000C" {
      let lexical_session = run_line(
        case_server,
        "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\"" +
        escaped +
        "\"}}",
      )
      @test.assert_eq(
        json_error_code(lexical_session),
        @protocol.err_session_not_found,
      )
    } else {
      let session_created = run_line(
        case_server,
        "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_01\",\"sessionId\":\"" +
        escaped +
        "\",\"model\":{\"providerId\":\"" +
        escaped +
        "\",\"modelId\":\"" +
        escaped +
        "\"}}}",
      )
      match session_created {
        Object(response) => @test.assert_eq(response.contains("error"), false)
        _ => abort("unicode session creation response must be a JSON object")
      }
      let session_response = run_line(
        case_server,
        "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"capabilities/get\",\"params\":{\"name\":\"tools\",\"sessionId\":\"" +
        escaped +
        "\"}}",
      )
      match session_response {
        Object(response) => @test.assert_eq(response.contains("error"), false)
        _ => abort("unicode session capability response must be a JSON object")
      }
      let session_capability = json_field(
        json_field(session_response, "result"),
        "capability",
      )
      @test.assert_eq(
        json_field(session_capability, "scope"),
        Json::string("session"),
      )
      @test.assert_eq(
        json_field(session_capability, "available"),
        Json::boolean(true),
      )
      @test.assert_eq(
        json_field(session_capability, "reason"),
        Json::string(""),
      )
    }
  }
}
