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

let credential_pattern : @string.Regex = re"[Bb][Ee][Aa][Rr][Ee][Rr][[:space:]]+[A-Za-z0-9._~+/=\-]+|[Bb][Aa][Ss][Ii][Cc][[:space:]]+[A-Za-z0-9+/=]+|[sS][kK]-[A-Za-z0-9_*\-]+"

fn opaque_token_char(ch : Char) -> Bool {
  let code = ch.to_int()
  let alpha = (code >= 65 && code <= 90) || (code >= 97 && code <= 122)
  let digit = code >= 48 && code <= 57
  alpha ||
  digit ||
  code == 43 ||
  code == 47 ||
  code == 61 ||
  code == 95 ||
  code == 45 ||
  code == 46 ||
  code == 58 ||
  code == 59 ||
  code == 44 ||
  code == 63 ||
  code == 38 ||
  code == 37 ||
  code == 35 ||
  code == 64 ||
  code == 126
}

fn secret_label_token(token : String) -> Bool {
  let lower = token.trim_end(chars=":=").to_lower()
  lower == "authorization" ||
  lower == "proxy-authorization" ||
  lower == "x-api-key" ||
  lower == "x_api_key" ||
  lower == "api-key" ||
  lower == "base64" ||
  lower == "api_key" ||
  lower == "apikey" ||
  lower == "access_token" ||
  lower == "x-access-token" ||
  lower == "token" ||
  lower == "secret" ||
  lower == "signature"
}

fn media_payload_label(token : String) -> Bool {
  let lower = token.trim_end(chars=":=").to_lower()
  lower == "b64_json" ||
  lower == "b64json" ||
  lower == "base64" ||
  lower == "payload" ||
  lower == "payload_base64" ||
  lower == "payloadbase64" ||
  lower == "base64_data" ||
  lower == "base64data" ||
  lower == "image_base64" ||
  lower == "imagebase64" ||
  lower == "image_data" ||
  lower == "imagedata" ||
  lower == "image_bytes" ||
  lower == "imagebytes" ||
  lower == "file_base64" ||
  lower == "filebase64" ||
  lower == "file_data" ||
  lower == "filedata" ||
  lower.has_suffix("_base64") ||
  lower.has_suffix("-base64") ||
  lower.has_suffix("b64_json") ||
  lower.has_suffix("b64json")
}

fn media_payload_assignment(token : String) -> Bool {
  let lower = token.to_lower()
  let labels : Array[String] = [
    "b64_json",
    "b64json",
    "base64",
    "payload",
    "payload_base64",
    "base64_data",
    "image_base64",
    "image_data",
    "image_bytes",
    "file_base64",
    "file_data",
  ]
  for label in labels {
    if lower.has_prefix(label + "=") || lower.has_prefix(label + ":") {
      return true
    }
  }
  false
}

fn separator_token(token : String) -> Bool {
  if token.is_empty() {
    return false
  }
  for ch in token.iter() {
    if ch != ':' && ch != '=' && ch != ',' && ch != ';' && ch != '.' {
      return false
    }
  }
  true
}

fn media_magic_token(token : String) -> Bool {
  token.has_prefix("iVBORw0KGgo") ||
  token.has_prefix("/9j/") ||
  token.has_prefix("_9j_") ||
  token.has_prefix("R0lGOD") ||
  token.has_prefix("UklGR")
}

fn redact_opaque_token(token : String) -> Bool {
  let lower = token.to_lower()
  if token.contains("://") ||
    lower.has_prefix("data:") ||
    lower.has_prefix("base64:") ||
    lower.has_prefix("base64=") ||
    lower.has_prefix("b64_json=") ||
    lower.has_prefix("b64json=") ||
    lower.has_prefix("payload=") ||
    lower.contains(";base64,") ||
    lower.has_prefix("authorization:") ||
    lower.has_prefix("bearer") ||
    lower.has_prefix("basic") ||
    lower.contains("api_key=") ||
    lower.contains("apikey=") ||
    lower.contains("access_token=") ||
    lower.contains("token=") ||
    lower.contains("signature=") ||
    lower.contains("secret=") {
    return true
  }
  if media_magic_token(token) || media_payload_assignment(token) {
    return true
  }
  let length = token.char_length()
  if length >= 64 {
    return true
  }
  if length < 32 {
    return false
  }
  let mut has_upper = false
  let mut has_lower = false
  let mut has_digit = false
  let mut has_special = false
  let mut url_safe = false
  let mut base64_only = true
  for ch in token.iter() {
    let code = ch.to_int()
    if code >= 65 && code <= 90 {
      has_upper = true
    } else if code >= 97 && code <= 122 {
      has_lower = true
    } else if code >= 48 && code <= 57 {
      has_digit = true
    } else if code == 43 || code == 47 || code == 61 {
      has_special = true
    } else if code == 45 || code == 95 {
      has_special = true
      url_safe = true
    } else {
      base64_only = false
    }
  }
  (base64_only && length >= 32 && has_upper && has_lower &&
    (has_digit || has_special)) ||
  (base64_only && url_safe && length >= 16 && has_upper && has_lower &&
    has_digit) ||
  (base64_only && length >= 8 && token.contains_char('=') && has_upper &&
    has_lower) ||
  (length >= 40 && has_digit && (has_upper || has_special))
}

fn redact_opaque_tokens(value : String) -> String {
  let out = StringBuilder()
  let mut token = StringBuilder()
  let mut token_length = 0
  let mut redact_next = false
  let mut prev_char = '\u{0}'
  for ch in value.iter() {
    if opaque_token_char(ch) {
      token.write_char(ch)
      token_length += 1
      continue
    }
    if token_length > 0 {
      let raw = token.to_string()
      if redact_next {
        if separator_token(raw) {
          out.write_string(raw)
        } else {
          out.write_string("[REDACTED]")
          redact_next = false
        }
      } else if media_payload_label(raw) &&
        (prev_char == '"' || prev_char == '\'' || ch == ':' || ch == '=' ||
        raw.contains_char(':') || raw.contains_char('=')) {
        out.write_string(raw)
        redact_next = true
      } else if secret_label_token(raw) {
        out.write_string(raw)
        redact_next = true
      } else if redact_opaque_token(raw) {
        out.write_string("[REDACTED]")
      } else {
        out.write_string(raw)
      }
      token = StringBuilder()
      token_length = 0
    }
    out.write_char(ch)
    prev_char = ch
  }
  if token_length > 0 {
    let raw = token.to_string()
    if redact_next {
      out.write_string("[REDACTED]")
    } else if redact_opaque_token(raw) {
      out.write_string("[REDACTED]")
    } else {
      out.write_string(raw)
    }
  }
  out.to_string()
}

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
  let replaced = credential_pattern.replace_by(text, _ => "[REDACTED]").to_owned()
  let redacted = redact_opaque_tokens(replaced)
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

pub fn sanitize_provider_text(
  value : String,
  config : ProviderConfig,
) -> String {
  clean_provider_text(value, config)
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
  provider_failure(status, detail, config)
}

fn safe_failure_category(value : String) -> String {
  if value.is_empty() || value.length() > 64 {
    return "provider_error"
  }
  for ch in value.iter() {
    let code = ch.to_int()
    let allowed = (code >= 97 && code <= 122) ||
      (code >= 48 && code <= 57) ||
      code == 95
    if !allowed {
      return "provider_error"
    }
  }
  value
}

fn failure_hint(category : String) -> String {
  match category {
    "insufficient_quota" =>
      "模型服务余额或额度不足，请检查账户额度、充值或更换 API Key。"
    "authentication_error" =>
      "模型服务认证失败，请检查 API Key 是否正确或已过期。"
    "permission_denied" => "模型服务拒绝访问，请检查账户和模型权限。"
    "rate_limit" => "模型服务请求过于频繁，请稍后重试。"
    "not_found" => "未找到模型或接口，请检查模型名称和服务地址。"
    "server_error" => "模型服务暂时不可用，请稍后重试。"
    "invalid_request" => "模型服务拒绝了请求，请检查请求参数。"
    "network_error" => "模型请求失败，请检查网络连接和服务地址后重试。"
    _ => "模型或媒体服务返回错误，请检查服务状态和配置。"
  }
}

pub fn sanitize_provider_failure(
  failure : ProviderFailure,
  config : ProviderConfig,
) -> ProviderFailure {
  let category = safe_failure_category(failure.category)
  let cleaned_message = clean_provider_text(failure.message, config)
  let hint = failure_hint(category)
  let known_provider_category = category == "insufficient_quota" ||
    category == "authentication_error" ||
    category == "permission_denied" ||
    category == "rate_limit" ||
    category == "not_found" ||
    category == "server_error" ||
    category == "invalid_request" ||
    category == "network_error"
  let message = if cleaned_message.is_empty() {
    hint
  } else if known_provider_category && !cleaned_message.contains(hint) {
    hint + " " + cleaned_message
  } else {
    cleaned_message
  }
  let provider_code = match failure.provider_code {
    Some(code) => {
      let cleaned = clean_provider_text(code, config)
      if !cleaned.is_empty() && cleaned.length() <= 64 &&
        cleaned.all(
          ch => ch.is_ascii_alphabetic() ||
            ch.is_ascii_digit() ||
            ch == '_' ||
            ch == '-' ||
            ch == '.',
        ) {
        Some(cleaned)
      } else {
        None
      }
    }
    _ => None
  }
  { ..failure, message, category, provider_code }
}
