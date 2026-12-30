pub(all) struct BoundedShellResult {
  output : String
  exit_code : Int
  cancelled : Bool
  timed_out : Bool
  output_truncated : Bool
  start_error : String?
  cleanup_error : String?
}

pub fn effective_timeout_ms(requested_ms : Int, policy_ms : Int) -> Int {
  if requested_ms > 0 && policy_ms > 0 {
    if requested_ms < policy_ms {
      requested_ms
    } else {
      policy_ms
    }
  } else if requested_ms > 0 {
    requested_ms
  } else if policy_ms > 0 {
    policy_ms
  } else {
    120000
  }
}

pub fn now_ms() -> UInt64 {
  @env.now()
}

priv struct CaptureState {
  limit : Int
  mut count : Int
  stdout : Array[Byte]
  stderr : Array[Byte]
  mut truncated : Bool
  mut limit_reached : Bool
  lock : @async.Mutex
}

fn CaptureState::new(limit : Int) -> CaptureState {
  {
    limit,
    count: 0,
    stdout: [],
    stderr: [],
    truncated: false,
    limit_reached: false,
    lock: @async.Mutex(),
  }
}

async fn capture_shell_stream(
  stream : @process.ReadFromProcess,
  is_stderr : Bool,
  state : CaptureState,
) -> Unit {
  defer { stream.close() }
  let chunk = FixedArray::make(8192, b'\x00')
  while true {
    let count = try stream.read_into(chunk.mut_view()) catch { _ => 0 }
    if count <= 0 {
      break
    }
    state.lock.acquire()
    let remaining = state.limit - state.count
    let keep = if remaining <= 0 {
      0
    } else if count < remaining {
      count
    } else {
      remaining
    }
    let mut index = 0
    while index < keep {
      if is_stderr {
        state.stderr.push(chunk[index])
      } else {
        state.stdout.push(chunk[index])
      }
      index += 1
    }
    state.count += keep
    if keep < count {
      state.truncated = true
      state.limit_reached = true
    }
    state.lock.release()
  }
}

fn shell_process_exit_code(
  process : @process.Process,
) -> (Int?, Bool) {
  let result : Int?? = try { Some(process.try_wait()) } catch { _ => None }
  match result {
    Some(Some(code)) => (Some(code.to_int()), true)
    Some(None) => (None, true)
    None => (None, false)
  }
}

pub async fn run_bounded_shell(
  program : String,
  args : Array[String],
  cwd : String,
  timeout_ms : Int,
  max_output_bytes : Int,
  is_cancelled : () -> Bool,
) -> BoundedShellResult {
  let state = CaptureState::new(if max_output_bytes > 0 { max_output_bytes } else { 1 })
  let mut start_error : String? = None
  let mut exit_code : Int? = None
  let mut cancelled = false
  let mut timed_out = false
  let mut cleanup_error : String? = None
  let started_at = @env.now()
  let effective_timeout = if timeout_ms > 0 { timeout_ms } else { 120000 }
  @async.with_task_group(group => {
    let process_opt : @process.Process? = try {
      Some(
        @process.spawn(
          group,
          program,
          args,
          stdin=@process.ProcessInput::Empty,
          stdout=@process.ProcessOutput::Collect,
          stderr=@process.ProcessOutput::Collect,
          cwd=to_os_path(cwd),
          no_console_window=true,
          cancel_handler=@process.hard_cancel(),
          accepted_exit_code=fn(_code) { true },
        ),
      )
    } catch {
      _ => None
    }
    match process_opt {
      None => start_error = Some("failed to start shell")
      Some(process) => {
        let stdout_stream = process.stdout
        let stderr_stream = process.stderr
        group.spawn_bg(no_wait=true, async fn() {
          capture_shell_stream(stdout_stream, false, state)
        })
        group.spawn_bg(no_wait=true, async fn() {
          capture_shell_stream(stderr_stream, true, state)
        })
        let mut kill_sent = false
        let mut kill_started_at : UInt64 = 0UL
        let mut finished = false
        let mut read_error = false
        while !finished {
          let (code_opt, wait_ok) = shell_process_exit_code(process)
          let mut stop_requested = false
          if code_opt is Some(code) {
            exit_code = Some(code)
            finished = true
          } else if !wait_ok {
            read_error = true
            finished = true
          } else if is_cancelled() {
            cancelled = true
            stop_requested = true
          } else if state.limit_reached {
            stop_requested = true
          } else if @env.now() - started_at >= effective_timeout.to_uint64() {
            timed_out = true
            stop_requested = true
          }
          if !finished && stop_requested {
            if !kill_sent {
              kill_sent = true
              kill_started_at = @env.now()
              cleanup_error = terminate_process_tree_checked(process.pid, 0)
            }
            if @env.now() - kill_started_at >= 2000UL {
              process.cancel()
              stdout_stream.close()
              stderr_stream.close()
              if cleanup_error is None {
                cleanup_error = Some(
                  "process_tree_cleanup_failed: root_cancel_timeout",
                )
              }
              finished = true
            }
          }
          if !finished {
            @async.sleep(10)
          }
        }
        if read_error && exit_code is None {
          if cleanup_error is None {
            cleanup_error = Some("process_tree_cleanup_failed: wait_failed")
          }
        }
      }
    }
  })
  let stdout_text = @utf8.decode_lossy(Bytes::from_array(state.stdout))
  let stderr_text = @utf8.decode_lossy(Bytes::from_array(state.stderr))
  let output = if stderr_text.is_empty() {
    stdout_text
  } else if stdout_text.is_empty() {
    stderr_text
  } else if state.count >= state.limit {
    stdout_text + stderr_text
  } else {
    stdout_text + "\n" + stderr_text
  }
  {
    output,
    exit_code: match exit_code { Some(code) => code; None => 1 },
    cancelled,
    timed_out,
    output_truncated: state.truncated,
    start_error,
    cleanup_error,
  }
}

pub async fn truncate_file_to_limit(path : String, max_bytes : Int) -> Bool {
  let bytes_opt : Bytes? = try { Some(@fs.read_binary(to_os_path(path))) } catch {
    _ => None
  }
  let bytes = match bytes_opt {
    Some(value) => value
    None => return false
  }
  if max_bytes < 0 {
    return false
  }
  if bytes.length() <= max_bytes {
    return true
  }
  try {
    @fs.write_binary(to_os_path(path), bytes[:max_bytes])
    true
  } catch {
    _ => false
  }
}

pub async fn file_exceeds_limit(path : String, max_bytes : Int) -> Bool {
  if max_bytes <= 0 {
    return false
  }
  let size_opt : Int64? = try { Some(@fs.file_size(to_os_path(path))) } catch {
    _ => None
  }
  match size_opt {
    Some(size) => size > max_bytes.to_int64()
    None => false
  }
}
