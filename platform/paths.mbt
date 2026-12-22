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
  match norm.get_char(0) {
    Some(letter) =>
      letter.is_ascii_alphabetic() &&
      norm.get_char(1) == Some(':') &&
      norm.get_char(2) == Some('/')
    None => false
  }
}

fn starts_with_ignore_ascii_case(value : String, prefix : String) -> Bool {
  value.length() >= prefix.length() &&
  value[:prefix.length()].equal_ignore_ascii_case(prefix[:])
}

fn count_unc_root_segments(value : String) -> Int {
  let mut count = 0
  for raw in value.split("/") {
    if !raw.is_empty() {
      count = count + 1
      if count == 2 {
        return count
      }
    }
  }
  count
}

fn normalized_tail(rest : String, rooted : Bool) -> String {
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
      } else if !rooted {
        segments.push("..")
      }
    } else {
      segments.push(segment)
    }
  }
  let builder = StringBuilder()
  let mut index = 0
  while index < segments.length() {
    if index > 0 {
      builder.write_string("/")
    }
    builder.write_string(segments[index])
    index = index + 1
  }
  builder.to_string()
}

fn normalize_drive_path(drive : String, rest : String) -> String {
  let tail = normalized_tail(rest, true)
  if tail.is_empty() {
    drive + "/"
  } else {
    drive + "/" + tail
  }
}

fn normalize_unc_path(body : String) -> String {
  let parts = body.split("/").to_array()
  let mut server = ""
  let mut share = ""
  let mut index = 0
  let mut found_server = false
  let mut found_share = false
  while index < parts.length() && !found_share {
    let part = parts[index].to_owned()
    index = index + 1
    if part.is_empty() {
      continue
    }
    if !found_server {
      server = part
      found_server = true
    } else {
      share = part
      found_share = true
    }
  }
  if !found_server {
    return "/"
  }
  if !found_share {
    return "//" + server
  }
  let rest_builder = StringBuilder()
  let mut first = true
  while index < parts.length() {
    if !first {
      rest_builder.write_string("/")
    }
    rest_builder.write_string(parts[index].to_owned())
    first = false
    index = index + 1
  }
  let tail = normalized_tail(rest_builder.to_string(), true)
  let root = "//" + server + "/" + share
  if tail.is_empty() {
    root
  } else {
    root + "/" + tail
  }
}

fn strip_trailing_slash(value : String) -> String {
  let trimmed = value.trim_end(chars="/").to_owned()
  if value.length() == 3 && is_drive_path(value) {
    value
  } else if trimmed.is_empty() && value.has_prefix("/") {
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
  if norm.has_prefix("//?/") {
    let after = norm[4:].to_owned()
    if is_drive_path(after) {
      return normalize_drive_path(after[:2].to_owned(), after[3:].to_owned())
    }
    if starts_with_ignore_ascii_case(after, "UNC/") {
      let unc_body = after[4:].to_owned()
      if count_unc_root_segments(unc_body) == 2 {
        return normalize_unc_path(unc_body)
      }
    }
    return "//?/" + normalized_tail(after, true)
  }
  if norm.has_prefix("//./") {
    return "//./" + normalized_tail(norm[4:].to_owned(), true)
  }
  if is_drive_path(norm) {
    return normalize_drive_path(norm[:2].to_owned(), norm[3:].to_owned())
  }
  if norm.has_prefix("//") && norm.get_char(2) != Some('/') {
    let body = norm[2:].to_owned()
    if count_unc_root_segments(body) == 2 {
      return normalize_unc_path(body)
    }
  }
  if norm.has_prefix("/") {
    let tail = normalized_tail(norm[1:].to_owned(), true)
    if tail.is_empty() {
      "/"
    } else {
      "/" + tail
    }
  } else {
    let tail = normalized_tail(norm, false)
    if tail.is_empty() {
      "."
    } else {
      tail
    }
  }
}

pub fn is_windows_namespaced_path(path : String) -> Bool {
  let norm = normalize_path(path)
  norm.has_prefix("//?/") || norm.has_prefix("//./")
}

fn is_windows_reserved_name(component : String) -> Bool {
  let mut base_end = component.length()
  let mut index = 0
  while index < component.length() {
    match component.get_char(index) {
      Some('.') | Some(':') => {
        base_end = index
        break
      }
      _ => ()
    }
    index = index + 1
  }
  let base = component[:base_end].trim().to_lower()
  if base == "con" || base == "prn" || base == "aux" || base == "nul" {
    return true
  }
  if base.length() == 4 &&
    (base.has_prefix("com") || base.has_prefix("lpt")) {
    match base.get_char(3) {
      Some(digit) => digit.is_ascii_digit() && digit != '0'
      None => false
    }
  } else {
    false
  }
}

fn windows_path_needs_extended_form(norm : String) -> Bool {
  if norm.length() >= 240 {
    return true
  }
  for raw in norm.split("/") {
    let component = raw.to_owned()
    if component.is_empty() {
      continue
    }
    if component.length() == 2 && component.get_char(1) == Some(':') {
      continue
    }
    if component.has_suffix(".") ||
      component.has_suffix(" ") ||
      is_windows_reserved_name(component) {
      return true
    }
  }
  false
}

fn windows_extended_path(norm : String) -> String {
  let backslashes = norm.replace_all(old="/", new="\\")
  if is_drive_path(norm) {
    "\\\\?\\" + backslashes
  } else if norm.has_prefix("//") {
    "\\\\?\\UNC\\" + backslashes[2:].to_owned()
  } else {
    backslashes
  }
}

pub fn to_os_path(path : String) -> String {
  let norm = normalize_path(path)
  if !is_windows() || is_windows_namespaced_path(norm) {
    return norm
  }
  if !is_drive_path(norm) && !norm.has_prefix("//") {
    return norm
  }
  if windows_path_needs_extended_form(norm) {
    windows_extended_path(norm)
  } else if norm.has_prefix("//") {
    norm.replace_all(old="/", new="\\")
  } else {
    norm
  }
}

pub fn is_absolute_path(path : String) -> Bool {
  let norm = normalize_path(path)
  norm.has_prefix("/") || is_drive_path(norm)
}

pub fn resolve_workspace_path(workspace_root : String, path : String) -> String {
  let root = normalize_path(workspace_root)
  let candidate = normalize_path(path)
  if is_absolute_path(candidate) {
    candidate
  } else if root == "/" {
    normalize_path("/" + candidate)
  } else if root.has_suffix("/") {
    normalize_path(root + candidate)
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
    let root_prefix = if root_l.has_suffix("/") {
      root_l
    } else {
      root_l + "/"
    }
    if target_l.has_prefix(root_prefix) {
      let offset = if root.has_suffix("/") {
        root.length()
      } else {
        root.length() + 1
      }
      return target[offset:].to_owned()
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
  let rel = normalize_slashes(right).trim_start(chars="/").to_owned()
  if left.trim().is_empty() {
    rel
  } else {
    let base = strip_trailing_slash(normalize_path(left))
    if rel.is_empty() {
      base
    } else if base.has_suffix("/") {
      base + rel
    } else {
      base + "/" + rel
    }
  }
}

pub fn parent_dir(path : String) -> String {
  let norm = normalize_path(path)
  if norm == "/" || norm == "." {
    return norm
  }
  if is_drive_path(norm) && norm.length() == 3 {
    return norm
  }
  if is_unc_share_root(norm) {
    return norm
  }
  match norm.rev_find("/") {
    Some(0) => "/"
    Some(index) =>
      if index == 2 && is_drive_path(norm) {
        norm[:3].to_owned()
      } else {
        norm[:index].to_owned()
      }
    None => "."
  }
}

fn is_unc_share_root(norm : String) -> Bool {
  if !norm.has_prefix("//") ||
    norm.has_prefix("//?/") ||
    norm.has_prefix("//./") {
    return false
  }
  let segments = norm[2:].to_owned().split("/").to_array()
  segments.length() == 2 &&
  !segments[0].is_empty() &&
  !segments[1].is_empty()
}

pub fn base_name(path : String) -> String {
  let norm = normalize_path(path)
  match norm.rev_find("/") {
    Some(index) => norm[index + 1:].to_owned()
    None => norm
  }
}
