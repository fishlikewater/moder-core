pub fn build_turn_prompt_plan(
  is_custom_agent : Bool,
  profile_prompt : String,
  turn_override : String,
  turn_system_text : String,
  workspace_instructions : String,
  skills_catalog : String,
) -> @context.PromptPlan {
  let plan = prompt_plan_for_turn(
    is_custom_agent,
    profile_prompt,
    turn_override,
  )
  if !is_custom_agent {
    plan.push(
      @context.workspace_instructions_block(workspace_instructions),
    )
    plan.push(@context.skills_catalog_block(skills_catalog))
  }
  plan.push(@context.host_context_block(turn_system_text))
  plan
}

pub fn build_prompt_snapshot(
  plan : @context.PromptPlan,
  tool_specs : Array[Json],
  provider_kind : String,
  prompt_cache : String?,
  previous_snapshot : Json?,
) -> Json {
  @protocol.prompt_plan_snapshot(
    plan,
    tool_specs,
    provider_kind,
    prompt_cache,
    previous_snapshot,
  )
}

pub fn build_prepared_prompt_snapshot(
  plan : @context.PromptPlan,
  tool_specs : Array[Json],
  provider_kind : String,
  request_options : Json?,
  prepared : Result[@model.AgentRequest, @model.ProviderFailure],
  previous_snapshot : Json?,
) -> Json? {
  match prepared {
    Ok(request) =>
      Some(build_prompt_snapshot(
        plan,
        tool_specs,
        provider_kind,
        request.options.prompt_cache,
        previous_snapshot,
      ))
    Err(error) =>
      match (
        error.provider_code,
        @model.prompt_cache_option_from_request_options(request_options),
      ) {
        (Some("unsupported_promptCache"), Some(requested)) =>
          Some(build_prompt_snapshot(
            plan,
            tool_specs,
            provider_kind,
            Some(requested),
            previous_snapshot,
          ))
        _ => None
      }
  }
}
