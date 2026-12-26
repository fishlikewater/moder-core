fn hooks_api_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn hooks_api_num(value : Int) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

fn hooks_api_script() -> String {
  let lines : Array[String] = [
    "const fs = require('fs');",
    "let input = '';",
    "process.stdin.on('data', (chunk) => { input += chunk; });",
    "process.stdin.on('end', () => {",
    "  const action = process.argv[2] || 'allow';",
    "  const logPath = process.argv[3] || '';",
    "  let data = {};",
    "  try { data = JSON.parse(input); } catch (e) {}",
    "  if (logPath) { try { fs.appendFileSync(logPath, JSON.stringify(data) + '\\n'); } catch (e) {} }",
    "  if (action === 'allow') { console.log(JSON.stringify({ additionalContext: 'CTX_' + data.hook_event_name })); }",
    "  else if (action === 'block') { console.log(JSON.stringify({ decision: 'block', reason: 'blocked-by-json' })); }",
    "  else if (action === 'exit2') { console.log('exit-two-reason'); process.exit(2); }",
    "});",
  ]
  let builder = StringBuilder()
  for line in lines {
    builder.write_string(line)
    builder.write_string("\n")
  }
  builder.to_string()
}

fn hooks_api_cmd(script : String, action : String, log : String) -> Json {
  hooks_api_obj([
    ("type", Json::string("command")),
    (
      "command",
      Json::string("node \"" + script + "\" " + action + " \"" + log + "\""),
    ),
  ])
}

fn hooks_api_group(script : String, action : String, log : String) -> Json {
  hooks_api_obj([
    ("hooks", Json::array([hooks_api_cmd(script, action, log)])),
  ])
}

fn hooks_api_config(events : Array[(String, Json)]) -> String {
  hooks_api_obj([
    ("hooks", hooks_api_obj([
      ("enabled", Json::boolean(true)),
      ("timeoutMs", hooks_api_num(30000)),
      ("events", hooks_api_obj(events)),
    ])),
  ]).stringify()
}

async test "session start and user prompt hooks enforce trust block context and audit" {
  let root = @fs.tmpdir(prefix="moder-hooks-api-root-")
  let workspace = @fs.tmpdir(prefix="moder-hooks-api-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let moder_dir = @platform.path_join(workspace_norm, ".moder")
  @fs.mkdir(moder_dir, recursive=true, allow_existing=true)
  let script = @platform.path_join(moder_dir, "hook_action.cjs")
  @fs.write_text(script, hooks_api_script())
  let log = @platform.path_join(moder_dir, "hook.log")
  let hooks_file = @platform.path_join(moder_dir, "hooks.json")
  @fs.write_text(
    hooks_file,
    hooks_api_config([
      ("SessionStart", Json::array([hooks_api_group(script, "allow", log)])),
      ("UserPromptSubmit", Json::array([hooks_api_group(script, "allow", log)])),
    ]),
  )
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, ws_init_request(1, workspace_norm))
  let _ = run_line(server, ws_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cfg\",\"sessionId\":\"sess_untrusted\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let untrusted_start = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_untrusted\",\"input\":{\"text\":\"untrusted prompt\"}}}",
  )
  @test.assert_eq(match json_field(untrusted_start, "result").stringify().is_empty() { true => false; _ => true }, true)
  let untrusted_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected untrusted pending job")
  }
  @test.assert_eq(untrusted_job.system_text.contains("Hook context:"), false)
  let mut untrusted_audits = 0
  for event in server.events("sess_untrusted") {
    if event.method_name == "hook/audited" {
      untrusted_audits = untrusted_audits + 1
    }
  }
  @test.assert_eq(untrusted_audits, 0)
  @test.assert_eq(try @fs.exists(log) catch { _ => false }, false)

  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"workspace/configure\",\"params\":{\"hooksTrusted\":true}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cfg\",\"sessionId\":\"sess_hooked\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let mut session_start_audit = false
  for event in server.events("sess_hooked") {
    if event.method_name == "hook/audited" {
      let event_name = json_string_field(event.data, "event")
      let status = json_string_field(event.data, "status")
      if event_name == "SessionStart" && status == "allowed" {
        session_start_audit = true
      }
    }
  }
  @test.assert_eq(session_start_audit, true)
  @test.assert_eq(server.consume_hook_contexts("sess_hooked"), ["CTX_SessionStart"])
  @test.assert_eq(server.consume_hook_contexts("sess_hooked").length(), 0)
  let start = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_hooked\",\"input\":{\"text\":\"hello-hook\"}}}",
  )
  @test.assert_eq(json_field(json_field(start, "result"), "accepted"), Json::boolean(true))
  let job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected hooked pending job")
  }
  @test.assert_eq(job.system_text.contains("Hook context:\nCTX_UserPromptSubmit"), true)
  let mut prompt_audit = false
  for event in server.events("sess_hooked") {
    if event.method_name == "hook/audited" {
      if json_string_field(event.data, "event") == "UserPromptSubmit" &&
        json_string_field(event.data, "status") == "allowed" {
        prompt_audit = true
      }
    }
  }
  @test.assert_eq(prompt_audit, true)
  let log_text = try @fs.read_text(log) catch { _ => "" }
  @test.assert_eq(log_text.contains("\"prompt\":\"hello-hook\""), true)
  @test.assert_eq(log_text.contains("\"hook_event_name\":\"SessionStart\""), true)

  @fs.write_text(
    hooks_file,
    hooks_api_config([
      ("UserPromptSubmit", Json::array([hooks_api_group(script, "block", log)])),
      ("SessionStart", Json::array([hooks_api_group(script, "allow", log)])),
    ]),
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cfg\",\"sessionId\":\"sess_blocked\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let _ = server.consume_hook_contexts("sess_blocked")
  let blocked = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_blocked\",\"input\":{\"text\":\"block me\"}}}",
  )
  @test.assert_eq(json_error_code(blocked), -32011)
  @test.assert_eq(json_string_field(json_error(blocked), "message"), "hook_blocked: UserPromptSubmit hook rejected the prompt")
  @test.assert_eq(
    json_string_field(json_field(json_error(blocked), "data"), "hook"),
    "UserPromptSubmit",
  )
  @test.assert_eq(
    json_string_field(json_field(json_error(blocked), "data"), "reason"),
    "blocked-by-json",
  )
  @test.assert_eq(server.take_pending_turn() is None, true)
  let mut blocked_audit = false
  for event in server.events("sess_blocked") {
    if event.method_name == "hook/audited" {
      if json_string_field(event.data, "event") == "UserPromptSubmit" &&
        json_string_field(event.data, "status") == "blocked" &&
        json_string_field(event.data, "reason") == "blocked-by-json" {
        blocked_audit = true
      }
    }
  }
  @test.assert_eq(blocked_audit, true)

  @fs.write_text(hooks_file, "{not-json")
  let malformed_create = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cfg\",\"sessionId\":\"sess_malformed\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  @test.assert_eq(json_field(malformed_create, "result").stringify().is_empty(), false)
  let mut malformed_audits = 0
  for event in server.events("sess_malformed") {
    if event.method_name == "hook/audited" {
      malformed_audits = malformed_audits + 1
    }
  }
  @test.assert_eq(malformed_audits, 0)
  let malformed_start = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_malformed\",\"input\":{\"text\":\"still works\"}}}",
  )
  @test.assert_eq(json_field(json_field(malformed_start, "result"), "accepted"), Json::boolean(true))
  let malformed_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected malformed-config pending job")
  }
  @test.assert_eq(malformed_job.system_text.contains("Hook context:"), false)
}

async test "retry and edit keep user prompt hook audits and monotonic notifications" {
  let root = @fs.tmpdir(prefix="moder-hooks-rewrite-root-")
  let workspace = @fs.tmpdir(prefix="moder-hooks-rewrite-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let moder_dir = @platform.path_join(workspace_norm, ".moder")
  @fs.mkdir(moder_dir, recursive=true, allow_existing=true)
  let script = @platform.path_join(moder_dir, "hook_action.cjs")
  @fs.write_text(script, hooks_api_script())
  let log = @platform.path_join(moder_dir, "hook.log")
  let hooks_file = @platform.path_join(moder_dir, "hooks.json")
  @fs.write_text(
    hooks_file,
    hooks_api_config([
      ("UserPromptSubmit", Json::array([hooks_api_group(script, "allow", log)])),
    ]),
  )
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, ws_init_request(1, workspace_norm))
  let _ = run_line(server, ws_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"workspace/configure\",\"params\":{\"hooksTrusted\":true}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cfg\",\"sessionId\":\"sess_rewrite\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let first = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_rewrite\",\"input\":{\"text\":\"第一轮\"}}}",
  )
  let first_turn = json_string_field(json_field(first, "result"), "turnId")
  let first_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected first pending job")
  }
  @test.assert_eq(
    first_job.system_text.contains("Hook context:\nCTX_UserPromptSubmit"),
    true,
  )
  let _ = server.take_pending_notifications()
  let _ = server.emit_event(
    "sess_rewrite",
    first_job.session_generation,
    "turn/started",
    hooks_api_obj([
      ("turnId", Json::string(first_turn)),
      ("startedAt", @protocol.json_uint(@env.now())),
      ("inputText", Json::string("第一轮")),
    ]),
  )
  server.complete_turn_for("sess_rewrite", first_turn, first_job.session_generation)
  let second = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_rewrite\",\"input\":{\"text\":\"第二轮\"}}}",
  )
  let second_turn = json_string_field(json_field(second, "result"), "turnId")
  let second_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected second pending job")
  }
  let _ = server.take_pending_notifications()
  let _ = server.emit_event(
    "sess_rewrite",
    second_job.session_generation,
    "turn/started",
    hooks_api_obj([
      ("turnId", Json::string(second_turn)),
      ("startedAt", @protocol.json_uint(@env.now())),
      ("inputText", Json::string("第二轮")),
    ]),
  )
  server.complete_turn_for("sess_rewrite", second_turn, second_job.session_generation)

  let before_events = server.events("sess_rewrite")
  let mut prefix_len = 0
  let mut found_first_start = false
  while prefix_len < before_events.length() {
    if before_events[prefix_len].method_name == "turn/started" &&
      json_string_field(before_events[prefix_len].data, "turnId") == first_turn {
      found_first_start = true
      break
    }
    prefix_len = prefix_len + 1
  }
  @test.assert_eq(found_first_start, true)

  let retry = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"turn/retry\",\"params\":{\"sessionId\":\"sess_rewrite\",\"turnId\":\"" +
    first_turn +
    "\"}}",
  )
  let retry_turn = json_string_field(json_field(retry, "result"), "turnId")
  let retry_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected retry pending job")
  }
  @test.assert_eq(retry_job.text, "第一轮")
  @test.assert_eq(retry_job.turn_id, retry_turn)
  @test.assert_eq(
    retry_job.system_text.contains("Hook context:\nCTX_UserPromptSubmit"),
    true,
  )
  let after_retry = server.events("sess_rewrite")
  @test.assert_eq(after_retry.length(), prefix_len + 1)
  for index in 0..<prefix_len {
    @test.assert_eq(after_retry[index].to_json(), before_events[index].to_json())
  }
  let retry_seq = before_events[before_events.length() - 1].seq + 1
  @test.assert_eq(after_retry[prefix_len].seq, retry_seq)
  @test.assert_eq(after_retry[after_retry.length() - 1].method_name, "hook/audited")
  @test.assert_eq(
    json_string_field(after_retry[after_retry.length() - 1].data, "event"),
    "UserPromptSubmit",
  )
  @test.assert_eq(
    json_string_field(after_retry[after_retry.length() - 1].data, "status"),
    "allowed",
  )
  @test.assert_eq(
    json_number_field(after_retry[after_retry.length() - 1].data, "exitCode"),
    0.0,
  )
  @test.assert_eq(
    json_number_field(after_retry[after_retry.length() - 1].data, "durationMs") >= 0.0,
    true,
  )
  let mut stale_turn_events = 0
  for event in after_retry {
    if event.method_name == "turn/started" {
      stale_turn_events = stale_turn_events + 1
    }
  }
  @test.assert_eq(stale_turn_events, 0)
  let retry_notes = server.take_pending_notifications()
  @test.assert_eq(retry_notes.length(), 1)
  @test.assert_eq(json_string_field(retry_notes[0], "method"), "hook/audited")
  let retry_note_params = json_field(retry_notes[0], "params")
  @test.assert_eq(
    json_number_field(retry_note_params, "seq"),
    retry_seq.to_double(),
  )
  @test.assert_eq(json_string_field(retry_note_params, "status"), "allowed")
  let _ = server.emit_event(
    "sess_rewrite",
    retry_job.session_generation,
    "turn/started",
    hooks_api_obj([
      ("turnId", Json::string(retry_turn)),
      ("startedAt", @protocol.json_uint(@env.now())),
      ("inputText", Json::string("第一轮")),
    ]),
  )
  server.complete_turn_for("sess_rewrite", retry_turn, retry_job.session_generation)

  let edit = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"turn/edit\",\"params\":{\"sessionId\":\"sess_rewrite\",\"turnId\":\"" +
    retry_turn +
    "\",\"newText\":\"改过的输入\"}}",
  )
  let edit_turn = json_string_field(json_field(edit, "result"), "turnId")
  let edit_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected edit pending job")
  }
  @test.assert_eq(edit_job.text, "改过的输入")
  @test.assert_eq(edit_job.turn_id, edit_turn)
  let after_edit = server.events("sess_rewrite")
  @test.assert_eq(after_edit.length(), prefix_len + 2)
  @test.assert_eq(after_edit[prefix_len].method_name, "hook/audited")
  @test.assert_eq(after_edit[prefix_len + 1].method_name, "hook/audited")
  @test.assert_eq(
    json_string_field(after_edit[prefix_len + 1].data, "status"),
    "allowed",
  )
  for index in 0..<(prefix_len + 1) {
    @test.assert_eq(after_edit[index].to_json(), after_retry[index].to_json())
  }
  let edit_seq = after_retry[after_retry.length() - 1].seq + 1
  @test.assert_eq(after_edit[prefix_len + 1].seq, edit_seq)
  let edit_notes = server.take_pending_notifications()
  @test.assert_eq(edit_notes.length(), 1)
  @test.assert_eq(
    json_number_field(json_field(edit_notes[0], "params"), "seq"),
    edit_seq.to_double(),
  )
  let _ = server.emit_event(
    "sess_rewrite",
    edit_job.session_generation,
    "turn/started",
    hooks_api_obj([
      ("turnId", Json::string(edit_turn)),
      ("startedAt", @protocol.json_uint(@env.now())),
      ("inputText", Json::string("改过的输入")),
    ]),
  )
  server.complete_turn_for("sess_rewrite", edit_turn, edit_job.session_generation)

  @fs.write_text(
    hooks_file,
    hooks_api_config([
      ("UserPromptSubmit", Json::array([hooks_api_group(script, "block", log)])),
    ]),
  )
  let before_block = server.events("sess_rewrite")
  let before_block_len = before_block.length()
  let blocked_retry = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"turn/retry\",\"params\":{\"sessionId\":\"sess_rewrite\",\"turnId\":\"" +
    edit_turn +
    "\"}}",
  )
  @test.assert_eq(json_error_code(blocked_retry), -32011)
  @test.assert_eq(
    json_string_field(json_field(json_error(blocked_retry), "data"), "hook"),
    "UserPromptSubmit",
  )
  @test.assert_eq(
    json_string_field(json_field(json_error(blocked_retry), "data"), "reason"),
    "blocked-by-json",
  )
  @test.assert_eq(server.take_pending_turn() is None, true)
  let after_block = server.events("sess_rewrite")
  @test.assert_eq(after_block.length(), before_block_len + 1)
  @test.assert_eq(after_block[after_block.length() - 1].method_name, "hook/audited")
  @test.assert_eq(
    json_string_field(after_block[after_block.length() - 1].data, "status"),
    "blocked",
  )
  @test.assert_eq(
    json_string_field(after_block[after_block.length() - 1].data, "reason"),
    "blocked-by-json",
  )
  let mut kept_edit_start = false
  for event in after_block {
    if event.method_name == "turn/started" &&
      json_string_field(event.data, "turnId") == edit_turn {
      kept_edit_start = true
    }
  }
  @test.assert_eq(kept_edit_start, true)
  let block_notes = server.take_pending_notifications()
  @test.assert_eq(block_notes.length(), 1)
  @test.assert_eq(
    json_number_field(json_field(block_notes[0], "params"), "seq"),
    after_block[after_block.length() - 1].seq.to_double(),
  )
  @test.assert_eq(
    json_string_field(json_field(block_notes[0], "params"), "status"),
    "blocked",
  )
}
