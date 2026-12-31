test "offline diagnostics expose contracts without credentials or commands" {
  let capabilities = @core.offline_capabilities_report()
  let schema = @core.offline_schema_report()
  let diagnostics = @core.offline_diagnostics_report()
  @test.assert_eq(capabilities.contains("\"offline\":true"), true)
  @test.assert_eq(capabilities.contains("\"name\":\"protocol\""), true)
  @test.assert_eq(capabilities.contains("turn/start"), true)
  @test.assert_eq(schema.contains("\"schemaSha256\""), true)
  @test.assert_eq(schema.contains("\"errorCodes\""), true)
  @test.assert_eq(diagnostics.contains("\"sandbox\":{\"available\":null,\"reason\":\"not_probed_offline\"}"), true)
  @test.assert_eq(diagnostics.contains("\"network\":\"not_used\""), true)
  @test.assert_eq(diagnostics.contains("\"credentials\":\"not_read\""), true)
  @test.assert_eq(diagnostics.contains("\"commands\":\"not_executed\""), true)
}

fn e2e_fake_mcp_script() -> String {
  let lines : Array[String] = [
    "const readline = require('node:readline');",
    "process.stdout.on('error', () => {});",
    "const rl = readline.createInterface({ input: process.stdin });",
    "function send(obj) { process.stdout.write(JSON.stringify(obj) + '\\n'); }",
    "rl.on('line', (line) => {",
    "  if (!line.trim()) return;",
    "  let msg;",
    "  try { msg = JSON.parse(line); } catch (e) { return; }",
    "  const id = msg.id;",
    "  if (msg.method === 'initialize') {",
    "    send({ jsonrpc: '2.0', id: id, result: { protocolVersion: '2024-11-05', capabilities: { resources: {} }, serverInfo: { name: 'fake', version: '1.0' } } });",
    "  } else if (msg.method === 'notifications/initialized') {",
    "  } else if (msg.method === 'resources/list') {",
    "    send({ jsonrpc: '2.0', id: id, result: { resources: [ { uri: 'file:///slow.txt', name: 'slow', description: 'Slow', mimeType: 'text/plain' } ] } });",
    "  } else if (msg.method === 'resources/read') {",
    "    setTimeout(() => send({ jsonrpc: '2.0', id: id, result: { contents: [ { uri: msg.params.uri, mimeType: 'text/plain', text: 'late resource' } ] } }), 800);",
    "  }",
    "});",
  ]
  let builder = StringBuilder()
  for line in lines {
    builder.write_string(line)
    builder.write_string("\n")
  }
  builder.to_string()
}

async test "serve loop cancels in-flight MCP resource reads" {
  let root = @fs.tmpdir(prefix="moder-serve-mcp-root-")
  let workspace = @fs.tmpdir(prefix="moder-serve-mcp-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(@platform.to_os_path(path), recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let script = @platform.path_join(workspace_norm, "fake_mcp.cjs")
  @fs.write_text(@platform.to_os_path(script), e2e_fake_mcp_script())
  let frames : Array[String] = []
  let sink : @protocol.FrameSink = fn(frame : String) {
    frames.push(frame)
  }
  let server = @protocol.Server::with_sink(
    "0.1.7",
    "win32",
    "x64",
    root,
    true,
    sink,
  )
  let lines : Array[String] = [
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_mcp\",\"root\":\"" +
    workspace_norm +
    "\"}}}",
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/mcp/set\",\"params\":{\"servers\":[{\"name\":\"fs\",\"transport\":\"stdio\",\"command\":\"node\",\"args\":[\"" +
    script +
    "\"],\"env\":{},\"enabled\":true}]}}",
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"mcp/resources/read\",\"params\":{\"uri\":\"file:///slow.txt\"}}",
    "{\"jsonrpc\":\"2.0\",\"method\":\"request/cancel\",\"params\":{\"id\":3}}",
  ]
  let mut index = 0
  let read_line : async () -> String? = fn() {
    if index < lines.length() {
      let line = lines[index]
      index = index + 1
      Some(line)
    } else {
      None
    }
  }
  @core.run_serve_loop(server, read_line)
  server.close_mcp()

  let mut cancelled = false
  let mut succeeded = false
  for frame in frames {
    if frame.contains("\"id\":3") && frame.contains("\"error\"") && frame.contains("-32007") {
      cancelled = true
    }
    if frame.contains("\"id\":3") && frame.contains("\"result\"") {
      succeeded = true
    }
  }
  @test.assert_eq(cancelled, true)
  @test.assert_eq(succeeded, false)
}

fn app_media_loop_adapter(poll_times : Array[Int]) -> @media.MediaProviderAdapter {
  {
    contract: {
      family: "app-loop-media",
      kinds: [@media.MediaKind::Image],
      operations: [@media.MediaOperation::ImageGeneration],
      artifact_types: ["image/png"],
      supports_provider_cancel: false,
      option_keys: [],
      constraints: [],
    },
    submit: async fn(
      _context : @media.MediaSubmitContext,
    ) -> @media.MediaSubmitResult {
      @async.sleep(0)
      @media.MediaSubmitResult::Pending({
        provider_job_id: "loop_job_1",
        poll_after_ms: Some(30),
      })
    },
    poll: async fn(
      _context : @media.MediaPollContext,
    ) -> @media.MediaPollResult {
      @async.sleep(0)
      poll_times.push(1)
      if poll_times.length() == 1 {
        @media.MediaPollResult::Running({
          percent: Some(50),
          poll_after_ms: Some(30),
        })
      } else {
        @media.MediaPollResult::Completed([
          {
            bytes: Bytes::from_array([
              b'\x89',
              b'P',
              b'N',
              b'G',
              b'\x0D',
              b'\x0A',
              b'\x1A',
              b'\x0A',
            ]),
            mime_type: Some("image/png"),
          },
        ])
      }
    },
    cancel: async fn(
      _context : @media.MediaCancelContext,
    ) -> @media.MediaCancelResult {
      @async.sleep(0)
      @media.MediaCancelResult::Unsupported
    },
  }
}

async test "serve loop drives asynchronous media polling after the provider delay" {
  let root = @fs.tmpdir(prefix="moder-serve-media-root-")
  let workspace = @fs.tmpdir(prefix="moder-serve-media-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(
          @platform.to_os_path(path),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      }
    })
  }
  let frames : Array[String] = []
  let sink : @protocol.FrameSink = fn(frame : String) {
    frames.push(frame)
  }
  let server = @protocol.Server::with_sink(
    "0.1.7",
    "win32",
    "x64",
    root,
    true,
    sink,
  )
  let poll_times : Array[Int] = []
  server.register_media_provider_adapter(app_media_loop_adapter(poll_times))
  let lines : Array[String] = [
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_media\",\"root\":\"" +
    workspace_norm +
    "\"}}}",
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\"}],\"mediaModels\":[{\"id\":\"loop-img\",\"protocolFamily\":\"app-loop-media\",\"kinds\":[\"image\"],\"operations\":[\"image_generation\"],\"cancel\":\"unsupported\",\"artifactTypes\":[\"image/png\"]}]}]}}",
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_media\",\"sessionId\":\"sess_media_loop\",\"titleGenerationEnabled\":false,\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_media_loop\",\"prompt\":\"loop driven image\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"loop-img\"}}}",
  ]
  let mut index = 0
  let read_line : async () -> String? = async fn() {
    if index < lines.length() {
      let line = lines[index]
      index = index + 1
      Some(line)
    } else {
      let mut completed = false
      while !completed {
        for frame in frames {
          if frame.contains("\"method\":\"media/completed\"") &&
            frame.contains("\"status\":\"completed\"") {
            completed = true
          }
        }
        if !completed {
          @async.sleep(10)
        }
      }
      None
    }
  }
  @core.run_serve_loop(server, read_line)
  @test.assert_eq(poll_times.length() >= 2, true)
  let mut completed_frame = ""
  for frame in frames {
    if frame.contains("\"method\":\"media/completed\"") &&
      frame.contains("\"status\":\"completed\"") {
      completed_frame = frame
    }
  }
  @test.assert_eq(completed_frame.contains("\"mimeType\":\"image/png\""), true)
  @test.assert_eq(completed_frame.contains("\"providerJobId\":\"loop_job_1\""), true)
}

fn app_blocking_media_adapter(events : Array[String]) -> @media.MediaProviderAdapter {
  {
    contract: {
      family: "app-blocking-media",
      kinds: [@media.MediaKind::Image],
      operations: [@media.MediaOperation::ImageGeneration],
      artifact_types: ["image/png"],
      supports_provider_cancel: false,
      option_keys: [],
      constraints: [],
    },
    submit: async fn(
      _context : @media.MediaSubmitContext,
    ) -> @media.MediaSubmitResult {
      @async.sleep(0)
      @media.MediaSubmitResult::Pending({
        provider_job_id: "blocking_job_1",
        poll_after_ms: Some(20),
      })
    },
    poll: async fn(
      _context : @media.MediaPollContext,
    ) -> @media.MediaPollResult {
      events.push("started")
      @async.sleep(2500)
      events.push("finished")
      @media.MediaPollResult::Completed([
        {
          bytes: Bytes::from_array([
            b'\x89',
            b'P',
            b'N',
            b'G',
            b'\x0D',
            b'\x0A',
            b'\x1A',
            b'\x0A',
          ]),
          mime_type: Some("image/png"),
        },
      ])
    },
    cancel: async fn(
      _context : @media.MediaCancelContext,
    ) -> @media.MediaCancelResult {
      @async.sleep(0)
      @media.MediaCancelResult::Unsupported
    },
  }
}

async test "serve loop enforces background deadlines while media polling is blocked" {
  if !@platform.sandbox_available() {
    return
  }
  let root = @fs.tmpdir(prefix="moder-serve-bg-root-")
  let workspace = @fs.tmpdir(prefix="moder-serve-bg-ws-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, workspace] {
        let _ = try @fs.remove(
          @platform.to_os_path(path),
          recursive=true,
          allow_missing=true,
        ) catch {
          _ => ()
        }
      }
    })
  }
  let frames : Array[String] = []
  let sink : @protocol.FrameSink = fn(frame : String) {
    frames.push(frame)
  }
  let server = @protocol.Server::with_sink(
    "0.1.7",
    "win32",
    "x64",
    root,
    true,
    sink,
  )
  let poll_events : Array[String] = []
  server.register_media_provider_adapter(app_blocking_media_adapter(poll_events))
  server.process_line(
    "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"protocolVersion\":\"mbp/1\",\"workspace\":{\"id\":\"ws_bg_loop\",\"root\":\"" +
    workspace_norm +
    "\"}}}",
  )
  server.process_line(
    "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"config/providers/set\",\"params\":{\"providers\":[{\"id\":\"p1\",\"kind\":\"openai-compatible\",\"baseUrl\":\"http://127.0.0.1:1/v1\",\"models\":[{\"id\":\"m1\"}],\"mediaModels\":[{\"id\":\"blocking-img\",\"protocolFamily\":\"app-blocking-media\",\"kinds\":[\"image\"],\"operations\":[\"image_generation\"],\"cancel\":\"unsupported\",\"artifactTypes\":[\"image/png\"]}]}]}}",
  )
  server.process_line(
    "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"session/create\",\"params\":{\"workspaceId\":\"ws_bg_loop\",\"sessionId\":\"sess_bg_loop\",\"titleGenerationEnabled\":false,\"model\":{\"providerId\":\"p1\",\"modelId\":\"m1\"}}}",
  )
  server.process_line(
    "{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"workspace/configure\",\"params\":{\"executionPolicy\":{\"sandbox\":\"platform\",\"filesystem\":\"workspace\",\"network\":\"deny\",\"process\":\"restricted\",\"environment\":\"stripped\",\"maxOutputBytes\":4096,\"maxDurationMs\":600,\"maxProcesses\":4}}}",
  )
  let spec = @platform.resolve_sandbox_shell()
  let lower = spec.program.to_lower()
  let command = if lower.contains("powershell") || lower.contains("pwsh") {
    "Start-Sleep -Seconds 10"
  } else {
    "sleep 10"
  }
  let generation = server.session_generation("sess_bg_loop")
  let (started, start_error) = server.start_background_shell(
    "sess_bg_loop",
    generation,
    "",
    command,
  )
  @test.assert_eq(start_error, None)
  @test.assert_eq(started is Some(_), true)
  let mut media_sent = false
  let mut deadline_started : UInt64 = 0
  let mut failed_at : UInt64? = None
  let read_line : async () -> String? = async fn() {
    if !media_sent {
      media_sent = true
      deadline_started = @env.now()
      Some(
        "{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"media/generate\",\"params\":{\"sessionId\":\"sess_bg_loop\",\"prompt\":\"blocking poll\",\"model\":{\"providerId\":\"p1\",\"modelId\":\"blocking-img\"}}}",
      )
    } else {
      while failed_at is None {
        for frame in frames {
          if frame.contains("\"method\":\"background/updated\"") &&
            frame.contains("\"status\":\"failed\"") {
            failed_at = Some(@env.now())
          }
        }
        if failed_at is None {
          @async.sleep(10)
        }
      }
      None
    }
  }
  @core.run_serve_loop(server, read_line)
  let finished_at = match failed_at {
    Some(value) => value
    None => fail("background timeout did not produce a failed event")
  }
  @test.assert_eq(poll_events.contains("started"), true)
  @test.assert_eq(poll_events.contains("finished"), false)
  @test.assert_eq(finished_at - deadline_started < 1500UL, true)
}
