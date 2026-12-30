fn subagent_event_turn_id(event : @session.SessionEvent) -> String {
  match event.data {
    Object(obj) =>
      match obj.get("turnId") {
        Some(String(value)) => value
        _ => ""
      }
    _ => ""
  }
}

fn subagent_stop_reason(
  events : Array[@session.SessionEvent],
  turn_id : String,
) -> String {
  let mut reason = ""
  for event in events {
    if event.method_name == "turn/completed" &&
      subagent_event_turn_id(event) == turn_id {
      match event.data {
        Object(obj) =>
          match obj.get("stopReason") {
            Some(String(value)) => reason = value
            _ => ()
          }
        _ => ()
      }
    }
  }
  reason
}

fn subagent_error_message(
  events : Array[@session.SessionEvent],
  turn_id : String,
) -> String {
  let mut message = ""
  for event in events {
    if event.method_name == "turn/completed" &&
      subagent_event_turn_id(event) == turn_id {
      match event.data {
        Object(obj) =>
          match obj.get("error") {
            Some(Object(error_obj)) =>
              match error_obj.get("message") {
                Some(String(value)) => message = value
                _ => ()
              }
            _ => ()
          }
        _ => ()
      }
    }
  }
  message
}

fn subagent_final_text(
  events : Array[@session.SessionEvent],
  turn_id : String,
  message_id : String,
) -> String {
  let mut text = ""
  for event in events {
    if event.method_name == "message/completed" &&
      subagent_event_turn_id(event) == turn_id {
      match event.data {
        Object(obj) =>
          match obj.get("message") {
            Some(Object(message_obj)) => {
              let mid = match message_obj.get("messageId") {
                Some(String(value)) => value
                _ => ""
              }
              if mid == message_id {
                match message_obj.get("parts") {
                  Some(Array(parts)) => {
                    let builder = StringBuilder()
                    for part in parts {
                      match part {
                        Object(part_obj) => {
                          let part_type = match part_obj.get("type") {
                            Some(String(value)) => value
                            _ => ""
                          }
                          if part_type == "text" {
                            match part_obj.get("text") {
                              Some(String(value)) => builder.write_string(value)
                              _ => ()
                            }
                          }
                        }
                        _ => ()
                      }
                    }
                    text = builder.to_string()
                  }
                  _ => ()
                }
              }
            }
            _ => ()
          }
        _ => ()
      }
    }
  }
  text
}

pub async fn handle_subagent_task(
  server : @protocol.Server,
  job : @protocol.TurnJob,
  call_id : String,
  input : Json,
  started_ms : UInt64,
  is_cancelled : () -> Bool,
) -> Unit {
  let prompt_opt : String? = match input {
    Object(obj) =>
      match obj.get("prompt") {
        Some(String(value)) => Some(value)
        _ => None
      }
    _ => None
  }
  let prompt = match prompt_opt {
    Some(value) => value.trim().to_owned()
    None => ""
  }
  if prompt.is_empty() {
    finish_tool_event(
      server,
      job,
      call_id,
      "task",
      false,
      "",
      Some("invalid_params"),
      Some("prompt must not be empty"),
      None,
      started_ms,
    )
    return
  }
  let description = match input {
    Object(obj) =>
      match obj.get("description") {
        Some(String(value)) => value.trim().to_owned()
        _ => ""
      }
    _ => ""
  }
  if is_cancelled() {
    finish_tool_event(
      server,
      job,
      call_id,
      "task",
      false,
      "",
      Some("cancelled"),
      Some("turn cancelled"),
      None,
      started_ms,
    )
    return
  }
  if !server.reserve_run_budget(job.session_id, "subagent") {
    finish_tool_after_hooks(
      server, job, call_id, "task", input, false, "",
      Some("budget_exhausted"), Some("子任务并发预算已耗尽。"), None, started_ms, is_cancelled,
    )
    return
  }
  defer {
    @async.protect_from_cancel(async fn() { server.release_run_budget(job.session_id, "subagent") })
  }
  let child_opt = server.create_subagent_turn(
    job.session_id,
    job.session_generation,
    job.mode,
    job.provider.id,
    job.model_id,
    job.tool_allowlist,
    job.tool_denylist,
    job.tool_sources,
    prompt,
    description,
  )
  match child_opt {
    (Some(child_job), None) => {
      let run_failed = try {
        run_turn(server, child_job)
        false
      } catch {
        _ => {
          server.complete_turn_for(
            child_job.session_id,
            child_job.turn_id,
            child_job.session_generation,
          )
          server.finish_derived_turn_background(
            child_job.session_id,
            "failed",
          )
          true
        }
      }
      if run_failed {
        finish_tool_after_hooks(
          server,
          job,
          call_id,
          "task",
          input,
          false,
          "",
          Some("subagent_failed"),
          Some("subagent turn failed unexpectedly"),
          None,
          started_ms,
          is_cancelled,
        )
        return
      }
      let events = server.events(child_job.session_id)
      let stop_reason = subagent_stop_reason(events, child_job.turn_id)
      let text = subagent_final_text(
        events,
        child_job.turn_id,
        child_job.message_id,
      )
      if stop_reason == "end_turn" {
        finish_tool_after_hooks(
          server,
          job,
          call_id,
          "task",
          input,
          true,
          text,
          None,
          None,
          None,
          started_ms,
          is_cancelled,
        )
      } else if stop_reason == "cancelled" {
        finish_tool_after_hooks(
          server,
          job,
          call_id,
          "task",
          input,
          false,
          text,
          Some("cancelled"),
          Some("subagent turn cancelled"),
          None,
          started_ms,
          is_cancelled,
        )
      } else if stop_reason == "max_steps" {
        finish_tool_after_hooks(
          server,
          job,
          call_id,
          "task",
          input,
          false,
          text,
          Some("max_steps"),
          Some("subagent reached max steps"),
          None,
          started_ms,
          is_cancelled,
        )
      } else {
        let error_message = subagent_error_message(events, child_job.turn_id)
        let message = if error_message.is_empty() {
          "subagent turn failed"
        } else {
          error_message
        }
        finish_tool_after_hooks(
          server,
          job,
          call_id,
          "task",
          input,
          false,
          text,
          Some("subagent_failed"),
          Some(message),
          None,
          started_ms,
          is_cancelled,
        )
      }
    }
    (_, Some(message)) =>
      finish_tool_after_hooks(
        server,
        job,
        call_id,
        "task",
        input,
        false,
        "",
        Some("subagent_failed"),
        Some(message),
        None,
        started_ms,
        is_cancelled,
      )
    _ =>
      finish_tool_after_hooks(
        server,
        job,
        call_id,
        "task",
        input,
        false,
        "",
        Some("subagent_failed"),
        Some("failed to create subagent session"),
        None,
        started_ms,
        is_cancelled,
      )
  }
}
