pub(all) struct HttpConnection {
  url : String
  headers : Map[String, String]
  mut session_id : String
  mut next_id : Int
  mut broken : Bool
  closed : Bool
  io_lock : @async.Mutex
}

priv enum HttpOutcome {
  HttpDone(Int32, String, String, String)
  HttpTimedOut
  HttpCancelled
  HttpFailed(String)
}

fn http_initialize_params() -> Json {
  mcp_make_object([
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
}

async fn http_post_guarded(
  conn : HttpConnection,
  body_text : String,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> HttpOutcome {
  if is_cancelled() {
    return HttpCancelled
  }
  if conn.closed || conn.broken {
    return HttpFailed("MCP http connection is closed")
  }
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  headers.set(
    @http.CaseInsensitiveString("Content-Type"),
    "application/json",
  )
  headers.set(
    @http.CaseInsensitiveString("Accept"),
    "application/json, text/event-stream",
  )
  headers.set(
    @http.CaseInsensitiveString("User-Agent"),
    @platform.user_agent(),
  )
  for key, value in conn.headers {
    headers.set(@http.CaseInsensitiveString(key), value)
  }
  if !conn.session_id.is_empty() {
    headers.set(
      @http.CaseInsensitiveString("Mcp-Session-Id"),
      conn.session_id,
    )
  }
  let start = @env.now()
  let deadline = if timeout_ms > 0 {
    start + timeout_ms.to_uint64()
  } else {
    0UL
  }
  let mut outcome : HttpOutcome? = None
  let _ = @async.handle_cancellation(async fn() {
    @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, async fn() {
        while true {
          if @async.is_being_cancelled() || is_cancelled() {
            match outcome {
              None => outcome = Some(HttpCancelled)
              Some(_) => ()
            }
            break
          }
          if timeout_ms > 0 && @env.now() >= deadline {
            match outcome {
              None => outcome = Some(HttpTimedOut)
              Some(_) => ()
            }
            break
          }
          @async.sleep(20)
        }
        group.return_immediately()
      })
      let completed = try {
        let (resp, body) = @http.post_text(
          conn.url,
          body_text,
          headers=headers,
        )
        let status = resp.code.to_int()
        let session = match resp.headers.get(
          @http.CaseInsensitiveString("Mcp-Session-Id"),
        ) {
          Some(value) => value
          None => ""
        }
        let content_type = match resp.headers.get(
          @http.CaseInsensitiveString("Content-Type"),
        ) {
          Some(value) => value
          None => ""
        }
        let text = try body.text() catch { _ => "" }
        Some(HttpDone(status, text, content_type, session))
      } catch {
        _ => Some(HttpFailed("MCP http request failed"))
      }
      match completed {
        Some(value) =>
          match outcome {
            None => outcome = Some(value)
            Some(_) => ()
          }
        None => ()
      }
    })
  })
  match outcome {
    Some(value) => value
    None => HttpCancelled
  }
}

async fn http_notify(
  conn : HttpConnection,
  method_name : String,
  params : Json,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> Bool {
  if @async.is_being_cancelled() || is_cancelled() {
    return false
  }
  conn.io_lock.acquire()
  if @async.is_being_cancelled() || is_cancelled() {
    conn.io_lock.release()
    return false
  }
  if conn.closed || conn.broken {
    conn.io_lock.release()
    return false
  }
  let frame = rpc_notification_frame(method_name, params)
  let outcome = http_post_guarded(
    conn,
    frame.stringify(),
    timeout_ms,
    is_cancelled,
  )
  let mut ok = false
  match outcome {
    HttpDone(status, _, _, session) => {
      if !session.is_empty() {
        conn.session_id = session
      }
      ok = status >= 200 && status < 300
    }
    HttpFailed(_) => conn.broken = true
    HttpTimedOut => ()
    HttpCancelled => ()
  }
  conn.io_lock.release()
  ok
}

async fn http_rpc(
  conn : HttpConnection,
  method_name : String,
  params : Json,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> RpcOutcome {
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
    return RpcBroken("MCP http connection is closed")
  }
  conn.next_id = conn.next_id + 1
  let request_id = conn.next_id
  let frame = rpc_request_frame(request_id, method_name, params)
  let outcome = http_post_guarded(
    conn,
    frame.stringify(),
    timeout_ms,
    is_cancelled,
  )
  let mut rpc = RpcBroken("MCP http request failed")
  match outcome {
    HttpDone(status, text, content_type, session) => {
      if !session.is_empty() {
        conn.session_id = session
      }
      if status < 200 || status >= 300 {
        rpc = RpcError("MCP HTTP " + status.to_string())
      } else {
        let doc_opt = if content_type.to_lower().contains("text/event-stream") {
          select_jsonrpc_response(parse_sse_messages(text), request_id)
        } else {
          match parse_json_option(text) {
            Some(doc) => select_jsonrpc_response([doc], request_id)
            None => None
          }
        }
        match doc_opt {
          None => rpc = RpcError("MCP HTTP response missing or mismatched id")
          Some(doc) =>
            match jsonrpc_error_message(doc) {
              Some(message) => rpc = RpcError(message)
              None =>
                match doc {
                  Object(map) =>
                    match map.get("result") {
                      Some(result_value) => rpc = RpcResult(result_value)
                      None => rpc = RpcError("MCP response missing result")
                    }
                  _ => rpc = RpcError("MCP response malformed")
                }
            }
        }
      }
    }
    HttpTimedOut => rpc = RpcTimeout
    HttpCancelled => rpc = RpcCancelled
    HttpFailed(message) => {
      conn.broken = true
      rpc = RpcBroken(message)
    }
  }
  conn.io_lock.release()
  rpc
}

pub async fn mcp_http_request(
  conn : HttpConnection,
  method_name : String,
  params : Json,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> McpRequestOutcome {
  match http_rpc(conn, method_name, params, timeout_ms, is_cancelled) {
    RpcResult(result) => bounded_mcp_request_result(method_name, result)
    RpcError(message) => McpUpstreamError(message)
    RpcTimeout => McpTimeout
    RpcCancelled => McpCancelled
    RpcBroken(message) => McpBroken(message)
  }
}

async fn http_connect(
  config : McpServerConfig,
  timeout_ms : Int,
) -> (HttpConnection?, Array[McpTool], Array[McpResource], Array[McpPrompt], Array[String], String) {
  let headers : Map[String, String] = Map([])
  for key, value in config.headers {
    headers.set(key, value)
  }
  let conn : HttpConnection = {
    url: config.url,
    headers: headers,
    session_id: "",
    next_id: 0,
    broken: false,
    closed: false,
    io_lock: @async.Mutex(),
  }
  let never_cancelled = fn() { false }
  let capabilities = match http_rpc(
    conn,
    "initialize",
    http_initialize_params(),
    timeout_ms,
    never_cancelled,
  ) {
    RpcResult(result) => parse_mcp_capabilities(result)
    RpcError(message) => return (None, [], [], [], [], message)
    RpcTimeout => return (None, [], [], [], [], "MCP initialize timed out")
    RpcCancelled => return (None, [], [], [], [], "MCP initialize cancelled")
    RpcBroken(message) => return (None, [], [], [], [], message)
  }
  if !http_notify(
    conn,
    "notifications/initialized",
    mcp_make_object([]),
    timeout_ms,
    never_cancelled,
  ) {
    return (None, [], [], [], [], "MCP initialized notification failed")
  }
  let mut tools : Array[McpTool] = []
  if capabilities.contains("tools") {
    match http_rpc(conn, "tools/list", mcp_make_object([]), timeout_ms, never_cancelled) {
      RpcResult(result) => tools = parse_mcp_tools(result, config.name)
      RpcError(message) => return (None, [], [], [], [], message)
      RpcTimeout => return (None, [], [], [], [], "MCP tools/list timed out")
      RpcCancelled => return (None, [], [], [], [], "MCP tools/list cancelled")
      RpcBroken(message) => return (None, [], [], [], [], message)
    }
  }
  let mut resources : Array[McpResource] = []
  if capabilities.contains("resources") {
    match http_rpc(conn, "resources/list", mcp_make_object([]), timeout_ms, never_cancelled) {
      RpcResult(result) => resources = parse_mcp_resources(result)
      RpcError(message) => return (None, [], [], [], [], message)
      RpcTimeout => return (None, [], [], [], [], "MCP resources/list timed out")
      RpcCancelled => return (None, [], [], [], [], "MCP resources/list cancelled")
      RpcBroken(message) => return (None, [], [], [], [], message)
    }
  }
  let mut prompts : Array[McpPrompt] = []
  if capabilities.contains("prompts") {
    match http_rpc(conn, "prompts/list", mcp_make_object([]), timeout_ms, never_cancelled) {
      RpcResult(result) => prompts = parse_mcp_prompts(result)
      RpcError(message) => return (None, [], [], [], [], message)
      RpcTimeout => return (None, [], [], [], [], "MCP prompts/list timed out")
      RpcCancelled => return (None, [], [], [], [], "MCP prompts/list cancelled")
      RpcBroken(message) => return (None, [], [], [], [], message)
    }
  }
  (Some(conn), tools, resources, prompts, capabilities, "")
}
