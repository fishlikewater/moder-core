pub(all) enum PermissionDecision {
  Allow
  Deny(String)
  Ask(String)
}

pub fn is_valid_permission_mode(mode : String) -> Bool {
  mode == "plan" ||
  mode == "build" ||
  mode == "edit" ||
  mode == "yolo" ||
  mode == "guarded"
}

pub fn tool_category(tool : String) -> String {
  if tool == "read_file" ||
    tool == "list_dir" ||
    tool == "glob" ||
    tool == "grep" ||
    tool == "Skill" {
    "read"
  } else if tool == "write_file" || tool == "edit_file" {
    "write"
  } else if tool == "shell" {
    "shell"
  } else if tool == "fetch_url" || tool == "image_generate" {
    "network"
  } else if tool == "todo_write" {
    "todo"
  } else {
    "other"
  }
}

pub fn is_high_risk_command(command : String) -> Bool {
  let lower = command.to_lower()
  lower.contains("rm -rf") ||
  lower.contains("rm -fr") ||
  lower.contains("rm -r -f") ||
  (lower.contains("remove-item") && lower.contains("-recurse")) ||
  lower.contains("format ") ||
  lower.has_prefix("format ") ||
  lower.contains("diskpart") ||
  lower.contains("mkfs") ||
  lower.contains("shutdown") ||
  lower.contains("del /s") ||
  lower.contains("rd /s") ||
  lower.contains("rmdir /s") ||
  lower.contains(":(){ :|:& };:")
}

fn input_string_field(input : Json, field : String) -> String? {
  match input {
    Object(obj) =>
      match obj.get(field) {
        Some(String(value)) => Some(value)
        _ => None
      }
    _ => None
  }
}

pub fn evaluate_tool(
  mode : String,
  tool : String,
  input : Json,
  workspace_root : String,
) -> PermissionDecision {
  match input_string_field(input, "path") {
    Some(path) => {
      let candidate = @platform.resolve_workspace_path(workspace_root, path)
      if !@platform.is_within_workspace(workspace_root, candidate) {
        return Deny("path_outside_workspace")
      }
    }
    None => ()
  }
  let category = tool_category(tool)
  if mode == "plan" {
    if category == "read" || category == "todo" {
      return Allow
    }
    return Deny("plan_mode_denied")
  }
  if mode == "yolo" {
    return Allow
  }
  if mode == "edit" {
    if category == "read" || category == "write" || category == "todo" {
      return Allow
    }
    return Ask("需审批：" + tool)
  }
  if mode == "guarded" {
    if category == "read" || category == "todo" {
      return Allow
    }
    if category == "shell" {
      let command = match input_string_field(input, "command") {
        Some(value) => value
        None => ""
      }
      if is_high_risk_command(command) {
        return Deny("high_risk_command")
      }
    }
    return Ask("guarded 模式需审批：" + tool)
  }
  if category == "read" || category == "todo" {
    return Allow
  }
  if category == "write" {
    return Ask("在 " + mode + " 模式下写入文件需审批")
  }
  if category == "shell" {
    return Ask("在 " + mode + " 模式下执行命令需审批")
  }
  if category == "network" {
    return Ask("在 " + mode + " 模式下访问网络需审批")
  }
  Ask("工具 " + tool + " 需审批")
}

pub fn evaluate_tool_with_execution_policy(
  mode : String,
  tool : String,
  input : Json,
  workspace_root : String,
  execution_policy : ExecutionPolicy,
) -> PermissionDecision {
  match execution_policy_denies(execution_policy, tool) {
    Some(reason) => Deny(reason)
    None => evaluate_tool(mode, tool, input, workspace_root)
  }
}
