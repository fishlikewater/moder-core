pub(all) struct ShellSpec {
  program : String
  args_prefix : Array[String]
}

fn env_value(name : String) -> String {
  match @env.get_env_var(name) {
    Some(value) => value.trim().to_owned()
    None => ""
  }
}

fn powershell_spec(program : String) -> ShellSpec {
  {
    program: to_os_path(program),
    args_prefix: ["-NoLogo", "-NoProfile", "-Command"],
  }
}

async fn find_git_bash() -> String? {
  let bash_override = env_value("MODER_BASH")
  if !bash_override.is_empty() {
    let exists = try @fs.exists(to_os_path(bash_override)) catch { _ => false }
    if exists {
      return Some(bash_override)
    }
  }
  let candidates : Array[String] = []
  let program_files = env_value("ProgramFiles")
  if !program_files.is_empty() {
    candidates.push(program_files + "/Git/bin/bash.exe")
    candidates.push(program_files + "/Git/usr/bin/bash.exe")
  }
  let program_files_x86 = env_value("ProgramFiles(x86)")
  if !program_files_x86.is_empty() {
    candidates.push(program_files_x86 + "/Git/bin/bash.exe")
  }
  let local_app_data = env_value("LOCALAPPDATA")
  if !local_app_data.is_empty() {
    candidates.push(local_app_data + "/Programs/Git/bin/bash.exe")
  }
  candidates.push("C:/Program Files/Git/bin/bash.exe")
  candidates.push("C:/Program Files/Git/usr/bin/bash.exe")
  match @env.get_env_var("PATH") {
    Some(raw_path) =>
      for entry in raw_path.split(";") {
        let dir = entry.trim().to_owned()
        let lower = dir.to_lower()
        if !lower.is_empty() && lower.contains("git") {
          candidates.push(normalize_path(dir + "/bash.exe"))
          candidates.push(normalize_path(dir + "/bin/bash.exe"))
          candidates.push(normalize_path(dir + "/usr/bin/bash.exe"))
          candidates.push(normalize_path(dir + "/../bin/bash.exe"))
        }
      }
    None => ()
  }
  let mut found : String? = None
  let mut index = 0
  while found is None && index < candidates.length() {
    let exists = try @fs.exists(to_os_path(candidates[index])) catch { _ => false }
    if exists {
      found = Some(candidates[index])
    }
    index = index + 1
  }
  found
}

pub async fn resolve_shell() -> ShellSpec {
  let configured = env_value("MODER_SHELL")
  if !configured.is_empty() {
    let lower = configured.to_lower()
    if lower.contains("powershell") || lower.contains("pwsh") {
      return powershell_spec(configured)
    }
    return { program: to_os_path(configured), args_prefix: ["-lc"] }
  }
  if is_windows() {
    match find_git_bash() {
      Some(program) => { program: to_os_path(program), args_prefix: ["-lc"] }
      None => powershell_spec("powershell.exe")
    }
  } else {
    { program: "sh", args_prefix: ["-lc"] }
  }
}
