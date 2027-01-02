pub(all) struct SessionStore {
  root : String
  mut loaded : Bool
  mut sessions : Map[String, SessionMeta]
  mut events_cache : Map[String, Array[SessionEvent]]
  mut job_history : Map[String, Json]
  mut job_aliases : Map[String, String]
  mut next_job_seq : Int
  reservations : Map[String, Int]
  recoveries : Map[String, Json]
  drafts : Map[String, StreamDraft]
  blocked_turns : Map[String, Bool]
  pending_turns : Map[String, String]
  history_states : Map[String, Json]
  lock : @async.Mutex
}

pub fn SessionStore::new(root : String) -> SessionStore {
  {
    root: @platform.normalize_path(root),
    loaded: false,
    sessions: Map([]),
    events_cache: Map([]),
    job_history: Map([]),
    job_aliases: Map([]),
    next_job_seq: 0,
    reservations: Map([]),
    recoveries: Map([]),
    drafts: Map([]),
    blocked_turns: Map([]),
    pending_turns: Map([]),
    history_states: Map([]),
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

fn SessionStore::jobs_path(self : SessionStore, session_id : String) -> String {
  self.session_dir(session_id) + "/jobs.json"
}

fn job_snapshot_field(snapshot : Json, key : String) -> String? {
  match snapshot {
    Object(fields) =>
      match fields.get(key) {
        Some(String(value)) if !value.trim().is_empty() => Some(value)
        _ => None
      }
    _ => None
  }
}

fn job_snapshot_status(snapshot : Json) -> String? {
  job_snapshot_field(snapshot, "status")
}

fn job_snapshot_seq(snapshot : Json) -> Int {
  match snapshot {
    Object(fields) =>
      match fields.get("_seq") {
        Some(Number(value, ..)) if value >= 0.0 && value <= 9007199254740991.0 =>
          value.to_int()
        _ => 0
      }
    _ => 0
  }
}

fn job_snapshot_with_meta(
  snapshot : Json,
  seq : Int,
  job_alias : String?,
) -> Json {
  match snapshot {
    Object(fields) => {
      let stored = fields.copy()
      stored.set("_seq", json_int(seq))
      match job_alias {
        Some(value) if !value.trim().is_empty() =>
          stored.set("_alias", Json::string(value))
        _ => stored.remove("_alias")
      }
      Json::object(stored)
    }
    _ => snapshot
  }
}

fn job_snapshot_public(snapshot : Json) -> Json {
  match snapshot {
    Object(fields) => {
      let public_fields = fields.copy()
      public_fields.remove("_seq")
      public_fields.remove("_alias")
      Json::object(public_fields)
    }
    _ => snapshot
  }
}

fn job_snapshot_is_terminal(snapshot : Json) -> Bool {
  match job_snapshot_status(snapshot) {
    Some(status) =>
      status == "completed" ||
      status == "failed" ||
      status == "cancelled" ||
      status == "expired"
    None => false
  }
}

fn recovered_job_snapshot(snapshot : Json, previous_status : String) -> Json? {
  match snapshot {
    Object(fields) => {
      let recovered = fields.copy()
      if job_snapshot_field(snapshot, "kind") == Some("media") {
        recovered.set("status", Json::string("expired"))
        let error : Map[String, Json] = Map([])
        error.set("code", Json::string("media_error"))
        error.set(
          "message",
          Json::string("媒体任务在 Core 重启时已过期，未重新提交。"),
        )
        error.set("retryable", Json::boolean(false))
        error.set("status", Json::number(0.0))
        error.set("category", Json::string("expired"))
        recovered.set("error", Json::object(error))
        recovered.set(
          "recovery",
          make_json_object([
            ("code", Json::string("core_restart")),
            ("previousStatus", Json::string(previous_status)),
            (
              "reason",
              Json::string(
                "media job was active when Core stopped; provider job is not resubmitted",
              ),
            ),
          ]),
        )
      } else {
        recovered.set("status", Json::string("failed"))
        recovered.set("error", Json::string("job_recovery_failed"))
        recovered.set(
          "recovery",
          make_json_object([
            ("code", Json::string("core_restart")),
            ("previousStatus", Json::string(previous_status)),
            ("reason", Json::string("job was active when Core stopped")),
          ]),
        )
      }
      Some(Json::object(recovered))
    }
    _ => None
  }
}

async fn SessionStore::load_job_history(self : SessionStore, session_id : String) -> Unit {
  let pending_turn = self.pending_turn_id(session_id)
  let path = self.jobs_path(session_id)
  let exists = try @fs.exists(@platform.to_os_path(path)) catch { _ => false }
  if !exists {
    return
  }
  let text = try @fs.read_text(@platform.to_os_path(path)) catch { _ => return }
  let document = try @json.parse(text) catch { _ => return }
  match document {
    Object(fields) => match fields.get("jobs") {
      Some(Array(items)) => {
        let loaded_ids : Array[String] = []
        for snapshot in items {
          match (job_snapshot_field(snapshot, "jobId"), job_snapshot_field(snapshot, "sessionId")) {
            (Some(job_id), Some(owner)) if owner == session_id => {
              let existing_seq = job_snapshot_seq(snapshot)
              let seq = if existing_seq > 0 {
                if existing_seq > self.next_job_seq {
                  self.next_job_seq = existing_seq
                }
                existing_seq
              } else {
                self.next_job_seq = self.next_job_seq + 1
                self.next_job_seq
              }
              self.job_history.set(
                job_id,
                job_snapshot_with_meta(
                  snapshot,
                  seq,
                  job_snapshot_alias(snapshot),
                ),
              )
              loaded_ids.push(job_id)
            }
            _ => ()
          }
        }
        let previous_history = self.job_history.copy()
        let mut replacements = false
        for job_id in loaded_ids {
          if pending_turn == Some(job_id) { continue }
          match self.job_history.get(job_id) {
            Some(snapshot) =>
              match job_snapshot_status(snapshot) {
                Some(status) if status == "queued" ||
                  status == "running" ||
                  status == "submitted" ||
                  status == "cancel_requested" =>
                  match recovered_job_snapshot(snapshot, status) {
                    Some(recovered) => {
                      self.job_history.set(
                        job_id,
                        job_snapshot_with_meta(
                          recovered,
                          job_snapshot_seq(snapshot),
                          job_snapshot_alias(snapshot),
                        ),
                      )
                      replacements = true
                    }
                    None => ()
                  }
                _ => ()
              }
            None => ()
          }
        }
        if replacements {
          if !write_atomic(
            self.jobs_path(session_id),
            self.job_history_text(session_id),
          ) {
            self.job_history = previous_history
            self.blocked_turns.set(session_id, true)
          }
        }
      }
      _ => ()
    }
    _ => ()
  }
  self.rebuild_job_aliases_unlocked()
}

fn job_snapshot_alias(snapshot : Json) -> String? {
  job_snapshot_field(snapshot, "_alias")
}

fn SessionStore::rebuild_job_aliases_unlocked(self : SessionStore) -> Unit {
  self.job_aliases = Map([])
  for job_id, snapshot in self.job_history {
    match job_snapshot_alias(snapshot) {
      Some(job_alias) if !job_alias.trim().is_empty() => {
        let seq = job_snapshot_seq(snapshot)
        let previous_seq = match self.job_aliases.get(job_alias) {
          Some(previous_id) =>
            match self.job_history.get(previous_id) {
              Some(previous) => job_snapshot_seq(previous)
              None => -1
            }
          None => -1
        }
        if seq >= previous_seq {
          self.job_aliases.set(job_alias, job_id)
        }
      }
      _ => ()
    }
  }
}

fn SessionStore::job_history_text(self : SessionStore, session_id : String) -> String {
  let jobs : Array[Json] = []
  for _job_id, snapshot in self.job_history {
    if job_snapshot_field(snapshot, "sessionId") == Some(session_id) {
      jobs.push(snapshot)
    }
  }
  make_json_object([
    ("version", json_int(1)),
    ("jobs", Json::array(jobs)),
  ]).stringify()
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
  let disk = meta.to_json()
  if disk is Object(fields) && (meta.goal is Some(_) || !meta.run_limits.values.is_empty()) {
    fields.set("runBudget", meta.run_budget.storage_json())
  }
  if self.reservations.get(meta.session_id) is Some(bound) && disk is Object(fields) {
    fields.set("reservedThrough", json_int(bound))
  }
  write_atomic(self.meta_path(meta.session_id), disk.stringify())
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
        Some(meta) if meta.session_id == entry && is_safe_session_id(entry) => {
          self.sessions.set(meta.session_id, meta)
          if meta.run_budget.active_since is Some(_) || meta.run_budget.reserved_tokens > 0 ||
            meta.run_budget.concurrent_subagents > 0 {
            let had_reserved = meta.run_budget.reserved_tokens > 0
            let prior_complete = meta.run_budget.usage_complete
            let active_goal = meta.goal is Some(goal) && goal.status == "active"
            meta.run_budget = {
              ..meta.run_budget, active_since: None, reserved_tokens: 0, concurrent_subagents: 0,
              usage_complete: prior_complete && !had_reserved,
            }
            if active_goal {
              meta.run_budget = { ..meta.run_budget, reason: Some("runtime_interrupted"), limit: None }
              if meta.goal is Some(goal) && goal.status == "active" {
                meta.goal = Some({ ..goal, status: "paused", updated_at: @env.now() })
              }
            }
            if !self.save_meta_file(meta) {
              self.blocked_turns.set(entry, true)
              continue
            }
            repaired = true
          }
          self.load_job_history(entry)
          if self.blocked_turns.contains(entry) { continue }
          if !self.load_history_state(entry) || !self.recover_turn_acceptance(meta) {
            self.blocked_turns.set(entry, true)
            continue
          }
          if self.has_turn_decision(entry) {
            if self.pending_turn_id(entry) is Some(turn_id) {
              self.pending_turns.set(entry, turn_id)
            }
            if self.restore_history(meta) is None || !self.replay_turn_decision(meta) {
              self.blocked_turns.set(entry, true)
              meta.status = "busy"
              continue
            }
          }
          if !self.recover_cancelled_turn(meta) {
            self.blocked_turns.set(entry, true)
            continue
          }
          if meta.status == "busy" || meta.status == "running" {
            if self.restore_history(meta) is Some(events) {
              if self.recover_turn(meta, events) {
                repaired = true
              } else {
                self.blocked_turns.set(entry, true)
              }
            } else {
              self.blocked_turns.set(entry, true)
            }
          }
        }
        _ => ()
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

pub async fn SessionStore::load_meta(
  self : SessionStore,
  session_id : String,
) -> SessionMeta? {
  if !is_safe_session_id(session_id) {
    return None
  }
  self.lock.acquire()
  defer { self.lock.release() }
  match self.sessions.get(session_id) {
    Some(meta) => return Some(meta)
    None => ()
  }
  let path = self.meta_path(session_id)
  let exists = try @fs.exists(@platform.to_os_path(path)) catch { _ => false }
  if !exists {
    return None
  }
  let text = try @fs.read_text(@platform.to_os_path(path)) catch { _ => return None }
  match parse_session_meta(text) {
    Some(meta) if meta.session_id == session_id => {
      self.sessions.set(session_id, meta)
      Some(meta)
    }
    _ => None
  }
}

async fn SessionStore::record_job_snapshots_impl(
  self : SessionStore,
  updates : Array[JobSnapshotUpdate],
  keep_memory_on_failure : Bool,
) -> JobRecordOutcome {
  self.lock.acquire()
  defer { self.lock.release() }
  self.ensure_loaded_unlocked()
  if updates.is_empty() {
    return JobRecordFailed
  }
  for update in updates {
    if update.record_id.trim().is_empty() {
      return JobRecordFailed
    }
    let session_id = match job_snapshot_field(update.snapshot, "sessionId") {
      Some(value) => value
      None => return JobRecordFailed
    }
    if !self.sessions.contains(session_id) {
      return JobRecordFailed
    }
    if self.blocked_turns.contains(session_id) && job_snapshot_field(update.snapshot, "kind") == Some("turn") {
      return JobRecordFailed
    }
  }
  let previous_history = self.job_history.copy()
  let previous_aliases = self.job_aliases.copy()
  let previous_next_seq = self.next_job_seq
  let changed_sessions : Array[String] = []
  let mut recorded_any = false
  let mut skipped_terminal = false
  let mut next_seq = self.next_job_seq
  for update in updates {
    let session_id = match job_snapshot_field(update.snapshot, "sessionId") {
      Some(value) => value
      None => return JobRecordFailed
    }
    let existing = self.job_history.get(update.record_id)
    match existing {
      Some(existing_snapshot) if job_snapshot_is_terminal(existing_snapshot) => {
        skipped_terminal = true
        continue
      }
      _ => ()
    }
    let seq = match existing {
      Some(existing_snapshot) => {
        let existing_seq = job_snapshot_seq(existing_snapshot)
        if existing_seq > 0 {
          existing_seq
        } else {
          next_seq = next_seq + 1
          next_seq
        }
      }
      None => {
        next_seq = next_seq + 1
        next_seq
      }
    }
    let job_alias = match update.job_alias {
      Some(value) if !value.trim().is_empty() => Some(value)
      _ =>
        match existing {
          Some(existing_snapshot) => job_snapshot_alias(existing_snapshot)
          None => None
        }
    }
    let stored = match job_snapshot_with_meta(update.snapshot, seq, job_alias) {
      Object(fields) => {
        let copy = fields.copy()
        copy.set("jobId", Json::string(update.record_id))
        Json::object(copy)
      }
      _ => update.snapshot
    }
    self.job_history.set(update.record_id, stored)
    match job_alias {
      Some(value) if !value.trim().is_empty() =>
        self.job_aliases.set(value, update.record_id)
      _ => ()
    }
    if !changed_sessions.contains(session_id) {
      changed_sessions.push(session_id)
    }
    recorded_any = true
  }
  if !recorded_any {
    self.job_history = previous_history
    self.job_aliases = previous_aliases
    self.next_job_seq = previous_next_seq
    return if skipped_terminal {
      JobRecordAlreadyTerminal
    } else {
      JobRecordFailed
    }
  }
  self.next_job_seq = next_seq
  let written_sessions : Array[String] = []
  for session_id in changed_sessions {
    if write_atomic(self.jobs_path(session_id), self.job_history_text(session_id)) {
      written_sessions.push(session_id)
    } else if keep_memory_on_failure {
      return JobRecordFailed
    } else {
      self.job_history = previous_history
      self.job_aliases = previous_aliases
      self.next_job_seq = previous_next_seq
      for written in written_sessions {
        let _ = write_atomic(
          self.jobs_path(written),
          self.job_history_text(written),
        )
      }
      return JobRecordFailed
    }
  }
  JobRecordRecorded
}

pub async fn SessionStore::record_job_snapshot(
  self : SessionStore,
  snapshot : Json,
  job_alias : String?,
) -> JobRecordOutcome {
  let record_id = match job_snapshot_field(snapshot, "jobId") {
    Some(value) => value
    None => return JobRecordFailed
  }
  self.record_job_snapshots_impl(
    [{ record_id, job_alias, snapshot }],
    false,
  )
}

pub async fn SessionStore::record_job_snapshot_best_effort(
  self : SessionStore,
  snapshot : Json,
  job_alias : String?,
) -> JobRecordOutcome {
  let record_id = match job_snapshot_field(snapshot, "jobId") {
    Some(value) => value
    None => return JobRecordFailed
  }
  self.record_job_snapshots_impl(
    [{ record_id, job_alias, snapshot }],
    true,
  )
}

pub async fn SessionStore::record_job_snapshots(
  self : SessionStore,
  updates : Array[JobSnapshotUpdate],
) -> JobRecordOutcome {
  self.record_job_snapshots_impl(updates, false)
}

pub async fn SessionStore::remember_job_terminal(
  self : SessionStore,
  snapshot : Json,
) -> Bool {
  match self.record_job_snapshot(snapshot, None) {
    JobRecordFailed => false
    _ => true
  }
}

pub fn SessionStore::job_snapshots(
  self : SessionStore,
  session_filter : String?,
) -> Array[Json] {
  let result : Array[Json] = []
  for _job_id, snapshot in self.job_history {
    match job_snapshot_field(snapshot, "sessionId") {
      Some(session_id) =>
        match session_filter {
          Some(filter) if filter != session_id => ()
          _ => result.push(job_snapshot_public(snapshot))
        }
      None => ()
    }
  }
  result
}

pub fn SessionStore::find_job_snapshot(
  self : SessionStore,
  job_id : String,
) -> Json? {
  match self.job_history.get(job_id) {
    Some(snapshot) => Some(job_snapshot_public(snapshot))
    None =>
      match self.job_aliases.get(job_id) {
        Some(record_id) =>
          match self.job_history.get(record_id) {
            Some(snapshot) => Some(job_snapshot_public(snapshot))
            None => None
          }
        None => None
      }
  }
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
    Some(events) => self.visible_events(session_id, events)
    None => []
  }
}

fn SessionStore::visible_meta(self : SessionStore, meta : SessionMeta) -> SessionMeta {
  if !self.pending_turns.contains(meta.session_id) { return meta }
  let visible = self.events(meta.session_id)
  { ..meta, status: "busy", last_durable_seq: Some(durable_tail(visible)) }
}

fn SessionStore::visible_events(self : SessionStore, session_id : String, events : Array[SessionEvent]) -> Array[SessionEvent] {
  guard self.pending_turns.get(session_id) is Some(turn_id) else { return events }
  let visible : Array[SessionEvent] = []
  for event in events {
    if (event.method_name == "usage/updated" || event.method_name == "turn/completed") &&
      event.data is Object(fields) && string_field(fields, "turnId") == Some(turn_id) {
      continue
    }
    visible.push(event)
  }
  visible
}

pub fn SessionStore::usage(self : SessionStore, session_id : String) -> Usage {
  usage_from_events(self.events(session_id))
}

async fn read_jsonl(path : String) -> (String, Bool)? {
  let bytes = try @fs.read_binary(@platform.to_os_path(path)) catch { _ => return None }
  try {
    Some((@utf8.decode(bytes), false))
  } catch {
    _ => {
      let mut end = bytes.length()
      while end > 0 && bytes[end - 1] != b'\n' { end -= 1 }
      let prefix = try @utf8.decode(bytes[:end]) catch { _ => return None }
      Some((prefix, true))
    }
  }
}

async fn SessionStore::load_events_from_disk(
  self : SessionStore,
  session_id : String,
) -> (Array[SessionEvent], Bool)? {
  let path = self.events_path(session_id)
  guard read_jsonl(path) is Some((text, torn)) else { return None }
  let events : Array[SessionEvent] = []
  let mut repaired = false
  let mut previous_seq = 0
  for part in text.split("\n") {
    let line = part.trim_end(chars="\r").to_owned()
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
          previous_seq = event.seq
        }
      None => {
        repaired = true
        break
      }
    }
  }
  if repaired || torn {
    if !write_atomic(path, events_file_text(session_id, events)) { return None }
  } else if !text.is_empty() && !text.has_suffix("\n") {
    if !write_atomic(path, text + "\n") { return None }
  }
  Some((events, repaired || torn))
}

fn durable_tail(events : Array[SessionEvent]) -> Int {
  if events.is_empty() { 0 } else { events[events.length() - 1].seq }
}

async fn SessionStore::restore_history(
  self : SessionStore,
  meta : SessionMeta,
) -> Array[SessionEvent]? {
  let session_id = meta.session_id
  if self.events_cache.get(session_id) is Some(events) {
    return Some(events)
  }
  guard self.load_events_from_disk(session_id) is Some((events, repaired)) else { return None }
  let tail = durable_tail(events)
  let truncated = repaired || meta.last_durable_seq.unwrap_or(0) > tail
  if truncated || meta.last_durable_seq.unwrap_or(tail) != tail || meta.last_seq < tail {
    meta.last_durable_seq = Some(tail)
    if meta.last_seq < tail { meta.last_seq = tail }
    self.recoveries.set(session_id, make_json_object([("historyTruncated", Json::boolean(truncated))]))
    let _ = self.save_meta_file(meta)
    self.save_index()
  } else {
    meta.last_durable_seq = Some(tail)
  }
  self.events_cache.set(session_id, events)
  Some(events)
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
        Some(value) if value.session_id == session_id => {
          self.sessions.set(session_id, value)
          value
        }
        _ => return None
      }
    }
  }
  guard self.restore_history(meta) is Some(events) else { return None }
  let recovery = self.recoveries.get(session_id)
  let visible = self.visible_events(session_id, events)
  Some({
    meta: self.visible_meta(meta), events: visible, recovery,
    status: if recovery is Some(_) { "repaired" } else { "ok" },
    last_seq: meta.last_seq,
    last_durable_seq: durable_tail(visible),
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
  self.history_states.set(meta.session_id, empty_history_state())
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

async fn write_atomic(path : String, text : String) -> Bool {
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
  let meta = match self.sessions.get(session_id) {
    Some(value) => value
    None => return false
  }
  let path = self.events_path(session_id)
  let previous_events = match self.restore_history(meta) {
    Some(value) => value
    None => return false
  }
  let previous_text = events_file_text(session_id, previous_events)
  let text = events_file_text(session_id, events)
  if !write_atomic(path, text) {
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
  let previous_last_seq = meta.last_seq
  let previous_last_durable = meta.last_durable_seq
  let previous_updated_at = meta.updated_at
  let previous_reservation = self.reservations.get(session_id)
  let tail = durable_tail(stored)
  meta.last_durable_seq = Some(tail)
  if meta.last_seq < tail { meta.last_seq = tail }
  meta.updated_at = @env.now()
  self.reservations.remove(session_id)
  if !self.save_meta_file(meta) {
    meta.last_seq = previous_last_seq
    meta.last_durable_seq = previous_last_durable
    meta.updated_at = previous_updated_at
    match previous_reservation {
      Some(bound) => self.reservations.set(session_id, bound)
      None => ()
    }
    let _ = write_atomic(path, previous_text)
    return false
  }
  self.events_cache.set(session_id, stored)
  self.recoveries.remove(session_id)
  self.clear_draft(session_id)
  self.save_index()
  true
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
  if !write_atomic(path, events_file_text(new_meta.session_id, source_events)) {
    return false
  }
  new_meta.last_seq = durable_tail(source_events)
  new_meta.last_durable_seq = Some(new_meta.last_seq)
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
  self.history_states.set(new_meta.session_id, empty_history_state())
  self.events_cache.set(new_meta.session_id, stored)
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
  guard self.sessions.get(session_id) is Some(meta) else { return None }
  guard self.restore_history(meta) is Some(events) else { return None }
  if is_transient_event(method_name) {
    return self.append_transient(meta, method_name, data)
  }
  self.append_durable(meta, events, method_name, data, snapshot_session)
}

async fn SessionStore::append_transient(
  self : SessionStore,
  meta : SessionMeta,
  method_name : String,
  data : Json,
) -> SessionEvent? {
  let session_id = meta.session_id
  let seq = meta.last_seq + 1
  if seq > self.reservations.get(session_id).unwrap_or(0) {
    self.reservations.set(session_id, seq + 127)
    if !self.save_meta_file(meta) {
      self.reservations.remove(session_id)
      return None
    }
  }
  let ts = @env.now()
  meta.last_seq = seq
  meta.updated_at = ts
  let event : SessionEvent = { seq, ts, session_id, method_name, data }
  if method_name == "message/delta" { self.record_delta(event) }
  Some(event)
}

async fn SessionStore::append_durable(
  self : SessionStore,
  meta : SessionMeta,
  events : Array[SessionEvent],
  method_name : String,
  data : Json,
  snapshot_session : Bool,
) -> SessionEvent? {
  let session_id = meta.session_id
  let seq = meta.last_seq + 1
  let ts = @env.now()
  let event_data = if snapshot_session {
    let snapshot = { ..meta, last_seq: seq, last_durable_seq: Some(seq), updated_at: ts }
    make_json_object([("session", snapshot.to_json())])
  } else if method_name == "turn/completed" {
    self.with_partial_message(session_id, data)
  } else {
    data
  }
  let event : SessionEvent = {
    seq, ts, session_id, method_name, data: event_data,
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
  if !appended { return None }
  meta.last_seq = seq
  meta.last_durable_seq = Some(seq)
  meta.updated_at = ts
  self.reservations.remove(session_id)
  events.push(event)
  if method_name == "turn/started" { self.recoveries.remove(session_id) }
  if method_name == "turn/completed" || method_name == "message/completed" || method_name == "turn/started" {
    self.clear_draft(session_id)
  }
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
      collected.push(self.visible_meta(meta))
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
  self.blocked_turns.remove(session_id)
  self.pending_turns.remove(session_id)
  self.history_states.remove(session_id)
  self.events_cache.remove(session_id)
  let job_ids : Array[String] = []
  for job_id, snapshot in self.job_history {
    if job_snapshot_field(snapshot, "sessionId") == Some(session_id) {
      job_ids.push(job_id)
    }
  }
  for job_id in job_ids {
    self.job_history.remove(job_id)
  }
  self.rebuild_job_aliases_unlocked()
  self.reservations.remove(session_id)
  self.recoveries.remove(session_id)
  self.drafts.remove(session_id)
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
        if event.method_name == "usage/updated" ||
          event.method_name == "summary" {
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

pub fn SessionStore::latest_prompt_plan(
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
              match map.get("promptPlan") {
                Some(Object(_) as prompt_plan) => return Some(prompt_plan)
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
