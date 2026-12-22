test "default prompt plan renders ordered modular blocks" {
  let plan = @agent.default_prompt_plan()
  let ids = plan.block_ids()
  assert_eq(ids.length(), 7)
  assert_eq(ids[0], "core.identity")
  assert_eq(ids[1], "core.planning")
  assert_eq(ids[2], "core.tools")
  assert_eq(ids[3], "core.engineering")
  assert_eq(ids[4], "core.communication")
  assert_eq(ids[5], "invariant.safety")
  assert_eq(ids[6], "invariant.trust")
  match plan.blocks[0].layer {
    @context.PromptLayer::Core => ()
    _ => fail("identity block should be in the replaceable core layer")
  }
  match plan.blocks[5].layer {
    @context.PromptLayer::Invariant => ()
    _ => fail("safety block should be in the invariant layer")
  }
  let text = plan.render()
  assert_true(
    text.has_prefix(
      "You are Moder, an embeddable coding agent kernel built for software engineering tasks.",
    ),
  )
  assert_true(text.contains("\n\nUnderstanding and planning:\n- "))
  assert_true(text.contains("\n\nTools and execution:\n- "))
  assert_true(text.contains("\n\nEngineering and verification:\n- "))
  assert_true(text.contains("\n\nCommunication and delivery:\n- "))
  assert_true(
    text.contains(
      "\n\nGeneral safety constraints (apply to every agent configuration):\n1. Sensitive information:",
    ),
  )
  assert_true(
    text.contains(
      "\n\nInstruction priority and trust boundaries:\n1. System rules",
    ),
  )
}

test "prompt plan ignores blank blocks and duplicate ids" {
  let plan = @context.PromptPlan::new()
  plan.push(
    @context.PromptBlock::new(
      "one",
      @context.PromptLayer::Core,
      "One",
      "first",
    ),
  )
  plan.push(
    @context.PromptBlock::new(
      "one",
      @context.PromptLayer::Core,
      "One",
      "second",
    ),
  )
  plan.push(
    @context.PromptBlock::new(
      "blank",
      @context.PromptLayer::Host,
      "",
      " \n\t ",
    ),
  )
  plan.push(
    @context.PromptBlock::new(
      "two",
      @context.PromptLayer::Host,
      "",
      "raw\nvalue",
    ),
  )
  assert_eq(plan.blocks.length(), 2)
  assert_eq(plan.render(), "One:\nfirst\n\nraw\nvalue")
}

test "prompt plan replacement preserves invariants and precedence" {
  let default_text = @agent.default_prompt_plan().render()
  assert_eq(@agent.prompt_plan_for_turn(false, "", "").render(), default_text)
  assert_eq(
    @agent.prompt_plan_for_turn(false, "", " \t\n ").render(),
    default_text,
  )

  let profile_plan = @agent.prompt_plan_for_turn(true, "PROFILE PROMPT", "   ")
  let profile_ids = profile_plan.block_ids()
  assert_eq(profile_ids.length(), 3)
  assert_eq(profile_ids[0], "profile.system_prompt")
  assert_eq(profile_ids[1], "invariant.safety")
  assert_eq(profile_ids[2], "invariant.trust")
  let profile_text = profile_plan.render()
  assert_true(
    profile_text.has_prefix(
      "PROFILE PROMPT\n\nGeneral safety constraints (apply to every agent configuration):",
    ),
  )
  assert_eq(profile_text.contains("You are Moder"), false)
  assert_true(profile_text.contains("Instruction priority and trust boundaries"))

  let override_plan = @agent.prompt_plan_for_turn(
    true,
    "PROFILE PROMPT",
    "TURN OVERRIDE PROMPT",
  )
  let override_ids = override_plan.block_ids()
  assert_eq(override_ids.length(), 3)
  assert_eq(override_ids[0], "host.system_prompt")
  assert_eq(override_ids[1], "invariant.safety")
  assert_eq(override_ids[2], "invariant.trust")
  let override_text = override_plan.render()
  assert_true(
    override_text.has_prefix(
      "TURN OVERRIDE PROMPT\n\nGeneral safety constraints (apply to every agent configuration):",
    ),
  )
  assert_eq(override_text.contains("PROFILE PROMPT"), false)
  assert_eq(override_text.contains("You are Moder"), false)
  assert_true(
    override_text.contains("Instruction priority and trust boundaries"),
  )
}
