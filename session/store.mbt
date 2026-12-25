pub(all) struct SessionStore {
  root : String
  mut loaded : Bool
  mut sessions : Map[String, SessionMeta]
  mut events_cache : Map[String, Array[SessionEvent]]
  events_loaded : Map[String, Bool]
  lock : @async.Mutex
}

pub fn SessionStore::new(root : String) -> SessionStore {
  {
    root: @platform.normalize_path(root),
    loaded: false,
    sessions: Map([]),
    events_cache: Map([]),
    events_loaded: Map([]),
    lock: @async.Mutex(),
  }
}

fn is_transient_event(method_name : String) -> Bool {
  method_name == "message/delta" || method_name == "tool/progress"
}

fn SessionStore::session_dir(self : SessionStore, session_id : String) -> String {
  @platform.path_join(self.root, session_id)
}

pub fn SessionStore::session_dir_path(
  self : SessionStore,
  session_id : String,
) -> String {
  self.session_dir(session_id)
}

fn SessionStore::meta_path(self : SessionStore, session_id : String) -> String {
  self.session_dir(session_id) + "/meta.json"
}

fn SessionStore::events_path(self : SessionStore, session_id : String) -> String {
  self.session_dir(session_id) + "/events.jsonl"
}

fn SessionStore::index_path(self : SessionStore) -> String {
  @platform.path_join(self.root, "index.json")
}

async fn SessionStore::save_meta_file(
  self : SessionStore,
  meta : SessionMeta,
) -> Bool {
  let dir = self.session_dir(meta.session_id)
  let _ = try @fs.mkdir(@platform.to_os_path(dir), recursive=true, allow_existing=true) catch {
    _ => ()
  }
  let path = self.meta_path(meta.session_id)
  let tmp = path + ".tmp"
  let text = meta.to_json().stringify()
  let written = try {
    @fs.write_text(@platform.to_os_path(tmp), text)
    @fs.rename(@platform.to_os_path(tmp), @platform.to_os_path(path), replace=true)
    true
  } catch {
    _ => false
  }
  written
}

fn SessionStore::index_json(self : SessionStore) -> Json {
  let items : Array[Json] = []
  for _key, meta in self.sessions {
    items.push(meta.to_json())
  }
  Json::object(Map([("sessions", Json::array(items))]))
}

async fn SessionStore::save_index(self : SessionStore) -> Unit {
  let _ = try @fs.mkdir(@platform.to_os_path(self.root), recursive=true, allow_existing=true) catch {
    _ => ()
  }
  let text = self.index_json().stringify()
  let _ = try @fs.write_text(@platform.to_os_path(self.index_path()), text) catch { _ => () }
}

async fn SessionStore::ensure_loaded_unlocked(self : SessionStore) -> Unit {
  if self.loaded {
    return
  }
  self.loaded = true
  let _ = try @fs.mkdir(@platform.to_os_path(self.root), recursive=true, allow_existing=true) catch {
    _ => ()
  }
  let entries : Array[String] = try @fs.readdir(@platform.to_os_path(self.root), sort=false) catch {
    _ => []
  }
  let mut repaired = false
  for entry in entries {
    let meta_path = @platform.path_join(
      @platform.path_join(self.root, entry),
      "meta.json",
    )
    let exists = try @fs.exists(@platform.to_os_path(meta_path)) catch { _ => false }
    if exists {
      let text = try @fs.read_text(@platform.to_os_path(meta_path)) catch { _ => "" }
      match parse_session_meta(text) {
        Some(meta) => {
          if meta.status == "busy" || meta.status == "running" {
            let previous_status = meta.status
            meta.status = "idle"
            if self.save_meta_file(meta) {
              repaired = true
            } else {
              meta.status = previous_status
            }
          }
          self.sessions.set(meta.session_id, meta)
        }
        None => ()
      }
    }
  }
  if repaired {
    self.save_index()
  }
}

pub async fn SessionStore::ensure_loaded(self : SessionStore) -> Unit {
  self.lock.acquire()
  defer { self.lock.release() }
  self.ensure_loaded_unlocked()
}

pub fn SessionStore::exists(self : SessionStore, session_id : String) -> Bool {
  self.sessions.contains(session_id)
}

pub fn SessionStore::get_meta(
  self : SessionStore,
  session_id : String,
) -> SessionMeta? {
  self.sessions.get(session_id)
}

pub fn SessionStore::events(
  self : SessionStore,
  session_id : String,
) -> Array[SessionEvent] {
  match self.events_cache.get(session_id) {
    Some(events) => events
    None => []
  }
}

pub fn SessionStore::usage(self : SessionStore, session_id : String) -> Usage {
  usage_from_events(self.events(session_id))
}

async fn SessionStore::load_events_from_disk(
  self : SessionStore,
  session_id : String,
) -> (Array[SessionEvent], Bool) {
  let path = self.events_path(session_id)
  let exists = try @fs.exists(@platform.to_os_path(path)) catch { _ => false }
  if !exists {
    return ([], false)
  }
  let text = try @fs.read_text(@platform.to_os_path(path)) catch { _ => "" }
  let raw_lines : Array[String] = []
  for part in text.split("\n") {
    raw_lines.push(part.to_owned())
  }
  let events : Array[SessionEvent] = []
  let valid_lines : Array[String] = []
  let mut repaired = false
  let mut index = 0
  let mut previous_seq = 0
  while index < raw_lines.length() {
    let line = raw_lines[index].trim_end(chars="\r").to_owned()
    index = index + 1
    if line.is_empty() {
      continue
    }
    match parse_session_event(line) {
      Some(event) =>
        if event.seq <= previous_seq || event.session_id != session_id {
          repaired = true
          break
        } else {
          events.push(event)
          valid_lines.push(line)
          previous_seq = event.seq
        }
      None => {
        repaired = true
        break
      }
    }
  }
  if repaired {
    let rebuilt = StringBuilder()
    for line in valid_lines {
      rebuilt.write_string(line)
      rebuilt.write_char('\n')
    }
    let _ = try {
      @fs.write_text(@platform.to_os_path(path), rebuilt.to_string())
      true
    } catch {
      _ => false
    }
  }
  (events, repaired)
}

pub async fn SessionStore::load(
  self : SessionStore,
  session_id : String,
) -> ReplayResult? {
  self.lock.acquire()
  defer { self.lock.release() }
  self.ensure_loaded_unlocked()
  if !is_safe_session_id(session_id) {
    return None
  }
  let meta = match self.sessions.get(session_id) {
    Some(value) => value
    None => {
      let meta_path = self.meta_path(session_id)
      let exists = try @fs.exists(@platform.to_os_path(meta_path)) catch { _ => false }
      if !exists {
        return None
      }
      let meta_text = try @fs.read_text(@platform.to_os_path(meta_path)) catch { _ => return None }
      match parse_session_meta(meta_text) {
        Some(value) => {
          self.sessions.set(session_id, value)
          value
        }
        None => return None
      }
    }
  }
  if self.events_loaded.get(session_id) == Some(true) {
    let events = match self.events_cache.get(session_id) {
      Some(value) => value
      None => []
    }
    return Some({
      meta: meta,
      events: events,
      status: "ok",
      last_seq: meta.last_seq,
    })
  }
  let (events, log_repaired) = self.load_events_from_disk(session_id)
  let last_seq = if events.length() > 0 {
    events[events.length() - 1].seq
  } else {
    0
  }
  let mut repaired = log_repaired
  if meta.last_seq != last_seq {
    meta.last_seq = last_seq
    repaired = true
  }
  self.sessions.set(session_id, meta)
  self.events_cache.set(session_id, events)
  self.events_loaded.set(session_id, true)
  if repaired {
    let _ = self.save_meta_file(meta)
    self.save_index()
  }
  Some({
    meta: meta,
    events: events,
    status: if repaired {
      "repaired"
    } else {
      "ok"
    },
    last_seq: last_seq,
  })
}

pub async fn SessionStore::create(
  self : SessionStore,
  meta : SessionMeta,
) -> Bool {
  self.lock.acquire()
  defer { self.lock.release() }
  self.ensure_loaded_unlocked()
  if !is_safe_session_id(meta.session_id) || self.sessions.contains(meta.session_id) {
    return false
  }
  let dir = self.session_dir(meta.session_id)
  let prepared = try {
    @fs.mkdir(@platform.to_os_path(dir), recursive=true, allow_existing=true)
    @fs.write_text(
      @platform.to_os_path(self.events_path(meta.session_id)),
      "",
    )
    true
  } catch {
    _ => false
  }
  if !prepared {
    return false
  }
  let saved = self.save_meta_file(meta)
  if !saved {
    return false
  }
  self.sessions.set(meta.session_id, meta)
  self.events_cache.set(meta.session_id, [])
  self.events_loaded.set(meta.session_id, true)
  self.save_index()
  true
}

pub async fn SessionStore::update_meta(
  self : SessionStore,
  session_id : String,
) -> Bool {
  self.lock.acquire()
  defer { self.lock.release() }
  self.ensure_loaded_unlocked()
  match self.sessions.get(session_id) {
    Some(meta) => {
      let saved = self.save_meta_file(meta)
      saved
    }
    None => false
  }
}

fn events_file_text(
  session_id : String,
  events : Array[SessionEvent],
) -> String {
  let builder = StringBuilder()
  for event in events {
    let stored : SessionEvent = {
      seq: event.seq,
      ts: event.ts,
      session_id: session_id,
      method_name: event.method_name,
      data: event.data,
    }
    builder.write_string(stored.to_json().stringify())
    builder.write_char('\n')
  }
  builder.to_string()
}

async fn write_events_atomic(path : String, text : String) -> Bool {
  let tmp = path + ".tmp"
  try {
    @fs.write_text(@platform.to_os_path(tmp), text)
    @fs.rename(@platform.to_os_path(tmp), @platform.to_os_path(path), replace=true)
    true
  } catch {
    _ => false
  }
}

pub async fn SessionStore::replace_events(
  self : SessionStore,
  session_id : String,
  events : Array[SessionEvent],
) -> Bool {
  self.lock.acquire()
  defer { self.lock.release() }
  self.ensure_loaded_unlocked()
  if !self.sessions.contains(session_id) {
    return false
  }
  let meta = match self.sessions.get(session_id) {
    Some(value) => value
    None => return false
  }
  let path = self.events_path(session_id)
  let text = events_file_text(session_id, events)
  if !write_events_atomic(path, text) {
    return false
  }
  let stored : Array[SessionEvent] = []
  for event in events {
    stored.push({
      seq: event.seq,
      ts: event.ts,
      session_id: session_id,
      method_name: event.method_name,
      data: event.data,
    })
  }
  self.events_cache.set(session_id, stored)
  self.events_loaded.set(session_id, true)
  meta.last_seq = if stored.length() > 0 {
    stored[stored.length() - 1].seq
  } else {
    0
  }
  meta.updated_at = @env.now()
  let saved = self.save_meta_file(meta)
  self.save_index()
  saved
}

pub async fn SessionStore::fork(
  self : SessionStore,
  new_meta : SessionMeta,
  source_events : Array[SessionEvent],
) -> Bool {
  self.lock.acquire()
  defer { self.lock.release() }
  self.ensure_loaded_unlocked()
  if !is_safe_session_id(new_meta.session_id) ||
    self.sessions.contains(new_meta.session_id) {
    return false
  }
  let dir = self.session_dir(new_meta.session_id)
  let prepared = try {
    @fs.mkdir(@platform.to_os_path(dir), recursive=true, allow_existing=true)
    true
  } catch {
    _ => false
  }
  if !prepared {
    return false
  }
  let path = self.events_path(new_meta.session_id)
  if !write_events_atomic(path, events_file_text(new_meta.session_id, source_events)) {
    return false
  }
  new_meta.last_seq = if source_events.length() > 0 {
    source_events[source_events.length() - 1].seq
  } else {
    0
  }
  new_meta.updated_at = @env.now()
  if !self.save_meta_file(new_meta) {
    return false
  }
  let stored : Array[SessionEvent] = []
  for event in source_events {
    stored.push({
      seq: event.seq,
      ts: event.ts,
      session_id: new_meta.session_id,
      method_name: event.method_name,
      data: event.data,
    })
  }
  self.sessions.set(new_meta.session_id, new_meta)
  self.events_cache.set(new_meta.session_id, stored)
  self.events_loaded.set(new_meta.session_id, true)
  self.save_index()
  true
}

async fn SessionStore::append_event_internal(
  self : SessionStore,
  session_id : String,
  method_name : String,
  data : Json,
  snapshot_session : Bool,
) -> SessionEvent? {
  self.lock.acquire()
  defer { self.lock.release() }
  self.ensure_loaded_unlocked()
  if !self.sessions.contains(session_id) {
    return None
  }
  if self.events_loaded.get(session_id) != Some(true) {
    let (disk_events, _) = self.load_events_from_disk(session_id)
    self.events_cache.set(session_id, disk_events)
    self.events_loaded.set(session_id, true)
  }
  let meta = match self.sessions.get(session_id) {
    Some(value) => value
    None => return None
  }
  match self.events_cache.get(session_id) {
    Some(existing) =>
      if existing.length() > 0 && meta.last_seq < existing[existing.length() - 1].seq {
        meta.last_seq = existing[existing.length() - 1].seq
      }
    None => ()
  }
  let events = match self.events_cache.get(session_id) {
    Some(value) => value
    None => {
      let fresh : Array[SessionEvent] = []
      self.events_cache.set(session_id, fresh)
      fresh
    }
  }
  let seq = meta.last_seq + 1
  let ts = @env.now()
  let previous_seq = meta.last_seq
  let previous_updated_at = meta.updated_at
  meta.last_seq = seq
  meta.updated_at = ts
  let event_data = if snapshot_session {
    make_json_object([("session", meta.to_json())])
  } else {
    data
  }
  let event : SessionEvent = {
    seq: seq,
    ts: ts,
    session_id: session_id,
    method_name: method_name,
    data: event_data,
  }
  if is_transient_event(method_name) {
    return Some(event)
  }
  let line = event.to_json().stringify() + "\n"
  let appended = try {
    @fs.write_text(
      @platform.to_os_path(self.events_path(session_id)),
      line,
      append=true,
    )
    true
  } catch {
    _ => false
  }
  if !appended {
    meta.last_seq = previous_seq
    meta.updated_at = previous_updated_at
    return None
  }
  events.push(event)
  let _ = self.save_meta_file(meta)
  if snapshot_session {
    self.save_index()
  }
  Some(event)
}

pub async fn SessionStore::append_event(
  self : SessionStore,
  session_id : String,
  method_name : String,
  data : Json,
) -> SessionEvent? {
  self.append_event_internal(session_id, method_name, data, false)
}

pub async fn SessionStore::append_session_updated(
  self : SessionStore,
  session_id : String,
) -> SessionEvent? {
  self.append_event_internal(
    session_id,
    "session/updated",
    make_json_object([]),
    true,
  )
}

pub async fn SessionStore::list(
  self : SessionStore,
  workspace_id : String?,
  limit : Int,
) -> Array[SessionMeta] {
  self.lock.acquire()
  defer { self.lock.release() }
  self.ensure_loaded_unlocked()
  let collected : Array[SessionMeta] = []
  for _key, meta in self.sessions {
    let keep = match workspace_id {
      Some(workspace) => meta.workspace_id == workspace
      None => true
    }
    if keep {
      collected.push(meta)
    }
  }
  let mut i = 1
  while i < collected.length() {
    let current = collected[i]
    let mut j = i
    while j > 0 && collected[j - 1].updated_at < current.updated_at {
      collected[j] = collected[j - 1]
      j = j - 1
    }
    collected[j] = current
    i = i + 1
  }
  let result : Array[SessionMeta] = []
  let mut idx = 0
  while idx < collected.length() && idx < limit {
    result.push(collected[idx])
    idx = idx + 1
  }
  result
}

pub async fn SessionStore::delete(
  self : SessionStore,
  session_id : String,
) -> Bool {
  self.lock.acquire()
  defer { self.lock.release() }
  self.ensure_loaded_unlocked()
  if !self.sessions.contains(session_id) {
    return false
  }
  let dir = self.session_dir(session_id)
  let removed = try {
    @fs.remove(@platform.to_os_path(dir), recursive=true, allow_missing=true)
    true
  } catch {
    _ => false
  }
  if !removed {
    return false
  }
  self.sessions.remove(session_id)
  self.events_cache.remove(session_id)
  self.events_loaded.remove(session_id)
  self.save_index()
  true
}

pub fn SessionStore::latest_context(
  self : SessionStore,
  session_id : String,
) -> Json? {
  match self.events_cache.get(session_id) {
    Some(events) => {
      let mut index = events.length() - 1
      while index >= 0 {
        let event = events[index]
        if event.method_name == "usage/updated" {
          match event.data {
            Object(map) =>
              match map.get("context") {
                Some(Object(_) as context) => return Some(context)
                _ => ()
              }
            _ => ()
          }
        }
        index = index - 1
      }
      None
    }
    None => None
  }
}
