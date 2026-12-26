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

fn job_matches_session(session_id : String, filter : String?) -> Bool {
  match filter {
    Some(value) => value == session_id
    None => true
  }
}

fn Server::job_snapshots(self : Server, session_filter : String?) -> Array[Json] {
  let result : Array[Json] = []
  for id, job in self.background_jobs {
    if job_matches_session(job.session_id, session_filter) {
      result.push(job_json(id, job.session_id, "background:" + job.kind, job.status))
    }
  }
  for id, state in self.media_jobs {
    if job_matches_session(state.session_id, session_filter) {
      result.push(job_json(id, state.session_id, "media", state.status))
    }
  }
  for session_id, active in self.active_turns {
    if job_matches_session(session_id, session_filter) {
      result.push(job_json(active.turn_id, session_id, "turn", "running"))
    }
  }
  for session_id, compact in self.active_compacts {
    if job_matches_session(session_id, session_filter) {
      result.push(job_json(compact.request_key, session_id, "compact", "running"))
    }
  }
  for _id, snapshot in self.job_history {
    match snapshot {
      Object(map) => {
        let session_id = match map.get("sessionId") { Some(String(value)) => value; _ => "" }
        if job_matches_session(session_id, session_filter) {
          result.push(snapshot)
        }
      }
      _ => ()
    }
  }
  result
}

fn Server::find_job_snapshot(self : Server, job_id : String) -> Json? {
  match self.background_jobs.get(job_id) {
    Some(job) => return Some(job_json(job.id, job.session_id, "background:" + job.kind, job.status))
    None => ()
  }
  match self.media_jobs.get(job_id) {
    Some(state) => return Some(job_json(state.job_id, state.session_id, "media", state.status))
    None => ()
  }
  for session_id, active in self.active_turns {
    if active.turn_id == job_id {
      return Some(job_json(job_id, session_id, "turn", "running"))
    }
  }
  for session_id, compact in self.active_compacts {
    if compact.request_key == job_id {
      return Some(job_json(job_id, session_id, "compact", "running"))
    }
  }
  match self.job_history.get(job_id) {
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
  if method_name == "job/list" {
    let jobs = self.job_snapshots(job_filter_session(params))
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
      Some(snapshot) => success_response(id, snapshot)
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
    let mut cancelled = self.cancel_media_job(job_id, reason)
    if !cancelled {
      cancelled = self.cancel_background_job(job_id, reason)
    }
    if !cancelled {
      for session_id, active in self.active_turns {
        if active.turn_id == job_id {
          active.cancelled = true
          self.cancel_reverse_for_turn(session_id, active.turn_id, reason)
          self.cancel_background_jobs_for_parent_turn(
            session_id,
            active.turn_id,
            reason,
          )
          cancelled = true
        }
      }
    }
    if !cancelled {
      for _session_id, compact in self.active_compacts {
        if compact.request_key == job_id {
          compact.cancelled = true
          cancelled = true
        }
      }
    }
    return Some(success_response(id, make_object([
      ("jobId", Json::string(job_id)),
      ("cancelled", Json::boolean(cancelled)),
    ])))
  }
  None
}
