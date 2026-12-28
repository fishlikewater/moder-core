let image_request_timeout_ms : Int = 180000

let image_max_retries : Int = 2

priv enum AttemptOutcome {
  Images(Array[Bytes])
  Cancelled
  Failed(@model.ProviderFailure, Int)
}

priv enum BodyReadOutcome {
  Complete(Bytes)
  Cancelled
  TooLarge
  ReadFailed
}

priv enum ImageFetchOutcome {
  Fetched(Bytes)
  Cancelled
  Failed(@model.ProviderFailure)
}

fn trim_base_url(base_url : String) -> String {
  let mut trimmed = base_url.trim().to_owned()
  while trimmed.length() > 0 && trimmed.has_suffix("/") {
    trimmed = trimmed[:trimmed.length() - 1].to_owned()
  }
  trimmed
}

fn images_generation_url(base_url : String) -> String {
  let base = trim_base_url(base_url)
  if base.has_suffix("/images/generations") {
    base
  } else {
    base + "/images/generations"
  }
}

fn build_image_headers(
  config : @model.ProviderConfig,
) -> Map[@http.CaseInsensitiveString, String] {
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  headers.set(
    @http.CaseInsensitiveString("Content-Type"),
    "application/json",
  )
  headers.set(
    @http.CaseInsensitiveString("Accept"),
    "application/json",
  )
  headers.set(
    @http.CaseInsensitiveString("User-Agent"),
    @platform.user_agent(),
  )
  if !config.api_key.is_empty() {
    headers.set(
      @http.CaseInsensitiveString("Authorization"),
      "Bearer " + config.api_key,
    )
  }
  for key, value in config.headers {
    headers.set(@http.CaseInsensitiveString(key), value)
  }
  headers
}

fn openai_option_field(key : String) -> String? {
  match key {
    "style" => Some("style")
    "background" => Some("background")
    "outputFormat" => Some("output_format")
    "moderation" => Some("moderation")
    _ => None
  }
}

fn image_request_body(
  request : MediaRequest,
  capability : MediaProviderCapability,
) -> Result[String, @model.ProviderFailure] {
  if !request.inputs.is_empty() {
    return Err(
      media_failure("当前图片适配器不支持输入媒体引用。", "invalid_request"),
    )
  }
  if request.constraints.aspect_ratio is Some(_) {
    return Err(
      media_failure(
        "当前图片适配器不支持 aspectRatio 约束。",
        "invalid_request",
      ),
    )
  }
  if request.constraints.duration_seconds is Some(_) {
    return Err(
      media_failure(
        "当前图片适配器不支持 durationSeconds 约束。",
        "invalid_request",
      ),
    )
  }
  if request.constraints.size is Some(_) &&
    !capability.constraints.contains("size") {
    return Err(
      media_failure("当前图片适配器不支持 size 约束。", "invalid_request"),
    )
  }
  if request.constraints.quality is Some(_) &&
    !capability.constraints.contains("quality") {
    return Err(
      media_failure("当前图片适配器不支持 quality 约束。", "invalid_request"),
    )
  }
  let entries : Array[(String, Json)] = [
    ("model", Json::string(request.model_id)),
    ("prompt", Json::string(request.prompt)),
  ]
  if request.count > 1 {
    entries.push(("n", @model.json_int(request.count)))
  }
  match request.constraints.size {
    Some(value) => entries.push(("size", Json::string(value)))
    None => ()
  }
  match request.constraints.quality {
    Some(value) => entries.push(("quality", Json::string(value)))
    None => ()
  }
  for key, value in request.provider_options {
    let mut constraint_opt : @model.MediaOptionConstraint? = None
    for option in capability.options_schema {
      if option.key == key {
        constraint_opt = Some(option)
        break
      }
    }
    let constraint = match constraint_opt {
      Some(constraint) => constraint
      None =>
        return Err(
          media_failure(
            "不支持的图片扩展参数：" + key,
            "invalid_request",
          ),
        )
    }
    match constraint.validate(value) {
      Ok(validated) =>
        match openai_option_field(key) {
          Some(field) => entries.push((field, validated))
          None =>
            return Err(
              media_failure(
                "不支持的图片扩展参数：" + key,
                "invalid_request",
              ),
            )
        }
      Err(reason) =>
        return Err(
          media_failure(
            "图片扩展参数无效：" + key + " " + reason,
            "invalid_request",
          ),
        )
    }
  }
  Ok(@model.make_json_object(entries).stringify())
}

async fn read_body_bounded(
  conn : @http.ClientConnection,
  limit : Int,
  is_cancelled : () -> Bool,
) -> BodyReadOutcome {
  let bytes : Array[Byte] = []
  let chunk = FixedArray::make(8192, b'\x00')
  while true {
    if @async.is_being_cancelled() || is_cancelled() {
      return Cancelled
    }
    let count = try conn.read_into(chunk.mut_view()) catch {
      _ => return ReadFailed
    }
    if count == 0 {
      return Complete(Bytes::from_array(bytes))
    }
    if bytes.length() + count > limit {
      return TooLarge
    }
    bytes.append(chunk[:count])
  }
  Complete(Bytes::from_array(bytes))
}

async fn read_error_body_text(
  conn : @http.ClientConnection,
  is_cancelled : () -> Bool,
) -> String {
  let outcome = try @async.with_timeout_opt(
    2000,
    async fn() {
      read_body_bounded(conn, 16384, is_cancelled)
    },
  ) catch {
    _ => None
  }
  match outcome {
    Some(Complete(bytes)) => @utf8.decode_lossy(bytes)
    _ => ""
  }
}

async fn sleep_cancelable(ms : Int, is_cancelled : () -> Bool) -> Unit {
  let mut remaining = ms
  while remaining > 0 {
    if @async.is_being_cancelled() || is_cancelled() {
      return
    }
    let chunk = if remaining > 50 {
      50
    } else {
      remaining
    }
    @async.sleep(chunk)
    remaining = remaining - chunk
  }
}

fn decode_base64_image(value : String) -> Bytes? {
  let trimmed = value.trim()
  let encoded = if trimmed.has_prefix("data:") {
    match trimmed.find(";base64,") {
      Some(index) => trimmed[index + 8:].to_owned()
      None => return None
    }
  } else {
    trimmed.to_owned()
  }
  if encoded.length() > (max_image_bytes + 2) / 3 * 4 {
    return None
  }
  let decoded = try @base64.decode(encoded, ignore_whitespace=true) catch {
    _ => return None
  }
  let length = decoded.length().to_int()
  if length == 0 || length > max_image_bytes {
    None
  } else {
    Some(decoded)
  }
}

fn invalid_download_url(url : String) -> Bool {
  if url.length() > 8192 ||
    (!url.has_prefix("http://") && !url.has_prefix("https://")) ||
    url.contains_char('\\') || url.iter().any(ch => ch.is_ascii_control() || ch == ' ') {
    return true
  }
  let scheme_end = match url.find("://") {
    Some(index) => index + 3
    None => 0
  }
  let after = url[scheme_end:].to_owned()
  let mut end = after.length()
  for separator in ["/", "?", "#"] {
    match after.find(separator) {
      Some(index) =>
        if index < end {
          end = index
        }
      None => ()
    }
  }
  end == 0 || after[:end].contains("@")
}

fn parse_content_length(value : String) -> Int? {
  let trimmed = value.trim()
  if trimmed.is_empty() {
    return None
  }
  let mut parsed = 0
  for ch in trimmed.to_array() {
    let code = ch.to_int()
    if code < 48 || code > 57 {
      return None
    }
    if parsed > max_image_bytes {
      return Some(max_image_bytes + 1)
    }
    parsed = parsed * 10 + (code - 48)
  }
  Some(parsed)
}

async fn download_image_bytes(
  url : String,
  is_cancelled : () -> Bool,
) -> ImageFetchOutcome {
  if @async.is_being_cancelled() || is_cancelled() {
    return Cancelled
  }
  let trimmed = url.trim().to_owned()
  if invalid_download_url(trimmed) {
    return Failed(
      media_failure("图片服务返回的下载地址无效。", "invalid_response"),
    )
  }
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  headers.set(
    @http.CaseInsensitiveString("User-Agent"),
    @platform.user_agent(),
  )
  let (response, conn) = try @http.get_stream(trimmed, headers=headers) catch {
    _ =>
      return if @async.is_being_cancelled() || is_cancelled() {
        Cancelled
      } else {
        Failed(media_failure("无法下载生成的图片，请检查网络后重试。", "network_error"))
      }
  }
  defer conn.close()
  let status = response.code.to_int()
  if status < 200 || status >= 300 {
    return Failed(
      media_failure(
        "下载生成图片失败（HTTP " + status.to_string() + "）。",
        "invalid_response",
        status~,
      ),
    )
  }
  match response.headers.get(@http.CaseInsensitiveString("Content-Length")) {
    Some(value) =>
      match parse_content_length(value) {
        Some(size) if size > max_image_bytes =>
          return Failed(
            media_failure("下载的生成图片超过大小限制。", "invalid_response"),
          )
        _ => ()
      }
    None => ()
  }
  match read_body_bounded(conn, max_image_bytes, is_cancelled) {
    Complete(bytes) => {
      let length = bytes.length().to_int()
      if length == 0 || length > max_image_bytes {
        Failed(
          media_failure("下载的生成图片超过大小限制。", "invalid_response"),
        )
      } else {
        Fetched(bytes)
      }
    }
    Cancelled => Cancelled
    TooLarge =>
      Failed(
        media_failure("下载的生成图片超过大小限制。", "invalid_response"),
      )
    ReadFailed =>
      if @async.is_being_cancelled() || is_cancelled() {
        Cancelled
      } else {
        Failed(media_failure("下载生成的图片时连接中断。", "network_error"))
      }
  }
}

async fn parse_image_response(
  config : @model.ProviderConfig,
  text : String,
  requested_count : Int,
  is_cancelled : () -> Bool,
) -> AttemptOutcome {
  let doc = try @json.parse(text) catch {
    _ =>
      return Failed(
        media_failure("图片服务返回了无法解析的响应。", "invalid_response"),
        0,
      )
  }
  let root = match doc {
    Object(map) => map
    _ =>
      return Failed(
        media_failure("图片服务返回了无法解析的响应。", "invalid_response"),
        0,
      )
  }
  let has_error = match root.get("error") {
    None | Some(Null) | Some(False) => false
    _ => true
  }
  if has_error {
    return Failed(@model.provider_http_failure(200, text, config), 0)
  }
  let items = match root.get("data") {
    Some(Array(values)) =>
      if values.length() == 0 {
        return Failed(
          media_failure("图片服务未返回任何图片。", "invalid_response"),
          0,
        )
      } else if values.length() > requested_count ||
        values.length() > max_image_count {
        return Failed(
          media_failure("图片服务返回的图片数量超过限制。", "invalid_response"),
          0,
        )
      } else {
        values
      }
    _ =>
      return Failed(
        media_failure("图片服务响应缺少 data。", "invalid_response"),
        0,
      )
  }
  let images : Array[Bytes] = []
  let mut total_bytes = 0
  for item in items {
    if @async.is_being_cancelled() || is_cancelled() {
      return Cancelled
    }
    let obj = match item {
      Object(map) => map
      _ =>
        return Failed(
          media_failure("图片服务返回了无效的图片项。", "invalid_response"),
          0,
        )
    }
    let bytes = match obj.get("b64_json") {
      Some(String(value)) if !value.trim().is_empty() =>
        match decode_base64_image(value) {
          Some(bytes) => bytes
          None =>
            return Failed(
              media_failure("图片服务返回了无效的 Base64 图片。", "invalid_response"),
              0,
            )
        }
      _ =>
        match obj.get("url") {
          Some(String(value)) if !value.trim().is_empty() =>
            match download_image_bytes(value, is_cancelled) {
              Fetched(bytes) => bytes
              Cancelled => return Cancelled
              Failed(failure) => return Failed(failure, 0)
            }
          _ => return Failed(
            media_failure("图片服务返回的图片项缺少 b64_json 或 url。", "invalid_response"),
            0,
          )
        }
    }
    total_bytes += bytes.length()
    if total_bytes > max_total_image_bytes {
      return Failed(
        media_failure("生成图片总大小超过允许范围。", "invalid_response"),
        0,
      )
    }
    images.push(bytes)
  }
  Images(images)
}

async fn perform_attempt(
  config : @model.ProviderConfig,
  body : String,
  requested_count : Int,
  is_cancelled : () -> Bool,
) -> AttemptOutcome {
  if @async.is_being_cancelled() || is_cancelled() {
    return Cancelled
  }
  let url = images_generation_url(config.base_url)
  let conn = try @http.post_stream(
    url,
    headers=build_image_headers(config),
  ) catch {
    _ =>
      return if @async.is_being_cancelled() || is_cancelled() {
        Cancelled
      } else {
        Failed(
          media_failure("无法连接图片服务，请检查网络、代理和服务地址。", "network_error"),
          0,
        )
      }
  }
  defer conn.close()
  let wrote = try {
    conn.write(@utf8.encode(body))
    true
  } catch {
    _ => false
  }
  if !wrote {
    return if @async.is_being_cancelled() || is_cancelled() {
      Cancelled
    } else {
      Failed(
        media_failure("向图片服务发送请求失败，请检查网络后重试。", "network_error"),
        0,
      )
    }
  }
  let response = try conn.end_request() catch {
    _ =>
      return if @async.is_being_cancelled() || is_cancelled() {
        Cancelled
      } else {
        Failed(
          media_failure("图片服务请求中断，请检查网络后重试。", "network_error"),
          0,
        )
      }
  }
  let status = response.code.to_int()
  if status < 200 || status >= 300 {
    let retry_after_ms = match response.headers.get(
      @http.CaseInsensitiveString("Retry-After"),
    ) {
      Some(value) => @model.parse_retry_after_ms(value)
      None => 0
    }
    let detail = read_error_body_text(conn, is_cancelled)
    if @async.is_being_cancelled() || is_cancelled() {
      return Cancelled
    }
    let failure = @model.provider_http_failure(status, detail, config)
    return Failed(failure, retry_after_ms)
  }
  match read_body_bounded(conn, max_response_bytes, is_cancelled) {
    Complete(bytes) => {
      let text = @utf8.decode_lossy(bytes)
      parse_image_response(config, text, requested_count, is_cancelled)
    }
    Cancelled => Cancelled
    TooLarge =>
      Failed(
        media_failure("图片服务响应超过大小限制。", "invalid_response"),
        0,
      )
    ReadFailed =>
      if @async.is_being_cancelled() || is_cancelled() {
        Cancelled
      } else {
        Failed(
          media_failure("读取图片服务响应失败，请检查网络后重试。", "network_error"),
          0,
        )
      }
  }
}

async fn perform_attempt_timed(
  config : @model.ProviderConfig,
  body : String,
  requested_count : Int,
  is_cancelled : () -> Bool,
  timeout_ms : Int,
) -> AttemptOutcome {
  let mut result : AttemptOutcome? = None
  let mut timed_out = false
  let _ = @async.handle_cancellation(async fn() {
    @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
        while !is_cancelled() {
          @async.sleep(20)
        }
        group.return_immediately()
      })
      group.spawn_bg(no_wait=true, async fn() {
        @async.sleep(timeout_ms)
        timed_out = true
        group.return_immediately()
      })
      result = Some(
        perform_attempt(config, body, requested_count, is_cancelled),
      )
    })
  })
  if @async.is_being_cancelled() || is_cancelled() {
    return Cancelled
  }
  if timed_out {
    return Failed(
      media_failure("图片生成请求超时，服务商可能已受理，请先核对生成记录。", "network_error"),
      0,
    )
  }
  match result {
    Some(outcome) => outcome
    None => Cancelled
  }
}

async fn run_image_adapter_submit(
  config : @model.ProviderConfig,
  request : MediaRequest,
  capability : MediaProviderCapability,
  is_cancelled : () -> Bool,
  timeout_ms : Int,
) -> MediaSubmitResult {
  if request.model_id.trim().is_empty() {
    return Failed(
      media_failure("图片模型 id 不能为空。", "invalid_request"),
    )
  }
  if request.prompt.trim().is_empty() ||
    request.prompt.char_length() > max_prompt_chars {
    return Failed(
      media_failure("图片提示词为空或超过长度限制。", "invalid_request"),
    )
  }
  if request.count < 1 || request.count > max_image_count {
    return Failed(
      media_failure("图片数量必须在 1 到 4 之间。", "invalid_request"),
    )
  }
  let body = match image_request_body(request, capability) {
    Ok(body) => body
    Err(failure) => return Failed(failure)
  }
  let mut attempt = 0
  while true {
    if @async.is_being_cancelled() || is_cancelled() {
      return Cancelled
    }
    match perform_attempt_timed(
      config,
      body,
      request.count,
      is_cancelled,
      timeout_ms,
    ) {
      Images(images) =>
        return Completed(
          images.map(bytes => {
            bytes,
            mime_type: None,
          }),
        )
      Cancelled => return Cancelled
      Failed(failure, retry_after_ms) =>
        if failure.retryable && attempt < image_max_retries {
          attempt = attempt + 1
          let delay = @model.retry_delay_ms(attempt, retry_after_ms)
          if delay > 0 {
            sleep_cancelable(delay, is_cancelled)
          }
          if @async.is_being_cancelled() || is_cancelled() {
            return Cancelled
          }
        } else {
          return Failed(failure)
        }
    }
  }
  Cancelled
}

pub fn openai_image_adapter() -> MediaProviderAdapter {
  {
    contract: {
      family: @model.media_protocol_family_openai_images,
      kinds: [Image],
      operations: [ImageGeneration],
      artifact_types: ["image/png", "image/jpeg", "image/webp"],
      supports_provider_cancel: false,
      option_keys: ["style", "background", "outputFormat", "moderation"],
      constraints: ["size", "quality"],
    },
    submit: async fn(
      context : MediaSubmitContext,
    ) -> MediaSubmitResult {
      run_image_adapter_submit(
        context.provider,
        context.request,
        context.capability,
        context.is_cancelled,
        context.timeout_ms,
      )
    },
    poll: async fn(
      _context : MediaPollContext,
    ) -> MediaPollResult {
      @async.sleep(0)
      Failed(
        media_failure(
          "同步图片适配器不支持异步任务轮询。",
          "internal_error",
        ),
      )
    },
    cancel: async fn(
      _context : MediaCancelContext,
    ) -> MediaCancelResult {
      @async.sleep(0)
      Unsupported
    },
  }
}

pub async fn generate_image(
  config : @model.ProviderConfig,
  request : ImageGenerationRequest,
  session_dir : String,
  stem : String,
  is_cancelled : () -> Bool,
  timeout_ms? : Int = image_request_timeout_ms,
) -> ImageGenerationOutcome {
  let media_request = MediaRequest::legacy_image(request)
  let capability : MediaProviderCapability = {
    provider_id: config.id,
    model_id: request.model_id,
    protocol_family: @model.media_protocol_family_openai_images,
    kind: Image,
    operations: [ImageGeneration],
    cancel_mode: "core",
    artifact_types: ["image/png", "image/jpeg", "image/webp"],
    options_schema: [],
    constraints: ["size", "quality"],
  }
  let adapter = openai_image_adapter()
  execute_image_adapter(
    adapter,
    config,
    capability,
    media_request,
    session_dir,
    stem,
    is_cancelled,
    timeout_ms~,
  )
}

pub async fn execute_image_adapter(
  adapter : MediaProviderAdapter,
  config : @model.ProviderConfig,
  capability : MediaProviderCapability,
  request : MediaRequest,
  session_dir : String,
  stem : String,
  is_cancelled : () -> Bool,
  timeout_ms? : Int = image_request_timeout_ms,
) -> ImageGenerationOutcome {
  match request.kind {
    Image => ()
    Video =>
      return Failed(
        media_failure(
          "图片工具只支持图片生成请求。",
          "invalid_request",
        ),
      )
  }
  if capability.protocol_family != adapter.contract.family {
    return Failed(
      media_failure(
        "图片适配器与模型能力协议家族不匹配。",
        "internal_error",
      ),
    )
  }
  let submitted : MediaSubmitResult = (adapter.submit)({
    provider: config,
    capability,
    request,
    session_dir,
    stem,
    is_cancelled,
    timeout_ms,
  })
  let outcome : ImageGenerationOutcome = match submitted {
    Completed(payloads) => {
      let stored : ArtifactMaterializeOutcome = try {
        materialize_media_artifacts(
          Image,
          payloads,
          session_dir,
          stem,
          capability.artifact_types,
          is_cancelled,
        )
      } catch {
        _ =>
          Failed(
            media_failure(
              "图片生成过程中发生内部错误，请检查服务状态。",
              "artifact_error",
            ),
          )
      }
      match stored {
        Stored(images) => Ok(images)
        Cancelled => Cancelled
        Failed(failure) => Failed(failure)
      }
    }
    Cancelled => Cancelled
    Failed(failure) =>
      Failed(@model.sanitize_provider_failure(failure, config))
    Pending(_) =>
      Failed(
        media_failure(
          "图片适配器返回了不支持的异步状态。",
          "internal_error",
        ),
      )
  }
  if is_cancelled() || @async.is_being_cancelled() {
    if outcome is Ok(images) {
      cleanup_files(images.map(image => image.artifact_path))
    }
    return Cancelled
  }
  outcome
}
