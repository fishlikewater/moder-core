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
