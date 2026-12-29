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
extern "C" fn moder_sandbox_test_env_variant(variant : Int32) -> Int32 =
  "moder_sandbox_test_env_variant"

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
    timeout_ms: 45000,
    max_output_bytes: 65536,
    max_processes: 8,
    allow_network: false,
    strip_environment: true,
  }
  let denied_started = @env.now()
  let denied = @platform.sandbox_run_foreground(denied_request, fn() { false })
  println(
    "DEBUG denied elapsed_ms=" +
    (@env.now() - denied_started).to_string() +
    " exit=" +
    denied.exit_code.to_string() +
    " timed_out=" +
    denied.timed_out.to_string() +
    " start_error=" +
    (match denied.start_error {
      Some(message) => message
      None => "none"
    }) +
    " output=" +
    denied.output,
  )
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
    timeout_ms: 45000,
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
      let b_started = @env.now()
      let result_b = @platform.sandbox_run_foreground(request_b, fn() { false })
      println(
        "DEBUG concurrent b elapsed_ms=" +
        (@env.now() - b_started).to_string() +
        " exit=" +
        result_b.exit_code.to_string() +
        " timed_out=" +
        result_b.timed_out.to_string() +
        " output=" +
        result_b.output,
      )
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
    timeout_ms: 30000,
    max_output_bytes: 65536,
    max_processes: 1,
    allow_network: false,
    strip_environment: true,
  }
  let child_started = @env.now()
  let child_result = @platform.sandbox_run_foreground(child_request, fn() { false })
  println(
    "DEBUG child elapsed_ms=" +
    (@env.now() - child_started).to_string() +
    " exit=" +
    child_result.exit_code.to_string() +
    " timed_out=" +
    child_result.timed_out.to_string() +
    " output=" +
    child_result.output,
  )
  assert_eq(child_result.start_error, None)
  assert_true(child_result.output.contains("CHILD_BLOCKED"))
  assert_false(child_result.output.contains("CHILD_STARTED"))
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
  assert_true(output_result.output.length() <= 1024 * 4)
  let marker_path = @platform.to_os_path(@platform.path_join(workspace, "descendant.txt"))
  let tree_command = "Start-Job -ScriptBlock { Start-Sleep -Seconds 2; Set-Content -Path " +
    sandbox_test_ps_quote(marker_path) +
    " -Value 'alive' } | Out-Null; Start-Sleep -Seconds 30"
  let tree_request : @platform.SandboxRequest = {
    ..child_request,
    command: tree_command,
    output_path: @platform.path_join(session, "tree.log"),
    max_processes: 4,
  }
  match @platform.sandbox_start(tree_request) {
    (Some(process), None) => {
      @async.sleep(450)
      @platform.sandbox_terminate(process)
      let mut status = @platform.sandbox_poll(process)
      let mut attempts = 0
      while !status.finished && attempts < 300 {
        @async.sleep(10)
        status = @platform.sandbox_poll(process)
        attempts += 1
      }
      @platform.sandbox_cleanup(process)
      assert_true(status.finished)
      @async.sleep(2200)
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
  let baseline_files = moder_sandbox_test_state_file_count()
  let request : @platform.SandboxRequest = {
    program: "C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe",
    shell_kind: 1,
    command: "Set-Content -Path $env:TEMP\\must-not-exist.txt -Value 'ran'",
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
async test "windows sandbox diagnostic environment" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  if !@platform.sandbox_available() {
    return
  }
  let workspace = @platform.normalize_path(
    @fs.tmpdir(prefix="moder-sandbox-diag-"),
  )
  let session = @fs.tmpdir(prefix="moder-sandbox-diag-session-")
  @fs.mkdir(@platform.to_os_path(workspace), recursive=true, allow_existing=true)
  defer {
    @async.protect_from_cancel(async fn() {
      sandbox_test_remove(workspace)
      sandbox_test_remove(session)
    })
  }
  let detail_command = "$ErrorActionPreference='Continue'; " +
    "[Console]::WriteLine('PS=' + $PSVersionTable.PSVersion.ToString() + ' EDITION=' + $PSVersionTable.PSEdition + ' LANG=' + $ExecutionContext.SessionState.LanguageMode); " +
    "[Console]::WriteLine('ENV PSModulePath=' + [Environment]::GetEnvironmentVariable('PSModulePath')); " +
    "[Console]::WriteLine('ENV PATH=' + [Environment]::GetEnvironmentVariable('PATH')); " +
    "[Console]::WriteLine('ENV PATHEXT=' + [Environment]::GetEnvironmentVariable('PATHEXT')); " +
    "[Console]::WriteLine('ENV APPDATA=' + [Environment]::GetEnvironmentVariable('APPDATA')); " +
    "[Console]::WriteLine('ENV USERPROFILE=' + [Environment]::GetEnvironmentVariable('USERPROFILE')); " +
    "[Console]::WriteLine('ENV HOMEDRIVE=' + [Environment]::GetEnvironmentVariable('HOMEDRIVE') + ' HOMEPATH=' + [Environment]::GetEnvironmentVariable('HOMEPATH')); " +
    "[Console]::WriteLine('ENV COMPUTERNAME=' + [Environment]::GetEnvironmentVariable('COMPUTERNAME') + ' USERNAME=' + [Environment]::GetEnvironmentVariable('USERNAME')); " +
    "[Console]::WriteLine('ENV PROCESSOR_ARCHITECTURE=' + [Environment]::GetEnvironmentVariable('PROCESSOR_ARCHITECTURE') + ' NUMBER_OF_PROCESSORS=' + [Environment]::GetEnvironmentVariable('NUMBER_OF_PROCESSORS')); " +
    "try { Import-Module Microsoft.PowerShell.Management -ErrorAction Stop; [Console]::WriteLine('IMPORT_MGMT=OK') } catch { [Console]::WriteLine('IMPORT_MGMT_ERR=' + $_.Exception.GetType().FullName + ':' + $_.Exception.Message) }; " +
    "try { Import-Module 'C:/Windows/System32/WindowsPowerShell/v1.0/Modules/Microsoft.PowerShell.Management/Microsoft.PowerShell.Management.psd1' -ErrorAction Stop; [Console]::WriteLine('LOAD_MGMT=OK') } catch { [Console]::WriteLine('LOAD_MGMT_ERR=' + $_.Exception.GetType().FullName + ':' + $_.Exception.Message) }; " +
    "Write-Output 'CMDLET_WRITE_OUTPUT_OK'"
  let request : @platform.SandboxRequest = {
    program: "C:/Windows/System32/WindowsPowerShell/v1.0/powershell.exe",
    shell_kind: 1,
    command: detail_command,
    workspace_root: workspace,
    output_path: @platform.path_join(session, "diag.log"),
    marker_path: "",
    timeout_ms: 45000,
    max_output_bytes: 65536,
    max_processes: 8,
    allow_network: false,
    strip_environment: true,
  }
  let names : Array[String] = [
    "sorted",
    "parentPSModulePath",
    "parentProfileVars",
    "parentPath",
    "parentExtras",
    "allParent",
  ]
  let variants : Array[Int32] = [0, 1, 2, 4, 8, 15]
  let mut index = 0
  let mut sorted_fixed = false
  while index < variants.length() {
    if index > 0 && sorted_fixed {
      break
    }
    let variant = variants[index]
    let _ = moder_sandbox_test_env_variant(variant)
    let started = @env.now()
    let result = @platform.sandbox_run_foreground(
      {
        ..request,
        command: if variant == 0 {
          detail_command
        } else {
          "Write-Output 'OUT_OK'"
        },
        output_path: @platform.path_join(
          session,
          "variant-" + index.to_string() + ".log",
        ),
      },
      fn() { false },
    )
    let _ = moder_sandbox_test_env_variant(0)
    println(
      "DEBUG variant " +
      names[index] +
      " elapsed_ms=" +
      (@env.now() - started).to_string() +
      " exit=" +
      result.exit_code.to_string() +
      " timed_out=" +
      result.timed_out.to_string() +
      " output=" +
      result.output,
    )
    if variant == 0 && result.exit_code == 0 &&
      result.output.contains("CMDLET_WRITE_OUTPUT_OK") {
      sorted_fixed = true
    }
    index = index + 1
  }
  let inherited_started = @env.now()
  let inherited = @platform.sandbox_run_foreground(
    {
      ..request,
      strip_environment: false,
      output_path: @platform.path_join(session, "diag-inherited.log"),
    },
    fn() { false },
  )
  println(
    "DEBUG diag inherited elapsed_ms=" +
    (@env.now() - inherited_started).to_string() +
    " exit=" +
    inherited.exit_code.to_string() +
    " timed_out=" +
    inherited.timed_out.to_string() +
    " output=" +
    inherited.output,
  )
}

#cfg(platform="linux")
async test "linux sandbox blocks workspace escape and network" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  if !@platform.sandbox_available() {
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

#cfg(platform="linux")
async test "linux sandbox enforces resource limits and kills descendants" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  if !@platform.sandbox_available() {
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
  assert_true(output.output.length() <= 2048)
  let process_request : @platform.SandboxRequest = {
    ..timeout_request,
    command: "sleep 30 & sleep 30 & wait",
    output_path: @platform.path_join(session, "process.log"),
    timeout_ms: 10000,
    max_processes: 2,
  }
  let process = @platform.sandbox_run_foreground(process_request, fn() { false })
  assert_eq(process.start_error, None)
  assert_true(process.process_limit_exceeded)
  assert_eq(process.exit_code, 126)
  let burst_request : @platform.SandboxRequest = {
    ..timeout_request,
    command: "i=0; while [ $i -lt 40 ]; do sleep 1 & i=$((i+1)); done; wait",
    output_path: @platform.path_join(session, "burst.log"),
    timeout_ms: 10000,
    max_processes: 4,
  }
  let burst_started = @env.now()
  let burst = @platform.sandbox_run_foreground(burst_request, fn() { false })
  let burst_elapsed = @env.now() - burst_started
  assert_eq(burst.start_error, None)
  assert_true(burst.process_limit_exceeded)
  assert_eq(burst.exit_code, 126)
  assert_true(burst_elapsed < 5000UL)
  let host_marker_path = @platform.path_join(workspace, "descendant.txt")
  let tree_request : @platform.SandboxRequest = {
    ..timeout_request,
    command: "(sleep 2; printf alive > /workspace/descendant.txt) & sleep 30",
    output_path: @platform.path_join(session, "tree.log"),
    timeout_ms: 15000,
    max_processes: 4,
  }
  match @platform.sandbox_start(tree_request) {
    (Some(process_handle), None) => {
      @async.sleep(450)
      @platform.sandbox_terminate(process_handle)
      let mut status = @platform.sandbox_poll(process_handle)
      let mut attempts = 0
      while !status.finished && attempts < 300 {
        @async.sleep(10)
        status = @platform.sandbox_poll(process_handle)
        attempts += 1
      }
      @platform.sandbox_cleanup(process_handle)
      assert_true(status.finished)
      @async.sleep(2000)
      assert_false(@fs.exists(@platform.to_os_path(host_marker_path)))
    }
    _ => fail("failed to start linux tree test")
  }
}

#cfg(platform="linux")
async test "linux sandbox kernel process limit caps a fork burst without polling" {
  sandbox_test_lock.acquire()
  defer { sandbox_test_lock.release() }
  if !@platform.sandbox_available() {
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
    program: "sh",
    shell_kind: 0,
    command: "rm -f /workspace/fork-cap.txt; i=0; while [ $i -lt 40 ]; do (printf x >> /workspace/fork-cap.txt; sleep 5) & i=$((i+1)); done; wait",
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
      @async.sleep(800)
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
      assert_true(marks.length() <= 8)
      assert_true(marks.length() < 40)
    }
    (None, Some(message)) => fail("failed to start linux fork cap test: " + message)
    _ => fail("failed to start linux fork cap test")
  }
}

#cfg(platform="linux")
async test "linux sandbox reports missing bwrap as unavailable" {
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

#cfg(platform="macos")
async test "macos sandbox remains fail closed when limits are not enforceable" {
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
