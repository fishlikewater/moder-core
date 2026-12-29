pub async fn terminate_process_tree(pid : Int32, sandbox_handle : Int32) -> Unit {
  if pid <= 0 {
    return
  }
  if sandbox_handle > 0 {
    let process : SandboxProcess = { handle: sandbox_handle, pid: pid }
    sandbox_terminate(process)
    sandbox_cleanup(process)
    return
  }
  let pid_text = pid.to_string()
  if is_windows() {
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
