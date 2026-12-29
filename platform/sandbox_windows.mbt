fn windows_sandbox_capability(probe : Int) -> SandboxCapability {
  if probe == 0 {
    { available: true, kind: "windows-appcontainer", reason: "" }
  } else if probe == -1 {
    {
      available: false,
      kind: "windows-appcontainer",
      reason: "windows_appcontainer_api_unavailable",
    }
  } else if probe == -2 {
    {
      available: false,
      kind: "windows-appcontainer",
      reason: "windows_appcontainer_profile_unavailable",
    }
  } else {
    {
      available: false,
      kind: "windows-appcontainer",
      reason: "windows_appcontainer_probe_failed",
    }
  }
}

fn windows_sandbox_start_error(code : Int32) -> String {
  match code {
    -1 => "sandbox_start_failed: sandbox_slot_exhausted"
    -2 => "sandbox_invalid_process_limit"
    -3 => "sandbox_request_invalid"
    -4 => "sandbox_start_failed: adapter_api_unavailable"
    -5 => "sandbox_start_failed: appcontainer_profile_failed"
    -6 => "sandbox_start_failed: workspace_acl_grant_failed"
    -7 => "sandbox_start_failed: pipe_failed"
    -8 => "sandbox_start_failed: output_file_failed"
    -9 => "sandbox_start_failed: job_object_failed"
    -10 => "sandbox_start_failed: job_limit_failed"
    -11 => "sandbox_start_failed: attribute_list_failed"
    -12 => "sandbox_start_failed: security_capabilities_failed"
    -13 => "sandbox_start_failed: handle_list_failed"
    -14 => "sandbox_start_failed: process_creation_failed"
    -15 => "sandbox_start_failed: job_assignment_failed"
    -16 => "sandbox_start_failed: workspace_cwd_link_failed"
    -17 => "sandbox_start_failed: process_resume_failed"
    -18 => "sandbox_start_failed: recovery_journal_failed"
    -19 => "sandbox_start_failed: environment_build_failed"
    _ => "sandbox_start_failed: code_" + code.to_int().to_string()
  }
}

async fn resolve_windows_sandbox_shell() -> ShellSpec {
  let system_root = match @env.get_env_var("SystemRoot") {
    Some(value) if !value.trim().is_empty() => value.trim().to_owned()
    _ => "C:/Windows"
  }
  let program = normalize_path(
    system_root + "/System32/WindowsPowerShell/v1.0/powershell.exe",
  )
  let exists = try @fs.exists(to_os_path(program)) catch { _ => false }
  if exists {
    return {
      program,
      args_prefix: ["-NoLogo", "-NoProfile", "-Command"],
    }
  }
  {
    program: "powershell.exe",
    args_prefix: ["-NoLogo", "-NoProfile", "-Command"],
  }
}
