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

pub async fn Server::start_background_shell(
  self : Server,
  session_id : String,
  generation : UInt64,
  turn_id : String,
  command : String,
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
  ) {
    (Some(job), None) => {
      self.background_jobs.set(job.id, job)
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
    (None, Some(message)) => (None, Some(message))
    _ => (None, Some("failed to start background shell"))
  }
}

pub async fn Server::poll_background_jobs(self : Server) -> Unit {
  let jobs : Array[@subagent.BackgroundJob] = []
  for _id, job in self.background_jobs {
    if job.kind == "bash" {
      jobs.push(job)
    }
  }
  for job in jobs {
    if self.background_jobs.contains(job.id) {
      match @subagent.job_exit_code(job) {
        Some(code) => {
          match self.background_jobs.get(job.id) {
            Some(current) =>
              if current.kind == "bash" && current.status == "running" {
                let _ = self.background_jobs.remove(job.id)
                let status = if code == 0 {
                  "completed"
                } else {
                  "failed"
                }
                self.remember_job_terminal(
                  job.id,
                  job.session_id,
                  "background:" + job.kind,
                  status,
                  if status == "completed" { None } else { Some("background job failed") },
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
                  "BackgroundEnd",
                  Some(job.parent_turn_id),
                  if status == "completed" { None } else { Some("background job failed") },
                  None,
                  fn() { false },
                )
              }
            None => ()
          }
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
) -> Bool {
  let job_opt = self.background_jobs.get(id)
  match job_opt {
    Some(job) => {
      let _ = self.background_jobs.remove(id)
      if job.kind == "bash" {
        @platform.terminate_process_tree(job.pid)
      } else if job.kind == "subagent" && !job.actor_session_id.is_empty() {
        match self.active_turns.get(job.actor_session_id) {
          Some(active) =>
            if active.turn_id == job.actor_turn_id ||
              job.actor_turn_id.is_empty() {
              active.cancelled = true
              self.cancel_reverse_for_turn(
                job.actor_session_id,
                active.turn_id,
                reason,
              )
            }
          None => ()
        }
      }
      if notify {
        self.append_handler_event(
          job.session_id,
          job.generation,
          "background/updated",
          @subagent.background_event_data(job, "cancelled"),
        )
      }
      self.remember_job_terminal(
        job.id,
        job.session_id,
        "background:" + job.kind,
        "cancelled",
        Some(reason),
      )
      true
    }
    None => false
  }
}

pub async fn Server::cancel_background_job(
  self : Server,
  id : String,
  reason : String,
) -> Bool {
  self.cancel_background_job_with_notify(id, reason, true)
}

pub async fn Server::cancel_background_jobs_for_parent_turn(
  self : Server,
  session_id : String,
  turn_id : String,
  reason : String,
) -> Unit {
  let ids : Array[String] = []
  for id, job in self.background_jobs {
    if (job.session_id == session_id && job.parent_turn_id == turn_id) ||
      (job.kind == "subagent" &&
      job.actor_session_id == session_id &&
      job.actor_turn_id == turn_id) {
      ids.push(id)
    }
  }
  for id in ids {
    let _ = self.cancel_background_job(id, reason)
  }
}

pub async fn Server::cancel_background_jobs_for_session(
  self : Server,
  session_id : String,
  reason : String,
) -> Unit {
  let targets : Array[(String, Bool)] = []
  for id, job in self.background_jobs {
    if job.session_id == session_id || job.actor_session_id == session_id {
      targets.push((id, job.session_id != session_id))
    }
  }
  for target in targets {
    let _ = self.cancel_background_job_with_notify(
      target.0,
      reason,
      target.1,
    )
  }
}

pub async fn Server::handle_request_cancel(
  self : Server,
  params : Map[String, Json],
) -> Unit {
  match params.get("id") {
    Some(raw_id) => {
      match self.compact_requests.get(compact_request_key(raw_id)) {
        Some(job) => {
          job.cancelled = true
          return
        }
        None => ()
      }
      match raw_id {
        String(value) =>
          match self.active_compacts.get(value) {
            Some(job) => {
              job.cancelled = true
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
  let reason = match params.get("reason") {
    Some(String(value)) if !value.is_empty() => value
    _ => "cancelled"
  }
  if self.cancel_reverse_request(cancel_id, reason) {
    return
  }
  if self.media_jobs.contains(cancel_id) {
    let _ = self.cancel_media_job(cancel_id, reason)
    return
  }
  if self.background_jobs.contains(cancel_id) {
    let _ = self.cancel_background_job(cancel_id, reason)
    return
  }
  match self.store.get_meta(cancel_id) {
    Some(meta) =>
      if meta.kind == "subagent" || meta.kind == "background" {
        match self.active_turns.get(cancel_id) {
          Some(active) => {
            active.cancelled = true
            self.cancel_reverse_for_turn(cancel_id, active.turn_id, reason)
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
) -> Unit {
  if !self.is_generation_current(session_id, generation) {
    return
  }
  let meta = match self.store.get_meta(session_id) {
    Some(value) => value
    None => return
  }
  if meta.kind != "subagent" && meta.kind != "background" {
    return
  }
  match self.active_turns.get(session_id) {
    Some(active) =>
      if active.turn_id == turn_id && active.cancelled {
        return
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
    return
  }
  let summary = if meta.title.trim().is_empty() {
    "subagent"
  } else {
    meta.title
  }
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
    actor_session_id: session_id,
    actor_turn_id: turn_id,
    status: "running",
  }
  self.background_jobs.set(job.id, job)
  self.emit_event(
    job.session_id,
    job.generation,
    "background/updated",
    @subagent.background_event_data(job, "running"),
  )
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
        let _ = self.background_jobs.remove(session_id)
        self.remember_job_terminal(
          job.id,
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
