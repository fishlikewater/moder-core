fn subagent_background_quote(value : String) -> String {
  "'" + value.replace_all(old="'", new="''") + "'"
}

fn subagent_background_is_powershell(spec : @platform.ShellSpec) -> Bool {
  let lower = spec.program.to_lower()
  lower.contains("powershell") || lower.contains("pwsh")
}

async fn subagent_wait_exit(job : @subagent.BackgroundJob) -> Int? {
  let mut code : Int? = None
  let mut attempts = 0
  while code is None && attempts < 500 {
    code = @subagent.job_exit_code(job)
    if code is None {
      @async.sleep(10)
      attempts += 1
    }
  }
  code
}

async fn subagent_remove_dir(path : String) -> Unit {
  let _ = try @fs.remove(@platform.to_os_path(path), recursive=true, allow_missing=true) catch {
    _ => ()
  }
}

async test "background bash job keeps legacy shell behavior without sandbox" {
  let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-bg-legacy-"))
  let workspace = @platform.path_join(base, "ws")
  let artifacts = @platform.path_join(base, "artifacts")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() { subagent_remove_dir(base) })
  }
  let spec = @platform.resolve_shell()
  let marker = @platform.path_join(workspace, "legacy-bg.txt")
  let marker_os = @platform.to_os_path(marker)
  let command = if subagent_background_is_powershell(spec) {
    "Set-Content -Path " +
    subagent_background_quote(marker_os) +
    " -Value 'legacy-ok' -Encoding UTF8; Write-Output 'legacy-stdout'; exit 7"
  } else {
    "printf 'legacy-ok' > " +
    subagent_background_quote(marker_os) +
    "; printf 'legacy-stdout\\n'; exit 7"
  }
  let (job_opt, error_opt) = @subagent.start_bash_job(
    workspace,
    artifacts,
    "job_legacy",
    command,
    "sess_legacy",
    1UL,
    "turn_legacy",
    @permissions.ExecutionPolicy::default(),
  )
  assert_eq(error_opt, None)
  let job = match job_opt {
    Some(value) => value
    None => fail("legacy background job did not start")
  }
  assert_eq(job.sandbox_handle, 0)
  assert_eq(subagent_wait_exit(job), Some(7))
  assert_true(
    @fs.read_text(@platform.to_os_path(marker)).contains("legacy-ok"),
  )
  assert_true(
    @fs.read_text(@platform.to_os_path(job.artifact_path)).contains("legacy-stdout"),
  )
}

async test "background bash job rejects platform sandbox policy without fallback" {
  let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-bg-policy-"))
  let workspace = @platform.path_join(base, "ws")
  let artifacts = @platform.path_join(base, "artifacts")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() { subagent_remove_dir(base) })
  }
  let spec = @platform.resolve_shell()
  let marker = @platform.path_join(workspace, "fallback-bg.txt")
  let marker_os = @platform.to_os_path(marker)
  let command = if subagent_background_is_powershell(spec) {
    "Set-Content -Path " +
    subagent_background_quote(marker_os) +
    " -Value 'fallback' -Encoding UTF8"
  } else {
    "printf fallback > " + subagent_background_quote(marker_os)
  }
  let policy = {
    ..@permissions.ExecutionPolicy::default(),
    sandbox: "platform",
    network: "approval",
  }
  let (job_opt, error_opt) = @subagent.start_bash_job(
    workspace,
    artifacts,
    "job_policy",
    command,
    "sess_policy",
    1UL,
    "turn_policy",
    policy,
  )
  assert_true(job_opt is None)
  match error_opt {
    Some(message) =>
      assert_true(
        message.has_prefix("sandbox_unavailable: ") ||
        message.has_prefix("sandbox_policy_unsupported: "),
      )
    None => fail("sandbox policy failure must surface a reason")
  }
  assert_false(@fs.exists(@platform.to_os_path(marker)))
  let artifact_path = @platform.path_join(artifacts, "job_policy.log")
  assert_false(@fs.exists(@platform.to_os_path(artifact_path)))
}

async test "background bash job runs and cancels through the platform sandbox" {
  if !@platform.sandbox_available() {
    return
  }
  let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-bg-sandbox-"))
  let workspace = @platform.path_join(base, "ws")
  let artifacts = @platform.path_join(base, "artifacts")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() { subagent_remove_dir(base) })
  }
  let policy : @permissions.ExecutionPolicy = {
    sandbox: "platform",
    filesystem: "workspace",
    network: "deny",
    process: "restricted",
    environment: "stripped",
    max_output_bytes: 4096,
    max_duration_ms: 15000,
    max_processes: 4,
  }
  let spec = @platform.resolve_sandbox_shell()
  let is_ps = subagent_background_is_powershell(spec)
  let marker = @platform.path_join(workspace, "sandbox-bg.txt")
  let marker_os = @platform.to_os_path(marker)
  let marker_target = if @platform.platform_sandbox_capability().kind ==
    "linux-bubblewrap" {
    "/workspace/sandbox-bg.txt"
  } else {
    marker_os
  }
  let command = if is_ps {
    "Set-Content -Path " +
    subagent_background_quote(marker_target) +
    " -Value 'sandbox-ok' -Encoding UTF8; Write-Output 'sandbox-stdout'"
  } else {
    "printf 'sandbox-ok' > " +
    subagent_background_quote(marker_target) +
    "; printf 'sandbox-stdout\\n'"
  }
  let (job_opt, error_opt) = @subagent.start_bash_job(
    workspace,
    artifacts,
    "job_sandbox",
    command,
    "sess_sandbox",
    1UL,
    "turn_sandbox",
    policy,
  )
  assert_eq(error_opt, None)
  let job = match job_opt {
    Some(value) => value
    None => fail("sandbox background job did not start")
  }
  assert_true(job.sandbox_handle > 0)
  assert_eq(subagent_wait_exit(job), Some(0))
  assert_true(
    @fs.read_text(@platform.to_os_path(marker)).contains("sandbox-ok"),
  )
  assert_true(
    @fs.read_text(@platform.to_os_path(job.artifact_path)).contains("sandbox-stdout"),
  )
  let cancel_marker = @platform.path_join(workspace, "sandbox-cancel.txt")
  let cancel_marker_os = @platform.to_os_path(cancel_marker)
  let cancel_target = if @platform.platform_sandbox_capability().kind ==
    "linux-bubblewrap" {
    "/workspace/sandbox-cancel.txt"
  } else {
    cancel_marker_os
  }
  let cancel_command = if is_ps {
    "Start-Sleep -Milliseconds 1800; Set-Content -Path " +
    subagent_background_quote(cancel_target) +
    " -Value 'alive' -Encoding UTF8"
  } else {
    "sleep 1.8; printf alive > " + subagent_background_quote(cancel_target)
  }
  let (cancel_opt, cancel_error) = @subagent.start_bash_job(
    workspace,
    artifacts,
    "job_cancel",
    cancel_command,
    "sess_cancel",
    1UL,
    "turn_cancel",
    policy,
  )
  assert_eq(cancel_error, None)
  let cancel_job = match cancel_opt {
    Some(value) => value
    None => fail("sandbox cancel job did not start")
  }
  @async.sleep(300)
  @platform.terminate_process_tree(cancel_job.pid, cancel_job.sandbox_handle)
  @async.sleep(1900)
  assert_false(@fs.exists(@platform.to_os_path(cancel_marker)))
}
