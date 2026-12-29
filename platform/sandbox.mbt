pub(all) struct SandboxCapability {
  available : Bool
  kind : String
  reason : String
}

pub(all) struct SandboxRequest {
  program : String
  shell_kind : Int
  command : String
  workspace_root : String
  output_path : String
  marker_path : String
  timeout_ms : Int
  max_output_bytes : Int
  max_processes : Int
  allow_network : Bool
  strip_environment : Bool
}

pub(all) struct SandboxProcess {
  handle : Int32
  pid : Int32
}

pub(all) struct SandboxStatus {
  finished : Bool
  timed_out : Bool
  output_truncated : Bool
  process_limit_exceeded : Bool
  cancelled : Bool
  exit_code : Int?
}

extern "C" fn moder_sandbox_probe() -> Int32 = "moder_sandbox_probe"

extern "C" fn moder_sandbox_probe_error() -> Int32 = "moder_sandbox_probe_error"

extern "C" fn moder_sandbox_reset_probe() -> Unit = "moder_sandbox_reset_probe"

extern "C" fn moder_sandbox_start_error() -> Int32 = "moder_sandbox_start_error"

extern "C" fn moder_sandbox_pid(handle : Int32) -> Int32 = "moder_sandbox_pid"

extern "C" fn moder_sandbox_poll(handle : Int32) -> Int32 = "moder_sandbox_poll"

extern "C" fn moder_sandbox_exit_code(handle : Int32) -> Int32 = "moder_sandbox_exit_code"

extern "C" fn moder_sandbox_terminate(handle : Int32) -> Int32 =
  "moder_sandbox_terminate"

extern "C" fn moder_sandbox_cleanup(handle : Int32) -> Int32 = "moder_sandbox_cleanup"

extern "C" fn moder_sandbox_ready(handle : Int32, wait_ms : Int32) -> Int32 = "moder_sandbox_ready"

extern "C" fn moder_sandbox_confirm(handle : Int32) -> Int32 = "moder_sandbox_confirm"

#borrow(program, command, workspace_root, output_path, marker_path)
extern "C" fn moder_sandbox_start_ffi(
  program : String,
  shell_kind : Int32,
  command : String,
  workspace_root : String,
  output_path : String,
  marker_path : String,
  timeout_ms : Int32,
  max_output_bytes : Int32,
  max_processes : Int32,
  allow_network : Int32,
  strip_environment : Int32,
) -> Int32 = "moder_sandbox_start"

fn sandbox_forced_unavailable() -> Bool {
  match @env.get_env_var("MODER_SANDBOX_FORCE_UNAVAILABLE") {
    Some(value) =>
      match value.trim().to_lower() {
        "1" | "true" | "yes" | "on" => true
        _ => false
      }
    None => false
  }
}

pub fn is_macos_host() -> Bool {
  match @async.platform {
    @types.Platform::MacOS => true
    _ => false
  }
}

pub fn is_linux_host() -> Bool {
  match @async.platform {
    @types.Platform::Linux => true
    _ => false
  }
}

fn sandbox_adapter_kind() -> String {
  if is_windows() {
    "windows-appcontainer"
  } else if is_macos_host() {
    "macos-seatbelt"
  } else if is_linux_host() {
    "linux-bubblewrap"
  } else {
    "unsupported"
  }
}

fn sandbox_capability(available : Bool, reason : String) -> SandboxCapability {
  { available, kind: sandbox_adapter_kind(), reason }
}

pub fn platform_sandbox_capability() -> SandboxCapability {
  if sandbox_forced_unavailable() {
    return sandbox_capability(false, "sandbox_disabled_by_environment")
  }
  let probe = moder_sandbox_probe()
  if is_windows() {
    windows_sandbox_capability(probe)
  } else if is_macos_host() {
    macos_sandbox_capability(probe)
  } else if is_linux_host() {
    linux_sandbox_capability(probe)
  } else {
    sandbox_capability(false, "unsupported_platform")
  }
}

pub fn sandbox_available() -> Bool {
  platform_sandbox_capability().available
}

pub fn sandbox_unavailable_reason() -> String {
  platform_sandbox_capability().reason
}

pub fn sandbox_capability_json() -> Json {
  let capability = platform_sandbox_capability()
  let fields = Map([
    ("available", Json::boolean(capability.available)),
    ("kind", Json::string(capability.kind)),
    ("reason", Json::string(capability.reason)),
  ])
  if capability.available {
    if is_windows() {
      fields.set("processLimitMode", Json::string("hard"))
    } else if is_macos_host() || is_linux_host() {
      fields.set("processLimitMode", Json::string("supervised"))
    }
  }
  Json::object(fields)
}

pub async fn resolve_sandbox_shell() -> ShellSpec {
  if is_windows() {
    resolve_windows_sandbox_shell()
  } else {
    resolve_shell()
  }
}

pub fn sandbox_probe_error_code() -> Int {
  moder_sandbox_probe_error().to_int()
}

pub fn sandbox_reset_probe_cache() -> Unit {
  moder_sandbox_reset_probe()
}

pub fn sandbox_policy_violation(
  filesystem : String,
  network : String,
  process : String,
  environment : String,
) -> String? {
  if filesystem != "workspace" {
    return Some("filesystem must be workspace for platform sandbox")
  }
  if network != "deny" && network != "unrestricted" {
    return Some("network must be deny or unrestricted for platform sandbox")
  }
  if process != "restricted" {
    return Some("process must be restricted for platform sandbox")
  }
  if environment != "inherited" && environment != "stripped" {
    return Some("environment must be inherited or stripped for platform sandbox")
  }
  None
}

fn sandbox_start_error(code : Int32) -> String {
  if is_windows() {
    return windows_sandbox_start_error(code)
  }
  match code {
    -1 => "sandbox_start_failed: sandbox_slot_exhausted"
    -2 => "sandbox_invalid_process_limit"
    -3 => "sandbox_request_invalid"
    -4 => "sandbox_start_failed: adapter_unavailable"
    -5 => "sandbox_start_failed: adapter_arguments_failed"
    -6 => "sandbox_start_failed: output_file_failed"
    -7 => "sandbox_start_failed: pipe_failed"
    -8 => "sandbox_start_failed: fork_failed"
    -9 => "sandbox_start_failed: context_allocation_failed"
    -10 => "sandbox_start_failed: process_limit_probe_failed"
    -11 => "sandbox_start_failed: sandbox_launch_confirmation_failed"
    -12 => "sandbox_start_failed: process_reaper_unavailable"
    _ => "sandbox_start_failed: code_" + code.to_int().to_string()
  }
}

fn sandbox_prepare(request : SandboxRequest) -> (SandboxProcess?, String?) {
  if !sandbox_available() {
    return (None, Some("sandbox_unavailable: " + sandbox_unavailable_reason()))
  }
  let handle = moder_sandbox_start_ffi(
    request.program,
    request.shell_kind.to_int(),
    request.command,
    request.workspace_root,
    request.output_path,
    request.marker_path,
    request.timeout_ms.to_int(),
    request.max_output_bytes.to_int(),
    request.max_processes.to_int(),
    if request.allow_network { 1 } else { 0 },
    if request.strip_environment { 1 } else { 0 },
  )
  if handle <= 0 {
    let mut message = sandbox_start_error(handle)
    if handle < -4 {
      let detail = moder_sandbox_start_error().to_int()
      if detail > 0 {
        message = message + " (os_error=" + detail.to_string() + ")"
      }
    }
    return (None, Some(message))
  }
  let pid = moder_sandbox_pid(handle)
  if pid <= 0 {
    let _ = moder_sandbox_cleanup(handle)
    return (None, Some("sandbox_start_failed: missing_process_id"))
  }
  (Some({ handle, pid }), None)
}

pub fn sandbox_start(request : SandboxRequest) -> (SandboxProcess?, String?) {
  let prepared = sandbox_prepare(request)
  guard prepared is (Some(process), None) && is_macos_host() else { return prepared }
  let ready = moder_sandbox_ready(process.handle, 5000)
  let result = if ready > 0 { moder_sandbox_confirm(process.handle) } else { -11 }
  if result < 0 {
    sandbox_cleanup(process)
    return (None, Some(sandbox_start_error(result)))
  }
  prepared
}

fn decode_sandbox_status(
  flags : Int32,
  exit_code : Int32,
) -> SandboxStatus {
  let finished = (flags & 1) != 0
  {
    finished,
    timed_out: (flags & 2) != 0,
    output_truncated: (flags & 4) != 0,
    process_limit_exceeded: (flags & 16) != 0,
    cancelled: (flags & 8) != 0,
    exit_code: if finished { Some(exit_code.to_int()) } else { None },
  }
}

pub fn sandbox_poll(process : SandboxProcess) -> SandboxStatus {
  let flags = moder_sandbox_poll(process.handle)
  let exit_code = if (flags & 1) != 0 {
    moder_sandbox_exit_code(process.handle)
  } else {
    -1
  }
  decode_sandbox_status(flags, exit_code)
}

pub fn sandbox_terminate(process : SandboxProcess) -> Unit {
  let _ = moder_sandbox_terminate(process.handle)
}

pub fn sandbox_cleanup(process : SandboxProcess) -> Unit {
  let _ = sandbox_cleanup_checked(process)
}

pub fn sandbox_cleanup_checked(process : SandboxProcess) -> String? {
  let code = moder_sandbox_cleanup(process.handle)
  if code == 0 {
    None
  } else if code == -21 {
    Some(
      "sandbox_cleanup_failed: workspace_acl_cleanup_incomplete; recovery journal retained for retry",
    )
  } else if code == -22 {
    Some(
      "sandbox_cleanup_failed: profile_cleanup_incomplete; recovery journal retained for retry",
    )
  } else if code == -23 {
    Some("sandbox_cleanup_failed: process_reap_deferred")
  } else if code == -1 {
    Some("sandbox_cleanup_failed: process_not_finished_or_invalid_handle")
  } else {
    Some("sandbox_cleanup_failed: code_" + code.to_string())
  }
}
