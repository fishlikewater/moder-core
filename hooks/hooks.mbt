fn json_string_field(map : Map[String, Json], key : String) -> String? {
  match map.get(key) {
    Some(String(value)) => Some(value)
    _ => None
  }
}

fn json_int_field(map : Map[String, Json], key : String) -> Int? {
  match map.get(key) {
    Some(Number(value, ..)) => Some(value.to_int64().to_int())
    _ => None
  }
}

fn json_bool_field(map : Map[String, Json], key : String) -> Bool? {
  match map.get(key) {
    Some(True) => Some(true)
    Some(False) => Some(false)
    _ => None
  }
}

fn parse_string_array(value : Json) -> Array[String] {
  let items : Array[String] = []
  match value {
    Array(values) => {
      for item in values {
        match item {
          String(text) => items.push(text)
          _ => ()
        }
      }
    }
    _ => ()
  }
  items
}

fn parse_hook_spec(
  value : Json,
  inherited_matcher : String,
  default_timeout_ms : Int,
) -> HookCommand? {
  match value {
    String(command) =>
      if command.trim().is_empty() {
        None
      } else {
        Some({
          command: command,
          args: [],
          kind: "command",
          timeout_ms: default_timeout_ms,
          matcher: inherited_matcher,
          enabled: true,
          on_error: "allow",
        })
      }
    Object(obj) => {
      let kind = match json_string_field(obj, "type") {
        Some(value) => value
        None => "command"
      }
      if kind != "command" && kind != "process" {
        return None
      }
      let command = match json_string_field(obj, "command") {
        Some(value) =>
          if value.trim().is_empty() {
            return None
          } else {
            value
          }
        None => return None
      }
      let enabled = match json_bool_field(obj, "enabled") {
        Some(value) => value
        None => true
      }
      if !enabled {
        return None
      }
      let matcher = match json_string_field(obj, "matcher") {
        Some(value) => value
        None => inherited_matcher
      }
      let mut timeout_ms = default_timeout_ms
      match json_int_field(obj, "timeoutMs") {
        Some(value) if value > 0 => timeout_ms = value
        _ => ()
      }
      if kind == "command" {
        match json_int_field(obj, "timeout") {
          Some(value) if value > 0 => timeout_ms = value * 1000
          _ => ()
        }
      }
      let args = match obj.get("args") {
        Some(value) =>
          if kind == "process" || kind == "command" {
            parse_string_array(value)
          } else {
            []
          }
        None => []
      }
      let on_error = match json_string_field(obj, "onError") {
        Some("deny") => "deny"
        _ => "allow"
      }
      Some({
        command: command,
        args: args,
        kind: kind,
        timeout_ms: timeout_ms,
        matcher: matcher,
        enabled: true,
        on_error: on_error,
      })
    }
    _ => None
  }
}

fn parse_event_commands(
  event_value : Json,
  default_timeout_ms : Int,
) -> Array[HookCommand] {
  let commands : Array[HookCommand] = []
  match event_value {
    Array(items) => {
      for item in items {
        match item {
          Object(obj) =>
            match obj.get("hooks") {
              Some(Array(group_hooks)) => {
                let matcher = match json_string_field(obj, "matcher") {
                  Some(value) => value
                  None => ""
                }
                for hook_item in group_hooks {
                  match parse_hook_spec(hook_item, matcher, default_timeout_ms) {
                    Some(command) => commands.push(command)
                    None => ()
                  }
                }
              }
              _ =>
                match parse_hook_spec(item, "", default_timeout_ms) {
                  Some(command) => commands.push(command)
                  None => ()
                }
            }
          _ =>
            match parse_hook_spec(item, "", default_timeout_ms) {
              Some(command) => commands.push(command)
              None => ()
            }
        }
      }
    }
    _ => ()
  }
  commands
}

fn parse_hook_config_doc(doc : Json) -> HookConfig {
  let root_map = match doc {
    Object(map) => map
    _ => return HookConfig::empty()
  }
  let container = match root_map.get("hooks") {
    Some(Object(hooks_map)) => hooks_map
    _ => root_map
  }
  let enabled = match json_bool_field(container, "enabled") {
    Some(value) => value
    None => true
  }
  if !enabled {
    return HookConfig::empty()
  }
  let default_timeout_ms = match json_int_field(container, "timeoutMs") {
    Some(value) if value > 0 => value
    _ => 60000
  }
  let total_timeout_ms = match json_int_field(container, "totalTimeoutMs") {
    Some(value) if value > 0 => value
    _ => 300000
  }
  let events_map = match container.get("events") {
    Some(Object(events)) => events
    Some(_) => return HookConfig::empty()
    None => container
  }
  let events : Map[String, Array[HookCommand]] = Map([])
  let event_names = [
    "SessionStart",
    "SessionEnd",
    "UserPromptSubmit",
    "TurnStart",
    "TurnEnd",
    "PreToolUse",
    "PostToolUse",
    "PostToolUseFailure",
    "SubagentStart",
    "SubagentEnd",
    "BackgroundStart",
    "BackgroundEnd",
    "CompactionStart",
    "CompactionEnd",
    "ProviderError",
    "Stop",
  ]
  for event_name in event_names {
    match events_map.get(event_name) {
      Some(value) => {
        let commands = parse_event_commands(value, default_timeout_ms)
        if commands.length() > 0 {
          events.set(event_name, commands)
        }
      }
      None => ()
    }
  }
  {
    enabled: true,
    default_timeout_ms: default_timeout_ms,
    total_timeout_ms: total_timeout_ms,
    events: events,
  }
}

pub async fn HookRunner::load(
  root : String,
  hooks_file : String,
  trusted : Bool,
) -> HookRunner {
  let normalized_root = @platform.normalize_path(root)
  if !trusted {
    return {
      root: normalized_root,
      config: HookConfig::empty(),
      trusted: false,
    }
  }
  let path = @platform.resolve_workspace_path(normalized_root, hooks_file)
  if !@platform.is_within_workspace(normalized_root, path) {
    return {
      root: normalized_root,
      config: HookConfig::empty(),
      trusted: false,
    }
  }
  let exists = try @fs.exists(@platform.to_os_path(path)) catch { _ => false }
  if !exists {
    return {
      root: normalized_root,
      config: HookConfig::default_config(),
      trusted: true,
    }
  }
  let text = try @fs.read_text(@platform.to_os_path(path)) catch {
    _ =>
      return {
        root: normalized_root,
        config: HookConfig::empty(),
        trusted: true,
      }
  }
  let doc = try @json.parse(text) catch { _ => Json::null() }
  {
    root: normalized_root,
    config: parse_hook_config_doc(doc),
    trusted: true,
  }
}

pub fn HookRunner::is_active(self : HookRunner) -> Bool {
  self.trusted && self.config.enabled && self.config.events.length() > 0
}

pub fn matcher_matches(value : String, matcher : String) -> Bool {
  let trimmed = matcher.trim().to_owned()
  if trimmed.is_empty() || trimmed == "*" {
    return true
  }
  for part in trimmed.split("|") {
    let pattern = part.trim().to_owned()
    if pattern.is_empty() {
      continue
    }
    if pattern == "*" {
      return true
    }
    if pattern.has_suffix("*") {
      let prefix = pattern[:pattern.length() - 1].to_owned()
      if value.has_prefix(prefix) {
        return true
      }
    } else if value == pattern {
      return true
    }
  }
  false
}

async fn terminate_hook_pid(pid : Int32) -> Unit {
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
    let script = "kill_tree() { for c in $(ps -A -o pid= -o ppid= 2>/dev/null | awk -v p=\"$1\" '$2 == p { print $1 }'); do kill_tree \"$c\"; done; kill -9 \"$1\" 2>/dev/null; }; kill_tree " +
      pid_text
    try {
      let _ = @process.run(
        "sh",
        ["-c", script],
        stdout=@process.ProcessOutput::Discard,
        stderr=@process.ProcessOutput::Discard,
        accepted_exit_code=fn(_code) { true },
      )
    } catch {
      _ => ()
    }
  }
}

priv struct HookExec {
  exit_code : Int
  stdout : String
  stderr : String
  timed_out : Bool
  cancelled : Bool
  spawn_failed : Bool
}

async fn execute_hook_command(
  command : HookCommand,
  root : String,
  stdin_text : String,
  timeout_ms : Int,
  is_cancelled : () -> Bool,
) -> HookExec {
  let program : String = if command.kind == "process" {
    @platform.to_os_path(command.command)
  } else {
    let spec = @platform.resolve_shell()
    spec.program
  }
  let args : Array[String] = []
  if command.kind == "process" {
    for arg in command.args {
      args.push(arg)
    }
  } else {
    let spec = @platform.resolve_shell()
    for arg in spec.args_prefix {
      args.push(arg)
    }
    let lower = spec.program.to_lower()
    if lower.contains("powershell") || lower.contains("pwsh") {
      args.push(command.command + "\nexit $LASTEXITCODE")
    } else {
      args.push(command.command)
    }
  }
  let child = try @process.spawn_orphan(
    program,
    args,
    stdin=@process.ProcessInput::FeedFromParent,
    stdout=@process.ProcessOutput::Collect,
    stderr=@process.ProcessOutput::Collect,
    cwd=@platform.to_os_path(root),
    no_console_window=true,
  ) catch {
    _ =>
      return {
        exit_code: -1,
        stdout: "",
        stderr: "failed to spawn hook command",
        timed_out: false,
        cancelled: false,
        spawn_failed: true,
      }
  }
  let pid = child.pid
  let mut exit_code = -1
  let mut stdout_text = ""
  let mut stderr_text = ""
  let mut timed_out = false
  let mut cancelled = false
  let mut finished = false
  let start = @env.now()
  let _ = @async.handle_cancellation(async fn() {
    @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, async fn() {
        try {
          child.stdin.text.write(stdin_text + "\n")
        } catch {
          _ => ()
        }
        child.stdin.close()
      })
      group.spawn_bg(no_wait=true, async fn() {
        stdout_text = try child.stdout.text.read_all() catch { _ => "" }
      })
      group.spawn_bg(no_wait=true, async fn() {
        stderr_text = try child.stderr.text.read_all() catch { _ => "" }
      })
      group.spawn_bg(no_wait=true, async fn() {
        while !finished {
          if @async.is_being_cancelled() || is_cancelled() {
            cancelled = true
            finished = true
            terminate_hook_pid(pid)
            group.return_immediately()
            break
          }
          if timeout_ms > 0 && @env.now() - start >= timeout_ms.to_uint64() {
            timed_out = true
            finished = true
            terminate_hook_pid(pid)
            group.return_immediately()
            break
          }
          @async.sleep(10)
        }
      })
      exit_code = try child.wait() catch { _ => -1 }
      finished = true
    })
  })
  child.stdin.close()
  child.stdout.close()
  child.stderr.close()
  child.close()
  {
    exit_code: exit_code,
    stdout: stdout_text,
    stderr: stderr_text,
    timed_out: timed_out,
    cancelled: cancelled,
    spawn_failed: false,
  }
}

priv struct ParsedHookOutput {
  parsed_json : Bool
  blocked : Bool
  reason : String
  contexts : Array[String]
}

fn parse_output_doc(text : String) -> Json? {
  let trimmed = text.trim().to_owned()
  if trimmed.is_empty() {
    return None
  }
  let parsed : Json? = try Some(@json.parse(trimmed)) catch { _ => None }
  parsed
}

fn parse_hook_output(text : String, event_name : String) -> ParsedHookOutput {
  let contexts : Array[String] = []
  match parse_output_doc(text) {
    Some(Object(map)) => {
      let mut blocked = false
      let mut reason = ""
      match json_string_field(map, "decision") {
        Some("block") => {
          blocked = true
          reason = match json_string_field(map, "reason") {
            Some(value) =>
              if value.trim().is_empty() {
                ""
              } else {
                value.trim().to_owned()
              }
            None => ""
          }
          if reason.is_empty() {
            match json_string_field(map, "stopReason") {
              Some(value) => reason = value.trim().to_owned()
              None => ()
            }
          }
          if reason.is_empty() {
            match json_string_field(map, "systemMessage") {
              Some(value) => reason = value.trim().to_owned()
              None => ()
            }
          }
        }
        _ => ()
      }
      if event_name != "Stop" {
        match json_bool_field(map, "continue") {
          Some(false) => {
            blocked = true
            if reason.is_empty() {
              reason = match json_string_field(map, "reason") {
                Some(value) => value.trim().to_owned()
                None => ""
              }
            }
          }
          _ => ()
        }
      }
      match json_string_field(map, "additionalContext") {
        Some(value) =>
          if !value.trim().is_empty() {
            contexts.push(value.trim().to_owned())
          }
        None => ()
      }
      match json_string_field(map, "additional_context") {
        Some(value) =>
          if !value.trim().is_empty() {
            contexts.push(value.trim().to_owned())
          }
        None => ()
      }
      match map.get("hookSpecificOutput") {
        Some(Object(specific)) => {
          let event_matches = match json_string_field(specific, "hookEventName") {
            Some(value) => value == event_name
            None => true
          }
          if event_matches {
            match json_string_field(specific, "additionalContext") {
              Some(value) =>
                if !value.trim().is_empty() {
                  contexts.push(value.trim().to_owned())
                }
              None => ()
            }
            match json_string_field(specific, "additional_context") {
              Some(value) =>
                if !value.trim().is_empty() {
                  contexts.push(value.trim().to_owned())
                }
              None => ()
            }
            if event_name == "PreToolUse" {
              match json_string_field(specific, "permissionDecision") {
                Some("deny") => {
                  blocked = true
                  if reason.is_empty() {
                    reason = match json_string_field(
                      specific,
                      "permissionDecisionReason",
                    ) {
                      Some(value) => value.trim().to_owned()
                      None => ""
                    }
                  }
                }
                _ => ()
              }
            }
          }
        }
        _ => ()
      }
      {
        parsed_json: true,
        blocked: blocked,
        reason: reason,
        contexts: contexts,
      }
    }
    _ => {
      parsed_json: false,
      blocked: false,
      reason: "",
      contexts: contexts,
    }
  }
}

fn trimmed_or_fallback(stdout : String, stderr : String, fallback : String) -> String {
  let out = stdout.trim()
  if !out.is_empty() {
    return out.to_owned()
  }
  let err = stderr.trim()
  if !err.is_empty() {
    return err.to_owned()
  }
  fallback
}

pub async fn HookRunner::run(
  self : HookRunner,
  event : HookEvent,
  is_cancelled : () -> Bool,
) -> HookOutcome {
  let outcome : HookOutcome = HookOutcome::empty()
  if !self.trusted || !self.config.enabled {
    return outcome
  }
  let commands = match self.config.events.get(event.event_name) {
    Some(items) => items
    None => return outcome
  }
  let match_value = match event.tool_name {
    Some(value) => value
    None => ""
  }
  let stdin_text = event.to_json().stringify()
  let run_start = @env.now()
  let mut index = 0
  let mut stop = false
  while index < commands.length() && !stop {
    let command = commands[index]
    if !command.enabled || !matcher_matches(match_value, command.matcher) {
      index = index + 1
      continue
    }
    if is_cancelled() {
      outcome.cancelled = true
      outcome.audits.push({
        event_name: event.event_name,
        index: index,
        status: "cancelled",
        exit_code: -1,
        duration_ms: 0,
        reason: "hook cancelled",
      })
      stop = true
      index = index + 1
      continue
    }
    let elapsed_before = @env.now() - run_start
    let mut remaining = 0
    if self.config.total_timeout_ms > 0 {
      let budget = self.config.total_timeout_ms.to_uint64()
      if elapsed_before >= budget {
        outcome.timed_out = true
        if command.on_error == "deny" && !outcome.blocked {
          outcome.blocked = true
          outcome.reason = "hook total timeout budget exceeded"
        }
        outcome.audits.push({
          event_name: event.event_name,
          index: index,
          status: "timeout",
          exit_code: -1,
          duration_ms: 0,
          reason: "hook total timeout budget exceeded",
        })
        stop = true
        index = index + 1
        continue
      }
      let left = budget - elapsed_before
      remaining = if left > 2147483647UL { 2147483647 } else { left.to_int() }
    }
    let mut timeout_ms = command.timeout_ms
    if remaining > 0 && remaining < timeout_ms {
      timeout_ms = remaining
    }
    let started = @env.now()
    let exec = execute_hook_command(
      command,
      self.root,
      stdin_text,
      timeout_ms,
      is_cancelled,
    )
    let elapsed = @env.now() - started
    let duration_ms = if elapsed > 2147483647UL {
      2147483647
    } else {
      elapsed.to_int()
    }
    if exec.cancelled {
      outcome.cancelled = true
      let mut status = "cancelled"
      let reason = "hook cancelled"
      if command.on_error == "deny" && !outcome.blocked {
        outcome.blocked = true
        outcome.reason = reason
        status = "blocked"
      }
      outcome.audits.push({
        event_name: event.event_name,
        index: index,
        status: status,
        exit_code: -1,
        duration_ms: duration_ms,
        reason: reason,
      })
      stop = true
      index = index + 1
      continue
    }
    if exec.timed_out {
      outcome.timed_out = true
      let mut status = "timeout"
      let reason = "hook timed out"
      if command.on_error == "deny" && !outcome.blocked {
        outcome.blocked = true
        outcome.reason = reason
        status = "blocked"
      }
      outcome.audits.push({
        event_name: event.event_name,
        index: index,
        status: status,
        exit_code: -1,
        duration_ms: duration_ms,
        reason: reason,
      })
      if outcome.blocked {
        stop = true
      }
      index = index + 1
      continue
    }
    if exec.spawn_failed {
      let mut status = "failed"
      let reason = trimmed_or_fallback(
        exec.stdout,
        exec.stderr,
        "hook failed to start",
      )
      if command.on_error == "deny" && !outcome.blocked {
        outcome.blocked = true
        outcome.reason = reason
        status = "blocked"
      }
      outcome.audits.push({
        event_name: event.event_name,
        index: index,
        status: status,
        exit_code: -1,
        duration_ms: duration_ms,
        reason: reason,
      })
      if outcome.blocked {
        stop = true
      }
      index = index + 1
      continue
    }
    let parsed = parse_hook_output(exec.stdout, event.event_name)
    if exec.exit_code == 2 {
      let mut reason = if !parsed.reason.is_empty() {
        parsed.reason
      } else {
        trimmed_or_fallback(exec.stdout, exec.stderr, "blocked by hook")
      }
      if reason.is_empty() {
        reason = "blocked by hook"
      }
      if !outcome.blocked {
        outcome.blocked = true
        outcome.reason = reason
      }
      outcome.audits.push({
        event_name: event.event_name,
        index: index,
        status: "blocked",
        exit_code: 2,
        duration_ms: duration_ms,
        reason: reason,
      })
      stop = true
      index = index + 1
      continue
    }
    if exec.exit_code != 0 {
      let fail_detail = trimmed_or_fallback(
        exec.stdout,
        exec.stderr,
        "exit code " + exec.exit_code.to_string(),
      )
      let mut status = "failed"
      let reason = "hook failed: " + fail_detail
      if command.on_error == "deny" && !outcome.blocked {
        outcome.blocked = true
        outcome.reason = reason
        status = "blocked"
      }
      outcome.audits.push({
        event_name: event.event_name,
        index: index,
        status: status,
        exit_code: exec.exit_code,
        duration_ms: duration_ms,
        reason: reason,
      })
      if outcome.blocked {
        stop = true
      }
      index = index + 1
      continue
    }
    if parsed.blocked {
      let reason = if !parsed.reason.is_empty() {
        parsed.reason
      } else {
        "blocked by hook"
      }
      if !outcome.blocked {
        outcome.blocked = true
        outcome.reason = reason
      }
      outcome.audits.push({
        event_name: event.event_name,
        index: index,
        status: "blocked",
        exit_code: 0,
        duration_ms: duration_ms,
        reason: reason,
      })
      stop = true
      index = index + 1
      continue
    }
    for context in parsed.contexts {
      if !context.is_empty() {
        outcome.contexts.push(context)
      }
    }
    if !parsed.parsed_json && !exec.stdout.trim().is_empty() {
      outcome.contexts.push(exec.stdout.trim().to_owned())
    }
    outcome.audits.push({
      event_name: event.event_name,
      index: index,
      status: "allowed",
      exit_code: 0,
      duration_ms: duration_ms,
      reason: "",
    })
    index = index + 1
  }
  outcome
}
