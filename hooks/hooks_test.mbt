fn hooks_test_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn hooks_test_num(value : Int) -> Json {
  Json::number(value.to_double(), repr=value.to_string())
}

fn hooks_fake_script() -> String {
  let lines : Array[String] = [
    "const fs = require('fs');",
    "let input = '';",
    "process.stdin.on('data', (chunk) => { input += chunk; });",
    "process.stdin.on('end', () => {",
    "  const action = process.argv[2] || 'allow';",
    "  const logPath = process.argv[3] || '';",
    "  let data = {};",
    "  try { data = JSON.parse(input); } catch (e) {}",
    "  if (logPath) { try { fs.appendFileSync(logPath, JSON.stringify(data) + '\\n'); } catch (e) {} }",
    "  if (action === 'allow') { console.log(JSON.stringify({ additionalContext: 'CTX_' + data.hook_event_name })); }",
    "  else if (action === 'plain') { console.log('PLAIN_' + data.hook_event_name); }",
    "  else if (action === 'block') { console.log(JSON.stringify({ decision: 'block', reason: 'blocked-by-json' })); }",
    "  else if (action === 'specific') { console.log(JSON.stringify({ hookSpecificOutput: { hookEventName: data.hook_event_name, additionalContext: 'SPECIFIC_' + data.hook_event_name } })); }",
    "  else if (action === 'snake') { console.log(JSON.stringify({ additional_context: 'SNAKE_' + data.hook_event_name })); }",
    "  else if (action === 'tree') { const { spawn } = require('child_process'); const child = spawn(process.execPath, ['-e', 'setTimeout(() => {}, 30000)'], { stdio: 'ignore' }); fs.writeFileSync(process.argv[4], String(child.pid)); setTimeout(() => {}, 30000); }",
    "  else if (action === 'exit2') { console.log('exit-two-reason'); process.exit(2); }",
    "  else if (action === 'fail') { console.error('boom-fail'); process.exit(1); }",
    "  else if (action === 'sleep') { setTimeout(() => { console.log('too-late'); }, 5000); }",
    "});",
  ]
  let builder = StringBuilder()
  for line in lines {
    builder.write_string(line)
    builder.write_string("\n")
  }
  builder.to_string()
}

fn hooks_test_command(script : String, action : String, log : String) -> Json {
  hooks_test_obj([
    ("type", Json::string("command")),
    (
      "command",
      Json::string("node \"" + script + "\" " + action + " \"" + log + "\""),
    ),
  ])
}

fn hooks_test_config(events : Array[(String, Json)], extra : Array[(String, Json)]) -> String {
  let hook_entries : Array[(String, Json)] = [
    ("enabled", Json::boolean(true)),
    ("timeoutMs", hooks_test_num(30000)),
    ("events", hooks_test_obj(events)),
  ]
  for entry in extra {
    hook_entries.push(entry)
  }
  hooks_test_obj([("hooks", hooks_test_obj(hook_entries))]).stringify()
}

fn hooks_test_user_event(prompt : String) -> @hooks.HookEvent {
  {
    event_name: "UserPromptSubmit",
    session_id: "sess_hooks",
    turn_id: Some("turn_hooks"),
    tool_name: None,
    call_id: None,
    tool_input: None,
    tool_output: None,
    error: None,
    prompt: Some(prompt),
    response_text: None,
    mode: Some("build"),
    workspace_root: "C:/Work/proj",
  }
}

fn hooks_test_tool_event(event_name : String, tool_name : String) -> @hooks.HookEvent {
  {
    event_name: event_name,
    session_id: "sess_hooks",
    turn_id: Some("turn_hooks"),
    tool_name: Some(tool_name),
    call_id: Some("call_1"),
    tool_input: Some(try @json.parse("{\"command\":\"echo hi\"}") catch { _ => Json::null() }),
    tool_output: None,
    error: None,
    prompt: None,
    response_text: None,
    mode: Some("build"),
    workspace_root: "C:/Work/proj",
  }
}

async fn hooks_read_log(path : String) -> String {
  try @fs.read_text(path) catch { _ => "" }
}

fn hooks_parse_pid(text : String) -> Int {
  let mut value = 0
  for ch in text.trim() {
    let code = ch.to_int()
    if code >= 48 && code <= 57 {
      value = value * 10 + (code - 48)
    }
  }
  value
}

async fn hooks_process_alive(pid : Int) -> Bool {
  if pid <= 0 {
    return false
  }
  try {
    let result = @process.run(
      "node",
      ["-e", "process.kill(" + pid.to_string() + ", 0)"],
      stdout=@process.ProcessOutput::Discard,
      stderr=@process.ProcessOutput::Discard,
      accepted_exit_code=fn(_code) { true },
    )
    result.exit_code == 0
  } catch {
    _ => false
  }
}

async test "hook runner parses config respects trust and matcher and maps outputs" {
  let root = @fs.tmpdir(prefix="moder-hooks-root-")
  let scripts = @fs.tmpdir(prefix="moder-hooks-scripts-")
  let root_norm = @platform.normalize_path(root)
  let scripts_norm = @platform.normalize_path(scripts)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, scripts] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let script = @platform.path_join(scripts_norm, "hook_action.cjs")
  @fs.write_text(script, hooks_fake_script())
  let log = @platform.path_join(root_norm, "hook.log")
  @fs.mkdir(@platform.path_join(root_norm, ".moder"), recursive=true, allow_existing=true)
  let hooks_file = @platform.path_join(root_norm, ".moder/hooks.json")
  let user_group = hooks_test_obj([
    ("hooks", Json::array([hooks_test_command(script, "allow", log)])),
  ])
  let pre_groups = Json::array([
    hooks_test_obj([
      ("matcher", Json::string("shell")),
      ("hooks", Json::array([hooks_test_command(script, "block", log)])),
    ]),
    hooks_test_obj([
      ("matcher", Json::string("read_*")),
      ("hooks", Json::array([hooks_test_command(script, "allow", log)])),
    ]),
  ])
  @fs.write_text(
    hooks_file,
    hooks_test_config([
      ("UserPromptSubmit", Json::array([user_group])),
      ("PreToolUse", pre_groups),
    ], []),
  )
  let untrusted = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", false)
  assert_eq(untrusted.is_active(), false)
  let skipped = untrusted.run(hooks_test_user_event("hi"), fn() { false })
  assert_eq(skipped.audits.length(), 0)
  assert_eq(hooks_read_log(log), "")

  let runner = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  assert_eq(runner.is_active(), true)
  let allowed = runner.run(hooks_test_user_event("hello-prompt"), fn() { false })
  assert_eq(allowed.blocked, false)
  assert_eq(allowed.contexts, ["CTX_UserPromptSubmit"])
  assert_eq(allowed.audits.length(), 1)
  assert_eq(allowed.audits[0].status, "allowed")
  assert_eq(allowed.audits[0].exit_code, 0)
  let log_text = hooks_read_log(log)
  assert_true(log_text.contains("\"hook_event_name\":\"UserPromptSubmit\""))
  assert_true(log_text.contains("\"hookEventName\":\"UserPromptSubmit\""))
  assert_true(log_text.contains("\"session_id\":\"sess_hooks\""))
  assert_true(log_text.contains("\"prompt\":\"hello-prompt\""))
  assert_true(log_text.contains("\"permissionMode\":\"build\""))

  let blocked_shell = runner.run(
    hooks_test_tool_event("PreToolUse", "shell"),
    fn() { false },
  )
  assert_eq(blocked_shell.blocked, true)
  assert_eq(blocked_shell.reason, "blocked-by-json")
  assert_eq(blocked_shell.audits[0].status, "blocked")
  let allowed_read = runner.run(
    hooks_test_tool_event("PreToolUse", "read_file"),
    fn() { false },
  )
  assert_eq(allowed_read.blocked, false)
  assert_eq(allowed_read.contexts, ["CTX_PreToolUse"])
  let shell_log = hooks_read_log(log)
  assert_true(shell_log.contains("\"tool_name\":\"shell\""))
  assert_true(shell_log.contains("\"tool_name\":\"read_file\""))

  let exit2_group = hooks_test_obj([
    ("hooks", Json::array([hooks_test_command(script, "exit2", log)])),
  ])
  @fs.write_text(
    hooks_file,
    hooks_test_config([("UserPromptSubmit", Json::array([exit2_group]))], []),
  )
  let exit2_runner = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  let exit2_outcome = exit2_runner.run(hooks_test_user_event("x"), fn() { false })
  assert_eq(exit2_outcome.audits[0].exit_code, 2)
  assert_eq(exit2_outcome.audits[0].status, "blocked")
  assert_eq(exit2_outcome.reason, "exit-two-reason")
  assert_eq(exit2_outcome.blocked, true)

  let specific_group = hooks_test_obj([
    ("hooks", Json::array([hooks_test_command(script, "specific", log)])),
  ])
  @fs.write_text(
    hooks_file,
    hooks_test_config([
      ("PostToolUse", Json::array([specific_group])),
      ("SessionStart", Json::array([
        hooks_test_obj([
          ("hooks", Json::array([hooks_test_command(script, "plain", log)])),
        ]),
      ])),
    ], []),
  )
  let specific_runner = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  let specific_outcome = specific_runner.run(
    hooks_test_tool_event("PostToolUse", "read_file"),
    fn() { false },
  )
  assert_eq(specific_outcome.blocked, false)
  assert_eq(specific_outcome.contexts, ["SPECIFIC_PostToolUse"])
  let session_start = specific_runner.run(
    {
      event_name: "SessionStart",
      session_id: "sess_hooks",
      turn_id: None,
      tool_name: None,
      call_id: None,
      tool_input: None,
      tool_output: None,
      error: None,
      prompt: None,
      response_text: None,
      mode: Some("build"),
      workspace_root: root_norm,
    },
    fn() { false },
  )
  assert_eq(session_start.contexts, ["PLAIN_SessionStart"])

  let fail_cmd = hooks_test_obj([
    ("hooks", Json::array([hooks_test_command(script, "fail", log)])),
  ])
  @fs.write_text(
    hooks_file,
    hooks_test_config([("PostToolUse", Json::array([fail_cmd]))], []),
  )
  let fail_runner = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  let fail_outcome = fail_runner.run(
    hooks_test_tool_event("PostToolUse", "read_file"),
    fn() { false },
  )
  assert_eq(fail_outcome.blocked, false)
  assert_eq(fail_outcome.audits[0].status, "failed")
  assert_eq(fail_outcome.audits[0].exit_code, 1)

  let fail_deny_obj = hooks_test_obj([
    ("type", Json::string("command")),
    (
      "command",
      Json::string("node \"" + script + "\" fail \"" + log + "\""),
    ),
    ("onError", Json::string("deny")),
  ])
  let fail_deny_group = hooks_test_obj([
    ("hooks", Json::array([fail_deny_obj])),
  ])
  @fs.write_text(
    hooks_file,
    hooks_test_config([("PostToolUse", Json::array([fail_deny_group]))], []),
  )
  let fail_deny_runner = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  let fail_deny_outcome = fail_deny_runner.run(
    hooks_test_tool_event("PostToolUse", "read_file"),
    fn() { false },
  )
  assert_eq(fail_deny_outcome.blocked, true)
  assert_true(fail_deny_outcome.reason.contains("hook failed"))
  assert_eq(fail_deny_outcome.audits[0].status, "blocked")

  @fs.write_text(hooks_file, "{not-json")
  let malformed = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  assert_eq(malformed.is_active(), false)
  let malformed_outcome = malformed.run(hooks_test_user_event("x"), fn() { false })
  assert_eq(malformed_outcome.audits.length(), 0)
  @fs.write_text(
    hooks_file,
    hooks_test_obj([
      ("hooks", hooks_test_obj([
        ("enabled", Json::boolean(false)),
        ("events", hooks_test_obj([
          ("UserPromptSubmit", Json::array([user_group])),
        ])),
      ])),
    ]).stringify(),
  )
  let disabled = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  assert_eq(disabled.is_active(), false)

  let missing = @hooks.HookRunner::load(root_norm, ".moder/missing-hooks.json", true)
  assert_eq(missing.is_active(), false)
  let missing_outcome = missing.run(hooks_test_user_event("x"), fn() { false })
  assert_eq(missing_outcome.audits.length(), 0)

  let snake_group = hooks_test_obj([
    ("hooks", Json::array([hooks_test_command(script, "snake", log)])),
  ])
  @fs.write_text(
    hooks_file,
    hooks_test_config([("UserPromptSubmit", Json::array([snake_group]))], []),
  )
  let snake_runner = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  let snake_outcome = snake_runner.run(hooks_test_user_event("x"), fn() { false })
  assert_eq(snake_outcome.contexts, ["SNAKE_UserPromptSubmit"])

  @fs.write_text(
    hooks_file,
    hooks_test_obj([
      ("hooks", hooks_test_obj([
        ("events", hooks_test_obj([
          ("UserPromptSubmit", Json::array([user_group])),
        ])),
      ])),
    ]).stringify(),
  )
  let defaults = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  assert_eq(defaults.is_active(), true)
  assert_eq(defaults.config.default_timeout_ms, 60000)
  assert_eq(defaults.config.total_timeout_ms, 300000)
}

async test "hook runner enforces per hook timeout cancellation and total budget" {
  let root = @fs.tmpdir(prefix="moder-hooks-timeout-")
  let scripts = @fs.tmpdir(prefix="moder-hooks-timeout-scripts-")
  let root_norm = @platform.normalize_path(root)
  let scripts_norm = @platform.normalize_path(scripts)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, scripts_norm] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let script = @platform.path_join(scripts_norm, "hook_action.cjs")
  @fs.write_text(script, hooks_fake_script())
  let log = @platform.path_join(root_norm, "hook.log")
  @fs.mkdir(@platform.path_join(root_norm, ".moder"), recursive=true, allow_existing=true)
  let hooks_file = @platform.path_join(root_norm, ".moder/hooks.json")
  let sleep_cmd = hooks_test_obj([
    ("type", Json::string("command")),
    ("command", Json::string("node \"" + script + "\" sleep \"" + log + "\"")),
    ("timeoutMs", hooks_test_num(120)),
  ])
  let sleep_group = hooks_test_obj([
    ("hooks", Json::array([sleep_cmd])),
  ])
  @fs.write_text(
    hooks_file,
    hooks_test_config([("UserPromptSubmit", Json::array([sleep_group]))], []),
  )
  let runner = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  let start = @env.now()
  let timed = runner.run(hooks_test_user_event("timeout"), fn() { false })
  let elapsed = @env.now() - start
  assert_eq(timed.timed_out, true)
  assert_eq(timed.blocked, false)
  assert_eq(elapsed < 4000UL, true)
  assert_eq(timed.audits.length(), 1)
  assert_eq(timed.audits[0].status, "timeout")
  assert_eq(timed.audits[0].exit_code, -1)

  let cancel_start = @env.now()
  let is_cancelled = fn() { @env.now() - cancel_start > 80UL }
  let cancelled_runner = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  let slow_cmd = hooks_test_obj([
    ("type", Json::string("command")),
    ("command", Json::string("node \"" + script + "\" sleep \"" + log + "\"")),
    ("timeoutMs", hooks_test_num(30000)),
  ])
  @fs.write_text(
    hooks_file,
    hooks_test_config([
      ("UserPromptSubmit", Json::array([
        hooks_test_obj([("hooks", Json::array([slow_cmd]))]),
      ])),
    ], []),
  )
  let cancel_runner = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  let cancelled = cancel_runner.run(hooks_test_user_event("cancel"), is_cancelled)
  let cancel_elapsed = @env.now() - cancel_start
  assert_eq(cancelled.cancelled, true)
  assert_eq(cancel_elapsed < 4000UL, true)
  assert_eq(cancelled.audits.length(), 1)
  assert_eq(cancelled.audits[0].status, "cancelled")

  let slow_cmd_two = hooks_test_obj([
    ("type", Json::string("command")),
    ("command", Json::string("node \"" + script + "\" sleep \"" + log + "\"")),
    ("timeoutMs", hooks_test_num(30000)),
  ])
  @fs.write_text(
    hooks_file,
    hooks_test_config([
      ("UserPromptSubmit", Json::array([
        hooks_test_obj([
          ("hooks", Json::array([slow_cmd, slow_cmd_two])),
        ]),
      ])),
    ], [("totalTimeoutMs", hooks_test_num(120))]),
  )
  let budget_runner = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  let budget_start = @env.now()
  let budget_outcome = budget_runner.run(hooks_test_user_event("budget"), fn() { false })
  let budget_elapsed = @env.now() - budget_start
  assert_eq(budget_outcome.timed_out, true)
  assert_eq(budget_elapsed < 4000UL, true)
  assert_eq(budget_outcome.audits.length(), 2)
  assert_eq(budget_outcome.audits[0].status, "timeout")
  assert_eq(budget_outcome.audits[1].status, "timeout")

  let deny_timeout_obj = hooks_test_obj([
    ("type", Json::string("command")),
    ("command", Json::string("node \"" + script + "\" sleep \"" + log + "\"")),
    ("timeoutMs", hooks_test_num(100)),
    ("onError", Json::string("deny")),
  ])
  @fs.write_text(
    hooks_file,
    hooks_test_config([
      ("UserPromptSubmit", Json::array([
        hooks_test_obj([("hooks", Json::array([deny_timeout_obj]))]),
      ])),
    ], []),
  )
  let deny_runner = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  let deny_outcome = deny_runner.run(hooks_test_user_event("deny"), fn() { false })
  assert_eq(deny_outcome.timed_out, true)
  assert_eq(deny_outcome.blocked, true)

  let pid_file = @platform.path_join(root_norm, "tree_child.pid")
  let tree_cmd = hooks_test_obj([
    ("type", Json::string("process")),
    ("command", Json::string("node")),
    ("args", Json::array([
      Json::string(script),
      Json::string("tree"),
      Json::string(log),
      Json::string(pid_file),
    ])),
    ("timeoutMs", hooks_test_num(3000)),
  ])
  @fs.write_text(
    hooks_file,
    hooks_test_config([
      ("UserPromptSubmit", Json::array([
        hooks_test_obj([("hooks", Json::array([tree_cmd]))]),
      ])),
    ], []),
  )
  let tree_runner = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  let tree_start = @env.now()
  let tree_outcome = tree_runner.run(hooks_test_user_event("tree"), fn() { false })
  let tree_elapsed = @env.now() - tree_start
  assert_eq(tree_outcome.timed_out, true)
  assert_eq(tree_elapsed < 6000UL, true)
  let pid_text = try @fs.read_text(pid_file) catch { _ => "" }
  let child_pid = hooks_parse_pid(pid_text)
  assert_eq(child_pid > 0, true)
  let mut alive = hooks_process_alive(child_pid)
  let mut attempts = 0
  while alive && attempts < 40 {
    @async.sleep(50)
    alive = hooks_process_alive(child_pid)
    attempts = attempts + 1
  }
  assert_eq(alive, false)
  let _ = runner
  let _ = cancelled_runner
}

async test "hook runner supports direct event maps and process commands" {
  let root = @fs.tmpdir(prefix="moder-hooks-direct-")
  let scripts = @fs.tmpdir(prefix="moder-hooks-direct-scripts-")
  let root_norm = @platform.normalize_path(root)
  let scripts_norm = @platform.normalize_path(scripts)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, scripts] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let script = @platform.path_join(scripts_norm, "hook_action.cjs")
  @fs.write_text(script, hooks_fake_script())
  let log = @platform.path_join(root_norm, "hook.log")
  @fs.mkdir(@platform.path_join(root_norm, ".moder"), recursive=true, allow_existing=true)
  let hooks_file = @platform.path_join(root_norm, ".moder/hooks.json")
  let process_hook = hooks_test_obj([
    ("type", Json::string("process")),
    ("command", Json::string("node")),
    ("args", Json::array([
      Json::string(script),
      Json::string("allow"),
      Json::string(log),
    ])),
  ])
  @fs.write_text(
    hooks_file,
    hooks_test_obj([
      ("UserPromptSubmit", Json::array([
        hooks_test_obj([("hooks", Json::array([process_hook]))]),
      ])),
    ]).stringify(),
  )
  let root_runner = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  assert_eq(root_runner.is_active(), true)
  let root_outcome = root_runner.run(hooks_test_user_event("direct-root"), fn() { false })
  assert_eq(root_outcome.blocked, false)
  assert_eq(root_outcome.contexts, ["CTX_UserPromptSubmit"])
  assert_eq(root_outcome.audits[0].status, "allowed")
  assert_true(hooks_read_log(log).contains("\"prompt\":\"direct-root\""))

  @fs.write_text(
    hooks_file,
    hooks_test_obj([
      ("hooks", hooks_test_obj([
        ("UserPromptSubmit", Json::array([
          hooks_test_obj([("hooks", Json::array([process_hook]))]),
        ])),
      ])),
    ]).stringify(),
  )
  let hooks_map_runner = @hooks.HookRunner::load(root_norm, ".moder/hooks.json", true)
  assert_eq(hooks_map_runner.is_active(), true)
  let hooks_map_outcome = hooks_map_runner.run(hooks_test_user_event("direct-hooks"), fn() { false })
  assert_eq(hooks_map_outcome.contexts, ["CTX_UserPromptSubmit"])
  let _ = hooks_read_log(log)
}
