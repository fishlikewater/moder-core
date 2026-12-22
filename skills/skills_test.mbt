async fn write_skill_file(
  root : String,
  relative : String,
  content : String,
) -> Unit {
  let path = @platform.path_join(root, relative)
  let parent = @platform.parent_dir(path)
  let _ = @fs.mkdir(parent, recursive=true, allow_existing=true)
  @fs.write_text(path, content)
}

async test "discover parses frontmatter and loads body in directory order" {
  let root = @fs.tmpdir(prefix="moder-skills-root-")
  let outside = @fs.tmpdir(prefix="moder-skills-outside-")
  defer {
    @async.protect_from_cancel(async fn() {
      for path in [root, outside] {
        let _ = try @fs.remove(path, recursive=true, allow_missing=true) catch { _ => () }
      }
    })
  }
  let root_norm = @platform.normalize_path(root)
  let outside_norm = @platform.normalize_path(outside)
  write_skill_file(
    root_norm,
    ".moder/skills/deploy/SKILL.md",
    "---\nname: deploy\ndescription: \"Deploy checklist\"\nallowed-tools: [read_file, shell]\n---\n\nRUN-DEPLOY-STEPS\nSee checklist.md\n",
  )
  write_skill_file(
    root_norm,
    ".agents/skills/review/SKILL.md",
    "---\nname: review\ndescription: 'Review changes'\nallowed-tools: read_file, grep\n---\nREVIEW-BODY\n",
  )
  write_skill_file(
    root_norm,
    ".agents/skills/duplicate/SKILL.md",
    "---\nname: deploy\ndescription: Duplicate deploy\n---\nSHOULD-NOT-WIN\n",
  )
  write_skill_file(
    root_norm,
    "custom/fallback/SKILL.md",
    "---\ndescription: Fallback named skill\n---\nFALLBACK-BODY\n",
  )
  @fs.mkdir(@platform.path_join(root_norm, ".moder/skills/no_file"), recursive=true, allow_existing=true)
  write_skill_file(
    outside_norm,
    "escape/SKILL.md",
    "---\nname: escape\ndescription: Outside skill\n---\nOUTSIDE\n",
  )
  let catalog = @skills.SkillCatalog::discover(
    root_norm,
    [".moder/skills", ".agents/skills", "custom", "../" + @platform.base_name(outside_norm)],
  )
  assert_eq(catalog.is_empty(), false)
  assert_eq(catalog.find("deploy") is Some(_), true)
  assert_eq(catalog.find("review") is Some(_), true)
  assert_eq(catalog.find("fallback") is Some(_), true)
  assert_true(catalog.find("escape") is None)
  assert_true(catalog.find("duplicate") is None)
  match catalog.find("deploy") {
    Some(skill) => {
      assert_eq(skill.description, "Deploy checklist")
      assert_eq(skill.allowed_tools, ["read_file", "shell"])
      assert_eq(skill.directory, @platform.normalize_path(@platform.path_join(root_norm, ".moder/skills/deploy")))
      let body = @skills.load_body(skill)
      assert_eq(body, "RUN-DEPLOY-STEPS\nSee checklist.md")
      let rendered = @skills.render_skill_text(skill, body)
      assert_true(rendered.contains("<skill_content name=\"deploy\">"))
      assert_true(rendered.contains("RUN-DEPLOY-STEPS"))
      assert_true(rendered.contains("Base directory for this skill: " + skill.directory))
    }
    None => fail("deploy skill missing")
  }
  match catalog.find("review") {
    Some(skill) => {
      assert_eq(skill.description, "Review changes")
      assert_eq(skill.allowed_tools, ["read_file", "grep"])
    }
    None => fail("review skill missing")
  }
  match catalog.find("fallback") {
    Some(skill) => {
      assert_eq(skill.name, "fallback")
      assert_eq(skill.description, "Fallback named skill")
    }
    None => fail("fallback skill missing")
  }
  let prompt = catalog.prompt()
  assert_true(prompt.contains("- deploy: Deploy checklist"))
  assert_true(prompt.contains("- review: Review changes"))
  assert_true(prompt.contains("- fallback: Fallback named skill"))
  assert_false(prompt.contains("Duplicate deploy"))
  let loaded = @skills.render_skill(catalog, "review")
  match loaded {
    Some(text) => assert_true(text.contains("REVIEW-BODY"))
    None => fail("expected rendered review skill")
  }
  assert_eq(@skills.render_skill(catalog, "missing"), None)
  let empty = @skills.SkillCatalog::discover(root_norm, [".moder/empty-skills"])
  assert_eq(empty.is_empty(), true)
  assert_eq(empty.prompt(), "")
}
