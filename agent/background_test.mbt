fn agent_bg_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn agent_bg_parse(text : String) -> Json {
  try @json.parse(text) catch { _ => abort("expected JSON: " + text) }
}

async fn agent_bg_line(server : @protocol.Server, line : String) -> Json {
  match server.handle_line(line) {
    Some(text) => agent_bg_parse(text)
    None =>
      match server.take_pending_compact() {
        Some(job) => server.complete_compact_job(job)
        None => fail("expected protocol response")
      }
  }
}

fn agent_bg_init_line(workspace_norm : String) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_bg\",\"root\":\"" +
  workspace_norm +
  "\"}}}"
}

fn agent_bg_provider_line(port : UInt16) -> String {
  "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:" +
  port.to_string() +
  "/v1\",\"apiKey\":\"sk-test-bg-agent\",\"models\":[{\"id\":\"m1\",\"contextWindow\":8192,\"maxOutput\":1024}]}]}}"
}

fn agent_bg_json_field(value : Json, key : String) -> Json {
  match value {
    Object(map) =>
      match map.get(key) {
        Some(field) => field
        None => abort("missing JSON field: " + key + " in " + value.stringify())
      }
    _ => abort("expected JSON object while reading field: " + key)
  }
}

fn agent_bg_string_field(value : Json, key : String) -> String {
  match agent_bg_json_field(value, key) {
    String(text) => text
    _ => abort("expected string JSON field: " + key)
  }
}

fn agent_bg_tool_delta(
  call_id : String,
  tool_name : String,
  arguments : String,
) -> String {
  let tool_call = agent_bg_obj([
    ("index", Json::number(0.0, repr="0")),
    ("id", Json::string(call_id)),
    (
      "function",
      agent_bg_obj([
        ("name", Json::string(tool_name)),
        ("arguments", Json::string(arguments)),
      ]),
    ),
  ])
  let delta = agent_bg_obj([
    ("choices", Json::array([
      agent_bg_obj([
        ("delta", agent_bg_obj([
          ("tool_calls", Json::array([tool_call])),
        ])),
      ]),
    ])),
  ])
  "data: " + delta.stringify() + "\n\n"
}

fn agent_bg_text_delta(text : String) -> String {
  let delta = agent_bg_obj([
    ("choices", Json::array([
      agent_bg_obj([
        ("delta", agent_bg_obj([("content", Json::string(text))])),
      ]),
    ])),
  ])
  "data: " + delta.stringify() + "\n\n"
}

fn agent_bg_tool_names(body : Json) -> Array[String] {
  let names : Array[String] = []
  match body {
    Object(map) =>
      match map.get("tools") {
        Some(Array(tools)) =>
          for tool in tools {
            match tool {
              Object(tool_obj) =>
                match tool_obj.get("function") {
                  Some(Object(function_obj)) =>
                    match function_obj.get("name") {
                      Some(String(name)) => names.push(name)
                      _ => ()
                    }
                  _ => ()
                }
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  names
}

fn agent_bg_event_string(event : @session.SessionEvent, key : String) -> String {
  match event.data {
    Object(map) =>
      match map.get(key) {
        Some(String(value)) => value
        _ => ""
      }
    _ => ""
  }
}

fn agent_bg_event_bool(event : @session.SessionEvent, key : String) -> Bool {
  match event.data {
    Object(map) =>
      match map.get(key) {
        Some(True) => true
        _ => false
      }
    _ => false
  }
}

fn agent_bg_event_error_code(event : @session.SessionEvent) -> String {
  match event.data {
    Object(map) =>
      match map.get("error") {
        Some(Object(error_obj)) =>
          match error_obj.get("code") {
            Some(String(value)) => value
            _ => ""
          }
        _ => ""
      }
    _ => ""
  }
}

fn agent_bg_background_status(
  server : @protocol.Server,
  session_id : String,
  job_id : String,
) -> String {
  let mut status = ""
  for event in server.events(session_id) {
    if event.method_name == "background/updated" &&
      agent_bg_event_string(event, "id") == job_id {
      status = agent_bg_event_string(event, "status")
    }
  }
  status
}

fn agent_bg_background_event(
  server : @protocol.Server,
  session_id : String,
  kind : String,
  status : String,
) -> @session.SessionEvent? {
  let mut found : @session.SessionEvent? = None
  for event in server.events(session_id) {
    if event.method_name == "background/updated" &&
      agent_bg_event_string(event, "kind") == kind &&
      agent_bg_event_string(event, "status") == status {
      found = Some(event)
    }
  }
  found
}

fn agent_bg_latest_tool(
  server : @protocol.Server,
  session_id : String,
  tool_name : String,
) -> @session.SessionEvent? {
  let mut found : @session.SessionEvent? = None
  for event in server.events(session_id) {
    if event.method_name == "tool/completed" &&
      agent_bg_event_string(event, "tool") == tool_name {
      found = Some(event)
    }
  }
  found
}

fn agent_bg_event_count(
  server : @protocol.Server,
  session_id : String,
  method_name : String,
  key : String,
  value : String,
) -> Int {
  let mut count = 0
  for event in server.events(session_id) {
    if event.method_name == method_name &&
      agent_bg_event_string(event, key) == value {
      count = count + 1
    }
  }
  count
}

fn agent_bg_artifact_path(output : String) -> String {
  let marker = "(artifact: "
  let chars = output.to_array()
  let marker_chars = marker.to_array()
  let mut index = 0
  let mut start = -1
  while index + marker_chars.length() <= chars.length() {
    let mut matched = true
    let mut inner = 0
    while inner < marker_chars.length() {
      if chars[index + inner] != marker_chars[inner] {
        matched = false
      }
      inner = inner + 1
    }
    if matched {
      start = index + marker_chars.length()
      break
    }
    index = index + 1
  }
  if start < 0 {
    return ""
  }
  let builder = StringBuilder()
  let mut pos = start
  while pos < chars.length() && chars[pos] != ')' {
    builder.write_char(chars[pos])
    pos = pos + 1
  }
  builder.to_string()
}

async fn agent_bg_poll_until_status(
  server : @protocol.Server,
  session_id : String,
  job_id : String,
  target : String,
  max_steps : Int,
) -> Bool {
  let mut step = 0
  while step < max_steps {
    server.poll_background_jobs()
    if agent_bg_background_status(server, session_id, job_id) == target {
      return true
    }
    @async.sleep(20)
    step = step + 1
  }
  false
}

async fn agent_bg_wait_file(path : String, max_steps : Int) -> Bool {
  let mut step = 0
  while step < max_steps {
    if @fs.exists(path) {
      return true
    }
    @async.sleep(20)
    step = step + 1
  }
  false
}

async fn agent_bg_wait_background(
  server : @protocol.Server,
  session_id : String,
  kind : String,
  status : String,
  max_steps : Int,
) -> @session.SessionEvent? {
  let mut step = 0
  while step < max_steps {
    match agent_bg_background_event(server, session_id, kind, status) {
      Some(event) => return Some(event)
      None => ()
    }
    @async.sleep(20)
    step = step + 1
  }
  None
}

async test "background shell tool lifecycle reports events polls exit and cancels" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let counts : Map[String, Int] = Map([])
    let mut release_interrupt_response = false
    let mut interrupt_request_started = false
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body = conn.text.read_all()
        let marker = if body.contains("BGSHELLOKMARK") {
          "BGSHELLOKMARK"
        } else if body.contains("BGSHELLFAILMARK") {
          "BGSHELLFAILMARK"
        } else if body.contains("BGSHELLCANCELMARK") {
          "BGSHELLCANCELMARK"
        } else if body.contains("BGSHELLINTMARK") {
          "BGSHELLINTMARK"
        } else if body.contains("BGSHELLDELMARK") {
          "BGSHELLDELMARK"
        } else {
          "UNKNOWN"
        }
        let count = match counts.get(marker) {
          Some(value) => value
          None => 0
        }
        counts.set(marker, count + 1)
        let command = if marker == "BGSHELLOKMARK" {
          "echo bg-ok-out"
        } else if marker == "BGSHELLFAILMARK" {
          "node -e \"console.log('bg-fail-out'); throw new Error('boom')\""
        } else if marker == "BGSHELLCANCELMARK" {
          "echo started > cancel-started.txt; node -e \"require('fs').writeFileSync('cancel-ready.txt','1'); setTimeout(function(){require('fs').writeFileSync('late-cancel.txt','late')},3000)\""
        } else if marker == "BGSHELLINTMARK" {
          "echo started > int-started.txt; node -e \"require('fs').writeFileSync('int-ready.txt','1'); setTimeout(function(){require('fs').writeFileSync('late-int.txt','late')},3000)\""
        } else {
          "echo started > del-started.txt; node -e \"require('fs').writeFileSync('del-ready.txt','1'); setTimeout(function(){require('fs').writeFileSync('late-del.txt','late')},3000)\""
        }
        let sent = try {
          conn.send_response(200, "OK")
          if marker == "BGSHELLINTMARK" && count >= 1 {
            interrupt_request_started = true
            let mut waited = 0
            while !release_interrupt_response && waited < 8000 {
              @async.sleep(20)
              waited = waited + 20
            }
            conn.text.write(agent_bg_text_delta("中断前不应该完成"))
            conn.text.write("data: [DONE]\n\n")
            conn.end_response()
          } else if count == 0 && marker != "UNKNOWN" {
            let args = agent_bg_obj([
              ("command", Json::string(command)),
              ("background", Json::boolean(true)),
            ]).stringify()
            conn.text.write(
              agent_bg_tool_delta("call_bg_" + marker, "shell", args),
            )
            conn.text.write("data: [DONE]\n\n")
            conn.end_response()
          } else {
            conn.text.write(agent_bg_text_delta("后台任务已处理-" + marker))
            conn.text.write("data: [DONE]\n\n")
            conn.end_response()
          }
          true
        } catch {
          _ => false
        }
        let _ = sent
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-bg-agent-root-")
    let workspace = @fs.tmpdir(prefix="moder-bg-agent-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      session_root,
      true,
    )
    let _ = agent_bg_line(server, agent_bg_init_line(workspace_norm))
    let _ = agent_bg_line(server, agent_bg_provider_line(port))
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_bg_ok\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )

    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_bg_ok\",\"input\":{\"text\":\"BGSHELLOKMARK\"}}}",
    )
    let ok_job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected ok turn job")
    }
    @agent.run_turn(server, ok_job)
    let ok_event = match agent_bg_wait_background(
      server,
      "sess_bg_ok",
      "bash",
      "running",
      300,
    ) {
      Some(event) => event
      None => fail("expected bash running event")
    }
    let ok_id = agent_bg_event_string(ok_event, "id")
    assert_eq(agent_bg_event_string(ok_event, "parentTurnId"), ok_job.turn_id)
    assert_true(ok_id.has_prefix("bg_"))
    assert_eq(agent_bg_event_string(ok_event, "summary"), "echo bg-ok-out")
    let ok_tool = match agent_bg_latest_tool(server, "sess_bg_ok", "shell") {
      Some(event) => event
      None => fail("expected shell tool completion")
    }
    assert_eq(agent_bg_event_bool(ok_tool, "ok"), true)
    let ok_output = agent_bg_event_string(ok_tool, "output")
    assert_true(ok_output.contains("background job started: " + ok_id))
    let ok_artifact = agent_bg_artifact_path(ok_output)
    let ok_expected_artifact = @platform.path_join(
      @platform.path_join(server.session_directory("sess_bg_ok"), "artifacts"),
      ok_id + ".log",
    )
    assert_eq(ok_artifact, ok_expected_artifact)
    assert_true(ok_artifact.has_suffix("/artifacts/" + ok_id + ".log"))
    assert_eq(
      agent_bg_poll_until_status(
        server,
        "sess_bg_ok",
        ok_id,
        "completed",
        500,
      ),
      true,
    )
    assert_eq(@fs.exists(ok_artifact), true)
    assert_true(@fs.read_text(ok_artifact).contains("bg-ok-out"))

    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_bg_fail\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_bg_fail\",\"input\":{\"text\":\"BGSHELLFAILMARK\"}}}",
    )
    let fail_job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected fail turn job")
    }
    @agent.run_turn(server, fail_job)
    let fail_event = match agent_bg_wait_background(
      server,
      "sess_bg_fail",
      "bash",
      "running",
      300,
    ) {
      Some(event) => event
      None => fail("expected bash fail running event")
    }
    let fail_id = agent_bg_event_string(fail_event, "id")
    assert_eq(fail_id == ok_id, false)
    let fail_tool = match agent_bg_latest_tool(server, "sess_bg_fail", "shell") {
      Some(event) => event
      None => fail("expected fail shell tool completion")
    }
    let fail_artifact = agent_bg_artifact_path(
      agent_bg_event_string(fail_tool, "output"),
    )
    assert_eq(
      agent_bg_poll_until_status(
        server,
        "sess_bg_fail",
        fail_id,
        "failed",
        500,
      ),
      true,
    )
    assert_eq(@fs.exists(fail_artifact), true)
    assert_true(@fs.read_text(fail_artifact).contains("bg-fail-out"))

    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":7,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_bg_cancel\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":8,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_bg_cancel\",\"input\":{\"text\":\"BGSHELLCANCELMARK\"}}}",
    )
    let cancel_job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected cancel turn job")
    }
    @agent.run_turn(server, cancel_job)
    let cancel_started = agent_bg_wait_file(
      @platform.path_join(workspace_norm, "cancel-started.txt"),
      500,
    )
    assert_eq(cancel_started, true)
    let cancel_ready = agent_bg_wait_file(
      @platform.path_join(workspace_norm, "cancel-ready.txt"),
      500,
    )
    assert_eq(cancel_ready, true)
    let cancel_event = match agent_bg_background_event(
      server,
      "sess_bg_cancel",
      "bash",
      "running",
    ) {
      Some(event) => event
      None => fail("expected cancel bash running event")
    }
    let cancel_id = agent_bg_event_string(cancel_event, "id")
    server.process_line(
      "{\"jsonrpc\":\"2.0\",\"method\":\"request/cancel\",\"params\":{\"id\":\"" +
      cancel_id +
      "\",\"reason\":\"agent_cancel\"}}",
    )
    assert_eq(
      agent_bg_background_status(server, "sess_bg_cancel", cancel_id),
      "cancelled",
    )
    @async.sleep(3300)
    assert_eq(
      @fs.exists(@platform.path_join(workspace_norm, "late-cancel.txt")),
      false,
    )

    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":9,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_bg_int\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":10,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_bg_int\",\"input\":{\"text\":\"BGSHELLINTMARK\"}}}",
    )
    let interrupt_job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected interrupt turn job")
    }
    let interrupt_done : Array[Bool] = [false]
    group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
      @agent.run_turn(server, interrupt_job)
      interrupt_done[0] = true
    })
    let int_event = match agent_bg_wait_background(
      server,
      "sess_bg_int",
      "bash",
      "running",
      300,
    ) {
      Some(event) => event
      None => fail("expected interrupt bash running event")
    }
    let int_id = agent_bg_event_string(int_event, "id")
    let int_ready = agent_bg_wait_file(
      @platform.path_join(workspace_norm, "int-ready.txt"),
      500,
    )
    assert_eq(int_ready, true)
    let mut interrupt_wait = 0
    while !interrupt_request_started && interrupt_wait < 1000 {
      @async.sleep(10)
      interrupt_wait = interrupt_wait + 10
    }
    assert_eq(interrupt_request_started, true)
    let interrupted = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":11,\"method\":\"turn/interrupt\",\"params\":{\"sessionId\":\"sess_bg_int\",\"turnId\":\"" +
      interrupt_job.turn_id +
      "\"}}",
    )
    assert_eq(
      agent_bg_json_field(agent_bg_json_field(interrupted, "result"), "interrupted"),
      Json::boolean(true),
    )
    assert_eq(
      agent_bg_background_status(server, "sess_bg_int", int_id),
      "cancelled",
    )
    release_interrupt_response = true
    let mut wait_done = 0
    while !interrupt_done[0] && wait_done < 250 {
      @async.sleep(20)
      wait_done = wait_done + 1
    }
    assert_eq(interrupt_done[0], true)
    assert_eq(
      agent_bg_event_count(
        server,
        "sess_bg_int",
        "turn/completed",
        "stopReason",
        "cancelled",
      ) >= 1,
      true,
    )
    @async.sleep(3300)
    assert_eq(
      @fs.exists(@platform.path_join(workspace_norm, "late-int.txt")),
      false,
    )

    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":12,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_bg_del\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":13,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_bg_del\",\"input\":{\"text\":\"BGSHELLDELMARK\"}}}",
    )
    let delete_job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected delete turn job")
    }
    @agent.run_turn(server, delete_job)
    let del_started = agent_bg_wait_file(
      @platform.path_join(workspace_norm, "del-started.txt"),
      500,
    )
    assert_eq(del_started, true)
    let del_ready = agent_bg_wait_file(
      @platform.path_join(workspace_norm, "del-ready.txt"),
      500,
    )
    assert_eq(del_ready, true)
    let deleted = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":14,\"method\":\"session/delete\",\"params\":{\"sessionId\":\"sess_bg_del\"}}",
    )
    assert_eq(
      agent_bg_json_field(agent_bg_json_field(deleted, "result"), "deleted"),
      Json::boolean(true),
    )
    @async.sleep(3300)
    assert_eq(
      @fs.exists(@platform.path_join(workspace_norm, "late-del.txt")),
      false,
    )
  })
}

async test "task subagent returns text reports background and inherits tool policy" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let parent_calls : Array[Int] = [0]
    let child_calls : Array[Int] = [0]
    let child_requests : Array[Json] = []
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body = conn.text.read_all()
        let is_child = body.contains("TASKOKC") && !body.contains("TASKOKP")
        let sent = try {
          conn.send_response(200, "OK")
          if is_child {
            child_requests.push(agent_bg_parse(body))
            let count = child_calls[0]
            child_calls[0] = count + 1
            if count == 0 {
              let args = agent_bg_obj([
                ("path", Json::string("child-escape.txt")),
                ("content", Json::string("bad")),
              ]).stringify()
              conn.text.write(
                agent_bg_tool_delta("call_child_write", "write_file", args),
              )
            } else {
              conn.text.write(agent_bg_text_delta("子代理完成文本"))
            }
          } else {
            let count = parent_calls[0]
            parent_calls[0] = count + 1
            if count == 0 {
              let args = agent_bg_obj([
                ("prompt", Json::string("TASKOKC 子任务提示")),
                ("description", Json::string("成功子任务")),
              ]).stringify()
              conn.text.write(agent_bg_tool_delta("call_task_ok", "task", args))
            } else {
              conn.text.write(agent_bg_text_delta("父回合完成"))
            }
          }
          conn.text.write("data: [DONE]\n\n")
          conn.end_response()
          true
        } catch {
          _ => false
        }
        let _ = sent
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-task-ok-root-")
    let workspace = @fs.tmpdir(prefix="moder-task-ok-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      session_root,
      true,
    )
    let _ = agent_bg_line(server, agent_bg_init_line(workspace_norm))
    let _ = agent_bg_line(server, agent_bg_provider_line(port))
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_task_ok\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\",\"kind\":\"background\",\"toolPolicy\":{\"allowlist\":[\"task\",\"read_file\"],\"denylist\":[\"shell\",\"write_file\"]}}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_task_ok\",\"input\":{\"text\":\"TASKOKP 请委派子任务\"}}}",
    )
    let parent_job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected task parent job")
    }
    @agent.run_turn(server, parent_job)
    assert_eq(child_requests.length() >= 2, true)
    let child_tools = agent_bg_tool_names(child_requests[0])
    assert_eq(child_tools.contains("task"), true)
    assert_eq(child_tools.contains("read_file"), true)
    assert_eq(child_tools.contains("shell"), false)
    assert_eq(child_tools.contains("write_file"), false)
    let running = match agent_bg_background_event(
      server,
      "sess_task_ok",
      "subagent",
      "running",
    ) {
      Some(event) => event
      None => fail("expected parent background running for task")
    }
    let child_id = agent_bg_event_string(running, "id")
    assert_eq(child_id == "sess_task_ok", false)
    assert_eq(
      agent_bg_event_string(running, "parentTurnId"),
      parent_job.turn_id,
    )
    assert_eq(agent_bg_event_string(running, "summary"), "成功子任务")
    assert_eq(
      agent_bg_background_status(server, "sess_task_ok", child_id),
      "completed",
    )
    let task_tool = match agent_bg_latest_tool(server, "sess_task_ok", "task") {
      Some(event) => event
      None => fail("expected task tool completion")
    }
    assert_eq(agent_bg_event_bool(task_tool, "ok"), true)
    assert_true(
      agent_bg_event_string(task_tool, "output").contains("子代理完成文本"),
    )
    assert_eq(
      @fs.exists(@platform.path_join(workspace_norm, "child-escape.txt")),
      false,
    )
    let child_get = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/get\",\"params\":{\"sessionId\":\"" +
      child_id +
      "\"}}",
    )
    let child_session = agent_bg_json_field(
      agent_bg_json_field(child_get, "result"),
      "session",
    )
    assert_eq(agent_bg_string_field(child_session, "kind"), "subagent")
    assert_eq(
      agent_bg_string_field(child_session, "parentSessionId"),
      "sess_task_ok",
    )
    assert_eq(agent_bg_string_field(child_session, "mode"), "yolo")
    assert_eq(
      agent_bg_string_field(
        agent_bg_json_field(child_session, "model"),
        "providerId",
      ),
      "p1",
    )
    assert_eq(
      agent_bg_string_field(
        agent_bg_json_field(child_session, "model"),
        "modelId",
      ),
      "m1",
    )
    let child_denied = match agent_bg_latest_tool(
      server,
      child_id,
      "write_file",
    ) {
      Some(event) => event
      None => fail("expected denied child write_file tool event")
    }
    assert_eq(agent_bg_event_bool(child_denied, "ok"), false)
    assert_eq(agent_bg_event_error_code(child_denied), "permission_denied")
    assert_eq(
      agent_bg_event_count(
        server,
        child_id,
        "turn/completed",
        "stopReason",
        "end_turn",
      ),
      1,
    )
    assert_eq(agent_bg_event_string(child_denied, "output"), "")
  })
}

async test "task subagent maps child failure and max steps to tool failure" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let parent_counts : Map[String, Int] = Map([])
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body = conn.text.read_all()
        let child_error = body.contains("CERRMARK") &&
          !body.contains("PERRMARK")
        let child_max = body.contains("CMAXMARK") &&
          !body.contains("PMAXMARK")
        let sent = try {
          if child_error {
            conn.send_response(400, "Bad Request")
            conn.end_response()
          } else {
            conn.send_response(200, "OK")
            if child_max {
              let args = agent_bg_obj([
                ("path", Json::string("missing-max-step.txt")),
              ]).stringify()
              conn.text.write(
                agent_bg_tool_delta("call_child_max", "read_file", args),
              )
            } else {
              let marker = if body.contains("PERRMARK") {
                "PERRMARK"
              } else if body.contains("PMAXMARK") {
                "PMAXMARK"
              } else {
                "UNKNOWN"
              }
              let count = match parent_counts.get(marker) {
                Some(value) => value
                None => 0
              }
              parent_counts.set(marker, count + 1)
              if count == 0 && marker == "PERRMARK" {
                let args = agent_bg_obj([
                  ("prompt", Json::string("CERRMARK 子任务提示")),
                  ("description", Json::string("错误子任务")),
                ]).stringify()
                conn.text.write(
                  agent_bg_tool_delta("call_task_err", "task", args),
                )
              } else if count == 0 && marker == "PMAXMARK" {
                let args = agent_bg_obj([
                  ("prompt", Json::string("CMAXMARK 子任务提示")),
                  ("description", Json::string("步数子任务")),
                ]).stringify()
                conn.text.write(
                  agent_bg_tool_delta("call_task_max", "task", args),
                )
              } else {
                conn.text.write(agent_bg_text_delta("父回合收尾-" + marker))
              }
            }
            conn.text.write("data: [DONE]\n\n")
            conn.end_response()
          }
          true
        } catch {
          _ => false
        }
        let _ = sent
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-task-fail-root-")
    let workspace = @fs.tmpdir(prefix="moder-task-fail-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      session_root,
      true,
    )
    let _ = agent_bg_line(server, agent_bg_init_line(workspace_norm))
    let _ = agent_bg_line(server, agent_bg_provider_line(port))
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_task_err\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_task_err\",\"input\":{\"text\":\"PERRMARK 父提示\"}}}",
    )
    let err_job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected error task parent job")
    }
    @agent.run_turn(server, err_job)
    let err_running = match agent_bg_background_event(
      server,
      "sess_task_err",
      "subagent",
      "running",
    ) {
      Some(event) => event
      None => fail("expected error child running event")
    }
    let err_child_id = agent_bg_event_string(err_running, "id")
    assert_eq(
      agent_bg_background_status(server, "sess_task_err", err_child_id),
      "failed",
    )
    let err_tool = match agent_bg_latest_tool(server, "sess_task_err", "task") {
      Some(event) => event
      None => fail("expected task failure tool event")
    }
    assert_eq(agent_bg_event_bool(err_tool, "ok"), false)
    assert_eq(agent_bg_event_error_code(err_tool), "subagent_failed")
    assert_eq(
      agent_bg_event_count(
        server,
        err_child_id,
        "turn/completed",
        "stopReason",
        "error",
      ),
      1,
    )
    assert_eq(
      agent_bg_event_count(
        server,
        "sess_task_err",
        "turn/completed",
        "stopReason",
        "end_turn",
      ),
      1,
    )

    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_task_max\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":6,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_task_max\",\"input\":{\"text\":\"PMAXMARK 父提示\"}}}",
    )
    let max_job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected max steps task parent job")
    }
    @agent.run_turn(server, max_job)
    let max_running = match agent_bg_background_event(
      server,
      "sess_task_max",
      "subagent",
      "running",
    ) {
      Some(event) => event
      None => fail("expected max steps child running event")
    }
    let max_child_id = agent_bg_event_string(max_running, "id")
    assert_eq(
      agent_bg_background_status(server, "sess_task_max", max_child_id),
      "failed",
    )
    let max_tool = match agent_bg_latest_tool(server, "sess_task_max", "task") {
      Some(event) => event
      None => fail("expected task max steps tool event")
    }
    assert_eq(agent_bg_event_bool(max_tool, "ok"), false)
    assert_eq(agent_bg_event_error_code(max_tool), "max_steps")
    assert_eq(
      agent_bg_event_count(
        server,
        max_child_id,
        "turn/completed",
        "stopReason",
        "max_steps",
      ),
      1,
    )
    assert_eq(
      agent_bg_event_count(
        server,
        "sess_task_max",
        "turn/completed",
        "stopReason",
        "end_turn",
      ),
      1,
    )
  })
}

async test "task subagent cascade cancels on parent turn interrupt" {
  @async.with_task_group(group => {
    let http_server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = http_server.local_addr().port
    let parent_calls : Array[Int] = [0]
    let child_calls : Array[Int] = [0]
    group.spawn_bg(no_wait=true, async fn() {
      http_server.run_forever(async fn(_request, conn) {
        let body = conn.text.read_all()
        let is_child = body.contains("CINTMARK") && !body.contains("PINTMARK")
        let sent = try {
          conn.send_response(200, "OK")
          if is_child {
            let count = child_calls[0]
            child_calls[0] = count + 1
            @async.sleep(900)
            conn.text.write(agent_bg_text_delta("子代理不应完成"))
          } else {
            let count = parent_calls[0]
            parent_calls[0] = count + 1
            if count == 0 {
              let args = agent_bg_obj([
                ("prompt", Json::string("CINTMARK 子任务提示")),
                ("description", Json::string("取消子任务")),
              ]).stringify()
              conn.text.write(
                agent_bg_tool_delta("call_task_cancel", "task", args),
              )
            } else {
              conn.text.write(agent_bg_text_delta("父回合不应完成"))
            }
          }
          conn.text.write("data: [DONE]\n\n")
          conn.end_response()
          true
        } catch {
          _ => false
        }
        let _ = sent
      })
    })
    let session_root = @fs.tmpdir(prefix="moder-task-cancel-root-")
    let workspace = @fs.tmpdir(prefix="moder-task-cancel-ws-")
    let workspace_norm = @platform.normalize_path(workspace)
    defer {
      @async.protect_from_cancel(async fn() {
        for path in [session_root, workspace] {
          let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
        }
      })
    }
    let server = @protocol.Server::new(
      "0.1.0",
      "win32",
      "x64",
      session_root,
      true,
    )
    let _ = agent_bg_line(server, agent_bg_init_line(workspace_norm))
    let _ = agent_bg_line(server, agent_bg_provider_line(port))
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg\",\"sessionId\":\"sess_task_cancel\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"},\"mode\":\"yolo\"}}",
    )
    let _ = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"turn/start\",\"params\":{\"sessionId\":\"sess_task_cancel\",\"input\":{\"text\":\"PINTMARK 取消父回合\"}}}",
    )
    let parent_job = match server.take_pending_turn() {
      Some(value) => value
      None => fail("expected cancel parent job")
    }
    let parent_done : Array[Bool] = [false]
    group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
      @agent.run_turn(server, parent_job)
      parent_done[0] = true
    })
    let running = match agent_bg_wait_background(
      server,
      "sess_task_cancel",
      "subagent",
      "running",
      200,
    ) {
      Some(event) => event
      None => fail("expected task child running event")
    }
    let child_id = agent_bg_event_string(running, "id")
    let mut wait_child_call = 0
    while child_calls[0] == 0 && wait_child_call < 250 {
      @async.sleep(20)
      wait_child_call = wait_child_call + 1
    }
    assert_eq(child_calls[0] >= 1, true)
    let interrupted = agent_bg_line(
      server,
      "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"turn/interrupt\",\"params\":{\"sessionId\":\"sess_task_cancel\",\"turnId\":\"" +
      parent_job.turn_id +
      "\"}}",
    )
    assert_eq(
      agent_bg_json_field(agent_bg_json_field(interrupted, "result"), "interrupted"),
      Json::boolean(true),
    )
    let mut wait_done = 0
    while !parent_done[0] && wait_done < 250 {
      @async.sleep(20)
      wait_done = wait_done + 1
    }
    assert_eq(parent_done[0], true)
    assert_eq(
      agent_bg_background_status(server, "sess_task_cancel", child_id),
      "cancelled",
    )
    let task_tool = match agent_bg_latest_tool(server, "sess_task_cancel", "task") {
      Some(event) => event
      None => fail("expected cancelled task tool completion")
    }
    assert_eq(agent_bg_event_bool(task_tool, "ok"), false)
    assert_eq(agent_bg_event_error_code(task_tool), "cancelled")
    assert_eq(
      agent_bg_event_count(
        server,
        child_id,
        "turn/completed",
        "stopReason",
        "cancelled",
      ),
      1,
    )
    assert_eq(
      agent_bg_event_count(
        server,
        "sess_task_cancel",
        "turn/completed",
        "stopReason",
        "cancelled",
      ),
      1,
    )
    assert_eq(parent_calls[0] >= 1, true)
    assert_eq(child_calls[0] >= 1, true)
  })
}
