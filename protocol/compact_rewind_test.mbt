fn init_request_with_root(id : Int, workspace_root : String) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":" +
  id.to_string() +
  ",\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_cr\",\"root\":\"" +
  workspace_root +
  "\"}}}"
}

fn provider_set_with_url(
  id : Int,
  base_url : String,
  api_key : String,
) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":" +
  id.to_string() +
  ",\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"" +
  base_url +
  "\",\"apiKey\":\"" +
  api_key +
  "\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}"
}

async test "session compact writes summary usage and validates errors" {
  let root = @fs.tmpdir(prefix="moder-compact-test-")
  let workspace = @fs.tmpdir(prefix="moder-compact-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  let server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    root,
    true,
  )
  let _ = run_line(server, init_request_with_root(1, workspace_norm))
  let missing = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_missing\"}}",
  )
  @test.assert_eq(json_error_code(missing), -32001)
  let bad_params = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/compact\",\"params\":{}}",
  )
  @test.assert_eq(json_error_code(bad_params), -32602)

  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        conn.send_response(200, "OK")
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"content\":\"压缩摘要内容\"}}]}\n\n",
        )
        conn.text.write(
          "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":5,\"completion_tokens\":3}}\n\n",
        )
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
      })
    })
    let base_url = "http://127.0.0.1:" + port.to_string() + "/v1"
    let _ = run_line(server, provider_set_with_url(4, base_url, "sk-compact-secret"))
    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cr\",\"sessionId\":\"sess_compact\",\"title\":\"compact\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
    )
    let compact = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_compact\"}}",
    )
    let result = json_field(compact, "result")
    @test.assert_eq(json_field(result, "compacted"), Json::boolean(true))
    @test.assert_eq(json_number_field(result, "summarySeq"), 2.0)
    @test.assert_eq(json_number_field(result, "droppedBeforeSeq"), 1.0)
    let events = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_compact\",\"fromSeq\":1,\"limit\":50}}",
    )
    let event_list = json_field(json_field(events, "result"), "events")
    match event_list {
      Array(items) => {
        @test.assert_eq(items.length() >= 3, true)
        let mut saw_summary = false
        let mut saw_usage = false
        for item in items {
          match item {
            Object(map) => {
              let event_method = json_string_field(item, "method")
              if event_method == "summary" {
                saw_summary = true
                let data = json_field(item, "data")
                @test.assert_eq(
                  json_string_field(data, "summary"),
                  "压缩摘要内容",
                )
                @test.assert_eq(
                  json_number_field(data, "droppedBeforeSeq"),
                  1.0,
                )
              } else if event_method == "usage/updated" {
                saw_usage = true
              }
              let _ = map
            }
            _ => ()
          }
        }
        @test.assert_eq(saw_summary, true)
        @test.assert_eq(saw_usage, true)
      }
      _ => fail("expected events array")
    }
    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_compact\",\"input\":{\"text\":\"继续\"}}}",
    )
    let conflict = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_compact\"}}",
    )
    @test.assert_eq(json_error_code(conflict), -32002)
  })
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cr\",\"sessionId\":\"sess_fail\",\"title\":\"fail\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
  )
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cr\",\"sessionId\":\"sess_provider_fail\",\"title\":\"provider fail\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
  )
  let _ = run_line(
    server,
    provider_set_with_url(12, "http://127.0.0.1:1/v1", "sk-compact-secret"),
  )
  let provider_fail = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_provider_fail\"}}",
  )
  @test.assert_eq(json_error_code(provider_fail), -32005)
  let provider_error_data = json_field(json_error(provider_fail), "data")
  @test.assert_eq(json_field(provider_error_data, "retryable"), Json::boolean(true))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"config/providers/set\",\"params\":{\"providers\":[]}}",
  )
  let no_model = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_fail\"}}",
  )
  @test.assert_eq(json_error_code(no_model), -32006)
  let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  let _ = try @fs.remove(workspace, recursive=true, allow_missing=true) catch { _ => () }
}

async test "session rewindFiles restores and deletes checkpointed files" {
  let root = @fs.tmpdir(prefix="moder-rewind-test-")
  let workspace = @fs.tmpdir(prefix="moder-rewind-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  let server = @protocol.Server::new(
    "0.1.0",
    "win32",
    "x64",
    root,
    true,
  )
  let _ = run_line(server, init_request_with_root(1, workspace_norm))
  let _ = run_line(server, configure_provider_line(2))
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cr\",\"sessionId\":\"sess_rew\",\"title\":\"rewind\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
  )
  let existing = @platform.path_join(workspace_norm, "a.txt")
  let created = @platform.path_join(workspace_norm, "new.txt")
  @fs.write_text(existing, "original-content")
  let session_dir = @platform.path_join(
    @platform.normalize_path(root),
    "sess_rew",
  )
  let ctx : @tools.ToolContext = {
    session_id: "sess_rew",
    turn_id: "turn_rew",
    call_id: "call_rew",
    workspace_root: workspace_norm,
    session_dir: session_dir,
    skills_dirs: [],
    execution_policy: @permissions.ExecutionPolicy::default(),
  }
  @tools.snapshot_file(ctx, existing)
  @fs.write_text(existing, "changed-content")
  @tools.snapshot_file(ctx, created)
  @fs.write_text(created, "new-file-content")
  let rewind = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/rewindFiles\",\"params\":{\"sessionId\":\"sess_rew\",\"turnId\":\"turn_rew\"}}",
  )
  let result = json_field(rewind, "result")
  @test.assert_eq(
    json_field(result, "failed").stringify(),
    "[]",
  )
  let restored = json_field(result, "restored")
  @test.assert_eq(restored.stringify().contains("a.txt"), true)
  @test.assert_eq(restored.stringify().contains("new.txt"), true)
  @test.assert_eq(@fs.read_text(existing), "original-content")
  @test.assert_eq(@fs.exists(created), false)
  let events = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_rew\",\"fromSeq\":1,\"limit\":20}}",
  )
  @test.assert_eq(
    json_field(json_field(events, "result"), "events").stringify().contains("session/updated"),
    true,
  )
  let bad_turn = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/rewindFiles\",\"params\":{\"sessionId\":\"sess_rew\"}}",
  )
  @test.assert_eq(json_error_code(bad_turn), -32602)
  let missing = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/rewindFiles\",\"params\":{\"sessionId\":\"sess_none\",\"turnId\":\"turn_x\"}}",
  )
  @test.assert_eq(json_error_code(missing), -32001)
  let empty = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/rewindFiles\",\"params\":{\"sessionId\":\"sess_rew\",\"turnId\":\"turn_none\"}}",
  )
  @test.assert_eq(
    json_field(json_field(empty, "result"), "restored").stringify(),
    "[]",
  )
  let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  let _ = try @fs.remove(workspace, recursive=true, allow_missing=true) catch { _ => () }
}

async test "session compact runs outside the protocol lock and supports request cancellation" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let mut request_count = 0
    let mut first_started = false
    let mut second_started = false
    let mut release_first = false
    let mut release_second = false
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        request_count = request_count + 1
        let current = request_count
        if current == 1 {
          first_started = true
          let mut waited = 0
          while !release_first && waited < 1500 {
            @async.sleep(20)
            waited = waited + 20
          }
        } else if current == 2 {
          second_started = true
          let mut waited = 0
          while !release_second && waited < 1500 {
            @async.sleep(20)
            waited = waited + 20
          }
        }
        let _ = try {
          conn.send_response(200, "OK")
          conn.text.write(
            "data: {\"choices\":[{\"delta\":{\"content\":\"后台摘要\"}}]}\n\n",
          )
          conn.text.write(
            "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":4,\"completion_tokens\":2}}\n\n",
          )
          conn.text.write("data: [DONE]\n\n")
          conn.end_response()
          true
        } catch {
          _ => false
        }
      })
    })
    let root = @fs.tmpdir(prefix="moder-compact-async-")
    let workspace = @fs.tmpdir(prefix="moder-compact-async-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let server = @protocol.Server::new("0.1.0", "win32", "x64", root, true)
    let _ = run_line(server, init_request_with_root(1, workspace_norm))
    let _ = run_line(
      server,
      provider_set_with_url(
        2,
        "http://127.0.0.1:" + port.to_string() + "/v1",
        "sk-compact-async",
      ),
    )
    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cr\",\"sessionId\":\"sess_async\",\"title\":\"async compact\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
    )
    match server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_async\"}}",
    ) {
      Some(_) => fail("compact must be deferred")
      None => ()
    }
    let first_job = match server.take_pending_compact() {
      Some(job) => job
      None => fail("compact job was not scheduled")
    }
    let mut first_response : Json? = None
    let mut first_done = false
    group.spawn_bg(no_wait=true, async fn() {
      first_response = Some(server.complete_compact_job(first_job))
      first_done = true
    })
    let mut waited = 0
    while !first_started && waited < 1000 {
      @async.sleep(10)
      waited = waited + 10
    }
    assert_eq(first_started, true)
    let ping_started = @env.now()
    server.process_line(
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"server/ping\",\"params\":{}}",
    )
    let ping_elapsed = @env.now() - ping_started
    assert_eq(ping_elapsed < 500, true)
    release_first = true
    waited = 0
    while !first_done && waited < 2000 {
      @async.sleep(10)
      waited = waited + 10
    }
    assert_eq(first_done, true)
    match first_response {
      Some(response) => {
        let result = json_field(response, "result")
        assert_eq(json_field(result, "compacted"), Json::boolean(true))
        assert_eq(json_number_field(result, "summarySeq") >= 1.0, true)
      }
      None => fail("compact did not produce a response")
    }
    match server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_async\"}}",
    ) {
      Some(_) => fail("second compact must be deferred")
      None => ()
    }
    let second_job = match server.take_pending_compact() {
      Some(job) => job
      None => fail("second compact job was not scheduled")
    }
    let mut second_response : Json? = None
    let mut second_done = false
    group.spawn_bg(no_wait=true, async fn() {
      second_response = Some(server.complete_compact_job(second_job))
      second_done = true
    })
    waited = 0
    while !second_started && waited < 1000 {
      @async.sleep(10)
      waited = waited + 10
    }
    assert_eq(second_started, true)
    let cancel_started = @env.now()
    match server.handle_line(
      "{\"jsonrpc\":\"2.0\",\"method\":\"request/cancel\",\"params\":{\"id\":8,\"reason\":\"user_cancel\"}}",
    ) {
      None => ()
      Some(_) => fail("request/cancel must not produce a response")
    }
    waited = 0
    while !second_done && waited < 1000 {
      @async.sleep(10)
      waited = waited + 10
    }
    let cancel_elapsed = @env.now() - cancel_started
    release_second = true
    assert_eq(second_done, true)
    assert_eq(cancel_elapsed < 800, true)
    match second_response {
      Some(response) => {
        assert_eq(json_error_code(response), -32003)
        assert_eq(response.stringify().contains("compaction cancelled"), true)
      }
      None => fail("cancelled compact did not produce a response")
    }
  })
}
