async fn test_workspace_setup() -> (String, String) {
  let workspace = @fs.tmpdir(prefix="moder-tools-ws-")
  let session_dir = @fs.tmpdir(prefix="moder-tools-sess-")
  (
    @platform.normalize_path(workspace),
    @platform.normalize_path(session_dir),
  )
}

fn checkpoint_bytes_equal(left : Bytes, right : Bytes) -> Bool {
  if left.length() != right.length() {
    return false
  }
  let mut index = 0
  while index < left.length() {
    if left[index].to_int() != right[index].to_int() {
      return false
    }
    index = index + 1
  }
  true
}

fn checkpoint_has_conflict(
  result : @tools.RewindResult,
  path : String,
  reason : String,
) -> Bool {
  let mut found = false
  for conflict in result.conflicts {
    if conflict.path == path && conflict.reason == reason {
      found = true
    }
  }
  found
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
  assert_eq(@tools.builtin_tool_definitions().length(), 12)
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
  match @tools.find_builtin_definition("image_generate") {
    Some(definition) => {
      let good = @json.parse("{\"prompt\":\"draw a cat\",\"count\":2,\"size\":\"1024x1024\"}")
      assert_eq(@tools.validate_tool_input(definition.input_schema, good), None)
      let missing_prompt = @json.parse("{\"providerId\":\"p1\"}")
      assert_true(
        @tools.validate_tool_input(definition.input_schema, missing_prompt) is Some(_),
      )
      let bad_count = @json.parse("{\"prompt\":\"draw a cat\",\"count\":1.5}")
      assert_true(
        @tools.validate_tool_input(definition.input_schema, bad_count) is Some(_),
      )
      let zero_count = @json.parse("{\"prompt\":\"draw a cat\",\"count\":0}")
      assert_true(
        @tools.validate_tool_input(definition.input_schema, zero_count) is Some(_),
      )
      let high_count = @json.parse("{\"prompt\":\"draw a cat\",\"count\":5}")
      assert_true(
        @tools.validate_tool_input(definition.input_schema, high_count) is Some(_),
      )
      let empty_prompt = @json.parse("{\"prompt\":\"\"}")
      assert_true(
        @tools.validate_tool_input(definition.input_schema, empty_prompt) is Some(_),
      )
    }
    None => fail("image_generate definition missing")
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
    execution_policy: @permissions.ExecutionPolicy::default(),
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
    execution_policy: @permissions.ExecutionPolicy::default(),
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

async test "reliable checkpoints preserve bytes, preview conflicts and fail closed" {
  let (workspace, session_dir) = test_workspace_setup()
  let base_ctx : @tools.ToolContext = {
    session_id: "sess_reliable",
    turn_id: "turn_reliable",
    call_id: "call_reliable",
    workspace_root: workspace,
    session_dir,
    skills_dirs: [],
    execution_policy: @permissions.ExecutionPolicy::default(),
  }
  let never_cancelled = fn() { false }

  let binary_path = @platform.path_join(workspace, "binary.dat")
  let original_bytes = Bytes::from_array([
    b'\x00', b'\xFF', b'\x0D', b'\x0A', b'\xE4', b'\xB8', b'\xAD', b'\x41',
  ])
  @fs.write_binary(@platform.to_os_path(binary_path), original_bytes)
  let write_b = @tools.write_file_checked(
    base_ctx,
    binary_path,
    "B\r\n中文",
    None,
  )
  assert_true(write_b is Ok(_))
  let write_c = @tools.write_file_checked(
    base_ctx,
    binary_path,
    "C\r\n🙂",
    Some(@tools.file_content_hash("B\r\n中文")),
  )
  assert_true(write_c is Ok(_))
  match @tools.write_file_checked(
    base_ctx,
    binary_path,
    "stale",
    Some(@tools.file_content_hash("B\r\n中文")),
  ) {
    Err(reason) => assert_eq(reason, "file_changed")
    Ok(_) => fail("stale base hash should be rejected")
  }
  let restored = @tools.rewind_checkpoints(
    session_dir,
    "turn_reliable",
    workspace,
    false,
  )
  assert_eq(restored.failed.length(), 0)
  assert_true(restored.restored.contains("binary.dat"))
  let bytes_after = @fs.read_binary(@platform.to_os_path(binary_path))
  assert_true(checkpoint_bytes_equal(bytes_after, original_bytes))
  let restored_again = @tools.rewind_checkpoints(
    session_dir,
    "turn_reliable",
    workspace,
    false,
  )
  assert_eq(restored_again.failed.length(), 0)
  assert_true(
    checkpoint_bytes_equal(
      @fs.read_binary(@platform.to_os_path(binary_path)),
      original_bytes,
    ),
  )

  let newline_ctx : @tools.ToolContext = {
    ..base_ctx,
    turn_id: "turn_newline",
  }
  let newline_path = @platform.path_join(workspace, "newline.txt")
  let original_text = "line1\r\n中文🙂\r\nline2\n"
  @fs.write_binary(@platform.to_os_path(newline_path), @utf8.encode(original_text))
  let newline_write = @tools.write_file_checked(
    newline_ctx,
    newline_path,
    "line1\nchanged\r\n",
    Some(@tools.file_content_hash(original_text)),
  )
  assert_true(newline_write is Ok(_))
  let newline_restore = @tools.rewind_checkpoints(
    session_dir,
    "turn_newline",
    workspace,
    false,
  )
  assert_eq(newline_restore.failed.length(), 0)
  assert_eq(@fs.read_text(@platform.to_os_path(newline_path)), original_text)

  let created_ctx : @tools.ToolContext = {
    ..base_ctx,
    turn_id: "turn_created",
  }
  let created_path = @platform.path_join(workspace, "created.txt")
  let create_first = @tools.write_file_checked(
    created_ctx,
    created_path,
    "first",
    None,
  )
  assert_true(create_first is Ok(_))
  let create_second = @tools.write_file_checked(
    created_ctx,
    created_path,
    "second",
    Some(@tools.file_content_hash("first")),
  )
  assert_true(create_second is Ok(_))
  let delete_created = @tools.rewind_checkpoints(
    session_dir,
    "turn_created",
    workspace,
    false,
  )
  assert_eq(delete_created.failed.length(), 0)
  assert_true(delete_created.restored.contains("created.txt"))
  assert_false(@fs.exists(@platform.to_os_path(created_path)))
  let delete_again = @tools.rewind_checkpoints(
    session_dir,
    "turn_created",
    workspace,
    false,
  )
  assert_eq(delete_again.failed.length(), 0)
  assert_false(@fs.exists(@platform.to_os_path(created_path)))

  let replaced_created_ctx : @tools.ToolContext = {
    ..base_ctx,
    turn_id: "turn_replaced_created",
  }
  let replaced_created = @platform.path_join(workspace, "owned-then-user.txt")
  let owned = @tools.write_file_checked(
    replaced_created_ctx,
    replaced_created,
    "owned",
    None,
  )
  assert_true(owned is Ok(_))
  @fs.write_text(@platform.to_os_path(replaced_created), "user replacement")
  let created_conflict = @tools.rewind_checkpoints(
    session_dir,
    "turn_replaced_created",
    workspace,
    false,
  )
  assert_true(created_conflict.restored.is_empty())
  assert_true(created_conflict.failed.contains("owned-then-user.txt"))
  assert_true(
    checkpoint_has_conflict(
      created_conflict,
      "owned-then-user.txt",
      "external_modified",
    ),
  )
  assert_eq(@fs.read_text(@platform.to_os_path(replaced_created)), "user replacement")

  let conflict_ctx : @tools.ToolContext = {
    ..base_ctx,
    turn_id: "turn_conflict",
  }
  let safe_path = @platform.path_join(workspace, "safe.txt")
  let changed_path = @platform.path_join(workspace, "changed.txt")
  @fs.write_text(@platform.to_os_path(safe_path), "A")
  @fs.write_text(@platform.to_os_path(changed_path), "X")
  let safe_write = @tools.write_file_checked(
    conflict_ctx,
    safe_path,
    "B",
    Some(@tools.file_content_hash("A")),
  )
  assert_true(safe_write is Ok(_))
  let changed_write = @tools.write_file_checked(
    conflict_ctx,
    changed_path,
    "Y",
    Some(@tools.file_content_hash("X")),
  )
  assert_true(changed_write is Ok(_))
  let preview = @tools.rewind_checkpoints(
    session_dir,
    "turn_conflict",
    workspace,
    true,
  )
  assert_true(preview.restored.is_empty())
  assert_eq(preview.would_restore.length(), 2)
  assert_eq(@fs.read_text(@platform.to_os_path(safe_path)), "B")
  assert_eq(@fs.read_text(@platform.to_os_path(changed_path)), "Y")
  @fs.write_text(@platform.to_os_path(changed_path), "C")
  let preview_conflict = @tools.rewind_checkpoints(
    session_dir,
    "turn_conflict",
    workspace,
    true,
  )
  assert_true(preview_conflict.failed.contains("changed.txt"))
  assert_true(
    checkpoint_has_conflict(
      preview_conflict,
      "changed.txt",
      "external_modified",
    ),
  )
  assert_true(preview_conflict.would_restore.contains("safe.txt"))
  let partial = @tools.rewind_checkpoints(
    session_dir,
    "turn_conflict",
    workspace,
    false,
  )
  assert_true(partial.restored.contains("safe.txt"))
  assert_true(partial.failed.contains("changed.txt"))
  assert_true(
    checkpoint_has_conflict(partial, "changed.txt", "external_modified"),
  )
  assert_eq(@fs.read_text(@platform.to_os_path(safe_path)), "A")
  assert_eq(@fs.read_text(@platform.to_os_path(changed_path)), "C")

  let preview_turn_ctx : @tools.ToolContext = {
    ..base_ctx,
    turn_id: "turn_preview_change",
  }
  let preview_path = @platform.path_join(workspace, "preview.txt")
  @fs.write_text(@platform.to_os_path(preview_path), "old")
  let preview_write = @tools.write_file_checked(
    preview_turn_ctx,
    preview_path,
    "new",
    Some(@tools.file_content_hash("old")),
  )
  assert_true(preview_write is Ok(_))
  let preview_again = @tools.rewind_checkpoints(
    session_dir,
    "turn_preview_change",
    workspace,
    true,
  )
  assert_true(preview_again.would_restore.contains("preview.txt"))
  @fs.write_text(@platform.to_os_path(preview_path), "user-new")
  let actual_after_preview = @tools.rewind_checkpoints(
    session_dir,
    "turn_preview_change",
    workspace,
    false,
  )
  assert_true(actual_after_preview.failed.contains("preview.txt"))
  assert_true(
    checkpoint_has_conflict(
      actual_after_preview,
      "preview.txt",
      "external_modified",
    ),
  )
  assert_eq(@fs.read_text(@platform.to_os_path(preview_path)), "user-new")

  let corrupt_backup_ctx : @tools.ToolContext = {
    ..base_ctx,
    turn_id: "turn_corrupt_backup",
  }
  let corrupt_backup_path = @platform.path_join(workspace, "corrupt-backup.txt")
  @fs.write_text(@platform.to_os_path(corrupt_backup_path), "original")
  let corrupt_write = @tools.write_file_checked(
    corrupt_backup_ctx,
    corrupt_backup_path,
    "changed",
    Some(@tools.file_content_hash("original")),
  )
  assert_true(corrupt_write is Ok(_))
  let corrupt_backup_file = @platform.path_join(
    @tools.checkpoint_root(session_dir, "turn_corrupt_backup"),
    "corrupt-backup.txt",
  )
  @fs.write_binary(@platform.to_os_path(corrupt_backup_file), @utf8.encode("corrupted"))
  let corrupt_backup_result = @tools.rewind_checkpoints(
    session_dir,
    "turn_corrupt_backup",
    workspace,
    false,
  )
  assert_true(
    checkpoint_has_conflict(
      corrupt_backup_result,
      "corrupt-backup.txt",
      "backup_corrupt",
    ),
  )
  assert_eq(
    @fs.read_text(@platform.to_os_path(corrupt_backup_path)),
    "changed",
  )

  let legacy_root = @tools.checkpoint_root(session_dir, "turn_legacy")
  @fs.mkdir(@platform.to_os_path(legacy_root), recursive=true, allow_existing=true)
  @fs.write_binary(
    @platform.to_os_path(@platform.path_join(legacy_root, "legacy.txt")),
    @utf8.encode("legacy-original"),
  )
  @fs.write_binary(
    @platform.to_os_path(@tools.checkpoint_manifest_path(session_dir, "turn_legacy")),
    @utf8.encode("{\"entries\":[{\"path\":\"legacy.txt\",\"existed\":true}]}"),
  )
  let legacy_path = @platform.path_join(workspace, "legacy.txt")
  @fs.write_text(@platform.to_os_path(legacy_path), "user-current")
  let legacy_result = @tools.rewind_checkpoints(
    session_dir,
    "turn_legacy",
    workspace,
    false,
  )
  assert_true(legacy_result.failed.contains("legacy.txt"))
  assert_true(
    checkpoint_has_conflict(legacy_result, "legacy.txt", "version_unknown"),
  )
  assert_eq(@fs.read_text(@platform.to_os_path(legacy_path)), "user-current")

  let corrupt_manifest_root = @tools.checkpoint_root(session_dir, "turn_corrupt_manifest")
  @fs.mkdir(
    @platform.to_os_path(corrupt_manifest_root),
    recursive=true,
    allow_existing=true,
  )
  @fs.write_binary(
    @platform.to_os_path(
      @tools.checkpoint_manifest_path(session_dir, "turn_corrupt_manifest"),
    ),
    @utf8.encode("{invalid"),
  )
  let corrupt_manifest_path = @platform.path_join(workspace, "manifest-target.txt")
  @fs.write_text(@platform.to_os_path(corrupt_manifest_path), "preserved")
  let corrupt_manifest_result = @tools.rewind_checkpoints(
    session_dir,
    "turn_corrupt_manifest",
    workspace,
    false,
  )
  assert_true(
    checkpoint_has_conflict(
      corrupt_manifest_result,
      ".manifest.json",
      "manifest_corrupt",
    ),
  )
  assert_eq(
    @fs.read_text(@platform.to_os_path(corrupt_manifest_path)),
    "preserved",
  )

  let blocked_ctx : @tools.ToolContext = {
    ..base_ctx,
    turn_id: "turn_bad_backup",
  }
  let blocked_target = @platform.path_join(workspace, "blocked.txt")
  @fs.write_text(@platform.to_os_path(blocked_target), "untouched")
  let checkpoints_dir = @platform.path_join(session_dir, "checkpoints")
  @fs.mkdir(@platform.to_os_path(checkpoints_dir), recursive=true, allow_existing=true)
  let blocked_root = @tools.checkpoint_root(session_dir, "turn_bad_backup")
  @fs.write_binary(@platform.to_os_path(blocked_root), @utf8.encode("blocker"))
  let blocked_write = @tools.execute_builtin(
    blocked_ctx,
    "write_file",
    @json.parse("{\"path\":\"blocked.txt\",\"content\":\"new\"}"),
    never_cancelled,
  )
  assert_false(blocked_write.ok)
  assert_eq(blocked_write.error_code, Some("checkpoint_failed"))
  assert_eq(@fs.read_text(@platform.to_os_path(blocked_target)), "untouched")

  let bad_manifest_ctx : @tools.ToolContext = {
    ..base_ctx,
    turn_id: "turn_bad_manifest",
  }
  let bad_manifest_target = @platform.path_join(workspace, "bad-manifest.txt")
  @fs.write_text(@platform.to_os_path(bad_manifest_target), "untouched-manifest")
  let bad_manifest_root = @tools.checkpoint_root(session_dir, "turn_bad_manifest")
  @fs.mkdir(@platform.to_os_path(bad_manifest_root), recursive=true, allow_existing=true)
  @fs.mkdir(
    @platform.to_os_path(
      @tools.checkpoint_manifest_path(session_dir, "turn_bad_manifest"),
    ),
    recursive=true,
    allow_existing=true,
  )
  let bad_manifest_write = @tools.execute_builtin(
    bad_manifest_ctx,
    "write_file",
    @json.parse("{\"path\":\"bad-manifest.txt\",\"content\":\"new\"}"),
    never_cancelled,
  )
  assert_false(bad_manifest_write.ok)
  assert_eq(bad_manifest_write.error_code, Some("checkpoint_failed"))
  assert_eq(
    @fs.read_text(@platform.to_os_path(bad_manifest_target)),
    "untouched-manifest",
  )

  let concurrent_ctx : @tools.ToolContext = {
    ..base_ctx,
    turn_id: "turn_concurrent",
  }
  let concurrent_path = @platform.path_join(workspace, "concurrent.txt")
  @fs.write_text(@platform.to_os_path(concurrent_path), "original")
  let concurrent_base = @tools.write_file_checked(
    concurrent_ctx,
    concurrent_path,
    "base",
    Some(@tools.file_content_hash("original")),
  )
  assert_true(concurrent_base is Ok(_))
  let concurrent_outcomes : Array[String] = []
  @async.with_task_group(group => {
    group.spawn_bg(async fn() {
      match @tools.write_file_checked(
        concurrent_ctx,
        concurrent_path,
        "first",
        Some(@tools.file_content_hash("base")),
      ) {
        Ok(_) => concurrent_outcomes.push("ok")
        Err(reason) => concurrent_outcomes.push(reason)
      }
    })
    group.spawn_bg(async fn() {
      match @tools.write_file_checked(
        concurrent_ctx,
        concurrent_path,
        "second",
        Some(@tools.file_content_hash("base")),
      ) {
        Ok(_) => concurrent_outcomes.push("ok")
        Err(reason) => concurrent_outcomes.push(reason)
      }
    })
  })
  assert_eq(concurrent_outcomes.length(), 2)
  let mut concurrent_ok = 0
  let mut concurrent_rejected = 0
  for outcome in concurrent_outcomes {
    if outcome == "ok" {
      concurrent_ok = concurrent_ok + 1
    } else if outcome == "file_changed" {
      concurrent_rejected = concurrent_rejected + 1
    }
  }
  assert_eq(concurrent_ok, 1)
  assert_eq(concurrent_rejected, 1)
  let concurrent_restore = @tools.rewind_checkpoints(
    session_dir,
    "turn_concurrent",
    workspace,
    false,
  )
  assert_eq(concurrent_restore.failed.length(), 0)
  assert_eq(@fs.read_text(@platform.to_os_path(concurrent_path)), "original")

  let _ = try @fs.remove(@platform.to_os_path(workspace), recursive=true, allow_missing=true) catch { _ => () }
  let _ = try @fs.remove(@platform.to_os_path(session_dir), recursive=true, allow_missing=true) catch { _ => () }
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
    execution_policy: @permissions.ExecutionPolicy::default(),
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
    let mut fetched_user_agent = ""
    group.spawn_bg(no_wait=true, async fn() {
      server.run_forever(async fn(request, conn) {
        match request.headers.get(@http.CaseInsensitiveString("User-Agent")) {
          Some(value) => fetched_user_agent = value
          None => ()
        }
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
    assert_eq(fetched_user_agent, @platform.user_agent())
    assert_eq(fetched_user_agent.has_prefix("Moder/"), true)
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
    execution_policy: @permissions.ExecutionPolicy::default(),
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

async test "shell tool enforces platform sandbox policy and bounded execution" {
  let (workspace, session_dir) = test_workspace_setup()
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [workspace, session_dir] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let spec = @platform.resolve_sandbox_shell()
  let is_ps = spec.program.to_lower().contains("powershell") ||
    spec.program.to_lower().contains("pwsh")
  let base_policy : @permissions.ExecutionPolicy = {
    sandbox: "platform",
    filesystem: "workspace",
    network: "deny",
    process: "restricted",
    environment: "stripped",
    max_output_bytes: 4096,
    max_duration_ms: 15000,
    max_processes: 4,
  }
  let ctx : @tools.ToolContext = {
    session_id: "sess_sandbox_tools",
    turn_id: "turn_sandbox_tools",
    call_id: "call_sandbox_shell",
    workspace_root: workspace,
    session_dir,
    skills_dirs: [],
    execution_policy: base_policy,
  }
  let ok_command = if is_ps {
    "Write-Output 'sandbox-tool-ok'"
  } else {
    "printf 'sandbox-tool-ok\\n'"
  }
  if !@platform.sandbox_available() {
    let marker = @platform.path_join(workspace, "sandbox-fallback.txt")
    let marker_os = @platform.to_os_path(marker).replace_all(old="'", new="''")
    let fallback_command = if is_ps {
      "Set-Content -Path '" + marker_os + "' -Value 'fallback' -Encoding UTF8"
    } else {
      "printf fallback > '" + marker_os + "'"
    }
    let result = @tools.execute_builtin(
      ctx,
      "shell",
      @json.parse("{\"command\":" + Json::string(fallback_command).stringify() + "}"),
      fn() { false },
    )
    assert_false(result.ok)
    assert_eq(result.error_code, Some("sandbox_unavailable"))
    assert_true(
      match result.error_message {
        Some(message) => message.has_prefix("sandbox_unavailable: ")
        None => false
      },
    )
    assert_false(@fs.exists(marker))
    return
  }
  let ok_result = @tools.execute_builtin(
    ctx,
    "shell",
    @json.parse("{\"command\":" + Json::string(ok_command).stringify() + "}"),
    fn() { false },
  )
  if !ok_result.ok {
    let code = match ok_result.error_code {
      Some(value) => value
      None => ""
    }
    let message = match ok_result.error_message {
      Some(value) => value
      None => ""
    }
    fail(
      "sandbox shell failed: " +
      code +
      ": " +
      message +
      " output=" +
      ok_result.output +
      " program=" +
      spec.program +
      " workspace=" +
      workspace +
      " capability=" +
      @platform.sandbox_capability_json().stringify(),
    )
  }
  assert_true(ok_result.output.contains("sandbox-tool-ok"))

  let unsupported_ctx : @tools.ToolContext = {
    ..ctx,
    execution_policy: { ..base_policy, network: "approval" },
  }
  let unsupported_marker = @platform.path_join(workspace, "sandbox-policy-unsupported.txt")
  let unsupported_os = @platform.to_os_path(unsupported_marker).replace_all(
    old="'",
    new="''",
  )
  let unsupported_command = if is_ps {
    "Set-Content -Path '" + unsupported_os + "' -Value 'should-not-run'"
  } else {
    "printf nope > '" + unsupported_os + "'"
  }
  let unsupported_result = @tools.execute_builtin(
    unsupported_ctx,
    "shell",
    @json.parse(
      "{\"command\":" + Json::string(unsupported_command).stringify() + "}",
    ),
    fn() { false },
  )
  assert_false(unsupported_result.ok)
  assert_eq(unsupported_result.error_code, Some("sandbox_policy_unsupported"))
  assert_false(@fs.exists(unsupported_marker))

  let output_ctx : @tools.ToolContext = {
    ..ctx,
    execution_policy: { ..base_policy, max_output_bytes: 128 },
  }
  let output_command = if is_ps {
    "for ($i = 0; $i -lt 500; $i++) { Write-Output '0123456789012345678901234567890123456789' }"
  } else {
    "i=0; while [ $i -lt 500 ]; do printf '0123456789012345678901234567890123456789\\n'; i=$((i+1)); done"
  }
  let output_result = @tools.execute_builtin(
    output_ctx,
    "shell",
    @json.parse("{\"command\":" + Json::string(output_command).stringify() + "}"),
    fn() { false },
  )
  assert_false(output_result.ok)
  assert_eq(output_result.error_code, Some("output_limit"))
  assert_true(output_result.truncated)
  assert_true(output_result.output.length() <= 128)

  let timeout_ctx : @tools.ToolContext = {
    ..ctx,
    execution_policy: { ..base_policy, max_duration_ms: 800 },
  }
  let sleep_command = if is_ps { "Start-Sleep -Seconds 10" } else { "sleep 10" }
  let timeout_result = @tools.execute_builtin(
    timeout_ctx,
    "shell",
    @json.parse("{\"command\":" + Json::string(sleep_command).stringify() + "}"),
    fn() { false },
  )
  assert_false(timeout_result.ok)
  assert_eq(timeout_result.error_code, Some("timeout"))

  let started_at = @env.now()
  let cancel_result = @tools.execute_builtin(
    ctx,
    "shell",
    @json.parse("{\"command\":" + Json::string(sleep_command).stringify() + "}"),
    fn() { @env.now() - started_at > 500UL },
  )
  assert_false(cancel_result.ok)
  assert_eq(cancel_result.error_code, Some("cancelled"))
}

fn tool_test_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn tool_test_verbatim_path(path : String) -> String {
  let norm = @platform.normalize_path(path)
  if @platform.is_windows() {
    "\\\\?\\" + norm.replace_all(old="/", new="\\")
  } else {
    norm
  }
}

async test "file tools accept verbatim workspace roots and reject namespaces" {
  let workspace = @fs.tmpdir(prefix="moder-tools-verbatim-ws-")
  let session_dir = @fs.tmpdir(prefix="moder-tools-verbatim-sess-")
  let workspace_norm = @platform.normalize_path(workspace)
  let session_norm = @platform.normalize_path(session_dir)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [workspace, session_dir] {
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
  let verbatim_root = tool_test_verbatim_path(workspace_norm)
  let verbatim_session = tool_test_verbatim_path(session_norm)
  let ctx : @tools.ToolContext = {
    session_id: "sess_verbatim_tools",
    turn_id: "turn_verbatim",
    call_id: "call_verbatim_1",
    workspace_root: verbatim_root,
    session_dir: verbatim_session,
    skills_dirs: [],
    execution_policy: @permissions.ExecutionPolicy::default(),
  }
  let never_cancelled = fn() { false }
  let written = @tools.execute_builtin(
    ctx,
    "write_file",
    @json.parse("{\"path\":\"nested/hello.txt\",\"content\":\"verbatim hello\\n\"}"),
    never_cancelled,
  )
  assert_true(written.ok)
  let hello_path = @platform.path_join(workspace_norm, "nested/hello.txt")
  assert_true(@fs.exists(@platform.to_os_path(hello_path)))
  assert_true(
    @fs.read_text(@platform.to_os_path(hello_path)).contains("verbatim hello"),
  )

  let absolute_read = @tools.execute_builtin(
    ctx,
    "read_file",
    tool_test_obj([("path", Json::string(tool_test_verbatim_path(hello_path)))]),
    never_cancelled,
  )
  assert_true(absolute_read.ok)
  assert_true(absolute_read.output.contains("verbatim hello"))

  let absolute_write = @tools.execute_builtin(
    ctx,
    "write_file",
    tool_test_obj([
      ("path", Json::string(tool_test_verbatim_path(@platform.path_join(workspace_norm, "abs.txt")))),
      ("content", Json::string("absolute verbatim")),
    ]),
    never_cancelled,
  )
  assert_true(absolute_write.ok)
  assert_true(@fs.exists(@platform.to_os_path(@platform.path_join(workspace_norm, "abs.txt"))))

  let edited = @tools.execute_builtin(
    ctx,
    "edit_file",
    @json.parse("{\"path\":\"nested/hello.txt\",\"oldText\":\"verbatim\",\"newText\":\"fixed\"}"),
    never_cancelled,
  )
  assert_true(edited.ok)
  assert_true(
    @fs.read_text(@platform.to_os_path(hello_path)).contains("fixed hello"),
  )

  let listed = @tools.execute_builtin(
    ctx,
    "list_dir",
    @json.parse("{\"path\":\".\",\"recursive\":true}"),
    never_cancelled,
  )
  assert_true(listed.ok)
  assert_true(listed.output.contains("nested/hello.txt"))
  assert_true(listed.output.contains("abs.txt"))

  let globbed = @tools.execute_builtin(
    ctx,
    "glob",
    @json.parse("{\"pattern\":\"**/*.txt\"}"),
    never_cancelled,
  )
  assert_true(globbed.ok)
  assert_true(globbed.output.contains("nested/hello.txt"))

  let grepped = @tools.execute_builtin(
    ctx,
    "grep",
    @json.parse("{\"pattern\":\"fixed hello\"}"),
    never_cancelled,
  )
  assert_true(grepped.ok)
  assert_true(grepped.output.contains("nested/hello.txt:1:fixed hello"))

  let shell_result = @tools.execute_builtin(
    ctx,
    "shell",
    @json.parse("{\"command\":\"echo verbatim-shell\"}"),
    never_cancelled,
  )
  assert_true(shell_result.ok)
  assert_true(shell_result.output.contains("verbatim-shell"))

  let checkpoint_file = @platform.path_join(workspace_norm, "checkpoint.txt")
  @fs.write_text(@platform.to_os_path(checkpoint_file), "before\n")
  let checkpoint_ctx : @tools.ToolContext = {
    session_id: "sess_verbatim_tools",
    turn_id: "turn_verbatim_backup",
    call_id: "call_verbatim_2",
    workspace_root: verbatim_root,
    session_dir: verbatim_session,
    skills_dirs: [],
    execution_policy: @permissions.ExecutionPolicy::default(),
  }
  let checkpoint_edit = @tools.execute_builtin(
    checkpoint_ctx,
    "edit_file",
    @json.parse("{\"path\":\"checkpoint.txt\",\"oldText\":\"before\",\"newText\":\"after\"}"),
    never_cancelled,
  )
  assert_true(checkpoint_edit.ok)
  assert_true(
    @fs.read_text(@platform.to_os_path(checkpoint_file)).contains("after"),
  )
  let backup_path = @platform.path_join(
    @tools.checkpoint_root(verbatim_session, "turn_verbatim_backup"),
    "checkpoint.txt",
  )
  assert_true(@fs.exists(@platform.to_os_path(backup_path)))
  let (restored, failed) = @tools.restore_checkpoints(
    verbatim_session,
    "turn_verbatim_backup",
    verbatim_root,
  )
  assert_eq(failed.length(), 0)
  assert_true(restored.contains("checkpoint.txt"))
  assert_true(
    @fs.read_text(@platform.to_os_path(checkpoint_file)).contains("before"),
  )

  for raw in [
    "\\\\?\\GLOBALROOT\\Device\\HarddiskVolume1\\Windows\\win.ini",
    "\\\\?\\Volume{abc}\\file.txt",
    "\\\\.\\COM1",
  ] {
    let rejected = @tools.execute_builtin(
      ctx,
      "read_file",
      tool_test_obj([("path", Json::string(raw))]),
      never_cancelled,
    )
    assert_false(rejected.ok)
    assert_eq(rejected.error_code, Some("path_outside_workspace"))
  }
}

async test "file tools handle long paths and reserved Windows names" {
  let workspace = @fs.tmpdir(prefix="moder-tools-long-ws-")
  let session_dir = @fs.tmpdir(prefix="moder-tools-long-sess-")
  let workspace_norm = @platform.normalize_path(workspace)
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [workspace, session_dir] {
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
  let ctx : @tools.ToolContext = {
    session_id: "sess_long_tools",
    turn_id: "turn_long",
    call_id: "call_long_1",
    workspace_root: workspace_norm,
    session_dir: session_dir,
    skills_dirs: [],
    execution_policy: @permissions.ExecutionPolicy::default(),
  }
  let never_cancelled = fn() { false }
  let segments : Array[String] = []
  let mut index = 0
  while index < 9 {
    segments.push(
      "segment-" + index.to_string() + "-abcdefghijklmnopqrstuvwxyz0123456789",
    )
    index = index + 1
  }
  let long_rel = segments.join("/").to_string() + "/deep.txt"
  let long_abs = @platform.path_join(workspace_norm, long_rel)
  assert_true(long_abs.length() > 260)
  if @platform.is_windows() {
    assert_true(@platform.to_os_path(long_abs).has_prefix("\\\\?\\"))
  }
  let written = @tools.execute_builtin(
    ctx,
    "write_file",
    tool_test_obj([
      ("path", Json::string(long_rel)),
      ("content", Json::string("long-content")),
    ]),
    never_cancelled,
  )
  assert_true(written.ok)
  assert_eq(
    @fs.read_text(@platform.to_os_path(long_abs)).contains("long-content"),
    true,
  )
  let read_back = @tools.execute_builtin(
    ctx,
    "read_file",
    tool_test_obj([("path", Json::string(long_rel))]),
    never_cancelled,
  )
  assert_true(read_back.ok)
  assert_true(read_back.output.contains("long-content"))
  let edited = @tools.execute_builtin(
    ctx,
    "edit_file",
    tool_test_obj([
      ("path", Json::string(long_rel)),
      ("oldText", Json::string("long-content")),
      ("newText", Json::string("deep-content")),
    ]),
    never_cancelled,
  )
  assert_true(edited.ok)
  assert_true(
    @fs.read_text(@platform.to_os_path(long_abs)).contains("deep-content"),
  )
  let globbed = @tools.execute_builtin(
    ctx,
    "glob",
    @json.parse("{\"pattern\":\"**/*.txt\"}"),
    never_cancelled,
  )
  assert_true(globbed.ok)
  assert_true(globbed.output.contains("deep.txt"))
  let grepped = @tools.execute_builtin(
    ctx,
    "grep",
    @json.parse("{\"pattern\":\"deep-content\"}"),
    never_cancelled,
  )
  assert_true(grepped.ok)
  assert_true(grepped.output.contains("deep.txt:1:deep-content"))

  let reserved = @tools.execute_builtin(
    ctx,
    "write_file",
    @json.parse("{\"path\":\"reserved/NUL.txt\",\"content\":\"reserved-ok\"}"),
    never_cancelled,
  )
  assert_true(reserved.ok)
  let reserved_read = @tools.execute_builtin(
    ctx,
    "read_file",
    @json.parse("{\"path\":\"reserved/NUL.txt\"}"),
    never_cancelled,
  )
  assert_true(reserved_read.ok)
  assert_true(reserved_read.output.contains("reserved-ok"))
}

fn ordinary_shell_quote(value : String) -> String {
  "'" + value.replace_all(old="'", new="''") + "'"
}

fn ordinary_shell_is_powershell(spec : @platform.ShellSpec) -> Bool {
  let lower = spec.program.to_lower()
  lower.contains("powershell") || lower.contains("pwsh")
}

async test "ordinary shell enforces effective duration output and cleanup limits" {
  let (workspace, session_dir) = test_workspace_setup()
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [workspace, session_dir] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let spec = @platform.resolve_shell()
  let is_ps = ordinary_shell_is_powershell(spec)
  let policy : @permissions.ExecutionPolicy = {
    ..@permissions.ExecutionPolicy::default(),
    max_output_bytes: 128,
    max_duration_ms: 5000,
  }
  let ctx : @tools.ToolContext = {
    session_id: "sess_shell_limits",
    turn_id: "turn_shell_limits",
    call_id: "call_shell_limits",
    workspace_root: workspace,
    session_dir,
    skills_dirs: [],
    execution_policy: policy,
  }
  let success_command = if is_ps {
    "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8; Write-Output '你好-moder'"
  } else {
    "printf '你好-moder\\n'"
  }
  let success_started = @env.now()
  let success = @tools.execute_builtin(
    ctx,
    "shell",
    @json.parse(
      "{\"command\":" +
      Json::string(success_command).stringify() +
      ",\"timeoutMs\":60000}",
    ),
    fn() { false },
  )
  if !success.ok {
    let code = match success.error_code { Some(value) => value; None => "none" }
    let message = match success.error_message { Some(value) => value; None => "none" }
    fail(
      "shell success failed: code=" + code + ", message=" + message +
      ", elapsedMs=" + (@env.now() - success_started).to_string() +
      ", shell=" + spec.program,
    )
  }
  assert_true(success.output.contains("你好-moder"))

  let noisy_command = if is_ps {
    "$out='A'*64; $err='B'*64; for ($i=0; $i -lt 40; $i++) { [Console]::Out.Write($out); [Console]::Error.Write($err) }; Start-Sleep -Milliseconds 800"
  } else {
    "i=0; while [ $i -lt 40 ]; do printf '%064d' 0; printf '%064d' 1 >&2; i=$((i+1)); done; sleep 0.8"
  }
  let noisy = @tools.execute_builtin(
    ctx,
    "shell",
    @json.parse(
      "{\"command\":" + Json::string(noisy_command).stringify() + "}",
    ),
    fn() { false },
  )
  assert_false(noisy.ok)
  assert_eq(noisy.error_code, Some("output_limit"))
  assert_true(noisy.truncated)
  assert_true(@utf8.encode(noisy.output).length() <= 128)
  assert_true(noisy.output.length() > 0)

  let sleep_command = if is_ps { "Start-Sleep -Seconds 5" } else { "sleep 5" }
  let timeout_ctx : @tools.ToolContext = {
    ..ctx,
    execution_policy: { ..policy, max_duration_ms: 350 },
  }
  let started_timeout = @env.now()
  let timeout_result = @tools.execute_builtin(
    timeout_ctx,
    "shell",
    @json.parse(
      "{\"command\":" +
      Json::string(sleep_command).stringify() +
      ",\"timeoutMs\":60000}",
    ),
    fn() { false },
  )
  assert_false(timeout_result.ok)
  assert_eq(timeout_result.error_code, Some("timeout"))
  assert_true(@env.now() - started_timeout < 4500UL)

  let request_timeout_ctx : @tools.ToolContext = {
    ..ctx,
    execution_policy: { ..policy, max_duration_ms: 5000 },
  }
  let request_timeout = @tools.execute_builtin(
    request_timeout_ctx,
    "shell",
    @json.parse(
      "{\"command\":" +
      Json::string(sleep_command).stringify() +
      ",\"timeoutMs\":250}",
    ),
    fn() { false },
  )
  assert_false(request_timeout.ok)
  assert_eq(request_timeout.error_code, Some("timeout"))

  let start_marker = @platform.path_join(workspace, "shell-cancel-started.txt")
  let late_marker = @platform.path_join(workspace, "shell-cancel-late.txt")
  let cancel_command = if is_ps {
    "Set-Content -Path " +
    ordinary_shell_quote(@platform.to_os_path(start_marker)) +
    " -Value 'started' -Encoding UTF8; Start-Sleep -Seconds 2; Set-Content -Path " +
    ordinary_shell_quote(@platform.to_os_path(late_marker)) +
    " -Value 'late' -Encoding UTF8"
  } else {
    "printf started > " +
    ordinary_shell_quote(@platform.to_os_path(start_marker)) +
    "; sleep 2; printf late > " +
    ordinary_shell_quote(@platform.to_os_path(late_marker))
  }
  let cancel_started = @env.now()
  let cancel_result = @tools.execute_builtin(
    request_timeout_ctx,
    "shell",
    @json.parse(
      "{\"command\":" + Json::string(cancel_command).stringify() + "}",
    ),
    fn() {
      @env.now() - cancel_started > 600UL
    },
  )
  assert_false(cancel_result.ok)
  assert_eq(cancel_result.error_code, Some("cancelled"))
  @async.sleep(2100)
  assert_false(@fs.exists(@platform.to_os_path(late_marker)))

  let original = @env.get_env_var("MODER_TEST_FAIL_PROCESS_TREE_CLEANUP")
  @env.set_env_var("MODER_TEST_FAIL_PROCESS_TREE_CLEANUP", "1")
  defer {
    match original {
      Some(value) =>
        @env.set_env_var("MODER_TEST_FAIL_PROCESS_TREE_CLEANUP", value)
      None => @env.unset_env_var("MODER_TEST_FAIL_PROCESS_TREE_CLEANUP")
    }
  }
  let cleanup_failed = @tools.execute_builtin(
    timeout_ctx,
    "shell",
    @json.parse(
      "{\"command\":" + Json::string(sleep_command).stringify() + "}",
    ),
    fn() { false },
  )
  assert_false(cleanup_failed.ok)
  assert_eq(cleanup_failed.error_code, Some("cleanup_failed"))
  match cleanup_failed.error_message {
    Some(message) =>
      assert_true(message.has_prefix("process_tree_cleanup_failed: "))
    None => fail("cleanup failure must include a reason")
  }
}
