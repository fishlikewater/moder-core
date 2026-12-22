fn make_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn parts_json(
  text : String,
  reasoning : String,
  reasoning_items : Array[Json],
  tool_calls : Array[@model.ModelToolCall],
) -> Json {
  let parts : Array[Json] = []
  if !reasoning.is_empty() || reasoning_items.length() > 0 {
    let reasoning_entries : Array[(String, Json)] = [
      ("type", Json::string("reasoning")),
      ("text", Json::string(reasoning)),
    ]
    if reasoning_items.length() > 0 {
      reasoning_entries.push(("reasoningItems", Json::array(reasoning_items)))
    }
    parts.push(make_obj(reasoning_entries))
  }
  parts.push(make_obj([
    ("type", Json::string("text")),
    ("text", Json::string(text)),
  ]))
  for call in tool_calls {
    let input = parse_tool_arguments(call.arguments)
    parts.push(make_obj([
      ("type", Json::string("tool_call")),
      ("callId", Json::string(call.id)),
      ("tool", Json::string(call.name)),
      ("input", input),
    ]))
  }
  Json::array(parts)
}

fn append_hook_context_text(base : String, contexts : Array[String]) -> String {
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

pub async fn run_turn(server : @protocol.Server, job : @protocol.TurnJob) -> Unit {
  let session_id = job.session_id
  let generation = job.session_generation
  let turn_id = job.turn_id
  server.set_status(session_id, generation, "busy")
  server.emit_session_updated(session_id, generation)
  let started_at = @env.now()
  let started_entries : Array[(String, Json)] = [
    ("turnId", Json::string(turn_id)),
    ("startedAt", @protocol.json_uint(started_at)),
    ("inputText", Json::string(job.text)),
  ]
  if job.attachments.length() > 0 {
    started_entries.push(
      (
        "attachments",
        Json::array(job.attachments.map(fn(item) { item.to_json() })),
      ),
    )
  }
  server.emit_event(
    session_id,
    generation,
    "turn/started",
    make_obj(started_entries),
  )
  server.begin_derived_turn_background(session_id, turn_id, generation)
  let on_delta : async (String, String) -> Unit = async fn(
    channel : String,
    delta : String,
  ) {
    let part_id = if channel == "reasoning" {
      "part_r1"
    } else {
      "part_1"
    }
    server.emit_event(
      session_id,
      generation,
      "message/delta",
      make_obj([
        ("turnId", Json::string(turn_id)),
        ("partId", Json::string(part_id)),
        ("channel", Json::string(channel)),
        ("delta", Json::string(delta)),
      ]),
    )
  }
  let is_cancelled = () => server.is_turn_cancelled(session_id, turn_id)
  let host_tools = if is_cancelled() ||
    !server.client_supports_plugin_tools() ||
    !server.session_tool_source_enabled(job.tool_sources, "host") {
    []
  } else {
    server.call_host_tool_list(session_id, is_cancelled)
  }
  let agent_profile = server.agent_profile()
  let is_custom_agent = agent_profile is Some(_)
  let skills_catalog = if is_custom_agent {
    @skills.SkillCatalog::discover("", [])
  } else {
    @skills.SkillCatalog::discover(
      server.workspace_root_path(),
      server.workspace_skills_dirs(),
    )
  }
  let raw_tool_specs = if server.session_tool_source_enabled(job.tool_sources, "builtin") {
    builtin_tool_specs(!skills_catalog.is_empty())
  } else {
    []
  }
  for spec in host_tool_specs(host_tools) {
    raw_tool_specs.push(spec)
  }
  if server.session_tool_source_enabled(job.tool_sources, "mcp") {
    for spec in server.mcp_tool_specs() {
      raw_tool_specs.push(spec)
    }
  }
  let tool_specs = filter_ambiguous_tool_specs(
    filter_tool_specs_by_policy(
      raw_tool_specs,
      job.tool_allowlist,
      job.tool_denylist,
    ),
  )
  let workspace_instructions = if is_custom_agent {
    ""
  } else {
    @workspace.load_instructions(
      server.workspace_root_path(),
      server.workspace_instruction_files(),
    )
  }
  let turn_system_text = append_hook_context_text(
    job.system_text,
    server.consume_hook_contexts(session_id),
  )
  let profile_prompt = match agent_profile {
    Some(profile) => profile.system_prompt
    None => ""
  }
  let prompt_plan = prompt_plan_for_turn(
    is_custom_agent,
    profile_prompt,
    job.system_prompt,
  )
  prompt_plan.push(@context.host_context_block(turn_system_text))
  if !is_custom_agent {
    prompt_plan.push(
      @context.workspace_instructions_block(workspace_instructions),
    )
    prompt_plan.push(@context.skills_catalog_block(skills_catalog.prompt()))
  }
  let system_prompt = prompt_plan.render()
  let mut turn_usage = @session.Usage::zero()
  let mut step = 0
  let max_steps = 64
  let mut done = false
  let mut cancelled = false
  let mut failure : @model.ProviderFailure? = None
  while step < max_steps && !done {
    if is_cancelled() {
      cancelled = true
      break
    }
    let events = server.events(session_id)
    let messages = @context.build_messages(events, turn_system_text)
    let outcome = try {
      @model.stream_agent(
        job.provider,
        job.model_id,
        messages,
        tool_specs,
        system_prompt,
        on_delta,
        is_cancelled,
      )
    } catch {
      _ =>
        @model.ModelOutcome::Failed({
          message: "provider request failed",
          status: 0,
          retryable: true,
        })
    }
    match outcome {
      @model.ModelOutcome::Ok(result) => {
        let step_usage : @session.Usage = {
          input_tokens: result.input_tokens,
          output_tokens: result.output_tokens,
          cache_read_tokens: result.cache_read_tokens,
          cache_write_tokens: result.cache_write_tokens,
        }
        turn_usage = turn_usage.add(step_usage)
        if result.tool_calls.length() > 0 {
          let intermediate_message_id = job.message_id + "_step_" + step.to_string()
          server.emit_event(
            session_id,
            generation,
            "message/completed",
            make_obj([
              ("turnId", Json::string(turn_id)),
              (
                "message",
                make_obj([
                  ("messageId", Json::string(intermediate_message_id)),
                  ("role", Json::string("assistant")),
                  (
                    "parts",
                    parts_json(
                      result.text,
                      result.reasoning,
                      result.reasoning_items,
                      result.tool_calls,
                    ),
                  ),
                ]),
              ),
            ]),
          )
          for call in result.tool_calls {
            if !is_cancelled() {
              execute_tool_call(server, job, call, host_tools, is_cancelled)
            }
          }
          step = step + 1
        } else {
          server.emit_event(
            session_id,
            generation,
            "message/completed",
            make_obj([
              ("turnId", Json::string(turn_id)),
              (
                "message",
                make_obj([
                  ("messageId", Json::string(job.message_id)),
                  ("role", Json::string("assistant")),
                  (
                    "parts",
                    parts_json(
                      result.text,
                      result.reasoning,
                      result.reasoning_items,
                      [],
                    ),
                  ),
                ]),
              ),
            ]),
          )
          let session_usage = server.session_usage(session_id).add(turn_usage)
          server.emit_event(
            session_id,
            generation,
            "usage/updated",
            make_obj([
              ("turnId", Json::string(turn_id)),
              ("usage", session_usage.to_json()),
              ("turnUsage", turn_usage.to_json()),
            ]),
          )
          let _ = server.run_stop_hook(
            session_id,
            generation,
            turn_id,
            result.text,
            job.mode,
            is_cancelled,
          )
          server.complete_turn_for(session_id, turn_id, generation)
          server.emit_event(
            session_id,
            generation,
            "turn/completed",
            make_obj([
              ("turnId", Json::string(turn_id)),
              ("stopReason", Json::string("end_turn")),
              ("messageId", Json::string(job.message_id)),
            ]),
          )
          server.emit_session_updated(session_id, generation)
          server.maybe_enqueue_title_generation(
            session_id,
            generation,
            job.text,
            job.model_id,
            job.provider,
          )
          server.finish_derived_turn_background(session_id, "completed")
          server.schedule_goal_continuation(session_id, generation)
          done = true
        }
      }
      @model.ModelOutcome::Cancelled => {
        cancelled = true
        break
      }
      @model.ModelOutcome::Failed(provider_failure) => {
        failure = Some(provider_failure)
        break
      }
    }
  }
  if done {
    return
  }
  match failure {
    Some(failed) => {
      server.complete_turn_for(session_id, turn_id, generation)
      server.emit_event(
        session_id,
        generation,
        "turn/completed",
        make_obj([
          ("turnId", Json::string(turn_id)),
          ("stopReason", Json::string("error")),
          (
            "error",
            make_obj([
              ("code", Json::string("provider_error")),
              ("message", Json::string(failed.message)),
              ("retryable", Json::boolean(failed.retryable)),
            ]),
          ),
        ]),
      )
      server.emit_session_updated(session_id, generation)
      server.finish_derived_turn_background(session_id, "failed")
    }
    None =>
      if cancelled || is_cancelled() {
        server.complete_turn_for(session_id, turn_id, generation)
        server.emit_event(
          session_id,
          generation,
          "turn/completed",
          make_obj([
            ("turnId", Json::string(turn_id)),
            ("stopReason", Json::string("cancelled")),
          ]),
        )
        server.emit_session_updated(session_id, generation)
        server.finish_derived_turn_background(session_id, "cancelled")
      } else {
        if turn_usage.total() > 0 {
          let session_usage = server.session_usage(session_id).add(turn_usage)
          server.emit_event(
            session_id,
            generation,
            "usage/updated",
            make_obj([
              ("turnId", Json::string(turn_id)),
              ("usage", session_usage.to_json()),
              ("turnUsage", turn_usage.to_json()),
            ]),
          )
        }
        server.complete_turn_for(session_id, turn_id, generation)
        server.emit_event(
          session_id,
          generation,
          "turn/completed",
          make_obj([
            ("turnId", Json::string(turn_id)),
            ("stopReason", Json::string("max_steps")),
          ]),
        )
        server.emit_session_updated(session_id, generation)
        server.finish_derived_turn_background(session_id, "failed")
      }
  }
}


pub async fn run_turn_chain(
  server : @protocol.Server,
  first_job : @protocol.TurnJob,
) -> Bool {
  let mut job_opt : @protocol.TurnJob? = Some(first_job)
  let mut ok = true
  while job_opt is Some(job) {
    let failed = try {
      run_turn(server, job)
      false
    } catch {
      _ => {
        server.complete_turn_for(
          job.session_id,
          job.turn_id,
          job.session_generation,
        )
        server.emit_event(
          job.session_id,
          job.session_generation,
          "turn/completed",
          make_obj([
            ("turnId", Json::string(job.turn_id)),
            ("stopReason", Json::string("error")),
            (
              "error",
              make_obj([
                ("code", Json::string("internal_error")),
                ("message", Json::string("turn execution failed")),
                ("retryable", Json::boolean(false)),
              ]),
            ),
          ]),
        )
        server.emit_session_updated(job.session_id, job.session_generation)
        server.finish_derived_turn_background(job.session_id, "failed")
        true
      }
    }
    if failed {
      ok = false
      break
    }
    if server.is_shutdown_requested() {
      break
    }
    job_opt = server.take_pending_turn()
  }
  ok
}
