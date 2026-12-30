test "default execution policy is valid and bounded" {
  let policy = @permissions.ExecutionPolicy::default()
  assert_true(policy.is_valid())
  assert_true(policy.max_output_bytes > 0)
  assert_true(policy.max_duration_ms > 0)
  assert_eq(@permissions.execution_policy_denies(policy, "read_file"), None)
}

test "execution policy can deny process and network tools" {
  let policy = {
    ..@permissions.ExecutionPolicy::default(),
    process: "deny",
    network: "deny",
  }
  assert_eq(
    @permissions.execution_policy_denies(policy, "shell"),
    Some("process_execution_denied"),
  )
  assert_eq(
    @permissions.execution_policy_denies(policy, "fetch_url"),
    Some("network_access_denied"),
  )
}

test "platform sandbox rejects unsupported policy combinations before launch" {
  let base = {
    ..@permissions.ExecutionPolicy::default(),
    sandbox: "platform",
    network: "deny",
  }
  let unsupported : Array[@permissions.ExecutionPolicy] = [
    { ..base, filesystem: "unrestricted" },
    { ..base, network: "allowlist" },
    { ..base, process: "unrestricted" },
    { ..base, environment: "allowlist" },
  ]
  for policy in unsupported {
    match @permissions.execution_policy_denies(policy, "read_file") {
      Some(reason) =>
        if @platform.sandbox_available() {
          assert_true(reason.has_prefix("sandbox_policy_unsupported: "))
        } else {
          assert_eq(
            reason,
            "sandbox_unavailable: " + @platform.sandbox_unavailable_reason(),
          )
        }
      None => fail("unsupported sandbox policy must be rejected")
    }
  }
}

test "platform sandbox capability is fail closed" {
  let policy = {
    ..@permissions.ExecutionPolicy::default(),
    sandbox: "platform",
    network: "deny",
  }
  if @platform.sandbox_available() {
    assert_eq(@permissions.execution_policy_denies(policy, "shell"), None)
  } else {
    assert_eq(
      @permissions.execution_policy_denies(policy, "shell"),
      Some("sandbox_unavailable: " + @platform.sandbox_unavailable_reason()),
    )
  }
}

test "ordinary enforcement reports truthful scope and rejects unenforced strong policies" {
  let ordinary = @permissions.ExecutionPolicy::default()
  assert_eq(
    @permissions.execution_policy_unsupported_ordinary_reason(ordinary),
    None,
  )
  assert_eq(
    @permissions.execution_policy_unsupported_ordinary_reason({
      ..ordinary,
      network: "allowlist",
    }),
    Some("network_allowlist_requires_platform_sandbox"),
  )
  assert_eq(
    @permissions.execution_policy_unsupported_ordinary_reason({
      ..ordinary,
      environment: "stripped",
    }),
    Some("environment_stripped_requires_platform_sandbox"),
  )
  let enforcement = @permissions.execution_policy_enforcement_json(ordinary)
  match enforcement {
    Object(map) => {
      assert_eq(
        match map.get("mode") { Some(String("ordinary")) => true; _ => false },
        true,
      )
      assert_eq(
        match map.get("osIsolation") { Some(False) => true; _ => false },
        true,
      )
      assert_eq(
        match map.get("processLimit") { Some(String("not-enforced")) => true; _ => false },
        true,
      )
    }
    _ => fail("enforcement must be a JSON object")
  }
  let sandbox_policy = {
    ..ordinary,
    sandbox: "platform",
    network: "deny",
    environment: "stripped",
  }
  if @platform.sandbox_available() {
    let sandbox_enforcement = @permissions.execution_policy_enforcement_json(sandbox_policy)
    match sandbox_enforcement {
      Object(map) => {
        assert_eq(
          match map.get("mode") { Some(String("platform-sandbox")) => true; _ => false },
          true,
        )
        assert_eq(
          match map.get("osIsolation") { Some(True) => true; _ => false },
          true,
        )
      }
      _ => fail("sandbox enforcement must be a JSON object")
    }
  } else {
    let reason = @permissions.execution_policy_denies(sandbox_policy, "shell")
    assert_eq(
      match reason {
        Some(value) => value.has_prefix("sandbox_unavailable: ")
        None => false
      },
      true,
    )
  }
}
