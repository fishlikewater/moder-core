pub(all) struct HookCommand {
  command : String
  args : Array[String]
  kind : String
  timeout_ms : Int
  matcher : String
  enabled : Bool
  on_error : String
}

pub(all) struct HookConfig {
  enabled : Bool
  default_timeout_ms : Int
  total_timeout_ms : Int
  events : Map[String, Array[HookCommand]]
}

pub fn HookConfig::default_config() -> HookConfig {
  {
    enabled: true,
    default_timeout_ms: 60000,
    total_timeout_ms: 300000,
    events: Map([]),
  }
}

pub fn HookConfig::empty() -> HookConfig {
  {
    enabled: false,
    default_timeout_ms: 60000,
    total_timeout_ms: 300000,
    events: Map([]),
  }
}

pub(all) struct HookRunner {
  root : String
  config : HookConfig
  trusted : Bool
}

pub(all) struct HookEvent {
  event_name : String
  session_id : String
  turn_id : String?
  tool_name : String?
  call_id : String?
  tool_input : Json?
  tool_output : String?
  error : String?
  prompt : String?
  response_text : String?
  mode : String?
  workspace_root : String
}

pub fn HookEvent::new(
  event_name : String,
  session_id : String,
  workspace_root : String,
) -> HookEvent {
  {
    event_name: event_name,
    session_id: session_id,
    turn_id: None,
    tool_name: None,
    call_id: None,
    tool_input: None,
    tool_output: None,
    error: None,
    prompt: None,
    response_text: None,
    mode: None,
    workspace_root: workspace_root,
  }
}

fn hook_make_object(entries : Array[(String, Json)]) -> Json {
  let map : Map[String, Json] = Map([])
  for entry in entries {
    map.set(entry.0, entry.1)
  }
  Json::object(map)
}

pub fn HookEvent::to_json(self : HookEvent) -> Json {
  let entries : Array[(String, Json)] = [
    ("hookEventName", Json::string(self.event_name)),
    ("hook_event_name", Json::string(self.event_name)),
    ("sessionId", Json::string(self.session_id)),
    ("session_id", Json::string(self.session_id)),
    ("cwd", Json::string(self.workspace_root)),
  ]
  match self.turn_id {
    Some(value) => {
      entries.push(("turnId", Json::string(value)))
      entries.push(("turn_id", Json::string(value)))
    }
    None => ()
  }
  match self.mode {
    Some(value) => {
      entries.push(("permissionMode", Json::string(value)))
      entries.push(("permission_mode", Json::string(value)))
    }
    None => ()
  }
  match self.tool_name {
    Some(value) => {
      entries.push(("toolName", Json::string(value)))
      entries.push(("tool_name", Json::string(value)))
    }
    None => ()
  }
  match self.call_id {
    Some(value) => {
      entries.push(("toolCallId", Json::string(value)))
      entries.push(("tool_use_id", Json::string(value)))
    }
    None => ()
  }
  match self.tool_input {
    Some(value) => {
      entries.push(("toolInput", value))
      entries.push(("tool_input", value))
    }
    None => ()
  }
  match self.tool_output {
    Some(value) => {
      entries.push(("toolResponse", Json::string(value)))
      entries.push(("tool_response", Json::string(value)))
    }
    None => ()
  }
  match self.error {
    Some(value) => entries.push(("error", Json::string(value)))
    None => ()
  }
  match self.prompt {
    Some(value) => entries.push(("prompt", Json::string(value)))
    None => ()
  }
  match self.response_text {
    Some(value) => {
      entries.push(("responseText", Json::string(value)))
      entries.push(("last_assistant_message", Json::string(value)))
    }
    None => ()
  }
  hook_make_object(entries)
}

pub(all) struct HookAudit {
  event_name : String
  index : Int
  status : String
  exit_code : Int
  duration_ms : Int
  reason : String
}

pub fn HookAudit::to_json(self : HookAudit) -> Json {
  let entries : Array[(String, Json)] = [
    ("event", Json::string(self.event_name)),
    ("index", Json::number(self.index.to_double(), repr=self.index.to_string())),
    ("status", Json::string(self.status)),
    ("exitCode", Json::number(self.exit_code.to_double(), repr=self.exit_code.to_string())),
    (
      "durationMs",
      Json::number(self.duration_ms.to_double(), repr=self.duration_ms.to_string()),
    ),
  ]
  if !self.reason.is_empty() {
    entries.push(("reason", Json::string(self.reason)))
  }
  hook_make_object(entries)
}

pub(all) struct HookOutcome {
  mut blocked : Bool
  mut reason : String
  mut contexts : Array[String]
  mut audits : Array[HookAudit]
  mut timed_out : Bool
  mut cancelled : Bool
}

pub fn HookOutcome::empty() -> HookOutcome {
  {
    blocked: false,
    reason: "",
    contexts: [],
    audits: [],
    timed_out: false,
    cancelled: false,
  }
}
