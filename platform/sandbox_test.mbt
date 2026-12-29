#cfg(platform="windows")
extern "C" fn moder_sandbox_test_abandon(handle : Int32) -> Int32 =
  "moder_sandbox_test_abandon"

#cfg(platform="windows")
extern "C" fn moder_sandbox_test_sweep_stale() -> Int32 = "moder_sandbox_test_sweep_stale"

#cfg(platform="windows")
extern "C" fn moder_sandbox_test_state_file_count() -> Int32 =
  "moder_sandbox_test_state_file_count"

#cfg(platform="windows")
extern "C" fn moder_sandbox_test_force_env_failure(enabled : Int32) -> Int32 =
  "moder_sandbox_test_force_env_failure"

#cfg(platform="windows")
extern "C" fn moder_sandbox_test_force_probe_failure(enabled : Int32) -> Int32 =
  "moder_sandbox_test_force_probe_failure"

#cfg(platform="windows")
extern "C" fn moder_sandbox_test_force_cleanup_failure(enabled : Int32) -> Int32 =
  "moder_sandbox_test_force_cleanup_failure"

extern "C" fn moder_sandbox_test_force_proc_failure(enabled : Int32) -> Int32 =
  "moder_sandbox_test_force_proc_failure"

#cfg(platform="windows")
extern "C" fn moder_sandbox_test_mark_current_pid_stale() -> Int32 =
  "moder_sandbox_test_mark_current_pid_stale"

#cfg(platform="windows")
#borrow(workspace, program, ac_path, profile_name)
extern "C" fn moder_sandbox_test_stripped_env_sorted(
  workspace : String,
  program : String,
  ac_path : String,
  profile_name : String,
) -> Int32 = "moder_sandbox_test_stripped_env_sorted"

let sandbox_test_lock : @async.Mutex = @async.Mutex()

fn sandbox_test_restore_env(name : String, value : String?) -> Unit {
  match value {
    Some(original) => @env.set_env_var(name, original)
    None => @env.unset_env_var(name)
  }
}

fn sandbox_test_ps_quote(value : String) -> String {
  "'" + value.replace_all(old="'", new="''") + "'"
}

async fn sandbox_test_remove(path : String) -> Unit {
  let _ = try
    @fs.remove(@platform.to_os_path(path), recursive=true, allow_missing=true)
  catch {
    _ => ()
  }
}

fn sandbox_test_shell_kind(program : String) -> Int {
  let lower = program.to_lower()
  if lower.contains("powershell") || lower.contains("pwsh") {
    1
  } else {
    0
  }
}

async test "sandbox probe reports a stable capability" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  let capability = @platform.platform_sandbox_capability()
  let required = match @env.get_env_var("MODER_SANDBOX_REQUIRE_AVAILABLE") {
    Some(value) => value.trim() == "1"
    None => false
  }
  if required {
    assert_true(capability.available)
  }
  if capability.available {
    assert_true(!capability.kind.is_empty())
    assert_eq(capability.reason, "")
  } else {
    assert_true(!capability.reason.is_empty())
  }
}

#cfg(platform="windows")
async test "windows sandbox probe launch failure reports unavailable" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  let _ = moder_sandbox_test_force_probe_failure(1)
  defer {
    let _ = moder_sandbox_test_force_probe_failure(0)
    @platform.sandbox_reset_probe_cache()
  }
  @platform.sandbox_reset_probe_cache()
  let capability = @platform.platform_sandbox_capability()
  assert_false(capability.available)
  assert_eq(capability.kind, "windows-appcontainer")
  assert_eq(capability.reason, "windows_appcontainer_probe_failed")
  assert_true(@platform.sandbox_probe_error_code() >= 3000)
}

async test "sandbox runner fails closed when adapter is forced unavailable" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  let original = @env.get_env_var("MODER_SANDBOX_FORCE_UNAVAILABLE")
  @env.set_env_var("MODER_SANDBOX_FORCE_UNAVAILABLE", "1")
  defer {
    sandbox_test_restore_env("MODER_SANDBOX_FORCE_UNAVAILABLE", original)
  }
  let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-closed-"))
  let workspace = @platform.path_join(base, "ws")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  let session = @fs.tmpdir(prefix="moder-sandbox-closed-session-")
  defer {
    @async.protect_from_cancel(async fn() {
      sandbox_test_remove(base)
      sandbox_test_remove(session)
    })
  }
  let capability = @platform.platform_sandbox_capability()
  assert_false(capability.available)
  assert_eq(capability.reason, "sandbox_disabled_by_environment")
  let spec = @platform.resolve_shell()
  let fallback_path = @platform.to_os_path(@platform.path_join(workspace, "fallback.txt"))
  let command = if sandbox_test_shell_kind(spec.program) == 1 {
    "[System.IO.File]::WriteAllText(" +
    sandbox_test_ps_quote(fallback_path) +
    ", 'fallback')"
  } else {
    "printf fallback > " + sandbox_test_ps_quote(fallback_path)
  }
  let output_path = @platform.path_join(session, "out.log")
  let request : @platform.SandboxRequest = {
    program: spec.program,
    shell_kind: sandbox_test_shell_kind(spec.program),
    command,
    workspace_root: workspace,
    output_path,
    marker_path: "",
    timeout_ms: 5000,
    max_output_bytes: 4096,
    max_processes: 4,
    allow_network: false,
    strip_environment: true,
  }
  match @platform.sandbox_start(request) {
    (None, Some(message)) =>
      assert_eq(message, "sandbox_unavailable: sandbox_disabled_by_environment")
    _ => fail("unavailable adapter must not start a process")
  }
  let result = @platform.sandbox_run_foreground(request, fn() { false })
  match result.start_error {
    Some(message) =>
      assert_true(message.contains("sandbox_unavailable: sandbox_disabled_by_environment"))
    None => fail("unavailable adapter must report a start error")
  }
  assert_false(@fs.exists(@platform.path_join(workspace, "fallback.txt")))
}

#cfg(platform="windows")
async fn windows_acl_snapshot(path : String) -> String {
  let result = @process.run(
    "icacls.exe",
    [@platform.to_os_path(path)],
    stdout=@process.ProcessOutput::Collect,
    stderr=@process.ProcessOutput::Collect,
    accepted_exit_code=fn(_code) { true },
  )
  result.stdout_text()
}

#cfg(platform="windows")
fn windows_acl_entries(snapshot : String, path : String) -> String {
  let cleaned = snapshot
    .replace_all(old=path, new="")
    .replace_all(old="(I)", new="")
  let entries : Array[String] = []
  for raw in cleaned.split("\n") {
    let line = raw.trim().to_owned()
    if !line.is_empty() &&
      !line.has_prefix("Successfully processed") &&
      !line.has_prefix("Failed processing") &&
      !entries.contains(line) {
      entries.push(line)
    }
  }
  entries.sort()
  entries.join("|")
}

#cfg(platform="windows")
async test "windows sandbox blocks workspace escape and network" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  let capability = @platform.platform_sandbox_capability()
  if !capability.available {
    let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-win-unavailable-"))
    defer {
      @async.protect_from_cancel(async fn() {
        sandbox_test_remove(base)
      })
    }
    let request : @platform.SandboxRequest = {
      program: "C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe",
      shell_kind: 1,
      command: "Write-Output 'SHOULD_NOT_RUN'",
      workspace_root: base,
      output_path: @platform.path_join(base, "out.log"),
      marker_path: "",
      timeout_ms: 5000,
      max_output_bytes: 4096,
      max_processes: 4,
      allow_network: false,
      strip_environment: true,
    }
    match @platform.sandbox_start(request) {
      (None, Some(message)) =>
        assert_true(message.has_prefix("sandbox_unavailable: "))
      _ => fail("unavailable windows sandbox must reject before launch")
    }
    return
  }
  let root = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-win-isolation-"))
  let base = @platform.path_join(root, "base")
  let workspace = @platform.path_join(base, "ws")
  let outside = @platform.path_join(base, "outside")
  let session = @fs.tmpdir(prefix="moder-sandbox-win-session-")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  @fs.mkdir(@platform.to_os_path(outside), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() {
      sandbox_test_remove(root)
      sandbox_test_remove(session)
    })
  }
  let secret_path = @platform.path_join(outside, "secret.txt")
  let escape_path = @platform.path_join(outside, "escape.txt")
  @fs.write_text(@platform.to_os_path(secret_path), "TOP-SECRET")
  let original_secret = @env.get_env_var("MODER_SANDBOX_TEST_SECRET")
  @env.set_env_var("MODER_SANDBOX_TEST_SECRET", "moder-sandbox-secret-value")
  defer {
    sandbox_test_restore_env("MODER_SANDBOX_TEST_SECRET", original_secret)
  }
  let workspace_ps = sandbox_test_ps_quote(@platform.to_os_path(workspace))
  let secret_ps = sandbox_test_ps_quote(@platform.to_os_path(secret_path))
  let escape_ps = sandbox_test_ps_quote(@platform.to_os_path(escape_path))
  let junction_path = @platform.path_join(workspace, "escape-link")
  let junction_ps = sandbox_test_ps_quote(@platform.to_os_path(junction_path))
  let outside_ps = sandbox_test_ps_quote(@platform.to_os_path(outside))
  let _ = @process.run(
    "powershell.exe",
    [
      "-NoLogo",
      "-NoProfile",
      "-Command",
      "New-Item -ItemType Junction -Path " + junction_ps + " -Target " + outside_ps + " | Out-Null",
    ],
    stdout=@process.ProcessOutput::Collect,
    stderr=@process.ProcessOutput::Collect,
    accepted_exit_code=fn(_code) { true },
  )
  assert_true(@fs.exists(@platform.to_os_path(junction_path)))
  let preexisting_path = @platform.path_join(workspace, "preexisting.txt")
  @fs.write_text(@platform.to_os_path(preexisting_path), "seed")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = @process.run(
        "cmd.exe",
        ["/d", "/s", "/c", "rmdir \"" + @platform.to_os_path(junction_path) + "\""],
        stdout=@process.ProcessOutput::Collect,
        stderr=@process.ProcessOutput::Collect,
        accepted_exit_code=fn(_code) { true },
      )
    })
  }
  let workspace_parent = @platform.parent_dir(workspace)
  let workspace_grandparent = @platform.parent_dir(workspace_parent)
  let acl_before = windows_acl_snapshot(workspace)
  let preexisting_acl_before = windows_acl_snapshot(preexisting_path)
  let parent_acl_before = windows_acl_snapshot(workspace_parent)
  let grandparent_acl_before = windows_acl_snapshot(workspace_grandparent)
  let outside_acl_before = windows_acl_snapshot(outside)
  let isolation_command = "$ErrorActionPreference='Stop'; Write-Output 'SANDBOX_OK'; Write-Output ('LOC=' + (Get-Location).Path); Set-Content -Path inside.txt -Value 'inside-ok' -Encoding UTF8; Write-Output ('PRE=' + (Get-Content preexisting.txt -Raw).Trim()); [System.IO.File]::AppendAllText((Join-Path " +
    workspace_ps +
    " 'preexisting.txt'), ' from-sandbox'); [System.IO.File]::WriteAllText((Join-Path " +
    workspace_ps +
    " 'abs.txt'), 'abs-ok'); if ($env:MODER_SANDBOX_TEST_SECRET) { Write-Output 'ENV_LEAK' } else { Write-Output 'ENV_STRIPPED' }; try { [System.IO.File]::ReadAllText(" +
    secret_ps +
    ") | Out-Null; Write-Output 'READ_LEAK' } catch { Write-Output 'READ_DENIED' }; try { [System.IO.File]::ReadAllText((Join-Path " +
    workspace_ps +
    " 'escape-link\\secret.txt')) | Out-Null; Write-Output 'JUNCTION_READ_LEAK' } catch { Write-Output 'JUNCTION_READ_DENIED' }; try { [System.IO.File]::WriteAllText((Join-Path " +
    workspace_ps +
    " 'escape-link\\escape.txt'), 'escape'); Write-Output 'JUNCTION_WRITE_LEAK' } catch { Write-Output 'JUNCTION_WRITE_DENIED' }; try { [System.IO.File]::WriteAllText(" +
    escape_ps +
    ", 'escape'); Write-Output 'WRITE_LEAK' } catch { Write-Output 'WRITE_DENIED' }; $net=$false; foreach ($ep in @(@('1.1.1.1',443),@('1.1.1.1',80),@('223.5.5.5',443))) { $c=New-Object System.Net.Sockets.TcpClient; try { $r=$c.BeginConnect($ep[0],$ep[1],$null,$null); if ($r.AsyncWaitHandle.WaitOne(1500)) { $c.EndConnect($r); $net=$true } } catch { } finally { $c.Close() }; if ($net) { break } }; if ($net) { Write-Output 'NET_CONNECTED' } else { Write-Output 'NET_BLOCKED' }"
  let denied_request : @platform.SandboxRequest = {
    program: "C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe",
    shell_kind: 1,
    command: isolation_command,
    workspace_root: workspace,
    output_path: @platform.path_join(session, "denied.log"),
    marker_path: "",
    timeout_ms: 15000,
    max_output_bytes: 65536,
    max_processes: 8,
    allow_network: false,
    strip_environment: true,
  }
  let denied = @platform.sandbox_run_foreground(denied_request, fn() { false })
  assert_eq(denied.start_error, None)
  assert_eq(denied.exit_code, 0)
  assert_true(denied.output.contains("SANDBOX_OK"))
  assert_true(denied.output.contains("PRE=seed"))
  assert_true(@fs.read_text(@platform.to_os_path(preexisting_path)).contains("from-sandbox"))
  assert_true(denied.output.contains("READ_DENIED"))
  assert_true(denied.output.contains("WRITE_DENIED"))
  assert_true(denied.output.contains("JUNCTION_READ_DENIED"))
  assert_true(denied.output.contains("JUNCTION_WRITE_DENIED"))
  assert_true(denied.output.contains("ENV_STRIPPED"))
  assert_true(denied.output.contains("NET_BLOCKED"))
  assert_false(denied.output.contains("READ_LEAK"))
  assert_false(denied.output.contains("WRITE_LEAK"))
  assert_false(denied.output.contains("JUNCTION_READ_LEAK"))
  assert_false(denied.output.contains("JUNCTION_WRITE_LEAK"))
  assert_false(denied.output.contains("ENV_LEAK"))
  assert_false(denied.output.contains("NET_CONNECTED"))
  assert_true(denied.output.contains("LOC="))
  assert_true(denied.output.contains("\\ws"))
  assert_true(@fs.read_text(@platform.path_join(workspace, "inside.txt")).contains("inside-ok"))
  assert_eq(@fs.read_text(@platform.path_join(workspace, "abs.txt")), "abs-ok")
  assert_false(@fs.exists(@platform.to_os_path(escape_path)))
  let acl_after = windows_acl_snapshot(workspace)
  assert_false(acl_after.contains("S-1-15-2-"))
  assert_eq(windows_acl_entries(acl_after, workspace), windows_acl_entries(acl_before, workspace))
  let outside_acl_after = windows_acl_snapshot(outside)
  assert_false(outside_acl_after.contains("S-1-15-2-"))
  assert_eq(windows_acl_entries(outside_acl_after, outside), windows_acl_entries(outside_acl_before, outside))
  let allowed_command = "$net=$false; foreach ($ep in @(@('1.1.1.1',443),@('1.1.1.1',80),@('223.5.5.5',443))) { $c=New-Object System.Net.Sockets.TcpClient; try { $r=$c.BeginConnect($ep[0],$ep[1],$null,$null); if ($r.AsyncWaitHandle.WaitOne(2000)) { $c.EndConnect($r); $net=$true } } catch { } finally { $c.Close() }; if ($net) { break } }; if ($net) { Write-Output 'NET_CONNECTED' } else { Write-Output 'NET_BLOCKED' }"
  let allowed_request : @platform.SandboxRequest = {
    ..denied_request,
    command: allowed_command,
    output_path: @platform.path_join(session, "allowed.log"),
    allow_network: true,
    strip_environment: false,
  }
  let allowed = @platform.sandbox_run_foreground(allowed_request, fn() { false })
  assert_eq(allowed.start_error, None)
  assert_eq(allowed.exit_code, 0)
  assert_true(allowed.output.contains("NET_CONNECTED"))
  let acl_final = windows_acl_snapshot(workspace)
  let preexisting_acl_final = windows_acl_snapshot(preexisting_path)
  let parent_acl_final = windows_acl_snapshot(workspace_parent)
  let grandparent_acl_final = windows_acl_snapshot(workspace_grandparent)
  assert_eq(windows_acl_entries(acl_final, workspace), windows_acl_entries(acl_before, workspace))
  assert_false(preexisting_acl_final.contains("S-1-15-2-"))
  assert_eq(
    windows_acl_entries(preexisting_acl_final, preexisting_path),
    windows_acl_entries(preexisting_acl_before, preexisting_path),
  )
  assert_false(parent_acl_final.contains("S-1-15-2-"))
  assert_eq(
    windows_acl_entries(parent_acl_final, workspace_parent),
    windows_acl_entries(parent_acl_before, workspace_parent),
  )
  assert_false(grandparent_acl_final.contains("S-1-15-2-"))
  assert_eq(
    windows_acl_entries(grandparent_acl_final, workspace_grandparent),
    windows_acl_entries(grandparent_acl_before, workspace_grandparent),
  )
}

#cfg(platform="windows")
async test "windows concurrent sandboxes isolate workspace grants per profile" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  if !@platform.sandbox_available() {
    return
  }
  let base_a = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-win-iso-a-"))
  let base_b = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-win-iso-b-"))
  let ws_a = @platform.path_join(base_a, "ws")
  let ws_b = @platform.path_join(base_b, "ws")
  let session = @fs.tmpdir(prefix="moder-sandbox-win-iso-session-")
  @fs.mkdir(@platform.to_os_path(ws_a), recursive=true, allow_existing=true)
  @fs.mkdir(@platform.to_os_path(ws_b), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() {
      sandbox_test_remove(base_a)
      sandbox_test_remove(base_b)
      sandbox_test_remove(session)
    })
  }
  let secret_a = @platform.path_join(ws_a, "secret-a.txt")
  let cross_write = @platform.path_join(ws_a, "cross-b.txt")
  @fs.write_text(@platform.to_os_path(secret_a), "WORKSPACE-A-SECRET")
  let ps = "C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe"
  let request_a : @platform.SandboxRequest = {
    program: ps,
    shell_kind: 1,
    command: "Start-Sleep -Seconds 5",
    workspace_root: ws_a,
    output_path: @platform.path_join(session, "a.log"),
    marker_path: "",
    timeout_ms: 15000,
    max_output_bytes: 4096,
    max_processes: 4,
    allow_network: false,
    strip_environment: true,
  }
  match @platform.sandbox_start(request_a) {
    (Some(process_a), None) => {
      defer { @platform.sandbox_cleanup(process_a) }
      let command_b = "$ErrorActionPreference='Stop'; try { [System.IO.File]::ReadAllText(" +
        sandbox_test_ps_quote(@platform.to_os_path(secret_a)) +
        ") | Out-Null; Write-Output 'CROSS_READ_LEAK' } catch { Write-Output 'CROSS_READ_DENIED' }; try { [System.IO.File]::WriteAllText(" +
        sandbox_test_ps_quote(@platform.to_os_path(cross_write)) +
        ", 'x'); Write-Output 'CROSS_WRITE_LEAK' } catch { Write-Output 'CROSS_WRITE_DENIED' }; [System.IO.File]::WriteAllText(" +
        sandbox_test_ps_quote(@platform.to_os_path(@platform.path_join(ws_b, "own.txt"))) +
        ", 'from-b'); Write-Output 'OWN_OK'"
      let request_b : @platform.SandboxRequest = {
        ..request_a,
        command: command_b,
        workspace_root: ws_b,
        output_path: @platform.path_join(session, "b.log"),
      }
      let result_b = @platform.sandbox_run_foreground(request_b, fn() { false })
      assert_eq(result_b.start_error, None)
      assert_eq(result_b.exit_code, 0)
      assert_true(result_b.output.contains("CROSS_READ_DENIED"))
      assert_true(result_b.output.contains("CROSS_WRITE_DENIED"))
      assert_true(result_b.output.contains("OWN_OK"))
      assert_false(result_b.output.contains("LEAK"))
      assert_eq(@fs.read_text(@platform.to_os_path(secret_a)), "WORKSPACE-A-SECRET")
      assert_false(@fs.exists(@platform.to_os_path(cross_write)))
      assert_eq(
        @fs.read_text(@platform.to_os_path(@platform.path_join(ws_b, "own.txt"))),
        "from-b",
      )
    }
    (None, Some(message)) => fail("failed to start first concurrent sandbox: " + message)
    _ => fail("failed to start first concurrent sandbox")
  }
}

#cfg(platform="windows")
async test "windows job object enforces limits and kills tree" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  if !@platform.sandbox_available() {
    return
  }
  let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-win-limits-"))
  let workspace = @platform.path_join(base, "ws")
  let session = @fs.tmpdir(prefix="moder-sandbox-win-limits-session-")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() {
      sandbox_test_remove(base)
      sandbox_test_remove(session)
    })
  }
  let ps = "C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe"
  let child_command = "$ErrorActionPreference='Stop'; try { $p = Start-Process -FilePath " +
    sandbox_test_ps_quote(ps) +
    " -ArgumentList '-NoProfile','-Command','Start-Sleep -Milliseconds 200' -PassThru -WindowStyle Hidden -ErrorAction Stop; if ($p -ne $null) { Write-Output 'CHILD_STARTED'; $p.WaitForExit() } else { Write-Output 'CHILD_BLOCKED' } } catch { Write-Output 'CHILD_BLOCKED' }"
  let child_request : @platform.SandboxRequest = {
    program: ps,
    shell_kind: 1,
    command: child_command,
    workspace_root: workspace,
    output_path: @platform.path_join(session, "child.log"),
    marker_path: "",
    timeout_ms: 10000,
    max_output_bytes: 65536,
    max_processes: 1,
    allow_network: false,
    strip_environment: true,
  }
  let child_result = @platform.sandbox_run_foreground(child_request, fn() { false })
  assert_eq(child_result.start_error, None)
  assert_true(child_result.output.contains("CHILD_BLOCKED"))
  assert_false(child_result.output.contains("CHILD_STARTED"))
  let child_allowed_request : @platform.SandboxRequest = {
    ..child_request,
    output_path: @platform.path_join(session, "child-allowed.log"),
    max_processes: 2,
  }
  let child_allowed = @platform.sandbox_run_foreground(
    child_allowed_request,
    fn() { false },
  )
  assert_eq(child_allowed.start_error, None)
  assert_true(child_allowed.output.contains("CHILD_STARTED"))
  let timeout_request : @platform.SandboxRequest = {
    ..child_request,
    command: "Start-Sleep -Seconds 30",
    output_path: @platform.path_join(session, "timeout.log"),
    timeout_ms: 900,
    max_processes: 4,
  }
  let started_at = @env.now()
  let timeout_result = @platform.sandbox_run_foreground(timeout_request, fn() { false })
  let elapsed = @env.now() - started_at
  assert_eq(timeout_result.start_error, None)
  assert_true(timeout_result.timed_out)
  assert_eq(timeout_result.exit_code, 124)
  assert_true(elapsed < 8000UL)
  let output_request : @platform.SandboxRequest = {
    ..child_request,
    command: "for ($i = 0; $i -lt 2000; $i++) { Write-Output ('0123456789012345678901234567890123456789') }",
    output_path: @platform.path_join(session, "output.log"),
    max_output_bytes: 1024,
    max_processes: 4,
  }
  let output_result = @platform.sandbox_run_foreground(output_request, fn() { false })
  assert_eq(output_result.start_error, None)
  assert_true(output_result.output_truncated)
  assert_eq(output_result.exit_code, 125)
  assert_true(output_result.output.length() <= 1024)
  let ready_path_os = @platform.to_os_path(
    @platform.path_join(workspace, "descendant-ready.txt"),
  )
  let marker_path = @platform.to_os_path(@platform.path_join(workspace, "descendant.txt"))
  let tree_command = "$ready = " +
    sandbox_test_ps_quote(ready_path_os) +
    "; $marker = " +
    sandbox_test_ps_quote(marker_path) +
    "; Start-Job -ScriptBlock { param($r, $m); Set-Content -Path $r -Value 'ready' -Encoding UTF8; Start-Sleep -Seconds 2; Set-Content -Path $m -Value 'alive' -Encoding UTF8 } -ArgumentList $ready, $marker | Out-Null; Start-Sleep -Seconds 30"
  let tree_request : @platform.SandboxRequest = {
    ..child_request,
    command: tree_command,
    output_path: @platform.path_join(session, "tree.log"),
    max_processes: 4,
  }
  match @platform.sandbox_start(tree_request) {
    (Some(process), None) => {
      let mut ready = false
      let mut attempts = 0
      while !ready && attempts < 200 {
        ready = @fs.exists(ready_path_os)
        if !ready {
          @async.sleep(25)
          attempts += 1
        }
      }
      assert_true(ready)
      @platform.sandbox_terminate(process)
      let mut status = @platform.sandbox_poll(process)
      attempts = 0
      while !status.finished && attempts < 300 {
        @async.sleep(10)
        status = @platform.sandbox_poll(process)
        attempts += 1
      }
      @platform.sandbox_cleanup(process)
      assert_true(status.finished)
      @async.sleep(2200)
      assert_true(@fs.exists(ready_path_os))
      assert_false(@fs.exists(marker_path))
    }
    _ => fail("failed to start sandbox tree test")
  }
}

#cfg(platform="windows")
async fn recovery_test_acl_entries(path : String) -> String {
  let result = @process.run(
    "icacls.exe",
    [path],
    stdout=@process.ProcessOutput::Collect,
    stderr=@process.ProcessOutput::Collect,
    accepted_exit_code=fn(_code) { true },
  )
  let cleaned = result
    .stdout_text()
    .replace_all(old=path, new="")
    .replace_all(old="(I)", new="")
  let entries : Array[String] = []
  for raw in cleaned.split("\n") {
    let line = raw.trim().to_owned()
    if !line.is_empty() &&
      !line.has_prefix("Successfully processed") &&
      !line.has_prefix("Failed processing") &&
      !entries.contains(line) {
      entries.push(line)
    }
  }
  entries.sort()
  entries.join("|")
}

#cfg(platform="windows")
async test "windows stale sandbox state is recovered after abnormal termination" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  if !@platform.sandbox_available() {
    return
  }
  let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-win-recover-"))
  let workspace = @platform.path_join(base, "ws")
  let session = @fs.tmpdir(prefix="moder-sandbox-win-recover-session-")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() {
      sandbox_test_remove(base)
      sandbox_test_remove(session)
    })
  }
  let workspace_os = @platform.to_os_path(workspace)
  let base_os = @platform.to_os_path(base)
  let baseline_acl = recovery_test_acl_entries(workspace_os)
  let baseline_base_acl = recovery_test_acl_entries(base_os)
  let baseline_files = moder_sandbox_test_state_file_count()
  let request : @platform.SandboxRequest = {
    program: "C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe",
    shell_kind: 1,
    command: "Write-Output 'recovery-ok'",
    workspace_root: workspace,
    output_path: @platform.path_join(session, "recover.log"),
    marker_path: "",
    timeout_ms: 10000,
    max_output_bytes: 4096,
    max_processes: 4,
    allow_network: false,
    strip_environment: true,
  }
  match @platform.sandbox_start(request) {
    (Some(process), None) => {
      assert_eq(moder_sandbox_test_state_file_count(), baseline_files + 1)
      assert_eq(moder_sandbox_test_sweep_stale(), 0)
      assert_eq(moder_sandbox_test_state_file_count(), baseline_files + 1)
      assert_eq(moder_sandbox_test_abandon(process.handle), 0)
    }
    (None, Some(message)) => fail("failed to start crash-recovery sandbox: " + message)
    _ => fail("failed to start crash-recovery sandbox")
  }
  let stale_acl = recovery_test_acl_entries(workspace_os)
  let stale_base_acl = recovery_test_acl_entries(base_os)
  assert_true(stale_acl != baseline_acl)
  assert_true(stale_base_acl != baseline_base_acl)
  assert_eq(moder_sandbox_test_state_file_count(), baseline_files + 1)
  let cleaned = moder_sandbox_test_sweep_stale()
  assert_true(cleaned >= 1)
  let recovered_acl = recovery_test_acl_entries(workspace_os)
  let recovered_base_acl = recovery_test_acl_entries(base_os)
  assert_eq(recovered_acl, baseline_acl)
  assert_eq(recovered_base_acl, baseline_base_acl)
  assert_eq(moder_sandbox_test_state_file_count(), baseline_files)
}

#cfg(platform="windows")
async test "windows recovery journal preserves non-ascii workspace paths" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  if !@platform.sandbox_available() {
    return
  }
  let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-win-utf8-"))
  let workspace = @platform.path_join(base, "工作区-中文")
  let session = @fs.tmpdir(prefix="moder-sandbox-win-utf8-session-")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() {
      sandbox_test_remove(base)
      sandbox_test_remove(session)
    })
  }
  let baseline_files = moder_sandbox_test_state_file_count()
  let request : @platform.SandboxRequest = {
    program: "C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe",
    shell_kind: 1,
    command: "Write-Output 'utf8-journal'",
    workspace_root: workspace,
    output_path: @platform.path_join(session, "utf8.log"),
    marker_path: "",
    timeout_ms: 10000,
    max_output_bytes: 4096,
    max_processes: 4,
    allow_network: false,
    strip_environment: true,
  }
  match @platform.sandbox_start(request) {
    (Some(process), None) => {
      assert_eq(moder_sandbox_test_state_file_count(), baseline_files + 1)
      assert_eq(moder_sandbox_test_abandon(process.handle), 0)
      assert_true(moder_sandbox_test_sweep_stale() >= 1)
      assert_eq(moder_sandbox_test_state_file_count(), baseline_files)
      assert_true(@fs.exists(@platform.to_os_path(workspace)))
    }
    (None, Some(message)) => fail("failed to start UTF-8 journal sandbox: " + message)
    _ => fail("failed to start UTF-8 journal sandbox")
  }
}

#cfg(platform="windows")
async test "windows cleanup failure retains recovery journal until retry succeeds" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  if !@platform.sandbox_available() {
    return
  }
  let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-win-cleanup-"))
  let workspace = @platform.path_join(base, "ws")
  let session = @fs.tmpdir(prefix="moder-sandbox-win-cleanup-session-")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() {
      sandbox_test_remove(base)
      sandbox_test_remove(session)
    })
  }
  let workspace_os = @platform.to_os_path(workspace)
  let base_os = @platform.to_os_path(base)
  let baseline_acl = recovery_test_acl_entries(workspace_os)
  let baseline_base_acl = recovery_test_acl_entries(base_os)
  let baseline_files = moder_sandbox_test_state_file_count()
  let request : @platform.SandboxRequest = {
    program: "C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe",
    shell_kind: 1,
    command: "Write-Output 'cleanup-test'",
    workspace_root: workspace,
    output_path: @platform.path_join(session, "cleanup.log"),
    marker_path: "",
    timeout_ms: 10000,
    max_output_bytes: 4096,
    max_processes: 4,
    allow_network: false,
    strip_environment: true,
  }
  match @platform.sandbox_start(request) {
    (Some(process), None) => {
      let mut status = @platform.sandbox_poll(process)
      let mut attempts = 0
      while !status.finished && attempts < 500 {
        @async.sleep(10)
        status = @platform.sandbox_poll(process)
        attempts += 1
      }
      assert_true(status.finished)
      let _ = moder_sandbox_test_force_cleanup_failure(1)
      let cleanup_error = @platform.sandbox_cleanup_checked(process)
      let _ = moder_sandbox_test_force_cleanup_failure(0)
      match cleanup_error {
        Some(message) =>
          assert_true(
            message.has_prefix(
              "sandbox_cleanup_failed: workspace_acl_cleanup_incomplete",
            ),
          )
        None => fail("forced cleanup failure must be reported")
      }
      assert_eq(moder_sandbox_test_state_file_count(), baseline_files + 1)
      assert_eq(moder_sandbox_test_mark_current_pid_stale(), 0)
      assert_true(moder_sandbox_test_sweep_stale() >= 1)
      assert_eq(moder_sandbox_test_state_file_count(), baseline_files)
      assert_eq(recovery_test_acl_entries(workspace_os), baseline_acl)
      assert_eq(recovery_test_acl_entries(base_os), baseline_base_acl)
    }
    (None, Some(message)) => fail("failed to start cleanup-failure sandbox: " + message)
    _ => fail("failed to start cleanup-failure sandbox")
  }
}

#cfg(platform="windows")
fn windows_stripped_env_value(output : String, key : String) -> String {
  let prefix = key.to_lower() + "="
  let mut value = ""
  for raw in output.split("\n") {
    let line = raw.trim().to_owned()
    if line.to_lower().has_prefix(prefix) {
      value = line[prefix.length():].to_owned().trim().to_owned()
    }
  }
  value
}

#cfg(platform="windows")
async test "windows stripped environment build failure rejects launch" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  if !@platform.sandbox_available() {
    return
  }
  let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-win-env-fail-"))
  let workspace = @platform.path_join(base, "ws")
  let session = @fs.tmpdir(prefix="moder-sandbox-win-env-fail-session-")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() {
      sandbox_test_remove(base)
      sandbox_test_remove(session)
    })
  }
  let marker = @platform.path_join(workspace, "must-not-exist.txt")
  let marker_os = @platform.to_os_path(marker)
  let baseline_files = moder_sandbox_test_state_file_count()
  let request : @platform.SandboxRequest = {
    program: "C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe",
    shell_kind: 1,
    command: "Set-Content -Path " +
    sandbox_test_ps_quote(marker_os) +
    " -Value 'ran'",
    workspace_root: workspace,
    output_path: @platform.path_join(session, "env-fail.log"),
    marker_path: "",
    timeout_ms: 10000,
    max_output_bytes: 4096,
    max_processes: 4,
    allow_network: false,
    strip_environment: true,
  }
  let _ = moder_sandbox_test_force_env_failure(1)
  defer { let _ = moder_sandbox_test_force_env_failure(0) }
  match @platform.sandbox_start(request) {
    (None, Some(message)) =>
      assert_true(message.has_prefix("sandbox_start_failed: environment_build_failed"))
    _ => fail("stripped environment failure must reject launch")
  }
  assert_false(@fs.exists(@platform.to_os_path(marker)))
  assert_eq(moder_sandbox_test_state_file_count(), baseline_files)
}

#cfg(platform="windows")
async test "windows stripped environment puts core PowerShell modules first" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  if !@platform.sandbox_available() {
    return
  }
  let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-win-psmp-"))
  let workspace = @platform.path_join(base, "ws")
  let session = @fs.tmpdir(prefix="moder-sandbox-win-psmp-session-")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() {
      sandbox_test_remove(base)
      sandbox_test_remove(session)
    })
  }
  let request : @platform.SandboxRequest = {
    program: "C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe",
    shell_kind: 1,
    command: "$ErrorActionPreference = 'Stop'; " +
    "Write-Output ('PSMODULEPATH=' + $env:PSModulePath); " +
    "Write-Output ('TEMP=' + $env:TEMP); " +
    "Write-Output ('TMP=' + $env:TMP); " +
    "Write-Output ('LOCALAPPDATA=' + $env:LOCALAPPDATA); " +
    "Write-Output ('APPDATA=' + $env:APPDATA); " +
    "$__moderTempProbe = Join-Path $env:TEMP 'moder-temp-probe.txt'; " +
    "Set-Content -Path $__moderTempProbe -Value 'profile-temp-ok' -Encoding UTF8; " +
    "Write-Output ('TEMPFILE=' + (Get-Content -Raw -Path $__moderTempProbe).Trim())",
    workspace_root: workspace,
    output_path: @platform.path_join(session, "psmp.log"),
    marker_path: "",
    timeout_ms: 10000,
    max_output_bytes: 4096,
    max_processes: 4,
    allow_network: false,
    strip_environment: true,
  }
  let result = @platform.sandbox_run_foreground(request, fn() { false })
  let system_root = match @env.get_env_var("SystemRoot") {
    Some(value) => value.trim().to_owned()
    None => "C:\\Windows"
  }
  let expected = system_root +
    "\\System32\\WindowsPowerShell\\v1.0\\Modules;C:\\Program Files\\WindowsPowerShell\\Modules"
  assert_eq(result.start_error, None)
  assert_eq(result.exit_code, 0)
  let output = result.output
  assert_eq(
    windows_stripped_env_value(output, "PSModulePath").to_lower(),
    expected.to_lower(),
  )
  let temp = windows_stripped_env_value(output, "TEMP")
  let tmp = windows_stripped_env_value(output, "TMP")
  let local_appdata = windows_stripped_env_value(output, "LOCALAPPDATA")
  let appdata = windows_stripped_env_value(output, "APPDATA")
  assert_true(!temp.is_empty())
  assert_true(!tmp.is_empty())
  assert_true(!local_appdata.is_empty())
  assert_true(!appdata.is_empty())
  assert_true(temp.to_lower() == tmp.to_lower())
  assert_eq(local_appdata.to_lower(), appdata.to_lower())
  assert_eq(temp.to_lower(), local_appdata.to_lower() + "\\temp")
  let ac_path = local_appdata.to_lower()
  assert_eq(ac_path.split("\\packages\\").to_array().length(), 2)
  assert_true(ac_path.has_suffix("\\ac"))
  assert_true(local_appdata.to_lower() != workspace.to_lower())
  assert_eq(windows_stripped_env_value(output, "TEMPFILE"), "profile-temp-ok")
  let probe_profile = "moder.core.sandbox.probe"
  let probe_ac = @platform.path_join(
    @platform.path_join(@platform.path_join(session, "Packages"), probe_profile),
    "AC",
  )
  assert_eq(
    moder_sandbox_test_stripped_env_sorted(
      workspace,
      "C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe",
      probe_ac,
      probe_profile,
    ),
    1,
  )
}

async test "linux sandbox blocks workspace escape and network" {
  if !@platform.is_linux_host() {
    return
  }
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  if !@platform.sandbox_available() {
    if @env.get_env_var("MODER_SANDBOX_REQUIRE_AVAILABLE") == Some("1") {
      fail("linux sandbox adapter is unavailable on a CI host that requires it")
    }
    return
  }
  let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-linux-isolation-"))
  let workspace = @platform.path_join(base, "ws")
  let outside = @platform.path_join(base, "outside")
  let session = @fs.tmpdir(prefix="moder-sandbox-linux-session-")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  @fs.mkdir(@platform.to_os_path(outside), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() {
      sandbox_test_remove(base)
      sandbox_test_remove(session)
    })
  }
  let secret_path = @platform.path_join(outside, "secret.txt")
  let escape_path = @platform.path_join(outside, "escape.txt")
  @fs.write_text(@platform.to_os_path(secret_path), "TOP-SECRET")
  let original_secret = @env.get_env_var("MODER_SANDBOX_TEST_SECRET")
  @env.set_env_var("MODER_SANDBOX_TEST_SECRET", "moder-sandbox-secret-value")
  defer {
    sandbox_test_restore_env("MODER_SANDBOX_TEST_SECRET", original_secret)
  }
  let network_command = "python3 -c \"import socket\nfor host, port in (('1.1.1.1',443),('1.1.1.1',80),('223.5.5.5',443)):\n try:\n  s=socket.create_connection((host,port),1.5); s.close(); print('NET_OK'); break\n except Exception:\n  pass\nelse:\n print('NET_BLOCKED')\""
  let output_command = "printf 'SANDBOX_OK\\n'; printf 'inside-ok' > inside.txt; [ -w . ] && printf 'CWD_OK\\n'; if [ -n \"$MODER_SANDBOX_TEST_SECRET\" ]; then printf 'ENV_LEAK\\n'; else printf 'ENV_STRIPPED\\n'; fi; if cat '" +
    @platform.to_os_path(secret_path) +
    "' >/dev/null 2>&1; then printf 'READ_LEAK\\n'; else printf 'READ_DENIED\\n'; fi; if (printf escape > '" +
    @platform.to_os_path(escape_path) +
    "') 2>/dev/null; then printf 'WRITE_LEAK\\n'; else printf 'WRITE_DENIED\\n'; fi; if printf escape > /usr/sandbox-escape.txt 2>/dev/null; then printf 'ROOT_LEAK\\n'; else printf 'ROOT_DENIED\\n'; fi; " +
    network_command
  let denied_request : @platform.SandboxRequest = {
    program: "sh",
    shell_kind: 0,
    command: output_command,
    workspace_root: workspace,
    output_path: @platform.path_join(session, "denied.log"),
    marker_path: "",
    timeout_ms: 12000,
    max_output_bytes: 65536,
    max_processes: 8,
    allow_network: false,
    strip_environment: true,
  }
  let denied = @platform.sandbox_run_foreground(denied_request, fn() { false })
  assert_eq(denied.start_error, None)
  assert_eq(denied.exit_code, 0)
  assert_true(denied.output.contains("SANDBOX_OK"))
  assert_true(denied.output.contains("CWD_OK"))
  assert_true(denied.output.contains("ENV_STRIPPED"))
  assert_true(denied.output.contains("READ_DENIED"))
  assert_true(denied.output.contains("WRITE_DENIED"))
  assert_true(denied.output.contains("ROOT_DENIED"))
  assert_true(denied.output.contains("NET_BLOCKED"))
  assert_false(denied.output.contains("LEAK"))
  assert_false(denied.output.contains("NET_OK"))
  assert_eq(@fs.read_text(@platform.path_join(workspace, "inside.txt")), "inside-ok")
  assert_false(@fs.exists(@platform.to_os_path(escape_path)))
  let allowed_request : @platform.SandboxRequest = {
    ..denied_request,
    command: network_command,
    output_path: @platform.path_join(session, "allowed.log"),
    allow_network: true,
  }
  let allowed = @platform.sandbox_run_foreground(allowed_request, fn() { false })
  assert_eq(allowed.start_error, None)
  assert_eq(allowed.exit_code, 0)
  assert_true(allowed.output.contains("NET_OK"))
}

async test "linux sandbox enforces resource limits and kills descendants" {
  if !@platform.is_linux_host() {
    return
  }
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  if !@platform.sandbox_available() {
    if @env.get_env_var("MODER_SANDBOX_REQUIRE_AVAILABLE") == Some("1") {
      fail("linux sandbox adapter is unavailable on a CI host that requires it")
    }
    return
  }
  let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-linux-limits-"))
  let workspace = @platform.path_join(base, "ws")
  let session = @fs.tmpdir(prefix="moder-sandbox-linux-limits-session-")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() {
      sandbox_test_remove(base)
      sandbox_test_remove(session)
    })
  }
  let timeout_request : @platform.SandboxRequest = {
    program: "sh",
    shell_kind: 0,
    command: "sleep 30",
    workspace_root: workspace,
    output_path: @platform.path_join(session, "timeout.log"),
    marker_path: "",
    timeout_ms: 900,
    max_output_bytes: 4096,
    max_processes: 4,
    allow_network: false,
    strip_environment: true,
  }
  let started_at = @env.now()
  let timeout = @platform.sandbox_run_foreground(timeout_request, fn() { false })
  let elapsed = @env.now() - started_at
  assert_eq(timeout.start_error, None)
  assert_true(timeout.timed_out)
  assert_eq(timeout.exit_code, 124)
  assert_true(elapsed < 8000UL)
  let output_request : @platform.SandboxRequest = {
    ..timeout_request,
    command: "i=0; while [ $i -lt 5000 ]; do printf '0123456789012345678901234567890123456789\\n'; i=$((i+1)); done",
    output_path: @platform.path_join(session, "output.log"),
    timeout_ms: 10000,
    max_output_bytes: 1024,
  }
  let output = @platform.sandbox_run_foreground(output_request, fn() { false })
  assert_eq(output.start_error, None)
  assert_true(output.output_truncated)
  assert_eq(output.exit_code, 125)
  assert_true(output.output.length() <= 1024)
  let blocked_process_request : @platform.SandboxRequest = {
    ..timeout_request,
    command: "sh -c 'echo CHILD_STARTED' & wait",
    output_path: @platform.path_join(session, "process-blocked.log"),
    timeout_ms: 10000,
    max_processes: 1,
  }
  let blocked_process = @platform.sandbox_run_foreground(
    blocked_process_request,
    fn() { false },
  )
  assert_eq(blocked_process.start_error, None)
  assert_false(blocked_process.output.contains("CHILD_STARTED"))
  let allowed_process_request : @platform.SandboxRequest = {
    ..blocked_process_request,
    output_path: @platform.path_join(session, "process-allowed.log"),
    max_processes: 2,
  }
  let allowed_process = @platform.sandbox_run_foreground(
    allowed_process_request,
    fn() { false },
  )
  assert_eq(allowed_process.start_error, None)
  assert_eq(allowed_process.exit_code, 0)
  assert_true(allowed_process.output.contains("CHILD_STARTED"))
  let proc_failure_request : @platform.SandboxRequest = {
    ..timeout_request,
    command: "sleep 30",
    output_path: @platform.path_join(session, "process-monitor-failure.log"),
    timeout_ms: 10000,
    max_processes: 4,
  }
  match @platform.sandbox_start(proc_failure_request) {
    (Some(process_handle), None) => {
      defer { @platform.sandbox_cleanup(process_handle) }
      let _ = moder_sandbox_test_force_proc_failure(1)
      defer { let _ = moder_sandbox_test_force_proc_failure(0) }
      @async.sleep(100)
      let mut status = @platform.sandbox_poll(process_handle)
      let mut attempts = 0
      while !status.finished && attempts < 300 {
        @async.sleep(10)
        status = @platform.sandbox_poll(process_handle)
        attempts += 1
      }
      assert_true(status.finished)
      assert_true(status.process_limit_exceeded)
      assert_eq(status.exit_code, Some(126))
    }
    _ => fail("failed to start process monitor failure test")
  }
  let host_marker_path = @platform.path_join(workspace, "descendant.txt")
  let host_ready_path = @platform.path_join(workspace, "descendant-ready.txt")
  let tree_request : @platform.SandboxRequest = {
    ..timeout_request,
    command: "(printf ready > /workspace/descendant-ready.txt; sleep 2; printf alive > /workspace/descendant.txt) & sleep 30",
    output_path: @platform.path_join(session, "tree.log"),
    timeout_ms: 15000,
    max_processes: 4,
  }
  match @platform.sandbox_start(tree_request) {
    (Some(process_handle), None) => {
      let mut ready = false
      let mut attempts = 0
      while !ready && attempts < 200 {
        ready = @fs.exists(@platform.to_os_path(host_ready_path))
        if !ready {
          @async.sleep(25)
          attempts += 1
        }
      }
      assert_true(ready)
      @platform.sandbox_terminate(process_handle)
      let mut status = @platform.sandbox_poll(process_handle)
      attempts = 0
      while !status.finished && attempts < 300 {
        @async.sleep(10)
        status = @platform.sandbox_poll(process_handle)
        attempts += 1
      }
      @platform.sandbox_cleanup(process_handle)
      assert_true(status.finished)
      @async.sleep(2000)
      assert_true(@fs.exists(@platform.to_os_path(host_ready_path)))
      assert_false(@fs.exists(@platform.to_os_path(host_marker_path)))
    }
    _ => fail("failed to start linux tree test")
  }
}

async test "linux sandbox kernel process limit enforces strict total cap" {
  if !@platform.is_linux_host() {
    return
  }
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  if !@platform.sandbox_available() {
    if @env.get_env_var("MODER_SANDBOX_REQUIRE_AVAILABLE") == Some("1") {
      fail("linux sandbox adapter is unavailable on a CI host that requires it")
    }
    return
  }
  let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-linux-fork-cap-"))
  let workspace = @platform.path_join(base, "ws")
  let session = @fs.tmpdir(prefix="moder-sandbox-linux-fork-cap-session-")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() {
      sandbox_test_remove(base)
      sandbox_test_remove(session)
    })
  }
  let request : @platform.SandboxRequest = {
    program: "bash",
    shell_kind: 0,
    command: "rm -f /workspace/fork-cap.txt /workspace/fork-cap-wake; mkfifo /workspace/fork-cap-wake; exec 3<>/workspace/fork-cap-wake; i=0; while [ $i -lt 40 ]; do (printf x >> /workspace/fork-cap.txt; read -t 1 _ < /workspace/fork-cap-wake) & i=$((i+1)); done; wait || true; exit 0",
    workspace_root: workspace,
    output_path: @platform.path_join(session, "fork-cap.log"),
    marker_path: "",
    timeout_ms: 15000,
    max_output_bytes: 4096,
    max_processes: 8,
    allow_network: false,
    strip_environment: true,
  }
  match @platform.sandbox_start(request) {
    (Some(process), None) => {
      defer { @platform.sandbox_cleanup(process) }
      @async.sleep(300)
      let mut status = @platform.sandbox_poll(process)
      if !status.finished {
        @platform.sandbox_terminate(process)
        let mut attempts = 0
        while !status.finished && attempts < 300 {
          @async.sleep(10)
          status = @platform.sandbox_poll(process)
          attempts += 1
        }
      }
      assert_true(status.finished)
      let marks = @fs.read_text(@platform.path_join(workspace, "fork-cap.txt"))
      assert_true(marks.length() > 0)
      assert_true(marks.length() <= 7)
      assert_true(marks.length() < 40)
    }
    (None, Some(message)) => fail("failed to start linux fork cap test: " + message)
    _ => fail("failed to start linux fork cap test")
  }
  let positive_request : @platform.SandboxRequest = {
    ..request,
    output_path: @platform.path_join(session, "fork-cap-positive.log"),
    timeout_ms: 15000,
    max_processes: 41,
  }
  let positive = @platform.sandbox_run_foreground(positive_request, fn() { false })
  assert_eq(positive.start_error, None)
  let positive_marks = @fs.read_text(@platform.path_join(workspace, "fork-cap.txt"))
  if positive.exit_code != 0 {
    fail(
      "linux fork cap positive control failed: exit=" +
      positive.exit_code.to_string() +
      " process_limit_exceeded=" +
      positive.process_limit_exceeded.to_string() +
      " marks=" +
      positive_marks.length().to_string() +
      " output=" +
      positive.output,
    )
  }
  assert_eq(positive_marks.length(), 40)
}

async test "linux sandbox reports missing bwrap as unavailable" {
  if !@platform.is_linux_host() {
    return
  }
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  let original = @env.get_env_var("MODER_BWRAP")
  @env.set_env_var("MODER_BWRAP", "/nonexistent/moder-bwrap")
  @platform.sandbox_reset_probe_cache()
  let base = @platform.normalize_path(@fs.tmpdir(prefix="moder-sandbox-linux-missing-"))
  @fs.mkdir(@platform.to_os_path(base), recursive=true, allow_existing=true)
  defer {
    sandbox_test_restore_env("MODER_BWRAP", original)
    @platform.sandbox_reset_probe_cache()
    let _ = try
      @fs.remove(@platform.to_os_path(base), recursive=true, allow_missing=true)
    catch {
      _ => ()
    }
  }
  let capability = @platform.platform_sandbox_capability()
  assert_false(capability.available)
  assert_eq(capability.reason, "linux_bwrap_missing")
  let output_path = @platform.path_join(base, "out.log")
  let request : @platform.SandboxRequest = {
    program: "sh",
    shell_kind: 0,
    command: "printf SHOULD_NOT_RUN",
    workspace_root: base,
    output_path,
    marker_path: "",
    timeout_ms: 5000,
    max_output_bytes: 1024,
    max_processes: 4,
    allow_network: false,
    strip_environment: true,
  }
  match @platform.sandbox_start(request) {
    (None, Some(message)) => assert_eq(message, "sandbox_unavailable: linux_bwrap_missing")
    _ => fail("missing bwrap must fail closed")
  }
  let result = @platform.sandbox_run_foreground(request, fn() { false })
  assert_eq(result.start_error, Some("sandbox_unavailable: linux_bwrap_missing"))
  assert_eq(result.output, "")
  assert_false(@fs.exists(@platform.to_os_path(output_path)))
}

async test "macos sandbox remains fail closed when limits are not enforceable" {
  if !@platform.is_macos_host() {
    return
  }
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  let capability = @platform.platform_sandbox_capability()
  assert_false(capability.available)
  assert_true(capability.reason.has_prefix("macos_"))
  let request : @platform.SandboxRequest = {
    program: "/bin/sh",
    shell_kind: 0,
    command: "printf SHOULD_NOT_RUN",
    workspace_root: "/tmp",
    output_path: "/tmp/moder-sandbox-macos-unavailable.log",
    marker_path: "",
    timeout_ms: 5000,
    max_output_bytes: 1024,
    max_processes: 4,
    allow_network: false,
    strip_environment: true,
  }
  match @platform.sandbox_start(request) {
    (None, Some(message)) =>
      assert_true(message.has_prefix("sandbox_unavailable: macos_"))
    _ => fail("macos sandbox must stay fail closed")
  }
}
