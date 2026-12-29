fn bytes_size_of_char(ch : Char) -> Int {
  let code = ch.to_int()
  if code <= 0x7F {
    1
  } else if code <= 0x7FF {
    2
  } else if code <= 0xFFFF {
    3
  } else {
    4
  }
}

fn safe_artifact_stem(call_id : String) -> String {
  let builder = StringBuilder()
  let mut count = 0
  for ch in call_id.to_array() {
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
    "artifact"
  } else {
    stem
  }
}

pub async fn truncate_tool_output(
  session_dir : String,
  call_id : String,
  output : String,
) -> TruncatedOutput {
  let lines = output.split("\n").to_array()
  let line_overflow = lines.length() > 2000
  let byte_size = @utf8.encode(output).length()
  let byte_overflow = byte_size > 256 * 1024
  if !line_overflow && !byte_overflow {
    return { text: output, artifact_path: None, truncated: false }
  }
  let builder = StringBuilder()
  let mut used_bytes = 0
  let mut line_index = 0
  let mut stopped = false
  while !stopped && line_index < lines.length() && line_index < 2000 {
    let line = lines[line_index].to_owned()
    if line_index > 0 {
      let newline_cost = 1
      if used_bytes + newline_cost > 256 * 1024 {
        stopped = true
        continue
      }
      builder.write_string("\n")
      used_bytes = used_bytes + newline_cost
    }
    let chars = line.to_array()
    let mut char_index = 0
    while !stopped && char_index < chars.length() {
      let char_bytes = bytes_size_of_char(chars[char_index])
      if used_bytes + char_bytes > 256 * 1024 {
        stopped = true
        continue
      }
      builder.write_char(chars[char_index])
      used_bytes = used_bytes + char_bytes
      char_index = char_index + 1
    }
    line_index = line_index + 1
  }
  let artifacts_dir = @platform.path_join(session_dir, "artifacts")
  let _ = try @fs.mkdir(@platform.to_os_path(artifacts_dir), recursive=true, allow_existing=true) catch {
    _ => ()
  }
  let artifact_path = @platform.path_join(
    artifacts_dir,
    safe_artifact_stem(call_id) + ".txt",
  )
  let written = try {
    @fs.write_text(@platform.to_os_path(artifact_path), output)
    true
  } catch {
    _ => false
  }
  let artifact_opt = if written {
    Some(artifact_path)
  } else {
    None
  }
  let truncated_text = if output.is_empty() {
    output
  } else if written {
    builder.to_string() +
    "\n...[output truncated; full output saved to " +
    artifact_path +
    "]"
  } else {
    builder.to_string() + "\n...[output truncated]"
  }
  {
    text: truncated_text,
    artifact_path: artifact_opt,
    truncated: true,
  }
}

async fn attach_truncation(
  ctx : ToolContext,
  result : ToolResult,
) -> ToolResult {
  let truncated = truncate_tool_output(ctx.session_dir, ctx.call_id, result.output)
  {
    ok: result.ok,
    output: truncated.text,
    error_code: result.error_code,
    error_message: result.error_message,
    artifact_path: truncated.artifact_path,
    truncated: result.truncated || truncated.truncated,
  }
}

fn resolve_input_path(ctx : ToolContext, raw : String) -> String? {
  if @platform.is_windows_namespaced_path(raw) ||
    @platform.is_windows_namespaced_path(ctx.workspace_root) {
    return None
  }
  let abs = @platform.resolve_workspace_path(ctx.workspace_root, raw)
  if !@platform.is_within_workspace(ctx.workspace_root, abs) {
    None
  } else {
    Some(abs)
  }
}

fn string_input(obj : Map[String, Json], key : String) -> String? {
  json_string_field(obj, key)
}

async fn read_file_impl(ctx : ToolContext, obj : Map[String, Json]) -> ToolResult {
  let raw = match string_input(obj, "path") {
    Some(value) => value
    None => return ToolResult::failure("invalid_params", "path is required")
  }
  let abs = match resolve_input_path(ctx, raw) {
    Some(value) => value
    None => return ToolResult::failure("path_outside_workspace", raw)
  }
  let content = try @fs.read_text(@platform.to_os_path(abs)) catch {
    _ => return ToolResult::failure("file_not_found", "unable to read " + raw)
  }
  let offset = match json_int_field(obj, "offset") {
    Some(value) if value > 0 => value
    _ => 0
  }
  let limit = match json_int_field(obj, "limit") {
    Some(value) if value > 0 => value
    _ => 400
  }
  let lines = content.split("\n").to_array()
  let builder = StringBuilder()
  let mut index = offset
  let end = if offset + limit < lines.length() {
    offset + limit
  } else {
    lines.length()
  }
  let mut first = true
  while index < end {
    if !first {
      builder.write_string("\n")
    }
    builder.write_string(lines[index].to_owned())
    first = false
    index = index + 1
  }
  ToolResult::success(builder.to_string())
}

async fn write_file_impl(ctx : ToolContext, obj : Map[String, Json]) -> ToolResult {
  let raw = match string_input(obj, "path") {
    Some(value) => value
    None => return ToolResult::failure("invalid_params", "path is required")
  }
  let content = match string_input(obj, "content") {
    Some(value) => value
    None => return ToolResult::failure("invalid_params", "content is required")
  }
  let abs = match resolve_input_path(ctx, raw) {
    Some(value) => value
    None => return ToolResult::failure("path_outside_workspace", raw)
  }
  snapshot_file(ctx, abs)
  let ok = try {
    let parent = @platform.parent_dir(abs)
    @fs.mkdir(@platform.to_os_path(parent), recursive=true, allow_existing=true)
    @fs.write_text(@platform.to_os_path(abs), content)
    true
  } catch {
    _ => false
  }
  if ok {
    ToolResult::success("wrote " + content.length().to_string() + " chars to " + raw)
  } else {
    ToolResult::failure("write_failed", "unable to write " + raw)
  }
}

async fn edit_file_impl(ctx : ToolContext, obj : Map[String, Json]) -> ToolResult {
  let raw = match string_input(obj, "path") {
    Some(value) => value
    None => return ToolResult::failure("invalid_params", "path is required")
  }
  let old_text = match string_input(obj, "oldText") {
    Some(value) => value
    None => return ToolResult::failure("invalid_params", "oldText is required")
  }
  let new_text = match string_input(obj, "newText") {
    Some(value) => value
    None => return ToolResult::failure("invalid_params", "newText is required")
  }
  if old_text.is_empty() {
    return ToolResult::failure("invalid_params", "oldText must not be empty")
  }
  let replace_all = match json_bool_field(obj, "replaceAll") {
    Some(value) => value
    None => false
  }
  let abs = match resolve_input_path(ctx, raw) {
    Some(value) => value
    None => return ToolResult::failure("path_outside_workspace", raw)
  }
  let content = try @fs.read_text(@platform.to_os_path(abs)) catch {
    _ => return ToolResult::failure("file_not_found", "unable to read " + raw)
  }
  let first_index = match content.find(old_text.to_string_view()) {
    Some(value) => value
    None => return ToolResult::failure("edit_not_found", "oldText not found in " + raw)
  }
  if !replace_all {
    let after_first = content[first_index + old_text.length():].to_owned()
    if after_first.contains(old_text.to_string_view()) {
      return ToolResult::failure(
        "edit_ambiguous",
        "oldText appears multiple times; provide replaceAll=true or a longer unique snippet",
      )
    }
  }
  let updated = if replace_all {
    content.replace_all(old=old_text.to_string_view(), new=new_text.to_string_view())
  } else {
    content[:first_index].to_owned() +
    new_text +
    content[first_index + old_text.length():].to_owned()
  }
  snapshot_file(ctx, abs)
  let ok = try {
    let parent = @platform.parent_dir(abs)
    @fs.mkdir(@platform.to_os_path(parent), recursive=true, allow_existing=true)
    @fs.write_text(@platform.to_os_path(abs), updated)
    true
  } catch {
    _ => false
  }
  if ok {
    ToolResult::success("edited " + raw)
  } else {
    ToolResult::failure("write_failed", "unable to write " + raw)
  }
}

async fn list_dir_recursive(
  dir : String,
  rel_base : String,
  depth : Int,
  max_depth : Int,
  out : Array[String],
) -> Unit {
  let entries = try @fs.readdir(@platform.to_os_path(dir), sort=true) catch { _ => [] }
  for entry in entries {
    let child = @platform.path_join(dir, entry)
    let kind = try @fs.kind(@platform.to_os_path(child)) catch { _ => @fs.FileKind::Unknown }
    let rel = if rel_base.is_empty() {
      entry
    } else {
      rel_base + "/" + entry
    }
    match kind {
      @fs.FileKind::Directory => {
        out.push(rel + "/")
        if depth + 1 < max_depth {
          list_dir_recursive(child, rel, depth + 1, max_depth, out)
        }
      }
      _ => out.push(rel)
    }
  }
}

async fn list_dir_impl(ctx : ToolContext, obj : Map[String, Json]) -> ToolResult {
  let raw = match string_input(obj, "path") {
    Some(value) => value
    None => "."
  }
  let abs = match resolve_input_path(ctx, raw) {
    Some(value) => value
    None => return ToolResult::failure("path_outside_workspace", raw)
  }
  let recursive = match json_bool_field(obj, "recursive") {
    Some(value) => value
    None => false
  }
  let max_depth = match json_int_field(obj, "maxDepth") {
    Some(value) if value > 0 => value
    _ => if recursive { 8 } else { 1 }
  }
  let out : Array[String] = []
  if recursive {
    list_dir_recursive(abs, "", 0, max_depth, out)
  } else {
    let entries = try @fs.readdir(@platform.to_os_path(abs), sort=true) catch {
      _ => return ToolResult::failure("read_failed", "unable to list " + raw)
    }
    for entry in entries {
      let child = @platform.path_join(abs, entry)
      let kind = try @fs.kind(@platform.to_os_path(child)) catch { _ => @fs.FileKind::Unknown }
      match kind {
        @fs.FileKind::Directory => out.push(entry + "/")
        _ => out.push(entry)
      }
    }
  }
  let builder = StringBuilder()
  let mut index = 0
  while index < out.length() {
    if index > 0 {
      builder.write_string("\n")
    }
    builder.write_string(out[index])
    index = index + 1
  }
  ToolResult::success(builder.to_string())
}

fn glob_match_chars(
  pattern : Array[Char],
  pi : Int,
  text : Array[Char],
  si : Int,
) -> Bool {
  if pi >= pattern.length() {
    return si >= text.length()
  }
  let ch = pattern[pi]
  if ch == '*' {
    let double_star = pi + 1 < pattern.length() && pattern[pi + 1] == '*'
    let next_pi = if double_star { pi + 2 } else { pi + 1 }
    if double_star {
      if glob_match_chars(pattern, next_pi, text, si) {
        return true
      }
      if next_pi < pattern.length() && pattern[next_pi] == '/' {
        if glob_match_chars(pattern, next_pi + 1, text, si) {
          return true
        }
      }
      if si < text.length() {
        return glob_match_chars(pattern, pi, text, si + 1)
      }
      return false
    } else {
      if glob_match_chars(pattern, next_pi, text, si) {
        return true
      }
      if si < text.length() && text[si] != '/' {
        return glob_match_chars(pattern, pi, text, si + 1)
      }
      return false
    }
  }
  if si >= text.length() {
    return false
  }
  if ch == '?' {
    return text[si] != '/' && glob_match_chars(pattern, pi + 1, text, si + 1)
  }
  ch == text[si] && glob_match_chars(pattern, pi + 1, text, si + 1)
}

pub fn glob_match(pattern : String, text : String) -> Bool {
  glob_match_chars(pattern.to_array(), 0, text.to_array(), 0)
}

async fn walk_files(
  dir : String,
  rel_base : String,
  depth : Int,
  out : Array[String],
) -> Unit {
  if depth > 16 || out.length() >= 1000 {
    return
  }
  let entries = try @fs.readdir(@platform.to_os_path(dir), sort=true) catch { _ => [] }
  for entry in entries {
    if entry == ".git" || entry == "node_modules" {
      continue
    }
    let child = @platform.path_join(dir, entry)
    let kind = try @fs.kind(@platform.to_os_path(child)) catch { _ => @fs.FileKind::Unknown }
    let rel = if rel_base.is_empty() {
      entry
    } else {
      rel_base + "/" + entry
    }
    match kind {
      @fs.FileKind::Directory => walk_files(child, rel, depth + 1, out)
      @fs.FileKind::Regular => out.push(rel)
      _ => ()
    }
  }
}

async fn glob_impl(ctx : ToolContext, obj : Map[String, Json]) -> ToolResult {
  let pattern = match string_input(obj, "pattern") {
    Some(value) => value
    None => return ToolResult::failure("invalid_params", "pattern is required")
  }
  let raw = match string_input(obj, "path") {
    Some(value) => value
    None => "."
  }
  let abs = match resolve_input_path(ctx, raw) {
    Some(value) => value
    None => return ToolResult::failure("path_outside_workspace", raw)
  }
  let files : Array[String] = []
  walk_files(abs, "", 0, files)
  let matches : Array[String] = []
  for file in files {
    let candidates = [
      file,
      @platform.base_name(file),
    ]
    let mut matched = false
    for candidate in candidates {
      if !matched && glob_match(pattern, candidate) {
        matched = true
      }
    }
    if matched {
      let rel_base = @platform.relative_to_workspace(ctx.workspace_root, abs)
      if rel_base == "." {
        matches.push(file)
      } else {
        matches.push(rel_base + "/" + file)
      }
    }
  }
  let builder = StringBuilder()
  let mut index = 0
  while index < matches.length() {
    if index > 0 {
      builder.write_string("\n")
    }
    builder.write_string(matches[index])
    index = index + 1
  }
  ToolResult::success(builder.to_string())
}

async fn grep_impl(ctx : ToolContext, obj : Map[String, Json]) -> ToolResult {
  let pattern = match string_input(obj, "pattern") {
    Some(value) => value
    None => return ToolResult::failure("invalid_params", "pattern is required")
  }
  if pattern.is_empty() {
    return ToolResult::failure("invalid_params", "pattern must not be empty")
  }
  let raw = match string_input(obj, "path") {
    Some(value) => value
    None => "."
  }
  let abs = match resolve_input_path(ctx, raw) {
    Some(value) => value
    None => return ToolResult::failure("path_outside_workspace", raw)
  }
  let ignore_case = match json_bool_field(obj, "ignoreCase") {
    Some(value) => value
    None => false
  }
  let max_results = match json_int_field(obj, "maxResults") {
    Some(value) if value > 0 => value
    _ => 100
  }
  let needle = if ignore_case { pattern.to_lower() } else { pattern }
  let files : Array[String] = []
  let is_dir = try {
    @fs.kind(@platform.to_os_path(abs)) == @fs.FileKind::Directory
  } catch {
    _ => false
  }
  if is_dir {
    walk_files(abs, "", 0, files)
  } else {
    files.push("")
  }
  let workspace_rel = @platform.relative_to_workspace(ctx.workspace_root, abs)
  let results : Array[String] = []
  let mut file_index = 0
  while file_index < files.length() && results.length() < max_results {
    let file_path = if is_dir {
      @platform.path_join(abs, files[file_index])
    } else {
      abs
    }
    let display = if is_dir {
      if workspace_rel == "." {
        files[file_index]
      } else {
        workspace_rel + "/" + files[file_index]
      }
    } else {
      workspace_rel
    }
    let size = try @fs.file_size(@platform.to_os_path(file_path)) catch { _ => 0L }
    if size <= 1024L * 1024L {
      let content = try @fs.read_text(@platform.to_os_path(file_path)) catch { _ => "" }
      let lines = content.split("\n").to_array()
      let mut line_no = 1
      for line_view in lines {
        if results.length() >= max_results {
          break
        }
        let line = line_view.to_owned()
        let haystack = if ignore_case { line.to_lower() } else { line }
        if haystack.contains(needle) {
          results.push(display + ":" + line_no.to_string() + ":" + line)
        }
        line_no = line_no + 1
      }
    }
    file_index = file_index + 1
  }
  let builder = StringBuilder()
  let mut index = 0
  while index < results.length() {
    if index > 0 {
      builder.write_string("\n")
    }
    builder.write_string(results[index])
    index = index + 1
  }
  ToolResult::success(builder.to_string())
}

pub fn todo_normalized_text(todos : Json) -> String? {
  match todos {
    Array(items) => {
      let lines : Array[String] = []
      for item in items {
        match item {
          Object(entry) => {
            let content = match json_string_field(entry, "content") {
              Some(value) => value
              None => ""
            }
            let status = match json_string_field(entry, "status") {
              Some(value) => value
              None => ""
            }
            if content.is_empty() || status.is_empty() {
              return None
            }
            lines.push("[" + status + "] " + content)
          }
          _ => return None
        }
      }
      let builder = StringBuilder()
      let mut index = 0
      while index < lines.length() {
        if index > 0 {
          builder.write_string("\n")
        }
        builder.write_string(lines[index])
        index = index + 1
      }
      Some(builder.to_string())
    }
    _ => None
  }
}

fn todo_write_impl(_ctx : ToolContext, obj : Map[String, Json]) -> ToolResult {
  match obj.get("todos") {
    Some(value) =>
      match todo_normalized_text(value) {
        Some(text) => ToolResult::success(text)
        None => ToolResult::failure("invalid_params", "todos entries require content and valid status")
      }
    None => ToolResult::failure("invalid_params", "todos is required")
  }
}

async fn run_shell_cancellable(
  program : String,
  args : Array[String],
  cwd : String,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> (@process.ProcessResult?, Bool, Bool) {
  let mut result : @process.ProcessResult? = None
  let mut cancelled = false
  let mut timed_out = false
  let start = @env.now()
  let _ = @async.handle_cancellation(async fn() {
    @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, async fn() {
        while true {
          if is_cancelled() {
            cancelled = true
            group.return_immediately()
            break
          }
          if timeout_ms > 0 && @env.now() - start >= timeout_ms.to_uint64() {
            timed_out = true
            group.return_immediately()
            break
          }
          @async.sleep(15)
        }
      })
      result = Some(
        @process.run(
          program,
          args,
          cwd=@platform.to_os_path(cwd),
          stdin=@process.ProcessInput::Empty,
          stdout=@process.ProcessOutput::Collect,
          stderr=@process.ProcessOutput::Collect,
          cancel_handler=@process.hard_cancel(),
          accepted_exit_code=fn(_code) { true },
        ),
      )
    })
  })
  (result, cancelled, timed_out)
}

fn shell_spec_kind(spec : @platform.ShellSpec) -> Int {
  let lower = spec.program.to_lower()
  if lower.contains("powershell") || lower.contains("pwsh") {
    1
  } else {
    0
  }
}

fn shell_failure_with_output(
  code : String,
  message : String,
  output : String,
  truncated : Bool,
) -> ToolResult {
  {
    ok: false,
    output,
    error_code: Some(code),
    error_message: Some(message),
    artifact_path: None,
    truncated,
  }
}

fn sandbox_tool_error_code(message : String) -> String {
  if message.has_prefix("sandbox_unavailable: ") {
    "sandbox_unavailable"
  } else if message.has_prefix("sandbox_policy_unsupported: ") {
    "sandbox_policy_unsupported"
  } else {
    "sandbox_failed"
  }
}

async fn shell_impl_sandbox(
  ctx : ToolContext,
  command : String,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> ToolResult {
  let spec = @platform.resolve_sandbox_shell()
  let artifacts_dir = @platform.path_join(ctx.session_dir, "artifacts")
  let _ = try {
    @fs.mkdir(@platform.to_os_path(artifacts_dir), recursive=true, allow_existing=true)
  } catch {
    _ => ()
  }
  let output_path = @platform.path_join(
    artifacts_dir,
    "sandbox-" + safe_artifact_stem(ctx.call_id) + "-" + @env.now().to_string() + ".log",
  )
  defer {
    let _ = try
      @fs.remove(@platform.to_os_path(output_path), allow_missing=true)
    catch {
      _ => ()
    }
  }
  let (request_opt, request_error) = ctx.execution_policy.to_sandbox_request(
    spec.program,
    shell_spec_kind(spec),
    command,
    ctx.workspace_root,
    output_path,
    "",
    timeout_ms,
  )
  let request = match request_opt {
    Some(value) => value
    None => {
      let message = match request_error {
        Some(message) => message
        None => "sandbox_unavailable"
      }
      return ToolResult::failure(
        sandbox_tool_error_code(message),
        message,
      )
    }
  }
  let result = @platform.sandbox_run_foreground(request, is_cancelled)
  match result.start_error {
    Some(message) =>
      return ToolResult::failure(sandbox_tool_error_code(message), message)
    None => ()
  }
  match result.cleanup_error {
    Some(message) =>
      return shell_failure_with_output(
        "sandbox_cleanup_failed",
        message,
        result.output,
        false,
      )
    None => ()
  }
  if result.cancelled {
    return shell_failure_with_output(
      "cancelled",
      "shell command cancelled",
      result.output,
      false,
    )
  }
  if result.timed_out {
    return shell_failure_with_output(
      "timeout",
      "shell command timed out",
      result.output,
      false,
    )
  }
  if result.process_limit_exceeded {
    return shell_failure_with_output(
      "process_limit",
      "shell command exceeded the process limit",
      result.output,
      false,
    )
  }
  if result.output_truncated {
    return shell_failure_with_output(
      "output_limit",
      "shell output exceeded the configured limit",
      result.output,
      true,
    )
  }
  if result.exit_code != 0 {
    return shell_failure_with_output(
      "exit_nonzero",
      "command exited with code " + result.exit_code.to_string(),
      result.output,
      false,
    )
  }
  ToolResult::success(result.output)
}

async fn shell_impl(
  ctx : ToolContext,
  obj : Map[String, Json],
  is_cancelled : () -> Bool,
) -> ToolResult {
  let command = match string_input(obj, "command") {
    Some(value) => value
    None => return ToolResult::failure("invalid_params", "command is required")
  }
  if command.trim().is_empty() {
    return ToolResult::failure("invalid_params", "command must not be empty")
  }
  let timeout_ms = match json_int_field(obj, "timeoutMs") {
    Some(value) if value > 0 => value
    _ => 120000
  }
  if is_cancelled() {
    return ToolResult::failure("cancelled", "turn cancelled")
  }
  if ctx.execution_policy.sandbox == "platform" {
    return shell_impl_sandbox(ctx, command, timeout_ms, is_cancelled)
  }
  let spec = @platform.resolve_shell()
  let args : Array[String] = []
  for arg in spec.args_prefix {
    args.push(arg)
  }
  args.push(command)
  let (result, cancelled, timed_out) = try {
    run_shell_cancellable(
      spec.program,
      args,
      ctx.workspace_root,
      timeout_ms,
      is_cancelled,
    )
  } catch {
    _ => return ToolResult::failure("shell_failed", "failed to start shell")
  }
  if cancelled {
    return ToolResult::failure("cancelled", "shell command cancelled")
  }
  if timed_out {
    return ToolResult::failure("timeout", "shell command timed out")
  }
  match result {
    Some(process_result) => {
      let stdout = try process_result.stdout_text() catch { _ => "" }
      let stderr = try process_result.stderr_text() catch { _ => "" }
      let output = if stderr.is_empty() {
        stdout
      } else if stdout.is_empty() {
        stderr
      } else {
        stdout + "\n" + stderr
      }
      if process_result.exit_code == 0 {
        ToolResult::success(output)
      } else {
        {
          ok: false,
          output: output,
          error_code: Some("exit_nonzero"),
          error_message: Some("command exited with code " + process_result.exit_code.to_string()),
          artifact_path: None,
          truncated: false,
        }
      }
    }
    None => ToolResult::failure("shell_failed", "shell command did not return a result")
  }
}

async fn skill_impl(ctx : ToolContext, obj : Map[String, Json]) -> ToolResult {
  let name = match string_input(obj, "skill") {
    Some(value) => value
    None => return ToolResult::failure("invalid_params", "skill is required")
  }
  if name.trim().is_empty() {
    return ToolResult::failure("invalid_params", "skill must not be empty")
  }
  let catalog = @skills.SkillCatalog::discover(ctx.workspace_root, ctx.skills_dirs)
  match @skills.render_skill(catalog, name) {
    Some(text) => ToolResult::success(text)
    None => ToolResult::failure("skill_not_found", "unknown skill: " + name)
  }
}

async fn fetch_url_impl(ctx : ToolContext, obj : Map[String, Json]) -> ToolResult {
  let url = match string_input(obj, "url") {
    Some(value) => value
    None => return ToolResult::failure("invalid_params", "url is required")
  }
  if !url.has_prefix("http://") && !url.has_prefix("https://") {
    return ToolResult::failure("invalid_params", "url must use http or https")
  }
  let max_chars = match json_int_field(obj, "maxChars") {
    Some(value) if value > 0 => value
    _ => 65536
  }
  let now = @env.now()
  let deadline = now + 30000
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  headers.set(
    @http.CaseInsensitiveString("User-Agent"),
    @platform.user_agent(),
  )
  let (header, body) = try @async.with_timeout(30000, async fn() {
    @http.get(url, headers=headers)
  }) catch {
    _ => return ToolResult::failure("fetch_failed", "unable to fetch " + url)
  }
  let _ = deadline
  let status = header.code
  let text = try body.text() catch { _ => "" }
  if status < 200 || status >= 300 {
    return {
      ok: false,
      output: text,
      error_code: Some("http_error"),
      error_message: Some("HTTP " + status.to_string()),
      artifact_path: None,
      truncated: false,
    }
  }
  let chars = text.to_array()
  let bounded = if chars.length() > max_chars {
    let builder = StringBuilder()
    let mut index = 0
    while index < max_chars {
      builder.write_char(chars[index])
      index = index + 1
    }
    builder.to_string()
  } else {
    text
  }
  let _ = ctx
  ToolResult::success(bounded)
}

pub async fn execute_builtin(
  ctx : ToolContext,
  name : String,
  input : Json,
  is_cancelled : () -> Bool,
) -> ToolResult {
  match find_builtin_definition(name) {
    None => ToolResult::failure("unsupported_tool", "unknown builtin tool " + name)
    Some(definition) => {
      match validate_tool_input(definition.input_schema, input) {
        Some(error) => return ToolResult::failure("invalid_params", error)
        None => ()
      }
      let empty : Map[String, Json] = Map([])
      let obj = match input {
        Object(map) => map
        _ => empty
      }
      let raw_result = if name == "read_file" {
        read_file_impl(ctx, obj)
      } else if name == "write_file" {
        write_file_impl(ctx, obj)
      } else if name == "edit_file" {
        edit_file_impl(ctx, obj)
      } else if name == "list_dir" {
        list_dir_impl(ctx, obj)
      } else if name == "glob" {
        glob_impl(ctx, obj)
      } else if name == "grep" {
        grep_impl(ctx, obj)
      } else if name == "shell" {
        shell_impl(ctx, obj, is_cancelled)
      } else if name == "todo_write" {
        todo_write_impl(ctx, obj)
      } else if name == "fetch_url" {
        fetch_url_impl(ctx, obj)
      } else if name == "Skill" {
        skill_impl(ctx, obj)
      } else {
        ToolResult::failure("unsupported_tool", "unknown builtin tool " + name)
      }
      attach_truncation(ctx, raw_result)
    }
  }
}
