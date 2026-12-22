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
  self.workspace_root = root
  success_response(id, make_object([("applied", Json::boolean(true))]))
}
