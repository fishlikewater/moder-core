fn bg_init_line(workspace_norm : String) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_bg\",\"root\":\"" +
  workspace_norm +
  "\"}}}"
}

fn bg_provider_line(port : Int) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
  port.to_string() +
  "/v1\",\"apiKey\":\"sk-test-bg\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}"
}

fn bg_event_string(event : @session.SessionEvent, key : String) -> String {
  match event.data {
    Object(map) =>
      match map.get(key) {
        Some(String(value)) => value
        _ => ""
      }
    _ => ""
  }
}

fn bg_background_status(
  server : @protocol.Server,
  session_id : String,
  job_id : String,
) -> String {
  let mut status = ""
  for event in server.events(session_id) {
    if event.method_name == "background/updated" &&
      bg_event_string(event, "id") == job_id {
      status = bg_event_string(event, "status")
    }
  }
  status
}

fn bg_latest_event_by_status(
  server : @protocol.Server,
  session_id : String,
  status : String,
) -> @session.SessionEvent? {
  let mut found : @session.SessionEvent? = None
  for event in server.events(session_id) {
    if event.method_name == "background/updated" &&
      bg_event_string(event, "status") == status {
      found = Some(event)
    }
  }
  found
}

async test "derived actor sessions emit background events and cascade cancel cleanup" {
  let root = @fs.tmpdir(prefix="moder-actor-protocol-root-")
  let workspace = @fs.tmpdir(prefix="moder-actor-protocol-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    root,
    true,
  )
  let _ = run_line(server, bg_init_line(workspace_norm))
  let _ = run_line(server, bg_provider_line(1))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_act_parent\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_act_child\",\"title\":\"子代理任务\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"background\",\"parentSessionId\":\"sess_act_parent\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_act_orphan\",\"title\":\"孤立子代理\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"subagent\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_act_parent\",\"input\":{\"text\":\"parent turn\"}}}",
  )
  let parent_job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected parent job")
  }
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_act_child\",\"input\":{\"text\":\"child turn\"}}}",
  )
  let child_job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected child job")
  }
  let _ = server.begin_derived_turn_background(
    "sess_act_child",
    child_job.turn_id,
    child_job.session_generation,
  )
  let running = match bg_latest_event_by_status(server, "sess_act_parent", "running") {
    Some(event) => event
    None => fail("expected parent running event for derived actor")
  }
  assert_eq(bg_event_string(running, "kind"), "subagent")
  assert_eq(bg_event_string(running, "id"), "sess_act_child")
  assert_eq(bg_event_string(running, "parentTurnId"), parent_job.turn_id)
  assert_eq(bg_event_string(running, "summary"), "子代理任务")
  server.finish_derived_turn_background("sess_act_child", "completed")
  assert_eq(
    bg_background_status(server, "sess_act_parent", "sess_act_child"),
    "completed",
  )
  server.complete_turn_for(
    "sess_act_child",
    child_job.turn_id,
    child_job.session_generation,
  )
  assert_eq(
    bg_background_status(server, "sess_act_parent", "sess_act_orphan"),
    "",
  )

  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_act_orphan\",\"input\":{\"text\":\"orphan turn\"}}}",
  )
  let orphan_job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected orphan job")
  }
  let _ = server.begin_derived_turn_background(
    "sess_act_orphan",
    orphan_job.turn_id,
    orphan_job.session_generation,
  )
  let orphan_running = match bg_latest_event_by_status(
    server,
    "sess_act_orphan",
    "running",
  ) {
    Some(event) => event
    None => fail("expected orphan self running event")
  }
  assert_eq(bg_event_string(orphan_running, "kind"), "subagent")
  assert_eq(bg_event_string(orphan_running, "id"), "sess_act_orphan")
  assert_eq(bg_event_string(orphan_running, "parentTurnId"), "")
  server.finish_derived_turn_background("sess_act_orphan", "failed")
  assert_eq(
    bg_background_status(server, "sess_act_orphan", "sess_act_orphan"),
    "failed",
  )
  server.complete_turn_for(
    "sess_act_orphan",
    orphan_job.turn_id,
    orphan_job.session_generation,
  )

  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_act_child\",\"input\":{\"text\":\"child turn 2\"}}}",
  )
  let child_job2 = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected child job 2")
  }
  let _ = server.begin_derived_turn_background(
    "sess_act_child",
    child_job2.turn_id,
    child_job2.session_generation,
  )
  let interrupt_child = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"turn/interrupt\",\"params\":{\"sessionId\":\"sess_act_child\",\"turnId\":\"" +
    child_job2.turn_id +
    "\"}}",
  )
  assert_eq(
    json_field(json_field(interrupt_child, "result"), "interrupted"),
    Json::boolean(true),
  )
  server.finish_derived_turn_background("sess_act_child", "cancelled")
  assert_eq(
    bg_background_status(server, "sess_act_parent", "sess_act_child"),
    "cancelled",
  )
  assert_eq(
    server.is_turn_cancelled("sess_act_child", child_job2.turn_id),
    true,
  )
  server.complete_turn_for(
    "sess_act_child",
    child_job2.turn_id,
    child_job2.session_generation,
  )

  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_act_child\",\"input\":{\"text\":\"child turn 3\"}}}",
  )
  let child_job3 = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected child job 3")
  }
  let _ = server.begin_derived_turn_background(
    "sess_act_child",
    child_job3.turn_id,
    child_job3.session_generation,
  )
  let parent_events_before_unknown = server.events("sess_act_parent").length()
  server.process_line(
    "{\"jsonrpc\":\"2.0\",\"method\":\"request/cancel\",\"params\":{\"id\":\"bg_unknown\",\"reason\":\"noop\"}}",
  )
  assert_eq(
    server.events("sess_act_parent").length(),
    parent_events_before_unknown,
  )
  assert_eq(
    bg_background_status(server, "sess_act_parent", "sess_act_child"),
    "running",
  )
  assert_eq(
    server.is_turn_cancelled("sess_act_child", child_job3.turn_id),
    false,
  )
  server.process_line(
    "{\"jsonrpc\":\"2.0\",\"method\":\"request/cancel\",\"params\":{\"id\":\"sess_act_child\",\"reason\":\"actor_stop\"}}",
  )
  assert_eq(
    bg_background_status(server, "sess_act_parent", "sess_act_child"),
    "cancelled",
  )
  assert_eq(
    server.is_turn_cancelled("sess_act_child", child_job3.turn_id),
    true,
  )
  server.complete_turn_for(
    "sess_act_child",
    child_job3.turn_id,
    child_job3.session_generation,
  )

  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_act_child\",\"input\":{\"text\":\"child turn 4\"}}}",
  )
  let child_job4 = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected child job 4")
  }
  let _ = server.begin_derived_turn_background(
    "sess_act_child",
    child_job4.turn_id,
    child_job4.session_generation,
  )
  let interrupt_parent = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"turn/interrupt\",\"params\":{\"sessionId\":\"sess_act_parent\",\"turnId\":\"" +
    parent_job.turn_id +
    "\"}}",
  )
  assert_eq(
    json_field(json_field(interrupt_parent, "result"), "interrupted"),
    Json::boolean(true),
  )
  assert_eq(
    bg_background_status(server, "sess_act_parent", "sess_act_child"),
    "cancelled",
  )
  assert_eq(
    server.is_turn_cancelled("sess_act_child", child_job4.turn_id),
    true,
  )
  server.complete_turn_for(
    "sess_act_child",
    child_job4.turn_id,
    child_job4.session_generation,
  )

  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_act_child\",\"input\":{\"text\":\"child turn 5\"}}}",
  )
  let child_job5 = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected child job 5")
  }
  let _ = server.begin_derived_turn_background(
    "sess_act_child",
    child_job5.turn_id,
    child_job5.session_generation,
  )
  let delete_child = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"session/delete\",\"params\":{\"sessionId\":\"sess_act_child\"}}",
  )
  assert_eq(
    json_field(json_field(delete_child, "result"), "deleted"),
    Json::boolean(true),
  )
  assert_eq(
    bg_background_status(server, "sess_act_parent", "sess_act_child"),
    "cancelled",
  )
  let missing_child = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":16,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_act_child\"}}",
  )
  assert_eq(json_error_code(missing_child), @protocol.err_session_not_found)

  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":17,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_act_child2\",\"title\":\"第二子代理\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"subagent\",\"parentSessionId\":\"sess_act_parent\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":18,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_act_child2\",\"input\":{\"text\":\"child2 turn\"}}}",
  )
  let child2_job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected child2 job")
  }
  let _ = server.begin_derived_turn_background(
    "sess_act_child2",
    child2_job.turn_id,
    child2_job.session_generation,
  )
  let delete_parent = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":19,\"method\":\"session/delete\",\"params\":{\"sessionId\":\"sess_act_parent\"}}",
  )
  assert_eq(
    json_field(json_field(delete_parent, "result"), "deleted"),
    Json::boolean(true),
  )
  assert_eq(
    server.is_turn_cancelled("sess_act_child2", child2_job.turn_id),
    true,
  )
  let child2_alive = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":20,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_act_child2\"}}",
  )
  assert_eq(
    json_string_field(
      json_field(json_field(child2_alive, "result"), "session"),
      "sessionId",
    ),
    "sess_act_child2",
  )
}

fn bg_job_id_for_summary(server : @protocol.Server, summary : String) -> String {
  let mut found = ""
  for key, job in server.background_jobs {
    if job.summary == summary {
      found = key
    }
  }
  found
}

async test "background shell carries sandbox policy and cancels process tree" {
  let root = @fs.tmpdir(prefix="moder-sandbox-bg-root-")
  let workspace = @fs.tmpdir(prefix="moder-sandbox-bg-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, bg_init_line(workspace_norm))
  let _ = run_line(server, bg_provider_line(1))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_bg_sandbox\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let session_id = "sess_bg_sandbox"
  let generation = match server.session_generations.get(session_id) {
    Some(value) => value
    None => fail("missing session generation")
  }
  let spec = @platform.resolve_sandbox_shell()
  let is_ps = spec.program.to_lower().contains("powershell") ||
    spec.program.to_lower().contains("pwsh")
  let policy : @permissions.ExecutionPolicy = {
    filesystem: "workspace",
    network: "deny",
    process: "restricted",
    environment: "stripped",
    sandbox: "platform",
    max_output_bytes: 65536,
    max_duration_ms: 20000,
    max_processes: 8,
  }
  let marker = @platform.path_join(workspace, "sandbox-bg.txt")
  let marker_os = @platform.to_os_path(marker).replace_all(old="'", new="''")
  let marker_target = if @platform.platform_sandbox_capability().kind ==
    "linux-bubblewrap" {
    "/workspace/sandbox-bg.txt"
  } else {
    marker_os
  }
  let command = if is_ps {
    "Start-Sleep -Milliseconds 150; Write-Output 'bg-sandbox-ok'; Set-Content -Path '" +
    marker_target +
    "' -Value 'sandbox-bg' -Encoding UTF8"
  } else {
    "sleep 0.15; printf 'bg-sandbox-ok\\n'; printf 'sandbox-bg' > '" +
    marker_target +
    "'"
  }
  if @platform.sandbox_available() {
    let configured = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"sandbox\":\"platform\",\"filesystem\":\"workspace\",\"network\":\"deny\",\"process\":\"restricted\",\"environment\":\"stripped\",\"maxOutputBytes\":65536,\"maxDurationMs\":20000,\"maxProcesses\":8}}}",
    )
    assert_eq(
      json_field(json_field(configured, "result"), "applied"),
      Json::boolean(true),
    )
    assert_eq(server.execution_policy().sandbox, "platform")
    let (started, start_error) = server.start_background_shell(
      session_id,
      generation,
      "",
      command,
    )
    assert_eq(start_error, None)
    assert_true(started is Some(_))
    let job_id = bg_job_id_for_summary(server, command)
    assert_true(!job_id.is_empty())
    let job = match server.background_jobs.get(job_id) {
      Some(value) => value
      None => fail("missing sandbox background job")
    }
    let mut completed = false
    let mut attempts = 0
    while !completed && attempts < 500 {
      server.poll_background_jobs()
      if bg_background_status(server, session_id, job_id) == "completed" {
        completed = true
      } else {
        @async.sleep(10)
        attempts += 1
      }
    }
    if !completed {
      let status = bg_background_status(server, session_id, job_id)
      let artifact = try @fs.read_text(job.artifact_path) catch { _ => "" }
      fail(
        "background sandbox job did not complete: status=" +
        status +
        " artifact=" +
        artifact +
        " program=" +
        spec.program +
        " workspace=" +
        workspace_norm,
      )
    }
    assert_true(@fs.read_text(marker).contains("sandbox-bg"))
    assert_true(@fs.read_text(job.artifact_path).contains("bg-sandbox-ok"))

    let cancel_marker = @platform.path_join(workspace, "sandbox-bg-cancel.txt")
    let cancel_os = @platform.to_os_path(cancel_marker).replace_all(old="'", new="''")
    let cancel_target = if @platform.platform_sandbox_capability().kind ==
      "linux-bubblewrap" {
      "/workspace/sandbox-bg-cancel.txt"
    } else {
      cancel_os
    }
    let cancel_command = if is_ps {
      "Start-Sleep -Seconds 2; Set-Content -Path '" + cancel_target + "' -Value 'alive'"
    } else {
      "sleep 2; printf alive > '" + cancel_target + "'"
    }
    let (cancel_started, cancel_error) = server.start_background_shell(
      session_id,
      generation,
      "",
      cancel_command,
    )
    assert_eq(cancel_error, None)
    assert_true(cancel_started is Some(_))
    let cancel_id = bg_job_id_for_summary(server, cancel_command)
    assert_true(!cancel_id.is_empty())
    @async.sleep(300)
    assert_true(server.cancel_background_job(cancel_id, "test_cancel"))
    assert_eq(
      bg_background_status(server, session_id, cancel_id),
      "cancelled",
    )
    @async.sleep(2200)
    assert_false(@fs.exists(cancel_marker))
  } else {
    let original = @env.get_env_var("MODER_SANDBOX_FORCE_UNAVAILABLE")
    @env.set_env_var("MODER_SANDBOX_FORCE_UNAVAILABLE", "1")
    defer {
      match original {
        Some(value) => @env.set_env_var("MODER_SANDBOX_FORCE_UNAVAILABLE", value)
        None => @env.unset_env_var("MODER_SANDBOX_FORCE_UNAVAILABLE")
      }
    }
    assert_true(server.set_execution_policy(policy))
    let (started, start_error) = server.start_background_shell(
      session_id,
      generation,
      "",
      command,
    )
    assert_eq(started, None)
    match start_error {
      Some(message) => assert_true(message.has_prefix("sandbox_unavailable: "))
      None => fail("unavailable sandbox must not start a background shell")
    }
    assert_false(@fs.exists(marker))
  }
}

fn bg_contains_event_error(
  server : @protocol.Server,
  session_id : String,
  job_id : String,
  prefix : String,
) -> Bool {
  let mut found = false
  for event in server.events(session_id) {
    if event.method_name == "background/updated" &&
      bg_event_string(event, "id") == job_id &&
      bg_event_string(event, "error").has_prefix(prefix) {
      found = true
    }
  }
  found
}

fn bg_job_error(
  server : @protocol.Server,
  session_id : String,
  job_id : String,
) -> String {
  let mut error = ""
  for event in server.events(session_id) {
    if event.method_name == "background/updated" &&
      bg_event_string(event, "id") == job_id {
      let current = bg_event_string(event, "error")
      if !current.is_empty() {
        error = current
      }
    }
  }
  error
}

fn bg_event_has_truncated(
  server : @protocol.Server,
  session_id : String,
  job_id : String,
) -> Bool {
  let mut found = false
  for event in server.events(session_id) {
    if event.method_name == "background/updated" &&
      bg_event_string(event, "id") == job_id {
      match event.data {
        Object(map) =>
          match map.get("truncated") {
            Some(True) => found = true
            _ => ()
          }
        _ => ()
      }
    }
  }
  found
}

async fn bg_wait_terminal_status(
  server : @protocol.Server,
  session_id : String,
  job_id : String,
  expected : String,
  attempts : Int,
) -> Bool {
  let mut count = 0
  while count < attempts {
    server.poll_background_jobs()
    let status = bg_background_status(server, session_id, job_id)
    if status == expected {
      return true
    }
    @async.sleep(15)
    count += 1
  }
  false
}

fn bg_quote_path(value : String) -> String {
  "'" + value.replace_all(old="'", new="''") + "'"
}

async test "ordinary background shell enforces timeout output and cancellation limits" {
  let root = @fs.tmpdir(prefix="moder-bg-limits-root-")
  let workspace = @fs.tmpdir(prefix="moder-bg-limits-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, bg_init_line(workspace_norm))
  let _ = run_line(server, bg_provider_line(1))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_bg_limits\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let session_id = "sess_bg_limits"
  let generation = match server.session_generations.get(session_id) {
    Some(value) => value
    None => fail("missing session generation")
  }
  let spec = @platform.resolve_shell()
  let lower = spec.program.to_lower()
  let is_ps = lower.contains("powershell") || lower.contains("pwsh")

  let configured = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"sandbox\":\"none\",\"network\":\"approval\",\"process\":\"restricted\",\"environment\":\"inherited\",\"maxOutputBytes\":128,\"maxDurationMs\":5000,\"maxProcesses\":16}}}",
  )
  assert_eq(
    json_field(json_field(configured, "result"), "applied"),
    Json::boolean(true),
  )
  assert_eq(
    json_string_field(
      json_field(json_field(configured, "result"), "executionEnforcement"),
      "mode",
    ),
    "ordinary",
  )

  let ok_command = if is_ps {
    "Write-Output 'bg-limit-ok'"
  } else {
    "printf 'bg-limit-ok\\n'"
  }
  let (ok_started, ok_error) = server.start_background_shell(
    session_id,
    generation,
    "",
    ok_command,
  )
  assert_eq(ok_error, None)
  assert_true(ok_started is Some(_))
  let ok_id = bg_job_id_for_summary(server, ok_command)
  if !bg_wait_terminal_status(server, session_id, ok_id, "completed", 500) {
    fail(
      "ordinary shell did not complete: status=" +
      bg_background_status(server, session_id, ok_id) +
      ", error=" + bg_job_error(server, session_id, ok_id),
    )
  }
  let ok_job = match server.background_jobs.get(ok_id) {
    Some(_) => fail("completed background job must be removed")
    None => ()
  }
  let _ = ok_job
  let mut ok_artifact = ""
  for event in server.events(session_id) {
    if event.method_name == "background/updated" && bg_event_string(event, "id") == ok_id {
      ok_artifact = bg_event_string(event, "status")
    }
  }
  assert_eq(ok_artifact, "completed")

  let noisy_command = if is_ps {
    "$out='A'*64; $err='B'*64; for ($i=0; $i -lt 120; $i++) { [Console]::Out.Write($out); [Console]::Error.Write($err) }; Start-Sleep -Milliseconds 1200"
  } else {
    "i=0; while [ $i -lt 120 ]; do printf '%064d' 0; printf '%064d' 1 >&2; i=$((i+1)); done; sleep 1.2"
  }
  let (noisy_started, noisy_error) = server.start_background_shell(
    session_id,
    generation,
    "",
    noisy_command,
  )
  assert_eq(noisy_error, None)
  assert_true(noisy_started is Some(_))
  let noisy_id = bg_job_id_for_summary(server, noisy_command)
  let noisy_artifact_path = match server.background_jobs.get(noisy_id) {
    Some(job) => job.artifact_path
    None => fail("missing noisy background job")
  }
  assert_true(bg_wait_terminal_status(server, session_id, noisy_id, "failed", 300))
  assert_true(bg_contains_event_error(server, session_id, noisy_id, "output_limit:"))
  assert_true(bg_event_has_truncated(server, session_id, noisy_id))
  assert_false(server.background_jobs.contains(noisy_id))
  let noisy_bytes = try @fs.read_binary(@platform.to_os_path(noisy_artifact_path)) catch {
    _ => Bytes::from_array([])
  }
  assert_true(noisy_bytes.length() <= 128)

  let timeout_cfg = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"maxOutputBytes\":4096,\"maxDurationMs\":450}}}",
  )
  assert_eq(
    json_field(json_field(timeout_cfg, "result"), "applied"),
    Json::boolean(true),
  )
  let sleep_command = if is_ps { "Start-Sleep -Seconds 5" } else { "sleep 5" }
  let (timeout_started, timeout_error) = server.start_background_shell(
    session_id,
    generation,
    "",
    sleep_command,
  )
  assert_eq(timeout_error, None)
  assert_true(timeout_started is Some(_))
  let timeout_id = bg_job_id_for_summary(server, sleep_command)
  assert_true(bg_wait_terminal_status(server, session_id, timeout_id, "failed", 300))
  assert_true(bg_contains_event_error(server, session_id, timeout_id, "timeout:"))
  assert_false(server.background_jobs.contains(timeout_id))

  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"maxDurationMs\":5000}}}",
  )
  let started_marker = @platform.path_join(workspace, "bg-cancel-started.txt")
  let late_marker = @platform.path_join(workspace, "bg-cancel-late.txt")
  let cancel_command = if is_ps {
    "Set-Content -Path " +
    bg_quote_path(@platform.to_os_path(started_marker)) +
    " -Value 'started' -Encoding UTF8; Start-Sleep -Seconds 2; Set-Content -Path " +
    bg_quote_path(@platform.to_os_path(late_marker)) +
    " -Value 'late' -Encoding UTF8"
  } else {
    "printf started > " +
    bg_quote_path(@platform.to_os_path(started_marker)) +
    "; sleep 2; printf late > " +
    bg_quote_path(@platform.to_os_path(late_marker))
  }
  let (cancel_started, cancel_error) = server.start_background_shell(
    session_id,
    generation,
    "",
    cancel_command,
  )
  assert_eq(cancel_error, None)
  assert_true(cancel_started is Some(_))
  let cancel_id = bg_job_id_for_summary(server, cancel_command)
  let mut waited = 0
  while !@fs.exists(@platform.to_os_path(started_marker)) && waited < 100 {
    @async.sleep(20)
    waited += 1
  }
  assert_true(server.cancel_background_job(cancel_id, "test_cancel"))
  assert_eq(bg_background_status(server, session_id, cancel_id), "cancelled")
  @async.sleep(2100)
  assert_false(@fs.exists(@platform.to_os_path(late_marker)))

  let original = @env.get_env_var("MODER_TEST_FAIL_PROCESS_TREE_CLEANUP")
  @env.set_env_var("MODER_TEST_FAIL_PROCESS_TREE_CLEANUP", "1")
  defer {
    match original {
      Some(value) =>
        @env.set_env_var("MODER_TEST_FAIL_PROCESS_TREE_CLEANUP", value)
      None => @env.unset_env_var("MODER_TEST_FAIL_PROCESS_TREE_CLEANUP")
    }
  }
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"maxDurationMs\":350}}}",
  )
  let (cleanup_started, cleanup_start_error) = server.start_background_shell(
    session_id,
    generation,
    "",
    sleep_command,
  )
  assert_eq(cleanup_start_error, None)
  assert_true(cleanup_started is Some(_))
  let cleanup_id = bg_job_id_for_summary(server, sleep_command)
  assert_true(bg_wait_terminal_status(server, session_id, cleanup_id, "failed", 300))
  assert_true(
    bg_contains_event_error(
      server,
      session_id,
      cleanup_id,
      "timeout:",
    ),
  )
  let mut saw_cleanup_failure = false
  for event in server.events(session_id) {
    if event.method_name == "background/updated" &&
      bg_event_string(event, "id") == cleanup_id &&
      bg_event_string(event, "error").contains("process_tree_cleanup_failed") {
      saw_cleanup_failure = true
    }
  }
  assert_true(saw_cleanup_failure)
}

async test "sandbox background shell enforces output timeout and cleanup reporting" {
  if !@platform.sandbox_available() {
    return
  }
  let root = @fs.tmpdir(prefix="moder-bg-sandbox-limits-root-")
  let workspace = @fs.tmpdir(prefix="moder-bg-sandbox-limits-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, bg_init_line(workspace_norm))
  let _ = run_line(server, bg_provider_line(1))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_bg_sandbox_limits\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
  )
  let session_id = "sess_bg_sandbox_limits"
  let generation = match server.session_generations.get(session_id) {
    Some(value) => value
    None => fail("missing sandbox limits session generation")
  }
  let spec = @platform.resolve_sandbox_shell()
  let lower = spec.program.to_lower()
  let is_ps = lower.contains("powershell") || lower.contains("pwsh")
  let configured = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"sandbox\":\"platform\",\"filesystem\":\"workspace\",\"network\":\"deny\",\"process\":\"restricted\",\"environment\":\"stripped\",\"maxOutputBytes\":128,\"maxDurationMs\":10000,\"maxProcesses\":4}}}",
  )
  assert_eq(
    json_field(json_field(configured, "result"), "applied"),
    Json::boolean(true),
  )

  let noisy_command = if is_ps {
    "for ($i=0; $i -lt 100; $i++) { Write-Output 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA' }"
  } else {
    "i=0; while [ $i -lt 100 ]; do printf '%064d\\n' 0; i=$((i+1)); done"
  }
  let (noisy_started, noisy_error) = server.start_background_shell(
    session_id,
    generation,
    "",
    noisy_command,
  )
  assert_eq(noisy_error, None)
  assert_true(noisy_started is Some(_))
  let noisy_id = bg_job_id_for_summary(server, noisy_command)
  let noisy_artifact_path = match server.background_jobs.get(noisy_id) {
    Some(job) => job.artifact_path
    None => fail("missing sandbox noisy job")
  }
  let noisy_terminal = bg_wait_terminal_status(
    server,
    session_id,
    noisy_id,
    "failed",
    400,
  )
  if !noisy_terminal {
    let artifact = try @fs.read_text(@platform.to_os_path(noisy_artifact_path)) catch {
      _ => ""
    }
    fail(
      "sandbox noisy job did not fail: status=" +
      bg_background_status(server, session_id, noisy_id) +
      " artifact=" +
      artifact,
    )
  }
  if !bg_contains_event_error(server, session_id, noisy_id, "output_limit:") {
    fail("sandbox noisy job failed for another reason: " + bg_job_error(server, session_id, noisy_id))
  }
  assert_true(bg_event_has_truncated(server, session_id, noisy_id))
  let noisy_bytes = try @fs.read_binary(@platform.to_os_path(noisy_artifact_path)) catch {
    _ => Bytes::from_array([])
  }
  assert_true(noisy_bytes.length() <= 128)

  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"maxOutputBytes\":4096,\"maxDurationMs\":450}}}",
  )
  let sleep_command = if is_ps { "Start-Sleep -Seconds 5" } else { "sleep 5" }
  let (timeout_started, timeout_error) = server.start_background_shell(
    session_id,
    generation,
    "",
    sleep_command,
  )
  assert_eq(timeout_error, None)
  assert_true(timeout_started is Some(_))
  let timeout_id = bg_job_id_for_summary(server, sleep_command)
  assert_true(bg_wait_terminal_status(server, session_id, timeout_id, "failed", 400))
  assert_true(bg_contains_event_error(server, session_id, timeout_id, "timeout:"))

  let original = @env.get_env_var("MODER_TEST_FAIL_PROCESS_TREE_CLEANUP")
  @env.set_env_var("MODER_TEST_FAIL_PROCESS_TREE_CLEANUP", "1")
  defer {
    match original {
      Some(value) =>
        @env.set_env_var("MODER_TEST_FAIL_PROCESS_TREE_CLEANUP", value)
      None => @env.unset_env_var("MODER_TEST_FAIL_PROCESS_TREE_CLEANUP")
    }
  }
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"maxDurationMs\":5000}}}",
  )
  let (cleanup_started, cleanup_error) = server.start_background_shell(
    session_id,
    generation,
    "",
    sleep_command,
  )
  assert_eq(cleanup_error, None)
  assert_true(cleanup_started is Some(_))
  let cleanup_id = bg_job_id_for_summary(server, sleep_command)
  @async.sleep(200)
  assert_true(server.cancel_background_job(cleanup_id, "cleanup_test"))
  assert_eq(bg_background_status(server, session_id, cleanup_id), "cancelled")
  let mut saw_cleanup_failure = false
  for event in server.events(session_id) {
    if event.method_name == "background/updated" &&
      bg_event_string(event, "id") == cleanup_id &&
      bg_event_string(event, "error").contains("process_tree_cleanup_failed") {
      saw_cleanup_failure = true
    }
  }
  assert_true(saw_cleanup_failure)
}
