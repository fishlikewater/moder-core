fn rpc_request_frame(id : Int, method_name : String, params : Json) -> Json {
  mcp_make_object([
    ("jsonrpc", Json::string("2.0")),
    ("id", Json::number(id.to_double(), repr=id.to_string())),
    ("method", Json::string(method_name)),
    ("params", params),
  ])
}

fn rpc_notification_frame(method_name : String, params : Json) -> Json {
  mcp_make_object([
    ("jsonrpc", Json::string("2.0")),
    ("method", Json::string(method_name)),
    ("params", params),
  ])
}

priv enum RpcOutcome {
  RpcResult(Json)
  RpcError(String)
  RpcTimeout
  RpcCancelled
  RpcBroken(String)
}

pub(all) struct StdioConnection {
  process : @process.OrphanProcess
  mut next_id : Int
  mut broken : Bool
  mut closed : Bool
  io_lock : @async.Mutex
}

async fn terminate_pid(pid : Int32) -> Unit {
  let pid_text = pid.to_string()
  if @platform.is_windows() {
    try {
      let _ = @process.run(
        "taskkill",
        ["/PID", pid_text, "/T", "/F"],
        stdout=@process.ProcessOutput::Discard,
        stderr=@process.ProcessOutput::Discard,
        accepted_exit_code=fn(_code) { true },
      )
    } catch {
      _ => ()
    }
  } else {
    try {
      let _ = @process.run(
        "sh",
        ["-c", "kill -9 " + pid_text],
        stdout=@process.ProcessOutput::Discard,
        stderr=@process.ProcessOutput::Discard,
        accepted_exit_code=fn(_code) { true },
      )
    } catch {
      _ => ()
    }
  }
}

async fn close_stdio(conn : StdioConnection) -> Unit {
  if conn.closed {
    return
  }
  conn.closed = true
  conn.broken = true
  let pid = conn.process.pid
  conn.process.stdin.close()
  conn.process.stdout.close()
  conn.process.stderr.close()
  defer { conn.process.close() }
  terminate_pid(pid)
  if !@platform.is_windows() {
    let _ = try @async.with_timeout(2000, async fn() { conn.process.wait() }) catch {
      _ => -1
    }
  }
}

priv enum LineOutcome {
  LineRead(String)
  LineEof
  LineTimedOut
  LineCancelled
}

async fn read_line_guarded(
  conn : StdioConnection,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> LineOutcome {
  if is_cancelled() {
    return LineCancelled
  }
  let start = @env.now()
  let deadline = if timeout_ms > 0 {
    start + timeout_ms.to_uint64()
  } else {
    0UL
  }
  let mut outcome : LineOutcome? = None
  let _ = @async.handle_cancellation(async fn() {
    @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, async fn() {
        while true {
          if @async.is_being_cancelled() || is_cancelled() {
            match outcome {
              None => outcome = Some(LineCancelled)
              Some(_) => ()
            }
            break
          }
          if timeout_ms > 0 && @env.now() >= deadline {
            match outcome {
              None => outcome = Some(LineTimedOut)
              Some(_) => ()
            }
            break
          }
          @async.sleep(20)
        }
        group.return_immediately()
      })
      let line_opt = try conn.process.stdout.text.read_line() catch { _ => None }
      match line_opt {
        Some(line) =>
          match outcome {
            None => outcome = Some(LineRead(line))
            Some(_) => ()
          }
        None =>
          match outcome {
            None => outcome = Some(LineEof)
            Some(_) => ()
          }
      }
    })
  })
  match outcome {
    Some(value) => value
    None => LineCancelled
  }
}

async fn stdio_notify(
  conn : StdioConnection,
  method_name : String,
  params : Json,
) -> Bool {
  if conn.closed || conn.broken {
    return false
  }
  if @async.is_being_cancelled() {
    return false
  }
  conn.io_lock.acquire()
  if @async.is_being_cancelled() {
    conn.io_lock.release()
    return false
  }
  let mut written = false
  if !conn.closed && !conn.broken {
    let frame = rpc_notification_frame(method_name, params)
    written = try {
      conn.process.stdin.text.write(frame.stringify() + "\n")
      true
    } catch {
      _ => false
    }
  }
  conn.io_lock.release()
  written
}

async fn stdio_rpc(
  conn : StdioConnection,
  method_name : String,
  params : Json,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> RpcOutcome {
  if conn.closed || conn.broken {
    return RpcBroken("MCP server connection is closed")
  }
  if @async.is_being_cancelled() || is_cancelled() {
    return RpcCancelled
  }
  conn.io_lock.acquire()
  if @async.is_being_cancelled() || is_cancelled() {
    conn.io_lock.release()
    return RpcCancelled
  }
  if conn.closed || conn.broken {
    conn.io_lock.release()
    return RpcBroken("MCP server connection is closed")
  }
  conn.next_id = conn.next_id + 1
  let request_id = conn.next_id
  let frame = rpc_request_frame(request_id, method_name, params)
  let written = try {
    conn.process.stdin.text.write(frame.stringify() + "\n")
    true
  } catch {
    _ => false
  }
  let mut outcome = RpcBroken("MCP server write failed")
  if written {
    let start = @env.now()
    let deadline = if timeout_ms > 0 {
      start + timeout_ms.to_uint64()
    } else {
      0UL
    }
    while true {
      let mut remaining = 0
      if timeout_ms > 0 {
        let now = @env.now()
        if now >= deadline {
          outcome = RpcTimeout
          break
        }
        remaining = (deadline - now).to_int()
      }
      match read_line_guarded(conn, remaining, is_cancelled) {
        LineRead(line) => {
          let trimmed = line.trim().to_owned()
          if trimmed.is_empty() {
            continue
          }
          let doc = try @json.parse(trimmed) catch { _ => continue }
          match doc {
            Object(map) =>
              match map.get("id") {
                Some(id_value) =>
                  if jsonrpc_id_matches(id_value, request_id) {
                    match jsonrpc_error_message(doc) {
                      Some(message) => outcome = RpcError(message)
                      None =>
                        match map.get("result") {
                          Some(result_value) =>
                            outcome = RpcResult(result_value)
                          None => outcome = RpcError("MCP response missing result")
                        }
                    }
                    break
                  }
                None => ()
              }
            _ => ()
          }
        }
        LineEof => {
          conn.broken = true
          outcome = RpcBroken("MCP server closed stdout")
          break
        }
        LineTimedOut => {
          outcome = RpcTimeout
          break
        }
        LineCancelled => {
          outcome = RpcCancelled
          break
        }
      }
    }
  } else {
    conn.broken = true
  }
  conn.io_lock.release()
  outcome
}

pub async fn mcp_stdio_request(
  conn : StdioConnection,
  method_name : String,
  params : Json,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> McpRequestOutcome {
  match stdio_rpc(conn, method_name, params, timeout_ms, is_cancelled) {
    RpcResult(result) => bounded_mcp_request_result(method_name, result)
    RpcError(message) => McpUpstreamError(message)
    RpcTimeout => McpTimeout
    RpcCancelled => McpCancelled
    RpcBroken(message) => McpBroken(message)
  }
}

async fn stdio_connect(
  config : McpServerConfig,
  cwd : String,
  timeout_ms : Int,
) -> (StdioConnection?, Array[McpTool], Array[McpResource], Array[McpPrompt], Array[String], String) {
  let working_dir = if cwd.is_empty() { "." } else { cwd }
  let (launch_command, launch_args, launch_env) = resolve_windows_mcp_launch(
    config.command,
    config.args,
    working_dir,
  )
  let extra_env : Map[String, String] = Map([])
  for key, value in config.env {
    let mut overridden_by_launch_env = false
    for launch_key, _ in launch_env {
      if key.to_lower() == launch_key.to_lower() {
        overridden_by_launch_env = true
      }
    }
    if !overridden_by_launch_env {
      extra_env.set(key, value)
    }
  }
  for key, value in launch_env {
    extra_env.set(key, value)
  }
  let spawned = try {
    Some(
      @process.spawn_orphan(
        @platform.to_os_path(launch_command),
        launch_args,
        extra_env=extra_env,
        inherit_env=true,
        stdin=@process.ProcessInput::FeedFromParent,
        stdout=@process.ProcessOutput::Collect,
        stderr=@process.ProcessOutput::Inherit,
        cwd=@platform.to_os_path(working_dir),
        no_console_window=true,
      ),
    )
  } catch {
    _ => None
  }
  let process = match spawned {
    Some(value) => value
    None => return (None, [], [], [], [], "failed to start MCP server")
  }
  let conn : StdioConnection = {
    process: process,
    next_id: 0,
    broken: false,
    closed: false,
    io_lock: @async.Mutex(),
  }
  let init_params = mcp_make_object([
    ("protocolVersion", Json::string("2024-11-05")),
    ("capabilities", mcp_make_object([])),
    (
      "clientInfo",
      mcp_make_object([
        ("name", Json::string("moder-core")),
        ("version", Json::string("0.1.0")),
      ]),
    ),
  ])
  let never_cancelled = fn() { false }
  let capabilities = match stdio_rpc(conn, "initialize", init_params, timeout_ms, never_cancelled) {
    RpcResult(result) => parse_mcp_capabilities(result)
    RpcError(message) => {
      close_stdio(conn)
      return (None, [], [], [], [], message)
    }
    RpcTimeout => {
      close_stdio(conn)
      return (None, [], [], [], [], "MCP initialize timed out")
    }
    RpcCancelled => {
      close_stdio(conn)
      return (None, [], [], [], [], "MCP initialize cancelled")
    }
    RpcBroken(message) => {
      close_stdio(conn)
      return (None, [], [], [], [], message)
    }
  }
  if !stdio_notify(
    conn,
    "notifications/initialized",
    mcp_make_object([]),
  ) {
    close_stdio(conn)
    return (None, [], [], [], [], "MCP initialized notification failed")
  }
  let mut tools : Array[McpTool] = []
  if capabilities.contains("tools") {
    match stdio_rpc(conn, "tools/list", mcp_make_object([]), timeout_ms, never_cancelled) {
      RpcResult(result) => tools = parse_mcp_tools(result, config.name)
      RpcError(message) => {
        close_stdio(conn)
        return (None, [], [], [], [], message)
      }
      RpcTimeout => {
        close_stdio(conn)
        return (None, [], [], [], [], "MCP tools/list timed out")
      }
      RpcCancelled => {
        close_stdio(conn)
        return (None, [], [], [], [], "MCP tools/list cancelled")
      }
      RpcBroken(message) => {
        close_stdio(conn)
        return (None, [], [], [], [], message)
      }
    }
  }
  let mut resources : Array[McpResource] = []
  if capabilities.contains("resources") {
    match stdio_rpc(conn, "resources/list", mcp_make_object([]), timeout_ms, never_cancelled) {
      RpcResult(value) => resources = parse_mcp_resources(value)
      RpcError(message) => {
        close_stdio(conn)
        return (None, [], [], [], [], message)
      }
      RpcTimeout => {
        close_stdio(conn)
        return (None, [], [], [], [], "MCP resources/list timed out")
      }
      RpcCancelled => {
        close_stdio(conn)
        return (None, [], [], [], [], "MCP resources/list cancelled")
      }
      RpcBroken(message) => {
        close_stdio(conn)
        return (None, [], [], [], [], message)
      }
    }
  }
  let mut prompts : Array[McpPrompt] = []
  if capabilities.contains("prompts") {
    match stdio_rpc(conn, "prompts/list", mcp_make_object([]), timeout_ms, never_cancelled) {
      RpcResult(value) => prompts = parse_mcp_prompts(value)
      RpcError(message) => {
        close_stdio(conn)
        return (None, [], [], [], [], message)
      }
      RpcTimeout => {
        close_stdio(conn)
        return (None, [], [], [], [], "MCP prompts/list timed out")
      }
      RpcCancelled => {
        close_stdio(conn)
        return (None, [], [], [], [], "MCP prompts/list cancelled")
      }
      RpcBroken(message) => {
        close_stdio(conn)
        return (None, [], [], [], [], message)
      }
    }
  }
  (Some(conn), tools, resources, prompts, capabilities, "")
}
