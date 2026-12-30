async fn Server::cancel_pending_goal_continuation(
  self : Server,
  session_id : String,
) -> Bool {
  match self.active_turns.get(session_id) {
    Some(active) =>
      if active.goal_continuation {
        let mut index = 0
        let mut found = -1
        while index < self.pending_jobs.length() {
          let job = self.pending_jobs[index]
          if job.session_id == session_id && job.turn_id == active.turn_id {
            found = index
            break
          }
          index = index + 1
        }
        if found >= 0 {
          match self.record_job_terminal(
            active.turn_id,
            None,
            session_id,
            "turn",
            "cancelled",
            Some("goal_continuation_cancelled"),
          ) {
            @session.JobRecordFailed => return false
            _ => {
              let _ = self.pending_jobs.remove(found)
              self.active_turns.remove(session_id)
            }
          }
        }
      }
    None => ()
  }
  true
}

fn hook_contexts_system_text(
  base : String,
  contexts : Array[String],
) -> String {
  if contexts.length() == 0 {
    return base
  }
  let builder = StringBuilder()
  builder.write_string(base)
  for context in contexts {
    if !builder.is_empty() {
      builder.write_string("\n\n")
    }
    builder.write_string("Hook context:\n")
    builder.write_string(context)
  }
  builder.to_string()
}

async fn Server::begin_goal_continuation(
  self : Server,
  session_id : String,
  generation : UInt64,
) -> (String, String)? {
  self.output_lock.acquire()
  if !self.is_generation_current(session_id, generation) {
    self.output_lock.release()
    return None
  }
  if self.active_turns.contains(session_id) {
    self.output_lock.release()
    return None
  }
  let meta = match self.store.get_meta(session_id) {
    Some(value) => value
    None => {
      self.output_lock.release()
      return None
    }
  }
  let goal = match meta.goal {
    Some(value) => value
    None => {
      self.output_lock.release()
      return None
    }
  }
  if goal.status != "active" {
    self.output_lock.release()
    return None
  }
  match self.providers.get(meta.provider_id) {
    Some(provider) =>
      match provider.find_model(meta.model_id) {
        Some(_) => ()
        None => {
          self.output_lock.release()
          return None
        }
      }
    None => {
      self.output_lock.release()
      return None
    }
  }
  let objective = goal.objective
  let mode = meta.mode
  let previous_goal = goal
  let next_goal : @session.Goal = { ..goal,
    status: "active",
    objective: goal.objective,
    created_at: goal.created_at,
    updated_at: @env.now(),
  }
  meta.goal = Some(next_goal)
  if !self.store.update_meta(session_id) {
    meta.goal = Some(previous_goal)
    self.output_lock.release()
    return None
  }
  match self.store.append_event(
    session_id,
    "goal/updated",
    make_object([("goal", meta.goal_json(next_goal))]),
  ) {
    Some(event) => {
      let frame = event_notification_json(event)
      self.write_sink(frame.stringify())
    }
    None => {
      self.output_lock.release()
      return None
    }
  }
  match self.store.append_session_updated(session_id) {
    Some(event) => {
      let frame = event_notification_json(event)
      self.write_sink(frame.stringify())
    }
    None => ()
  }
  self.output_lock.release()
  Some((objective, mode))
}

async fn Server::commit_goal_continuation(
  self : Server,
  session_id : String,
  generation : UInt64,
  expected_objective : String,
  expected_mode : String,
  blocked : Bool,
  contexts : Array[String],
) -> Unit {
  if blocked {
    return
  }
  self.output_lock.acquire()
  if !self.is_generation_current(session_id, generation) {
    self.output_lock.release()
    return
  }
  if self.active_turns.contains(session_id) {
    self.output_lock.release()
    return
  }
  let meta = match self.store.get_meta(session_id) {
    Some(value) => value
    None => {
      self.output_lock.release()
      return
    }
  }
  let goal = match meta.goal {
    Some(value) => value
    None => {
      self.output_lock.release()
      return
    }
  }
  if goal.status != "active" || goal.objective != expected_objective {
    self.output_lock.release()
    return
  }
  if meta.mode != expected_mode {
    self.output_lock.release()
    return
  }
  let provider = match self.providers.get(meta.provider_id) {
    Some(value) =>
      match value.find_model(meta.model_id) {
        Some(_) => value
        None => {
          self.output_lock.release()
          return
        }
      }
    None => {
      self.output_lock.release()
      return
    }
  }
  let text = goal.objective
  let model_id = meta.model_id
  let mode = meta.mode
  let tool_allowlist = meta.tool_allowlist.copy()
  let tool_denylist = meta.tool_denylist.copy()
  let tool_sources = copy_tool_sources(meta.tool_sources)
  let system_text = hook_contexts_system_text("", contexts)
  let turn_id = self.next_id("turn")
  let message_id = self.next_id("msg")
  self.active_turns.set(session_id, {
    turn_id: turn_id,
    generation: generation,
    cancelled: false,
    goal_continuation: true,
  })
  self.pending_jobs.push({
    session_id: session_id,
    session_generation: generation,
    turn_id: turn_id,
    message_id: message_id,
    text: text,
    model_id: model_id,
    mode: mode,
    system_text: system_text,
    system_prompt: "",
    provider: provider,
    request_options: None,
    tool_allowlist: tool_allowlist,
    tool_denylist: tool_denylist,
    tool_sources: tool_sources,
    attachments: [],
    goal_continuation: true,
  })
  match self.record_job_terminal(
    turn_id,
    None,
    session_id,
    "turn",
    "queued",
    None,
  ) {
    @session.JobRecordRecorded => ()
    _ => {
      let mut pending_index = 0
      while pending_index < self.pending_jobs.length() {
        if self.pending_jobs[pending_index].turn_id == turn_id {
          let _ = self.pending_jobs.remove(pending_index)
          break
        }
        pending_index = pending_index + 1
      }
      match self.active_turns.get(session_id) {
        Some(active) =>
          if active.turn_id == turn_id {
            self.active_turns.remove(session_id)
          }
        None => ()
      }
      self.output_lock.release()
      return
    }
  }
  self.output_lock.release()
}

pub async fn Server::schedule_goal_continuation(
  self : Server,
  session_id : String,
  generation : UInt64,
) -> Unit {
  if !self.is_generation_current(session_id, generation) {
    return
  }
  if !self.reserve_run_budget(session_id, "checkTurn") { return }
  let (objective, mode) = match self.begin_goal_continuation(
    session_id,
    generation,
  ) {
    Some(value) => value
    None => return
  }
  let hook_outcome = self.execute_user_prompt_hook(
    session_id,
    objective,
    mode,
    fn() { false },
  )
  self.publish_hook_audits(
    session_id,
    generation,
    None,
    hook_outcome.audits,
  )
  self.commit_goal_continuation(
    session_id,
    generation,
    objective,
    mode,
    hook_outcome.blocked,
    hook_outcome.contexts,
  )
}
