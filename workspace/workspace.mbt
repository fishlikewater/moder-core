pub(all) struct WorkspaceConfig {
  mut workspace_id : String
  mut root : String
  mut additional_dirs : Array[String]
  mut instructions_files : Array[String]
  mut skills_dirs : Array[String]
  mut hooks_file : String
  mut hooks_trusted : Bool
  mut permission_mode : String
  mut shell_program : String
}

pub fn default_workspace_config(root : String) -> WorkspaceConfig {
  {
    workspace_id: "",
    root: @platform.normalize_path(root),
    additional_dirs: [],
    instructions_files: ["AGENTS.md"],
    skills_dirs: [".moder/skills", ".agents/skills"],
    hooks_file: ".moder/hooks.json",
    hooks_trusted: false,
    permission_mode: "build",
    shell_program: "auto",
  }
}

pub fn is_valid_permission_mode(mode : String) -> Bool {
  mode == "plan" ||
  mode == "build" ||
  mode == "edit" ||
  mode == "yolo" ||
  mode == "guarded"
}

pub fn resolve_workspace_file(root : String, path : String) -> String? {
  if @platform.is_windows_namespaced_path(root) {
    return None
  }
  let trimmed = path.trim().to_owned()
  if trimmed.is_empty() {
    return None
  }
  if @platform.is_windows_namespaced_path(trimmed) {
    return None
  }
  let candidate = @platform.resolve_workspace_path(root, trimmed)
  if @platform.is_within_workspace(root, candidate) {
    Some(candidate)
  } else {
    None
  }
}

pub async fn load_instructions(
  root : String,
  files : Array[String],
) -> String {
  let builder = StringBuilder()
  for file in files {
    match resolve_workspace_file(root, file) {
      Some(abs) => {
        let content = try @fs.read_text(@platform.to_os_path(abs)) catch { _ => "" }
        if !content.trim().is_empty() {
          if !builder.is_empty() {
            builder.write_string("\n\n")
          }
          builder.write_string(content)
        }
      }
      None => ()
    }
  }
  builder.to_string()
}
