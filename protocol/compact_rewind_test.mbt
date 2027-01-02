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

async fn seed_compact_provider_baseline(
  server : @protocol.Server,
  session_id : String,
) -> Json {
  let generation = server.session_generation(session_id)
  let long_text = String::make(2800, 'h')
  let _ = server.emit_event(
    session_id,
    generation,
    "turn/started",
    parse_json(
      "{\"turnId\":\"turn_seed\",\"inputText\":\"" + long_text + "\"}",
    ),
  )
  let _ = server.emit_event(
    session_id,
    generation,
    "message/completed",
    parse_json(
      "{\"turnId\":\"turn_seed\",\"message\":{\"messageId\":\"msg_seed\",\"role\":\"assistant\",\"parts\":[{\"type\":\"text\",\"text\":\"" +
      long_text +
      "\"}]}}",
    ),
  )
  let _ = server.emit_event(
    session_id,
    generation,
    "turn/completed",
    parse_json("{\"turnId\":\"turn_seed\",\"stopReason\":\"end_turn\"}"),
  )
  let model : @model.ProviderModel = {
    id: "m1",
    context_window: 8192,
    max_output: 1024,
    capabilities: [],
    token_counter: "generic-v1",
    token_counter_explicit: false,
  }
  let tracker = @context.ContextTracker::new("openai-compatible", model)
  tracker.bind_provider("p1")
  tracker.set_prompt("system baseline", [])
  tracker.add_messages(@context.build_messages(server.events(session_id), ""))
  let local_tokens = tracker.budget(model).estimated_prompt_tokens
  tracker.reconcile(
    "p1",
    "m1",
    local_tokens + 120,
    0,
    0,
    false,
    true,
  )
  let baseline = tracker.budget(model).to_json()
  let _ = server.store.append_event(
    session_id,
    "usage/updated",
    @session.make_json_object([
      (
        "usage",
        @session.Usage::{
          input_tokens: local_tokens + 120,
          output_tokens: 1,
          cache_read_tokens: 0,
          cache_write_tokens: 0,
        }.to_json(),
      ),
      ("usageComplete", Json::boolean(true)),
      ("context", baseline),
    ]),
  )
  baseline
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
    let result_context = json_field(result, "context")
    @test.assert_eq(
      json_string_field(result_context, "measurementModel"),
      "",
    )
    @test.assert_eq(
      json_string_field(result_context, "measurementSource"),
      "none",
    )
    @test.assert_eq(
      json_field(result_context, "accountingComplete"),
      Json::boolean(false),
    )
    @test.assert_eq(
      json_number_field(result_context, "usedTokens"),
      0.0,
    )
    let mut summary_context : Json? = None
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
                summary_context = Some(json_field(data, "context"))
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
    match summary_context {
      Some(context) => {
        @test.assert_eq(
          context.stringify(),
          result_context.stringify(),
        )
      }
      None => fail("summary event must carry compaction context")
    }
    let after_compact_get = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":71,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_compact\"}}",
    )
    let get_context = json_field(
      json_field(after_compact_get, "result"),
      "context",
    )
    @test.assert_eq(
      json_string_field(get_context, "measurementModel"),
      "",
    )
    @test.assert_eq(
      json_string_field(get_context, "measurementSource"),
      "none",
    )
    @test.assert_eq(
      json_field(get_context, "accountingComplete"),
      Json::boolean(false),
    )
    @test.assert_eq(
      json_number_field(get_context, "usedTokens"),
      0.0,
    )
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
  @test.assert_eq(
    server.events("sess_provider_fail").filter(fn(event) {
      event.method_name == "summary"
    }).length(),
    0,
  )
  @test.assert_eq(server.store.latest_context("sess_provider_fail") is None, true)
  let _ = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"config/providers/set\",\"params\":{\"providers\":[]}}",
  )
  let no_model = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":15,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_fail\"}}",
  )
  @test.assert_eq(json_error_code(no_model), -32006)
  @test.assert_eq(
    server.events("sess_fail").filter(fn(event) {
      event.method_name == "summary"
    }).length(),
    0,
  )
  let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  let _ = try @fs.remove(workspace, recursive=true, allow_missing=true) catch { _ => () }
}

async test "session compact with provider baseline keeps accounting complete and savings" {
  let root = @fs.tmpdir(prefix="moder-compact-baseline-")
  let workspace = @fs.tmpdir(prefix="moder-compact-baseline-ws-")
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
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let _ = conn.text.read_all()
        request_count += 1
        conn.send_response(200, "OK")
        let content = if request_count == 1 {
          "压缩摘要保留关键结论"
        } else {
          "   "
        }
        conn.text.write(
          "data: {\"choices\":[{\"delta\":{\"content\":\"" +
          content +
          "\"}}]}\n\n",
        )
        conn.text.write(
          "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":850,\"completion_tokens\":18}}\n\n",
        )
        conn.text.write("data: [DONE]\n\n")
        conn.end_response()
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
        "sk-compact-baseline-secret",
      ),
    )
    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cr\",\"sessionId\":\"sess_compact_baseline\",\"title\":\"baseline compact\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
    )
    let baseline = seed_compact_provider_baseline(
      server,
      "sess_compact_baseline",
    )
    let compact = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_compact_baseline\"}}",
    )
    let result = json_field(compact, "result")
    @test.assert_eq(json_field(result, "compacted"), Json::boolean(true))
    let context = json_field(result, "context")
    @test.assert_eq(
      json_string_field(context, "measurementSource"),
      "none",
    )
    @test.assert_eq(json_string_field(context, "measurementModel"), "")
    @test.assert_eq(json_string_field(context, "counterProfile"), "generic-v1")
    @test.assert_eq(
      json_string_field(context, "counterSource"),
      "generic-fallback",
    )
    @test.assert_eq(json_string_field(context, "source"), "core-estimate")
    @test.assert_eq(
      json_field(context, "accountingComplete"),
      Json::boolean(true),
    )
    @test.assert_eq(
      json_number_field(context, "systemTokens"),
      json_number_field(baseline, "systemTokens"),
    )
    @test.assert_eq(
      json_number_field(context, "toolTokens"),
      json_number_field(baseline, "toolTokens"),
    )
    @test.assert_eq(
      json_number_field(context, "measuredPromptTokens"),
      0.0,
    )
    @test.assert_eq(json_number_field(context, "incrementalTokens"), 0.0)
    @test.assert_eq(json_number_field(context, "calibrationDeltaTokens"), 0.0)
    let before = json_number_field(context, "compressionBeforeTokens")
    let after = json_number_field(context, "compressionAfterTokens")
    let savings = json_number_field(context, "compressionSavingsTokens")
    @test.assert_eq(
      json_number_field(context, "usedTokens"),
      json_number_field(context, "estimatedPromptTokens"),
    )
    @test.assert_eq(after, json_number_field(context, "estimatedPromptTokens"))
    @test.assert_eq(savings, before - after)
    @test.assert_eq(before > after && savings > 0.0, true)
    @test.assert_eq(
      json_number_field(context, "nextRequestBudgetTokens"),
      json_number_field(context, "remainingTokens"),
    )
    @test.assert_eq(
      json_number_field(context, "remainingTokens"),
      json_number_field(context, "effectiveWindowTokens") -
      json_number_field(context, "usedTokens"),
    )
    let summary_events = server.events("sess_compact_baseline").filter(fn(event) {
      event.method_name == "summary"
    })
    @test.assert_eq(summary_events.length(), 1)
    let summary_context = json_field(summary_events[0].data, "context")
    @test.assert_eq(summary_context.stringify(), context.stringify())
    let after_get = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/get\",\"params\":{\"sessionId\":\"sess_compact_baseline\"}}",
    )
    @test.assert_eq(
      json_field(json_field(after_get, "result"), "context").stringify(),
      context.stringify(),
    )

    let _ = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_cr\",\"sessionId\":\"sess_compact_empty\",\"title\":\"empty compact\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"build\"}}",
    )
    let empty_baseline = seed_compact_provider_baseline(
      server,
      "sess_compact_empty",
    )
    let empty_compact = run_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/compact\",\"params\":{\"sessionId\":\"sess_compact_empty\"}}",
    )
    @test.assert_eq(json_error_code(empty_compact), -32603)
    @test.assert_eq(
      json_string_field(json_error(empty_compact), "message").contains(
        "compaction_not_committed",
      ),
      true,
    )
    let empty_summaries = server.events("sess_compact_empty").filter(
      fn(event) { event.method_name == "summary" },
    )
    @test.assert_eq(empty_summaries.length(), 0)
    match server.store.latest_context("sess_compact_empty") {
      Some(latest) =>
        @test.assert_eq(latest.stringify(), empty_baseline.stringify())
      None => @test.fail("empty compaction removed baseline context")
    }
    @test.assert_eq(request_count, 2)
  })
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
  let _ = server.store.append_event(
    "sess_rew",
    "turn/started",
    @json.parse("{\"turnId\":\"turn_rew\"}"),
  )
  let _ = server.store.append_event(
    "sess_rew",
    "turn/started",
    @json.parse("{\"turnId\":\"turn_none\"}"),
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
  let existing_write = @tools.write_file_checked(
    ctx,
    existing,
    "changed-content",
    Some(@tools.file_content_hash("original-content")),
  )
  @test.assert_eq(existing_write is Ok(_), true)
  let created_write = @tools.write_file_checked(
    ctx,
    created,
    "new-file-content",
    None,
  )
  @test.assert_eq(created_write is Ok(_), true)
  let before_preview = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":31,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_rew\",\"fromSeq\":1,\"limit\":50}}",
  )
  let preview = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":32,\"method\":\"session/rewindFiles\",\"params\":{\"sessionId\":\"sess_rew\",\"turnId\":\"turn_rew\",\"dryRun\":true}}",
  )
  let preview_result = json_field(preview, "result")
  @test.assert_eq(json_field(preview_result, "dryRun"), Json::boolean(true))
  @test.assert_eq(
    json_field(preview_result, "wouldRestore").stringify().contains("a.txt"),
    true,
  )
  @test.assert_eq(
    json_field(preview_result, "wouldRestore").stringify().contains("new.txt"),
    true,
  )
  @test.assert_eq(@fs.read_text(existing), "changed-content")
  @test.assert_eq(@fs.read_text(created), "new-file-content")
  let after_preview = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":33,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_rew\",\"fromSeq\":1,\"limit\":50}}",
  )
  @test.assert_eq(
    json_field(json_field(before_preview, "result"), "events").stringify(),
    json_field(json_field(after_preview, "result"), "events").stringify(),
  )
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
  let unknown_turn = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":71,\"method\":\"session/rewindFiles\",\"params\":{\"sessionId\":\"sess_rew\",\"turnId\":\"turn_unknown\"}}",
  )
  @test.assert_eq(json_error_code(unknown_turn), -32602)
  let unsafe_turn = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":72,\"method\":\"session/rewindFiles\",\"params\":{\"sessionId\":\"sess_rew\",\"turnId\":\"..\\\\escape\"}}",
  )
  @test.assert_eq(json_error_code(unsafe_turn), -32602)
  let bad_dry_run = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":73,\"method\":\"session/rewindFiles\",\"params\":{\"sessionId\":\"sess_rew\",\"turnId\":\"turn_rew\",\"dryRun\":\"yes\"}}",
  )
  @test.assert_eq(json_error_code(bad_dry_run), -32602)
  let empty = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"session/rewindFiles\",\"params\":{\"sessionId\":\"sess_rew\",\"turnId\":\"turn_none\"}}",
  )
  @test.assert_eq(
    json_field(json_field(empty, "result"), "restored").stringify(),
    "[]",
  )
  let before_conflict = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":81,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_rew\",\"fromSeq\":1,\"limit\":50}}",
  )
  @fs.write_text(existing, "external-after-rewind")
  let conflict_preview = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":82,\"method\":\"session/rewindFiles\",\"params\":{\"sessionId\":\"sess_rew\",\"turnId\":\"turn_rew\",\"dryRun\":true}}",
  )
  let conflict_preview_result = json_field(conflict_preview, "result")
  @test.assert_eq(json_field(conflict_preview_result, "dryRun"), Json::boolean(true))
  @test.assert_eq(
    json_field(conflict_preview_result, "wouldRestore").stringify(),
    "[]",
  )
  @test.assert_eq(
    json_field(conflict_preview_result, "failed").stringify().contains("a.txt"),
    true,
  )
  @test.assert_eq(
    json_field(conflict_preview_result, "conflicts").stringify().contains("external_modified"),
    true,
  )
  @test.assert_eq(@fs.read_text(existing), "external-after-rewind")
  let conflict_actual = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":83,\"method\":\"session/rewindFiles\",\"params\":{\"sessionId\":\"sess_rew\",\"turnId\":\"turn_rew\"}}",
  )
  let conflict_actual_result = json_field(conflict_actual, "result")
  @test.assert_eq(
    json_field(conflict_actual_result, "restored").stringify(),
    "[]",
  )
  @test.assert_eq(
    json_field(conflict_actual_result, "failed").stringify().contains("a.txt"),
    true,
  )
  @test.assert_eq(
    json_field(conflict_actual_result, "conflicts").stringify().contains("external_modified"),
    true,
  )
  @test.assert_eq(@fs.read_text(existing), "external-after-rewind")
  let after_conflict = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":84,\"method\":\"session/events\",\"params\":{\"sessionId\":\"sess_rew\",\"fromSeq\":1,\"limit\":50}}",
  )
  @test.assert_eq(
    json_field(json_field(before_conflict, "result"), "events").stringify(),
    json_field(json_field(after_conflict, "result"), "events").stringify(),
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
          let _ = try {
            conn.send_response(200, "OK")
            conn.text.write(
              "data: {\"choices\":[],\"usage\":{\"prompt_tokens\":6,\"completion_tokens\":2}}\n\n",
            )
            conn.flush_partial_data()
            let mut waited = 0
            while !release_second && waited < 1500 {
              @async.sleep(20)
              waited = waited + 20
            }
            conn.text.write("data: [DONE]\n\n")
            conn.end_response()
            true
          } catch {
            _ => false
          }
          return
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
    let first_summary_events = server.events("sess_async").filter(fn(event) {
      event.method_name == "summary"
    })
    assert_eq(first_summary_events.length(), 1)
    let first_summary_context = json_field(
      first_summary_events[0].data,
      "context",
    )
    assert_eq(
      json_field(first_summary_context, "accountingComplete"),
      Json::boolean(false),
    )
    match first_response {
      Some(response) => {
        let result = json_field(response, "result")
        assert_eq(json_field(result, "compacted"), Json::boolean(true))
        assert_eq(json_number_field(result, "summarySeq") >= 1.0, true)
        assert_eq(
          json_field(result, "context").stringify(),
          first_summary_context.stringify(),
        )
      }
      None => fail("compact did not produce a response")
    }
    let generation = server.session_generation("sess_async")
    let _ = server.emit_event(
      "sess_async",
      generation,
      "turn/started",
      @json.parse("{\"turnId\":\"new\",\"inputText\":\"new history\"}"),
    )
    let _ = server.emit_event(
      "sess_async",
      generation,
      "message/completed",
      @json.parse("{\"message\":{\"role\":\"assistant\",\"parts\":[{\"type\":\"text\",\"text\":\"new answer\"}]}}"),
    )
    let _ = server.emit_event(
      "sess_async",
      generation,
      "turn/completed",
      @json.parse("{\"turnId\":\"new\"}"),
    )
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
    @async.sleep(100)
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
        match response {
          Object(fields) => assert_eq(fields.get("result") is None, true)
          _ => fail("cancelled compact response must be an error object")
        }
      }
      None => fail("cancelled compact did not produce a response")
    }
    let final_summaries = server.events("sess_async").filter(fn(event) {
      event.method_name == "summary"
    })
    assert_eq(final_summaries.length(), 1)
    let final_context = json_field(final_summaries[0].data, "context")
    assert_eq(
      json_number_field(final_context, "compressionSavingsTokens") >= 0,
      true,
    )
    match server.store.latest_context("sess_async") {
      Some(latest) =>
        assert_eq(latest.stringify(), first_summary_context.stringify())
      None => fail("cancelled compaction removed committed context")
    }
    let usage_events = server.events("sess_async").filter(event => event.method_name == "usage/updated")
    assert_eq(usage_events.length(), 2)
    let cancelled_usage = usage_events[1].data
    assert_eq(json_field(cancelled_usage, "usageComplete"), Json::boolean(false))
  })
}
