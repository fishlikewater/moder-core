fn arg_at(argv : Array[String], index : Int) -> String {
  match argv.get(index) {
    Some(value) => value
    None => ""
  }
}

fn host_platform() -> String {
  match @async.platform {
    @types.Platform::Windows => "win32"
    @types.Platform::MacOS => "darwin"
    @types.Platform::Linux => "linux"
    @types.Platform::.. => "unknown"
  }
}

fn normalize_arch(raw : String) -> String {
  let value = raw.to_lower()
  if value == "amd64" || value == "x86_64" || value == "x64" {
    "x64"
  } else if value == "arm64" || value == "aarch64" {
    "arm64"
  } else if value == "x86" || value == "i386" || value == "i686" || value == "ia32" {
    "ia32"
  } else {
    "x64"
  }
}

fn host_arch() -> String {
  match @env.get_env_var("MODER_HOST_ARCH") {
    Some(value) =>
      if value.is_empty() {
        fallback_arch()
      } else {
        normalize_arch(value)
      }
    None => fallback_arch()
  }
}

#cfg(arch="x86_64")
fn compile_arch() -> String {
  "x64"
}

#cfg(arch="aarch64")
fn compile_arch() -> String {
  "arm64"
}

#cfg(not(any(arch="x86_64", arch="aarch64")))
fn compile_arch() -> String {
  "x64"
}

fn fallback_arch() -> String {
  match @env.get_env_var("PROCESSOR_ARCHITECTURE") {
    Some(value) =>
      if value.is_empty() {
        compile_arch()
      } else {
        normalize_arch(value)
      }
    None => compile_arch()
  }
}

fn default_session_root() -> String {
  match @env.get_env_var("MODER_SESSION_ROOT") {
    Some(value) =>
      if value.is_empty() {
        default_home_session_root()
      } else {
        @platform.normalize_path(value)
      }
    None => default_home_session_root()
  }
}

fn session_root_is_explicit() -> Bool {
  match @env.get_env_var("MODER_SESSION_ROOT") {
    Some(value) => !value.trim().is_empty()
    None => false
  }
}

fn default_home_session_root() -> String {
  let home = match @env.get_env_var("USERPROFILE") {
    Some(value) =>
      if value.is_empty() {
        home_from_unix()
      } else {
        value
      }
    None => home_from_unix()
  }
  let normalized = home.replace_all(old="\\", new="/")
  if normalized.is_empty() {
    ".moder/sessions".to_string()
  } else {
    @platform.normalize_path(normalized + "/.moder/sessions")
  }
}

fn home_from_unix() -> String {
  match @env.get_env_var("HOME") {
    Some(value) => value
    None => "."
  }
}

fn doctor_report(
  version : String,
  platform : String,
  arch : String,
  session_root : String,
) -> String {
  "{\"ok\":true,\"protocolVersion\":\"" +
  @protocol.protocol_version +
  "\",\"serverInfo\":{\"name\":\"moder-core\",\"version\":\"" +
  version +
  "\",\"platform\":\"" +
  platform +
  "\",\"arch\":\"" +
  arch +
  "\"},\"buildInfo\":{\"commit\":\"" +
  @platform.build_commit +
  "\",\"platform\":\"" +
  @platform.build_platform +
  "\",\"builtAt\":\"" +
  @platform.build_time +
  "\"},\"sessionStorage\":{\"root\":\"" +
  session_root +
  "\"}}"
}

fn json_string_array(values : Array[String]) -> String {
  values.map(fn(value) { Json::string(value).stringify() }).join(",").to_string()
}

pub fn offline_capabilities_report() -> String {
  let methods = @protocol.catalog_methods.map(fn(entry) { entry.name })
  let events = @protocol.catalog_events.map(fn(entry) { entry.name })
  "{\"protocolVersion\":" +
  Json::string(@protocol.catalog_protocol_version).stringify() +
  ",\"catalogVersion\":" +
  @protocol.catalog_version.to_string() +
  ",\"offline\":true,\"capabilities\":[{\"name\":\"protocol\",\"supported\":true,\"available\":true,\"reason\":\"\",\"methods\":[" +
  json_string_array(methods) +
  "],\"events\":[" +
  json_string_array(events) +
  "]}]}"
}

pub fn offline_schema_report() -> String {
  let methods = @protocol.catalog_methods.map(fn(entry) { entry.name })
  let events = @protocol.catalog_events.map(fn(entry) { entry.name })
  let errors = @protocol.catalog_errors.map(fn(entry) { entry.code.to_string() })
  "{\"protocolVersion\":" +
  Json::string(@protocol.catalog_protocol_version).stringify() +
  ",\"catalogVersion\":" +
  @protocol.catalog_version.to_string() +
  ",\"offline\":true" +
  ",\"schemaSha256\":" +
  Json::string(@protocol.catalog_schema_sha256).stringify() +
  ",\"methods\":[" +
  json_string_array(methods) +
  "],\"events\":[" +
  json_string_array(events) +
  "],\"errorCodes\":[" +
  errors.join(",").to_string() +
  "]}"
}

pub fn offline_diagnostics_report() -> String {
  "{\"ok\":true,\"offline\":true,\"protocolVersion\":" +
  Json::string(@protocol.protocol_version).stringify() +
  ",\"sandbox\":{\"available\":" +
  @platform.sandbox_available().to_string() +
  ",\"reason\":" +
  Json::string(@platform.sandbox_unavailable_reason()).stringify() +
  "},\"sessionRootConfigured\":" +
  session_root_is_explicit().to_string() +
  ",\"network\":\"not_used\",\"credentials\":\"not_read\",\"commands\":\"not_executed\"}"
}

pub async fn run_serve_loop(
  server : @protocol.Server,
  read_line : async () -> String?,
) -> Unit {
  let mut stop = false
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
      while !stop && !server.is_shutdown_requested() {
        server.poll_background_jobs()
        @async.sleep(25)
      }
    })
    group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
      while !stop && !server.is_shutdown_requested() {
        server.poll_media_jobs()
        @async.sleep(50)
      }
    })
    group.spawn_bg(no_wait=true, allow_failure=true, async fn() {
      while !stop && !server.is_shutdown_requested() {
        match server.take_pending_title() {
          Some(job) => @protocol.run_title_generation(server, job)
          None => @async.sleep(50)
        }
      }
    })
    while !stop {
      let line_opt = try read_line() catch { _ => None }
      match line_opt {
        Some(raw) => {
          server.process_line(raw)
          let mut has_compact = true
          while has_compact {
            match server.take_pending_compact() {
              Some(job) => {
                group.spawn_bg(allow_failure=true, async fn() {
                  let _ = server.complete_compact_job(job)
                })
              }
              None => has_compact = false
            }
          }
          let mut has_media = true
          while has_media {
            match server.take_pending_media() {
              Some(job) => {
                group.spawn_bg(allow_failure=true, async fn() {
                  server.complete_media_job(job)
                })
              }
              None => has_media = false
            }
          }
          let mut has_mcp = true
          while has_mcp {
            match server.take_pending_mcp() {
              Some(job) => {
                group.spawn_bg(allow_failure=true, async fn() {
                  let _ = server.complete_mcp_job(job)
                })
              }
              None => has_mcp = false
            }
          }
          match server.take_pending_turn() {
            Some(job) => {
              group.spawn_bg(allow_failure=true, async fn() {
                let ok = @agent.run_turn_chain(server, job)
                if !ok {
                  @stdio.stderr.text.write(
                    "moder-core: turn task failed (session=" +
                    job.session_id +
                    ", turn=" +
                    job.turn_id +
                    ")\n",
                  )
                }
              })
            }
            None => ()
          }
          if server.is_shutdown_requested() {
            stop = true
          }
        }
        None => stop = true
      }
    }
    server.cancel_all_turns()
  })
}

async fn serve_stdio() -> Int32 {
  let version = @platform.build_version
  let platform = host_platform()
  let arch = host_arch()
  let session_root = default_session_root()
  let sink : @protocol.FrameSink = async fn(frame : String) {
    @stdio.stdout.text.write(frame + "\n")
  }
  let server = @protocol.Server::with_sink(
    version,
    platform,
    arch,
    session_root,
    true,
    sink,
  )
  if @platform.is_windows_namespaced_path(session_root) {
    @stdio.stderr.text.write(
      "moder-core: session storage root contains an unsupported Windows namespace path\n",
    )
    return 2
  }
  if @platform.is_windows_namespaced_path(server.workspace_root_path()) {
    @stdio.stderr.text.write(
      "moder-core: MODER_WORKSPACE_ROOT contains an unsupported Windows namespace path\n",
    )
    return 2
  }
  server.enable_session_root_lock(session_root_is_explicit())
  let read_line : async () -> String? = async fn() {
    try @stdio.stdin.text.read_line() catch { _ => None }
  }
  run_serve_loop(server, read_line)
  server.close_session_root_lock()
  server.close_mcp()
  0
}

pub async fn run_cli(argv : Array[String]) -> Int32 {
  let command = arg_at(argv, 1)
  if command == "serve" {
    if arg_at(argv, 2) == "--stdio" {
      return serve_stdio()
    }
    @stdio.stderr.text.write("moder-core: serve requires --stdio\n")
    return 2
  }
  if command == "version" {
    @stdio.stdout.text.write("moder-core " + @platform.build_version + "\n")
    return 0
  }
  if command == "doctor" {
    if arg_at(argv, 2) == "--offline" {
      @stdio.stdout.text.write(offline_diagnostics_report() + "\n")
      return 0
    }
    let version = @platform.build_version
    let platform = host_platform()
    let arch = host_arch()
    let session_root = default_session_root()
    @stdio.stdout.text.write(
      doctor_report(version, platform, arch, session_root) + "\n",
    )
    return 0
  }
  if command == "capabilities" {
    if arg_at(argv, 2) != "--json" {
      @stdio.stderr.text.write("moder-core: capabilities requires --json\n")
      return 2
    }
    @stdio.stdout.text.write(offline_capabilities_report() + "\n")
    return 0
  }
  if command == "schema" {
    if arg_at(argv, 2) != "--json" {
      @stdio.stderr.text.write("moder-core: schema requires --json\n")
      return 2
    }
    @stdio.stdout.text.write(offline_schema_report() + "\n")
    return 0
  }
  @stdio.stderr.text.write(
    "usage: moder-core <serve --stdio | version | doctor [--offline] | capabilities --json | schema --json>\n",
  )
  2
}
