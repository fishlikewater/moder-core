pub struct StreamDraft {
  turn_id : String
  text : StringBuilder
  mut pending : StringBuilder
  mut pending_length : Int
  mut checkpoint_at : UInt64
}

fn SessionStore::draft_path(self : SessionStore, session_id : String) -> String {
  self.session_dir(session_id) + "/partial.jsonl"
}

async fn SessionStore::clear_draft(self : SessionStore, session_id : String) -> Unit {
  if self.drafts.contains(session_id) {
    self.drafts.remove(session_id)
    let _ = try @fs.remove(@platform.to_os_path(self.draft_path(session_id)), allow_missing=true) catch { _ => () }
  }
}

async fn SessionStore::record_delta(self : SessionStore, event : SessionEvent) -> Unit {
  guard event.data is Object(fields) else { return }
  if string_field(fields, "channel").unwrap_or("text") != "text" { return }
  guard string_field(fields, "turnId") is Some(turn_id) else { return }
  guard string_field(fields, "delta") is Some(text) && !text.is_empty() else { return }
  let draft = match self.drafts.get(event.session_id) {
    Some(existing) if existing.turn_id == turn_id => existing
    _ => {
      let fresh : StreamDraft = {
        turn_id, text: StringBuilder(), pending: StringBuilder(), pending_length: 0, checkpoint_at: 0,
      }
      self.drafts.set(event.session_id, fresh)
      fresh
    }
  }
  draft.text.write_string(text)
  draft.pending.write_string(text)
  draft.pending_length += text.length()
  if draft.checkpoint_at != 0 && draft.pending_length < 4096 && event.ts < draft.checkpoint_at + 2000 {
    return
  }
  let line = make_json_object([
    ("turnId", Json::string(turn_id)), ("seq", json_int(event.seq)),
    ("text", Json::string(draft.pending.to_string())),
  ]).stringify() + "\n"
  let path = self.draft_path(event.session_id)
  let saved = if draft.checkpoint_at == 0 {
    write_atomic(path, line)
  } else {
    try {
      @fs.write_text(@platform.to_os_path(path), line, append=true)
      true
    } catch {
      _ => false
    }
  }
  if saved {
    draft.checkpoint_at = event.ts
    draft.pending = StringBuilder()
    draft.pending_length = 0
  }
}

fn partial_message(status : String, text : String) -> Json {
  make_json_object([("status", Json::string(status)), ("text", Json::string(text))])
}

fn SessionStore::with_partial_message(
  self : SessionStore,
  session_id : String,
  data : Json,
) -> Json {
  guard self.drafts.get(session_id) is Some(draft) && data is Object(fields) else { return data }
  if string_field(fields, "turnId") != Some(draft.turn_id) { return data }
  let status = match string_field(fields, "stopReason") {
    Some("error") => "failed"
    Some("cancelled") => "cancelled"
    _ => return data
  }
  let result = fields.copy()
  result.set("partialMessage", partial_message(status, draft.text.to_string()))
  if fields.get("completionDetails") is Some(Object(details)) {
    let updated = details.copy()
    updated.set("partial", Json::boolean(true))
    result.set("completionDetails", Json::object(updated))
  }
  Json::object(result)
}

fn open_turn(events : Array[SessionEvent]) -> (String, Int)? {
  let mut boundary = 0
  let mut index = events.length()
  while index > 0 {
    index -= 1
    let event = events[index]
    match event.method_name {
      "turn/completed" => return None
      "message/completed" => if boundary == 0 { boundary = event.seq }
      "turn/started" => {
        guard event.data is Object(data) && string_field(data, "turnId") is Some(turn_id) else { return None }
        return Some((turn_id, if boundary == 0 { event.seq } else { boundary }))
      }
      _ => ()
    }
  }
  None
}

async fn read_checkpoint(path : String, turn_id : String, boundary : Int, high : Int) -> String {
  guard read_jsonl(path) is Some((content, _)) else { return "" }
  let text = StringBuilder()
  let mut previous = boundary
  for line in content.split("\n") {
    let doc = try @json.parse(line.to_owned()) catch { _ => break }
    guard doc is Object(fields) && string_field(fields, "turnId") == Some(turn_id) else { break }
    guard int_field(fields, "seq") is Some(seq) && seq > previous && seq <= high else { break }
    guard string_field(fields, "text") is Some(chunk) else { break }
    text.write_string(chunk)
    previous = seq
  }
  text.to_string()
}

async fn SessionStore::recover_turn(
  self : SessionStore,
  meta : SessionMeta,
  events : Array[SessionEvent],
) -> Bool {
  let session_id = meta.session_id
  let path = self.draft_path(session_id)
  if open_turn(events) is Some((turn_id, boundary)) {
    let text = read_checkpoint(path, turn_id, boundary, meta.last_seq)
    let cancelled = match self.job_history.get(turn_id) {
      Some(snapshot) => job_snapshot_status(snapshot) == Some("cancelled")
      None => false
    }
    let entries : Array[(String, Json)] = [
      ("turnId", Json::string(turn_id)),
      ("stopReason", Json::string(if cancelled { "cancelled" } else { "error" })),
    ]
    if !cancelled {
      entries.push(("error", make_json_object([
        ("code", Json::string("turn_interrupted")),
        ("message", Json::string("上次运行意外中断，回合未完成，请重新发起请求。")),
        ("retryable", Json::boolean(false)),
      ])))
    }
    if !text.is_empty() {
      entries.push(("partialMessage", partial_message(if cancelled { "cancelled" } else { "interrupted" }, text)))
    }
    let data = make_json_object(entries)
    if self.append_durable(meta, events, "turn/completed", data, false) is None { return false }
    let recovery = match self.recoveries.get(session_id) {
      Some(Object(fields)) => fields
      _ => Map([("historyTruncated", Json::boolean(false))])
    }
    recovery.set("interruptedTurnId", Json::string(turn_id))
    recovery.set("partialMessageAvailable", Json::boolean(!text.is_empty()))
    self.recoveries.set(session_id, Json::object(recovery))
  }
  let _ = try @fs.remove(@platform.to_os_path(path), allow_missing=true) catch { _ => () }
  let previous_status = meta.status
  meta.status = "idle"
  if self.save_meta_file(meta) { return true }
  meta.status = previous_status
  false
}
