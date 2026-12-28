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
  if policy.sandbox == "platform" && !@platform.sandbox_available() {
    return Some("sandbox_unavailable: " + @platform.sandbox_unavailable_reason())
  }
  None
}
