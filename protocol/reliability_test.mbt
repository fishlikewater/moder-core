fn reliability_provider(port : UInt16) -> @model.ProviderConfig {
  {
    id: "p1",
    kind: "openai-compatible",
    base_url: "http://127.0.0.1:" + port.to_string() + "/v1",
    api_key: "sk-reliability-test",
    models: [
      {
        id: "m1",
        context_window: 8192,
        max_output: 1024,
        capabilities: [],
        token_counter: "generic-v1",
        token_counter_explicit: false,
      },
    ],
    headers: Map([]),
  }
}

async test "reliability auto compaction cancellation does not persist a late summary" {
  let root = @fs.tmpdir(prefix="moder-reliability-compact-")
  let workspace = @fs.tmpdir(prefix="moder-reliability-compact-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch {
          _ => ()
        }
      }
    })
  }
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut request_count = 0
    let mut request_started = false
    let mut release_handler = false
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        request_count += 1
        request_started = true
        let _ = conn.text.read_all()
        let _ = try {
          conn.send_response(200, "OK")
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"late summary\"}}]}\n\n",
          )
          conn.flush_partial_data()
          let mut waited = 0
          while !release_handler && waited < 1500 {
            @async.sleep(10)
            waited += 10
          }
          conn.text.write("data: [DONE]\n\n")
          conn.end_response()
          true
        } catch {
          _ => false
        }
      })
    })
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      root,
      true,
    )
    let _ = run_line(server, init_request_with_root(1, workspace_norm))
    let _ = run_line(
      server,
      provider_set_with_url(
        2,
        "http://127.0.0.1:" + port.to_string() + "/v1",
        "sk-reliability-test",
      ),
    )
    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_reliability\",\"sessionId\":\"sess_reliability_compact\",\"title\":\"reliability\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
    )
    let session_id = "sess_reliability_compact"
    let generation = server.session_generation(session_id)
    let long_text = String::make(1800, 'h')
    for index in 0..<3 {
      let turn_id = "turn_history_" + index.to_string()
      let _ = server.emit_event(
        session_id,
        generation,
        "turn/started",
        @json.parse(
          "{\"turnId\":\"" +
          turn_id +
          "\",\"inputText\":\"" +
          long_text +
          "\"}",
        ),
      )
      let _ = server.emit_event(
        session_id,
        generation,
        "message/completed",
        @json.parse(
          "{\"turnId\":\"" +
          turn_id +
          "\",\"message\":{\"messageId\":\"msg_history_" +
          index.to_string() +
          "\",\"role\":\"assistant\",\"parts\":[{\"type\":\"text\",\"text\":\"" +
          long_text +
          "\"}]}}",
        ),
      )
      let _ = server.emit_event(
        session_id,
        generation,
        "turn/completed",
        @json.parse(
          "{\"turnId\":\"" + turn_id + "\",\"stopReason\":\"end_turn\"}",
        ),
      )
    }
    let events_before = server.events(session_id)
    let plan = @context.plan_compaction(events_before, 50, 4096, false)
    @test.assert_eq(plan is Some(_), true)
    let mut cancel_now = false
    let mut compact_done = false
    let mut compacted = true
    group.spawn_bg(no_wait=true, async fn() {
      let provider = reliability_provider(port)
      let (did_compact, _, _) = server.compact_for_turn(
        session_id,
        generation,
        provider,
        "m1",
        50,
        false,
        fn() { cancel_now },
      )
      compacted = did_compact
      compact_done = true
    })
    let mut waited = 0
    while !request_started && waited < 1500 {
      @async.sleep(10)
      waited += 10
    }
    @test.assert_eq(request_started, true)
    @async.sleep(40)
    cancel_now = true
    waited = 0
    while !compact_done && waited < 1500 {
      @async.sleep(10)
      waited += 10
    }
    release_handler = true
    @test.assert_eq(compact_done, true)
    @test.assert_eq(compacted, false)
    @test.assert_eq(request_count, 1)
    let summary_events = server.events(session_id).filter(fn(event) {
      event.method_name == "summary"
    })
    @test.assert_eq(summary_events.length(), 0)
    @test.assert_eq(server.events(session_id).length(), events_before.length())
  })
}

async test "reliability retry budget gate pauses goal before another provider request" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut request_count = 0
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        request_count += 1
        let _ = conn.text.read_all()
        let headers : Map[@http.CaseInsensitiveString, String] = Map([])
        headers.set(@http.CaseInsensitiveString("Retry-After"), "0")
        conn.send_response(429, "Too Many Requests", extra_headers=headers)
        conn.text.write(
          "{\"error\":{\"code\":\"rate_limit\",\"message\":\"retry later\"}}",
        )
        conn.end_response()
      })
    })
    let root = @fs.tmpdir(prefix="moder-reliability-retry-budget-")
    defer {
      @async.protect_from_cancel(async fn() {
        let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch {
          _ => ()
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
    let _ = run_line(server, init_request(1))
    let _ = run_line(
      server,
      provider_set_with_url(
        2,
        "http://127.0.0.1:" + port.to_string() + "/v1",
        "sk-reliability-test",
      ),
    )
    let session_id = "sess_reliability_budget"
    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_reliability\",\"sessionId\":\"" +
      session_id +
      "\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"limits\":{\"maxModelRequests\":1}}}",
    )
    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"goal/set\",\"params\":{\"sessionId\":\"" +
      session_id +
      "\",\"objective\":\"retry budget bound\",\"limits\":{\"maxModelRequests\":1}}}",
    )
    let config = reliability_provider(port)
    let request = match config.compile_agent_request(
      "m1",
      [],
      Some(
        @json.parse(
          "{\"timeouts\":{\"connectMs\":500,\"firstContentMs\":500,\"idleMs\":500,\"totalMs\":2000}}",
        ),
      ),
    ) {
      Ok(value) => value
      Err(_) => fail("expected a valid timeout request contract")
    }
    let outcome = request.stream_governed(
      [{ "role": "user", "content": "hello" }],
      "",
      async fn(_, _) { @async.sleep(0) },
      fn() { false },
      async fn() {
        server.reserve_run_budget(session_id, "request", tokens=10)
      },
      async fn(outcome) {
        server.settle_run_request(session_id, 10, outcome)
      },
    )
    match outcome {
      @model.ModelOutcome::Failed(failure) => {
        @test.assert_eq(failure.category, "budget")
        @test.assert_eq(failure.provider_code, Some("budget_exhausted"))
      }
      _ => fail("retry should be stopped by the goal budget gate")
    }
    @test.assert_eq(request_count, 1)
    let loaded = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/get\",\"params\":{\"sessionId\":\"" +
      session_id +
      "\"}}",
    )
    let goal = json_field(json_field(loaded, "result"), "goal")
    @test.assert_eq(json_field(goal, "status"), Json::string("paused"))
    let budget = json_field(goal, "budget")
    @test.assert_eq(
      json_field(budget, "reason"),
      Json::string("budget_exhausted"),
    )
    @test.assert_eq(
      json_field(budget, "limit"),
      Json::string("maxModelRequests"),
    )
    @test.assert_eq(json_field(budget, "modelRequests"), @protocol.json_int(1))
    @test.assert_eq(json_field(budget, "reservedTokens"), @protocol.json_int(0))
  })
}

async test "reliability edit receipt survives a lost reply and restart without duplicate jobs" {
  let root = @fs.tmpdir(prefix="moder-reliability-edit-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch {
        _ => ()
      }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request(1))
  let _ = run_line(server, provider_set_with_url(2, "http://127.0.0.1:1/v1", "sk-test"))
  let session_id = "sess_reliability_edit"
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_reliability\",\"sessionId\":\"" +
    session_id +
    "\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let started = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"" +
    session_id +
    "\",\"input\":{\"text\":\"original\"}}}",
  )
  let original_turn = json_string_field(json_field(started, "result"), "turnId")
  let first_job = match server.take_pending_turn() {
    Some(job) => job
    None => fail("expected original turn job")
  }
  let generation = server.session_generation(session_id)
  let _ = server.emit_event(
    session_id,
    generation,
    "turn/started",
    @json.parse(
      "{\"turnId\":\"" + original_turn + "\",\"inputText\":\"original\"}",
    ),
  )
  server.finish_turn(first_job, "end_turn")
  let edit_request = "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/edit\",\"params\":{\"sessionId\":\"" +
    session_id +
    "\",\"turnId\":\"" +
    original_turn +
    "\",\"newText\":\"edited\",\"idempotencyKey\":\"lost-edit-reply\"}}"
  let edited = run_line(server, edit_request)
  let edit_turn = json_string_field(json_field(edited, "result"), "turnId")
  @test.assert_eq(edit_turn == original_turn, false)
  let restarted = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    root,
    true,
  )
  let _ = run_line(restarted, init_request(6))
  let replayed = run_line(restarted, edit_request)
  @test.assert_eq(
    json_string_field(json_field(replayed, "result"), "turnId"),
    edit_turn,
  )
  @test.assert_eq(
    json_field(json_field(replayed, "result"), "replayed"),
    Json::boolean(true),
  )
  @test.assert_eq(restarted.take_pending_turn() is None, true)
  let recovered = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":71,\"method\":\"job/status\",\"params\":{\"jobId\":\"" +
    edit_turn +
    "\"}}",
  )
  let recovered_result = json_field(recovered, "result")
  @test.assert_eq(
    json_string_field(recovered_result, "status"),
    "failed",
  )
  @test.assert_eq(
    json_string_field(recovered_result, "error"),
    "job_recovery_failed",
  )
  @test.assert_eq(
    json_string_field(json_field(recovered_result, "recovery"), "previousStatus"),
    "queued",
  )
  let conflict = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"turn/edit\",\"params\":{\"sessionId\":\"" +
    session_id +
    "\",\"turnId\":\"" +
    original_turn +
    "\",\"newText\":\"different\",\"idempotencyKey\":\"lost-edit-reply\"}}",
  )
  @test.assert_eq(json_error_code(conflict), -32602)
}

async test "reliability rewind conflict and failed terminal persistence preserve file and job truth" {
  let root = @fs.tmpdir(prefix="moder-reliability-recovery-")
  let workspace = @fs.tmpdir(prefix="moder-reliability-recovery-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch {
          _ => ()
        }
      }
    })
  }
  let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
  let _ = run_line(server, init_request_with_root(1, workspace_norm))
  let _ = run_line(server, provider_set_with_url(2, "http://127.0.0.1:1/v1", "sk-test"))
  let session_id = "sess_reliability_recovery"
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cr\",\"sessionId\":\"" +
    session_id +
    "\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  let existing = @platform.path_join(workspace_norm, "a.txt")
  @fs.write_text(existing, "original-content")
  let session_dir = @platform.path_join(
    @platform.normalize_path(root),
    session_id,
  )
  let _ = server.store.append_event(
    session_id,
    "turn/started",
    @json.parse("{\"turnId\":\"turn_reliability_rewind\"}"),
  )
  let ctx : @tools.ToolContext = {
    session_id,
    turn_id: "turn_reliability_rewind",
    call_id: "call_reliability_rewind",
    workspace_root: workspace_norm,
    session_dir,
    skills_dirs: [],
    execution_policy: @permissions.ExecutionPolicy::default(),
  }
  let written = @tools.write_file_checked(
    ctx,
    existing,
    "changed-content",
    Some(@tools.file_content_hash("original-content")),
  )
  @test.assert_eq(written is Ok(_), true)
  @fs.write_text(existing, "external-after-rewind")
  let events_before = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/events\",\"params\":{\"sessionId\":\"" +
    session_id +
    "\",\"fromSeq\":1,\"limit\":50}}",
  )
  let rewind = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/rewindFiles\",\"params\":{\"sessionId\":\"" +
    session_id +
    "\",\"turnId\":\"turn_reliability_rewind\"}}",
  )
  let rewind_result = json_field(rewind, "result")
  @test.assert_eq(
    json_field(rewind_result, "conflicts").stringify().contains("external_modified"),
    true,
  )
  @test.assert_eq(@fs.read_text(existing), "external-after-rewind")
  let events_after = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/events\",\"params\":{\"sessionId\":\"" +
    session_id +
    "\",\"fromSeq\":1,\"limit\":50}}",
  )
  @test.assert_eq(
    json_field(json_field(events_before, "result"), "events").stringify(),
    json_field(json_field(events_after, "result"), "events").stringify(),
  )
  let started = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"" +
    session_id +
    "\",\"input\":{\"text\":\"terminal persistence failure\"}}}",
  )
  let turn_id = json_string_field(json_field(started, "result"), "turnId")
  let job = match server.take_pending_turn() {
    Some(value) => value
    None => fail("expected terminal persistence job")
  }
  let tmp_path = @platform.path_join(session_dir, "jobs.json.tmp")
  @fs.mkdir(tmp_path, recursive=true, allow_existing=true)
  server.finish_turn(job, "end_turn")
  let memory_status = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"job/status\",\"params\":{\"jobId\":\"" +
    turn_id +
    "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(memory_status, "result"), "status"),
    "running",
  )
  let _ = try @fs.remove(tmp_path, recursive=true, allow_missing=true) catch {
    _ => ()
  }
  let restarted = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    root,
    true,
  )
  let _ = run_line(restarted, init_request_with_root(9, workspace_norm))
  let recovered = run_line(
    restarted,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"job/status\",\"params\":{\"jobId\":\"" +
    turn_id +
    "\"}}",
  )
  @test.assert_eq(
    json_string_field(json_field(recovered, "result"), "status"),
    "completed",
  )
  @test.assert_eq(@fs.read_text(existing), "external-after-rewind")
}
