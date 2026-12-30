async fn Server::append_handler_event(
  self : Server,
  session_id : String,
  generation : UInt64,
  method_name : String,
  data : Json,
) -> Unit {
  if !self.is_generation_current(session_id, generation) {
    return
  }
  match self.store.append_event(session_id, method_name, data) {
    Some(event) => self.queue_pending_notification(event)
    None => ()
  }
}

priv struct BackgroundCancelTarget {
  map_key : String
  job : @subagent.BackgroundJob
  record_id : String
  actor_turn_id : String?
  notify : Bool
}

fn Server::background_record_id(
  self : Server,
  map_key : String,
  job : @subagent.BackgroundJob,
) -> String {
  match self.background_record_ids.get(map_key) {
    Some(value) => value
    None => job.id
  }
}

fn Server::background_map_key_for_id(self : Server, id : String) -> String? {
  if self.background_jobs.contains(id) {
    return Some(id)
  }
  for map_key, job in self.background_jobs {
    if self.background_record_id(map_key, job) == id || job.id == id {
      return Some(map_key)
    }
  }
  None
}

fn Server::background_cancel_target(
  self : Server,
  map_key : String,
  job : @subagent.BackgroundJob,
  notify : Bool,
) -> BackgroundCancelTarget {
  let mut actor_turn_id : String? = None
  if job.kind == "subagent" && !job.actor_session_id.is_empty() {
    match self.active_turns.get(job.actor_session_id) {
      Some(active) =>
        if active.turn_id == job.actor_turn_id || job.actor_turn_id.is_empty() {
          actor_turn_id = Some(active.turn_id)
        }
      None => ()
    }
  }
  {
    map_key,
    job,
    record_id: self.background_record_id(map_key, job),
    actor_turn_id,
    notify,
  }
}

fn background_push_update(
  updates : Array[@session.JobSnapshotUpdate],
  update : @session.JobSnapshotUpdate,
) -> Unit {
  for existing in updates {
    if existing.record_id == update.record_id {
      return
    }
  }
  updates.push(update)
}

fn background_cancel_updates(
  targets : Array[BackgroundCancelTarget],
  reason : String,
  extra : Array[@session.JobSnapshotUpdate],
) -> Array[@session.JobSnapshotUpdate] {
  let updates : Array[@session.JobSnapshotUpdate] = []
  for update in extra {
    background_push_update(updates, update)
  }
  for target in targets {
    match target.actor_turn_id {
      Some(turn_id) =>
        background_push_update(updates, {
          record_id: turn_id,
          job_alias: None,
          snapshot: job_terminal_snapshot(
            turn_id,
            target.job.actor_session_id,
            "turn",
            "cancelled",
            Some(reason),
          ),
        })
      None => ()
    }
    background_push_update(updates, {
      record_id: target.record_id,
      job_alias:
        if target.record_id != target.job.id {
          Some(target.job.id)
        } else {
          None
        },
      snapshot: job_terminal_snapshot(
        target.record_id,
        target.job.session_id,
        "background:" + target.job.kind,
        "cancelled",
        Some(reason),
      ),
    })
  }
  updates
}

async fn Server::apply_background_cancel_targets(
  self : Server,
  targets : Array[BackgroundCancelTarget],
  reason : String,
) -> Unit {
  for target in targets {
    let still_current = match self.background_jobs.get(target.map_key) {
      Some(job) =>
        job.id == target.job.id &&
        self.background_record_id(target.map_key, job) == target.record_id
      None => false
    }
    if still_current {
      let _ = self.background_jobs.remove(target.map_key)
    }
    self.background_record_ids.remove(target.map_key)
    let mut cleanup_error_text = ""
    if still_current && target.job.kind == "bash" {
      match @platform.terminate_process_tree_checked(
        target.job.pid,
        target.job.sandbox_handle,
      ) {
        Some(message) => cleanup_error_text = message
        None => ()
      }
    }
    match target.actor_turn_id {
      Some(turn_id) =>
        match self.active_turns.get(target.job.actor_session_id) {
          Some(active) =>
            if active.turn_id == turn_id {
              active.cancelled = true
              self.cancel_reverse_for_turn(
                target.job.actor_session_id,
                turn_id,
                reason,
              )
            }
          None => ()
        }
      None => ()
    }
    if target.notify {
      self.append_handler_event(
        target.job.session_id,
        target.job.generation,
        "background/updated",
        @subagent.background_event_data(
          target.job,
          "cancelled",
          error=cleanup_error_text,
        ),
      )
    }
  }
}

pub async fn Server::start_background_shell(
  self : Server,
  session_id : String,
  generation : UInt64,
  turn_id : String,
  command : String,
  timeout_ms? : Int = 120000,
) -> (String?, String?) {
  if command.trim().is_empty() {
    return (None, Some("command must not be empty"))
  }
  if !self.is_generation_current(session_id, generation) {
    return (None, Some("session is no longer active"))
  }
  let job_id = self.next_id("bg")
  let artifacts_dir = @platform.path_join(
    self.session_directory(session_id),
    "artifacts",
  )
  match @subagent.start_bash_job(
    self.workspace_root_path(),
    artifacts_dir,
    job_id,
    command,
    session_id,
    generation,
    turn_id,
    self.execution_policy(),
    timeout_ms=timeout_ms,
  ) {
    (Some(job), None) => {
      match self.record_job_terminal(
        job.id,
        None,
        job.session_id,
        "background:" + job.kind,
        "running",
        None,
      ) {
        @session.JobRecordRecorded => {
          self.background_jobs.set(job.id, job)
          self.background_record_ids.set(job.id, job.id)
          self.emit_event(
            session_id,
            generation,
            "background/updated",
            @subagent.background_event_data(job, "running"),
          )
          let _ = self.run_lifecycle_hook(
            session_id,
            generation,
            "BackgroundStart",
            Some(turn_id),
            None,
            None,
            fn() { false },
          )
          (
            Some(
              "background job started: " +
              job.id +
              " (artifact: " +
              job.artifact_path +
              ")",
            ),
            None,
          )
        }
        _ => {
          if job.kind == "bash" {
            @platform.terminate_process_tree(job.pid, job.sandbox_handle)
          }
          (None, Some("failed to persist background job"))
        }
      }
    }
    (None, Some(message)) => (None, Some(message))
    _ => (None, Some("failed to start background shell"))
  }
}

async fn Server::finish_background_job(
  self : Server,
  map_key : String,
  job : @subagent.BackgroundJob,
  record_id : String,
  status : String,
  error : String?,
  truncated : Bool,
) -> Unit {
  let _ = self.background_jobs.remove(map_key)
  self.background_record_ids.remove(map_key)
  let _ = self.record_job_terminal_best_effort(
    record_id,
    if record_id != job.id { Some(job.id) } else { None },
    job.session_id,
    "background:" + job.kind,
    status,
    error,
  )
  let error_text = match error {
    Some(message) => message
    None => ""
  }
  self.emit_event(
    job.session_id,
    job.generation,
    "background/updated",
    @subagent.background_event_data(
      job,
      status,
      error=error_text,
      truncated=truncated,
    ),
  )
  let _ = self.run_lifecycle_hook(
    job.session_id,
    job.generation,
    "BackgroundEnd",
    Some(job.parent_turn_id),
    error,
    None,
    fn() { false },
  )
}

pub async fn Server::poll_background_jobs(self : Server) -> Unit {
  let jobs : Array[(String, @subagent.BackgroundJob)] = []
  for map_key, job in self.background_jobs {
    if job.kind == "bash" {
      jobs.push((map_key, job))
    }
  }
  for entry in jobs {
    let map_key = entry.0
    if self.background_jobs.contains(map_key) {
      let current = match self.background_jobs.get(map_key) {
        Some(value) => value
        None => continue
      }
      if current.kind != "bash" || current.status != "running" {
        continue
      }
      let record_id = self.background_record_id(map_key, current)
      if current.sandbox_handle <= 0 && current.max_duration_ms > 0 &&
        @env.now() - current.started_at >= current.max_duration_ms.to_uint64() {
        let cleanup = @platform.terminate_process_tree_checked(
          current.pid,
          current.sandbox_handle,
        )
        let mut failure = "timeout: background job exceeded " +
          current.max_duration_ms.to_string() +
          "ms"
        match cleanup {
          Some(message) => failure = failure + "; " + message
          None => ()
        }
        self.finish_background_job(
          map_key,
          current,
          record_id,
          "failed",
          Some(failure),
          false,
        )
        continue
      }
      if current.sandbox_handle <= 0 && current.max_output_bytes > 0 &&
        @platform.file_exceeds_limit(
          current.artifact_path,
          current.max_output_bytes,
        ) {
        let cleanup = @platform.terminate_process_tree_checked(
          current.pid,
          current.sandbox_handle,
        )
        let _ = @platform.truncate_file_to_limit(
          current.artifact_path,
          current.max_output_bytes,
        )
        let mut failure = "output_limit: background output exceeded " +
          current.max_output_bytes.to_string() +
          " bytes"
        match cleanup {
          Some(message) => failure = failure + "; " + message
          None => ()
        }
        self.finish_background_job(
          map_key,
          current,
          record_id,
          "failed",
          Some(failure),
          true,
        )
        continue
      }
      let exit = @subagent.job_exit(current)
      match exit.code {
        Some(code) => {
          let mut status = "completed"
          let mut failure : String? = None
          let mut truncated = false
          match exit.cleanup_error {
            Some(message) => {
              status = "failed"
              failure = Some(message)
            }
            None => ()
          }
          if status != "failed" && exit.timed_out {
            status = "failed"
            failure = Some(
              "timeout: background job exceeded " +
              current.max_duration_ms.to_string() +
              "ms",
            )
          }
          if status != "failed" && exit.output_truncated {
            status = "failed"
            failure = Some(
              "output_limit: background output exceeded " +
              current.max_output_bytes.to_string() +
              " bytes",
            )
            truncated = true
          }
          if status != "failed" && current.max_output_bytes > 0 &&
            current.sandbox_handle <= 0 &&
            @platform.file_exceeds_limit(
              current.artifact_path,
              current.max_output_bytes,
            ) {
            let _ = @platform.truncate_file_to_limit(
              current.artifact_path,
              current.max_output_bytes,
            )
            status = "failed"
            failure = Some(
              "output_limit: background output exceeded " +
              current.max_output_bytes.to_string() +
              " bytes",
            )
            truncated = true
          }
          if status != "failed" && code != 0 {
            status = "failed"
            failure = Some(
              "exit_nonzero: background job exited with code " +
              code.to_string(),
            )
          }
          self.finish_background_job(
            map_key,
            current,
            record_id,
            status,
            failure,
            truncated,
          )
        }
        None => ()
      }
    }
  }
}

async fn Server::cancel_background_job_with_notify(
  self : Server,
  id : String,
  reason : String,
  notify : Bool,
) -> JobCancelOutcome {
  let map_key = match self.background_map_key_for_id(id) {
    Some(value) => value
    None => return JobCancelNotFound
  }
  let job = match self.background_jobs.get(map_key) {
    Some(value) => value
    None => return JobCancelNotFound
  }
  let target = self.background_cancel_target(map_key, job, notify)
  let updates = background_cancel_updates([target], reason, [])
  match self.store.record_job_snapshots(updates) {
    @session.JobRecordRecorded => {
      self.apply_background_cancel_targets([target], reason)
      JobCancelled
    }
    @session.JobRecordAlreadyTerminal => JobCancelAlreadyTerminal
    @session.JobRecordFailed => JobCancelPersistFailed
  }
}

pub async fn Server::cancel_background_job(
  self : Server,
  id : String,
  reason : String,
) -> Bool {
  match self.cancel_background_job_with_notify(id, reason, true) {
    JobCancelled => true
    _ => false
  }
}

pub async fn Server::cancel_background_jobs_for_parent_turn(
  self : Server,
  session_id : String,
  turn_id : String,
  reason : String,
) -> Bool {
  match self.cancel_background_jobs_for_parent_turn_with_updates(
    session_id,
    turn_id,
    reason,
    [],
  ) {
    JobCancelPersistFailed => false
    _ => true
  }
}

async fn Server::cancel_background_jobs_for_parent_turn_with_updates(
  self : Server,
  session_id : String,
  turn_id : String,
  reason : String,
  extra : Array[@session.JobSnapshotUpdate],
) -> JobCancelOutcome {
  let targets : Array[BackgroundCancelTarget] = []
  for map_key, job in self.background_jobs {
    if (job.session_id == session_id && job.parent_turn_id == turn_id) ||
      (job.kind == "subagent" &&
      job.actor_session_id == session_id &&
      job.actor_turn_id == turn_id) {
      targets.push(self.background_cancel_target(map_key, job, true))
    }
  }
  if targets.is_empty() && extra.is_empty() {
    return JobCancelNotFound
  }
  let updates = background_cancel_updates(targets, reason, extra)
  match self.store.record_job_snapshots(updates) {
    @session.JobRecordRecorded => {
      self.apply_background_cancel_targets(targets, reason)
      JobCancelled
    }
    @session.JobRecordAlreadyTerminal => JobCancelAlreadyTerminal
    @session.JobRecordFailed => JobCancelPersistFailed
  }
}

async fn Server::cancel_active_turn(
  self : Server,
  session_id : String,
  turn_id : String,
  reason : String,
) -> JobCancelOutcome {
  match self.active_turns.get(session_id) {
    Some(active) =>
      if active.turn_id != turn_id {
        return JobCancelNotFound
      }
    None => return JobCancelNotFound
  }
  match self.store.find_job_snapshot(turn_id) {
    Some(snapshot) if job_json_is_terminal(snapshot) =>
      return JobCancelAlreadyTerminal
    _ => ()
  }
  let update : @session.JobSnapshotUpdate = {
    record_id: turn_id,
    job_alias: None,
    snapshot: job_terminal_snapshot(
      turn_id,
      session_id,
      "turn",
      "cancelled",
      Some(reason),
    ),
  }
  match self.cancel_background_jobs_for_parent_turn_with_updates(
    session_id,
    turn_id,
    reason,
    [update],
  ) {
    JobCancelled => {
      match self.active_turns.get(session_id) {
        Some(active) =>
          if active.turn_id == turn_id {
            active.cancelled = true
            self.cancel_reverse_for_turn(session_id, turn_id, reason)
          }
        None => ()
      }
      JobCancelled
    }
    outcome => outcome
  }
}

pub async fn Server::cancel_background_jobs_for_session(
  self : Server,
  session_id : String,
  reason : String,
) -> Bool {
  match self.cancel_background_jobs_for_session_outcome(session_id, reason) {
    JobCancelPersistFailed => false
    _ => true
  }
}

async fn Server::cancel_background_jobs_for_session_outcome(
  self : Server,
  session_id : String,
  reason : String,
) -> JobCancelOutcome {
  let targets : Array[BackgroundCancelTarget] = []
  for map_key, job in self.background_jobs {
    if job.session_id == session_id || job.actor_session_id == session_id {
      targets.push(
        self.background_cancel_target(
          map_key,
          job,
          job.session_id != session_id,
        ),
      )
    }
  }
  if targets.is_empty() {
    return JobCancelNotFound
  }
  let updates = background_cancel_updates(targets, reason, [])
  match self.store.record_job_snapshots(updates) {
    @session.JobRecordRecorded => {
      self.apply_background_cancel_targets(targets, reason)
      JobCancelled
    }
    @session.JobRecordAlreadyTerminal => JobCancelAlreadyTerminal
    @session.JobRecordFailed => JobCancelPersistFailed
  }
}

pub async fn Server::handle_request_cancel(
  self : Server,
  params : Map[String, Json],
) -> Unit {
  let reason = match params.get("reason") {
    Some(String(value)) if !value.is_empty() => value
    _ => "cancelled"
  }
  match params.get("id") {
    Some(raw_id) => {
      let request_key = compact_request_key(raw_id)
      if self.mcp_requests.contains(request_key) {
        self.mcp_requests.set(request_key, true)
        return
      }
      match self.compact_requests.get(compact_request_key(raw_id)) {
        Some(job) => {
          match self.record_job_terminal(
            job.job_id,
            Some(job.request_key),
            job.session_id,
            "compact",
            "cancelled",
            Some(reason),
          ) {
            @session.JobRecordRecorded => job.cancelled = true
            _ => ()
          }
          return
        }
        None => ()
      }
      match raw_id {
        String(value) =>
          match self.active_compacts.get(value) {
            Some(job) => {
              match self.record_job_terminal(
                job.job_id,
                Some(job.request_key),
                job.session_id,
                "compact",
                "cancelled",
                Some(reason),
              ) {
                @session.JobRecordRecorded => job.cancelled = true
                _ => ()
              }
              return
            }
            None => ()
          }
        _ => ()
      }
    }
    None => ()
  }
  let cancel_id = match params.get("id") {
    Some(String(value)) if !value.is_empty() => value
    _ => return
  }
  if self.cancel_reverse_request(cancel_id, reason) {
    return
  }
  if self.media_jobs.contains(cancel_id) {
    let _ = self.cancel_media_job_persisted(cancel_id, reason)
    return
  }
  if self.background_map_key_for_id(cancel_id) is Some(_) {
    let _ = self.cancel_background_job(cancel_id, reason)
    return
  }
  match self.store.get_meta(cancel_id) {
    Some(meta) =>
      if meta.kind == "subagent" || meta.kind == "background" {
        match self.active_turns.get(cancel_id) {
          Some(active) => {
            let _ = self.cancel_active_turn(
              cancel_id,
              active.turn_id,
              reason,
            )
          }
          None => ()
        }
      }
    None => ()
  }
}

pub async fn Server::begin_derived_turn_background(
  self : Server,
  session_id : String,
  turn_id : String,
  generation : UInt64,
) -> Bool {
  if !self.is_generation_current(session_id, generation) {
    return false
  }
  let meta = match self.store.get_meta(session_id) {
    Some(value) => value
    None => return false
  }
  if meta.kind != "subagent" && meta.kind != "background" {
    return true
  }
  match self.active_turns.get(session_id) {
    Some(active) =>
      if active.turn_id == turn_id && active.cancelled {
        return true
      }
    None => ()
  }
  let mut event_session = session_id
  let mut event_generation = generation
  let mut parent_turn_id = ""
  let mut parent_cancelled = false
  match meta.parent_session_id {
    Some(parent_id) =>
      if self.store.exists(parent_id) {
        event_session = parent_id
        event_generation = self.session_generation(parent_id)
        match self.active_turns.get(parent_id) {
          Some(parent_active) => {
            parent_turn_id = parent_active.turn_id
            if parent_active.cancelled {
              parent_cancelled = true
            }
          }
          None => ()
        }
      }
    None => ()
  }
  if parent_cancelled {
    match self.active_turns.get(session_id) {
      Some(active) =>
        if active.turn_id == turn_id {
          active.cancelled = true
          self.cancel_reverse_for_turn(session_id, turn_id, "parent_inactive")
        }
      None => ()
    }
    return true
  }
  let summary = if meta.title.trim().is_empty() {
    "subagent"
  } else {
    meta.title
  }
  let record_id = self.next_id("bg")
  let job : @subagent.BackgroundJob = {
    id: session_id,
    session_id: event_session,
    generation: event_generation,
    parent_turn_id: parent_turn_id,
    kind: "subagent",
    summary: summary,
    artifact_path: "",
    marker_path: "",
    pid: 0,
    sandbox_handle: 0,
    actor_session_id: session_id,
    actor_turn_id: turn_id,
    started_at: @env.now(),
    max_output_bytes: 0,
    max_duration_ms: 0,
    status: "running",
  }
  match self.record_job_terminal(
    record_id,
    Some(job.id),
    job.session_id,
    "background:subagent",
    "running",
    None,
  ) {
    @session.JobRecordRecorded => {
      self.background_jobs.set(job.id, job)
      self.background_record_ids.set(job.id, record_id)
      self.emit_event(
        job.session_id,
        job.generation,
        "background/updated",
        @subagent.background_event_data(job, "running"),
      )
      true
    }
    _ => false
  }
}

pub async fn Server::finish_derived_turn_background(
  self : Server,
  session_id : String,
  status : String,
) -> Unit {
  let job_opt = self.background_jobs.get(session_id)
  match job_opt {
    Some(job) =>
      if job.kind == "subagent" && job.actor_session_id == session_id {
        let record_id = self.background_record_id(session_id, job)
        let _ = self.background_jobs.remove(session_id)
        self.background_record_ids.remove(session_id)
        let _ = self.record_job_terminal_best_effort(
          record_id,
          Some(job.id),
          job.session_id,
          "background:subagent",
          if status == "completed" { "completed" } else if status == "cancelled" { "cancelled" } else { "failed" },
          None,
        )
        self.emit_event(
          job.session_id,
          job.generation,
          "background/updated",
          @subagent.background_event_data(job, status),
        )
        let _ = self.run_lifecycle_hook(
          job.session_id,
          job.generation,
          "SubagentEnd",
          Some(job.parent_turn_id),
          if status == "completed" { None } else { Some("subagent finished with " + status) },
          None,
          fn() { false },
        )
      }
    None => ()
  }
}

pub async fn Server::create_subagent_turn(
  self : Server,
  parent_session_id : String,
  parent_generation : UInt64,
  parent_mode : String,
  provider_id : String,
  model_id : String,
  tool_allowlist : Array[String],
  tool_denylist : Array[String],
  tool_sources : Array[String]?,
  prompt : String,
  description : String,
) -> (TurnJob?, String?) {
  if !self.is_generation_current(parent_session_id, parent_generation) {
    return (None, Some("parent session is no longer active"))
  }
  let parent_meta = match self.store.get_meta(parent_session_id) {
    Some(value) => value
    None => return (None, Some("parent session not found"))
  }
  let provider = match self.providers.get(provider_id) {
    Some(value) =>
      match value.find_model(model_id) {
        Some(_) => value
        None => return (None, Some("subagent model is not configured"))
      }
    None => return (None, Some("subagent provider is not configured"))
  }
  let child_session_id = self.next_id("sess")
  let now = @env.now()
  let title = if description.trim().is_empty() {
    "Subagent"
  } else {
    description.trim().to_owned()
  }
  let meta : @session.SessionMeta = {
    session_id: child_session_id,
    workspace_id: parent_meta.workspace_id,
    title: title,
    title_source: "custom",
    title_generation_enabled: false,
    status: "idle",
    mode: parent_mode,
    provider_id: provider_id,
    model_id: model_id,
    parent_session_id: Some(parent_session_id),
    kind: "subagent",
    created_at: now,
    updated_at: now,
    last_seq: 0,
    last_durable_seq: Some(0),
    max_steps: 64,
    run_limits: @session.RunLimits::empty(),
    run_budget: @session.RunBudget::empty(),
    goal: None,
    tool_allowlist: tool_allowlist.copy(),
    tool_denylist: tool_denylist.copy(),
    tool_sources: copy_tool_sources(tool_sources),
  }
  let created = self.store.create(meta)
  if !created {
    return (None, Some("failed to create subagent session"))
  }
  let child_generation = self.register_new_generation(child_session_id)
  let _ = self.run_session_start_hook(child_session_id, fn() { false })
  let turn_id = self.next_id("turn")
  let message_id = self.next_id("msg")
  self.active_turns.set(child_session_id, {
    turn_id: turn_id,
    generation: child_generation,
    cancelled: false,
    goal_continuation: false,
  })
  match self.record_job_terminal(
    turn_id,
    None,
    child_session_id,
    "turn",
    "queued",
    None,
  ) {
    @session.JobRecordRecorded => ()
    _ => {
      self.active_turns.remove(child_session_id)
      return (None, Some("failed to persist subagent turn"))
    }
  }
  let _ = self.run_lifecycle_hook(
    child_session_id,
    child_generation,
    "SubagentStart",
    Some(turn_id),
    None,
    None,
    fn() { false },
  )
  (
    Some({
      session_id: child_session_id,
      session_generation: child_generation,
      turn_id: turn_id,
      message_id: message_id,
      text: prompt,
      model_id: model_id,
      mode: parent_mode,
      system_text: "",
      system_prompt: "",
      provider: provider,
      request_options: None,
      tool_allowlist: tool_allowlist.copy(),
      tool_denylist: tool_denylist.copy(),
      tool_sources: copy_tool_sources(tool_sources),
      attachments: [],
      goal_continuation: false,
    }),
    None,
  )
}
