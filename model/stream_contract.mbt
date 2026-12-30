priv struct StreamEnd {
  mut reason : String?
  mut finished : Bool
  initial_inputs : Map[Int, String]
  mut input : Int?
  mut output : Int?
  mut cache_read : Int?
  mut cache_write : Int?
}

fn StreamEnd::new() -> StreamEnd {
  {
    reason: None, finished: false, initial_inputs: Map([]),
    input: None, output: None, cache_read: None, cache_write: None,
  }
}

fn StreamEnd::observe_usage(self : StreamEnd, delta : SseDelta) -> Unit {
  if delta is UsageDelta(input, output, read, write) {
    if input is Some(value) && value >= 0 { self.input = input }
    if output is Some(value) && value >= 0 { self.output = output }
    if read is Some(value) && value >= 0 { self.cache_read = read }
    if write is Some(value) && value >= 0 { self.cache_write = write }
  }
}

fn StreamEnd::provider_usage(self : StreamEnd) -> ProviderUsage? {
  if self.input is None && self.output is None && self.cache_read is None && self.cache_write is None {
    None
  } else {
    Some({
      input_tokens: self.input.unwrap_or(0),
      output_tokens: self.output.unwrap_or(0),
      cache_read_tokens: self.cache_read.unwrap_or(0),
      cache_write_tokens: self.cache_write.unwrap_or(0),
      complete: self.input is Some(_) && self.output is Some(_),
    })
  }
}

fn StreamEnd::usage_complete(self : StreamEnd) -> Bool {
  match self.provider_usage() {
    Some(usage) => usage.complete
    None => false
  }
}

fn failed_stream_outcome(
  failure : ProviderFailure,
  ending : StreamEnd,
) -> ModelOutcome {
  match ending.provider_usage() {
    Some(usage) => FailedWithUsage(failure, usage)
    None => Failed(failure)
  }
}

fn cancelled_stream_outcome(ending : StreamEnd) -> ModelOutcome {
  match ending.provider_usage() {
    Some(usage) => CancelledWithUsage(usage)
    None => Cancelled
  }
}

fn stream_failure_reason(code : String) -> String? {
  match code {
    "length" | "max_tokens" | "max_output_tokens" => Some("length")
    "content_filter" | "content_filtered" => Some("content_filter")
    "refusal" => Some("refusal")
    "context_length_exceeded" | "model_context_window_exceeded" | "context_window_exceeded" |
    "context_overflow" => Some("context_overflow")
    "response_incomplete" | "pause_turn" | "incomplete_tool_call" => Some("incomplete")
    "stream_interrupted" => Some("stream_interrupted")
    _ => None
  }
}

pub fn completion_reason(code : String) -> String? {
  match code {
    "stop" | "end_turn" | "stop_sequence" | "completed" => Some("end_turn")
    "tool_calls" | "tool_use" => Some("tool_call")
    _ => stream_failure_reason(code)
  }
}

fn stream_failure(code : String, status : Int) -> ProviderFailure {
  let message = match stream_failure_reason(code) {
    Some("length") => "模型输出达到长度上限，回复未完成。"
    Some("content_filter") => "模型服务过滤了输出，回复未完成。"
    Some("refusal") => "模型拒绝了本次请求。"
    Some("context_overflow") => "模型上下文窗口不足，请压缩历史或减少输入。"
    Some("stream_interrupted") => "模型响应流提前结束，未收到完成标记，请重试。"
    _ if code == "incomplete_tool_call" => "模型返回了不完整的工具调用，本次未执行工具。"
    _ => "模型服务未完成本次响应，请检查输出限制后重试。"
  }
  let interrupted = code == "stream_interrupted"
  {
    message, status, retryable: interrupted,
    category: if interrupted { "network_error" } else { "provider_error" },
    provider_code: Some(code),
  }
}

fn StreamEnd::record(self : StreamEnd, code : String) -> Unit {
  if self.reason is Some(previous) && stream_failure_reason(previous) is Some(_) {
    return
  }
  self.reason = Some(match code {
    "stop" | "end_turn" | "stop_sequence" | "tool_calls" | "tool_use" | "completed" => code
    _ if stream_failure_reason(code) is Some(_) => code
    _ => "response_incomplete"
  })
}

fn StreamEnd::observe_item(self : StreamEnd, item : Map[String, Json]) -> Unit {
  if string_field(item, "status") is Some("incomplete") {
    self.record("response_incomplete")
  }
  if item.get("content") is Some(Array(parts)) {
    for part in parts {
      if part is Object(fields) && string_field(fields, "type") is Some("refusal") {
        self.record("refusal")
      }
    }
  }
}

fn StreamEnd::observe_response(self : StreamEnd, fields : Map[String, Json], event : String) -> Unit {
  self.finished = true
  guard fields.get("response") is Some(Object(response)) else {
    self.record("response_incomplete")
    return
  }
  let status = string_field(response, "status")
  if event == "response.incomplete" || status is Some("incomplete") {
    let reason = match response.get("incomplete_details") {
      Some(Object(details)) => string_field_or(details, "reason", "")
      _ => ""
    }
    self.record(match reason {
      "max_output_tokens" | "content_filter" | "context_length_exceeded" => reason
      _ => "response_incomplete"
    })
  } else if status is Some(value) && value != "completed" {
    self.record("response_incomplete")
  }
  if response.get("output") is Some(Array(items)) {
    for item in items {
      if item is Object(output) { self.observe_item(output) }
    }
  }
  self.record("completed")
}

fn StreamEnd::observe(self : StreamEnd, kind : String, fields : Map[String, Json]) -> Unit {
  let event = string_field_or(fields, "type", "")
  match kind {
    "openai-compatible" => {
      guard fields.get("choices") is Some(Array(choices)) && !choices.is_empty() &&
        choices[0] is Object(choice) else { return }
      if choice.get("delta") is Some(Object(delta)) &&
        string_field(delta, "refusal") is Some(text) && !text.is_empty() {
        self.record("refusal")
      }
      if string_field(choice, "finish_reason") is Some(reason) && !reason.is_empty() {
        self.record(reason)
        self.finished = true
      }
    }
    "anthropic" => {
      if event == "content_block_start" && fields.get("content_block") is Some(Object(block)) &&
        string_field(block, "type") is Some("tool_use") && block.get("input") is Some(Object(input)) {
        self.initial_inputs.set(int_field_or(fields, "index", 0), Json::object(input).stringify())
      }
      if event == "message_delta" && fields.get("delta") is Some(Object(delta)) &&
        string_field(delta, "stop_reason") is Some(reason) {
        self.record(reason)
      }
    }
    "openai-responses" => match event {
      "response.refusal.delta" | "response.refusal.done" => self.record("refusal")
      "response.output_item.done" => {
        if fields.get("item") is Some(Object(item)) { self.observe_item(item) }
      }
      "response.completed" | "response.incomplete" => self.observe_response(fields, event)
      _ => ()
    }
    _ => ()
  }
}

fn StreamEnd::failure(self : StreamEnd, status : Int, calls : Array[PendingToolCall]) -> ProviderFailure? {
  if self.reason is Some(code) && stream_failure_reason(code) is Some(_) {
    return Some(stream_failure(code, status))
  }
  if !self.finished { return Some(stream_failure("stream_interrupted", status)) }
  if calls.is_empty() && self.reason is Some("tool_use" | "tool_calls") {
    return Some(stream_failure("incomplete_tool_call", status))
  }
  let seen : Map[String, Bool] = Map([])
  for call in calls {
    if call.arguments.is_empty() && self.initial_inputs.get(call.index) is Some(input) {
      call.arguments = input
    }
    let args = try @json.parse(call.arguments) catch { _ => Json::null() }
    guard call.index >= 0 && !call.name.trim().is_empty() && args is Object(_) &&
      !seen.contains(call.id) else {
      return Some(stream_failure("incomplete_tool_call", status))
    }
    seen.set(call.id, true)
  }
  None
}

fn StreamEnd::parse_frame(
  self : StreamEnd,
  kind : String,
  payload : String,
  parse : (Json) -> SseDelta,
) -> SseDelta {
  if payload == "[DONE]" && kind != "anthropic" { return Done }
  if payload.is_empty() { return Noop }
  let doc = try @json.parse(payload) catch {
    _ => {
      self.record("response_incomplete")
      return Noop
    }
  }
  guard doc is Object(fields) else {
    self.record("response_incomplete")
    return Noop
  }
  self.observe(kind, fields)
  let delta = parse(doc)
  match delta {
    UsageDelta(_, _, _, _) => self.observe_usage(delta)
    _ if kind == "openai-compatible" && fields.contains("usage") =>
      self.observe_usage(openai_usage_delta(fields))
    _ if kind == "openai-responses" => {
      if fields.get("response") is Some(Object(response)) {
        self.observe_usage(responses_usage_delta(response))
      }
    }
    _ => ()
  }
  delta
}
