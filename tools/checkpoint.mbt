pub(all) struct CheckpointEntry {
  path : String
  existed : Bool
  original_hash : String?
  expected_exists : Bool
  expected_hash : String?
  versioned : Bool
}

pub(all) struct RewindConflict {
  path : String
  reason : String
}

pub fn RewindConflict::to_json(self : RewindConflict) -> Json {
  make_object([
    ("path", Json::string(self.path)),
    ("reason", Json::string(self.reason)),
  ])
}

priv enum ManifestLoad {
  ManifestAbsent
  ManifestValid(Array[CheckpointEntry])
  ManifestUnreadable
}

pub(all) struct RewindResult {
  restored : Array[String]
  failed : Array[String]
  conflicts : Array[RewindConflict]
  would_restore : Array[String]
}

let checkpoint_io_lock : @async.Mutex = @async.Mutex()

pub fn is_safe_checkpoint_turn_id(turn_id : String) -> Bool {
  if turn_id.is_empty() || turn_id.length() > 128 || turn_id == "." || turn_id == ".." {
    return false
  }
  turn_id.find("/") is None &&
  turn_id.find("\\") is None &&
  turn_id.find("..") is None
}

fn checkpoint_context_valid(ctx : ToolContext) -> Bool {
  !ctx.session_id.is_empty() &&
  ctx.session_id.length() <= 128 &&
  ctx.session_id != "." &&
  ctx.session_id != ".." &&
  ctx.session_id.find("/") is None &&
  ctx.session_id.find("\\") is None &&
  ctx.session_id.find("..") is None &&
  is_safe_checkpoint_turn_id(ctx.turn_id) &&
  !ctx.workspace_root.is_empty() &&
  !ctx.session_dir.is_empty()
}

pub fn checkpoint_root(session_dir : String, turn_id : String) -> String {
  @platform.path_join(session_dir, "checkpoints/" + turn_id)
}

pub fn checkpoint_manifest_path(session_dir : String, turn_id : String) -> String {
  @platform.path_join(checkpoint_root(session_dir, turn_id), ".manifest.json")
}

fn hash_bytes(bytes : Bytes) -> String {
  let mut hash : UInt64 = 14695981039346656037UL
  for index in 0..<bytes.length() {
    let byte = bytes[index].to_int().to_uint64()
    hash = (hash ^ byte) * 1099511628211UL
  }
  hash.to_string()
}

pub fn file_content_hash(content : String) -> String {
  hash_bytes(@utf8.encode(content))
}

fn manifest_to_json(entries : Array[CheckpointEntry]) -> Json {
  let items : Array[Json] = []
  for entry in entries {
    let fields : Array[(String, Json)] = [
      ("path", Json::string(entry.path)),
      ("existed", Json::boolean(entry.existed)),
    ]
    match entry.original_hash {
      Some(hash) => fields.push(("originalHash", Json::string(hash)))
      None => ()
    }
    if entry.versioned {
      let expected : Array[(String, Json)] = [
        ("exists", Json::boolean(entry.expected_exists)),
      ]
      match entry.expected_hash {
        Some(hash) => expected.push(("hash", Json::string(hash)))
        None => ()
      }
      fields.push(("expected", make_object(expected)))
    }
    items.push(make_object(fields))
  }
  Json::object(Map([("entries", Json::array(items))]))
}

fn parse_manifest_entry(entry : Map[String, Json]) -> CheckpointEntry? {
  let path = match json_string_field(entry, "path") {
    Some(value) if !value.is_empty() => value
    _ => return None
  }
  let existed = match json_bool_field(entry, "existed") {
    Some(value) => value
    None => return None
  }
  let original_hash = json_string_field(entry, "originalHash")
  let expected = match entry.get("expected") {
    Some(Object(expected)) =>
      match json_bool_field(expected, "exists") {
        Some(exists) => Some((exists, json_string_field(expected, "hash")))
        None => None
      }
    _ => None
  }
  let (expected_exists, expected_hash, versioned) = match expected {
    Some((exists, hash)) =>
      if (existed && original_hash is None) || (exists && hash is None) {
        (existed, None, false)
      } else {
        (exists, hash, true)
      }
    None => (existed, None, false)
  }
  Some({
    path,
    existed,
    original_hash: if versioned { original_hash } else { None },
    expected_exists,
    expected_hash,
    versioned,
  })
}

fn parse_manifest_bytes(bytes : Bytes) -> Array[CheckpointEntry]? {
  let text = try @utf8.decode(bytes) catch { _ => return None }
  let parsed = try @json.parse(text) catch { _ => return None }
  guard parsed is Object(obj) else { return None }
  guard obj.get("entries") is Some(Array(items)) else { return None }
  let entries : Array[CheckpointEntry] = []
  for item in items {
    guard item is Object(entry) else { return None }
    match parse_manifest_entry(entry) {
      Some(parsed_entry) => entries.push(parsed_entry)
      None => return None
    }
  }
  Some(entries)
}

async fn load_manifest_status(session_dir : String, turn_id : String) -> ManifestLoad {
  let path = checkpoint_manifest_path(session_dir, turn_id)
  let exists = try @fs.exists(@platform.to_os_path(path)) catch { _ => false }
  if !exists {
    return ManifestAbsent
  }
  let bytes = try @fs.read_binary(@platform.to_os_path(path)) catch { _ => return ManifestUnreadable }
  match parse_manifest_bytes(bytes) {
    Some(entries) => ManifestValid(entries)
    None => ManifestUnreadable
  }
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

fn entry_index(entries : Array[CheckpointEntry], rel : String) -> Int {
  let mut index = 0
  while index < entries.length() {
    if entries[index].path == rel {
      return index
    }
    index = index + 1
  }
  -1
}

async fn atomic_replace_bytes(path : String, bytes : Bytes) -> Bool {
  let tmp = path + ".moder-tmp"
  try {
    @fs.write_binary(@platform.to_os_path(tmp), bytes)
    @fs.rename(@platform.to_os_path(tmp), @platform.to_os_path(path), replace=true)
    true
  } catch {
    _ => {
      let _ = try @fs.remove(@platform.to_os_path(tmp), allow_missing=true) catch { _ => () }
      false
    }
  }
}

async fn save_manifest_locked(
  session_dir : String,
  turn_id : String,
  entries : Array[CheckpointEntry],
) -> Bool {
  let path = checkpoint_manifest_path(session_dir, turn_id)
  let parent = @platform.parent_dir(path)
  let prepared = try {
    @fs.mkdir(@platform.to_os_path(parent), recursive=true, allow_existing=true)
    true
  } catch {
    _ => false
  }
  if !prepared {
    return false
  }
  let bytes = @utf8.encode(manifest_to_json(entries).stringify())
  let tmp = path + ".tmp"
  try {
    @fs.write_binary(@platform.to_os_path(tmp), bytes)
    @fs.rename(@platform.to_os_path(tmp), @platform.to_os_path(path), replace=true)
    true
  } catch {
    _ => {
      let _ = try @fs.remove(@platform.to_os_path(tmp), allow_missing=true) catch { _ => () }
      false
    }
  }
}

fn valid_checkpoint_relative(rel : String) -> Bool {
  !rel.is_empty() &&
  rel != "." &&
  rel != ".." &&
  !rel.has_prefix("../") &&
  !rel.has_prefix("..\\") &&
  !@platform.is_absolute_path(rel)
}

fn workspace_relative_ok(ctx : ToolContext, absolute_path : String) -> String? {
  if @platform.is_windows_namespaced_path(absolute_path) ||
    @platform.is_windows_namespaced_path(ctx.workspace_root) {
    return None
  }
  if !@platform.is_within_workspace(ctx.workspace_root, absolute_path) {
    return None
  }
  let rel = @platform.relative_to_workspace(ctx.workspace_root, absolute_path)
  if valid_checkpoint_relative(rel) {
    Some(rel)
  } else {
    None
  }
}

priv struct DiskState {
  ok : Bool
  exists : Bool
  hash : String?
}

async fn read_disk_state(absolute_path : String) -> DiskState {
  let exists = try @fs.exists(@platform.to_os_path(absolute_path)) catch {
    _ => return { ok: false, exists: false, hash: None }
  }
  if !exists {
    return { ok: true, exists: false, hash: None }
  }
  let bytes = try @fs.read_binary(@platform.to_os_path(absolute_path)) catch {
    _ => return { ok: false, exists: true, hash: None }
  }
  { ok: true, exists: true, hash: Some(hash_bytes(bytes)) }
}

fn state_matches(entry : CheckpointEntry, disk : DiskState) -> Bool {
  if !disk.ok || disk.exists != entry.expected_exists {
    return false
  }
  if entry.expected_exists {
    match (entry.expected_hash, disk.hash) {
      (Some(expected), Some(actual)) => expected == actual
      _ => false
    }
  } else {
    true
  }
}

async fn read_backup_bytes(
  session_dir : String,
  turn_id : String,
  entry : CheckpointEntry,
) -> Bytes? {
  if !entry.existed {
    return Some(Bytes::from_array([]))
  }
  let backup_path = @platform.path_join(
    checkpoint_root(session_dir, turn_id),
    entry.path,
  )
  let bytes = try @fs.read_binary(@platform.to_os_path(backup_path)) catch { _ => return None }
  match entry.original_hash {
    Some(expected) if hash_bytes(bytes) == expected => Some(bytes)
    _ => None
  }
}

fn rewind_conflict(result : RewindResult, path : String, reason : String) -> Unit {
  result.failed.push(path)
  result.conflicts.push({ path, reason })
}

async fn capture_entry_locked(
  session_dir : String,
  turn_id : String,
  rel : String,
  absolute_path : String,
  disk : DiskState,
) -> Result[CheckpointEntry, String] {
  if !disk.ok {
    return Err("file_unreadable")
  }
  let mut original_hash : String? = None
  if disk.exists {
    let bytes = try @fs.read_binary(@platform.to_os_path(absolute_path)) catch {
      _ => return Err("file_unreadable")
    }
    let hash = hash_bytes(bytes)
    let backup_path = @platform.path_join(checkpoint_root(session_dir, turn_id), rel)
    let parent = @platform.parent_dir(backup_path)
    let prepared = try {
      @fs.mkdir(@platform.to_os_path(parent), recursive=true, allow_existing=true)
      @fs.write_binary(@platform.to_os_path(backup_path), bytes)
      true
    } catch {
      _ => false
    }
    if !prepared {
      return Err("checkpoint_failed")
    }
    let persisted = try @fs.read_binary(@platform.to_os_path(backup_path)) catch {
      _ => Bytes::from_array([])
    }
    if hash_bytes(persisted) != hash {
      return Err("checkpoint_failed")
    }
    original_hash = Some(hash)
  }
  Ok({
    path: rel,
    existed: disk.exists,
    original_hash,
    expected_exists: disk.exists,
    expected_hash: original_hash,
    versioned: true,
  })
}

pub async fn snapshot_file(ctx : ToolContext, absolute_path : String) -> Unit {
  if !checkpoint_context_valid(ctx) {
    return
  }
  let rel = match workspace_relative_ok(ctx, absolute_path) {
    Some(value) => value
    None => return
  }
  checkpoint_io_lock.acquire()
  defer { checkpoint_io_lock.release() }
  let entries = match load_manifest_status(ctx.session_dir, ctx.turn_id) {
    ManifestAbsent => []
    ManifestValid(entries) => entries
    ManifestUnreadable => return
  }
  if contains_entry(entries, rel) {
    return
  }
  let disk = read_disk_state(absolute_path)
  match capture_entry_locked(ctx.session_dir, ctx.turn_id, rel, absolute_path, disk) {
    Ok(entry) => {
      entries.push(entry)
      let _ = save_manifest_locked(ctx.session_dir, ctx.turn_id, entries)
    }
    Err(_) => ()
  }
}

pub async fn write_file_checked(
  ctx : ToolContext,
  absolute_path : String,
  content : String,
  base_hash : String?,
) -> Result[Unit, String] {
  if !checkpoint_context_valid(ctx) {
    return Err("invalid_context")
  }
  let rel = match workspace_relative_ok(ctx, absolute_path) {
    Some(value) => value
    None => return Err("path_outside_workspace")
  }
  let content_bytes = @utf8.encode(content)
  let content_hash = hash_bytes(content_bytes)
  checkpoint_io_lock.acquire()
  defer { checkpoint_io_lock.release() }
  let entries = match load_manifest_status(ctx.session_dir, ctx.turn_id) {
    ManifestAbsent => []
    ManifestValid(entries) => entries
    ManifestUnreadable => return Err("checkpoint_unreadable")
  }
  let disk = read_disk_state(absolute_path)
  if !disk.ok || (disk.exists && disk.hash is None) {
    return Err("file_unreadable")
  }
  match base_hash {
    Some(expected_base) =>
      match disk.hash {
        Some(actual) if actual == expected_base => ()
        _ => return Err("file_changed")
      }
    None => ()
  }
  let index = entry_index(entries, rel)
  let previous_entries = entries.copy()
  let entry = if index >= 0 {
    let existing = entries[index]
    if !existing.versioned {
      return Err("checkpoint_version_unknown")
    }
    match read_backup_bytes(ctx.session_dir, ctx.turn_id, existing) {
      Some(_) => ()
      None => return Err("backup_corrupt")
    }
    if !state_matches(existing, disk) {
      return Err("external_modified")
    }
    existing
  } else {
    match capture_entry_locked(ctx.session_dir, ctx.turn_id, rel, absolute_path, disk) {
      Ok(created) => {
        entries.push(created)
        created
      }
      Err(reason) => return Err(reason)
    }
  }
  let updated : CheckpointEntry = {
    ..entry,
    expected_exists: true,
    expected_hash: Some(content_hash),
    versioned: true,
  }
  if index >= 0 {
    entries[index] = updated
  } else {
    entries[entries.length() - 1] = updated
  }
  if !save_manifest_locked(ctx.session_dir, ctx.turn_id, entries) {
    return Err("checkpoint_failed")
  }
  let parent = @platform.parent_dir(absolute_path)
  let prepared = try {
    @fs.mkdir(@platform.to_os_path(parent), recursive=true, allow_existing=true)
    true
  } catch {
    _ => false
  }
  if !prepared || !atomic_replace_bytes(absolute_path, content_bytes) {
    let _ = save_manifest_locked(ctx.session_dir, ctx.turn_id, previous_entries)
    return Err("write_failed")
  }
  Ok(())
}

pub async fn rewind_checkpoints(
  session_dir : String,
  turn_id : String,
  workspace_root : String,
  dry_run : Bool,
) -> RewindResult {
  let result : RewindResult = {
    restored: [],
    failed: [],
    conflicts: [],
    would_restore: [],
  }
  if !is_safe_checkpoint_turn_id(turn_id) || workspace_root.is_empty() || session_dir.is_empty() {
    rewind_conflict(result, ".manifest.json", "invalid_turn_id")
    return result
  }
  checkpoint_io_lock.acquire()
  defer { checkpoint_io_lock.release() }
  let entries = match load_manifest_status(session_dir, turn_id) {
    ManifestAbsent => return result
    ManifestValid(entries) => entries
    ManifestUnreadable => {
      rewind_conflict(result, ".manifest.json", "manifest_corrupt")
      return result
    }
  }
  for index in 0..<entries.length() {
    let entry = entries[index]
    if !valid_checkpoint_relative(entry.path) {
      rewind_conflict(result, entry.path, "path_outside_workspace")
      continue
    }
    let target = @platform.resolve_workspace_path(workspace_root, entry.path)
    if @platform.is_windows_namespaced_path(target) ||
      !@platform.is_within_workspace(workspace_root, target) {
      rewind_conflict(result, entry.path, "path_outside_workspace")
      continue
    }
    if !entry.versioned {
      rewind_conflict(result, entry.path, "version_unknown")
      continue
    }
    let backup_bytes = match read_backup_bytes(session_dir, turn_id, entry) {
      Some(bytes) => bytes
      None => {
        rewind_conflict(result, entry.path, "backup_corrupt")
        continue
      }
    }
    let current = read_disk_state(target)
    if !current.ok {
      result.failed.push(entry.path)
      continue
    }
    let already_restored = if entry.existed {
      match (entry.original_hash, current.hash) {
        (Some(original), Some(actual)) => original == actual
        _ => false
      }
    } else {
      !current.exists
    }
    if already_restored {
      continue
    }
    if !state_matches(entry, current) {
      rewind_conflict(result, entry.path, "external_modified")
      continue
    }
    if dry_run {
      result.would_restore.push(entry.path)
      continue
    }
    let applied = if entry.existed {
      atomic_replace_bytes(target, backup_bytes)
    } else {
      try {
        @fs.remove(@platform.to_os_path(target), allow_missing=true)
        true
      } catch {
        _ => false
      }
    }
    if !applied {
      result.failed.push(entry.path)
      continue
    }
    let restored_entry : CheckpointEntry = {
      ..entry,
      expected_exists: entry.existed,
      expected_hash: entry.original_hash,
    }
    entries[index] = restored_entry
    if !save_manifest_locked(session_dir, turn_id, entries) {
      result.failed.push(entry.path)
      continue
    }
    result.restored.push(entry.path)
  }
  result
}

pub async fn restore_checkpoints(
  session_dir : String,
  turn_id : String,
  workspace_root : String,
) -> (Array[String], Array[String]) {
  let result = rewind_checkpoints(session_dir, turn_id, workspace_root, false)
  (result.restored, result.failed)
}
