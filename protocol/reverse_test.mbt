async fn wait_until_frame(
  frames : Array[String],
  predicate : (String) -> Bool,
  timeout_steps : Int,
) -> String? {
  let mut step = 0
  while step < timeout_steps {
    for frame in frames {
      if predicate(frame) {
        return Some(frame)
      }
    }
    @async.sleep(10)
    step = step + 1
  }
  None
}

async test "reverse call settles response without blocking protocol loop" {
  let root = @fs.tmpdir(prefix="moder-reverse-test-")
  let frames : Array[String] = []
  let sink : @protocol.FrameSink = async fn(text : String) {
    @async.sleep(0)
    frames.push(text)
  }
  let server = @protocol.Server::with_sink(
    "0.1.0",
    "win32",
    "x64",
    root,
    true,
    sink,
  )
  let _ = server.process_line(init_request(1))
  let mut outcome : @protocol.ReverseOutcome? = None
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, async fn() {
      outcome = Some(
        server.reverse_call(
          "sess_r",
          "turn_r",
          "host/tool/list",
          @json.parse("{\"sessionId\":\"sess_r\"}"),
          3000,
          fn() { false },
        ),
      )
    })
    let request_frame = wait_until_frame(
      frames,
      fn(frame) {
        frame.contains("\"id\":\"m-1\"") && frame.contains("host/tool/list")
      },
      200,
    )
    @test.assert_eq(request_frame is Some(_), true)
    let accepted = server.settle_reverse_response(
      "m-1",
      @json.parse(
        "{\"jsonrpc\":\"2.0\",\"id\":\"m-1\",\"result\":{\"tools\":[{\"name\":\"plugin__x\",\"source\":\"plugin\"}]}}",
      ),
    )
    @test.assert_eq(accepted, true)
    let duplicate = server.settle_reverse_response(
      "m-1",
      @json.parse("{\"jsonrpc\":\"2.0\",\"id\":\"m-1\",\"result\":{}}"),
    )
    @test.assert_eq(duplicate, false)
    let mut wait = 0
    while outcome is None && wait < 200 {
      @async.sleep(10)
      wait = wait + 1
    }
  })
  match outcome {
    Some(@protocol.ReverseOutcome::ReverseResult(result)) =>
      @test.assert_eq(
        json_field(result, "tools").stringify(),
        @json.parse("[{\"name\":\"plugin__x\",\"source\":\"plugin\"}]").stringify(),
      )
    _ => fail("expected reverse result")
  }
  let ping = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"server/ping\",\"params\":{}}",
  )
  @test.assert_eq(json_field(ping, "result").stringify().is_empty(), false)
  let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
}

async test "reverse call cancels on turn interrupt and timeout" {
  let root = @fs.tmpdir(prefix="moder-reverse-cancel-")
  let frames : Array[String] = []
  let sink : @protocol.FrameSink = async fn(text : String) {
    @async.sleep(0)
    frames.push(text)
  }
  let server = @protocol.Server::with_sink(
    "0.1.0",
    "win32",
    "x64",
    root,
    true,
    sink,
  )
  let _ = server.process_line(init_request(1))
  let mut outcome : @protocol.ReverseOutcome? = None
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, async fn() {
      outcome = Some(
        server.reverse_call(
          "sess_c",
          "turn_c",
          "host/interaction/request",
          @json.parse("{\"sessionId\":\"sess_c\",\"kind\":\"permission\"}"),
          5000,
          fn() { false },
        ),
      )
    })
    let request_frame = wait_until_frame(
      frames,
      fn(frame) {
        frame.contains("\"id\":\"m-1\"") && frame.contains("host/interaction/request")
      },
      200,
    )
    @test.assert_eq(request_frame is Some(_), true)
    server.cancel_reverse_for_turn("sess_c", "turn_c", "turn_interrupted")
    let late = server.settle_reverse_response(
      "m-1",
      @json.parse(
        "{\"jsonrpc\":\"2.0\",\"id\":\"m-1\",\"result\":{\"decision\":\"allow\"}}",
      ),
    )
    @test.assert_eq(late, false)
    let _ = server.process_line(
      "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"server/ping\",\"params\":{}}",
    )
    let mut wait = 0
    while outcome is None && wait < 200 {
      @async.sleep(10)
      wait = wait + 1
    }
  })
  match outcome {
    Some(@protocol.ReverseOutcome::ReverseCancelled(reason)) =>
      @test.assert_eq(reason, "turn_interrupted")
    _ => fail("expected reverse cancelled")
  }
  let cancel_notice = wait_until_frame(
    frames,
    fn(frame) {
      frame.contains("request/cancel") &&
      frame.contains("\"id\":\"m-1\"") &&
      frame.contains("turn_interrupted")
    },
    20,
  )
  @test.assert_eq(cancel_notice is Some(_), true)

  let mut timeout_outcome : @protocol.ReverseOutcome? = None
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, async fn() {
      timeout_outcome = Some(
        server.reverse_call(
          "sess_t",
          "turn_t",
          "host/tool/list",
          @json.parse("{\"sessionId\":\"sess_t\"}"),
          40,
          fn() { false },
        ),
      )
    })
    let mut wait = 0
    while timeout_outcome is None && wait < 200 {
      @async.sleep(10)
      wait = wait + 1
    }
  })
  match timeout_outcome {
    Some(@protocol.ReverseOutcome::ReverseTimedOut) => ()
    _ => fail("expected reverse timeout")
  }
  let timeout_notice = wait_until_frame(
    frames,
    fn(frame) {
      frame.contains("request/cancel") && frame.contains("\"id\":\"m-2\"")
    },
    20,
  )
  @test.assert_eq(timeout_notice is Some(_), true)

  let mut tools_outcome : Array[Json]? = None
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, async fn() {
      tools_outcome = Some(server.call_host_tool_list("sess_d", fn() { false }))
    })
    let request_frame = wait_until_frame(
      frames,
      fn(frame) {
        frame.contains("\"id\":\"m-3\"") && frame.contains("host/tool/list")
      },
      200,
    )
    @test.assert_eq(request_frame is Some(_), true)
    let _ = server.process_line(
      "{\"jsonrpc\":\"2.0\",\"id\":\"m-3\",\"error\":{\"code\":-32601,\"message\":\"method_not_found\"}}",
    )
    let mut wait = 0
    while tools_outcome is None && wait < 200 {
      @async.sleep(10)
      wait = wait + 1
    }
  })
  match tools_outcome {
    Some(tools) => @test.assert_eq(tools.length(), 0)
    None => fail("expected degraded tools list")
  }
  let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
}

async test "request cancel notification settles pending reverse call and ignores unknown id" {
  let root = @fs.tmpdir(prefix="moder-reverse-notify-")
  let frames : Array[String] = []
  let sink : @protocol.FrameSink = async fn(text : String) {
    @async.sleep(0)
    frames.push(text)
  }
  let server = @protocol.Server::with_sink(
    "0.1.0",
    "win32",
    "x64",
    root,
    true,
    sink,
  )
  let _ = server.process_line(init_request(1))
  let mut outcome : @protocol.ReverseOutcome? = None
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, async fn() {
      outcome = Some(
        server.reverse_call(
          "sess_rc",
          "turn_rc",
          "host/tool/list",
          @json.parse("{\"sessionId\":\"sess_rc\"}"),
          5000,
          fn() { false },
        ),
      )
    })
    let request_frame = wait_until_frame(
      frames,
      fn(frame) {
        frame.contains("\"id\":\"m-1\"") && frame.contains("host/tool/list")
      },
      200,
    )
    @test.assert_eq(request_frame is Some(_), true)
    server.process_line(
      "{\"jsonrpc\":\"2.0\",\"method\":\"request/cancel\",\"params\":{\"id\":\"m-1\",\"reason\":\"bridge_cancel\"}}",
    )
    let mut wait = 0
    while outcome is None && wait < 200 {
      @async.sleep(10)
      wait = wait + 1
    }
  })
  match outcome {
    Some(@protocol.ReverseOutcome::ReverseCancelled(reason)) =>
      @test.assert_eq(reason, "bridge_cancel")
    _ => fail("expected inbound request/cancel to cancel reverse call")
  }
  let frames_before = frames.length()
  server.process_line(
    "{\"jsonrpc\":\"2.0\",\"method\":\"request/cancel\",\"params\":{\"id\":\"m-unknown\",\"reason\":\"noop\"}}",
  )
  @test.assert_eq(frames.length(), frames_before)
  let ping = run_line(
    server,
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"server/ping\",\"params\":{}}",
  )
  @test.assert_eq(json_field(ping, "result") is Object(_), true)
  let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
}
