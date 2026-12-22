pub(all) struct CheckpointEntry {
  path : String
  existed : Bool
}

pub fn checkpoint_root(session_dir : String, turn_id : String) -> String {
  @platform.path_join(session_dir, "checkpoints/" + turn_id)
}

pub fn checkpoint_manifest_path(session_dir : String, turn_id : String) -> String {
  @platform.path_join(checkpoint_root(session_dir, turn_id), ".manifest.json")
}

fn manifest_to_json(entries : Array[CheckpointEntry]) -> Json {
  let items : Array[Json] = []
  for entry in entries {
    items.push(
      make_object([
        ("path", Json::string(entry.path)),
        ("existed", Json::boolean(entry.existed)),
      ]),
    )
  }
  Json::object(Map([("entries", Json::array(items))]))
}

fn parse_manifest(text : String) -> Array[CheckpointEntry] {
  let entries : Array[CheckpointEntry] = []
  let parsed = try @json.parse(text) catch { _ => Json::null() }
  match parsed {
    Object(obj) =>
      match obj.get("entries") {
        Some(Array(items)) => {
          for item in items {
            match item {
              Object(entry) => {
                let rel = match json_string_field(entry, "path") {
                  Some(value) => value
                  None => ""
                }
                let existed = match json_bool_field(entry, "existed") {
                  Some(value) => value
                  None => false
                }
                if !rel.is_empty() {
                  entries.push({ path: rel, existed: existed })
                }
              }
              _ => ()
            }
          }
        }
        _ => ()
      }
    _ => ()
  }
  entries
}

async fn load_manifest(session_dir : String, turn_id : String) -> Array[CheckpointEntry] {
  let path = checkpoint_manifest_path(session_dir, turn_id)
  let exists = try @fs.exists(@platform.to_os_path(path)) catch { _ => false }
  if !exists {
    return []
  }
  let text = try @fs.read_text(@platform.to_os_path(path)) catch { _ => "" }
  parse_manifest(text)
}

fn contains_entry(entries : Array[CheckpointEntry], rel : String) -> Bool {
  let mut found = false
  let mut index = 0
  while !found && index < entries.length() {
    if entries[index].path == rel {
      found = true
    }
    index = index + 1
  }
  found
}

async fn save_manifest(
  session_dir : String,
  turn_id : String,
  entries : Array[CheckpointEntry],
) -> Unit {
  let path = checkpoint_manifest_path(session_dir, turn_id)
  let parent = @platform.parent_dir(path)
  let _ = try @fs.mkdir(@platform.to_os_path(parent), recursive=true, allow_existing=true) catch {
    _ => ()
  }
  let _ = try @fs.write_text(
    @platform.to_os_path(path),
    manifest_to_json(entries).stringify(),
  ) catch {
    _ => ()
  }
}

pub async fn snapshot_file(
  ctx : ToolContext,
  absolute_path : String,
) -> Unit {
  let rel = @platform.relative_to_workspace(ctx.workspace_root, absolute_path)
  if rel == "." || rel.has_prefix("../") || rel == ".." || @platform.is_absolute_path(rel) {
    return
  }
  let entries = load_manifest(ctx.session_dir, ctx.turn_id)
  if contains_entry(entries, rel) {
    return
  }
  let existed = try @fs.exists(@platform.to_os_path(absolute_path)) catch { _ => false }
  if existed {
    let backup_path = @platform.path_join(
      checkpoint_root(ctx.session_dir, ctx.turn_id),
      rel,
    )
    let parent = @platform.parent_dir(backup_path)
    let _ = try @fs.mkdir(@platform.to_os_path(parent), recursive=true, allow_existing=true) catch {
      _ => ()
    }
    let original = try @fs.read_text(@platform.to_os_path(absolute_path)) catch { _ => "" }
    let _ = try @fs.write_text(@platform.to_os_path(backup_path), original) catch { _ => () }
  }
  entries.push({ path: rel, existed: existed })
  save_manifest(ctx.session_dir, ctx.turn_id, entries)
}

pub async fn restore_checkpoints(
  session_dir : String,
  turn_id : String,
  workspace_root : String,
) -> (Array[String], Array[String]) {
  let restored : Array[String] = []
  let failed : Array[String] = []
  let entries = load_manifest(session_dir, turn_id)
  for entry in entries {
    let target = @platform.resolve_workspace_path(workspace_root, entry.path)
    if !@platform.is_within_workspace(workspace_root, target) {
      failed.push(entry.path)
      continue
    }
    if entry.existed {
      let backup_path = @platform.path_join(
        checkpoint_root(session_dir, turn_id),
        entry.path,
      )
      let backed_up = try @fs.exists(@platform.to_os_path(backup_path)) catch { _ => false }
      if !backed_up {
        failed.push(entry.path)
        continue
      }
      let ok = try {
        let content = @fs.read_text(@platform.to_os_path(backup_path))
        let parent = @platform.parent_dir(target)
        @fs.mkdir(@platform.to_os_path(parent), recursive=true, allow_existing=true)
        @fs.write_text(@platform.to_os_path(target), content)
        true
      } catch {
        _ => false
      }
      if ok {
        restored.push(entry.path)
      } else {
        failed.push(entry.path)
      }
    } else {
      let ok = try {
        @fs.remove(@platform.to_os_path(target), allow_missing=true)
        true
      } catch {
        _ => false
      }
      if ok {
        restored.push(entry.path)
      } else {
        failed.push(entry.path)
      }
    }
  }
  (restored, failed)
}
