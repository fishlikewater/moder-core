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

test "requested platform sandbox is rejected without a native adapter" {
  let policy = { ..@permissions.ExecutionPolicy::default(), sandbox: "platform" }
  assert_eq(
    @permissions.execution_policy_denies(policy, "read_file"),
    Some("sandbox_unavailable: " + @platform.sandbox_unavailable_reason()),
  )
}
