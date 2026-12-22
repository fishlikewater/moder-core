async test "workspace config defaults and instruction loading stay inside root" {
  let root = @fs.tmpdir(prefix="moder-workspace-test-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let root_norm = @platform.normalize_path(root)
  let config = @workspace.default_workspace_config(root_norm)
  @test.assert_eq(config.permission_mode, "build")
  @test.assert_eq(config.hooks_file, ".moder/hooks.json")
  @test.assert_eq(config.hooks_trusted, false)
  @test.assert_eq(config.instructions_files.length(), 1)
  @test.assert_eq(config.instructions_files[0], "AGENTS.md")
  @test.assert_eq(
    @workspace.resolve_workspace_file(root_norm, "AGENTS.md"),
    Some(@platform.resolve_workspace_path(root_norm, "AGENTS.md")),
  )
  @test.assert_eq(@workspace.resolve_workspace_file(root_norm, "../outside.txt"), None)
  @test.assert_eq(@workspace.resolve_workspace_file(root_norm, "  "), None)

  @fs.write_text(@platform.path_join(root_norm, "AGENTS.md"), "instructions-body")
  let loaded = @workspace.load_instructions(
    root_norm,
    ["AGENTS.md", "missing.md", "../outside.txt"],
  )
  @test.assert_eq(loaded, "instructions-body")
  let empty = @workspace.load_instructions(root_norm, ["missing.md"])
  @test.assert_eq(empty, "")
  @test.assert_eq(@workspace.is_valid_permission_mode("guarded"), true)
  @test.assert_eq(@workspace.is_valid_permission_mode("turbo"), false)
}

async test "workspace instructions load through Windows verbatim root" {
  let root = @fs.tmpdir(prefix="moder-workspace-verbatim-")
  defer {
    @async.protect_from_cancel(async fn() {
      let _ = try @fs.remove(root, recursive=true, allow_missing=true) catch { _ => () }
    })
  }
  let root_norm = @platform.normalize_path(root)
  @fs.write_text(@platform.path_join(root_norm, "AGENTS.md"), "verbatim-body")
  if @platform.is_windows() {
    let verbatim = "\\\\?\\" + root_norm.replace_all(old="/", new="\\")
    let config = @workspace.default_workspace_config(verbatim)
    @test.assert_eq(config.root, root_norm)
    @test.assert_eq(
      @workspace.resolve_workspace_file(verbatim, "AGENTS.md"),
      Some(@platform.path_join(root_norm, "AGENTS.md")),
    )
    @test.assert_eq(
      @workspace.load_instructions(verbatim, ["AGENTS.md"]),
      "verbatim-body",
    )
  } else {
    @test.assert_eq(
      @workspace.load_instructions(root_norm, ["AGENTS.md"]),
      "verbatim-body",
    )
  }
}
