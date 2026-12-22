async fn test_workspace_setup() -> (String, String) {
  let workspace = @fs.tmpdir(prefix="moder-tools-ws-")
  let session_dir = @fs.tmpdir(prefix="moder-tools-sess-")
  (
    @platform.normalize_path(workspace),
    @platform.normalize_path(session_dir),
  )
}

test "schema validation rejects missing fields and wrong types" {
  match @tools.find_builtin_definition("write_file") {
    Some(definition) => {
      let missing = @json.parse("{\"path\":\"a.txt\"}")
      assert_true(@tools.validate_tool_input(definition.input_schema, missing) is Some(_))
      let wrong_type = @json.parse("{\"path\":123,\"content\":\"x\"}")
      assert_true(@tools.validate_tool_input(definition.input_schema, wrong_type) is Some(_))
      let valid = @json.parse("{\"path\":\"a.txt\",\"content\":\"x\"}")
      assert_eq(@tools.validate_tool_input(definition.input_schema, valid), None)
    }
    None => fail("write_file definition missing")
  }
  match @tools.find_builtin_definition("todo_write") {
    Some(definition) => {
      let bad_status = @json.parse("{\"todos\":[{\"content\":\"x\",\"status\":\"bogus\"}]}")
      assert_true(@tools.validate_tool_input(definition.input_schema, bad_status) is Some(_))
      let good = @json.parse("{\"todos\":[{\"content\":\"x\",\"status\":\"pending\"}]}")
      assert_eq(@tools.validate_tool_input(definition.input_schema, good), None)
    }
    None => fail("todo_write definition missing")
  }
  assert_eq(@tools.builtin_tool_definitions().length(), 11)
  match @tools.find_builtin_definition("task") {
    Some(definition) => {
      let missing = @json.parse("{\"description\":\"x\"}")
      assert_true(@tools.validate_tool_input(definition.input_schema, missing) is Some(_))
      let good = @json.parse("{\"prompt\":\"do it\",\"description\":\"sub\"}")
      assert_eq(@tools.validate_tool_input(definition.input_schema, good), None)
    }
    None => fail("task definition missing")
  }
  match @tools.find_builtin_definition("shell") {
    Some(definition) => {
      let good = @json.parse("{\"command\":\"echo hi\",\"background\":true}")
      assert_eq(@tools.validate_tool_input(definition.input_schema, good), None)
      let bad = @json.parse("{\"command\":\"echo hi\",\"background\":\"yes\"}")
      assert_true(@tools.validate_tool_input(definition.input_schema, bad) is Some(_))
    }
    None => fail("shell definition missing")
  }
}

async test "builtin file tools checkpoint artifacts and search" {
  let (workspace, session_dir) = test_workspace_setup()
  @fs.mkdir(workspace + "/src", recursive=true, allow_existing=true)
  @fs.write_text(workspace + "/a.txt", "hello\nworld\n")
  @fs.write_text(workspace + "/src/b.txt", "world in nested")
  let ctx : @tools.ToolContext = {
    session_id: "sess_tools",
    turn_id: "turn_1",
    call_id: "call_1",
    workspace_root: workspace,
    session_dir: session_dir,
    skills_dirs: [],
  }
  let never_cancelled = fn() { false }
  let read_result = @tools.execute_builtin(
    ctx,
    "read_file",
    @json.parse("{\"path\":\"a.txt\"}"),
    never_cancelled,
  )
  assert_true(read_result.ok)
  assert_true(read_result.output.contains("hello"))

  let edit_result = @tools.execute_builtin(
    ctx,
    "edit_file",
    @json.parse("{\"path\":\"a.txt\",\"oldText\":\"world\",\"newText\":\"moder\"}"),
    never_cancelled,
  )
  assert_true(edit_result.ok)
  let edited = @fs.read_text(workspace + "/a.txt")
  assert_true(edited.contains("moder"))

  let backup_path = @platform.path_join(
    @tools.checkpoint_root(session_dir, "turn_1"),
    "a.txt",
  )
  assert_true(@fs.exists(backup_path))
  assert_true(@fs.read_text(backup_path).contains("world"))

  let write_result = @tools.execute_builtin(
    ctx,
    "write_file",
    @json.parse("{\"path\":\"new.txt\",\"content\":\"created\"}"),
    never_cancelled,
  )
  assert_true(write_result.ok)
  assert_true(@fs.exists(workspace + "/new.txt"))

  let list_result = @tools.execute_builtin(
    ctx,
    "list_dir",
    @json.parse("{\"path\":\".\",\"recursive\":true}"),
    never_cancelled,
  )
  assert_true(list_result.ok)
  assert_true(list_result.output.contains("a.txt"))
  assert_true(list_result.output.contains("src/"))

  let glob_result = @tools.execute_builtin(
    ctx,
    "glob",
    @json.parse("{\"pattern\":\"**/*.txt\"}"),
    never_cancelled,
  )
  assert_true(glob_result.ok)
  assert_true(glob_result.output.contains("a.txt"))
  assert_true(glob_result.output.contains("src/b.txt"))

  let grep_result = @tools.execute_builtin(
    ctx,
    "grep",
    @json.parse("{\"pattern\":\"hello\"}"),
    never_cancelled,
  )
  assert_true(grep_result.ok)
  assert_true(grep_result.output.contains("a.txt:1:hello"))
  let grep_nested = @tools.execute_builtin(
    ctx,
    "grep",
    @json.parse("{\"pattern\":\"nested\"}"),
    never_cancelled,
  )
  assert_true(grep_nested.ok)
  assert_true(grep_nested.output.contains("src/b.txt:1:world in nested"))

  let outside_result = @tools.execute_builtin(
    ctx,
    "read_file",
    @json.parse("{\"path\":\"../escape.txt\"}"),
    never_cancelled,
  )
  assert_false(outside_result.ok)
  assert_eq(outside_result.error_code, Some("path_outside_workspace"))

  let todo_result = @tools.execute_builtin(
    ctx,
    "todo_write",
    @json.parse("{\"todos\":[{\"content\":\"step one\",\"status\":\"pending\"}]}"),
    never_cancelled,
  )
  assert_true(todo_result.ok)
  assert_true(todo_result.output.contains("[pending] step one"))

  let (restored, failed) = @tools.restore_checkpoints(session_dir, "turn_1", workspace)
  assert_eq(failed.length(), 0)
  assert_true(restored.contains("a.txt"))
  assert_true(restored.contains("new.txt"))
  assert_true(@fs.read_text(workspace + "/a.txt").contains("world"))
  assert_false(@fs.exists(workspace + "/new.txt"))

  let big_lines : Array[String] = []
  let mut index = 0
  while index < 2500 {
    big_lines.push("line " + index.to_string())
    index = index + 1
  }
  let big_content = big_lines.join("\n").to_string()
  @fs.write_text(workspace + "/big.txt", big_content)
  let big_ctx : @tools.ToolContext = {
    session_id: "sess_tools",
    turn_id: "turn_1",
    call_id: "call_big",
    workspace_root: workspace,
    session_dir: session_dir,
    skills_dirs: [],
  }
  let big_result = @tools.execute_builtin(
    big_ctx,
    "read_file",
    @json.parse("{\"path\":\"big.txt\",\"limit\":3000}"),
    never_cancelled,
  )
  assert_true(big_result.ok)
  assert_true(big_result.truncated)
  assert_true(big_result.output.contains("output truncated"))
  match big_result.artifact_path {
    Some(path) => {
      assert_true(@fs.exists(path))
      assert_true(@fs.read_text(path).contains("line 2499"))
    }
    None => fail("missing artifact path")
  }

  let _ = try @fs.remove(workspace, recursive=true, allow_missing=true) catch { _ => () }
  let _ = try @fs.remove(session_dir, recursive=true, allow_missing=true) catch { _ => () }
}

async test "shell todo and fetch_url builtins execute with cancellation handling" {
  let (workspace, session_dir) = test_workspace_setup()
  let ctx : @tools.ToolContext = {
    session_id: "sess_net",
    turn_id: "turn_2",
    call_id: "call_shell",
    workspace_root: workspace,
    session_dir: session_dir,
    skills_dirs: [],
  }
  let never_cancelled = fn() { false }
  let shell_result = @tools.execute_builtin(
    ctx,
    "shell",
    @json.parse("{\"command\":\"echo moder-tool\"}"),
    never_cancelled,
  )
  assert_true(shell_result.ok)
  assert_true(shell_result.output.contains("moder-tool"))

  let cancelled_shell = @tools.execute_builtin(
    ctx,
    "shell",
    @json.parse("{\"command\":\"echo never\"}"),
    fn() { true },
  )
  assert_false(cancelled_shell.ok)
  assert_eq(cancelled_shell.error_code, Some("cancelled"))

  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = server.local_addr().port
    group.spawn_bg(no_wait=true, async fn() {
      server.run_forever(async fn(_request, conn) {
        conn.send_response(200, "OK")
        conn.text.write("tool-fetched-content")
      })
    })
    let url = "http://127.0.0.1:" + port.to_string() + "/page"
    let fetch_result = @tools.execute_builtin(
      ctx,
      "fetch_url",
      Json::object(Map([("url", Json::string(url))])),
      never_cancelled,
    )
    assert_true(fetch_result.ok)
    assert_true(fetch_result.output.contains("tool-fetched-content"))
  })
  let _ = try @fs.remove(workspace, recursive=true, allow_missing=true) catch { _ => () }
  let _ = try @fs.remove(session_dir, recursive=true, allow_missing=true) catch { _ => () }
}

async test "Skill builtin renders catalog body and rejects unknown skill" {
  let (workspace, session_dir) = test_workspace_setup()
  let skill_dir = @platform.path_join(workspace, ".moder/skills/deploy")
  @fs.mkdir(skill_dir, recursive=true, allow_existing=true)
  @fs.write_text(
    @platform.path_join(skill_dir, "SKILL.md"),
    "---\nname: deploy\ndescription: Deploy checklist\n---\n\nDEPLOY-BODY\n",
  )
  let ctx : @tools.ToolContext = {
    session_id: "sess_tools",
    turn_id: "turn_skill",
    call_id: "call_skill",
    workspace_root: workspace,
    session_dir: session_dir,
    skills_dirs: [".moder/skills", ".agents/skills"],
  }
  let never_cancelled = fn() { false }
  let loaded = @tools.execute_builtin(
    ctx,
    "Skill",
    @json.parse("{\"skill\":\"deploy\"}"),
    never_cancelled,
  )
  assert_true(loaded.ok)
  assert_true(loaded.output.contains("<skill_content name=\"deploy\">"))
  assert_true(loaded.output.contains("DEPLOY-BODY"))
  assert_true(loaded.output.contains("Base directory for this skill: " + @platform.normalize_path(skill_dir)))
  let missing = @tools.execute_builtin(
    ctx,
    "Skill",
    @json.parse("{\"skill\":\"nope\"}"),
    never_cancelled,
  )
  assert_false(missing.ok)
  assert_eq(missing.error_code, Some("skill_not_found"))
  let invalid = @tools.execute_builtin(
    ctx,
    "Skill",
    @json.parse("{}"),
    never_cancelled,
  )
  assert_false(invalid.ok)
  assert_eq(invalid.error_code, Some("invalid_params"))
  let _ = try @fs.remove(workspace, recursive=true, allow_missing=true) catch { _ => () }
  let _ = try @fs.remove(session_dir, recursive=true, allow_missing=true) catch { _ => () }
}
