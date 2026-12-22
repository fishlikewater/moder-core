fn ws_init_request(id : Int, workspace_root : String) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":" +
  id.to_string() +
  ",\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_cfg\",\"root\":\"" +
  workspace_root +
  "\"}}}"
}

fn ws_provider_line(id : Int) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":" +
  id.to_string() +
  ",\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"apiKey\":\"sk-ws-secret\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}"
}

async test "workspace configure validates fields and applies defaults" {
  let root = @fs.tmpdir(prefix="moder-ws-api-")
  let workspace = @fs.tmpdir(prefix="moder-ws-api-dir-")
  let workspace_norm = @platform.normalize_path(workspace)
  let other_root = @fs.tmpdir(prefix="moder-ws-api-other-")
  let other_norm = @platform.normalize_path(other_root)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace, other_root] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  @fs.write_text(@platform.path_join(workspace_norm, "AGENTS.md"), "workspace-rules")
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, ws_init_request(1, workspace_norm))
  let _ = run_line(server, ws_provider_line(2))

  let configured = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"workspace/configure\",\"params\":{\"workspaceId\":\"ws_cfg\",\"root\":\"" +
    workspace_norm +
    "\",\"additionalDirs\":[\"E:/shared\"],\"instructionsFiles\":[\"AGENTS.md\"],\"skillsDirs\":[\".moder/skills\"],\"hooksFile\":\".moder/hooks.json\",\"permissionMode\":\"plan\",\"shell\":{\"program\":\"bash\"}}}",
  )
  @test.assert_eq(json_field(json_field(configured, "result"), "applied"), Json::boolean(true))
  @test.assert_eq(server.workspace_root_path(), workspace_norm)
  @test.assert_eq(server.workspace_default_mode(), "plan")
  @test.assert_eq(server.workspace_instruction_files(), ["AGENTS.md"])

  let bad_mode = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"workspace/configure\",\"params\":{\"permissionMode\":\"turbo\"}}",
  )
  @test.assert_eq(json_error_code(bad_mode), -32602)
  @test.assert_eq(server.workspace_default_mode(), "plan")
  let outside = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"workspace/configure\",\"params\":{\"instructionsFiles\":[\"../escape.md\"]}}",
  )
  @test.assert_eq(json_error_code(outside), -32602)
  @test.assert_eq(server.workspace_instruction_files(), ["AGENTS.md"])
  let bad_workspace = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"workspace/configure\",\"params\":{\"workspaceId\":5,\"permissionMode\":\"yolo\"}}",
  )
  @test.assert_eq(json_error_code(bad_workspace), -32602)
  @test.assert_eq(server.workspace_default_mode(), "plan")
  let bad_shell = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"workspace/configure\",\"params\":{\"shell\":{\"program\":\"\"}}}",
  )
  @test.assert_eq(json_error_code(bad_shell), -32602)
  let bad_shell_shape = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"workspace/configure\",\"params\":{\"shell\":\"bash\"}}",
  )
  @test.assert_eq(json_error_code(bad_shell_shape), -32602)
  let bad_root = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"workspace/configure\",\"params\":{\"root\":\"  \"}}",
  )
  @test.assert_eq(json_error_code(bad_root), -32602)
  let bad_additional = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"workspace/configure\",\"params\":{\"additionalDirs\":[\"\"]}}",
  )
  @test.assert_eq(json_error_code(bad_additional), -32602)
  let outside_skills = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"workspace/configure\",\"params\":{\"skillsDirs\":[\"../escape-skills\"]}}",
  )
  @test.assert_eq(json_error_code(outside_skills), -32602)
  let outside_hooks = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"workspace/configure\",\"params\":{\"hooksFile\":\"../escape-hooks.json\"}}",
  )
  @test.assert_eq(json_error_code(outside_hooks), -32602)
  @test.assert_eq(server.workspace_default_mode(), "plan")
  @test.assert_eq(server.workspace_root_path(), workspace_norm)

  let created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cfg\",\"sessionId\":\"sess_ws_default\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"root\"}}",
  )
  let session = json_field(json_field(created, "result"), "session")
  @test.assert_eq(json_string_field(session, "mode"), "plan")

  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_ws_default\",\"input\":{\"text\":\"运行中\"}}}",
  )
  let root_conflict = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"workspace/configure\",\"params\":{\"root\":\"" +
    other_norm +
    "\"}}",
  )
  @test.assert_eq(json_error_code(root_conflict), -32002)
  @test.assert_eq(
    json_string_field(json_field(json_error(root_conflict), "data"), "reason"),
    "active_sessions",
  )
  @test.assert_eq(server.workspace_root_path(), workspace_norm)

  let idle_server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(idle_server, ws_init_request(1, workspace_norm))
  let moved = run_line(
    idle_server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"workspace/configure\",\"params\":{\"root\":\"" +
    other_norm +
    "\",\"instructionsFiles\":[\"AGENTS.md\"]}}",
  )
  @test.assert_eq(json_field(json_field(moved, "result"), "applied"), Json::boolean(true))
  @test.assert_eq(idle_server.workspace_root_path(), other_norm)
}

async test "workspace hooks trust defaults off validates boolean and resets on scope change" {
  let root = @fs.tmpdir(prefix="moder-ws-hooks-api-")
  let first_ws = @fs.tmpdir(prefix="moder-ws-hooks-a-")
  let second_ws = @fs.tmpdir(prefix="moder-ws-hooks-b-")
  let first_norm = @platform.normalize_path(first_ws)
  let second_norm = @platform.normalize_path(second_ws)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, first_ws, second_ws] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, ws_init_request(1, first_norm))
  let _ = run_line(server, ws_provider_line(2))
  @test.assert_eq(server.workspace_hooks_trusted(), false)
  let bad_trust = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"workspace/configure\",\"params\":{\"hooksTrusted\":\"yes\"}}",
  )
  @test.assert_eq(json_error_code(bad_trust), -32602)
  @test.assert_eq(server.workspace_hooks_trusted(), false)
  let trusted = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"workspace/configure\",\"params\":{\"hooksTrusted\":true}}",
  )
  @test.assert_eq(json_field(json_field(trusted, "result"), "applied"), Json::boolean(true))
  @test.assert_eq(server.workspace_hooks_trusted(), true)
  let changed_file = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"workspace/configure\",\"params\":{\"hooksFile\":\".moder/other-hooks.json\"}}",
  )
  @test.assert_eq(json_field(json_field(changed_file, "result"), "applied"), Json::boolean(true))
  @test.assert_eq(server.workspace_hooks_trusted(), false)
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"workspace/configure\",\"params\":{\"hooksTrusted\":true}}",
  )
  @test.assert_eq(server.workspace_hooks_trusted(), true)
  let changed_root = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"workspace/configure\",\"params\":{\"root\":\"" +
    second_norm +
    "\"}}",
  )
  @test.assert_eq(json_field(json_field(changed_root, "result"), "applied"), Json::boolean(true))
  @test.assert_eq(server.workspace_hooks_trusted(), false)
  let explicit = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"workspace/configure\",\"params\":{\"root\":\"" +
    first_norm +
    "\",\"hooksFile\":\".moder/hooks.json\",\"hooksTrusted\":true}}",
  )
  @test.assert_eq(json_field(json_field(explicit, "result"), "applied"), Json::boolean(true))
  @test.assert_eq(server.workspace_root_path(), first_norm)
  @test.assert_eq(server.workspace_hooks_trusted(), true)
}
