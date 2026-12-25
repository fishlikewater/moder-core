priv struct ProviderErrorDetail {
  message : String
  code : String
  kind : String
}

pub fn ProviderFailure::network(
  message? : String = "模型请求失败，请检查网络连接和服务地址后重试。",
  status? : Int = 0,
) -> ProviderFailure {
  { message, status, retryable: true, category: "network_error", provider_code: None }
}

async fn read_error_body(conn : @http.ClientConnection) -> String {
  try {
    @async.with_timeout(2000, async fn() {
      let buffer = FixedArray::make(16385, b'\x00')
      let mut size = 0
      while size < buffer.length() {
        let count = conn.read_into(buffer.mut_view(start=size))
        if count == 0 {
          return @utf8.decode(Bytes::from_array(buffer[:size]))
        }
        size += count
      }
      ""
    })
  } catch {
    _ => ""
  }
}

fn provider_detail(obj : Map[String, Json]) -> ProviderErrorDetail {
  let envelope = match obj.get("response") {
    Some(Object(response)) if response.contains("error") => response
    _ => obj
  }
  let inner = match envelope.get("error") {
    Some(Object(error)) => error
    _ => match envelope.get("detail") {
      Some(Object(detail)) => detail
      _ => envelope
    }
  }
  let mut message = ""
  let mut code = ""
  for source in [inner, envelope, obj] {
    for key in ["message", "detail", "msg", "error_description", "error"] {
      if message.is_empty() {
        message = string_field_or(source, key, "").trim().to_owned()
      }
    }
    if code.is_empty() {
      code = match source.get("code") {
        Some(String(value)) => value.trim().to_owned()
        Some(Number(_, ..) as value) => value.stringify()
        _ => ""
      }
    }
  }
  { message, code, kind: string_field_or(inner, "type", "") }
}

fn response_detail(body : String) -> ProviderErrorDetail {
  let text = body.trim()
  let empty : ProviderErrorDetail = { message: "", code: "", kind: "" }
  if text.is_empty() || text.has_prefix("<") {
    return empty
  }
  let doc = try @json.parse(text) catch {
    _ => {
      if text.has_prefix("{") || text.has_prefix("[") || text.has_prefix("\"") ||
        text.contains_char('\n') || text.contains_char('\r') {
        return empty
      }
      return { ..empty, message: text.to_owned() }
    }
  }
  match doc {
    Object(obj) => provider_detail(obj)
    String(message) => { ..empty, message }
    _ => empty
  }
}

fn http_error_detail(body : String) -> ProviderErrorDetail {
  let text = body.trim()
  if text.has_prefix("event:") || text.has_prefix("data:") {
    for line in text.split("\n") {
      if sse_payload(line.to_owned()) is Some(payload) {
        return response_detail(payload)
      }
    }
    return response_detail("")
  }
  response_detail(body)
}

fn stream_error(obj : Map[String, Json]) -> SseDelta? {
  let event = string_field_or(obj, "type", "")
  let has_error = match obj.get("error") {
    None | Some(Null) | Some(False) => false
    _ => true
  }
  if !has_error && event != "error" && event != "response.failed" {
    return None
  }
  let detail = provider_detail(obj)
  Some(ErrorDelta(if detail.message.is_empty() { "provider stream error" } else { detail.message }))
}

let credential_pattern : @string.Regex = re"[Bb][Ee][Aa][Rr][Ee][Rr][[:space:]]+[A-Za-z0-9._~+/=\-]+|[sS][kK]-[A-Za-z0-9_*\-]+"

fn clean_provider_text(value : String, config : ProviderConfig) -> String {
  let mut text = value
  if !config.api_key.is_empty() {
    text = text.replace_all(old=config.api_key.to_string_view(), new="[REDACTED]")
  }
  for name, value in config.headers {
    let key = name.to_lower()
    if key.contains("auth") || key.contains("key") || key.contains("token") ||
      key.contains("cookie") || key.contains("secret") {
      for part in value.split(" ") {
        if !part.is_empty() && part != "Bearer" && part != "Basic" {
          text = text.replace_all(old=part, new="[REDACTED]")
        }
      }
    }
  }
  let redacted = credential_pattern.replace_by(text, _ => "[REDACTED]")
  let builder = StringBuilder()
  let mut length = 0
  for character in redacted.iter() {
    if length == 512 {
      builder.write_string("…")
      break
    }
    if character.is_ascii_control() {
      builder.write_char(' ')
    } else {
      builder.write_char(character)
    }
    length += 1
  }
  let result = builder.to_string().trim().to_owned()
  if result.has_prefix("<") { "" } else { result }
}

fn is_quota_code(value : String) -> Bool {
  match value {
    "insufficient_quota" | "insufficient_user_quota" | "insufficient_balance"
    | "insufficient_credits" | "billing_hard_limit_reached" | "quota_exhausted"
    | "quota_not_enough" | "balance_not_enough" => true
    _ => false
  }
}

fn provider_category(status : Int, detail : ProviderErrorDetail) -> (String, String) {
  let code = detail.code.to_lower()
  let kind = detail.kind.to_lower()
  let message = detail.message.to_lower()
  if status == 402 || is_quota_code(code) || is_quota_code(kind) ||
    message.contains("余额不足") || message.contains("额度不足") ||
    message.contains("额度已用尽") || message.contains("额度已耗尽") ||
    message.contains("insufficient quota") || message.contains("insufficient user quota") ||
    message.contains("insufficient balance") || message.contains("insufficient credits") ||
    message.contains("credit balance is too low") || message.contains("exceeded your current quota") {
    ("insufficient_quota", "模型服务余额或额度不足，请检查账户额度、充值或更换 API Key。")
  } else if status == 401 || code == "invalid_api_key" || kind == "authentication_error" {
    ("authentication_error", "模型服务认证失败，请检查 API Key 是否正确或已过期。")
  } else if status == 403 || kind == "permission_error" {
    ("permission_denied", "模型服务拒绝访问，请检查账户和模型权限。")
  } else if status == 429 || code == "rate_limit_exceeded" || kind == "rate_limit_error" {
    ("rate_limit", "模型服务请求过于频繁，请稍后重试。")
  } else if status == 404 || code == "model_not_found" {
    ("not_found", "未找到模型或接口，请检查模型名称和服务地址。")
  } else if status >= 500 || code == "server_error" || kind == "overloaded_error" {
    ("server_error", "模型服务暂时不可用，请稍后重试。")
  } else if status >= 400 || kind == "invalid_request_error" {
    ("invalid_request", "模型服务拒绝了请求，请检查请求参数。")
  } else {
    ("provider_error", "模型服务返回错误，请检查服务状态和配置。")
  }
}

fn provider_failure(
  status : Int,
  detail : ProviderErrorDetail,
  config : ProviderConfig,
) -> ProviderFailure {
  let (category, hint) = provider_category(status, detail)
  let description = clean_provider_text(detail.message, config)
  let code = clean_provider_text(detail.code, config)
  let provider_code = if !code.is_empty() && code.length() <= 64 &&
    code.all(ch => ch.is_ascii_alphabetic() || ch.is_ascii_digit() || ch == '_' || ch == '-' || ch == '.') {
    Some(code)
  } else {
    None
  }
  let http = if status >= 300 { "（HTTP " + status.to_string() + "）" } else { "" }
  let message = if description.is_empty() {
    hint + http
  } else {
    hint + "服务商提示" + http + "：" + description
  }
  let retryable = (status == 429 || status >= 500) &&
    (category == "rate_limit" || category == "server_error")
  { message, status, retryable, category, provider_code }
}

pub fn provider_http_failure(
  status : Int,
  body : String,
  config : ProviderConfig,
) -> ProviderFailure {
  let detail = http_error_detail(body)
  let failure = provider_failure(status, detail, config)
  let message = detail.message.to_lower()
  if message.contains("base64") || message.contains("b64_json") ||
    message.contains("data:image") || message.contains("://") ||
    message.contains("ivborw0kggo") || message.contains("/9j/") ||
    message.contains("uklgr") || detail.message.length() > 512 {
    let (_, hint) = provider_category(status, detail)
    return { ..failure, message: hint }
  }
  failure
}
