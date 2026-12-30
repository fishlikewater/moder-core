fn job_json(
  job_id : String,
  session_id : String,
  kind : String,
  status : String,
) -> Json {
  make_object([
    ("jobId", Json::string(job_id)),
    ("sessionId", Json::string(session_id)),
    ("kind", Json::string(kind)),
    ("status", Json::string(status)),
  ])
}

fn job_filter_session(params : Map[String, Json]) -> String? {
  match params.get("sessionId") {
    Some(String(value)) if !value.trim().is_empty() => Some(value)
    _ => None
  }
}

fn job_json_is_terminal(snapshot : Json) -> Bool {
  match snapshot {
    Object(fields) =>
      match fields.get("status") {
        Some(String(status)) =>
          status == "completed" ||
          status == "failed" ||
          status == "cancelled" ||
          status == "expired"
        _ => false
      }
    _ => false
  }
}

fn Server::job_snapshot_preferring_terminal(
  self : Server,
  job_id : String,
  fallback : Json,
) -> Json {
  match self.store.find_job_snapshot(job_id) {
    Some(snapshot) if job_json_is_terminal(snapshot) => snapshot
    _ => fallback
  }
}

fn job_matches_session(session_id : String, filter : String?) -> Bool {
  match filter {
    Some(value) => value == session_id
    None => true
  }
}

fn Server::job_snapshots(self : Server, session_filter : String?) -> Array[Json] {
  let result : Array[Json] = []
  let seen : Map[String, Bool] = Map([])
  for map_key, job in self.background_jobs {
    let job_id = self.background_record_id(map_key, job)
    if job_matches_session(job.session_id, session_filter) && !seen.contains(job_id) {
      result.push(self.job_snapshot_preferring_terminal(
        job_id,
        job_json(job_id, job.session_id, "background:" + job.kind, job.status),
      ))
      seen.set(job_id, true)
    }
  }
  for id, state in self.media_jobs {
    if job_matches_session(state.session_id, session_filter) && !seen.contains(id) {
      result.push(self.job_snapshot_preferring_terminal(
        id,
        state.snapshot(),
      ))
      seen.set(id, true)
    }
  }
  for session_id, active in self.active_turns {
    if job_matches_session(session_id, session_filter) && !seen.contains(active.turn_id) {
      result.push(self.job_snapshot_preferring_terminal(
        active.turn_id,
        job_json(active.turn_id, session_id, "turn", "running"),
      ))
      seen.set(active.turn_id, true)
    }
  }
  for session_id, compact in self.active_compacts {
    if job_matches_session(session_id, session_filter) && !seen.contains(compact.job_id) {
      result.push(self.job_snapshot_preferring_terminal(
        compact.job_id,
        job_json(compact.job_id, session_id, "compact", "running"),
      ))
      seen.set(compact.job_id, true)
    }
  }
  for snapshot in self.store.job_snapshots(session_filter) {
    match job_snapshot_id(snapshot) {
      Some(job_id) if !seen.contains(job_id) => {
        result.push(snapshot)
        seen.set(job_id, true)
      }
      _ => ()
    }
  }
  result
}

fn job_snapshot_id(snapshot : Json) -> String? {
  match snapshot {
    Object(fields) =>
      match fields.get("jobId") {
        Some(String(value)) if !value.trim().is_empty() => Some(value)
        _ => None
      }
    _ => None
  }
}

fn Server::job_with_persistence_status(self : Server, snapshot : Json) -> Json {
  guard snapshot is Object(fields) &&
    fields.get("sessionId") is Some(String(session_id)) &&
    fields.get("kind") == Some(Json::string("turn")) &&
    self.store.turn_commit_blocked(session_id) else { return snapshot }
  let result = fields.copy()
  if fields.get("status") != Some(Json::string("cancelled")) {
    result.set("status", Json::string("running"))
    result.remove("error")
  }
  result.set("persistenceError", make_object([
    ("code", Json::string("persistence_failed")),
    ("message", Json::string("回合终态尚未持久化，会话暂不可调度。")),
    ("retryable", Json::boolean(true)),
  ]))
  Json::object(result)
}

fn Server::find_job_snapshot(self : Server, job_id : String) -> Json? {
  match self.store.find_job_snapshot(job_id) {
    Some(snapshot) if job_json_is_terminal(snapshot) => return Some(snapshot)
    _ => ()
  }
  match self.background_map_key_for_id(job_id) {
    Some(map_key) =>
      match self.background_jobs.get(map_key) {
        Some(job) =>
          return Some(
            job_json(
              self.background_record_id(map_key, job),
              job.session_id,
              "background:" + job.kind,
              job.status,
            ),
          )
        None => ()
      }
    None => ()
  }
  match self.media_jobs.get(job_id) {
    Some(state) =>
      return Some(self.job_snapshot_preferring_terminal(job_id, state.snapshot()))
    None => ()
  }
  for session_id, active in self.active_turns {
    if active.turn_id == job_id {
      return Some(job_json(job_id, session_id, "turn", "running"))
    }
  }
  for session_id, compact in self.active_compacts {
    if compact.job_id == job_id || compact.request_key == job_id {
      return Some(job_json(compact.job_id, session_id, "compact", "running"))
    }
  }
  match self.store.find_job_snapshot(job_id) {
    Some(snapshot) => return Some(snapshot)
    None => ()
  }
  None
}

async fn Server::handle_job_api(
  self : Server,
  id : Json,
  method_name : String,
  params : Map[String, Json],
) -> Json? {
  self.store.ensure_loaded()
  if method_name == "job/list" {
    let jobs = self.job_snapshots(job_filter_session(params)).map(snapshot => self.job_with_persistence_status(snapshot))
    return Some(success_response(id, make_object([
      ("jobs", Json::array(jobs)),
    ])))
  }
  let job_id = match params.get("jobId") {
    Some(String(value)) if !value.trim().is_empty() => value.trim().to_owned()
    _ => return Some(invalid_params_response(
      id,
      "jobId",
      "expected non-empty string",
      "invalid_params: jobId must be a non-empty string",
    ))
  }
  if method_name == "job/status" {
    let response = match self.find_job_snapshot(job_id) {
      Some(snapshot) => success_response(id, self.job_with_persistence_status(snapshot))
      None => error_response(
        id,
        err_job_not_found,
        "job_not_found: " + job_id,
        make_object([]),
      )
    }
    return Some(response)
  }
  if method_name == "job/cancel" {
    let reason = match params.get("reason") {
      Some(String(value)) if !value.trim().is_empty() => value.trim().to_owned()
      _ => "cancelled_by_client"
    }
    let mut cancelled = false
    let mut persist_failed = false
    match self.cancel_media_job_persisted(job_id, reason) {
      JobCancelled => cancelled = true
      JobCancelPersistFailed => persist_failed = true
      JobCancelAlreadyTerminal => ()
      JobCancelNotFound => ()
    }
    if !cancelled && !persist_failed {
      match self.cancel_background_job_with_notify(job_id, reason, true) {
        JobCancelled => cancelled = true
        JobCancelPersistFailed => persist_failed = true
        JobCancelAlreadyTerminal => ()
        JobCancelNotFound => ()
      }
    }
    if !cancelled && !persist_failed {
      for session_id, active in self.active_turns {
        if active.turn_id == job_id {
          match self.cancel_active_turn(session_id, active.turn_id, reason) {
            JobCancelled => cancelled = true
            JobCancelPersistFailed => persist_failed = true
            _ => ()
          }
        }
      }
    }
    if !cancelled && !persist_failed {
      for session_id, compact in self.active_compacts {
        if compact.job_id == job_id || compact.request_key == job_id {
          match self.record_job_terminal(
            compact.job_id,
            Some(compact.request_key),
            session_id,
            "compact",
            "cancelled",
            Some(reason),
          ) {
            @session.JobRecordRecorded => {
              compact.cancelled = true
              cancelled = true
            }
            @session.JobRecordFailed => persist_failed = true
            _ => ()
          }
        }
      }
    }
    if persist_failed {
      return Some(error_response(
        id,
        err_internal_error,
        "internal_error: failed to persist job cancellation",
        make_object([
          ("component", Json::string("job")),
          ("jobId", Json::string(job_id)),
        ]),
      ))
    }
    return Some(success_response(id, make_object([
      ("jobId", Json::string(job_id)),
      ("cancelled", Json::boolean(cancelled)),
    ])))
  }
  None
}
