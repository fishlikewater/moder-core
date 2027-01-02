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
    let input = public_tool_input(call.name, parse_tool_arguments(call.arguments))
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

fn can_parallelize_tool_call(
  snapshot : TurnToolSnapshot,
  job : @protocol.TurnJob,
  call : @model.ModelToolCall,
) -> Bool {
  if job.mode != "yolo" || !snapshot.builtin_source_enabled {
    return false
  }
  match find_selected_tool(snapshot, call.name) {
    Some(tool) => selected_tool_is_parallel_read(tool)
    None => false
  }
}

pub async fn run_turn(server : @protocol.Server, job : @protocol.TurnJob) -> Unit {
  let session_id = job.session_id
  let generation = job.session_generation
  let turn_id = job.turn_id
  server.set_status(session_id, generation, "busy")
  if !server.remember_job_terminal(
    turn_id,
    session_id,
    "turn",
    "running",
    None,
  ) {
    server.finish_turn(
      job,
      "error",
      error=make_obj([
        ("code", Json::string("internal_error")),
        ("message", Json::string("failed to persist turn running state")),
        ("retryable", Json::boolean(false)),
      ]),
    )
    return
  }
  if !server.reserve_run_budget(session_id, "turn") {
    server.finish_turn(job, "error", error=server.run_budget_error(session_id))
    return
  }
  defer {
    @async.protect_from_cancel(async fn() { server.release_run_budget(session_id, "turn") })
  }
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
  if !server.begin_derived_turn_background(session_id, turn_id, generation) {
    server.finish_turn(
      job,
      "error",
      error=make_obj([
        ("code", Json::string("internal_error")),
        ("message", Json::string("failed to persist background job")),
        ("retryable", Json::boolean(false)),
      ]),
    )
    return
  }
  let mut streamed_content = false
  let on_delta : async (String, String) -> Unit = async fn(
    channel : String,
    delta : String,
  ) {
    if !delta.is_empty() { streamed_content = true }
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
  let is_cancelled = () => server.is_turn_cancelled(session_id, turn_id) || server.run_budget_expired(session_id)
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
  let tool_snapshot = build_turn_tool_snapshot(server, job, host_tools)
  let tool_specs = filter_tool_specs_by_policy(
    snapshot_tool_specs(tool_snapshot),
    job.tool_allowlist,
    job.tool_denylist,
  )
  let workspace_instructions = if is_custom_agent {
    ""
  } else {
    @workspace.load_instructions(
      server.workspace_root_path(),
      server.workspace_instruction_files(),
    )
  }
  let mut turn_system_text = append_hook_context_text(
    job.system_text,
    server.consume_hook_contexts(session_id),
  )
  let turn_start_hook = server.run_lifecycle_hook(
    session_id,
    generation,
    "TurnStart",
    Some(turn_id),
    None,
    None,
    is_cancelled,
  )
  if turn_start_hook.contexts.length() > 0 {
    turn_system_text = append_hook_context_text(
      turn_system_text,
      turn_start_hook.contexts,
    )
  }
  if turn_start_hook.blocked {
    let reason = if turn_start_hook.reason.is_empty() {
      "blocked by TurnStart hook"
    } else {
      turn_start_hook.reason
    }
    server.finish_turn(
      job,
      "error",
      error=make_obj([
        ("code", Json::string("hook_blocked")),
        ("message", Json::string(reason)),
      ]),
    )
    server.finish_derived_turn_background(session_id, "failed")
    return
  }
  let profile_prompt = match agent_profile {
    Some(profile) => profile.system_prompt
    None => ""
  }
  let prompt_plan = build_turn_prompt_plan(
    is_custom_agent,
    profile_prompt,
    job.system_prompt,
    turn_system_text,
    workspace_instructions,
    skills_catalog.prompt(),
  )
  let system_prompt = prompt_plan.render()
  let mut turn_usage = @session.Usage::zero()
  let mut usage_complete = true
  let mut step = 0
  let max_steps = server.max_turn_steps(session_id)
  let mut done = false
  let mut cancelled = false
  let mut failure : @model.ProviderFailure? = None
  let mut current_context : @context.ContextBudget? = None
  let mut compactions = 0
  let mut soft_compaction_unavailable = false
  let mut recover_overflow = false
  let mut overflow_retried = false
  let provider_telemetry : Array[Json] = []
  let mut messages = @context.build_messages(
    server.events(session_id),
    turn_system_text,
  )
  let previous_prompt_plan = server.latest_prompt_plan(session_id)
  let prepared = job.provider.compile_agent_request(
    job.model_id, tool_specs, job.request_options,
  )
  let prompt_snapshot = build_prepared_prompt_snapshot(
    prompt_plan,
    tool_specs,
    job.provider.kind,
    job.request_options,
    prepared,
    previous_prompt_plan,
  )
  let initial_model = match prepared {
    Ok(value) => value.context_model
    Err(_) => {
      id: job.model_id,
      context_window: 0,
      max_output: 0,
      capabilities: [],
      token_counter: "generic-v1",
      token_counter_explicit: false,
    }
  }
  let context_state = TurnContextState::new(
    system_prompt,
    tool_specs,
    messages,
    job.provider.kind,
    job.provider.id,
    initial_model,
  )
  while step < max_steps && !done {
    if is_cancelled() {
      cancelled = true
      break
    }
    let request = match prepared {
      Ok(value) => value
      Err(error) => {
        failure = Some(error)
        break
      }
    }
    let estimated_context = context_state.budget(request.context_model)
    current_context = Some(estimated_context)
    let action = if recover_overflow {
      @context.ContextAction::Compact
    } else if soft_compaction_unavailable && estimated_context.used_tokens < estimated_context.effective_window_tokens {
      @context.ContextAction::Continue
    } else {
      @context.ContextPolicy::default().decide(estimated_context, compactions >= 2).action
    }
    match action {
      @context.ContextAction::Compact => {
        let _ = context_state.begin_compaction(request.context_model)
        server.emit_event(
          session_id,
          generation,
          "context/pressure",
          make_obj([
            ("turnId", Json::string(turn_id)),
            ("action", Json::string("compact")),
          ]),
        )
        let (did_compact, compact_usage, compact_usage_complete) = server.compact_for_turn(
          session_id,
          generation,
          job.provider,
          job.model_id,
          if estimated_context.effective_window_tokens > 0 {
            let target = estimated_context.effective_window_tokens * 60 / 100 -
              estimated_context.system_tokens - estimated_context.tool_tokens
            if target > 0 { target } else { 0 }
          } else { 0 },
          recover_overflow,
          is_cancelled,
        )
        turn_usage = turn_usage.add(compact_usage)
        usage_complete = usage_complete && compact_usage_complete
        if is_cancelled() {
          cancelled = true
          break
        }
        if did_compact {
          compactions += 1
          recover_overflow = false
          messages = @context.build_messages(
            server.events(session_id),
            turn_system_text,
          )
          let _ = context_state.reset_after_compaction(
            messages,
            request.context_model,
          )
          continue
        } else if !recover_overflow && estimated_context.used_tokens < estimated_context.effective_window_tokens {
          soft_compaction_unavailable = true
        } else {
          failure = Some({
            message: "上下文窗口不足，无法进一步压缩，请减少输入后重试。",
            status: 0,
            retryable: false,
            category: "context",
            provider_code: Some("context_overflow"),
          })
          break
        }
      }
      @context.ContextAction::Overflow => {
        failure = Some({
          message: "上下文窗口不足，自动压缩后仍无法继续。",
          status: 0,
          retryable: false,
          category: "context",
          provider_code: Some("context_overflow"),
        })
        break
      }
      _ => ()
    }
    let outcome = try {
      let reserved = estimated_context.used_tokens + estimated_context.reserved_output_tokens
      request.stream_governed(
        messages, system_prompt, on_delta, is_cancelled,
        async fn() { server.reserve_run_budget(session_id, "request", tokens=reserved) },
        async fn(outcome) { server.settle_run_request(session_id, reserved, outcome) },
      )
    } catch {
      _ => @model.ModelOutcome::Failed(@model.ProviderFailure::network())
    }
    match outcome {
      @model.ModelOutcome::Ok(result) => {
        let telemetry_entries : Array[(String, Json)] = []
        match result.telemetry.request_id {
          Some(value) => telemetry_entries.push(("requestId", Json::string(value)))
          None => ()
        }
        telemetry_entries.push(("durationMs", @protocol.json_int(result.telemetry.duration_ms)))
        match result.telemetry.first_token_ms {
          Some(value) => telemetry_entries.push(("firstTokenMs", @protocol.json_int(value)))
          None => ()
        }
        telemetry_entries.push(("retries", @protocol.json_int(result.telemetry.retries)))
        provider_telemetry.push(make_obj(telemetry_entries))
        context_state.reconcile(
          job.provider.id,
          job.model_id,
          result.input_tokens,
          result.cache_read_tokens,
          result.cache_write_tokens,
          job.provider.kind == "anthropic",
          result.usage_complete,
        )
        current_context = Some(context_state.budget(request.context_model))
        let step_usage : @session.Usage = {
          input_tokens: result.input_tokens,
          output_tokens: result.output_tokens,
          cache_read_tokens: result.cache_read_tokens,
          cache_write_tokens: result.cache_write_tokens,
        }
        turn_usage = turn_usage.add(step_usage)
        usage_complete = usage_complete && result.usage_complete
        if result.tool_calls.length() > 0 {
          let intermediate_message_id = job.message_id + "_step_" + step.to_string()
          let assistant_message = make_obj([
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
          ])
          server.emit_event(
            session_id,
            generation,
            "message/completed",
            make_obj([
              ("turnId", Json::string(turn_id)),
              ("message", assistant_message),
            ]),
          )
          match @context.message_from_completed(assistant_message) {
            Some(message) => {
              messages.push(message)
              context_state.add_messages([message])
              current_context = Some(
                context_state.budget(request.context_model),
              )
            }
            None => ()
          }
          let events_before_tools = server.events(session_id).length()
          let run_call : async (@model.ModelToolCall) -> Unit = async fn(call) {
            if is_cancelled() {
              finish_tool_event(
                server,
                job,
                call.id,
                call.name,
                false,
                "",
                Some("cancelled"),
                Some("turn cancelled"),
                None,
                @env.now(),
              )
            } else {
              let executed = try {
                execute_selected_tool_call(
                  server,
                  job,
                  call,
                  find_selected_tool(tool_snapshot, call.name),
                  tool_snapshot,
                  is_cancelled,
                )
                true
              } catch {
                _ => false
              }
              if !executed {
                finish_tool_event(
                  server,
                  job,
                  call.id,
                  call.name,
                  false,
                  "",
                  Some("internal_error"),
                  Some("tool execution failed"),
                  None,
                  @env.now(),
                )
              }
              let events = server.events(session_id)
              let mut index = events.length() - 1
              while index >= 0 {
                let event = events[index]
                if event.method_name == "tool/completed" && event.data is Object(fields) &&
                  fields.get("callId") is Some(String(id)) && id == call.id {
                  server.record_run_tool_result(session_id, call.name, call.arguments, event.data)
                  break
                }
                index -= 1
              }
            }
          }
          let mut parallel = result.tool_calls.length() > 1
          if parallel {
            for call in result.tool_calls {
              if !can_parallelize_tool_call(tool_snapshot, job, call) {
                parallel = false
              }
            }
          }
          if parallel {
            @async.with_task_group(group => {
              for call in result.tool_calls {
                let current_call = call
                group.spawn_bg(async fn() {
                  run_call(current_call)
                })
              }
            })
          } else {
            for call in result.tool_calls {
              run_call(call)
            }
          }
          if server.run_budget_stopped(session_id) {
            failure = Some({
              message: "运行预算或进展保护已停止本回合。", status: 0, retryable: false,
              category: "budget", provider_code: Some("budget_exhausted"),
            })
            break
          }
          let all_events = server.events(session_id)
          if events_before_tools < all_events.length() {
            let new_events : Array[@session.SessionEvent] = []
            let mut event_index = events_before_tools
            while event_index < all_events.length() {
              new_events.push(all_events[event_index])
              event_index = event_index + 1
            }
            let new_messages = @context.build_tool_messages(new_events)
            if new_messages.length() > 0 {
              for message in new_messages {
                messages.push(message)
              }
              context_state.add_messages(new_messages)
              current_context = Some(
                context_state.budget(request.context_model),
              )
            }
          }
          step = step + 1
        } else {
          let final_message = make_obj([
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
          ])
          server.emit_event(
            session_id,
            generation,
            "message/completed",
            make_obj([
              ("turnId", Json::string(turn_id)),
              ("message", final_message),
            ]),
          )
          match @context.message_from_completed(final_message) {
            Some(message) => context_state.add_messages([message])
            None => ()
          }
          current_context = Some(context_state.budget(request.context_model))
          let usage = turn_usage_payload(
            server,
            session_id,
            turn_id,
            TurnUsageReport::{
              turn_usage,
              usage_complete,
              current_context,
              provider_telemetry,
              prompt_plan: prompt_snapshot,
            },
          )
          let _ = server.run_stop_hook(
            session_id,
            generation,
            turn_id,
            result.text,
            job.mode,
            is_cancelled,
          )
          let _ = server.run_lifecycle_hook(
            session_id,
            generation,
            "TurnEnd",
            Some(turn_id),
            None,
            Some(result.text),
            is_cancelled,
          )
          server.finish_turn(job, "end_turn", provider_reason?=result.provider_reason, usage?=usage)
          if server.turn_finalization_blocked(session_id) { return }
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
        usage_complete = false
        context_state.reconcile(
          job.provider.id,
          job.model_id,
          0,
          0,
          0,
          job.provider.kind == "anthropic",
          false,
        )
        current_context = Some(context_state.budget(request.context_model))
        cancelled = true
        break
      }
      @model.ModelOutcome::CancelledWithUsage(usage) => {
        context_state.reconcile(
          job.provider.id,
          job.model_id,
          usage.input_tokens,
          usage.cache_read_tokens,
          usage.cache_write_tokens,
          job.provider.kind == "anthropic",
          usage.complete,
        )
        current_context = Some(context_state.budget(request.context_model))
        turn_usage = turn_usage.add(provider_usage_to_session_usage(usage))
        usage_complete = usage_complete && usage.complete
        cancelled = true
        break
      }
      @model.ModelOutcome::Failed(provider_failure) => {
        if provider_failure.category != "budget" { usage_complete = false }
        context_state.reconcile(
          job.provider.id,
          job.model_id,
          0,
          0,
          0,
          job.provider.kind == "anthropic",
          false,
        )
        current_context = Some(context_state.budget(request.context_model))
        if !streamed_content && !overflow_retried && compactions < 2 &&
          provider_failure.provider_code is Some(code) && @model.completion_reason(code) == Some("context_overflow") {
          overflow_retried = true
          recover_overflow = true
          continue
        }
        failure = Some(provider_failure)
        break
      }
      @model.ModelOutcome::FailedWithUsage(provider_failure, usage) => {
        context_state.reconcile(
          job.provider.id,
          job.model_id,
          usage.input_tokens,
          usage.cache_read_tokens,
          usage.cache_write_tokens,
          job.provider.kind == "anthropic",
          usage.complete,
        )
        current_context = Some(context_state.budget(request.context_model))
        turn_usage = turn_usage.add(provider_usage_to_session_usage(usage))
        usage_complete = usage_complete && usage.complete
        if !streamed_content && !overflow_retried && compactions < 2 &&
          provider_failure.provider_code is Some(code) && @model.completion_reason(code) == Some("context_overflow") {
          overflow_retried = true
          recover_overflow = true
          continue
        }
        failure = Some(provider_failure)
        break
      }
    }
  }
  if done {
    return
  }
  if server.run_budget_expired(session_id) {
    server.expire_run_budget(session_id)
    failure = Some({
      message: "运行时间预算已耗尽。", status: 0, retryable: false,
      category: "budget", provider_code: Some("budget_exhausted"),
    })
  } else if server.run_budget_stopped(session_id) && failure is None {
    failure = Some({
      message: "运行预算已停止本回合。", status: 0, retryable: false,
      category: "budget", provider_code: Some("budget_exhausted"),
    })
  }
  match failure {
    Some(failed) => {
      let _ = server.run_lifecycle_hook(
        session_id,
        generation,
        "ProviderError",
        Some(turn_id),
        Some(failed.message),
        None,
        is_cancelled,
      )
      let _ = server.run_lifecycle_hook(
        session_id,
        generation,
        "TurnEnd",
        Some(turn_id),
        Some(failed.message),
        None,
        is_cancelled,
      )
      let error = @protocol.provider_error_data(failed)
      error.set(
        "code",
        Json::string(if failed.category == "context" {
          "context_overflow"
        } else {
          "provider_error"
        }),
      )
      error.set("message", Json::string(failed.message))
      let usage = turn_usage_payload(
        server,
        session_id,
        turn_id,
        TurnUsageReport::{
          turn_usage,
          usage_complete,
          current_context,
          provider_telemetry,
          prompt_plan: prompt_snapshot,
        },
      )
      let public_error = if failed.category == "budget" { server.run_budget_error(session_id) } else { Json::object(error) }
      server.finish_turn(job, "error", error=public_error, provider_reason?=failed.provider_code, usage?=usage)
      server.finish_derived_turn_background(session_id, "failed")
    }
    None =>
      if cancelled || is_cancelled() {
        let _ = server.run_lifecycle_hook(
          session_id,
          generation,
          "TurnEnd",
          Some(turn_id),
          Some("turn cancelled"),
          None,
          is_cancelled,
        )
        let usage = turn_usage_payload(
          server,
          session_id,
          turn_id,
          TurnUsageReport::{
            turn_usage,
            usage_complete,
            current_context,
            provider_telemetry,
            prompt_plan: prompt_snapshot,
          },
        )
        server.finish_turn(job, "cancelled", usage?=usage)
        server.finish_derived_turn_background(session_id, "cancelled")
      } else {
        let _ = server.run_lifecycle_hook(
          session_id,
          generation,
          "TurnEnd",
          Some(turn_id),
          Some("maximum turn steps reached"),
          None,
          is_cancelled,
        )
        let usage = turn_usage_payload(
          server,
          session_id,
          turn_id,
          TurnUsageReport::{
            turn_usage,
            usage_complete,
            current_context,
            provider_telemetry,
            prompt_plan: prompt_snapshot,
          },
        )
        server.finish_turn(job, "max_steps", usage?=usage)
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
        server.finish_turn(
          job,
          "error",
          error=make_obj([
            ("code", Json::string("internal_error")),
            ("message", Json::string("turn execution failed")),
            ("retryable", Json::boolean(false)),
          ]),
        )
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
