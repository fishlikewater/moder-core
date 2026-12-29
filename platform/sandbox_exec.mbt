pub(all) struct SandboxRunResult {
  output : String
  exit_code : Int
  cancelled : Bool
  timed_out : Bool
  output_truncated : Bool
  process_limit_exceeded : Bool
  start_error : String?
  cleanup_error : String?
}

fn sandbox_run_failure(message : String?) -> SandboxRunResult {
  {
    output: "",
    exit_code: 1,
    cancelled: false,
    timed_out: false,
    output_truncated: false,
    process_limit_exceeded: false,
    start_error: message,
    cleanup_error: None,
  }
}

async fn read_sandbox_output(path : String) -> String {
  let bytes = try {
    @fs.read_binary(to_os_path(path))
  } catch {
    _ => b""
  }
  @utf8.decode_lossy(bytes)
}

async fn sandbox_confirm_foreground(
  process : SandboxProcess,
  is_cancelled : () -> Bool,
) -> SandboxRunResult? {
  if !is_macos_host() {
    return None
  }
  let mut ready = moder_sandbox_ready(process.handle, 0)
  while ready == 0 {
    if is_cancelled() {
      return Some({ ..sandbox_run_failure(None), cancelled: true })
    }
    @async.sleep(10)
    ready = moder_sandbox_ready(process.handle, 0)
  }
  if ready < 0 {
    return Some(sandbox_run_failure(Some(sandbox_start_error(ready))))
  }
  @async.sleep(0)
  if is_cancelled() {
    return Some({ ..sandbox_run_failure(None), cancelled: true })
  }
  let result = moder_sandbox_confirm(process.handle)
  if result < 0 {
    return Some(sandbox_run_failure(Some(sandbox_start_error(result))))
  }
  None
}

pub async fn sandbox_run_foreground(
  request : SandboxRequest,
  is_cancelled : () -> Bool,
) -> SandboxRunResult {
  if is_cancelled() {
    return { ..sandbox_run_failure(None), cancelled: true }
  }
  match sandbox_prepare(request) {
    (None, Some(message)) => sandbox_run_failure(Some(message))
    (None, None) => sandbox_run_failure(Some("sandbox_start_failed"))
    (Some(process), _) => {
      let mut cleaned = false
      let mut cleanup_error : String? = None
      defer {
        if !cleaned {
          cleanup_error = sandbox_cleanup_checked(process)
        }
      }
      if sandbox_confirm_foreground(process, is_cancelled) is Some(failed) {
        return failed
      }
      let mut status = sandbox_poll(process)
      let mut cancel_sent = false
      let mut stopping_polls = 0
      while !status.finished {
        if is_cancelled() && !cancel_sent {
          sandbox_terminate(process)
          cancel_sent = true
        }
        let stopping = cancel_sent || status.timed_out || status.output_truncated || status.process_limit_exceeded
        if stopping && stopping_polls >= 500 {
          break
        }
        @async.sleep(10)
        status = sandbox_poll(process)
        if stopping {
          stopping_polls += 1
        }
      }
      cleanup_error = sandbox_cleanup_checked(process)
      cleaned = true
      let output = read_sandbox_output(request.output_path)
      let _ = try {
        @fs.remove(to_os_path(request.output_path), allow_missing=true)
      } catch {
        _ => ()
      }
      {
        output,
        exit_code: match status.exit_code {
          Some(code) => code
          None => if status.timed_out { 124 } else if status.output_truncated { 125 } else if status.process_limit_exceeded { 126 } else { 1 }
        },
        cancelled: status.cancelled || cancel_sent,
        timed_out: status.timed_out,
        output_truncated: status.output_truncated,
        process_limit_exceeded: status.process_limit_exceeded,
        start_error: None,
        cleanup_error,
      }
    }
  }
}
