fn macos_sandbox_capability(probe : Int) -> SandboxCapability {
  if probe == 2 {
    { available: true, kind: "macos-seatbelt", reason: "" }
  } else if probe == -1 {
    {
      available: false,
      kind: "macos-seatbelt",
      reason: "macos_sandbox_exec_unavailable",
    }
  } else {
    {
      available: false,
      kind: "macos-seatbelt",
      reason: "macos_sandbox_probe_failed",
    }
  }
}
