fn SessionStore::turn_decision_path(self : SessionStore, session_id : String) -> String {
  self.session_dir(session_id) + "/turn-terminal.json"
}

async fn SessionStore::has_turn_decision(self : SessionStore, session_id : String) -> Bool {
  try @fs.exists(@platform.to_os_path(self.turn_decision_path(session_id))) catch { _ => true }
}

async fn SessionStore::read_turn_decision(self : SessionStore, session_id : String) -> Json? {
  let text = try @fs.read_text(@platform.to_os_path(self.turn_decision_path(session_id))) catch {
    _ => return None
  }
  try Some(@json.parse(text)) catch { _ => None }
}

async fn SessionStore::pending_turn_id(self : SessionStore, session_id : String) -> String? {
  guard self.read_turn_decision(session_id) is Some(Object(fields)) else { return None }
  string_field(fields, "turnId")
}

pub fn SessionStore::turn_commit_blocked(self : SessionStore, session_id : String) -> Bool {
  self.blocked_turns.contains(session_id)
}

fn terminal_event_for(events : Array[SessionEvent], turn_id : String) -> SessionEvent? {
  for event in events {
    if event.method_name == "turn/completed" && event.data is Object(fields) &&
      string_field(fields, "turnId") == Some(turn_id) {
      return Some(event)
    }
  }
  None
}

fn turn_job_status(data : Json) -> String? {
  guard data is Object(fields) else { return None }
  match string_field(fields, "stopReason") {
    Some("end_turn") => Some("completed")
    Some("cancelled") => Some("cancelled")
    Some("error") | Some("max_steps") => Some("failed")
    _ => None
  }
}

fn cancelled_turn_data(turn_id : String) -> Json {
  make_json_object([
    ("turnId", Json::string(turn_id)),
    ("stopReason", Json::string("cancelled")),
    ("completionDetails", make_json_object([
      ("reason", Json::string("cancelled")),
      ("partial", Json::boolean(false)),
      ("canContinue", Json::boolean(false)),
    ])),
  ])
}

async fn SessionStore::recover_cancelled_turn(self : SessionStore, meta : SessionMeta) -> Bool {
  let session_id = meta.session_id
  let mut latest_id : String? = None
  let mut latest_seq = -1
  for (job_id, snapshot) in self.job_history {
    if job_snapshot_field(snapshot, "sessionId") == Some(session_id) &&
      job_snapshot_field(snapshot, "kind") == Some("turn") &&
      job_snapshot_seq(snapshot) > latest_seq {
      latest_id = Some(job_id)
      latest_seq = job_snapshot_seq(snapshot)
    }
  }
  guard latest_id is Some(turn_id) && self.job_history.get(turn_id) is Some(snapshot) &&
    job_snapshot_status(snapshot) == Some("cancelled") else { return true }
  guard self.restore_history(meta) is Some(events) else { return false }
  if terminal_event_for(events, turn_id) is Some(_) { return true }
  let data = cancelled_turn_data(turn_id)
  if open_turn(events) is Some((open_id, boundary)) && open_id == turn_id {
    let text = read_checkpoint(self.draft_path(session_id), turn_id, boundary, meta.last_seq)
    if !text.is_empty() && data is Object(fields) {
      fields.set("partialMessage", partial_message("cancelled", text))
    }
  }
  let decision = make_json_object([
    ("sessionId", Json::string(session_id)), ("turnId", Json::string(turn_id)), ("data", data),
  ])
  if !write_atomic(self.turn_decision_path(session_id), decision.stringify()) { return false }
  self.replay_turn_decision(meta)
}

async fn SessionStore::project_turn_job(
  self : SessionStore,
  session_id : String,
  turn_id : String,
  status : String,
  data : Json,
) -> Bool {
  guard self.job_history.get(turn_id) is Some(Object(previous)) else { return false }
  let updated = previous.copy()
  updated.set("status", Json::string(status))
  if status == "failed" && data is Object(fields) && fields.get("error") is Some(error) {
    updated.set("error", Json::string(error.stringify()))
  }
  let original = Json::object(previous)
  self.job_history.set(turn_id, Json::object(updated))
  if !write_atomic(self.jobs_path(session_id), self.job_history_text(session_id)) {
    self.job_history.set(turn_id, original)
    return false
  }
  true
}

async fn SessionStore::replay_turn_decision(self : SessionStore, meta : SessionMeta) -> Bool {
  let session_id = meta.session_id
  guard self.read_turn_decision(session_id) is Some(Object(decision)) else { return false }
  guard string_field(decision, "sessionId") == Some(session_id) else { return false }
  guard string_field(decision, "turnId") is Some(turn_id) else { return false }
  self.pending_turns.set(session_id, turn_id)
  guard decision.get("data") is Some(data) && turn_job_status(data) is Some(status) else { return false }
  guard self.job_history.get(turn_id) is Some(snapshot) &&
    job_snapshot_field(snapshot, "sessionId") == Some(session_id) else { return false }
  guard self.restore_history(meta) is Some(events) else { return false }
  if decision.get("usage") is Some(usage) {
    let mut already_settled = false
    for event in events {
      if event.method_name == "usage/updated" && event.data is Object(fields) &&
        string_field(fields, "turnId") == Some(turn_id) {
        already_settled = true
        break
      }
    }
    if !already_settled && self.append_durable(meta, events, "usage/updated", usage, false) is None {
      return false
    }
  }
  if terminal_event_for(events, turn_id) is None {
    if self.append_durable(meta, events, "turn/completed", data, false) is None { return false }
  }
  if !self.project_turn_job(session_id, turn_id, status, data) { return false }
  let old_status = meta.status
  meta.status = "idle"
  if !self.save_meta_file(meta) {
    meta.status = old_status
    return false
  }
  let removed = try {
    @fs.remove(@platform.to_os_path(self.turn_decision_path(session_id)), allow_missing=true)
    true
  } catch { _ => false }
  if !removed { return false }
  self.blocked_turns.remove(session_id)
  self.pending_turns.remove(session_id)
  self.save_index()
  true
}

pub async fn SessionStore::commit_turn(
  self : SessionStore,
  session_id : String,
  turn_id : String,
  data : Json,
  usage? : Json,
) -> SessionEvent? {
  self.lock.acquire()
  defer { self.lock.release() }
  self.ensure_loaded_unlocked()
  guard self.sessions.get(session_id) is Some(meta) else { return None }
  guard self.job_history.get(turn_id) is Some(snapshot) &&
    job_snapshot_field(snapshot, "sessionId") == Some(session_id) else { return None }
  self.blocked_turns.set(session_id, true)
  guard self.restore_history(meta) is Some(events) else { return None }
  if terminal_event_for(events, turn_id) is Some(event) && !self.has_turn_decision(session_id) {
    self.blocked_turns.remove(session_id)
    return Some(event)
  }
  self.pending_turns.set(session_id, turn_id)
  meta.status = "busy"
  if !self.has_turn_decision(session_id) {
    let selected = if job_snapshot_status(snapshot) == Some("cancelled") {
      cancelled_turn_data(turn_id)
    } else {
      data
    }
    let effective = self.with_partial_message(session_id, selected)
    guard turn_job_status(effective) is Some(_) else { return None }
    let entries : Array[(String, Json)] = [
      ("sessionId", Json::string(session_id)), ("turnId", Json::string(turn_id)),
      ("data", effective),
    ]
    if usage is Some(value) { entries.push(("usage", value)) }
    let decision = make_json_object(entries)
    if !write_atomic(self.turn_decision_path(session_id), decision.stringify()) { return None }
  }
  if !self.replay_turn_decision(meta) { return None }
  terminal_event_for(events, turn_id)
}

fn SessionStore::history_state_path(self : SessionStore, session_id : String) -> String {
  self.session_dir(session_id) + "/history-state.json"
}

fn SessionStore::acceptance_path(self : SessionStore, session_id : String) -> String {
  self.session_dir(session_id) + "/turn-acceptance.json"
}

fn empty_history_state() -> Json {
  make_json_object([("revision", json_int(0)), ("receipts", Json::object(Map([])))])
}

async fn SessionStore::load_history_state(self : SessionStore, session_id : String) -> Bool {
  let path = self.history_state_path(session_id)
  let exists = try @fs.exists(@platform.to_os_path(path)) catch { _ => return false }
  if !exists {
    self.history_states.set(session_id, empty_history_state())
    return true
  }
  let text = try @fs.read_text(@platform.to_os_path(path)) catch { _ => return false }
  let state = try @json.parse(text) catch { _ => return false }
  guard state is Object(fields) && int_field(fields, "revision") is Some(revision) &&
    revision >= 0 && fields.get("receipts") is Some(Object(_)) else { return false }
  self.history_states.set(session_id, state)
  true
}

pub fn SessionStore::turn_receipt(self : SessionStore, session_id : String, key_digest : String) -> Json? {
  guard self.history_states.get(session_id) is Some(Object(state)) &&
    state.get("receipts") is Some(Object(receipts)) else { return None }
  receipts.get(key_digest)
}

pub fn SessionStore::history_revision(self : SessionStore, session_id : String) -> Int {
  guard self.history_states.get(session_id) is Some(Object(state)) else { return 0 }
  int_field(state, "revision").unwrap_or(0)
}

pub fn SessionStore::rewritten_from_seq(self : SessionStore, session_id : String) -> Int? {
  guard self.history_states.get(session_id) is Some(Object(state)) else { return None }
  int_field(state, "rewrittenFromSeq")
}

async fn SessionStore::apply_turn_acceptance(
  self : SessionStore,
  meta : SessionMeta,
  intent : Json,
  recovering : Bool,
) -> Bool {
  let session_id = meta.session_id
  guard intent is Object(fields) && string_field(fields, "sessionId") == Some(session_id) &&
    string_field(fields, "turnId") is Some(turn_id) && fields.get("state") is Some(state) else { return false }
  let mut replacement : Array[SessionEvent]? = None
  if string_field(fields, "events") is Some(text) {
    let events : Array[SessionEvent] = []
    for line in text.split("\n") {
      if line.is_empty() { continue }
      guard parse_session_event(line.to_owned()) is Some(event) && event.session_id == session_id else { return false }
      events.push(event)
    }
    if !write_atomic(self.events_path(session_id), text) { return false }
    let candidate = { ..meta, last_durable_seq: Some(durable_tail(events)), updated_at: @env.now() }
    if !self.save_meta_file(candidate) { return false }
    replacement = Some(events)
  }
  let previous = self.job_history.copy()
  let previous_seq = self.next_job_seq
  let existing = self.job_history.get(turn_id)
  let seq = match existing {
    Some(snapshot) => job_snapshot_seq(snapshot)
    None => { self.next_job_seq += 1; self.next_job_seq }
  }
  let snapshot = make_json_object([
    ("jobId", Json::string(turn_id)), ("sessionId", Json::string(session_id)),
    ("kind", Json::string("turn")), ("status", Json::string("queued")),
  ])
  let projected = if recovering {
    recovered_job_snapshot(snapshot, "queued").unwrap_or(snapshot)
  } else { snapshot }
  self.job_history.set(turn_id, job_snapshot_with_meta(projected, seq, None))
  let saved = write_atomic(self.jobs_path(session_id), self.job_history_text(session_id)) &&
    write_atomic(self.history_state_path(session_id), state.stringify())
  if !saved {
    self.job_history = previous
    self.next_job_seq = previous_seq
    return false
  }
  let removed = try {
    @fs.remove(@platform.to_os_path(self.acceptance_path(session_id)), allow_missing=true)
    true
  } catch { _ => false }
  if !removed { return false }
  if replacement is Some(events) {
    meta.last_durable_seq = Some(durable_tail(events))
    meta.updated_at = @env.now()
    self.events_cache.set(session_id, events)
    self.clear_draft(session_id)
  }
  self.history_states.set(session_id, state)
  self.blocked_turns.remove(session_id)
  self.save_index()
  true
}

async fn SessionStore::recover_turn_acceptance(self : SessionStore, meta : SessionMeta) -> Bool {
  let path = self.acceptance_path(meta.session_id)
  let exists = try @fs.exists(@platform.to_os_path(path)) catch { _ => return false }
  if !exists { return true }
  let text = try @fs.read_text(@platform.to_os_path(path)) catch { _ => return false }
  let intent = try @json.parse(text) catch { _ => return false }
  self.apply_turn_acceptance(meta, intent, true)
}

async fn can_stage_turn_file(path : String) -> Bool {
  let temporary = @platform.to_os_path(path + ".tmp")
  let written = try {
    @fs.write_text(temporary, "")
    true
  } catch { _ => false }
  if !written { return false }
  let removed = try {
    @fs.remove(temporary, allow_missing=true)
    true
  } catch { _ => false }
  removed
}

pub async fn SessionStore::accept_turn(
  self : SessionStore,
  session_id : String,
  turn_id : String,
  receipt : (String, Json)?,
  prefix : Array[SessionEvent]?,
  rewritten_from : Int?,
) -> Bool {
  self.lock.acquire()
  defer { self.lock.release() }
  self.ensure_loaded_unlocked()
  guard self.sessions.get(session_id) is Some(meta) && !self.blocked_turns.contains(session_id) else { return false }
  guard self.history_states.get(session_id) is Some(Object(state)) &&
    state.get("receipts") is Some(Object(previous_receipts)) else { return false }
  let targets : Array[String] = [
    self.jobs_path(session_id), self.history_state_path(session_id),
    self.acceptance_path(session_id),
  ]
  if prefix is Some(_) {
    targets.push(self.events_path(session_id))
    targets.push(self.meta_path(session_id))
  }
  for path in targets {
    if !can_stage_turn_file(path) { return false }
  }
  let updated = state.copy()
  let receipts = previous_receipts.copy()
  if receipt is Some((key, value)) {
    if receipts.contains(key) { return false }
    receipts.set(key, value)
  }
  updated.set("receipts", Json::object(receipts))
  if rewritten_from is Some(seq) {
    updated.set("revision", json_int(int_field(state, "revision").unwrap_or(0) + 1))
    updated.set("rewrittenFromSeq", json_int(seq))
  }
  let entries : Array[(String, Json)] = [
    ("sessionId", Json::string(session_id)), ("turnId", Json::string(turn_id)),
    ("state", Json::object(updated)),
  ]
  if prefix is Some(events) {
    entries.push(("events", Json::string(events_file_text(session_id, events))))
  }
  let intent = make_json_object(entries)
  if !write_atomic(self.acceptance_path(session_id), intent.stringify()) { return false }
  if !self.apply_turn_acceptance(meta, intent, false) {
    self.blocked_turns.set(session_id, true)
    return false
  }
  true
}
