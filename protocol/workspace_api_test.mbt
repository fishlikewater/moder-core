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

fn ws_verbatim_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn ws_verbatim_id(value : Int) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

fn ws_verbatim_frame(id : Int, method_name : String, params : Json) -> String {
  ws_verbatim_obj([
    ("jsonrpc", Json::string("2.0")),
    ("id", ws_verbatim_id(id)),
    ("method", Json::string(method_name)),
    ("params", params),
  ]).stringify()
}

fn ws_verbatim_init_frame(id : Int, root : String) -> String {
  ws_verbatim_frame(
    id,
    "initialize",
    ws_verbatim_obj([
      ("protocolVersion", Json::string("mbp/1")),
      (
        "workspace",
        ws_verbatim_obj([
          ("id", Json::string("ws_verbatim")),
          ("root", Json::string(root)),
        ]),
      ),
    ]),
  )
}

fn ws_verbatim_path(path : String) -> String {
  let norm = @platform.normalize_path(path)
  if @platform.is_windows() {
    "\\\\?\\" + norm.replace_all(old="/", new="\\")
  } else {
    norm
  }
}

async test "initialize normalizes verbatim workspace root and rejects namespaces atomically" {
  let session_root = @fs.tmpdir(prefix="moder-ws-verbatim-sess-")
  let workspace = @fs.tmpdir(prefix="moder-ws-verbatim-dir-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [session_root, workspace] {
        let _ = try @fs.remove(
          @platform.to_os_path(path),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      }
    })
  }
  @fs.write_text(
    @platform.path_join(workspace_norm, "AGENTS.md"),
    "verbatim-workspace-rules",
  )
  let server = @protocol.Server::new("0.1.0", "win32", "x64", session_root, true)
  let rejected = [
    "\\\\?\\GLOBALROOT\\Device\\HarddiskVolume1\\Windows",
    "\\\\?\\Volume{01234567-89ab-cdef-0123-456789abcdef}\\file",
    "\\\\.\\COM1",
  ]
  let mut id = 1
  for bad_root in rejected {
    let response = run_line(server, ws_verbatim_init_frame(id, bad_root))
    @test.assert_eq(json_error_code(response), -32602)
    @test.assert_eq(
      json_string_field(json_field(json_error(response), "data"), "field"),
      "workspace.root",
    )
    @test.assert_eq(server.is_initialized(), false)
    id = id + 1
  }
  let gated = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":99,\"method\":\"session/list\",\"params\":{}}",
  )
  @test.assert_eq(json_error_code(gated), -32000)

  let verbatim_root = ws_verbatim_path(workspace_norm)
  let accepted = run_line(server, ws_verbatim_init_frame(id, verbatim_root))
  @test.assert_eq(server.is_initialized(), true)
  @test.assert_eq(server.workspace_root_path(), workspace_norm)
  let storage = json_field(json_field(accepted, "result"), "sessionStorage")
  @test.assert_eq(
    json_string_field(storage, "root"),
    @platform.normalize_path(session_root),
  )
  @test.assert_eq(
    @workspace.load_instructions(server.workspace_root_path(), ["AGENTS.md"]),
    "verbatim-workspace-rules",
  )

  let bad_root_configure = run_line(
    server,
    ws_verbatim_frame(
      id + 1,
      "workspace/configure",
      ws_verbatim_obj([
        ("root", Json::string("\\\\?\\Volume{abc}\\workspace")),
      ]),
    ),
  )
  @test.assert_eq(json_error_code(bad_root_configure), -32602)
  @test.assert_eq(server.workspace_root_path(), workspace_norm)
  let bad_additional = run_line(
    server,
    ws_verbatim_frame(
      id + 2,
      "workspace/configure",
      ws_verbatim_obj([
        (
          "additionalDirs",
          Json::array([Json::string("\\\\.\\COM1")]),
        ),
      ]),
    ),
  )
  @test.assert_eq(json_error_code(bad_additional), -32602)
  let verbatim_configure = run_line(
    server,
    ws_verbatim_frame(
      id + 3,
      "workspace/configure",
      ws_verbatim_obj([
        ("root", Json::string(verbatim_root)),
        ("additionalDirs", Json::array([Json::string(verbatim_root)])),
      ]),
    ),
  )
  @test.assert_eq(
    json_field(json_field(verbatim_configure, "result"), "applied"),
    Json::boolean(true),
  )
  @test.assert_eq(server.workspace_root_path(), workspace_norm)
}

async test "verbatim session root acquires lock and reloads persisted sessions" {
  let root = @fs.tmpdir(prefix="moder-verbatim-session-root-")
  let root_norm = @platform.normalize_path(root)
  let workspace = @fs.tmpdir(prefix="moder-verbatim-session-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(
          @platform.to_os_path(path),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      }
    })
  }
  let verbatim_root = ws_verbatim_path(root_norm)
  let server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    verbatim_root,
    true,
  )
  server.enable_session_root_lock(true)
  let init = run_line(server, ws_verbatim_init_frame(1, workspace_norm))
  @test.assert_eq(server.is_initialized(), true)
  let storage = json_field(json_field(init, "result"), "sessionStorage")
  @test.assert_eq(json_string_field(storage, "root"), root_norm)
  let _ = run_line(server, ws_provider_line(2))
  let created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_verbatim\",\"sessionId\":\"sess_verbatim_root\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"kind\":\"root\"}}",
  )
  let session = json_field(json_field(created, "result"), "session")
  @test.assert_eq(
    json_string_field(session, "sessionId"),
    "sess_verbatim_root",
  )
  @test.assert_eq(
    @fs.exists(
      @platform.to_os_path(@platform.path_join(root_norm, ".moder-core.lock")),
    ),
    true,
  )
  @test.assert_eq(
    @fs.exists(
      @platform.to_os_path(
        @platform.path_join(root_norm, "sess_verbatim_root/meta.json"),
      ),
    ),
    true,
  )
  server.close_session_root_lock()

  let restarted = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    verbatim_root,
    true,
  )
  restarted.enable_session_root_lock(true)
  let _ = run_line(restarted, ws_verbatim_init_frame(1, workspace_norm))
  let loaded = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/load\",\"params\":{\"sessionId\":\"sess_verbatim_root\"}}",
  )
  let replay = json_field(json_field(loaded, "result"), "replay")
  @test.assert_eq(json_string_field(replay, "status"), "ok")
  @test.assert_eq(json_number_field(replay, "lastSeq"), 0.0)
  restarted.close_session_root_lock()
}

async test "workspace configure reports enforcement and rejects unenforced strong policies" {
  let root = @fs.tmpdir(prefix="moder-ws-enforcement-root-")
  let workspace = @fs.tmpdir(prefix="moder-ws-enforcement-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, ws_init_request(1, workspace_norm))
  let allowlist = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"network\":\"allowlist\"}}}",
  )
  @test.assert_eq(json_error_code(allowlist), -32602)
  let stripped = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"environment\":\"stripped\"}}}",
  )
  @test.assert_eq(json_error_code(stripped), -32602)
  @test.assert_eq(server.execution_policy().network, "approval")
  @test.assert_eq(server.execution_policy().environment, "inherited")

  let ordinary = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"maxOutputBytes\":1024,\"maxDurationMs\":500}}}",
  )
  @test.assert_eq(
    json_field(json_field(ordinary, "result"), "applied"),
    Json::boolean(true),
  )
  let ordinary_enforcement = json_field(
    json_field(ordinary, "result"),
    "executionEnforcement",
  )
  @test.assert_eq(json_string_field(ordinary_enforcement, "mode"), "ordinary")
  @test.assert_eq(
    json_field(ordinary_enforcement, "osIsolation"),
    Json::boolean(false),
  )
  @test.assert_eq(
    json_string_field(ordinary_enforcement, "processLimit"),
    "not-enforced",
  )
  @test.assert_eq(
    json_string_field(ordinary_enforcement, "durationLimit"),
    "supervised",
  )
  @test.assert_eq(
    json_string_field(ordinary_enforcement, "outputLimit"),
    "byte-bounded",
  )

  let sandbox_request = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"sandbox\":\"platform\",\"filesystem\":\"workspace\",\"network\":\"deny\",\"process\":\"restricted\",\"environment\":\"stripped\"}}}",
  )
  if @platform.sandbox_available() {
    @test.assert_eq(
      json_field(json_field(sandbox_request, "result"), "applied"),
      Json::boolean(true),
    )
    let sandbox_enforcement = json_field(
      json_field(sandbox_request, "result"),
      "executionEnforcement",
    )
    @test.assert_eq(
      json_string_field(sandbox_enforcement, "mode"),
      "platform-sandbox",
    )
    @test.assert_eq(
      json_field(sandbox_enforcement, "osIsolation"),
      Json::boolean(true),
    )
    let expected_process_mode = if @platform.platform_sandbox_capability().kind ==
      "windows-appcontainer" {
      "hard"
    } else {
      "supervised"
    }
    @test.assert_eq(
      json_string_field(sandbox_enforcement, "processLimit"),
      expected_process_mode,
    )
  } else {
    @test.assert_eq(json_error_code(sandbox_request), -32008)
    @test.assert_eq(server.execution_policy().sandbox, "none")
  }
}
