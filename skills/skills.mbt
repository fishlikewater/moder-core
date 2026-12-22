pub(all) struct Skill {
  name : String
  description : String
  allowed_tools : Array[String]
  path : String
  directory : String
}

pub(all) struct SkillCatalog {
  skills : Array[Skill]
}

fn strip_cr(line : String) -> String {
  line.trim_end(chars="\r").to_owned()
}

fn strip_quotes(value : String) -> String {
  let trimmed = value.trim().to_owned()
  if trimmed.length() >= 2 &&
    ((trimmed.has_prefix("\"") && trimmed.has_suffix("\"")) ||
    (trimmed.has_prefix("'") && trimmed.has_suffix("'"))) {
    trimmed[1:trimmed.length() - 1].to_owned()
  } else {
    trimmed
  }
}

fn join_lines(lines : Array[StringView], start : Int) -> String {
  let builder = StringBuilder()
  let mut index = start
  while index < lines.length() {
    if index > start {
      builder.write_string("\n")
    }
    builder.write_string(strip_cr(lines[index].to_owned()))
    index = index + 1
  }
  builder.to_string()
}

fn parse_skill_document(
  text : String,
  fallback_name : String,
) -> (String, String, Array[String], String) {
  let lines = text.split("\n").to_array()
  let fields : Map[String, String] = Map([])
  let mut body_start = 0
  if lines.length() > 0 && strip_cr(lines[0].to_owned()).trim() == "---" {
    let mut index = 1
    let mut closed = false
    while index < lines.length() && !closed {
      let line = strip_cr(lines[index].to_owned())
      if line.trim() == "---" {
        closed = true
        body_start = index + 1
      } else {
        match line.find(":") {
          Some(colon) => {
            let key = line[:colon].trim().to_owned()
            let raw_value = line[colon + 1:].trim().to_owned()
            if !key.is_empty() {
              fields.set(key, strip_quotes(raw_value))
            }
          }
          None => ()
        }
      }
      index = index + 1
    }
    if !closed {
      body_start = 0
    }
  }
  let name = match fields.get("name") {
    Some(value) =>
      if value.trim().is_empty() {
        fallback_name
      } else {
        value.trim().to_owned()
      }
    None => fallback_name
  }
  let description = match fields.get("description") {
    Some(value) => value.trim().to_owned()
    None => ""
  }
  let allowed_tools : Array[String] = []
  match fields.get("allowed-tools") {
    Some(value) => {
      let mut cleaned = value.trim().to_owned()
      if cleaned.has_prefix("[") && cleaned.has_suffix("]") {
        cleaned = cleaned[1:cleaned.length() - 1].to_owned()
      }
      for part in cleaned.split(",") {
        let tool_name = strip_quotes(part.to_owned())
        if !tool_name.is_empty() {
          allowed_tools.push(tool_name)
        }
      }
    }
    None => ()
  }
  let body = join_lines(lines, body_start).trim().to_owned()
  (name, description, allowed_tools, body)
}

fn body_from_document(text : String) -> String {
  let lines = text.split("\n").to_array()
  let mut body_start = 0
  if lines.length() > 0 && strip_cr(lines[0].to_owned()).trim() == "---" {
    let mut index = 1
    let mut found = false
    while index < lines.length() && !found {
      if strip_cr(lines[index].to_owned()).trim() == "---" {
        body_start = index + 1
        found = true
      }
      index = index + 1
    }
  }
  join_lines(lines, body_start).trim().to_owned()
}

pub async fn SkillCatalog::discover(
  root : String,
  dirs : Array[String],
) -> SkillCatalog {
  let skills : Array[Skill] = []
  let seen : Map[String, Bool] = Map([])
  for dir in dirs {
    let candidate = @platform.resolve_workspace_path(root, dir)
    if !@platform.is_within_workspace(root, candidate) {
      continue
    }
    let dir_kind = try @fs.kind(@platform.to_os_path(candidate)) catch { _ => @fs.FileKind::Unknown }
    if dir_kind != @fs.FileKind::Directory {
      continue
    }
    let entries = try @fs.readdir(@platform.to_os_path(candidate), sort=true) catch { _ => [] }
    for entry in entries {
      let child = @platform.path_join(candidate, entry)
      let child_kind = try @fs.kind(@platform.to_os_path(child)) catch { _ => @fs.FileKind::Unknown }
      if child_kind != @fs.FileKind::Directory {
        continue
      }
      let skill_path = @platform.path_join(child, "SKILL.md")
      let exists = try @fs.exists(@platform.to_os_path(skill_path)) catch { _ => false }
      if !exists {
        continue
      }
      let text = try @fs.read_text(@platform.to_os_path(skill_path)) catch { _ => "" }
      let (name, description, allowed_tools, _body) = parse_skill_document(
        text,
        entry.trim().to_owned(),
      )
      if name.is_empty() || seen.contains(name) {
        continue
      }
      seen.set(name, true)
      skills.push({
        name: name,
        description: description,
        allowed_tools: allowed_tools,
        path: skill_path,
        directory: @platform.normalize_path(child),
      })
    }
  }
  { skills: skills }
}

pub fn SkillCatalog::is_empty(self : SkillCatalog) -> Bool {
  self.skills.length() == 0
}

pub fn SkillCatalog::find(self : SkillCatalog, name : String) -> Skill? {
  let target = name.trim().to_owned()
  for skill in self.skills {
    if skill.name == target {
      return Some(skill)
    }
  }
  None
}

pub fn SkillCatalog::prompt(self : SkillCatalog) -> String {
  if self.skills.length() == 0 {
    return ""
  }
  let builder = StringBuilder()
  builder.write_string(
    "Available skills (load a skill with the Skill tool before using its instructions):",
  )
  for skill in self.skills {
    builder.write_string("\n- ")
    builder.write_string(skill.name)
    if !skill.description.is_empty() {
      builder.write_string(": ")
      builder.write_string(skill.description)
    }
  }
  builder.to_string()
}

pub async fn load_body(skill : Skill) -> String {
  let text = try @fs.read_text(@platform.to_os_path(skill.path)) catch { _ => "" }
  body_from_document(text)
}

pub fn render_skill_text(skill : Skill, body : String) -> String {
  let builder = StringBuilder()
  builder.write_string("<skill_content name=\"")
  builder.write_string(skill.name)
  builder.write_string("\">\n# Skill: ")
  builder.write_string(skill.name)
  if !body.is_empty() {
    builder.write_string("\n\n")
    builder.write_string(body)
  }
  builder.write_string("\n\nBase directory for this skill: ")
  builder.write_string(skill.directory)
  builder.write_string(
    "\nRelative paths in this skill are relative to this base directory.\n</skill_content>",
  )
  builder.to_string()
}

pub async fn render_skill(catalog : SkillCatalog, name : String) -> String? {
  match catalog.find(name) {
    Some(skill) => {
      let body = load_body(skill)
      Some(render_skill_text(skill, body))
    }
    None => None
  }
}
