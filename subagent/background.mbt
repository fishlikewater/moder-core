pub(all) struct BackgroundJob {
  id : String
  session_id : String
  generation : UInt64
  parent_turn_id : String
  kind : String
  summary : String
  artifact_path : String
  marker_path : String
  pid : Int32
  sandbox_handle : Int32
  actor_session_id : String
  actor_turn_id : String
  started_at : UInt64
  max_output_bytes : Int
  max_duration_ms : Int
  mut status : String
}

pub(all) struct BackgroundExit {
  code : Int?
  cleanup_error : String?
  timed_out : Bool
  output_truncated : Bool
}

pub fn background_event_data(
  job : BackgroundJob,
  status : String,
  error? : String = "",
  truncated? : Bool = false,
) -> Json {
  let entries : Array[(String, Json)] = [
    ("kind", Json::string(job.kind)),
    ("id", Json::string(job.id)),
    ("status", Json::string(status)),
  ]
  if !job.parent_turn_id.is_empty() {
    entries.push(("parentTurnId", Json::string(job.parent_turn_id)))
  }
  if !job.summary.is_empty() {
    entries.push(("summary", Json::string(job.summary)))
  }
  if !error.is_empty() {
    entries.push(("error", Json::string(error)))
  }
  if truncated {
    entries.push(("truncated", Json::boolean(true)))
  }
  make_json_object(entries)
}

fn make_json_object(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn background_safe_stem(value : String) -> String {
  let builder = StringBuilder()
  let mut count = 0
  for ch in value.to_array() {
    if count >= 80 {
      break
    }
    let code = ch.to_int()
    let allowed = (code >= 48 && code <= 57) ||
      (code >= 65 && code <= 90) ||
      (code >= 97 && code <= 122) ||
      code == 95 ||
      code == 45
    if allowed {
      builder.write_char(ch)
    } else {
      builder.write_char('_')
    }
    count = count + 1
  }
  let stem = builder.to_string()
  if stem.is_empty() {
    "bg"
  } else {
    stem
  }
}

fn posix_background_command(command : String, marker_path : String) -> String {
  "(\n" +
  command +
  "\n)\n__moder_exit=$?\nprintf '%s' \"$__moder_exit\" > \"" +
  marker_path +
  "\"\nexit \"$__moder_exit\""
}

fn powershell_escape_single(value : String) -> String {
  value.replace_all(old="'", new="''")
}

fn push_utf16le_unit(bytes : Array[Int], unit : Int) -> Unit {
  bytes.push(unit & 255)
  bytes.push((unit >> 8) & 255)
}

fn base64_encode_utf16le(text : String) -> String {
  let bytes : Array[Int] = []
  for ch in text.to_array() {
    let code = ch.to_int()
    if code <= 65535 {
      push_utf16le_unit(bytes, code)
    } else {
      let adjusted = code - 65536
      push_utf16le_unit(bytes, 55296 + (adjusted >> 10))
      push_utf16le_unit(bytes, 56320 + (adjusted & 1023))
    }
  }
  let alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".to_array()
  let builder = StringBuilder()
  let length = bytes.length()
  let mut index = 0
  while index < length {
    let b0 = bytes[index]
    let b1 = if index + 1 < length {
      bytes[index + 1]
    } else {
      0
    }
    let b2 = if index + 2 < length {
      bytes[index + 2]
    } else {
      0
    }
    builder.write_char(alphabet[b0 >> 2])
    builder.write_char(alphabet[((b0 & 3) << 4) | (b1 >> 4)])
    if index + 1 < length {
      builder.write_char(alphabet[((b1 & 15) << 2) | (b2 >> 6)])
    } else {
      builder.write_char('=')
    }
    if index + 2 < length {
      builder.write_char(alphabet[b2 & 63])
    } else {
      builder.write_char('=')
    }
    index = index + 3
  }
  builder.to_string()
}

fn powershell_background_command(command : String, marker_path : String) -> String {
  let marker = powershell_escape_single(marker_path)
  let preamble = "$ProgressPreference = 'SilentlyContinue'\n[Console]::OutputEncoding = [System.Text.Encoding]::UTF8\n"
  if command.to_lower().contains("exit") {
    let inner = preamble +
      command +
      "\nif ($LASTEXITCODE -ne $null) { exit $LASTEXITCODE }"
    let encoded = base64_encode_utf16le(inner)
    preamble +
    "& {\n" +
    "$__moderExe = (Get-Process -Id $PID).Path\n" +
    "& $__moderExe -NoLogo -NoProfile -EncodedCommand " +
    encoded +
    "\n$__moderOk = $?\n" +
    "$__moderCode = if ($LASTEXITCODE -ne $null) { $LASTEXITCODE } elseif ($__moderOk) { 0 } else { 1 }\n" +
    "[System.IO.File]::WriteAllText('" +
    marker +
    "', [string]$__moderCode)\n" +
    "exit $__moderCode\n" +
    "}"
  } else {
    preamble +
    "& {\n" +
    "$__moderCompleted = $false\n" +
    "$__moderCode = 1\n" +
    "try {\n" +
    "& {\n" +
    command +
    "\n}\n" +
    "$__moderOk = $?\n" +
    "$__moderCode = if ($LASTEXITCODE -ne $null) { $LASTEXITCODE } elseif ($__moderOk) { 0 } else { 1 }\n" +
    "$__moderCompleted = $true\n" +
    "} finally {\n" +
    "if (-not $__moderCompleted) { $__moderCode = 1 }\n" +
    "[System.IO.File]::WriteAllText('" +
    marker +
    "', [string]$__moderCode)\n" +
    "}\n" +
    "exit $__moderCode\n" +
    "}"
  }
}

fn background_shell_kind(spec : @platform.ShellSpec) -> Int {
  let lower = spec.program.to_lower()
  if lower.contains("powershell") || lower.contains("pwsh") {
    1
  } else {
    0
  }
}

pub async fn start_bash_job(
  workspace_root : String,
  artifacts_dir : String,
  job_id : String,
  command : String,
  session_id : String,
  generation : UInt64,
  parent_turn_id : String,
  policy : @permissions.ExecutionPolicy,
  timeout_ms? : Int = 120000,
) -> (BackgroundJob?, String?) {
  let _ = try @fs.mkdir(@platform.to_os_path(artifacts_dir), recursive=true, allow_existing=true) catch {
    _ => ()
  }
  let stem = background_safe_stem(job_id)
  let artifact_path = @platform.path_join(artifacts_dir, stem + ".log")
  let marker_path = @platform.path_join(artifacts_dir, stem + ".exit")
  let _ = try @fs.remove(@platform.to_os_path(artifact_path), allow_missing=true) catch { _ => () }
  let _ = try @fs.remove(@platform.to_os_path(marker_path), allow_missing=true) catch { _ => () }
  let spec = if policy.sandbox == "platform" {
    @platform.resolve_sandbox_shell()
  } else {
    @platform.resolve_shell()
  }
  if policy.sandbox == "platform" {
    let effective_timeout = @platform.effective_timeout_ms(
      timeout_ms,
      policy.max_duration_ms,
    )
    let started_at = @platform.now_ms()
    let (request_opt, request_error) = policy.to_sandbox_request(
      spec.program,
      background_shell_kind(spec),
      command,
      workspace_root,
      artifact_path,
      marker_path,
      effective_timeout,
    )
    let request = match request_opt {
      Some(value) => value
      None => {
        let message : String = match request_error {
          Some(message) => message
          None => "sandbox_unavailable"
        }
        return (None, Some(message))
      }
    }
    match @platform.sandbox_start(request) {
      (Some(process), None) =>
        return (
          Some({
            id: job_id,
            session_id: session_id,
            generation: generation,
            parent_turn_id: parent_turn_id,
            kind: "bash",
            summary: command,
            artifact_path: artifact_path,
            marker_path: marker_path,
            pid: process.pid,
            sandbox_handle: process.handle,
            actor_session_id: "",
            actor_turn_id: "",
            started_at: started_at,
            max_output_bytes: policy.max_output_bytes,
            max_duration_ms: effective_timeout,
            status: "running",
          }),
          None,
        )
      (None, Some(message)) => {
        let _ = try
          @fs.remove(@platform.to_os_path(artifact_path), allow_missing=true)
        catch {
          _ => ()
        }
        return (None, Some(message))
      }
      _ => {
        let _ = try
          @fs.remove(@platform.to_os_path(artifact_path), allow_missing=true)
        catch {
          _ => ()
        }
        return (None, Some("failed to start background shell"))
      }
    }
  }
  let effective_timeout = @platform.effective_timeout_ms(
    timeout_ms,
    policy.max_duration_ms,
  )
  let started_at = @platform.now_ms()
  let args : Array[String] = []
  for arg in spec.args_prefix {
    args.push(arg)
  }
  let lower = spec.program.to_lower()
  let wrapped = if lower.contains("powershell") || lower.contains("pwsh") {
    powershell_background_command(command, marker_path)
  } else {
    posix_background_command(command, marker_path)
  }
  args.push(wrapped)
  let proc_opt : @process.OrphanProcess? = try {
    Some(
      @process.spawn_orphan(
        spec.program,
        args,
        stdin=@process.ProcessInput::Empty,
        stdout=@process.ProcessOutput::ToFile(@platform.to_os_path(artifact_path)),
        stderr=@process.ProcessOutput::AppendFile(@platform.to_os_path(artifact_path)),
        cwd=@platform.to_os_path(workspace_root),
        no_console_window=true,
      ),
    )
  } catch {
    _ => None
  }
  match proc_opt {
    Some(proc) => {
      let pid = proc.pid
      proc.close()
      (
        Some({
          id: job_id,
          session_id: session_id,
          generation: generation,
          parent_turn_id: parent_turn_id,
          kind: "bash",
          summary: command,
          artifact_path: artifact_path,
          marker_path: marker_path,
          pid: pid,
          sandbox_handle: 0,
          actor_session_id: "",
          actor_turn_id: "",
          started_at: started_at,
          max_output_bytes: policy.max_output_bytes,
          max_duration_ms: effective_timeout,
          status: "running",
        }),
        None,
      )
    }
    None => (None, Some("failed to start background shell"))
  }
}

fn parse_exit_code(text : String) -> Int? {
  let trimmed = text.trim().to_owned()
  if trimmed.is_empty() {
    return None
  }
  let chars = trimmed.to_array()
  let mut index = 0
  let mut negative = false
  if chars[0].to_int() == 45 {
    negative = true
    index = 1
  }
  if index >= chars.length() {
    return None
  }
  let mut value = 0
  while index < chars.length() {
    let code = chars[index].to_int()
    if code < 48 || code > 57 {
      return None
    }
    value = value * 10 + (code - 48)
    index = index + 1
  }
  if negative {
    Some(-value)
  } else {
    Some(value)
  }
}

pub async fn job_exit_code(job : BackgroundJob) -> Int? {
  job_exit(job).code
}

pub async fn job_exit(job : BackgroundJob) -> BackgroundExit {
  if job.sandbox_handle > 0 {
    let process : @platform.SandboxProcess = {
      handle: job.sandbox_handle,
      pid: job.pid,
    }
    let status = @platform.sandbox_poll(process)
    if !status.finished {
      return {
        code: None,
        cleanup_error: None,
        timed_out: status.timed_out,
        output_truncated: status.output_truncated,
      }
    }
    let code = match status.exit_code {
      Some(value) => value
      None => 1
    }
    let cleanup_error = @platform.sandbox_cleanup_checked(process)
    return {
      code: Some(code),
      cleanup_error,
      timed_out: status.timed_out,
      output_truncated: status.output_truncated,
    }
  }
  let text_opt : String? = try Some(@fs.read_text(@platform.to_os_path(job.marker_path))) catch {
    _ => None
  }
  match text_opt {
    Some(text) => {
      code: parse_exit_code(text),
      cleanup_error: None,
      timed_out: false,
      output_truncated: false,
    }
    None => {
      code: None,
      cleanup_error: None,
      timed_out: false,
      output_truncated: false,
    }
  }
}
