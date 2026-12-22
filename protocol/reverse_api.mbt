pub(all) struct ReversePending {
  id : String
  session_id : String
  turn_id : String
  mut cancelled : Bool
  mut cancel_reason : String
  mut settled : Bool
}

pub(all) enum ReverseOutcome {
  ReverseResult(Json)
  ReverseFailed(Int32, String, Json)
  ReverseCancelled(String)
  ReverseTimedOut
}

fn request_cancel_frame(id : String, reason : String) -> Json {
  make_object([
    ("jsonrpc", Json::string("2.0")),
    ("method", Json::string("request/cancel")),
    (
      "params",
      make_object([
        ("id", Json::string(id)),
        ("reason", Json::string(reason)),
      ]),
    ),
  ])
}

fn Server::queue_raw_notification(self : Server, frame : Json) -> Unit {
  self.pending_raw_notifications.push(frame)
}

pub fn Server::take_pending_raw_notifications(self : Server) -> Array[Json] {
  let notes = self.pending_raw_notifications
  self.pending_raw_notifications = []
  notes
}

fn parse_reverse_response(frame : Json) -> ReverseOutcome {
  match frame {
    Object(obj) =>
      match obj.get("result") {
        Some(result) => ReverseResult(result)
        None =>
          match obj.get("error") {
            Some(Object(err)) => {
              let code = match err.get("code") {
                Some(Number(value, ..)) => value.to_int()
                _ => -32603
              }
              let message = match err.get("message") {
                Some(String(value)) => value
                _ => "reverse request failed"
              }
              let data = match err.get("data") {
                Some(value) => value
                None => Json::null()
              }
              ReverseFailed(code, message, data)
            }
            _ => ReverseFailed(-32603, "reverse request failed", Json::null())
          }
      }
    _ => ReverseFailed(-32603, "reverse response malformed", Json::null())
  }
}

pub fn Server::settle_reverse_response(
  self : Server,
  id : String,
  frame : Json,
) -> Bool {
  match self.reverse_pending.get(id) {
    Some(pending) if !pending.cancelled && !pending.settled => {
      pending.settled = true
      self.reverse_results.set(id, frame)
      true
    }
    _ => false
  }
}

fn Server::cleanup_reverse(self : Server, id : String) -> Unit {
  self.reverse_pending.remove(id)
  self.reverse_results.remove(id)
}

pub fn Server::cancel_reverse_request(
  self : Server,
  id : String,
  reason : String,
) -> Bool {
  match self.reverse_pending.get(id) {
    Some(pending) => {
      pending.cancelled = true
      pending.cancel_reason = reason
      true
    }
    None => false
  }
}

pub fn Server::cancel_reverse_for_turn(
  self : Server,
  session_id : String,
  turn_id : String,
  reason : String,
) -> Unit {
  for id, pending in self.reverse_pending {
    if pending.session_id == session_id &&
      pending.turn_id == turn_id &&
      !pending.cancelled {
      pending.cancelled = true
      pending.cancel_reason = reason
      self.queue_raw_notification(request_cancel_frame(id, reason))
    }
  }
}

pub async fn Server::reverse_call(
  self : Server,
  session_id : String,
  turn_id : String,
  method_name : String,
  params : Json,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> ReverseOutcome {
  self.reverse_counter = self.reverse_counter + 1
  let id = "m-" + self.reverse_counter.to_string()
  let pending : ReversePending = {
    id: id,
    session_id: session_id,
    turn_id: turn_id,
    cancelled: false,
    cancel_reason: "",
    settled: false,
  }
  self.reverse_pending.set(id, pending)
  let frame = make_object([
    ("jsonrpc", Json::string("2.0")),
    ("id", Json::string(id)),
    ("method", Json::string(method_name)),
    ("params", params),
  ])
  self.output_lock.acquire()
  self.write_sink(frame.stringify())
  self.output_lock.release()
  let start = @env.now()
  let deadline = if timeout_ms > 0 {
    start + timeout_ms.to_uint64()
  } else {
    0UL
  }
  while true {
    match self.reverse_pending.get(id) {
      Some(info) =>
        if info.cancelled {
          self.cleanup_reverse(id)
          let reason = if info.cancel_reason.is_empty() {
            "cancelled"
          } else {
            info.cancel_reason
          }
          return ReverseCancelled(reason)
        }
      None => {
        self.cleanup_reverse(id)
        return ReverseCancelled("cancelled")
      }
    }
    if is_cancelled() {
      self.cleanup_reverse(id)
      let cancel_frame = request_cancel_frame(id, "turn_interrupted")
      self.output_lock.acquire()
      self.write_sink(cancel_frame.stringify())
      self.output_lock.release()
      return ReverseCancelled("turn_interrupted")
    }
    match self.reverse_results.get(id) {
      Some(response_frame) => {
        self.cleanup_reverse(id)
        return parse_reverse_response(response_frame)
      }
      None => ()
    }
    if timeout_ms > 0 && @env.now() >= deadline {
      self.cleanup_reverse(id)
      let cancel_frame = request_cancel_frame(id, "timeout")
      self.output_lock.acquire()
      self.write_sink(cancel_frame.stringify())
      self.output_lock.release()
      return ReverseTimedOut
    }
    @async.sleep(10)
  }
  ReverseTimedOut
}

pub async fn Server::call_host_tool_list(
  self : Server,
  session_id : String,
  is_cancelled : () -> Bool,
) -> Array[Json] {
  let params = make_object([("sessionId", Json::string(session_id))])
  match self.reverse_call(
    session_id,
    "",
    "host/tool/list",
    params,
    10000,
    is_cancelled,
  ) {
    ReverseResult(result) =>
      match result {
        Object(obj) =>
          match obj.get("tools") {
            Some(Array(tools)) => tools
            _ => []
          }
        _ => []
      }
    _ => []
  }
}

fn host_tool_error(code : String, message : String) -> Json {
  make_object([
    ("ok", Json::boolean(false)),
    ("isError", Json::boolean(true)),
    (
      "error",
      make_object([
        ("code", Json::string(code)),
        ("message", Json::string(message)),
      ]),
    ),
  ])
}

pub async fn Server::call_host_tool_invoke(
  self : Server,
  session_id : String,
  turn_id : String,
  call_id : String,
  tool : String,
  input : Json,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> Json {
  let params = make_object([
    ("sessionId", Json::string(session_id)),
    ("turnId", Json::string(turn_id)),
    ("callId", Json::string(call_id)),
    ("tool", Json::string(tool)),
    ("input", input),
  ])
  let effective_timeout = if timeout_ms > 0 {
    if timeout_ms > 1800000 {
      1800000
    } else {
      timeout_ms
    }
  } else {
    120000
  }
  match self.reverse_call(
    session_id,
    turn_id,
    "host/tool/invoke",
    params,
    effective_timeout,
    is_cancelled,
  ) {
    ReverseResult(result) => result
    ReverseFailed(code, message, _data) =>
      host_tool_error(
        if code == err_cancelled { "cancelled" } else { "host_tool_failed" },
        message,
      )
    ReverseCancelled(reason) => host_tool_error("cancelled", reason)
    ReverseTimedOut => host_tool_error("timeout", "host tool invoke timed out")
  }
}

pub async fn Server::call_host_interaction(
  self : Server,
  session_id : String,
  turn_id : String,
  kind : String,
  payload : Json,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> Json {
  let params = make_object([
    ("sessionId", Json::string(session_id)),
    ("turnId", Json::string(turn_id)),
    ("kind", Json::string(kind)),
    ("payload", payload),
  ])
  let effective_timeout = if timeout_ms > 0 { timeout_ms } else { 300000 }
  match self.reverse_call(
    session_id,
    turn_id,
    "host/interaction/request",
    params,
    effective_timeout,
    is_cancelled,
  ) {
    ReverseResult(result) => result
    ReverseFailed(_code, message, _data) =>
      make_object([
        ("decision", Json::string("cancelled")),
        ("reason", Json::string(message)),
      ])
    ReverseCancelled(reason) =>
      make_object([
        ("decision", Json::string("cancelled")),
        ("reason", Json::string(reason)),
      ])
    ReverseTimedOut =>
      make_object([
        ("decision", Json::string("cancelled")),
        ("reason", Json::string("interaction timeout")),
      ])
  }
}

pub async fn Server::emit_interaction_event(
  self : Server,
  session_id : String,
  generation : UInt64,
  method_name : String,
  data : Json,
) -> Unit {
  self.emit_event(session_id, generation, method_name, data)
}

pub fn Server::workspace_root(self : Server) -> String {
  self.workspace_root
}

pub fn Server::is_allow_always(
  self : Server,
  session_id : String,
  tool : String,
) -> Bool {
  match self.allow_always.get(session_id) {
    Some(tools) => {
      let mut found = false
      for item in tools {
        if item == tool {
          found = true
        }
      }
      found
    }
    None => false
  }
}

pub fn Server::remember_allow_always(
  self : Server,
  session_id : String,
  tool : String,
) -> Unit {
  match self.allow_always.get(session_id) {
    Some(tools) => {
      if !self.is_allow_always(session_id, tool) {
        tools.push(tool)
      }
    }
    None => {
      let tools : Array[String] = [tool]
      self.allow_always.set(session_id, tools)
    }
  }
}

pub async fn Server::append_notified_event(
  self : Server,
  session_id : String,
  method_name : String,
  data : Json,
) -> @session.SessionEvent? {
  match self.store.append_event(session_id, method_name, data) {
    Some(event) => {
      self.queue_pending_notification(event)
      Some(event)
    }
    None => None
  }
}
