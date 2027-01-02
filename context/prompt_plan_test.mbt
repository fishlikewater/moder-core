test "canonical layers keep dynamic host context last" {
  let plan = @context.PromptPlan::new()
  plan.push(
    @context.PromptBlock::new(
      "host.context",
      @context.PromptLayer::Host,
      "",
      "HOST_DYNAMIC",
    ),
  )
  plan.push(
    @context.PromptBlock::new(
      "workspace.instructions",
      @context.PromptLayer::Workspace,
      "Workspace instructions",
      "WORKSPACE_RULE",
    ),
  )
  plan.push(
    @context.PromptBlock::new(
      "skills.catalog",
      @context.PromptLayer::Skills,
      "Skills catalog",
      "SKILLS_CATALOG",
    ),
  )
  plan.push(
    @context.PromptBlock::new(
      "core.identity",
      @context.PromptLayer::Core,
      "",
      "CORE_IDENTITY",
    ),
  )
  plan.push(
    @context.PromptBlock::new(
      "invariant.safety",
      @context.PromptLayer::Invariant,
      "",
      "INVARIANT_SAFETY",
    ),
  )
  let ids = plan.block_ids()
  assert_eq(ids.length(), 5)
  assert_eq(ids[0], "core.identity")
  assert_eq(ids[1], "invariant.safety")
  assert_eq(ids[2], "workspace.instructions")
  assert_eq(ids[3], "skills.catalog")
  assert_eq(ids[4], "host.context")
  assert_true(plan.render().has_suffix("HOST_DYNAMIC"))
}

test "partition rendering rejoins to the full render" {
  let plan = @context.PromptPlan::new()
  plan.push(@context.host_context_block("HOST_TEXT"))
  plan.push(@context.workspace_instructions_block("WORKSPACE_TEXT"))
  plan.push(@context.skills_catalog_block("SKILLS_TEXT"))
  plan.push(
    @context.PromptBlock::new(
      "host.system_prompt",
      @context.PromptLayer::Override,
      "",
      "OVERRIDE_TEXT",
    ),
  )
  plan.push(
    @context.PromptBlock::new(
      "invariant.safety",
      @context.PromptLayer::Invariant,
      "",
      "INVARIANT_TEXT",
    ),
  )
  let parts : Array[String] = []
  for rank in 0..<5 {
    let rendered = plan.render_rank(rank)
    if !rendered.is_empty() {
      parts.push(rendered)
    }
  }
  assert_eq(parts.join("\n\n").to_string(), plan.render())
  assert_eq(plan.render_rank(0), "OVERRIDE_TEXT")
  assert_eq(plan.render_rank(4), "HOST_TEXT")
  assert_eq(plan.render_rank(5), "")
}

test "duplicate ids and blank blocks keep first non-blank precedence" {
  let plan = @context.PromptPlan::new()
  plan.push(
    @context.PromptBlock::new(
      "same",
      @context.PromptLayer::Host,
      "",
      "FIRST_HOST",
    ),
  )
  plan.push(
    @context.PromptBlock::new(
      "blank",
      @context.PromptLayer::Core,
      "",
      " \n\t ",
    ),
  )
  plan.push(
    @context.PromptBlock::new(
      "same",
      @context.PromptLayer::Core,
      "",
      "SECOND_CORE",
    ),
  )
  plan.push(
    @context.PromptBlock::new(
      "same",
      @context.PromptLayer::Host,
      "",
      "SECOND_HOST",
    ),
  )
  plan.push(
    @context.PromptBlock::new(
      "core.later",
      @context.PromptLayer::Core,
      "",
      "CORE_LATER",
    ),
  )
  assert_eq(plan.block_ids().join(",").to_string(), "core.later,same")
  match plan.blocks[1].layer {
    @context.PromptLayer::Host =>
      assert_eq(plan.blocks[1].content, "FIRST_HOST")
    _ => fail("first non-blank duplicate block should stay in its original layer")
  }
  assert_eq(plan.render(), "CORE_LATER\n\nFIRST_HOST")
}
