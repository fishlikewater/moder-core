fn linux_sandbox_capability(probe : Int) -> SandboxCapability {
  if probe == 0 {
    { available: true, kind: "linux-bubblewrap", reason: "" }
  } else if probe == -1 {
    {
      available: false,
      kind: "linux-bubblewrap",
      reason: "linux_bwrap_missing",
    }
  } else if probe == -3 {
    {
      available: false,
      kind: "linux-bubblewrap",
      reason: "linux_bash_missing",
    }
  } else {
    {
      available: false,
      kind: "linux-bubblewrap",
      reason: "linux_user_namespace_unavailable",
    }
  }
}
