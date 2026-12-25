fn windows_has_unsafe_launch_text(value : String) -> Bool {
  value.contains_char('\r') ||
  value.contains_char('\n') ||
  value.contains_char('\u{0}')
}

fn windows_array_contains(values : Array[String], target : String) -> Bool {
  let mut index = 0
  while index < values.length() {
    if values[index] == target {
      return true
    }
    index = index + 1
  }
  false
}

fn windows_pathexts() -> Array[String] {
  let extensions : Array[String] = []
  match @env.get_env_var("PATHEXT") {
    Some(raw) =>
      for part in raw.split(";") {
        let trimmed = part.trim().to_lower().to_owned()
        if trimmed.is_empty() {
          continue
        }
        let extension = if trimmed.has_prefix(".") {
          trimmed
        } else {
          "." + trimmed
        }
        if !windows_array_contains(extensions, extension) {
          extensions.push(extension)
        }
      }
    None => ()
  }
  if extensions.is_empty() {
    let defaults : Array[String] = [".com", ".exe", ".bat", ".cmd"]
    for extension in defaults {
      extensions.push(extension)
    }
  }
  extensions
}

fn windows_path_directories() -> Array[String] {
  let directories : Array[String] = []
  match @env.get_env_var("PATH") {
    Some(raw) =>
      for part in raw.split(";") {
        let trimmed = part.trim().to_owned()
        if trimmed.is_empty() {
          continue
        }
        let unquoted = if trimmed.length() >= 2 &&
          trimmed.has_prefix("\"") &&
          trimmed.has_suffix("\"") {
          trimmed[1:trimmed.length() - 1].to_owned()
        } else {
          trimmed
        }
        let normalized = @platform.normalize_path(unquoted)
        if !normalized.is_empty() {
          directories.push(normalized)
        }
      }
    None => ()
  }
  directories
}

fn windows_path_extension(path : String) -> String {
  let name = @platform.base_name(path).to_lower()
  match name.rev_find(".") {
    Some(index) => name[index:].to_owned()
    None => ""
  }
}

fn windows_is_batch_file(path : String) -> Bool {
  let extension = windows_path_extension(path)
  extension == ".cmd" || extension == ".bat"
}

fn windows_command_is_explicit(command : String) -> Bool {
  command.contains("/") ||
  command.contains("\\") ||
  command.contains(":") ||
  command.has_prefix(".")
}

async fn windows_path_is_file(path : String) -> Bool {
  try {
    @fs.kind(@platform.to_os_path(path)) == @fs.FileKind::Regular
  } catch {
    _ => false
  }
}

async fn resolve_windows_command_candidate(
  base_dir : String,
  command : String,
  extensions : Array[String],
) -> String? {
  if !windows_path_extension(command).is_empty() {
    let exact = @platform.resolve_workspace_path(base_dir, command)
    if windows_path_is_file(exact) {
      return Some(exact)
    }
    return None
  }
  let mut index = 0
  while index < extensions.length() {
    let candidate = @platform.resolve_workspace_path(
      base_dir,
      command + extensions[index],
    )
    if windows_path_is_file(candidate) {
      return Some(candidate)
    }
    index = index + 1
  }
  None
}

async fn find_windows_batch_command(
  command : String,
  cwd : String,
) -> String? {
  let extensions = windows_pathexts()
  if windows_command_is_explicit(command) {
    match resolve_windows_command_candidate(cwd, command, extensions) {
      Some(candidate) =>
        if windows_is_batch_file(candidate) {
          Some(candidate)
        } else {
          None
        }
      None => None
    }
  } else {
    let directories : Array[String] = [cwd]
    for directory in windows_path_directories() {
      directories.push(directory)
    }
    let mut index = 0
    while index < directories.length() {
      match resolve_windows_command_candidate(
        directories[index],
        command,
        extensions,
      ) {
        Some(candidate) =>
          if windows_is_batch_file(candidate) {
            return Some(candidate)
          } else {
            return None
          }
        None => ()
      }
      index = index + 1
    }
    None
  }
}

fn windows_quote_arg(value : String) -> String {
  if value.is_empty() {
    return "\"\""
  }
  let builder = StringBuilder()
  builder.write_char('"')
  let mut backslashes = 0
  for character in value.iter() {
    if character == '\\' {
      backslashes = backslashes + 1
      continue
    }
    if character == '"' {
      let mut count = backslashes * 2 + 1
      while count > 0 {
        builder.write_char('\\')
        count = count - 1
      }
      builder.write_char('"')
      backslashes = 0
    } else {
      let mut count = backslashes
      while count > 0 {
        builder.write_char('\\')
        count = count - 1
      }
      builder.write_char(character)
      backslashes = 0
    }
  }
  let mut trailing = backslashes * 2
  while trailing > 0 {
    builder.write_char('\\')
    trailing = trailing - 1
  }
  builder.write_char('"')
  builder.to_string()
}

fn windows_is_cmd_meta_char(character : Char) -> Bool {
  match character {
    ' '
    | '\t'
    | '"'
    | '&'
    | '|'
    | '<'
    | '>'
    | '('
    | ')'
    | '^'
    | '%'
    | '!'
    | ','
    | ';'
    | '=' => true
    _ => false
  }
}

fn windows_escape_cmd_text(value : String) -> String {
  let builder = StringBuilder()
  for character in value.iter() {
    if windows_is_cmd_meta_char(character) {
      builder.write_char('^')
    }
    builder.write_char(character)
  }
  builder.to_string()
}

async fn resolve_windows_mcp_launch(
  command : String,
  args : Array[String],
  cwd : String,
) -> (String, Array[String], Map[String, String]) {
  if !@platform.is_windows() {
    return (command, args, Map([]))
  }
  if windows_has_unsafe_launch_text(command) {
    return (command, args, Map([]))
  }
  for arg in args {
    if windows_has_unsafe_launch_text(arg) {
      return (command, args, Map([]))
    }
  }
  let normalized_cwd = @platform.normalize_path(cwd)
  let working_dir = if normalized_cwd.is_empty() || normalized_cwd == "." {
    match @env.current_dir() {
      Some(directory) => @platform.normalize_path(directory)
      None => "."
    }
  } else {
    normalized_cwd
  }
  match find_windows_batch_command(command, working_dir) {
    None => (command, args, Map([]))
    Some(batch_path) => {
      let launch_env : Map[String, String] = Map([])
      let line_builder = StringBuilder()
      line_builder.write_string(windows_escape_cmd_text(batch_path))
      if !args.is_empty() {
        let quoted_builder = StringBuilder()
        let mut index = 0
        while index < args.length() {
          if index > 0 {
            quoted_builder.write_char(' ')
          }
          quoted_builder.write_string(windows_quote_arg(args[index]))
          index = index + 1
        }
        line_builder.write_char(' ')
        line_builder.write_string(
          windows_escape_cmd_text(
            windows_escape_cmd_text(quoted_builder.to_string()),
          ),
        )
      }
      launch_env.set(
        "MODER_INTERNAL_MCP_BATCH_LINE",
        line_builder.to_string(),
      )
      let cmd_args : Array[String] = [
        "/d",
        "/v:off",
        "/s",
        "/c",
        "%MODER_INTERNAL_MCP_BATCH_LINE%",
      ]
      ("cmd.exe", cmd_args, launch_env)
    }
  }
}
