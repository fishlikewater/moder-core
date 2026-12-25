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
    }
    None => @test.fail("repaired session should load")
  }
  let stored_text = @fs.read_text(root + "/sess_repair/events.jsonl")
  @test.assert_eq(stored_text.contains("partial"), false)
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
      @test.assert_eq(value.meta.last_seq, 1)
      @test.assert_eq(value.status, "ok")
    }
    None => @test.fail("session should load after replace_events")
  }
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
      @test.assert_eq(replay.events.length(), 2)
      @test.assert_eq(replay.events[0].method_name, "turn/started")
      @test.assert_eq(replay.events[1].method_name, "tool/started")
    }
    None => @test.fail("stale busy session should load")
  }
  let running_replay = fresh.load("sess_running")
  match running_replay {
    Some(replay) => {
      @test.assert_eq(replay.meta.status, "idle")
      @test.assert_eq(replay.events.length(), 1)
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
    Some(replay) => @test.assert_eq(replay.meta.status, "idle")
    None => @test.fail("recovered session should reload")
  }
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
  let durable = store.append_event(
    "sess_transient",
    "turn/started",
    @session.make_json_object([
      ("turnId", Json::string("turn_1")),
      ("inputText", Json::string("hello")),
    ]),
  )
  @test.assert_eq(durable is Some(_), true)
  let _ = store.append_event(
    "sess_transient",
    "message/delta",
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
      @test.assert_eq(replay.last_seq, 2)
    }
    None => @test.fail("fresh session should load durable gap")
  }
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
