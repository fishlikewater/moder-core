pub(all) struct ExecutionPolicy {
  filesystem : String
  network : String
  process : String
  environment : String
  sandbox : String
  max_output_bytes : Int
  max_duration_ms : Int
  max_processes : Int
}

pub fn ExecutionPolicy::default() -> ExecutionPolicy {
  {
    filesystem: "workspace",
    network: "approval",
    process: "restricted",
    environment: "inherited",
    sandbox: "none",
    max_output_bytes: 1048576,
    max_duration_ms: 120000,
    max_processes: 16,
  }
}

pub fn ExecutionPolicy::is_valid(self : ExecutionPolicy) -> Bool {
  (self.filesystem == "workspace" ||
    self.filesystem == "additional-dirs" ||
    self.filesystem == "unrestricted") &&
  (self.network == "deny" ||
    self.network == "approval" ||
    self.network == "allowlist" ||
    self.network == "unrestricted") &&
  (self.process == "deny" ||
    self.process == "restricted" ||
    self.process == "unrestricted") &&
  (self.environment == "inherited" ||
    self.environment == "allowlist" ||
    self.environment == "stripped") &&
    (self.sandbox == "none" || self.sandbox == "platform") &&
    self.max_output_bytes > 0 &&
  self.max_duration_ms > 0 &&
  self.max_processes > 0
}

pub fn ExecutionPolicy::to_json(self : ExecutionPolicy) -> Json {
  let map : Map[String, Json] = Map([])
  map.set("filesystem", Json::string(self.filesystem))
  map.set("network", Json::string(self.network))
  map.set("process", Json::string(self.process))
  map.set("environment", Json::string(self.environment))
  map.set("sandbox", Json::string(self.sandbox))
  map.set(
    "maxOutputBytes",
    Json::number(self.max_output_bytes.to_double(), repr=self.max_output_bytes.to_string()),
  )
  map.set(
    "maxDurationMs",
    Json::number(self.max_duration_ms.to_double(), repr=self.max_duration_ms.to_string()),
  )
  map.set(
    "maxProcesses",
    Json::number(self.max_processes.to_double(), repr=self.max_processes.to_string()),
  )
  Json::object(map)
}

pub fn execution_policy_denies(
  policy : ExecutionPolicy,
  tool : String,
) -> String? {
  if !policy.is_valid() {
    return Some("invalid_execution_policy")
  }
  if tool == "shell" && policy.process == "deny" {
    return Some("process_execution_denied")
  }
  if (tool == "fetch_url" || tool == "image_generate") &&
    policy.network == "deny" {
    return Some("network_access_denied")
  }
  execution_policy_sandbox_error(policy)
}

pub fn execution_policy_sandbox_error(
  policy : ExecutionPolicy,
) -> String? {
  if policy.sandbox != "platform" {
    return None
  }
  if !policy.is_valid() {
    return Some("invalid_execution_policy")
  }
  if !@platform.sandbox_available() {
    return Some("sandbox_unavailable: " + @platform.sandbox_unavailable_reason())
  }
  match @platform.sandbox_policy_violation(
    policy.filesystem,
    policy.network,
    policy.process,
    policy.environment,
  ) {
    Some(reason) => Some("sandbox_policy_unsupported: " + reason)
    None => None
  }
}

pub fn execution_policy_unsupported_ordinary_reason(
  policy : ExecutionPolicy,
) -> String? {
  if policy.sandbox == "platform" {
    return None
  }
  if policy.network == "allowlist" {
    return Some("network_allowlist_requires_platform_sandbox")
  }
  if policy.environment == "allowlist" {
    return Some("environment_allowlist_requires_platform_sandbox")
  }
  if policy.environment == "stripped" {
    return Some("environment_stripped_requires_platform_sandbox")
  }
  None
}

pub fn execution_policy_enforcement_json(policy : ExecutionPolicy) -> Json {
  let capability = @platform.platform_sandbox_capability()
  let sandboxed = policy.sandbox == "platform" && capability.available
  let process_limit_mode = if !sandboxed {
    "not-enforced"
  } else if capability.kind == "windows-appcontainer" {
    "hard"
  } else {
    "supervised"
  }
  let entries : Map[String, Json] = Map([
    (
      "mode",
      Json::string(if sandboxed { "platform-sandbox" } else { "ordinary" }),
    ),
    ("osIsolation", Json::boolean(sandboxed)),
    (
      "filesystem",
      Json::string(if sandboxed { "os-enforced" } else { "not-enforced" }),
    ),
    (
      "network",
      Json::string(if sandboxed { "os-enforced" } else { "not-enforced" }),
    ),
    (
      "environment",
      Json::string(if sandboxed { "os-enforced" } else { "not-enforced" }),
    ),
    ("processLimit", Json::string(process_limit_mode)),
    ("durationLimit", Json::string("supervised")),
    ("outputLimit", Json::string("byte-bounded")),
  ])
  Json::object(entries)
}

pub fn ExecutionPolicy::to_sandbox_request(
  self : ExecutionPolicy,
  program : String,
  shell_kind : Int,
  command : String,
  workspace_root : String,
  output_path : String,
  marker_path : String,
  requested_timeout_ms : Int,
) -> (@platform.SandboxRequest?, String?) {
  match execution_policy_sandbox_error(self) {
    Some(error) => (None, Some(error))
    None => {
      let timeout_ms = @platform.effective_timeout_ms(
        requested_timeout_ms,
        self.max_duration_ms,
      )
      (
        Some({
          program,
          shell_kind,
          command,
          workspace_root,
          output_path,
          marker_path,
          timeout_ms,
          max_output_bytes: self.max_output_bytes,
          max_processes: self.max_processes,
          allow_network: self.network == "unrestricted",
          strip_environment: self.environment == "stripped",
        }),
        None,
      )
    }
  }
}
