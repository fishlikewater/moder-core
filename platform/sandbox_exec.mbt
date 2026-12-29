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

pub async fn sandbox_run_foreground(
  request : SandboxRequest,
  is_cancelled : () -> Bool,
) -> SandboxRunResult {
  match sandbox_start(request) {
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
      let mut status = sandbox_poll(process)
      let mut cancel_sent = false
      while !status.finished {
        if is_cancelled() && !cancel_sent {
          sandbox_terminate(process)
          cancel_sent = true
        }
        @async.sleep(10)
        status = sandbox_poll(process)
      }
      let output = read_sandbox_output(request.output_path)
      let _ = try {
        @fs.remove(to_os_path(request.output_path), allow_missing=true)
      } catch {
        _ => ()
      }
      cleanup_error = sandbox_cleanup_checked(process)
      cleaned = true
      {
        output,
        exit_code: match status.exit_code {
          Some(code) => code
          None => 1
        },
        cancelled: status.cancelled,
        timed_out: status.timed_out,
        output_truncated: status.output_truncated,
        process_limit_exceeded: status.process_limit_exceeded,
        start_error: None,
        cleanup_error,
      }
    }
  }
}
