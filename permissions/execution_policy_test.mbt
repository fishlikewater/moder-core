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
