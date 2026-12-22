test "normalize_path resolves dot and parent segments" {
  assert_eq(@platform.normalize_path("a/./b/../c"), "a/c")
  assert_eq(@platform.normalize_path("a\\b\\..\\c"), "a/c")
  assert_eq(@platform.normalize_path("../x"), "../x")
  assert_eq(@platform.normalize_path("C:\\Work\\Proj\\..\\Proj\\src\\"), "C:/Work/Proj/src")
  assert_eq(@platform.normalize_path("/tmp/../var/./log"), "/var/log")
  assert_eq(@platform.normalize_path("///tmp/../var/./log"), "/var/log")
}

test "normalize_path decodes Windows verbatim and UNC paths" {
  assert_eq(
    @platform.normalize_path("\\\\?\\C:\\Work\\Proj\\..\\Proj\\src\\"),
    "C:/Work/Proj/src",
  )
  assert_eq(
    @platform.normalize_path("//?/C:/Work/Proj"),
    "C:/Work/Proj",
  )
  assert_eq(
    @platform.normalize_path("\\\\?\\UNC\\Server\\Share\\folder\\..\\file.txt"),
    "//Server/Share/file.txt",
  )
  assert_eq(
    @platform.normalize_path("//?/unc/Server/Share/folder/./"),
    "//Server/Share/folder",
  )
  assert_eq(
    @platform.normalize_path("\\\\Server\\Share\\folder\\..\\file.txt"),
    "//Server/Share/file.txt",
  )
  assert_eq(
    @platform.normalize_path("\\\\?\\UNC\\server"),
    "//?/UNC/server",
  )
  assert_eq(
    @platform.normalize_path("\\\\.\\COM1"),
    "//./COM1",
  )
  assert_true(@platform.is_absolute_path("\\\\?\\C:\\Work\\Proj"))
  assert_true(@platform.is_absolute_path("//?/UNC/Server/Share/Proj"))
  assert_true(@platform.is_windows_namespaced_path("\\\\.\\COM1"))
  assert_true(
    @platform.is_windows_namespaced_path("\\\\?\\Volume{abc}\\file"),
  )
  assert_false(@platform.is_windows_namespaced_path("\\\\?\\C:\\Work\\Proj"))
  assert_false(
    @platform.is_windows_namespaced_path("\\\\?\\UNC\\Server\\Share\\Proj"),
  )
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
  assert_eq(@platform.parent_dir("C:/"), "C:/")
  assert_eq(@platform.parent_dir("C:/foo"), "C:/")
  assert_eq(@platform.path_join("/", "foo"), "/foo")
  assert_eq(@platform.path_join("C:/", "foo"), "C:/foo")
  assert_eq(@platform.parent_dir("//Server/Share"), "//Server/Share")
  assert_eq(@platform.parent_dir("//Server/Share/Proj"), "//Server/Share")
}

test "verbatim paths resolve and enforce workspace and UNC boundaries" {
  assert_eq(
    @platform.resolve_workspace_path(
      "\\\\?\\C:\\Work\\Proj",
      "src\\main.mbt",
    ),
    "C:/Work/Proj/src/main.mbt",
  )
  assert_eq(
    @platform.resolve_workspace_path(
      "C:/Work/Proj",
      "\\\\?\\C:\\Work\\Proj\\src\\main.mbt",
    ),
    "C:/Work/Proj/src/main.mbt",
  )
  assert_eq(
    @platform.resolve_workspace_path(
      "\\\\?\\UNC\\Server\\Share\\Proj",
      "src/main.mbt",
    ),
    "//Server/Share/Proj/src/main.mbt",
  )
  assert_eq(
    @platform.relative_to_workspace(
      "C:/Work/Proj",
      "\\\\?\\C:\\Work\\Proj\\src\\main.mbt",
    ),
    "src/main.mbt",
  )
  assert_eq(
    @platform.path_join("\\\\?\\C:\\Work\\Proj", "src/a.mbt"),
    "C:/Work/Proj/src/a.mbt",
  )
  let unc_root = "//Server/Share/Proj"
  assert_true(
    @platform.is_within_workspace(
      unc_root,
      "\\\\?\\UNC\\Server\\Share\\Proj\\src\\main.mbt",
    ),
  )
  assert_true(
    @platform.is_within_workspace(
      "\\\\?\\UNC\\Server\\Share\\Proj",
      "//Server/Share/Proj/src/main.mbt",
    ),
  )
  assert_false(
    @platform.is_within_workspace(unc_root, "//Server/Share/Proj2/a.mbt"),
  )
  assert_false(
    @platform.is_within_workspace(unc_root, "//Server/Other/Proj/a.mbt"),
  )
}

test "to_os_path preserves canonical form and extends long Windows paths" {
  assert_eq(@platform.to_os_path("C:\\Work\\Proj"), "C:/Work/Proj")
  if @platform.is_windows() {
    assert_eq(
      @platform.to_os_path("\\\\?\\UNC\\Server\\Share\\file.txt"),
      "\\\\Server\\Share\\file.txt",
    )
  }
  if @platform.is_windows() {
    let builder = StringBuilder()
    builder.write_string("C:/")
    for _ in 0..<250 {
      builder.write_string("a")
    }
    let extended = @platform.to_os_path(builder.to_string())
    assert_true(extended.has_prefix("\\\\?\\C:\\"))
    assert_true(extended.contains("\\"))
    let reserved = @platform.to_os_path("C:/Work/CON.txt")
    assert_true(reserved.has_prefix("\\\\?\\C:\\"))
    let trailing_dot = @platform.to_os_path("C:/Work/name.")
    assert_true(trailing_dot.has_prefix("\\\\?\\C:\\"))
  }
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
