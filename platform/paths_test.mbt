test "normalize_path resolves dot and parent segments" {
  assert_eq(@platform.normalize_path("a/./b/../c"), "a/c")
  assert_eq(@platform.normalize_path("a\\b\\..\\c"), "a/c")
  assert_eq(@platform.normalize_path("../x"), "../x")
  assert_eq(@platform.normalize_path("C:\\Work\\Proj\\..\\Proj\\src\\"), "C:/Work/Proj/src")
  assert_eq(@platform.normalize_path("/tmp/../var/./log"), "/var/log")
}

test "workspace boundary rejects traversal and prefix lookalikes" {
  let root = "C:/Work/proj"
  assert_true(@platform.is_within_workspace(root, "C:/Work/proj/src/a.mbt"))
  assert_true(@platform.is_within_workspace(root, "C:/Work/proj"))
  assert_false(@platform.is_within_workspace(root, "C:/Work/proj2/a.mbt"))
  assert_false(@platform.is_within_workspace(root, "C:/Work/other/a.mbt"))
  assert_eq(
    @platform.resolve_workspace_path("C:/Work/proj", "src/../README.md"),
    "C:/Work/proj/README.md",
  )
  assert_eq(
    @platform.resolve_workspace_path("C:/Work/proj", "../escape.txt"),
    "C:/Work/escape.txt",
  )
  assert_eq(
    @platform.relative_to_workspace("C:/Work/proj", "C:/Work/proj/src/a.mbt"),
    "src/a.mbt",
  )
  assert_eq(@platform.path_join("C:/Work/proj", "/src/a.mbt"), "C:/Work/proj/src/a.mbt")
  assert_eq(@platform.parent_dir("C:/Work/proj/src/a.mbt"), "C:/Work/proj/src")
  assert_eq(@platform.base_name("C:/Work/proj/src/a.mbt"), "a.mbt")
}

async test "resolve_shell honors MODER_SHELL override" {
  let original = @env.get_env_var("MODER_SHELL")
  @env.set_env_var("MODER_SHELL", "custom-shell")
  let spec = @platform.resolve_shell()
  assert_eq(spec.program, "custom-shell")
  assert_eq(spec.args_prefix, ["-lc"])
  @env.set_env_var("MODER_SHELL", "pwsh")
  let ps = @platform.resolve_shell()
  assert_eq(ps.program, "pwsh")
  assert_eq(ps.args_prefix, ["-NoLogo", "-NoProfile", "-Command"])
  match original {
    Some(value) => @env.set_env_var("MODER_SHELL", value)
    None => @env.unset_env_var("MODER_SHELL")
  }
}
