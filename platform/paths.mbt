pub fn is_windows() -> Bool {
  match @async.platform {
    @types.Platform::Windows => true
    _ => false
  }
}

pub fn normalize_slashes(path : String) -> String {
  path.trim().to_owned().replace_all(old="\\", new="/")
}

fn is_drive_path(norm : String) -> Bool {
  if norm.length() < 3 {
    return false
  }
  norm.get_char(1) == Some(':') && norm.get_char(2) == Some('/')
}

fn strip_trailing_slash(value : String) -> String {
  let trimmed = value.trim_end(chars="/").to_owned()
  if trimmed.is_empty() && value.has_prefix("/") {
    "/"
  } else {
    trimmed
  }
}

pub fn normalize_path(path : String) -> String {
  let norm = normalize_slashes(path)
  if norm.is_empty() {
    return "."
  }
  let mut prefix = ""
  let mut rest = norm
  if is_drive_path(norm) {
    let drive = norm[:2].to_owned()
    prefix = drive + "/"
    rest = norm[3:].to_owned()
  } else if norm.has_prefix("/") {
    prefix = "/"
    rest = norm[1:].to_owned()
  }
  let segments : Array[String] = []
  for raw in rest.split("/") {
    let segment = raw.to_owned()
    if segment.is_empty() || segment == "." {
      continue
    }
    if segment == ".." {
      let can_pop = segments.length() > 0 &&
        segments[segments.length() - 1] != ".."
      if can_pop {
        let _ = segments.remove(segments.length() - 1)
      } else if prefix.is_empty() {
        segments.push("..")
      }
    } else {
      segments.push(segment)
    }
  }
  let mut joined = ""
  let mut index = 0
  while index < segments.length() {
    if index > 0 {
      joined = joined + "/"
    }
    joined = joined + segments[index]
    index = index + 1
  }
  if prefix.is_empty() {
    if joined.is_empty() {
      "."
    } else {
      joined
    }
  } else if prefix == "/" {
    "/" + joined
  } else {
    prefix + joined
  }
}

pub fn is_absolute_path(path : String) -> Bool {
  let norm = normalize_slashes(path)
  norm.has_prefix("/") || is_drive_path(norm)
}

pub fn resolve_workspace_path(workspace_root : String, path : String) -> String {
  let root = normalize_path(workspace_root)
  let candidate = normalize_slashes(path)
  if is_absolute_path(candidate) {
    normalize_path(candidate)
  } else if root == "/" {
    normalize_path("/" + candidate)
  } else {
    normalize_path(root + "/" + candidate)
  }
}

fn comparable(value : String) -> String {
  if is_windows() {
    normalize_path(value).to_lower()
  } else {
    normalize_path(value)
  }
}

pub fn is_within_workspace(workspace_root : String, candidate : String) -> Bool {
  let root = comparable(workspace_root)
  let target = comparable(candidate)
  if root == "/" {
    return target.has_prefix("/")
  }
  if target.length() < root.length() {
    return false
  }
  if target == root {
    return true
  }
  if !target.has_prefix(root) {
    return false
  }
  target.get_char(root.length()) == Some('/')
}

pub fn relative_to_workspace(workspace_root : String, candidate : String) -> String {
  let root = strip_trailing_slash(normalize_path(workspace_root))
  let target = normalize_path(candidate)
  if is_windows() {
    let root_l = root.to_lower()
    let target_l = target.to_lower()
    if target_l == root_l {
      return "."
    }
    if target_l.has_prefix(root_l + "/") {
      return target[root.length() + 1:].to_owned()
    }
    target
  } else {
    if target == root {
      return "."
    }
    if root == "/" {
      return target.trim_start(chars="/").to_owned()
    }
    if target.has_prefix(root + "/") {
      return target[root.length() + 1:].to_owned()
    }
    target
  }
}

pub fn path_join(left : String, right : String) -> String {
  let base = strip_trailing_slash(normalize_slashes(left))
  let rel = normalize_slashes(right).trim_start(chars="/").to_owned()
  if base.is_empty() {
    rel
  } else if rel.is_empty() {
    base
  } else {
    base + "/" + rel
  }
}

pub fn parent_dir(path : String) -> String {
  let norm = normalize_path(path)
  match norm.rev_find("/") {
    Some(0) => "/"
    Some(index) => norm[:index].to_owned()
    None => "."
  }
}

pub fn base_name(path : String) -> String {
  let norm = normalize_path(path)
  match norm.rev_find("/") {
    Some(index) => norm[index + 1:].to_owned()
    None => norm
  }
}
