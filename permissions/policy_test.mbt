fn input_json(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn decision_text(decision : @permissions.PermissionDecision) -> String {
  match decision {
    @permissions.PermissionDecision::Allow => "allow"
    @permissions.PermissionDecision::Deny(reason) => "deny:" + reason
    @permissions.PermissionDecision::Ask(reason) => "ask:" + reason
  }
}

test "permission matrix covers read write shell and todo across modes" {
  let root = "C:/Work/proj"
  let read_input = input_json([
    ("path", Json::string("src/a.mbt")),
  ])
  let write_input = input_json([
    ("path", Json::string("src/a.mbt")),
    ("content", Json::string("x")),
  ])
  let shell_input = input_json([
    ("command", Json::string("ls")),
  ])
  let todo_input = input_json([("todos", Json::array([]))])

  assert_eq(decision_text(@permissions.evaluate_tool("plan", "read_file", read_input, root)), "allow")
  assert_eq(decision_text(@permissions.evaluate_tool("plan", "todo_write", todo_input, root)), "allow")
  assert_eq(decision_text(@permissions.evaluate_tool("plan", "write_file", write_input, root)), "deny:plan_mode_denied")
  assert_eq(decision_text(@permissions.evaluate_tool("plan", "shell", shell_input, root)), "deny:plan_mode_denied")

  assert_eq(decision_text(@permissions.evaluate_tool("build", "read_file", read_input, root)), "allow")
  assert_eq(decision_text(@permissions.evaluate_tool("build", "todo_write", todo_input, root)), "allow")
  assert_true(decision_text(@permissions.evaluate_tool("build", "write_file", write_input, root)).has_prefix("ask:"))
  assert_true(decision_text(@permissions.evaluate_tool("build", "shell", shell_input, root)).has_prefix("ask:"))

  assert_eq(decision_text(@permissions.evaluate_tool("edit", "write_file", write_input, root)), "allow")
  assert_true(decision_text(@permissions.evaluate_tool("edit", "shell", shell_input, root)).has_prefix("ask:"))

  assert_eq(decision_text(@permissions.evaluate_tool("yolo", "shell", shell_input, root)), "allow")
  assert_eq(decision_text(@permissions.evaluate_tool("guarded", "read_file", read_input, root)), "allow")
  assert_eq(decision_text(@permissions.evaluate_tool("guarded", "write_file", write_input, root)), "ask:guarded 模式需审批：write_file")
  let skill_input = input_json([("skill", Json::string("deploy"))])
  for mode in ["plan", "build", "edit", "yolo", "guarded"] {
    assert_eq(decision_text(@permissions.evaluate_tool(mode, "Skill", skill_input, root)), "allow")
  }
  let image_input = input_json([("prompt", Json::string("draw a cat"))])
  assert_eq(
    decision_text(@permissions.evaluate_tool("plan", "image_generate", image_input, root)),
    "deny:plan_mode_denied",
  )
  for mode in ["build", "edit", "guarded"] {
    assert_true(
      decision_text(@permissions.evaluate_tool(mode, "image_generate", image_input, root)).has_prefix(
        "ask:",
      ),
    )
  }
  assert_eq(
    decision_text(@permissions.evaluate_tool("yolo", "image_generate", image_input, root)),
    "allow",
  )
}

test "permission rejects workspace escape and guarded high risk commands" {
  let root = "C:/Work/proj"
  let outside = input_json([("path", Json::string("../outside.txt"))])
  let lookalike = input_json([("path", Json::string("C:/Work/proj-other/a.txt"))])
  assert_eq(decision_text(@permissions.evaluate_tool("yolo", "read_file", outside, root)), "deny:path_outside_workspace")
  assert_eq(decision_text(@permissions.evaluate_tool("yolo", "write_file", lookalike, root)), "deny:path_outside_workspace")
  let dangerous = input_json([("command", Json::string("rm -rf /"))])
  let normal = input_json([("command", Json::string("ls -la"))])
  assert_eq(decision_text(@permissions.evaluate_tool("guarded", "shell", dangerous, root)), "deny:high_risk_command")
  assert_true(decision_text(@permissions.evaluate_tool("guarded", "shell", normal, root)).has_prefix("ask:"))
  assert_true(@permissions.is_high_risk_command("format c:"))
  assert_true(@permissions.is_high_risk_command("Remove-Item -Recurse -Force x"))
  assert_false(@permissions.is_high_risk_command("git status"))
}
