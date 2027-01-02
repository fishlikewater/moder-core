fn ps_obj(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

fn ps_plan(
  core : String,
  invariants : String,
  workspace : String,
  skills : String,
  host : String,
) -> @context.PromptPlan {
  let plan = @context.PromptPlan::new()
  plan.push(@context.PromptBlock::new(
    "core.test",
    @context.PromptLayer::Core,
    "",
    core,
  ))
  plan.push(@context.PromptBlock::new(
    "invariant.test",
    @context.PromptLayer::Invariant,
    "",
    invariants,
  ))
  plan.push(@context.workspace_instructions_block(workspace))
  plan.push(@context.skills_catalog_block(skills))
  plan.push(@context.host_context_block(host))
  plan
}

fn ps_tools(description : String) -> Array[Json] {
  [
    ps_obj([
      ("name", Json::string("read_file")),
      ("description", Json::string(description)),
    ]),
    ps_obj([("name", Json::string("shell"))]),
  ]
}

fn ps_reasons(snapshot : Json) -> String {
  match json_field(snapshot, "changeReasons") {
    Array(items) => {
      let names : Array[String] = []
      for item in items {
        match item {
          String(value) => names.push(value)
          _ => abort("changeReasons must contain strings")
        }
      }
      names.join(",").to_string()
    }
    _ => abort("changeReasons must be an array")
  }
}

fn ps_partition_digest(snapshot : Json, index : Int) -> String {
  match json_field(snapshot, "partitions") {
    Array(items) => match items[index] {
      Object(_) => json_string_field(items[index], "digest")
      _ => abort("partition must be an object")
    }
    _ => abort("partitions must be an array")
  }
}

fn ps_with_root_field(source : Json, key : String, replacement : Json) -> Json {
  let copy = parse_json(source.stringify())
  match copy {
    Object(map) => map.set(key, replacement)
    _ => abort("snapshot root must be an object")
  }
  copy
}

fn ps_with_partition_field(
  source : Json,
  index : Int,
  key : String,
  replacement : Json,
) -> Json {
  let copy = parse_json(source.stringify())
  match copy {
    Object(root) =>
      match root.get("partitions") {
        Some(Array(items)) =>
          match items[index] {
            Object(partition) => partition.set(key, replacement)
            _ => abort("partition must be an object")
          }
        _ => abort("partitions must be an array")
      }
    _ => abort("snapshot root must be an object")
  }
  copy
}

fn ps_with_cache_key_removed(source : Json) -> Json {
  let copy = parse_json(source.stringify())
  match copy {
    Object(root) =>
      match root.get("cache") {
        Some(Object(cache)) => {
          let _ = cache.remove("key")
        }
        _ => abort("cache must be an object")
      }
    _ => abort("snapshot root must be an object")
  }
  copy
}

test "sha256 hex matches standard vectors" {
  assert_eq(
    @protocol.sha256_hex(""),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
  assert_eq(
    @protocol.sha256_hex("abc"),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
}

test "snapshot partitions and reasons are deterministic" {
  let plan = ps_plan("CORE", "INVARIANTS", "WORKSPACE", "SKILLS", "HOST")
  let tools = ps_tools("read files")
  let first = @protocol.prompt_plan_snapshot(
    plan,
    tools,
    "openai-compatible",
    Some("auto"),
    None,
  )
  let repeat = @protocol.prompt_plan_snapshot(
    plan,
    tools,
    "openai-compatible",
    Some("auto"),
    None,
  )
  assert_eq(first.stringify(), repeat.stringify())
  assert_eq(json_number_field(first, "version"), 1.0)
  assert_eq(ps_reasons(first), "baseline")
  match json_field(first, "partitions") {
    Array(items) => {
      let ids = ["core", "invariants", "workspace", "skills", "tools", "host_context"]
      let scopes = ["stable", "stable", "stable", "stable", "stable", "dynamic"]
      assert_eq(items.length(), 6)
      for index in 0..<6 {
        assert_eq(json_string_field(items[index], "id"), ids[index])
        assert_eq(json_string_field(items[index], "scope"), scopes[index])
        assert_eq(json_string_field(items[index], "digest").length(), 64)
      }
    }
    _ => abort("partitions must be an array")
  }
  let host_digest = ps_partition_digest(first, 5)
  assert_eq(json_string_field(first, "dynamicDigest"), host_digest)
  assert_eq(json_string_field(first, "stablePrefixDigest").length(), 64)
  assert_eq(json_string_field(json_field(first, "cache"), "wire"), "prompt-cache-key")
  assert_eq(json_string_field(json_field(first, "cache"), "key"), "moder")

  let unchanged = @protocol.prompt_plan_snapshot(
    plan,
    tools,
    "openai-compatible",
    Some("auto"),
    Some(first),
  )
  assert_eq(ps_reasons(unchanged), "")
  assert_eq(
    json_field(unchanged, "partitions").stringify(),
    json_field(first, "partitions").stringify(),
  )

  let workspace_changed = @protocol.prompt_plan_snapshot(
    ps_plan("CORE", "INVARIANTS", "WORKSPACE_V2", "SKILLS", "HOST"),
    tools,
    "openai-compatible",
    Some("auto"),
    Some(first),
  )
  assert_eq(ps_reasons(workspace_changed), "workspace")
  assert_eq(ps_partition_digest(workspace_changed, 0), ps_partition_digest(first, 0))
  assert_eq(ps_partition_digest(workspace_changed, 5), host_digest)
  assert_eq(
    json_string_field(workspace_changed, "dynamicDigest"),
    host_digest,
  )
  assert_true(
    ps_partition_digest(workspace_changed, 2) != ps_partition_digest(first, 2),
  )
  assert_true(
    json_string_field(workspace_changed, "stablePrefixDigest") !=
    json_string_field(first, "stablePrefixDigest"),
  )

  let tools_changed = @protocol.prompt_plan_snapshot(
    plan,
    ps_tools("read files and directories"),
    "openai-compatible",
    Some("auto"),
    Some(first),
  )
  assert_eq(ps_reasons(tools_changed), "tools")
  assert_true(
    ps_partition_digest(tools_changed, 4) != ps_partition_digest(first, 4),
  )
  assert_eq(ps_partition_digest(tools_changed, 0), ps_partition_digest(first, 0))

  let all_changed = @protocol.prompt_plan_snapshot(
    ps_plan("CORE_V2", "INVARIANTS_V2", "WORKSPACE_V2", "SKILLS_V2", "HOST_V2"),
    ps_tools("read files and directories"),
    "openai-compatible",
    Some("disabled"),
    Some(first),
  )
  assert_eq(
    ps_reasons(all_changed),
    "core,invariants,workspace,skills,tools,host_context,cache",
  )
  assert_eq(json_string_field(json_field(all_changed, "cache"), "wire"), "none")
  assert_eq(json_string_field(json_field(all_changed, "cache"), "requested"), "disabled")
  assert_eq(json_string_field(json_field(all_changed, "cache"), "key"), "")
}

test "malformed previous snapshot falls back to baseline" {
  let plan = ps_plan("CORE", "INVARIANTS", "WORKSPACE", "SKILLS", "HOST")
  let tools = ps_tools("read files")
  let base = @protocol.prompt_plan_snapshot(
    plan,
    tools,
    "anthropic",
    Some("auto"),
    None,
  )
  assert_eq(ps_reasons(base), "baseline")
  let invalid : Array[Json] = []
  invalid.push(ps_with_root_field(
    base,
    "stablePrefixDigest",
    Json::string("bad"),
  ))
  invalid.push(ps_with_root_field(base, "extra", Json::boolean(true)))
  invalid.push(ps_with_root_field(
    base,
    "changeReasons",
    Json::array([Json::string("mystery")]),
  ))
  invalid.push(ps_with_root_field(
    base,
    "cache",
    ps_obj([
      ("providerKind", Json::string("anthropic")),
      ("optionSupported", Json::boolean(false)),
      ("requested", Json::string("auto")),
      ("wire", Json::string("none")),
      ("key", Json::number(1.0)),
    ]),
  ))
  invalid.push(ps_with_partition_field(
    base,
    0,
    "digest",
    Json::string("bad"),
  ))
  invalid.push(ps_with_partition_field(
    base,
    1,
    "id",
    Json::string("core"),
  ))
  invalid.push(ps_with_partition_field(
    base,
    0,
    "scope",
    Json::string("dynamic"),
  ))
  invalid.push(ps_with_cache_key_removed(base))
  for candidate in invalid {
    let snapshot = @protocol.prompt_plan_snapshot(
      plan,
      tools,
      "anthropic",
      Some("auto"),
      Some(candidate),
    )
    assert_eq(ps_reasons(snapshot), "baseline")
  }
}
