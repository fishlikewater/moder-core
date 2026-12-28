async test "job API lists active work and reports missing jobs" {
  let server = new_test_server(true)
  let _ = run_line(server, init_request(1))
  let listed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"job/list\",\"params\":{}}",
  )
  let result = json_field(listed, "result")
  match json_field(result, "jobs") {
    Array(_) => ()
    _ => fail("job/list must return an array")
  }
  let missing = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"job/status\",\"params\":{\"jobId\":\"missing\"}}",
  )
  @test.assert_eq(json_error_code(missing), -32014)
  let cancel = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"job/cancel\",\"params\":{\"jobId\":\"missing\"}}",
  )
  @test.assert_eq(
    json_field(json_field(cancel, "result"), "cancelled"),
    Json::boolean(false),
  )
}

async test "terminal job snapshots survive server restart" {
  let root = @fs.tmpdir(prefix="moder-protocol-job-restart-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_restart\",\"sessionId\":\"sess_restart\",\"title\":\"restart\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
  )
  @test.assert_eq(json_field(created, "result") is Object(_), true)
  let _ = server.remember_job_terminal(
    "job_restart_1",
    "sess_restart",
    "turn",
    "completed",
    None,
  )
  let before = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"job/status\",\"params\":{\"jobId\":\"job_restart_1\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(before, "result"), "status"),
    "completed",
  )
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(5))
  let after = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"job/status\",\"params\":{\"jobId\":\"job_restart_1\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(after, "result"), "status"),
    "completed",
  )
}

async test "stale active job snapshots recover as terminal failures" {
  let root = @fs.tmpdir(prefix="moder-protocol-job-recovery-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_recovery\",\"sessionId\":\"sess_recovery\",\"title\":\"recovery\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
  )
  @test.assert_eq(json_field(created, "result") is Object(_), true)
  let _ = server.remember_job_terminal(
    "job_recovery_1",
    "sess_recovery",
    "turn",
    "running",
    None,
  )
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(4))
  let status = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"job/status\",\"params\":{\"jobId\":\"job_recovery_1\"}}",
  )
  let result = json_field(status, "result")
  @test.assert_eq(json_string_field(result, "status"), "failed")
  @test.assert_eq(json_string_field(json_field(result, "recovery"), "code"), "core_restart")
  @test.assert_eq(json_string_field(json_field(result, "recovery"), "previousStatus"), "running")
  @test.assert_eq(json_string_field(json_field(result, "recovery"), "reason"), "job was active when Core stopped")
}

async test "job snapshots preserve the first terminal state" {
  let root = @fs.tmpdir(prefix="moder-protocol-job-idempotent-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_idempotent\",\"sessionId\":\"sess_idempotent\",\"title\":\"idempotent\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
  )
  @test.assert_eq(json_field(created, "result") is Object(_), true)
  let _ = server.remember_job_terminal("job_same", "sess_idempotent", "turn", "failed", Some("first"))
  let _ = server.remember_job_terminal("job_same", "sess_idempotent", "turn", "completed", None)
  let listed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_idempotent\"}}",
  )
  let jobs = match json_field(json_field(listed, "result"), "jobs") {
    Array(items) => items
    _ => fail("jobs must be an array")
  }
  @test.assert_eq(jobs.length(), 1)
  @test.assert_eq(json_string_field(jobs[0], "status"), "failed")
  @test.assert_eq(json_string_field(jobs[0], "error"), "first")
  let disk = @fs.read_text(root + "/sess_idempotent/jobs.json")
  @test.assert_eq(disk.contains("\"jobId\":\"job_same\""), true)
  @test.assert_eq(disk.contains("\"status\":\"failed\""), true)
  @test.assert_eq(disk.contains("\"status\":\"completed\""), false)
}

async test "turn start persists queued job before execution" {
  let root = @fs.tmpdir(prefix="moder-protocol-job-queued-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let created = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_queued\",\"sessionId\":\"sess_queued\",\"title\":\"queued\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"root\"}}",
  )
  @test.assert_eq(json_field(created, "result") is Object(_), true)
  let started = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_queued\",\"input\":{\"text\":\"queued turn\"},\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let turn_id = json_string_field(json_field(started, "result"), "turnId")
  @test.assert_eq(turn_id.is_empty(), false)
  let jobs = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + turn_id + "\"}}",
  )
  @test.assert_eq(json_string_field(json_field(jobs, "result"), "status"), "running")
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(6))
  let recovered = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + turn_id + "\"}}",
  )
  @test.assert_eq(json_string_field(json_field(recovered, "result"), "status"), "failed")
  @test.assert_eq(json_string_field(json_field(json_field(recovered, "result"), "recovery"), "previousStatus"), "queued")
}

async test "cancelled active jobs keep their reason after worker completion and restart" {
  let root = @fs.tmpdir(prefix="moder-protocol-job-cancel-restart-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cancel\",\"sessionId\":\"sess_cancel_restart\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let started = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_cancel_restart\",\"input\":{\"text\":\"cancel then restart\"}}}",
  )
  let turn_id = json_string_field(json_field(started, "result"), "turnId")
  let cancelled = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"job/cancel\",\"params\":{\"jobId\":\"" + turn_id + "\",\"reason\":\"user_cancelled\"}}",
  )
  @test.assert_eq(
    json_field(json_field(cancelled, "result"), "cancelled"),
    Json::boolean(true),
  )
  let repeated_cancel = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":60,\"method\":\"job/cancel\",\"params\":{\"jobId\":\"" + turn_id + "\",\"reason\":\"again\"}}",
  )
  @test.assert_eq(
    json_field(json_field(repeated_cancel, "result"), "cancelled"),
    Json::boolean(false),
  )
  let immediate = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + turn_id + "\"}}",
  )
  let immediate_result = json_field(immediate, "result")
  @test.assert_eq(json_string_field(immediate_result, "status"), "cancelled")
  @test.assert_eq(json_string_field(immediate_result, "error"), "user_cancelled")
  let immediate_list = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_cancel_restart\"}}",
  )
  let immediate_jobs = json_field(json_field(immediate_list, "result"), "jobs")
  @test.assert_eq(immediate_jobs.stringify().contains("\"status\":\"cancelled\""), true)
  @test.assert_eq(immediate_jobs.stringify().contains("\"error\":\"user_cancelled\""), true)
  let job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected the cancelled turn job to be pending")
  }
  server.finish_turn(job, "cancelled")
  let repeated_after_finish = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":61,\"method\":\"job/cancel\",\"params\":{\"jobId\":\"" + turn_id + "\",\"reason\":\"again\"}}",
  )
  @test.assert_eq(
    json_field(json_field(repeated_after_finish, "result"), "cancelled"),
    Json::boolean(false),
  )
  let after_finish = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + turn_id + "\"}}",
  )
  let after_finish_result = json_field(after_finish, "result")
  @test.assert_eq(json_string_field(after_finish_result, "status"), "cancelled")
  @test.assert_eq(json_string_field(after_finish_result, "error"), "user_cancelled")
  let _ = server.remember_job_terminal(
    turn_id,
    "sess_cancel_restart",
    "turn",
    "running",
    None,
  )
  let _ = server.remember_job_terminal(
    turn_id,
    "sess_cancel_restart",
    "turn",
    "queued",
    None,
  )
  let after_stale = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + turn_id + "\"}}",
  )
  let after_stale_result = json_field(after_stale, "result")
  @test.assert_eq(json_string_field(after_stale_result, "status"), "cancelled")
  @test.assert_eq(json_string_field(after_stale_result, "error"), "user_cancelled")
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(10))
  let status = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + turn_id + "\"}}",
  )
  let result = json_field(status, "result")
  @test.assert_eq(json_string_field(result, "status"), "cancelled")
  @test.assert_eq(json_string_field(result, "error"), "user_cancelled")
  @test.assert_eq(result.stringify().contains("job_recovery_failed"), false)
  let repeated_after_restart = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"job/cancel\",\"params\":{\"jobId\":\"" + turn_id + "\",\"reason\":\"again\"}}",
  )
  @test.assert_eq(
    json_field(json_field(repeated_after_restart, "result"), "cancelled"),
    Json::boolean(false),
  )
}

async test "job cancel surfaces persistence failure and does not claim cancellation" {
  let root = @fs.tmpdir(prefix="moder-protocol-job-cancel-persist-fail-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cancel_persist\",\"sessionId\":\"sess_cancel_persist\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let started = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_cancel_persist\",\"input\":{\"text\":\"cancel persistence failure\"}}}",
  )
  let turn_id = json_string_field(json_field(started, "result"), "turnId")
  let jobs_path = root + "/sess_cancel_persist/jobs.json"
  let _ = try @fs.remove(jobs_path, allow_missing=true) catch { _ => () }
  @fs.mkdir(jobs_path, recursive=true, allow_existing=true)
  let cancelled = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"job/cancel\",\"params\":{\"jobId\":\"" + turn_id + "\",\"reason\":\"user_cancelled\"}}",
  )
  @test.assert_eq(json_error_code(cancelled), @protocol.err_internal_error)
  @test.assert_eq(
    json_string_field(json_error(cancelled), "message"),
    "internal_error: failed to persist job cancellation",
  )
  let status = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + turn_id + "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(status, "result"), "status"),
    "running",
  )
  let _ = try @fs.remove(jobs_path, recursive=true, allow_missing=true) catch { _ => () }
  let retried = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"job/cancel\",\"params\":{\"jobId\":\"" + turn_id + "\",\"reason\":\"user_cancelled\"}}",
  )
  @test.assert_eq(
    json_field(json_field(retried, "result"), "cancelled"),
    Json::boolean(true),
  )
  let cancelled_status = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + turn_id + "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(cancelled_status, "result"), "status"),
    "cancelled",
  )
  @test.assert_eq(
    json_string_field(json_field(cancelled_status, "result"), "error"),
    "user_cancelled",
  )
}

async test "turn interrupt persists cancellation for restart queries" {
  let root = @fs.tmpdir(prefix="moder-protocol-interrupt-restart-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_interrupt\",\"sessionId\":\"sess_interrupt_restart\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let started = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_interrupt_restart\",\"input\":{\"text\":\"interrupt then restart\"}}}",
  )
  let turn_id = json_string_field(json_field(started, "result"), "turnId")
  let interrupted = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/interrupt\",\"params\":{\"sessionId\":\"sess_interrupt_restart\",\"turnId\":\"" + turn_id + "\"}}",
  )
  @test.assert_eq(
    json_field(json_field(interrupted, "result"), "interrupted"),
    Json::boolean(true),
  )
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(6))
  let status = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + turn_id + "\"}}",
  )
  let result = json_field(status, "result")
  @test.assert_eq(json_string_field(result, "status"), "cancelled")
  @test.assert_eq(json_string_field(result, "error"), "turn_interrupted")
}

async test "compact cancellation persists before restart" {
  let root = @fs.tmpdir(prefix="moder-protocol-compact-cancel-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_compact\",\"sessionId\":\"sess_compact_cancel\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let request_id = Json::number(9.0)
  let request_key = "n:9"
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_compact_cancel\"}}",
  )
  let _ = server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"method\":\"request/cancel\",\"params\":{\"id\":9,\"reason\":\"user_cancelled\"}}",
  )
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(4))
  let status = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + request_key + "\"}}",
  )
  let result = json_field(status, "result")
  @test.assert_eq(json_string_field(result, "status"), "cancelled")
  @test.assert_eq(json_string_field(result, "error"), "user_cancelled")
  @test.assert_eq(request_id.stringify(), "9")
}

async test "compact request ids create distinct durable jobs across restart" {
  let root = @fs.tmpdir(prefix="moder-protocol-compact-reuse-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_compact_reuse\",\"sessionId\":\"sess_compact_reuse\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let compact_line = "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_compact_reuse\"}}"
  @test.assert_eq(server.handle_line(compact_line) is None, true)
  let first_list = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_compact_reuse\"}}",
  )
  let first_jobs = match json_field(json_field(first_list, "result"), "jobs") {
    Array(items) => items
    _ => fail("jobs must be an array")
  }
  @test.assert_eq(first_jobs.length(), 1)
  @test.assert_eq(json_string_field(first_jobs[0], "kind"), "compact")
  let first_id = json_string_field(first_jobs[0], "jobId")
  @test.assert_eq(first_id == "n:9", false)
  let first_alias = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"job/status\",\"params\":{\"jobId\":\"n:9\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(first_alias, "result"), "jobId"),
    first_id,
  )
  @test.assert_eq(server.handle_line(
    "{\"jsonrpc\":\"2.0\",\"method\":\"request/cancel\",\"params\":{\"id\":9,\"reason\":\"first_cancel\"}}",
  ) is None, true)
  let first_cancelled = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"job/status\",\"params\":{\"jobId\":\"n:9\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(first_cancelled, "result"), "status"),
    "cancelled",
  )
  @test.assert_eq(
    json_string_field(json_field(first_cancelled, "result"), "jobId"),
    first_id,
  )

  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(7))
  let _ = run_line(restarted, configure_provider_line(8))
  let loaded_alias = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"job/status\",\"params\":{\"jobId\":\"n:9\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(loaded_alias, "result"), "jobId"),
    first_id,
  )
  @test.assert_eq(
    json_string_field(json_field(loaded_alias, "result"), "status"),
    "cancelled",
  )
  @test.assert_eq(restarted.handle_line(compact_line) is None, true)
  let second_list = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_compact_reuse\"}}",
  )
  let second_jobs = match json_field(json_field(second_list, "result"), "jobs") {
    Array(items) => items
    _ => fail("jobs must be an array")
  }
  @test.assert_eq(second_jobs.length(), 2)
  let second_alias = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"job/status\",\"params\":{\"jobId\":\"n:9\"}}",
  )
  let second_id = json_string_field(json_field(second_alias, "result"), "jobId")
  @test.assert_eq(second_id == first_id, false)
  @test.assert_eq(second_id == "n:9", false)
  @test.assert_eq(
    json_string_field(json_field(second_alias, "result"), "status") == "cancelled",
    false,
  )
  let first_still_cancelled = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + first_id + "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(first_still_cancelled, "result"), "status"),
    "cancelled",
  )
  @test.assert_eq(restarted.handle_line(
    "{\"jsonrpc\":\"2.0\",\"method\":\"request/cancel\",\"params\":{\"id\":9,\"reason\":\"second_cancel\"}}",
  ) is None, true)
  let second_cancelled = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"job/status\",\"params\":{\"jobId\":\"n:9\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(second_cancelled, "result"), "jobId"),
    second_id,
  )
  @test.assert_eq(
    json_string_field(json_field(second_cancelled, "result"), "status"),
    "cancelled",
  )
  @test.assert_eq(
    json_string_field(json_field(second_cancelled, "result"), "error"),
    "second_cancel",
  )

  let final_server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(final_server, init_request(14))
  let final_alias = run_line(
    final_server,
    "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"job/status\",\"params\":{\"jobId\":\"n:9\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(final_alias, "result"), "jobId"),
    second_id,
  )
  @test.assert_eq(
    json_string_field(json_field(final_alias, "result"), "status"),
    "cancelled",
  )
  let final_first = run_line(
    final_server,
    "{\"jsonrpc\":\"2.0\",\"id\":16,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + first_id + "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(final_first, "result"), "error"),
    "first_cancel",
  )
  let final_list = run_line(
    final_server,
    "{\"jsonrpc\":\"2.0\",\"id\":17,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_compact_reuse\"}}",
  )
  let final_jobs = match json_field(json_field(final_list, "result"), "jobs") {
    Array(items) => items
    _ => fail("jobs must be an array")
  }
  @test.assert_eq(final_jobs.length(), 2)
}

async test "subagent background jobs use distinct record ids and keep the latest alias" {
  let root = @fs.tmpdir(prefix="moder-protocol-subagent-ids-")
  let workspace = @fs.tmpdir(prefix="moder-protocol-subagent-ids-ws-")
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
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_owner\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_worker\",\"title\":\"worker\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"subagent\",\"parentSessionId\":\"sess_owner\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_owner\",\"input\":{\"text\":\"owner turn\"}}}",
  )
  let owner_job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected owner turn")
  }
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_worker\",\"input\":{\"text\":\"worker turn 1\"}}}",
  )
  let first_turn = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected first worker turn")
  }
  let _ = server.begin_derived_turn_background(
    "sess_worker",
    first_turn.turn_id,
    first_turn.session_generation,
  )
  let first_list = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_owner\"}}",
  )
  let first_jobs = match json_field(json_field(first_list, "result"), "jobs") {
    Array(items) => items
    _ => fail("jobs must be an array")
  }
  let mut first_record = ""
  for item in first_jobs {
    if json_string_field(item, "kind") == "background:subagent" &&
      json_string_field(item, "status") == "running" {
      first_record = json_string_field(item, "jobId")
    }
  }
  @test.assert_eq(first_record.is_empty(), false)
  @test.assert_eq(first_record == "sess_worker", false)
  server.finish_derived_turn_background("sess_worker", "completed")
  server.complete_turn_for(
    "sess_worker",
    first_turn.turn_id,
    first_turn.session_generation,
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_worker\",\"input\":{\"text\":\"worker turn 2\"}}}",
  )
  let second_turn = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected second worker turn")
  }
  let _ = server.begin_derived_turn_background(
    "sess_worker",
    second_turn.turn_id,
    second_turn.session_generation,
  )
  let second_list = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_owner\"}}",
  )
  let second_jobs = match json_field(json_field(second_list, "result"), "jobs") {
    Array(items) => items
    _ => fail("jobs must be an array")
  }
  let mut second_record = ""
  for item in second_jobs {
    if json_string_field(item, "kind") == "background:subagent" &&
      json_string_field(item, "status") == "running" {
      second_record = json_string_field(item, "jobId")
    }
  }
  @test.assert_eq(second_record.is_empty(), false)
  @test.assert_eq(second_record == first_record, false)
  server.finish_derived_turn_background("sess_worker", "failed")
  server.complete_turn_for(
    "sess_worker",
    second_turn.turn_id,
    second_turn.session_generation,
  )
  let alias_status = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"job/status\",\"params\":{\"jobId\":\"sess_worker\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(alias_status, "result"), "jobId"),
    second_record,
  )
  @test.assert_eq(
    json_string_field(json_field(alias_status, "result"), "status"),
    "failed",
  )
  let old_status = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + first_record + "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(old_status, "result"), "status"),
    "completed",
  )
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(12))
  let alias_after = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"job/status\",\"params\":{\"jobId\":\"sess_worker\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(alias_after, "result"), "jobId"),
    second_record,
  )
  @test.assert_eq(
    json_string_field(json_field(alias_after, "result"), "status"),
    "failed",
  )
  let old_after = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + first_record + "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(old_after, "result"), "status"),
    "completed",
  )
  let list_after = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_owner\"}}",
  )
  let after_jobs = match json_field(json_field(list_after, "result"), "jobs") {
    Array(items) => items
    _ => fail("jobs must be an array")
  }
  let mut background_records = 0
  for item in after_jobs {
    if json_string_field(item, "kind") == "background:subagent" {
      background_records = background_records + 1
    }
  }
  @test.assert_eq(background_records, 2)
  @test.assert_eq(owner_job.session_id, "sess_owner")
}

async test "parent interrupt is atomic across child job persistence and retries cleanly" {
  let root = @fs.tmpdir(prefix="moder-protocol-cascade-atomic-")
  let workspace = @fs.tmpdir(prefix="moder-protocol-cascade-atomic-ws-")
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
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_atomic_parent\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_atomic_child\",\"title\":\"atomic child\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"subagent\",\"parentSessionId\":\"sess_atomic_parent\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_atomic_parent\",\"input\":{\"text\":\"owner\"}}}",
  )
  let parent_job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected parent job")
  }
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_atomic_child\",\"input\":{\"text\":\"child\"}}}",
  )
  let child_job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected child job")
  }
  let _ = server.begin_derived_turn_background(
    "sess_atomic_child",
    child_job.turn_id,
    child_job.session_generation,
  )
  let listed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_atomic_parent\"}}",
  )
  let jobs = match json_field(json_field(listed, "result"), "jobs") {
    Array(items) => items
    _ => fail("jobs must be an array")
  }
  let mut child_record = ""
  for item in jobs {
    if json_string_field(item, "kind") == "background:subagent" &&
      json_string_field(item, "status") == "running" {
      child_record = json_string_field(item, "jobId")
    }
  }
  @test.assert_eq(child_record.is_empty(), false)
  @test.assert_eq(child_record == "sess_atomic_child", false)
  @fs.mkdir(root + "/sess_atomic_child/jobs.json.tmp", recursive=true, allow_existing=true)
  let failed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"turn/interrupt\",\"params\":{\"sessionId\":\"sess_atomic_parent\",\"turnId\":\"" + parent_job.turn_id + "\"}}",
  )
  @test.assert_eq(json_error_code(failed), @protocol.err_internal_error)
  @test.assert_eq(
    server.is_turn_cancelled("sess_atomic_parent", parent_job.turn_id),
    false,
  )
  @test.assert_eq(
    server.is_turn_cancelled("sess_atomic_child", child_job.turn_id),
    false,
  )
  let parent_running = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + parent_job.turn_id + "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(parent_running, "result"), "status"),
    "running",
  )
  let child_running = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + child_job.turn_id + "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(child_running, "result"), "status"),
    "running",
  )
  let background_running = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + child_record + "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(background_running, "result"), "status"),
    "running",
  )
  let parent_disk = @fs.read_text(root + "/sess_atomic_parent/jobs.json")
  @test.assert_eq(parent_disk.contains("\"status\":\"cancelled\""), false)
  let child_disk = @fs.read_text(root + "/sess_atomic_child/jobs.json")
  @test.assert_eq(child_disk.contains("\"status\":\"cancelled\""), false)
  let _ = try @fs.remove(
    root + "/sess_atomic_child/jobs.json.tmp",
    recursive=true,
    allow_missing=true,
  ) catch { _ => () }
  let retried = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"turn/interrupt\",\"params\":{\"sessionId\":\"sess_atomic_parent\",\"turnId\":\"" + parent_job.turn_id + "\"}}",
  )
  @test.assert_eq(
    json_field(json_field(retried, "result"), "interrupted"),
    Json::boolean(true),
  )
  @test.assert_eq(
    server.is_turn_cancelled("sess_atomic_parent", parent_job.turn_id),
    true,
  )
  @test.assert_eq(
    server.is_turn_cancelled("sess_atomic_child", child_job.turn_id),
    true,
  )
  for job_id in [parent_job.turn_id, child_job.turn_id, child_record] {
    let status = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + job_id + "\"}}",
    )
    @test.assert_eq(
      json_string_field(json_field(status, "result"), "status"),
      "cancelled",
    )
    @test.assert_eq(
      json_string_field(json_field(status, "result"), "error"),
      "turn_interrupted",
    )
  }
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(14))
  for job_id in [parent_job.turn_id, child_job.turn_id, child_record] {
    let status = run_line(
      restarted,
      "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + job_id + "\"}}",
    )
    @test.assert_eq(
      json_string_field(json_field(status, "result"), "status"),
      "cancelled",
    )
    @test.assert_eq(
      json_string_field(json_field(status, "result"), "error"),
      "turn_interrupted",
    )
  }
}

async test "session delete surfaces cascade persistence failure and preserves the session" {
  let root = @fs.tmpdir(prefix="moder-protocol-delete-cascade-")
  let workspace = @fs.tmpdir(prefix="moder-protocol-delete-cascade-ws-")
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
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_del_parent\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_del_child\",\"title\":\"delete child\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"subagent\",\"parentSessionId\":\"sess_del_parent\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_del_parent\",\"input\":{\"text\":\"owner\"}}}",
  )
  let _ = server.take_pending_turn()
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_del_child\",\"input\":{\"text\":\"child\"}}}",
  )
  let child_job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected child job")
  }
  let _ = server.begin_derived_turn_background(
    "sess_del_child",
    child_job.turn_id,
    child_job.session_generation,
  )
  let listed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_del_parent\"}}",
  )
  let jobs = match json_field(json_field(listed, "result"), "jobs") {
    Array(items) => items
    _ => fail("jobs must be an array")
  }
  let mut child_record = ""
  for item in jobs {
    if json_string_field(item, "kind") == "background:subagent" &&
      json_string_field(item, "status") == "running" {
      child_record = json_string_field(item, "jobId")
    }
  }
  @test.assert_eq(child_record.is_empty(), false)
  @fs.mkdir(root + "/sess_del_parent/jobs.json.tmp", recursive=true, allow_existing=true)
  let failed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/delete\",\"params\":{\"sessionId\":\"sess_del_child\"}}",
  )
  @test.assert_eq(json_error_code(failed), @protocol.err_internal_error)
  @test.assert_eq(
    json_string_field(json_error(failed), "message"),
    "internal_error: failed to persist background job cancellation",
  )
  let child_still_there = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_del_child\"}}",
  )
  @test.assert_eq(
    json_string_field(
      json_field(json_field(child_still_there, "result"), "session"),
      "sessionId",
    ),
    "sess_del_child",
  )
  @test.assert_eq(
    server.is_turn_cancelled("sess_del_child", child_job.turn_id),
    false,
  )
  let background_status = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + child_record + "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(background_status, "result"), "status"),
    "running",
  )
  let child_disk = @fs.read_text(root + "/sess_del_child/jobs.json")
  @test.assert_eq(child_disk.contains("\"status\":\"cancelled\""), false)
  let _ = try @fs.remove(
    root + "/sess_del_parent/jobs.json.tmp",
    recursive=true,
    allow_missing=true,
  ) catch { _ => () }
  let deleted = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"session/delete\",\"params\":{\"sessionId\":\"sess_del_child\"}}",
  )
  @test.assert_eq(
    json_field(json_field(deleted, "result"), "deleted"),
    Json::boolean(true),
  )
  let gone = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_del_child\"}}",
  )
  @test.assert_eq(json_error_code(gone), @protocol.err_session_not_found)
  let cancelled = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + child_record + "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(cancelled, "result"), "status"),
    "cancelled",
  )
  @test.assert_eq(
    json_string_field(json_field(cancelled, "result"), "error"),
    "session_deleted",
  )
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(14))
  let persisted = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + child_record + "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(persisted, "result"), "status"),
    "cancelled",
  )
  @test.assert_eq(
    json_string_field(json_field(persisted, "result"), "error"),
    "session_deleted",
  )
}

async test "completion persistence failure stays terminal in memory and recovers truthfully" {
  let root = @fs.tmpdir(prefix="moder-protocol-complete-persist-fail-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_complete_persist\",\"sessionId\":\"sess_complete_persist\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let started = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_complete_persist\",\"input\":{\"text\":\"finish without jobs write\"}}}",
  )
  let turn_id = json_string_field(json_field(started, "result"), "turnId")
  let job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected turn job")
  }
  let tmp_path = root + "/sess_complete_persist/jobs.json.tmp"
  @fs.mkdir(tmp_path, recursive=true, allow_existing=true)
  server.finish_turn(job, "end_turn")
  let memory_status = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + turn_id + "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(memory_status, "result"), "status"),
    "completed",
  )
  let repeated_cancel = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"job/cancel\",\"params\":{\"jobId\":\"" + turn_id + "\",\"reason\":\"late\"}}",
  )
  @test.assert_eq(
    json_field(json_field(repeated_cancel, "result"), "cancelled"),
    Json::boolean(false),
  )
  let restarted = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(restarted, init_request(7))
  let recovered = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"job/status\",\"params\":{\"jobId\":\"" + turn_id + "\"}}",
  )
  let result = json_field(recovered, "result")
  @test.assert_eq(json_string_field(result, "status"), "failed")
  @test.assert_eq(
    json_string_field(json_field(result, "recovery"), "code"),
    "core_restart",
  )
  @test.assert_eq(
    json_string_field(json_field(result, "recovery"), "previousStatus"),
    "queued",
  )
  let _ = try @fs.remove(tmp_path, recursive=true, allow_missing=true) catch { _ => () }
}

fn job_test_count_kind(jobs : Array[Json], kind : String, status : String) -> Int {
  let mut count = 0
  for item in jobs {
    if json_string_field(item, "kind") == kind &&
      json_string_field(item, "status") == status {
      count = count + 1
    }
  }
  count
}

async test "goal control surfaces report cancellation persistence failures without mutating state" {
  let root = @fs.tmpdir(prefix="moder-protocol-goal-cancel-fail-")
  let workspace = @fs.tmpdir(prefix="moder-protocol-goal-cancel-fail-ws-")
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
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_goal_cancel\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"sess_goal_cancel\",\"objective\":\"原始目标\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_goal_cancel\",\"input\":{\"text\":\"first\"}}}",
  )
  let first_job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected first turn job")
  }
  server.finish_turn(first_job, "end_turn")
  server.schedule_goal_continuation(
    "sess_goal_cancel",
    first_job.session_generation,
  )
  let listed_before = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_goal_cancel\"}}",
  )
  let jobs_before = match json_field(json_field(listed_before, "result"), "jobs") {
    Array(items) => items
    _ => fail("jobs must be an array")
  }
  @test.assert_eq(job_test_count_kind(jobs_before, "turn", "running"), 1)
  let mut continuation_id = ""
  for item in jobs_before {
    if json_string_field(item, "kind") == "turn" &&
      json_string_field(item, "status") == "running" {
      continuation_id = json_string_field(item, "jobId")
    }
  }
  @test.assert_eq(continuation_id.is_empty(), false)
  let meta_blocked_path = root + "/sess_goal_cancel/meta.json.tmp"
  @fs.mkdir(meta_blocked_path, recursive=true, allow_existing=true)
  let meta_failed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"goal/pause\",\"params\":{\"sessionId\":\"sess_goal_cancel\"}}",
  )
  @test.assert_eq(json_error_code(meta_failed), @protocol.err_internal_error)
  @test.assert_eq(
    json_string_field(json_error(meta_failed), "message").contains(
      "failed to persist goal",
    ),
    true,
  )
  let after_meta_failed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_goal_cancel\"}}",
  )
  @test.assert_eq(
    json_string_field(
      json_field(json_field(after_meta_failed, "result"), "goal"),
      "status",
    ),
    "active",
  )
  let jobs_after_meta_failed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_goal_cancel\"}}",
  )
  let jobs_after_meta_failed_list = match json_field(
    json_field(jobs_after_meta_failed, "result"),
    "jobs",
  ) {
    Array(items) => items
    _ => fail("jobs must be an array")
  }
  @test.assert_eq(
    job_test_count_kind(jobs_after_meta_failed_list, "turn", "running"),
    1,
  )
  let _ = try @fs.remove(
    meta_blocked_path,
    recursive=true,
    allow_missing=true,
  ) catch {
    _ => ()
  }
  let blocked_path = root + "/sess_goal_cancel/jobs.json.tmp"
  @fs.mkdir(blocked_path, recursive=true, allow_existing=true)
  let requests = [
    ("7", "goal/pause", ""),
    (
      "8",
      "goal/set",
      ",\"objective\":\"替换目标\",\"replace\":true",
    ),
    ("9", "goal/clear", ""),
  ]
  for request in requests {
    let (request_id, method_name, extra) = request
    let failed = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":" +
      request_id +
      ",\"method\":\"" +
      method_name +
      "\",\"params\":{\"sessionId\":\"sess_goal_cancel\"" +
      extra +
      "}}",
    )
    @test.assert_eq(json_error_code(failed), @protocol.err_internal_error)
    @test.assert_eq(
      json_string_field(json_error(failed), "message").contains(
        "failed to persist goal cancellation",
      ),
      true,
    )
    let current = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_goal_cancel\"}}",
    )
    let goal = json_field(json_field(current, "result"), "goal")
    @test.assert_eq(json_string_field(goal, "status"), "active")
    @test.assert_eq(json_string_field(goal, "objective"), "原始目标")
    let after_list = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_goal_cancel\"}}",
    )
    let after_jobs = match json_field(json_field(after_list, "result"), "jobs") {
      Array(items) => items
      _ => fail("jobs must be an array")
    }
    @test.assert_eq(job_test_count_kind(after_jobs, "turn", "running"), 1)
  }
  let _ = try @fs.remove(blocked_path, recursive=true, allow_missing=true) catch {
    _ => ()
  }
  let cleared = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"goal/clear\",\"params\":{\"sessionId\":\"sess_goal_cancel\"}}",
  )
  @test.assert_eq(
    json_field(json_field(cleared, "result"), "cleared"),
    Json::boolean(true),
  )
  @test.assert_eq(server.take_pending_turn() is None, true)
  let cancelled = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"job/status\",\"params\":{\"jobId\":\"" +
    continuation_id +
    "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(cancelled, "result"), "status"),
    "cancelled",
  )
  @test.assert_eq(
    json_string_field(json_field(cancelled, "result"), "error"),
    "goal_continuation_cancelled",
  )
}

async test "derived background start leaves no running state when persistence fails" {
  let root = @fs.tmpdir(prefix="moder-protocol-derived-start-fail-")
  let workspace = @fs.tmpdir(prefix="moder-protocol-derived-start-fail-ws-")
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
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_derived_parent\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_derived_child\",\"title\":\"derived child\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\",\"kind\":\"subagent\",\"parentSessionId\":\"sess_derived_parent\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_derived_parent\",\"input\":{\"text\":\"parent\"}}}",
  )
  let _ = server.take_pending_turn()
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_derived_child\",\"input\":{\"text\":\"child\"}}}",
  )
  let child_job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected child turn job")
  }
  let parent_events_before = server.events("sess_derived_parent").length()
  let blocked_path = root + "/sess_derived_parent/jobs.json.tmp"
  @fs.mkdir(blocked_path, recursive=true, allow_existing=true)
  let started = server.begin_derived_turn_background(
    "sess_derived_child",
    child_job.turn_id,
    child_job.session_generation,
  )
  @test.assert_eq(started, false)
  @test.assert_eq(server.events("sess_derived_parent").length(), parent_events_before)
  let listed = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_derived_parent\"}}",
  )
  let jobs = match json_field(json_field(listed, "result"), "jobs") {
    Array(items) => items
    _ => fail("jobs must be an array")
  }
  @test.assert_eq(
    job_test_count_kind(jobs, "background:subagent", "running"),
    0,
  )
  let _ = try @fs.remove(blocked_path, recursive=true, allow_missing=true) catch {
    _ => ()
  }
  let retried = server.begin_derived_turn_background(
    "sess_derived_child",
    child_job.turn_id,
    child_job.session_generation,
  )
  @test.assert_eq(retried, true)
  let after_list = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"job/list\",\"params\":{\"sessionId\":\"sess_derived_parent\"}}",
  )
  let after_jobs = match json_field(json_field(after_list, "result"), "jobs") {
    Array(items) => items
    _ => fail("jobs must be an array")
  }
  @test.assert_eq(
    job_test_count_kind(after_jobs, "background:subagent", "running"),
    1,
  )
  @test.assert_eq(
    server.events("sess_derived_parent").length(),
    parent_events_before + 1,
  )
}

async test "compact running persistence failure does not call provider" {
  @async.with_task_group(group => {
    let upstream = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let mut provider_requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      upstream.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        provider_requests += 1
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"content\":\"summary should not run\"}}]}\n\ndata: [DONE]\n\n",
        )
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-protocol-compact-run-fail-")
    let workspace = @fs.tmpdir(prefix="moder-protocol-compact-run-fail-ws-")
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
    let _ = run_line(server, bg_provider_line(upstream.local_addr().port.to_int()))
    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_compact_run_fail\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
    )
    let deferred = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_compact_run_fail\"}}",
    )
    @test.assert_eq(deferred is None, true)
    let job = match server.take_pending_compact() {
      Some(value) => value
      None => fail("expected pending compact job")
    }
    let blocked_path = root + "/sess_compact_run_fail/jobs.json.tmp"
    @fs.mkdir(blocked_path, recursive=true, allow_existing=true)
    let response = server.complete_compact_job(job)
    @test.assert_eq(provider_requests, 0)
    @test.assert_eq(json_error_code(response), @protocol.err_internal_error)
    @test.assert_eq(
      json_string_field(json_error(response), "message").contains(
        "failed to persist compact running state",
      ),
      true,
    )
    let status = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"job/status\",\"params\":{\"jobId\":\"" +
      job.job_id +
      "\"}}",
    )
    @test.assert_eq(
      json_string_field(json_field(status, "result"), "status"),
      "failed",
    )
    @test.assert_eq(server.take_pending_compact() is None, true)
    let _ = try @fs.remove(blocked_path, recursive=true, allow_missing=true) catch {
      _ => ()
    }
    let queued_cancel = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_compact_run_fail\"}}",
    )
    @test.assert_eq(queued_cancel is None, true)
    let cancelled_job = match server.take_pending_compact() {
      Some(value) => value
      None => fail("expected second pending compact job")
    }
    let cancel_line = server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"method\":\"request/cancel\",\"params\":{\"id\":6,\"reason\":\"user_cancel\"}}",
    )
    @test.assert_eq(cancel_line is None, true)
    let cancelled_response = server.complete_compact_job(cancelled_job)
    @test.assert_eq(provider_requests, 0)
    @test.assert_eq(json_error_code(cancelled_response), @protocol.err_cancelled)
    @test.assert_eq(
      json_string_field(json_error(cancelled_response), "message").contains(
        "compaction cancelled",
      ),
      true,
    )
    let cancelled_status = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"job/status\",\"params\":{\"jobId\":\"" +
      cancelled_job.job_id +
      "\"}}",
    )
    @test.assert_eq(
      json_string_field(json_field(cancelled_status, "result"), "status"),
      "cancelled",
    )
  })
}

async test "media running persistence failure does not call provider" {
  @async.with_task_group(group => {
    let upstream = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let mut provider_requests = 0
    group.spawn_bg(no_wait=true, async fn() {
      upstream.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        provider_requests += 1
        conn.send_response(200, "OK")
        conn.text.write(
          "{\"data\":[{\"b64_json\":\"iVBORw0KGgo=\"}]}",
        )
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-protocol-media-run-fail-")
    let workspace = @fs.tmpdir(prefix="moder-protocol-media-run-fail-ws-")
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
    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
      upstream.local_addr().port.to_int().to_string() +
      "/v1\",\"apiKey\":\"sk-media-running-test\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}],\"imageModels\":[{\"id\":\"img-a\"}]}]}}",
    )
    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_media_run_fail\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
    )
    let accepted = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_media_run_fail\",\"prompt\":\"a red circle\"}}",
    )
    let job_id = json_string_field(
      json_field(accepted, "result"),
      "jobId",
    )
    let job = match server.take_pending_media() {
      Some(value) => value
      None => fail("expected pending media job")
    }
    let blocked_path = root + "/sess_media_run_fail/jobs.json.tmp"
    @fs.mkdir(blocked_path, recursive=true, allow_existing=true)
    server.complete_media_job(job)
    @test.assert_eq(provider_requests, 0)
    let status = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"job/status\",\"params\":{\"jobId\":\"" +
      job_id +
      "\"}}",
    )
    let result = json_field(status, "result")
    @test.assert_eq(json_string_field(result, "status"), "failed")
    let error = json_field(result, "error")
    @test.assert_eq(json_string_field(error, "code"), "media_error")
    @test.assert_eq(json_string_field(error, "category"), "internal_error")
    @test.assert_eq(
      json_string_field(error, "message").contains("无法保存媒体任务启动状态"),
      true,
    )
    let replay = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_media_run_fail\"}}",
    )
    let events = match json_field(json_field(replay, "result"), "events") {
      Array(items) => items
      _ => fail("events must be an array")
    }
    let mut started_events = 0
    let mut completed_failed = 0
    for event in events {
      let method_name = json_string_field(event, "method")
      if method_name == "media/started" {
        started_events = started_events + 1
      }
      if method_name == "media/completed" {
        let data = json_field(event, "data")
        if json_string_field(data, "status") == "failed" {
          completed_failed = completed_failed + 1
        }
      }
    }
    @test.assert_eq(started_events, 0)
    @test.assert_eq(completed_failed, 1)
    let _ = try @fs.remove(blocked_path, recursive=true, allow_missing=true) catch {
      _ => ()
    }
  })
}
