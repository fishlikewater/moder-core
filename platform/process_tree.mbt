fn cleanup_fault_injected() -> Bool {
  match @env.get_env_var("MODER_TEST_FAIL_PROCESS_TREE_CLEANUP") {
    Some(value) => value == "1" || value == "true"
    None => false
  }
}

pub async fn terminate_process_tree_checked(
  pid : Int32,
  sandbox_handle : Int32,
) -> String? {
  if pid <= 0 && sandbox_handle <= 0 {
    return None
  }
  let cleanup_error : String? = if sandbox_handle > 0 {
    let process : SandboxProcess = { handle: sandbox_handle, pid: pid }
    sandbox_terminate(process)
    sandbox_cleanup_checked(process)
  } else {
    let pid_text = pid.to_string()
    if is_windows() {
      let mut attempts = 0
      let mut last_exit = 0
      let mut taskkill_error : String? = None
      let mut done = false
      while !done && attempts < 3 {
        let result_opt : @process.ProcessResult? = try {
          Some(
            @process.run(
              "taskkill",
              ["/PID", pid_text, "/T", "/F"],
              stdout=@process.ProcessOutput::Discard,
              stderr=@process.ProcessOutput::Discard,
              no_console_window=true,
              accepted_exit_code=fn(_code) { true },
            ),
          )
        } catch {
          _ => None
        }
        match result_opt {
          Some(result) =>
            if result.exit_code == 0 || result.exit_code == 128 {
              done = true
            } else {
              last_exit = result.exit_code
            }
          None => {
            taskkill_error = Some(
              "process_tree_cleanup_failed: taskkill_start_failed",
            )
            done = true
          }
        }
        attempts = attempts + 1
        if !done && attempts < 3 {
          @async.sleep(25)
        }
      }
      if done && taskkill_error is None {
        None
      } else {
        match taskkill_error {
          Some(error) => Some(error)
          None =>
            Some(
              "process_tree_cleanup_failed: taskkill_exit_" +
              last_exit.to_string(),
            )
        }
      }
    } else {
      let script = "kill_tree() { for c in $(ps -A -o pid= -o ppid= 2>/dev/null | awk -v p=\"$1\" '$2 == p { print $1 }'); do kill_tree \"$c\"; done; kill -9 \"$1\" 2>/dev/null || true; }; kill_tree " +
        pid_text +
        "; attempts=0; while [ \"$attempts\" -lt 20 ]; do if ! kill -0 " +
        pid_text +
        " 2>/dev/null; then exit 0; fi; state=$(ps -o stat= -p " +
        pid_text +
        " 2>/dev/null | awk '{print $1}'); case \"$state\" in Z*) exit 0 ;; esac; attempts=$((attempts+1)); sleep 0.05; done; exit 1"
      let result_opt : @process.ProcessResult? = try {
        Some(
          @process.run(
            "sh",
            ["-c", script],
            stdout=@process.ProcessOutput::Discard,
            stderr=@process.ProcessOutput::Discard,
            accepted_exit_code=fn(_code) { true },
          ),
        )
      } catch {
        _ => None
      }
      match result_opt {
        Some(result) =>
          if result.exit_code == 0 {
            None
          } else {
            Some(
              "process_tree_cleanup_failed: kill_exit_" +
              result.exit_code.to_string(),
            )
          }
        None => Some("process_tree_cleanup_failed: kill_start_failed")
      }
    }
  }
  match cleanup_error {
    Some(error) => Some(error)
    None =>
      if cleanup_fault_injected() {
        Some("process_tree_cleanup_failed: injected")
      } else {
        None
      }
  }
}

pub async fn terminate_process_tree(pid : Int32, sandbox_handle : Int32) -> Unit {
  let _ = terminate_process_tree_checked(pid, sandbox_handle)
}
