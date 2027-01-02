async fn test_root(prefix : String) -> String {
  @fs.tmpdir(prefix=prefix)
}

fn new_meta(
  session_id : String,
  workspace_id : String,
  updated_at : UInt64,
) -> @session.SessionMeta {
  {
    session_id: session_id,
    workspace_id: workspace_id,
    title: "测试会话",
    title_source: "custom",
    title_generation_enabled: true,
    status: "idle",
    mode: "build",
    provider_id: "p1",
    model_id: "m1",
    parent_session_id: None,
    kind: "root",
    created_at: updated_at,
    updated_at: updated_at,
    last_seq: 0,
    last_durable_seq: Some(0),
    max_steps: 64,
    run_limits: @session.RunLimits::empty(),
    run_budget: @session.RunBudget::empty(),
    goal: None,
    tool_allowlist: [],
    tool_denylist: [],
    tool_sources: None,
  }
}

async test "session store persists meta events usage and pagination" {
  let root = test_root("moder-session-store-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let store = @session.SessionStore::new(root)
  store.ensure_loaded()
  let meta = new_meta("sess_1", "ws_1", 1000)
  @test.assert_eq(store.create(meta), true)
  @test.assert_eq(store.exists("sess_1"), true)
  let meta_file = root + "/sess_1/meta.json"
  @test.assert_eq(@fs.exists(meta_file), true)
  let e1 = store.append_event("sess_1", "turn/started", @session.make_json_object([
    ("turnId", Json::string("turn_1")),
  ]))
  @test.assert_eq(e1 is Some(_), true)
  let e2 = store.append_event("sess_1", "usage/updated", @session.make_json_object([
    (
      "usage",
      @session.Usage::{ input_tokens: 12, output_tokens: 5, cache_read_tokens: 1, cache_write_tokens: 2 }.to_json(),
    ),
  ]))
  @test.assert_eq(e2 is Some(_), true)
  let loaded = store.load("sess_1")
  match loaded {
    Some(replay) => {
      @test.assert_eq(replay.status, "ok")
      @test.assert_eq(replay.last_seq, 2)
      @test.assert_eq(replay.events.length(), 2)
      @test.assert_eq(replay.events[0].seq, 1)
      @test.assert_eq(replay.events[1].seq, 2)
    }
    None => @test.fail("session should load")
  }
  let usage = store.usage("sess_1")
  @test.assert_eq(usage.input_tokens, 12)
  @test.assert_eq(usage.output_tokens, 5)
  @test.assert_eq(usage.total(), 17)
  @test.assert_eq(@fs.exists(root + "/index.json"), true)
}

async test "turn decisions recover idempotently after each projection fails" {
  for blocked_file in ["turn-terminal.json", "events.jsonl", "jobs.json", "meta.json"] {
    let root = test_root("moder-turn-commit-")
    defer {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    }
    let store = @session.SessionStore::new(root)
    let meta = new_meta("sess_commit", "ws_1", 1000)
    meta.status = "busy"
    @test.assert_eq(store.create(meta), true)
    let _ = store.append_event("sess_commit", "turn/started", @session.make_json_object([
      ("turnId", Json::string("turn_1")),
    ]))
    let usage = @session.make_json_object([
      ("turnId", Json::string("turn_1")),
      ("turnUsage", @session.Usage::{ input_tokens: 7, output_tokens: 3, cache_read_tokens: 0, cache_write_tokens: 0 }.to_json()),
      ("usage", @session.Usage::{ input_tokens: 7, output_tokens: 3, cache_read_tokens: 0, cache_write_tokens: 0 }.to_json()),
    ])
    let _ = store.record_job_snapshot(@session.make_json_object([
      ("jobId", Json::string("turn_1")), ("sessionId", Json::string("sess_commit")),
      ("kind", Json::string("turn")), ("status", Json::string("running")),
    ]), None)
    let path = root + "/sess_commit/" + blocked_file
    if blocked_file == "events.jsonl" {
      @fs.rename(path, path + ".saved", replace=true)
      @fs.mkdir(path, recursive=true, allow_existing=true)
    } else {
      @fs.mkdir(path + ".tmp", recursive=true, allow_existing=true)
    }
    let data = @session.make_json_object([
      ("turnId", Json::string("turn_1")), ("stopReason", Json::string("end_turn")),
      ("messageId", Json::string("msg_1")),
    ])
    @test.assert_eq(store.commit_turn("sess_commit", "turn_1", data, usage=usage) is None, true)
    @test.assert_eq(store.turn_commit_blocked("sess_commit"), true)
    let visible = store.events("sess_commit")
    @test.assert_eq(visible.count_if(event => event.method_name == "turn/completed"), 0)
    @test.assert_eq(visible.count_if(event => event.method_name == "usage/updated"), 0)
    if blocked_file == "events.jsonl" {
      @fs.remove(path, recursive=true, allow_missing=true)
      @fs.rename(path + ".saved", path, replace=true)
    } else {
      @fs.remove(path + ".tmp", recursive=true, allow_missing=true)
    }
    if blocked_file == "turn-terminal.json" {
      @test.assert_eq(store.commit_turn("sess_commit", "turn_1", data, usage=usage) is Some(_), true)
    }
    for _attempt in 0..<2 {
      let restarted = @session.SessionStore::new(root)
      guard restarted.load("sess_commit") is Some(replay) else { fail("replay missing") }
      @test.assert_eq(replay.meta.status, "idle")
      let mut completions = 0
      let mut usages = 0
      for event in replay.events {
        if event.method_name == "turn/completed" { completions += 1 }
        if event.method_name == "usage/updated" { usages += 1 }
      }
      @test.assert_eq(completions, 1)
      @test.assert_eq(usages, 1)
      guard restarted.find_job_snapshot("turn_1") is Some(Object(job)) else { fail("job missing") }
      @test.assert_eq(job.get("status"), Some(Json::string("completed")))
    }
  }
}

async test "persisted cancellation wins over late turn success" {
  let root = test_root("moder-turn-cancel-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let store = @session.SessionStore::new(root)
  @test.assert_eq(store.create(new_meta("sess_cancel", "ws_1", 1000)), true)
  let _ = store.append_event("sess_cancel", "turn/started", @session.make_json_object([
    ("turnId", Json::string("turn_1")),
  ]))
  let _ = store.record_job_snapshot(@session.make_json_object([
    ("jobId", Json::string("turn_1")), ("sessionId", Json::string("sess_cancel")),
    ("kind", Json::string("turn")), ("status", Json::string("cancelled")),
    ("error", Json::string("user_cancelled")),
  ]), None)
  let restarted = @session.SessionStore::new(root)
  guard restarted.load("sess_cancel") is Some(replay) else { fail("replay missing") }
  @test.assert_eq(replay.meta.status, "idle")
  guard restarted.commit_turn("sess_cancel", "turn_1", @session.make_json_object([
    ("turnId", Json::string("turn_1")), ("stopReason", Json::string("end_turn")),
  ])) is Some(event) else { fail("completion missing") }
  guard event.data is Object(fields) else { fail("invalid completion") }
  @test.assert_eq(fields.get("stopReason"), Some(Json::string("cancelled")))
  @test.assert_eq(restarted.delete("sess_cancel"), true)
  @test.assert_eq(restarted.create(new_meta("sess_cancel", "ws_1", 2000)), true)
  @test.assert_eq(restarted.commit_turn("sess_cancel", "turn_1", event.data) is None, true)
}

async test "turn acceptance journal rolls forward once without starting work" {
  let root = test_root("moder-turn-acceptance-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let store = @session.SessionStore::new(root)
  @test.assert_eq(store.create(new_meta("sess_accept", "ws_1", 1000)), true)
  let _ = store.append_event("sess_accept", "turn/started", @session.make_json_object([
    ("turnId", Json::string("old_turn")),
  ]))
  let state = @session.make_json_object([
    ("revision", @session.json_int(1)), ("rewrittenFromSeq", @session.json_int(1)),
    ("receipts", @session.make_json_object([
      ("digest", @session.make_json_object([
        ("method", Json::string("turn/edit")), ("fingerprint", Json::string("fingerprint")),
        ("turnId", Json::string("new_turn")),
      ])),
    ])),
  ])
  let intent = @session.make_json_object([
    ("sessionId", Json::string("sess_accept")), ("turnId", Json::string("new_turn")),
    ("state", state), ("events", Json::string("")),
  ])
  @fs.write_text(root + "/sess_accept/turn-acceptance.json", intent.stringify())
  for _attempt in 0..<2 {
    let restarted = @session.SessionStore::new(root)
    guard restarted.load("sess_accept") is Some(replay) else { fail("replay missing") }
    @test.assert_eq(replay.events.length(), 0)
    @test.assert_eq(restarted.history_revision("sess_accept"), 1)
    @test.assert_eq(restarted.turn_receipt("sess_accept", "digest") is Some(_), true)
    guard restarted.find_job_snapshot("new_turn") is Some(Object(job)) else { fail("job missing") }
    @test.assert_eq(job.get("status"), Some(Json::string("failed")))
  }
}

async test "session store repairs corrupted event tail" {
  let root = test_root("moder-session-repair-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let store = @session.SessionStore::new(root)
  store.ensure_loaded()
  let meta = new_meta("sess_repair", "ws_1", 2000)
  @test.assert_eq(store.create(meta), true)
  let _ = store.append_event("sess_repair", "turn/started", @session.make_json_object([
    ("turnId", Json::string("turn_1")),
  ]))
  @fs.write_text(root + "/sess_repair/events.jsonl", "{\"seq\":2,\"partial\":", append=true)
  let fresh_store = @session.SessionStore::new(root)
  let loaded = fresh_store.load("sess_repair")
  match loaded {
    Some(replay) => {
      @test.assert_eq(replay.status, "repaired")
      @test.assert_eq(replay.last_seq, 1)
      @test.assert_eq(replay.events.length(), 1)
      guard replay.recovery is Some(Object(recovery)) else { fail("repair details missing") }
      @test.assert_eq(recovery.get("historyTruncated"), Some(Json::boolean(true)))
    }
    None => @test.fail("repaired session should load")
  }
  let stored_text = @fs.read_text(root + "/sess_repair/events.jsonl")
  @test.assert_eq(stored_text.contains("partial"), false)
}

async test "legacy metadata with a transient tail is not damaged history" {
  let root = test_root("moder-session-legacy-tail-")
  defer { let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () } }
  let store = @session.SessionStore::new(root)
  let meta = new_meta("legacy", "ws", 1)
  @test.assert_eq(store.create(meta), true)
  let _ = store.append_session_updated("legacy")
  guard meta.to_json() is Object(fields) else { fail("missing meta") }
  fields.remove("lastDurableSeq")
  fields.set("lastSeq", @session.json_int(5))
  @fs.write_text(root + "/legacy/meta.json", Json::object(fields).stringify())
  let cold = @session.SessionStore::new(root)
  guard cold.load("legacy") is Some(replay) else { fail("missing replay") }
  @test.assert_eq(replay.status, "ok")
  @test.assert_eq(replay.last_seq, 5)
  @test.assert_eq(replay.last_durable_seq, 1)
  guard cold.append_session_updated("legacy") is Some(updated) else { fail("missing event") }
  @test.assert_eq(updated.seq, 6)
}

async test "torn utf8 tails keep complete events and checkpoint chunks" {
  let root = test_root("moder-torn-stream-")
  defer { let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () } }
  let store = @session.SessionStore::new(root)
  let meta = new_meta("torn", "ws", 1)
  meta.status = "busy"
  @test.assert_eq(store.create(meta), true)
  let _ = store.append_event("torn", "turn/started", @session.make_json_object([("turnId", Json::string("draft"))]))
  let chunk = String::make(4096, '字')
  for text in ["开头", chunk] {
    let _ = store.append_event("torn", "message/delta", @session.make_json_object([
      ("turnId", Json::string("draft")), ("delta", Json::string(text)),
    ]))
  }
  for name in ["events.jsonl", "partial.jsonl"] {
    @fs.write_binary(root + "/torn/" + name, b"{\"text\":\"\xe4\xb8", append=true)
  }
  let cold = @session.SessionStore::new(root)
  guard cold.load("torn") is Some(replay) else { fail("torn tail hid the entire session") }
  @test.assert_eq(replay.events.length(), 2)
  guard replay.events[1].data is Object(data) && data.get("partialMessage") is Some(Object(partial)) else { fail("missing partial") }
  @test.assert_eq(partial.get("text"), Some(Json::string("开头" + chunk)))
  guard replay.recovery is Some(Object(recovery)) else { fail("missing repair") }
  @test.assert_eq(recovery.get("historyTruncated"), Some(Json::boolean(true)))
  @test.assert_eq(@fs.exists(root + "/torn/partial.jsonl"), false)
}

async test "session store persists goal and rewrites or forks events" {
  let root = test_root("moder-session-goal-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let store = @session.SessionStore::new(root)
  store.ensure_loaded()
  let meta = new_meta("sess_goal", "ws_1", 1000)
  meta.goal = Some({
    status: "active",
    objective: "完成验证",
    created_at: 1000,
    updated_at: 1100,
    limits: @session.RunLimits::empty(),
  })
  @test.assert_eq(store.create(meta), true)
  let _ = store.append_event("sess_goal", "turn/started", @session.make_json_object([
    ("turnId", Json::string("turn_1")),
    ("inputText", Json::string("第一轮")),
  ]))
  let _ = store.append_event("sess_goal", "turn/completed", @session.make_json_object([
    ("turnId", Json::string("turn_1")),
  ]))
  let reloaded = @session.SessionStore::new(root)
  let replay = reloaded.load("sess_goal")
  match replay {
    Some(value) => {
      @test.assert_eq(value.status, "ok")
      @test.assert_eq(value.meta.goal is Some(_), true)
      match value.meta.goal {
        Some(goal) => {
          @test.assert_eq(goal.status, "active")
          @test.assert_eq(goal.objective, "完成验证")
        }
        None => @test.fail("goal must be persisted in meta.json")
      }
      @test.assert_eq(value.events.length(), 2)
    }
    None => @test.fail("session with goal should load")
  }
  let source_events = reloaded.events("sess_goal")
  let fork_meta = new_meta("sess_fork", "ws_1", 1500)
  let _ = reloaded.create(new_meta("sess_slot", "ws_1", 1400))
  let _ = reloaded.delete("sess_slot")
  let created_fork = reloaded.fork(fork_meta, [source_events[0]])
  @test.assert_eq(created_fork, true)
  let fork_replay = reloaded.load("sess_fork")
  match fork_replay {
    Some(value) => {
      @test.assert_eq(value.events.length(), 1)
      @test.assert_eq(value.events[0].seq, 1)
      @test.assert_eq(value.events[0].session_id, "sess_fork")
      @test.assert_eq(value.meta.last_seq, 1)
    }
    None => @test.fail("forked session should load")
  }
  let replaced = reloaded.replace_events("sess_goal", [source_events[0]])
  @test.assert_eq(replaced, true)
  let after_replace = reloaded.load("sess_goal")
  match after_replace {
    Some(value) => {
      @test.assert_eq(value.events.length(), 1)
      @test.assert_eq(value.meta.last_seq, 2)
      @test.assert_eq(value.status, "ok")
    }
    None => @test.fail("session should load after replace_events")
  }
  let cold = @session.SessionStore::new(root)
  guard cold.append_session_updated("sess_goal") is Some(event) else { fail("missing append") }
  @test.assert_eq(event.seq, 3)
}

async test "session store recovers stale busy status on startup" {
  let root = test_root("moder-session-stale-busy-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let store = @session.SessionStore::new(root)
  store.ensure_loaded()
  let busy_meta = new_meta("sess_busy", "ws_1", 1000)
  busy_meta.status = "busy"
  @test.assert_eq(store.create(busy_meta), true)
  let _ = store.append_event("sess_busy", "turn/started", @session.make_json_object([
    ("turnId", Json::string("turn_1")),
  ]))
  let _ = store.append_event("sess_busy", "tool/started", @session.make_json_object([
    ("turnId", Json::string("turn_1")),
    ("callId", Json::string("call_1")),
    ("tool", Json::string("shell")),
  ]))
  let running_meta = new_meta("sess_running", "ws_1", 2000)
  running_meta.status = "running"
  @test.assert_eq(store.create(running_meta), true)
  let _ = store.append_event("sess_running", "turn/started", @session.make_json_object([
    ("turnId", Json::string("turn_2")),
  ]))
  let fresh = @session.SessionStore::new(root)
  fresh.ensure_loaded()
  let busy_replay = fresh.load("sess_busy")
  match busy_replay {
    Some(replay) => {
      @test.assert_eq(replay.meta.status, "idle")
      @test.assert_eq(replay.events.length(), 3)
      @test.assert_eq(replay.events[0].method_name, "turn/started")
      @test.assert_eq(replay.events[1].method_name, "tool/started")
      @test.assert_eq(replay.events[2].method_name, "turn/completed")
      @test.assert_eq(replay.events[2].data.stringify().contains("turn_interrupted"), true)
      @test.assert_eq(replay.events[2].data.stringify().contains("partialMessage"), false)
    }
    None => @test.fail("stale busy session should load")
  }
  let running_replay = fresh.load("sess_running")
  match running_replay {
    Some(replay) => {
      @test.assert_eq(replay.meta.status, "idle")
      @test.assert_eq(replay.events.length(), 2)
    }
    None => @test.fail("stale running session should load")
  }
  let busy_text = @fs.read_text(root + "/sess_busy/meta.json")
  @test.assert_eq(busy_text.contains("\"status\":\"idle\""), true)
  let running_text = @fs.read_text(root + "/sess_running/meta.json")
  @test.assert_eq(running_text.contains("\"status\":\"idle\""), true)
  let index_text = @fs.read_text(root + "/index.json")
  @test.assert_eq(index_text.contains("\"status\":\"busy\""), false)
  @test.assert_eq(index_text.contains("\"status\":\"running\""), false)
  let again = @session.SessionStore::new(root)
  again.ensure_loaded()
  match again.load("sess_busy") {
    Some(replay) => {
      @test.assert_eq(replay.meta.status, "idle")
      @test.assert_eq(replay.events.length(), 3)
    }
    None => @test.fail("recovered session should reload")
  }
}

async test "job records ignore malformed files and roll back failed atomic writes" {
  let root = test_root("moder-session-job-atomic-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let store = @session.SessionStore::new(root)
  let session_id = "sess_jobs"
  @test.assert_eq(store.create(new_meta(session_id, "ws", 1)), true)
  let jobs_path = root + "/" + session_id + "/jobs.json"
  @fs.mkdir(jobs_path, recursive=true, allow_existing=true)
  let accepted = store.remember_job_terminal(@session.make_json_object([
    ("jobId", Json::string("job_atomic")),
    ("sessionId", Json::string(session_id)),
    ("kind", Json::string("turn")),
    ("status", Json::string("completed")),
  ]))
  @test.assert_eq(accepted, false)
  @test.assert_eq(store.job_snapshots(None).length(), 0)

  let malformed_root = test_root("moder-session-job-malformed-")
  defer {
    let _ = try @fs.remove(malformed_root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let malformed_store = @session.SessionStore::new(malformed_root)
  @test.assert_eq(malformed_store.create(new_meta("sess_malformed", "ws", 1)), true)
  @fs.write_text(malformed_root + "/sess_malformed/jobs.json", "{not-json")
  let fresh = @session.SessionStore::new(malformed_root)
  guard fresh.load("sess_malformed") is Some(_) else { fail("malformed jobs must not hide session") }
  @test.assert_eq(fresh.job_snapshots(None).length(), 0)
}

async test "session store lists filtered sessions ordered by updatedAt and deletes" {
  let root = test_root("moder-session-list-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let store = @session.SessionStore::new(root)
  store.ensure_loaded()
  let _ = store.create(new_meta("sess_a", "ws_1", 1000))
  let _ = store.create(new_meta("sess_b", "ws_2", 2000))
  let _ = store.create(new_meta("sess_c", "ws_1", 3000))
  let listed = store.list(Some("ws_1"), 10)
  @test.assert_eq(listed.length(), 2)
  @test.assert_eq(listed[0].session_id, "sess_c")
  @test.assert_eq(listed[1].session_id, "sess_a")
  let limited = store.list(None, 1)
  @test.assert_eq(limited.length(), 1)
  @test.assert_eq(limited[0].session_id, "sess_c")
  @test.assert_eq(store.delete("sess_c"), true)
  @test.assert_eq(store.exists("sess_c"), false)
  let reloaded = @session.SessionStore::new(root)
  let after = reloaded.load("sess_c")
  @test.assert_eq(after is None, true)
}

async test "transient streaming events stay in memory and replay keeps durable gaps" {
  let root = test_root("moder-session-transient-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let store = @session.SessionStore::new(root)
  store.ensure_loaded()
  @test.assert_eq(store.create(new_meta("sess_transient", "ws_1", 1000)), true)
  let delta = store.append_event(
    "sess_transient",
    "message/delta",
    @session.make_json_object([
      ("turnId", Json::string("turn_1")),
      ("partId", Json::string("part_1")),
      ("delta", Json::string("chunk")),
    ]),
  )
  @test.assert_eq(delta is Some(_), true)
  let durable = store.append_session_updated("sess_transient")
  @test.assert_eq(durable is Some(_), true)
  let _ = store.append_event(
    "sess_transient",
    "tool/progress",
    @session.make_json_object([
      ("turnId", Json::string("turn_1")),
      ("partId", Json::string("part_1")),
      ("delta", Json::string(" more")),
    ]),
  )
  let cached = store.load("sess_transient")
  match cached {
    Some(replay) => {
      @test.assert_eq(replay.status, "ok")
      @test.assert_eq(replay.events.length(), 1)
      @test.assert_eq(replay.last_seq, 3)
    }
    None => @test.fail("cached session should load")
  }
  let disk_text = @fs.read_text(root + "/sess_transient/events.jsonl")
  @test.assert_eq(disk_text.contains("message/delta"), false)
  let fresh = @session.SessionStore::new(root)
  match fresh.load("sess_transient") {
    Some(replay) => {
      @test.assert_eq(replay.status, "ok")
      @test.assert_eq(replay.events.length(), 1)
      @test.assert_eq(replay.events[0].seq, 2)
      @test.assert_eq(replay.last_seq >= 3, true)
    }
    None => @test.fail("fresh session should load durable gap")
  }
  guard fresh.append_session_updated("sess_transient") is Some(next) else { fail("missing append") }
  @test.assert_eq(next.seq > 3, true)
  let again = @session.SessionStore::new(root)
  guard again.load("sess_transient") is Some(replay) else { fail("missing replay") }
  @test.assert_eq(replay.last_seq, next.seq)
  @test.assert_eq(replay.events.length(), 2)
}

async test "cold append skips allocated ranges even after a metadata update" {
  let root = test_root("moder-session-lease-")
  defer { let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () } }
  let store = @session.SessionStore::new(root)
  let session_id = "sess_lease"
  @test.assert_eq(store.create(new_meta(session_id, "ws", 1)), true)
  for index in 0..<300 {
    let event = store.append_event(session_id, "tool/progress", @session.make_json_object([]))
    guard event is Some(item) else { fail("notification missing") }
    @test.assert_eq(item.seq, index + 1)
    if index == 275 {
      @test.assert_eq(store.update_meta(session_id), true)
    }
  }
  let cold = @session.SessionStore::new(root)
  guard cold.append_session_updated(session_id) is Some(next) else { fail("cold append missing") }
  @test.assert_eq(next.seq > 300, true)
  @test.assert_eq(cold.events(session_id).length(), 1)
}

async test "restart recovers only the current text checkpoint exactly once" {
  let root = test_root("moder-session-checkpoint-")
  defer { let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () } }
  let store = @session.SessionStore::new(root)
  let session_id = "sess_draft"
  let meta = new_meta(session_id, "ws", 1)
  meta.status = "busy"
  @test.assert_eq(store.create(meta), true)
  let turn = @session.make_json_object([("turnId", Json::string("turn_draft"))])
  let _ = store.append_event(session_id, "turn/started", turn)
  for text in ["上一步", "不应保存推理", "中断前的正文"] {
    let channel = if text == "不应保存推理" { "reasoning" } else { "text" }
    let _ = store.append_event(session_id, "message/delta", @session.make_json_object([
      ("turnId", Json::string("turn_draft")), ("channel", Json::string(channel)),
      ("delta", Json::string(text)),
    ]))
    if text == "上一步" {
      let _ = store.append_event(session_id, "message/completed", turn)
    }
  }
  let fresh = @session.SessionStore::new(root)
  guard fresh.load(session_id) is Some(replay) else { fail("recovery missing") }
  @test.assert_eq(replay.events.length(), 3)
  let completion = replay.events[2]
  @test.assert_eq(completion.method_name, "turn/completed")
  @test.assert_eq(completion.seq > 5, true)
  @test.assert_eq(completion.data.stringify().contains("turn_interrupted"), true)
  guard completion.data is Object(data) else { fail("missing completion data") }
  guard data.get("partialMessage") is Some(Object(partial)) else { fail("missing checkpoint") }
  @test.assert_eq(partial.get("status"), Some(Json::string("interrupted")))
  @test.assert_eq(partial.get("text"), Some(Json::string("中断前的正文")))
  let disk = @fs.read_text(root + "/sess_draft/events.jsonl")
  @test.assert_eq(disk.contains("message/delta"), false)
  @test.assert_eq(disk.contains("不应保存推理"), false)
  let again = @session.SessionStore::new(root)
  guard again.load(session_id) is Some(second) else { fail("second recovery missing") }
  @test.assert_eq(second.events.length(), 3)
  @test.assert_eq(second.last_seq, completion.seq)
}

async test "fork and replace preserve durable event sequence gaps" {
  let root = test_root("moder-session-sparse-fork-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let store = @session.SessionStore::new(root)
  store.ensure_loaded()
  @test.assert_eq(store.create(new_meta("sess_sparse", "ws_1", 1000)), true)
  let _ = store.append_event("sess_sparse", "turn/started", @session.make_json_object([
    ("turnId", Json::string("turn_1")),
    ("inputText", Json::string("hello")),
  ]))
  let _ = store.append_event("sess_sparse", "message/delta", @session.make_json_object([
    ("turnId", Json::string("turn_1")),
    ("partId", Json::string("part_1")),
    ("delta", Json::string("chunk")),
  ]))
  let _ = store.append_event("sess_sparse", "message/completed", @session.make_json_object([
    ("turnId", Json::string("turn_1")),
  ]))
  let source = store.events("sess_sparse")
  @test.assert_eq(source.length(), 2)
  @test.assert_eq(source[0].seq, 1)
  @test.assert_eq(source[1].seq, 3)
  let fork_meta = new_meta("sess_sparse_fork", "ws_1", 1500)
  @test.assert_eq(store.fork(fork_meta, source), true)
  let fresh = @session.SessionStore::new(root)
  match fresh.load("sess_sparse_fork") {
    Some(replay) => {
      @test.assert_eq(replay.events.length(), 2)
      @test.assert_eq(replay.events[0].seq, 1)
      @test.assert_eq(replay.events[1].seq, 3)
      @test.assert_eq(replay.meta.last_seq, 3)
    }
    None => @test.fail("forked sparse session should load")
  }
  @test.assert_eq(store.replace_events("sess_sparse", source), true)
  match fresh.load("sess_sparse") {
    Some(replay) => {
      @test.assert_eq(replay.events.length(), 2)
      @test.assert_eq(replay.events[1].seq, 3)
      @test.assert_eq(replay.meta.last_seq, 3)
    }
    None => @test.fail("replaced sparse session should load")
  }
}

async test "session store persists title metadata and defaults legacy metadata" {
  let root = test_root("moder-session-title-meta-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
  }
  let store = @session.SessionStore::new(root)
  store.ensure_loaded()
  let meta : @session.SessionMeta = {
    session_id: "sess_title",
    workspace_id: "ws_1",
    title: "自动标题",
    title_source: "generated",
    title_generation_enabled: false,
    status: "idle",
    mode: "build",
    provider_id: "p1",
    model_id: "m1",
    parent_session_id: None,
    kind: "root",
    created_at: 1000,
    updated_at: 1000,
    last_seq: 0,
    last_durable_seq: Some(0),
    max_steps: 64,
    run_limits: @session.RunLimits::empty(),
    run_budget: @session.RunBudget::empty(),
    goal: None,
    tool_allowlist: [],
    tool_denylist: [],
    tool_sources: None,
  }
  @test.assert_eq(store.create(meta), true)
  let meta_text = @fs.read_text(root + "/sess_title/meta.json")
  @test.assert_eq(meta_text.contains("\"titleSource\":\"generated\""), true)
  @test.assert_eq(meta_text.contains("\"titleGenerationEnabled\":false"), true)
  let replay = store.load("sess_title")
  match replay {
    Some(value) => {
      @test.assert_eq(value.meta.title, "自动标题")
      @test.assert_eq(value.meta.title_source, "generated")
      @test.assert_eq(value.meta.title_generation_enabled, false)
    }
    None => @test.fail("title metadata session should load")
  }
  let fresh = @session.SessionStore::new(root)
  fresh.ensure_loaded()
  match fresh.load("sess_title") {
    Some(value) => {
      @test.assert_eq(value.meta.title_source, "generated")
      @test.assert_eq(value.meta.title_generation_enabled, false)
    }
    None => @test.fail("title metadata session should reload from disk")
  }
  let legacy_default = @session.parse_session_meta(
    "{\"sessionId\":\"sess_legacy_default\",\"workspaceId\":\"ws_1\",\"title\":\"New session\",\"status\":\"idle\",\"mode\":\"build\",\"kind\":\"root\",\"createdAt\":1,\"updatedAt\":2,\"lastSeq\":0}",
  )
  match legacy_default {
    Some(value) => {
      @test.assert_eq(value.title_source, "default")
      @test.assert_eq(value.title_generation_enabled, true)
    }
    None => @test.fail("legacy default meta should parse")
  }
  let legacy_custom = @session.parse_session_meta(
    "{\"sessionId\":\"sess_legacy_custom\",\"workspaceId\":\"ws_1\",\"title\":\"修复登录页\",\"status\":\"idle\",\"mode\":\"build\",\"kind\":\"root\",\"createdAt\":1,\"updatedAt\":2,\"lastSeq\":0}",
  )
  match legacy_custom {
    Some(value) => {
      @test.assert_eq(value.title_source, "custom")
      @test.assert_eq(value.title_generation_enabled, true)
    }
    None => @test.fail("legacy custom meta should parse")
  }
  let legacy_first = @session.parse_session_meta(
    "{\"sessionId\":\"sess_legacy_first\",\"workspaceId\":\"ws_1\",\"title\":\"旧标题\",\"titleSource\":\"first_input\",\"status\":\"idle\",\"mode\":\"build\",\"kind\":\"root\",\"createdAt\":1,\"updatedAt\":2,\"lastSeq\":0}",
  )
  match legacy_first {
    Some(value) => @test.assert_eq(value.title_source, "generated")
    None => @test.fail("legacy first_input meta should parse")
  }
  let malformed_sources = @session.parse_session_meta(
    "{\"sessionId\":\"sess_bad_sources\",\"workspaceId\":\"ws_1\",\"title\":\"Business\",\"status\":\"idle\",\"mode\":\"build\",\"kind\":\"root\",\"createdAt\":1,\"updatedAt\":2,\"lastSeq\":0,\"toolSources\":\"host\"}",
  )
  @test.assert_eq(malformed_sources is None, true)
  let malformed_policy = @session.parse_session_meta(
    "{\"sessionId\":\"sess_bad_policy\",\"workspaceId\":\"ws_1\",\"title\":\"Business\",\"status\":\"idle\",\"mode\":\"build\",\"kind\":\"root\",\"createdAt\":1,\"updatedAt\":2,\"lastSeq\":0,\"toolPolicy\":{\"allowlist\":[1]}}",
  )
  @test.assert_eq(malformed_policy is None, true)
}

async test "latest context scans usage and summary snapshots in reverse order" {
  let root = test_root("moder-session-context-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch {
      _ => ()
    }
  }
  let store = @session.SessionStore::new(root)
  @test.assert_eq(store.create(new_meta("sess_context_store", "ws_1", 1000)), true)
  let usage_a_context = @session.make_json_object([
    ("marker", Json::string("usage-a")),
  ])
  let usage_a = @session.make_json_object([("context", usage_a_context)])
  let summary_b_context = @session.make_json_object([
    ("marker", Json::string("summary-b")),
  ])
  let summary_b = @session.make_json_object([
    ("summary", Json::string("short")),
    ("context", summary_b_context),
  ])
  let usage_c_context = @session.make_json_object([
    ("marker", Json::string("usage-c")),
  ])
  let usage_c = @session.make_json_object([("context", usage_c_context)])
  let summary_d_context = @session.make_json_object([
    ("marker", Json::string("summary-d")),
  ])
  let summary_d = @session.make_json_object([
    ("summary", Json::string("short again")),
    ("context", summary_d_context),
  ])
  @test.assert_eq(store.latest_context("sess_context_store") is None, true)
  let _ = store.append_event(
    "sess_context_store",
    "usage/updated",
    @session.make_json_object([("usage", Json::object(Map([])))]),
  )
  @test.assert_eq(store.latest_context("sess_context_store") is None, true)
  let _ = store.append_event("sess_context_store", "usage/updated", usage_a)
  let _ = store.append_event(
    "sess_context_store",
    "summary",
    @session.make_json_object([("summary", Json::string("no context"))]),
  )
  match store.latest_context("sess_context_store") {
    Some(value) =>
      @test.assert_eq(value.stringify(), usage_a_context.stringify())
    None => @test.fail("usage context should survive summary without context")
  }
  let _ = store.append_event("sess_context_store", "summary", summary_b)
  match store.latest_context("sess_context_store") {
    Some(value) =>
      @test.assert_eq(value.stringify(), summary_b_context.stringify())
    None => @test.fail("summary context should become latest")
  }
  let _ = store.append_event("sess_context_store", "usage/updated", usage_c)
  match store.latest_context("sess_context_store") {
    Some(value) =>
      @test.assert_eq(value.stringify(), usage_c_context.stringify())
    None => @test.fail("later usage context should supersede summary")
  }
  let _ = store.append_event("sess_context_store", "summary", summary_d)
  match store.latest_context("sess_context_store") {
    Some(value) =>
      @test.assert_eq(value.stringify(), summary_d_context.stringify())
    None => @test.fail("latest summary context should be returned")
  }
  let reloaded = @session.SessionStore::new(root)
  reloaded.ensure_loaded()
  let _ = reloaded.load("sess_context_store")
  match reloaded.latest_context("sess_context_store") {
    Some(value) =>
      @test.assert_eq(value.stringify(), summary_d_context.stringify())
    None => @test.fail("latest context should survive store reload")
  }
}

async test "latest prompt plan ignores summary events" {
  let root = test_root("moder-session-prompt-plan-")
  defer {
    let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch {
      _ => ()
    }
  }
  let store = @session.SessionStore::new(root)
  @test.assert_eq(store.create(new_meta("sess_prompt_store", "ws_1", 1000)), true)
  @test.assert_eq(store.latest_prompt_plan("sess_prompt_store") is None, true)
  let plan_a = @session.make_json_object([("marker", Json::string("plan-a"))])
  let plan_b = @session.make_json_object([("marker", Json::string("plan-b"))])
  let plan_c = @session.make_json_object([("marker", Json::string("plan-c"))])
  let plan_summary = @session.make_json_object([
    ("marker", Json::string("plan-summary")),
  ])
  let _ = store.append_event(
    "sess_prompt_store",
    "usage/updated",
    @session.make_json_object([
      ("usage", Json::object(Map([]))),
      ("promptPlan", plan_a),
    ]),
  )
  match store.latest_prompt_plan("sess_prompt_store") {
    Some(value) => @test.assert_eq(value.stringify(), plan_a.stringify())
    None => @test.fail("usage prompt plan should be available")
  }
  let _ = store.append_event(
    "sess_prompt_store",
    "summary",
    @session.make_json_object([
      ("summary", Json::string("summary must not replace prompt plan")),
      ("promptPlan", plan_summary),
    ]),
  )
  match store.latest_prompt_plan("sess_prompt_store") {
    Some(value) => @test.assert_eq(value.stringify(), plan_a.stringify())
    None => @test.fail("summary must not wipe the latest prompt plan")
  }
  let _ = store.append_event(
    "sess_prompt_store",
    "usage/updated",
    @session.make_json_object([
      ("usage", Json::object(Map([]))),
      ("promptPlan", plan_b),
    ]),
  )
  let _ = store.append_event(
    "sess_prompt_store",
    "usage/updated",
    @session.make_json_object([("usage", Json::object(Map([])))]),
  )
  match store.latest_prompt_plan("sess_prompt_store") {
    Some(value) => @test.assert_eq(value.stringify(), plan_b.stringify())
    None => @test.fail("usage without promptPlan must not hide the prior snapshot")
  }
  let _ = store.append_event(
    "sess_prompt_store",
    "usage/updated",
    @session.make_json_object([
      ("usage", Json::object(Map([]))),
      ("promptPlan", plan_c),
    ]),
  )
  match store.latest_prompt_plan("sess_prompt_store") {
    Some(value) => @test.assert_eq(value.stringify(), plan_c.stringify())
    None => @test.fail("latest usage prompt plan should win")
  }
  let reloaded = @session.SessionStore::new(root)
  reloaded.ensure_loaded()
  let _ = reloaded.load("sess_prompt_store")
  match reloaded.latest_prompt_plan("sess_prompt_store") {
    Some(value) => @test.assert_eq(value.stringify(), plan_c.stringify())
    None => @test.fail("latest prompt plan should survive store reload")
  }
  let _ = store.append_event(
    "sess_prompt_store",
    "usage/updated",
    @session.make_json_object([
      ("usage", Json::object(Map([]))),
      ("promptPlan", Json::null()),
    ]),
  )
  match store.latest_prompt_plan("sess_prompt_store") {
    Some(value) => @test.assert_eq(value, Json::null())
    None => @test.fail("present null promptPlan must win over an earlier snapshot")
  }
  let _ = store.append_event(
    "sess_prompt_store",
    "usage/updated",
    @session.make_json_object([
      ("usage", Json::object(Map([]))),
      ("promptPlan", Json::array([])),
    ]),
  )
  match store.latest_prompt_plan("sess_prompt_store") {
    Some(value) => @test.assert_eq(value, Json::array([]))
    None => @test.fail("present array promptPlan must win over an earlier snapshot")
  }
  let non_object_reloaded = @session.SessionStore::new(root)
  non_object_reloaded.ensure_loaded()
  let _ = non_object_reloaded.load("sess_prompt_store")
  match non_object_reloaded.latest_prompt_plan("sess_prompt_store") {
    Some(value) => @test.assert_eq(value, Json::array([]))
    None => @test.fail("present non-object promptPlan must survive reload")
  }
}
