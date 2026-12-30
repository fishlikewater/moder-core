fn read_optional_string_field(
  id : Json,
  params : Map[String, Json],
  field : String,
) -> (String?, Json?) {
  match params.get(field) {
    Some(String(value)) => (Some(value), None)
    Some(_) =>
      (
        None,
        Some(
          invalid_params_response(
            id,
            field,
            "expected string",
            "invalid_params: " + field + " must be a string",
          ),
        ),
      )
    None => (None, None)
  }
}

fn validate_workspace_paths(
  id : Json,
  root : String,
  paths : Array[String],
  field : String,
) -> Json? {
  for path in paths {
    match @workspace.resolve_workspace_file(root, path) {
      Some(_) => ()
      None =>
        return Some(
          invalid_params_response(
            id,
            field,
            "path must stay inside workspace root",
            "invalid_params: " + field + " contains a path outside workspace root",
          ),
        )
    }
  }
  None
}

fn read_workspace_string_list(
  id : Json,
  params : Map[String, Json],
  field : String,
  inside_root : Bool,
  root : String,
) -> (Array[String]?, Json?) {
  match params.get(field) {
    Some(Array(items)) => {
      let values : Array[String] = []
      for item in items {
        match item {
          String(value) => {
            let trimmed = value.trim().to_owned()
            if trimmed.is_empty() {
              return (
                None,
                Some(
                  invalid_params_response(
                    id,
                    field,
                    "expected non-empty strings",
                    "invalid_params: " + field + " entries must be non-empty strings",
                  ),
                ),
              )
            }
            if inside_root {
              match @workspace.resolve_workspace_file(root, trimmed) {
                Some(_) => values.push(trimmed)
                None =>
                  return (
                    None,
                    Some(
                      invalid_params_response(
                        id,
                        field,
                        "path must stay inside workspace root",
                        "invalid_params: " + field + " contains a path outside workspace root",
                      ),
                    ),
                  )
              }
            } else {
              let normalized = @platform.normalize_path(trimmed)
              if @platform.is_windows_namespaced_path(normalized) {
                return (
                  None,
                  Some(
                    invalid_params_response(
                      id,
                      field,
                      "unsupported Windows namespace path",
                      "invalid_params: " + field + " contains an unsupported Windows namespace path",
                    ),
                  ),
                )
              }
              values.push(normalized)
            }
          }
          _ =>
            return (
              None,
              Some(
                invalid_params_response(
                  id,
                  field,
                  "expected strings",
                  "invalid_params: " + field + " must contain strings",
                ),
              ),
            )
        }
      }
      (Some(values), None)
    }
    Some(_) =>
      (
        None,
        Some(
          invalid_params_response(
            id,
            field,
            "expected array",
            "invalid_params: " + field + " must be an array",
          ),
        ),
      )
    None => (None, None)
  }
}

fn execution_policy_string_value(
  map : Map[String, Json],
  key : String,
  current : String,
) -> (String, Bool) {
  match map.get(key) {
    None => (current, true)
    Some(String(value)) if !value.trim().is_empty() => (value.trim().to_owned(), true)
    _ => (current, false)
  }
}

fn execution_policy_integer_value(
  map : Map[String, Json],
  key : String,
  current : Int,
) -> (Int, Bool) {
  match map.get(key) {
    None => (current, true)
    Some(Number(value, ..)) if value == value.to_int64().to_double() =>
      (value.to_int64().to_int(), true)
    _ => (current, false)
  }
}

fn read_execution_policy(
  id : Json,
  params : Map[String, Json],
  current : @permissions.ExecutionPolicy,
) -> (@permissions.ExecutionPolicy, Json?) {
  match params.get("executionPolicy") {
    None => (current, None)
    Some(Object(map)) => {
      for key, _ in map {
        if key != "filesystem" && key != "network" && key != "process" &&
          key != "environment" && key != "sandbox" && key != "maxOutputBytes" &&
          key != "maxDurationMs" && key != "maxProcesses" {
          return (
            current,
            Some(
              invalid_params_response(
                id,
                "executionPolicy." + key,
                "unknown execution policy field",
                "invalid_params: executionPolicy." + key + " is not supported",
              ),
            ),
          )
        }
      }
      let (filesystem, filesystem_ok) = execution_policy_string_value(
        map,
        "filesystem",
        current.filesystem,
      )
      let (network, network_ok) = execution_policy_string_value(map, "network", current.network)
      let (process, process_ok) = execution_policy_string_value(map, "process", current.process)
      let (environment, environment_ok) = execution_policy_string_value(
        map,
        "environment",
        current.environment,
      )
      let (sandbox, sandbox_ok) = execution_policy_string_value(map, "sandbox", current.sandbox)
      let (max_output_bytes, max_output_ok) = execution_policy_integer_value(
        map,
        "maxOutputBytes",
        current.max_output_bytes,
      )
      let (max_duration_ms, max_duration_ok) = execution_policy_integer_value(
        map,
        "maxDurationMs",
        current.max_duration_ms,
      )
      let (max_processes, max_processes_ok) = execution_policy_integer_value(
        map,
        "maxProcesses",
        current.max_processes,
      )
      let policy : @permissions.ExecutionPolicy = {
        filesystem: filesystem,
        network: network,
        process: process,
        environment: environment,
        sandbox: sandbox,
        max_output_bytes: max_output_bytes,
        max_duration_ms: max_duration_ms,
        max_processes: max_processes,
      }
      if !filesystem_ok || !network_ok || !process_ok || !environment_ok ||
        !sandbox_ok || !max_output_ok || !max_duration_ok || !max_processes_ok ||
        !policy.is_valid() {
        return (
          current,
          Some(
            invalid_params_response(
              id,
              "executionPolicy",
              "expected valid policy values and positive resource limits",
              "invalid_params: executionPolicy is invalid",
            ),
          ),
        )
      }
      (policy, None)
    }
    Some(_) => (
      current,
      Some(
        invalid_params_response(
          id,
          "executionPolicy",
          "expected object",
          "invalid_params: executionPolicy must be an object",
        ),
      ),
    )
  }
}

pub fn Server::handle_workspace_configure(
  self : Server,
  id : Json,
  params : Map[String, Json],
) -> Json {
  let mut workspace_id = self.workspace_config.workspace_id
  let mut root = self.workspace_config.root
  let mut additional_dirs = self.workspace_config.additional_dirs.copy()
  let mut instructions_files = self.workspace_config.instructions_files.copy()
  let mut skills_dirs = self.workspace_config.skills_dirs.copy()
  let original_root = self.workspace_config.root
  let original_hooks_file = self.workspace_config.hooks_file
  let mut hooks_file = self.workspace_config.hooks_file
  let mut hooks_trusted = self.workspace_config.hooks_trusted
  let mut hooks_trusted_explicit = false
  let mut permission_mode = self.workspace_config.permission_mode
  let mut shell_program = self.workspace_config.shell_program
  let (execution_policy, execution_policy_error) = read_execution_policy(
    id,
    params,
    self.execution_policy,
  )
  match execution_policy_error {
    Some(response) => return response
    None => ()
  }
  match @permissions.execution_policy_sandbox_error(execution_policy) {
    Some(reason) =>
      if reason.has_prefix("sandbox_unavailable: ") {
        return error_response(
          id,
          err_unsupported_capability,
          reason,
          make_object([
            ("capability", Json::string("sandbox")),
            ("reason", Json::string(reason[21:].to_owned())),
          ]),
        )
      } else {
        return invalid_params_response(
          id,
          "executionPolicy",
          "unsupported platform sandbox policy combination",
          reason,
        )
      }
    None => ()
  }
  match @permissions.execution_policy_unsupported_ordinary_reason(execution_policy) {
    Some(reason) =>
      return invalid_params_response(
        id,
        "executionPolicy",
        "execution policy cannot be enforced without platform sandbox",
        reason,
      )
    None => ()
  }

  match read_optional_string_field(id, params, "workspaceId") {
    (Some(value), None) => {
      if value.trim().is_empty() {
        return invalid_params_response(
          id,
          "workspaceId",
          "expected non-empty string",
          "invalid_params: workspaceId must be non-empty",
        )
      }
      workspace_id = value
    }
    (_, Some(response)) => return response
    (None, None) => ()
  }

  match params.get("root") {
    Some(String(value)) => {
      let trimmed = value.trim().to_owned()
      if trimmed.is_empty() {
        return invalid_params_response(
          id,
          "root",
          "expected non-empty string",
          "invalid_params: root must be non-empty",
        )
      }
      let normalized = @platform.normalize_path(trimmed)
      if @platform.is_windows_namespaced_path(normalized) {
        return invalid_params_response(
          id,
          "root",
          "unsupported Windows namespace path",
          "invalid_params: root contains an unsupported Windows namespace path",
        )
      }
      if normalized != self.workspace_root &&
        (self.active_turns.length() > 0 || self.pending_jobs.length() > 0) {
        return error_response(
          id,
          err_turn_conflict,
          "turn_conflict: workspace root cannot change while turns are active",
          make_object([
            ("reason", Json::string("active_sessions")),
            ("workspaceId", Json::string(self.workspace_config.workspace_id)),
          ]),
        )
      }
      root = normalized
    }
    Some(_) =>
      return invalid_params_response(
        id,
        "root",
        "expected string",
        "invalid_params: root must be a string",
      )
    None => ()
  }

  match read_workspace_string_list(id, params, "additionalDirs", false, root) {
    (Some(values), None) => additional_dirs = values
    (_, Some(response)) => return response
    (None, None) => ()
  }
  match read_workspace_string_list(id, params, "instructionsFiles", true, root) {
    (Some(values), None) => instructions_files = values
    (_, Some(response)) => return response
    (None, None) => ()
  }
  match read_workspace_string_list(id, params, "skillsDirs", true, root) {
    (Some(values), None) => skills_dirs = values
    (_, Some(response)) => return response
    (None, None) => ()
  }

  match params.get("hooksFile") {
    Some(String(value)) => {
      let trimmed = value.trim().to_owned()
      if trimmed.is_empty() {
        return invalid_params_response(
          id,
          "hooksFile",
          "expected non-empty string",
          "invalid_params: hooksFile must be a non-empty string",
        )
      }
      match @workspace.resolve_workspace_file(root, trimmed) {
        Some(_) => hooks_file = trimmed
        None =>
          return invalid_params_response(
            id,
            "hooksFile",
            "path must stay inside workspace root",
            "invalid_params: hooksFile must stay inside workspace root",
          )
      }
    }
    Some(_) =>
      return invalid_params_response(
        id,
        "hooksFile",
        "expected string",
        "invalid_params: hooksFile must be a string",
      )
    None => ()
  }

  match params.get("hooksTrusted") {
    Some(True) => {
      hooks_trusted = true
      hooks_trusted_explicit = true
    }
    Some(False) => {
      hooks_trusted = false
      hooks_trusted_explicit = true
    }
    Some(_) =>
      return invalid_params_response(
        id,
        "hooksTrusted",
        "expected boolean",
        "invalid_params: hooksTrusted must be a boolean",
      )
    None => ()
  }

  match params.get("permissionMode") {
    Some(String(value)) =>
      if @workspace.is_valid_permission_mode(value) {
        permission_mode = value
      } else {
        return invalid_params_response(
          id,
          "permissionMode",
          "expected one of plan|build|edit|yolo|guarded",
          "invalid_params: permissionMode must be one of plan|build|edit|yolo|guarded",
        )
      }
    Some(_) =>
      return invalid_params_response(
        id,
        "permissionMode",
        "expected string",
        "invalid_params: permissionMode must be a string",
      )
    None => ()
  }

  match params.get("shell") {
    Some(Object(shell_map)) =>
      match shell_map.get("program") {
        Some(String(value)) => {
          let trimmed = value.trim().to_owned()
          if trimmed.is_empty() {
            return invalid_params_response(
              id,
              "shell.program",
              "expected non-empty string",
              "invalid_params: shell.program must be a non-empty string",
            )
          }
          shell_program = trimmed
        }
        Some(_) =>
          return invalid_params_response(
            id,
            "shell.program",
            "expected string",
            "invalid_params: shell.program must be a string",
          )
        None => ()
      }
    Some(_) =>
      return invalid_params_response(
        id,
        "shell",
        "expected object",
        "invalid_params: shell must be an object",
      )
    None => ()
  }

  match validate_workspace_paths(id, root, instructions_files, "instructionsFiles") {
    Some(response) => return response
    None => ()
  }
  match validate_workspace_paths(id, root, skills_dirs, "skillsDirs") {
    Some(response) => return response
    None => ()
  }
  match @workspace.resolve_workspace_file(root, hooks_file) {
    Some(_) => ()
    None =>
      return invalid_params_response(
        id,
        "hooksFile",
        "path must stay inside workspace root",
        "invalid_params: hooksFile must stay inside workspace root",
      )
  }

  if (root != original_root || hooks_file != original_hooks_file) &&
    !hooks_trusted_explicit {
    hooks_trusted = false
  }
  self.workspace_config.workspace_id = workspace_id
  self.workspace_config.root = root
  self.workspace_config.additional_dirs = additional_dirs
  self.workspace_config.instructions_files = instructions_files
  self.workspace_config.skills_dirs = skills_dirs
  self.workspace_config.hooks_file = hooks_file
  self.workspace_config.hooks_trusted = hooks_trusted
  self.workspace_config.permission_mode = permission_mode
  self.workspace_config.shell_program = shell_program
  self.execution_policy = execution_policy
  self.workspace_root = root
  success_response(
    id,
    make_object([
      ("applied", Json::boolean(true)),
      ("executionPolicy", self.execution_policy.to_json()),
      (
        "executionEnforcement",
        @permissions.execution_policy_enforcement_json(self.execution_policy),
      ),
    ]),
  )
}
