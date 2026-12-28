pub(all) struct SandboxCapability {
  available : Bool
  kind : String
  reason : String
}

pub fn platform_sandbox_capability() -> SandboxCapability {
  if is_windows() {
    {
      available: false,
      kind: "windows-native",
      reason: "windows_native_adapter_unavailable",
    }
  } else {
    {
      available: false,
      kind: "posix-native",
      reason: "posix_native_adapter_unavailable",
    }
  }
}

pub fn sandbox_available() -> Bool {
  platform_sandbox_capability().available
}

pub fn sandbox_unavailable_reason() -> String {
  platform_sandbox_capability().reason
}

pub fn sandbox_capability_json() -> Json {
  let capability = platform_sandbox_capability()
  Json::object(Map([
    ("available", Json::boolean(capability.available)),
    ("kind", Json::string(capability.kind)),
    ("reason", Json::string(capability.reason)),
  ]))
}
